import Foundation
import GitKit
import TerminalKit

/// Recent pipelines (GitHub: workflow runs) with their stage dots, then the selected one's jobs by stage and their logs.
@MainActor
final class PipelinesPane: Pane {
  private unowned let ui: TUIApp
  private var list = ListState()
  private var jobCursor = 0
  private var shownRun: String?
  private var live: Task<Void, Never>?
  private weak var liveModel: PipelinesModel?

  init(ui: TUIApp) { self.ui = ui }

  private var repo: Repository { ui.repo }
  private var model: PipelinesModel? { repo.pipelines }
  var title: String { "CI/CD" }

  /// Keeps the list live while something runs; restarted when switching account replaces the model.
  func appear() {
    guard let model, liveModel !== model || live == nil else { return }
    live?.cancel()
    liveModel = model
    live = Task { await model.stayLive() }
  }

  // MARK: list

  func drawList(_ c: inout Canvas, _ r: Rect, focused: Bool) {
    guard let model else { return }
    c.title("CI/CD · " + (model.failedOnly ? "failed" : "all") + (model.isLoading ? " …" : ""), in: r, row: 0, focused: focused)
    let body = Rect(x: r.x, y: r.y + 1, width: r.width, height: r.height - 1)
    let runs = model.runs
    if runs.isEmpty {
      if !model.isLoading { Draw.centered(&c, body, model.failure ?? "No pipelines") }
      return
    }
    Draw.list(&c, body, count: runs.count, state: &list, focused: focused) { i in
      let run = runs[i]
      let stages: Line = model.jobsByRun[run.id].map { jobs in
        JobsView.stages(jobs).map { stage in
          let status = stage.jobs.map(\.status).max() ?? .skipped
          return Span(Palette.ciSymbol(status), Palette.ci(status))
        }
      } ?? [Span("·", Palette.tertiary)]
      let tail = "  " + (run.duration.map(formatDuration) ?? "").leftPad(7) + " " + (run.createdAt.map { RelativeDate.short($0) } ?? "").leftPad(11)
      var line: Line = [Span(" " + Palette.ciSymbol(run.status) + " ", Palette.ci(run.status)), Span("#\(run.number) ".rightPad(6), Palette.tertiary)]
      let used = line.reduce(0) { $0 + Width.of($1.text) } + stages.count + 2 + Width.of(tail)
      let what = PipelinesPane.title(run) + (run.ref.isEmpty ? "" : "  ⎇ " + run.ref)
      line.append(Span(what.rightPad(max(4, r.width - used)), Palette.text))
      return line + [Span(" ")] + stages + [Span(" "), Span(tail, Palette.tertiary)]
    }
    for i in 0..<min(body.height, runs.count - list.top) { model.loadJobs(of: runs[list.top + i]) }
  }

  static func title(_ run: CIRun) -> String {
    let parts = [run.workflow, run.title].compactMap { $0 }
    return parts.isEmpty ? "Pipeline #\(run.number)" : parts.joined(separator: " · ")
  }

  func keyList(_ k: Key, page: Int) -> Bool {
    guard let model else { return false }
    if list.handle(k, count: model.runs.count, page: page) {
      if list.index < model.runs.count { model.selected = model.runs[list.index].id }
      return true
    }
    switch k {
    case .char("f"): model.failedOnly.toggle()
    case .char("R"): model.reload()
    case .char("N"): startRelease()
    default: return runKey(k)
    }
    return true
  }

  /// Asks for the version (and the workflow's inputs), then runs the release workflow or creates the release.
  private func startRelease() {
    ui.show("Looking for a release workflow…")
    Task {
      let draft: ReleaseDraft
      do {
        draft = try await repo.prepareRelease()
      } catch {
        repo.error = error.localizedDescription
        return
      }
      let how: String
      var extra: [String] = []
      switch draft.plan {
      case .workflow(let w):
        how = "Run \(w.name) (\(w.file))"
        extra = w.inputs.filter { !$0.isVersion }.map(\.name)
      case .direct:
        how = "Create the release and its tag"
      }
      let latest = draft.latest.map { " · latest \($0.tag)" } ?? ""
      let fields: [Prompt.Field] =
        [.init(label: "Version\(latest)", value: draft.version), .init(label: "Branch", value: draft.ref)]
        + extra.map { .init(label: $0, value: draft.inputs[$0] ?? "") }
      repo.prompt = Prompt(title: "New Release · \(how)", fields: fields, confirm: "Release") { [weak self] values in
        guard let self else { return }
        var d = draft
        d.version = values[0]
        d.ref = values[1].isEmpty ? draft.ref : values[1]
        for (i, name) in extra.enumerated() { d.inputs[name] = values[i + 2] }
        if await self.repo.release(d) { self.ui.show("Release \(d.tag ?? "") started") }
      }
    }
  }

  private func runKey(_ k: Key) -> Bool {
    guard let model, let run = model.selectedRun else { return false }
    switch k {
    case .char("r") where run.status == .failed || run.status == .canceled:
      Task { await model.retry(run) }
      ui.show("Retrying the failed jobs of #\(run.number)…")
    case .char("x") where run.status.isActive:
      ui.confirm("Cancel #\(run.number)?", "Every job still running or waiting stops.", "Cancel Pipeline") { await model.cancel(run) }
    case .char("b"): if let url = run.url { ui.openURL(url) }
    case .char("y"): if let url = run.url { ui.copy(url.absoluteString) }
    default: return false
    }
    return true
  }

