import Foundation
import GitKit
import Observation

/// The CI/CD tab: recent pipelines (GitHub: workflow runs), the selected one's jobs, and retry/cancel.
/// Loaded when opened, then kept live every 10 s while the tab is on screen and something still runs.
@MainActor @Observable
final class PipelinesModel {
  let client: CIClient
  @ObservationIgnored private let report: (String) -> Void

  var failedOnly = false { didSet { reload() } }
  private(set) var runs: [CIRun] = []
  private(set) var isLoading = false
  private(set) var failure: String?
  var selected: String? {
    didSet {
      guard selected != oldValue else { return }
      jobsFailure = nil
      if let run = selectedRun { loadJobs(of: run) }
    }
  }
  /// Jobs per run, loaded as rows come on screen for their stage graph, and for the selected run.
  private(set) var jobsByRun: [String: [CIJob]] = [:]
  private(set) var jobsFailure: String?
  /// The action running, e.g. "retry:<id>": its button shows a spinner and the others wait.
  private(set) var busy: String?

  private var listTask: Task<Void, Never>?
  private var loading: Set<String> = []

  static let liveInterval: Duration = .seconds(10)

  init(client: CIClient, report: @escaping (String) -> Void) {
    self.client = client
    self.report = report
  }

  var selectedRun: CIRun? { runs.first { $0.id == selected } }
  /// nil until the selected run's jobs have loaded.
  var jobs: [CIJob]? { selected.flatMap { jobsByRun[$0] } }

  func reload() {
    listTask?.cancel()
    isLoading = true
    let failedOnly = failedOnly
    listTask = Task {
      do {
        let runs = try await client.runs(failedOnly: failedOnly)
        guard !Task.isCancelled else { return }
        self.runs = runs
        failure = nil
        if selected == nil || !runs.contains(where: { $0.id == selected }) { selected = runs.first?.id }
        // Finished runs keep their jobs; the ones still going (or just restarted) are read again.
        for run in runs where jobsByRun[run.id] != nil && (run.status.isActive || run.id == selected) { loadJobs(of: run, again: true) }
      } catch {
        if !Task.isCancelled { failure = error.localizedDescription }
      }
      if !Task.isCancelled { isLoading = false }
    }
  }

  /// Runs while the tab is on screen (the view's `.task`), refreshing only while a run is still going.
  func stayLive() async {
    reload()
    while !Task.isCancelled {
      try? await Task.sleep(for: Self.liveInterval)
      if runs.contains(where: { $0.status.isActive }) { reload() }
    }
  }

  func loadJobs(of run: CIRun, again: Bool = false) {
    guard again || jobsByRun[run.id] == nil, !loading.contains(run.id) else { return }
    loading.insert(run.id)
    Task {
      defer { loading.remove(run.id) }
      do {
        jobsByRun[run.id] = try await client.jobs(of: run)
        if selected == run.id { jobsFailure = nil }
      } catch {
        if selected == run.id { jobsFailure = error.localizedDescription }
        NSLog("ci: jobs of run \(run.id) unavailable: \(error.localizedDescription)")
      }
    }
  }

  func retry(_ run: CIRun) async { await perform("retry:\(run.id)") { try await $0.retry(run) } }
  func cancel(_ run: CIRun) async { await perform("cancel:\(run.id)") { try await $0.cancel(run) } }
  func retry(_ job: CIJob) async { await perform("job:\(job.id)") { try await $0.retry(job) } }

  /// Starts a release (see `Repository.release`). Returns false when it failed; the reason went to the banner.
  func release(_ action: (CIClient) async throws -> Void) async -> Bool { await perform("release", action) }

  @discardableResult
  private func perform(_ key: String, _ action: (CIClient) async throws -> Void) async -> Bool {
    busy = key
    defer { busy = nil }
    do {
      try await action(client)
    } catch {
      report(error.localizedDescription)
      return false
    }
    reload()
    return true
  }
}