  // MARK: detail

  func drawDetail(_ c: inout Canvas, _ r: Rect, focused: Bool) {
    guard let model, let run = model.selectedRun else {
      Draw.centered(&c, r, model?.failure ?? "No pipeline selected")
      return
    }
    if shownRun != run.id {
      shownRun = run.id
      jobCursor = 0
    }
    var lines: [Line] = Width.wrap(Self.title(run) + "  #\(run.number)", to: r.width).map { [Span($0, Palette.text.with(bold: true))] }
    var meta: Line = [Span(" " + Palette.ciSymbol(run.status) + " " + CIStatusIcon(status: run.status).label + " ", Palette.ci(run.status).with(bold: true))]
    if let actor = run.actor { meta.append(Span(" by " + actor, Palette.secondary)) }
    if !run.ref.isEmpty { meta.append(Span(" on " + run.ref, Palette.accent)) }
    meta.append(Span(" " + String(run.sha.prefix(8)), Palette.yellow))
    lines.append(meta)
    var times: Line = []
    if let event = run.event { times.append(Span(event.replacingOccurrences(of: "_", with: " ") + "  ", Palette.tertiary)) }
    if let date = run.createdAt { times.append(Span("started " + RelativeDate.short(date) + "  ", Palette.tertiary)) }
    if let d = run.duration { times.append(Span((run.status.isActive ? "running for " : "took ") + formatDuration(d), Palette.tertiary)) }
    lines += [times, []]
    guard let jobs = model.jobs else {
      lines.append([Span(model.jobsFailure ?? "Loading jobs…", Palette.tertiary)])
      var s = ScrollState()
      Draw.lines(&c, r, lines, scroll: &s)
      return
    }
    jobCursor = min(jobCursor, max(0, jobs.count - 1))
    let counts = Dictionary(grouping: jobs, by: \.status).map { "\($0.value.count) \(CIStatusIcon(status: $0.key).label)" }.sorted().joined(separator: " · ")
    lines.append([Span(counts, Palette.secondary)])
    var cursorRow = 0
    var index = 0
    for stage in JobsView.stages(jobs) {
      let status = stage.jobs.map(\.status).max() ?? .skipped
      lines.append([Span(Palette.ciSymbol(status) + " ", Palette.ci(status)), Span(stage.name.isEmpty ? "Jobs" : stage.name.capitalized, Palette.text.with(bold: true))])
      for job in stage.jobs {
        let selected = index == jobCursor
        if selected { cursorRow = lines.count }
        let busy = model.busy == "job:\(job.id)"
        lines.append([
          Span(selected && focused ? " › " : "   ", Palette.accent), Span(Palette.ciSymbol(job.status) + " ", Palette.ci(job.status)),
          Span(job.name.rightPad(max(10, r.width - 20)), selected ? Palette.accent : Palette.text),
          Span((busy ? "retrying" : job.duration.map(formatDuration) ?? "").leftPad(10), Palette.tertiary),
        ])
        index += 1
      }
    }
    // The job under the cursor stays on screen; the run's header shows as long as it fits.
    var scroll = ScrollState(top: max(0, cursorRow - r.height + 3))
    Draw.lines(&c, r, lines, scroll: &scroll)
  }

  func keyDetail(_ k: Key, page: Int) -> Bool {
    guard let model, let jobs = model.jobs else { return runKey(k) }
    let ordered = JobsView.stages(jobs).flatMap(\.jobs)
    switch k {
    case .up, .char("k"): jobCursor = max(0, jobCursor - 1)
    case .down, .char("j"): jobCursor = min(ordered.count - 1, jobCursor + 1)
    case .enter, .char("l"):
      guard jobCursor < ordered.count else { return true }
      showLog(ordered[jobCursor])
    case .char("r") where jobCursor < ordered.count && ordered[jobCursor].isManaged && !ordered[jobCursor].status.isActive:
      let job = ordered[jobCursor]
      Task { await model.retry(job) }
    default: return runKey(k)
    }
    return true
  }

  private func showLog(_ job: CIJob) {
    guard let model else { return }
    guard job.isManaged, !job.status.isActive else {
      if let url = job.url { ui.openURL(url) } else { ui.show("No log yet: the job is still running") }
      return
    }
    ui.show("Loading the log of \(job.name)…")
    Task {
      do {
        let text = try await model.client.log(of: job)
        ui.pager("\(job.name) · last \(CIClient.logTailLines) lines", text.split(separator: "\n", omittingEmptySubsequences: false).map { line in
          let s = String(line)
          let style = s.localizedCaseInsensitiveContains("error") || s.localizedCaseInsensitiveContains("fail") ? Palette.red : Palette.text
          return [Span(s.replacingOccurrences(of: "\t", with: "    "), style)]
        })
      } catch {
        repo.error = error.localizedDescription
      }
    }
  }

  func hints(detail: Bool) -> [(key: String, label: String)] {
    detail ? [("j/k", "job"), ("⏎", "log"), ("r", "retry"), ("x", "cancel"), ("b", "browser")] : [("N", "new release"), ("f", "failed only"), ("r", "retry"), ("x", "cancel"), ("b", "browser")]
  }
}
