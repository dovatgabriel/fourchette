import Foundation
import GitKit
import TerminalKit

/// One section of the terminal version: a list on the left, the selected item's detail on the right.
@MainActor
protocol Pane: AnyObject {
  var title: String { get }
  /// Called when the section opens, to load what it shows.
  func appear()
  func drawList(_ c: inout Canvas, _ r: Rect, focused: Bool)
  func drawDetail(_ c: inout Canvas, _ r: Rect, focused: Bool)
  /// Returns whether the key was used. `page` is the visible height, for page keys.
  func keyList(_ k: Key, page: Int) -> Bool
  func keyDetail(_ k: Key, page: Int) -> Bool
  /// Key hints for the status bar.
  func hints(detail: Bool) -> [(key: String, label: String)]
}

struct TUIAction {
  var key: Character?
  let label: String
  var enabled = true
  let run: @MainActor () -> Void
}

/// The full-screen terminal version of Fourchette, on the same models as the Mac app.
@MainActor
final class TUIApp {
  enum Section: Hashable, CaseIterable {
    case changes, history, pulls, issues, pipelines, review, accounts
  }

  enum Focus { case sidebar, list, detail }

  private enum Overlay {
    case menu(title: String, items: [TUIAction], state: ListState)
    case prompt(Prompt, field: Int, cursor: Int)
    case confirm(Confirmation)
    case pager(title: String, lines: [Line], scroll: ScrollState)
  }

  let repo: Repository
  let term = Terminal()
  private(set) var section = Section.history
  var focus = Focus.list
  private var overlay: Overlay?
  private var sidebar = ListState()
  private var flash: (text: String, until: Date)?
  private var timer: DispatchSourceTimer?
  private var panes: [Section: Pane] = [:]
  private var canvasSize = (width: 80, height: 24)

  /// Keeps the app alive: every callback holds it weakly.
  private static var running: TUIApp?

  static func launch(arguments: [String]) {
    if arguments.contains("-h") || arguments.contains("--help") {
      print(
        """
        fourchette [path]   Fourchette in the terminal, for the repository at path (default: the current directory).
        Keys: ? in the app. The Mac app shares its settings and accounts.
        """)
      exit(0)
    }
    guard Terminal.isInteractive else {
      FileHandle.standardError.write(Data("fourchette: needs an interactive terminal\n".utf8))
      exit(1)
    }
    let url = URL(fileURLWithPath: arguments.first ?? FileManager.default.currentDirectoryPath)
    Task { @MainActor in
      do {
        let app = TUIApp(repo: try await Repository.open(url))
        running = app
        app.start()
      } catch {
        FileHandle.standardError.write(Data("fourchette: \(error.localizedDescription)\n".utf8))
        exit(1)
      }
    }
    // Not dispatchMain(): it drains the main queue from a worker thread, which the main actor refuses. A run loop
    // with nothing attached returns at once without draining the main queue, hence the idle timer.
    RunLoop.main.add(Timer(timeInterval: 3600, repeats: true) { _ in }, forMode: .common)
    while true { RunLoop.main.run() }
  }

  init(repo: Repository) {
    self.repo = repo
    panes = [
      .history: HistoryPane(ui: self), .changes: ChangesPane(ui: self), .pulls: ForgePane(ui: self, kind: .pullRequest),
      .issues: ForgePane(ui: self, kind: .issue), .pipelines: PipelinesPane(ui: self), .review: ReviewPane(ui: self),
      .accounts: AccountsPane(ui: self),
    ]
  }

  private func start() {
    ReviewSettings.commandRunner = { [weak self] command in self?.runInteractive(command) }
    term.onKeys = { [weak self] keys in
      guard let self else { return }
      for key in keys { self.handle(key) }
      self.redraw()
    }
    term.onResize = { [weak self] in self?.redraw() }
    term.start()
    if UserDefaults.standard.bool(forKey: "ciEnabled") { Task { await repo.setCIEnabled(true) } }
    open(.history)
    let timer = DispatchSource.makeTimerSource(queue: .main)
    timer.schedule(deadline: .now(), repeating: .milliseconds(100))
    timer.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.redraw() } }
    timer.resume()
    self.timer = timer
  }

  private func quit() -> Never {
    term.stop()
    exit(0)
  }

  // MARK: services for panes

  var forgeAvailable: Bool { repo.pullRequests != nil }

  func open(_ section: Section) {
    guard section != .pulls && section != .issues && section != .pipelines || forgeAvailable else {
      show("This repository's remote isn't on GitHub or GitLab, or gh/glab isn't installed.")
      return
    }
    self.section = section
    pane.appear()
  }

  private var pane: Pane { panes[section]! }

  func menu(_ title: String, _ items: [TUIAction]) {
    guard !items.isEmpty else { return }
    overlay = .menu(title: title, items: items, state: ListState())
  }

  func confirm(_ title: String, _ message: String, _ verb: String, run: @escaping @MainActor () async -> Void) {
    repo.confirmation = Confirmation(title: title, message: message, confirm: verb, run: run)
  }

  func pager(_ title: String, _ lines: [Line]) {
    overlay = .pager(title: title, lines: lines, scroll: ScrollState())
  }

  /// A short message in the status bar for a few seconds.
  func show(_ text: String) {
    flash = (text, Date().addingTimeInterval(4))
  }

  func copy(_ text: String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/pbcopy")
    let pipe = Pipe()
    process.standardInput = pipe
    do {
      try process.run()
      pipe.fileHandleForWriting.write(Data(text.utf8))
      try pipe.fileHandleForWriting.close()
      process.waitUntilExit()
      show("Copied")
    } catch {
      repo.error = "Couldn't copy: \(error.localizedDescription)"
    }
  }

  func openURL(_ url: URL) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    process.arguments = [url.absoluteString]
    do { try process.run() } catch { repo.error = "Couldn't open \(url.absoluteString): \(error.localizedDescription)" }
  }

  /// Hands the terminal to a command (a login, an editor) through the user's shell, then takes it back.
  @discardableResult
  func runInteractive(_ command: String, arguments: [String] = []) -> Int32 {
    var status: Int32 = -1
    term.suspend {
      let process = Process()
      process.executableURL = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh")
      process.arguments = ["-lc", command, "fourchette"] + arguments
      process.currentDirectoryURL = repo.root
      do {
        try process.run()
        process.waitUntilExit()
        status = process.terminationStatus
      } catch {
        repo.error = "Couldn't run \(command): \(error.localizedDescription)"
      }
    }
    return status
  }

  /// Opens `$EDITOR` (or vi) on `initial`, the way git asks for a commit message. Everything from the scissors line
  /// down is dropped. nil when the result is empty or the editor failed.
  func edit(_ initial: String, help: String) -> String? {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("fourchette-\(UUID().uuidString).md")
    let scissors = "# ------------------------ >8 ------------------------"
    do {
      try "\(initial)\n\n\(scissors)\n# \(help)\n# Everything from the line above down is ignored. Leave it empty to cancel.\n"
        .write(to: file, atomically: true, encoding: .utf8)
    } catch {
      repo.error = "Couldn't prepare the editor: \(error.localizedDescription)"
      return nil
    }
    defer { try? FileManager.default.removeItem(at: file) }
    let editor = ProcessInfo.processInfo.environment["VISUAL"] ?? ProcessInfo.processInfo.environment["EDITOR"] ?? "vi"
    guard runInteractive("\(editor) \"$1\"", arguments: [file.path]) == 0 else { return nil }
    let text: String
    do {
      text = try String(contentsOf: file, encoding: .utf8)
    } catch {
      repo.error = "Couldn't read what you wrote: \(error.localizedDescription)"
      return nil
    }
    let kept = text.components(separatedBy: scissors).first ?? text
    let result = kept.trimmingCharacters(in: .whitespacesAndNewlines)
    return result.isEmpty ? nil : result
  }

  // MARK: keys

  private func handle(_ key: Key) {
    if overlay != nil {
      handleOverlay(key)
      return
    }
    if let prompt = repo.prompt {
      overlay = .prompt(prompt, field: 0, cursor: prompt.fields.first.map { $0.value.count } ?? 0)
      repo.prompt = nil
      handleOverlay(key)
      return
    }
    if let confirmation = repo.confirmation {
      overlay = .confirm(confirmation)
      repo.confirmation = nil
      handleOverlay(key)
      return
    }
    if key == .ctrl("c") { quit() }
    let page = max(1, canvasSize.height - 6)
    switch focus {
    case .sidebar: if handleSidebar(key, page: page) { return }
    case .list: if pane.keyList(key, page: page) { return }
    case .detail: if pane.keyDetail(key, page: page) { return }
    }
    switch key {
    case .char("q"): quit()
    case .char("?"): pager("Keys", helpLines())
    case .escape:
      if repo.error != nil {
        repo.error = nil
      } else {
        focus = focus == .detail ? .list : .sidebar
      }
    case .tab: focus = focus == .sidebar ? .list : focus == .list ? .detail : .sidebar
    case .backTab: focus = focus == .detail ? .list : focus == .list ? .sidebar : .detail
    case .left, .char("h"): focus = focus == .detail ? .list : .sidebar
    case .right, .char("l"): focus = focus == .sidebar ? .list : .detail
    case .char("1"): open(.changes)
    case .char("2"): open(.history)
    case .char("3"): open(.pulls)
    case .char("4"): open(.issues)
    case .char("5"): open(.pipelines)
    case .char("6"): open(.review)
    case .char("7"): open(.accounts)
    case .char("F"): Task { await repo.fetch() }
    case .char("U"): Task { await repo.pull() }
    case .char("P"): Task { await repo.push() }
    case .char("S"): repo.promptStash()
    default: break
    }
  }

  private func handleOverlay(_ key: Key) {
    guard let current = overlay else { return }
    switch current {
    case .menu(let title, let items, var state):
      if state.handle(key, count: items.count, page: 10) {
        overlay = .menu(title: title, items: items, state: state)
        return
      }
      switch key {
      case .escape, .char("q"): overlay = nil
      case .enter:
        overlay = nil
        if items[state.index].enabled { items[state.index].run() }
      case .char(let ch):
        if let item = items.first(where: { $0.key == ch && $0.enabled }) {
          overlay = nil
          item.run()
        }
      default: break
      }
    case .confirm(let confirmation):
      switch key {
      case .char("y"), .char("Y"), .enter:
        overlay = nil
        Task { await confirmation.run() }
      case .char("n"), .char("N"), .escape, .char("q"): overlay = nil
      default: break
      }
    case .pager(let title, let lines, var scroll):
      if [.escape, .char("q"), .enter].contains(key) {
        overlay = nil
        return
      }
      _ = scroll.handle(key, total: lines.count, height: max(1, canvasSize.height - 6))
      overlay = .pager(title: title, lines: lines, scroll: scroll)
    case .prompt(var prompt, var field, var cursor):
      var value = Array(prompt.fields[field].value)
      switch key {
      case .escape:
        overlay = nil
        return
      case .enter:
        overlay = nil
        let values = prompt.fields.map { $0.value.trimmingCharacters(in: .whitespaces) }
        Task { await prompt.run(values) }
        return
      case .tab, .down:
        field = (field + 1) % prompt.fields.count
        cursor = prompt.fields[field].value.count
      case .backTab, .up:
        field = (field + prompt.fields.count - 1) % prompt.fields.count
        cursor = prompt.fields[field].value.count
      case .left: cursor = max(0, cursor - 1)
      case .right: cursor = min(value.count, cursor + 1)
      case .home, .ctrl("a"): cursor = 0
      case .end, .ctrl("e"): cursor = value.count
      case .backspace:
        if cursor > 0 {
          value.remove(at: cursor - 1)
          cursor -= 1
        }
      case .delete: if cursor < value.count { value.remove(at: cursor) }
      case .ctrl("u"):
        value.removeFirst(cursor)
        cursor = 0
      case .char(let ch):
        value.insert(ch, at: cursor)
        cursor += 1
      default: break
      }
      prompt.fields[field].value = String(value)
      overlay = .prompt(prompt, field: field, cursor: cursor)
    }
  }

  // MARK: sidebar

  private enum SidebarEntry {
    case section(Section), header(String), branch(Branch), tag(Tag), stash(Stash)
  }

  private var sidebarEntries: [SidebarEntry] {
    var entries: [SidebarEntry] = [.section(.changes), .section(.history)]
    if forgeAvailable { entries += [.section(.pulls), .section(.issues), .section(.pipelines)] }
    entries += [.section(.review), .section(.accounts)]
    let local = repo.branches.filter { !$0.isRemote }
    if !local.isEmpty { entries += [.header("Branches")] + local.map(SidebarEntry.branch) }
    let remote = repo.remotes.flatMap(\.branches)
    if !remote.isEmpty { entries += [.header("Remote Branches")] + remote.map(SidebarEntry.branch) }
    if !repo.tags.isEmpty { entries += [.header("Tags")] + repo.tags.map(SidebarEntry.tag) }
    if !repo.stashes.isEmpty { entries += [.header("Stashes")] + repo.stashes.map(SidebarEntry.stash) }
    return entries
  }

  private func handleSidebar(_ key: Key, page: Int) -> Bool {
    let entries = sidebarEntries
    if sidebar.handle(key, count: entries.count, page: page) {
      // Headers aren't stops: step over them in the direction of travel.
      if case .header = entries[sidebar.index] {
        let down = [.down, .char("j"), .pageDown, .ctrl("f"), .home, .char("g")].contains(key)
        sidebar.index = min(entries.count - 1, max(0, sidebar.index + (down ? 1 : -1)))
      }
      if case .section(let s) = entries[sidebar.index] { open(s) }
      return true
    }
    guard key == .enter || key == .right || key == .char("l") || key == .char(" ") else { return false }
    switch entries[sidebar.index] {
    case .section(let s):
      open(s)
      focus = .list
    case .header: break
    case .branch(let b): branchMenu(b)
    case .tag(let t): tagMenu(t)
    case .stash(let s): stashMenu(s)
    }
    return true
  }

  private func showInHistory(_ sha: String) {
    open(.history)
    repo.selectedSHA = sha
    (panes[.history] as? HistoryPane)?.select(sha)
    focus = .list
  }

  private func branchMenu(_ b: Branch) {
    let current = repo.status.branch
    var items = [TUIAction(key: "s", label: "Show in history") { [weak self] in self?.showInHistory(b.sha) }]
    if !b.isHead { items.append(TUIAction(key: "c", label: "Check out") { [weak self] in Task { await self?.repo.checkout(b) } }) }
    if let current, b.name != current {
      items.append(TUIAction(key: "m", label: "Merge into \(current)") { [weak self] in Task { await self?.repo.merge(b.name) } })
      items.append(TUIAction(key: "r", label: "Rebase \(current) onto it") { [weak self] in Task { await self?.repo.rebase(onto: b.name) } })
    }
    items.append(TUIAction(key: "b", label: "New branch from here") { [weak self] in self?.repo.promptNewBranch(at: b.sha, label: b.name) })
    if !b.isRemote {
      items.append(TUIAction(key: "n", label: "Rename") { [weak self] in self?.repo.promptRename(b) })
      if !b.isHead { items.append(TUIAction(key: "d", label: "Delete") { [weak self] in self?.repo.confirmDelete(b) }) }
    }
    menu(b.name, items)
  }

  private func tagMenu(_ t: Tag) {
    menu(t.name, [
      TUIAction(key: "s", label: "Show in history") { [weak self] in self?.showInHistory(t.sha) },
      TUIAction(key: "p", label: "Push") { [weak self] in Task { await self?.repo.push(t) } },
      TUIAction(key: "d", label: "Delete") { [weak self] in self?.repo.confirmDelete(t) },
    ])
  }

  private func stashMenu(_ s: Stash) {
    menu(s.ref, [
      TUIAction(key: "a", label: "Apply") { [weak self] in Task { await self?.repo.apply(s, drop: false) } },
      TUIAction(key: "p", label: "Pop (apply and drop)") { [weak self] in Task { await self?.repo.apply(s, drop: true) } },
      TUIAction(key: "d", label: "Drop") { [weak self] in self?.repo.confirmDrop(s) },
    ])
  }

  // MARK: drawing

  static let sidebarWidth = 26
  /// Below this width the list and the detail share the screen in turn instead of side by side.
  static let splitWidth = 110

  private func redraw() {
    if let f = flash, f.until < Date() { flash = nil }
    let (w, h) = term.size
    canvasSize = (w, h)
    var c = Canvas(width: w, height: h)
    let body = Rect(x: 0, y: 1, width: w, height: h - 2)
    drawTopBar(&c, width: w)
    let showsSidebar = w >= 80 || focus == .sidebar
    let (side, main) = showsSidebar ? body.splitLeft(w >= 80 ? Self.sidebarWidth : w) : (Rect(x: 0, y: 1, width: 0, height: 0), body)
    if showsSidebar { drawSidebar(&c, side) }
    if main.width > 0 {
      if showsSidebar { c.vline(main.x, from: main.y, to: main.maxY, style: Palette.tertiary) }
      let content = showsSidebar ? Rect(x: main.x + 1, y: main.y, width: main.width - 1, height: main.height) : main
      if content.width >= Self.splitWidth {
        let (list, detail) = content.splitLeft(content.width * 45 / 100)
        pane.drawList(&c, list, focused: focus == .list)
        c.vline(detail.x, from: detail.y, to: detail.maxY, style: Palette.tertiary)
        pane.drawDetail(&c, Rect(x: detail.x + 2, y: detail.y, width: detail.width - 3, height: detail.height), focused: focus == .detail)
      } else if focus == .detail {
        pane.drawDetail(&c, content.inset(1), focused: true)
      } else {
        pane.drawList(&c, content, focused: focus == .list)
      }
    }
    drawStatusBar(&c, width: w, row: h - 1)
    drawOverlay(&c, width: w, height: h)
    term.draw(c)
  }

  private func drawTopBar(_ c: inout Canvas, width: Int) {
    let s = repo.status
    var line: Line = [Span(" ⑂ fourchette ", Palette.accent.with(bold: true)), Span(repo.name + "  ", Palette.text.with(bold: true))]
    line.append(Span("⎇ " + (s.branch ?? s.headSHA.map { String($0.prefix(7)) } ?? "no commits"), Palette.accent))
    if s.ahead > 0 { line.append(Span(" ↑\(s.ahead)", Palette.secondary)) }
    if s.behind > 0 { line.append(Span(" ↓\(s.behind)", Palette.secondary)) }
    if let syncing = repo.syncing { line.append(Span("  \(syncing)…", Palette.yellow)) }
    if let op = repo.operation { line.append(Span("  \(op.title) in progress", Palette.red.with(bold: true))) }
    c.draw(line, in: Rect(x: 0, y: 0, width: width, height: 1), row: 0, bg: Palette.panel)
    c.line("? keys  q quit ", in: Rect(x: 0, y: 0, width: width, height: 1), row: 0, style: Palette.tertiary.with(bg: Palette.panel), align: true)
  }

  private func drawSidebar(_ c: inout Canvas, _ rect: Rect) {
    let entries = sidebarEntries
    Draw.list(&c, rect, count: entries.count, state: &sidebar, focused: focus == .sidebar) { i in
      switch entries[i] {
      case .section(let s):
        let selected = s == section
        let style = selected ? Palette.accent.with(bold: true) : Palette.text
        var line: Line = [Span(" \(sectionIcon(s)) ", style), Span(sectionTitle(s), style)]
        if s == .changes, !repo.status.entries.isEmpty { line.append(Span(" \(repo.status.entries.count)", Palette.tertiary)) }
        if s == .pipelines, let latest = repo.pipelines?.runs.first?.status { line.append(Span(" " + Palette.ciSymbol(latest), Palette.ci(latest))) }
        if s == .review, !repo.review.comments.isEmpty { line.append(Span(" \(repo.review.comments.count)", Palette.tertiary)) }
        return line
      case .header(let t): return [Span(" " + t.uppercased(), Palette.tertiary.with(bold: true))]
      case .branch(let b):
        var line: Line = [Span(b.isHead ? "  ● " : "    ", Palette.accent), Span(b.name, b.isHead ? Palette.accent : Palette.secondary)]
        if b.ahead > 0 { line.append(Span(" ↑\(b.ahead)", Palette.tertiary)) }
        if b.behind > 0 { line.append(Span(" ↓\(b.behind)", Palette.tertiary)) }
        return line
      case .tag(let t): return [Span("    ⌂ ", Palette.tertiary), Span(t.name, Palette.secondary)]
      case .stash(let s): return [Span("    ≡ ", Palette.tertiary), Span(s.message, Palette.secondary)]
      }
    }
  }

  func sectionTitle(_ s: Section) -> String {
    switch s {
    case .changes: "Local Changes"
    case .history: "History"
    case .pulls: repo.pullRequests?.client.provider.requestNoun ?? "Pull Requests"
    case .issues: "Issues"
    case .pipelines: "CI/CD"
    case .review: "Review"
    case .accounts: "Accounts"
    }
  }

  private func sectionIcon(_ s: Section) -> String {
    switch s {
    case .changes: "◌"
    case .history: "≡"
    case .pulls: "⇅"
    case .issues: "◉"
    case .pipelines: "⚙"
    case .review: "✦"
    case .accounts: "☺"
    }
  }

  private func drawStatusBar(_ c: inout Canvas, width: Int, row: Int) {
    let bar = Rect(x: 0, y: row, width: width, height: 1)
    if let error = repo.error {
      let text = error.replacingOccurrences(of: "\n", with: " ")
      c.draw([Span(" ✗ ", Palette.red.with(bold: true)), Span(text, Palette.red), Span("  esc", Palette.tertiary)], in: bar, row: 0, bg: Palette.removedBg)
      return
    }
    if let flash {
      c.draw([Span(" " + flash.text, Palette.green)], in: bar, row: 0, bg: Palette.panel)
      return
    }
    let hints: [(key: String, label: String)] =
      switch focus {
      case .sidebar: [("↑↓", "move"), ("⏎", "open"), ("1-7", "sections"), ("F/U/P", "fetch/pull/push")]
      case .list: pane.hints(detail: false) + [("tab", "detail")]
      case .detail: pane.hints(detail: true) + [("esc", "back")]
      }
    var line: Line = []
    for hint in hints { line += [Span(" " + hint.key, Palette.accent), Span(" " + hint.label + " ", Palette.tertiary)] }
    c.draw(line, in: bar, row: 0, bg: Palette.panel)
  }

  private func drawOverlay(_ c: inout Canvas, width: Int, height: Int) {
    let overlay = self.overlay ?? repo.confirmation.map(Overlay.confirm) ?? repo.prompt.map { .prompt($0, field: 0, cursor: $0.fields.first?.value.count ?? 0) }
    guard let overlay else { return }
    func box(_ w: Int, _ h: Int, _ title: String) -> Rect {
      let bw = min(width - 4, w), bh = min(height - 2, h)
      let r = Rect(x: (width - bw) / 2, y: max(1, (height - bh) / 2), width: bw, height: bh)
      c.fill(r, style: Style(bg: Palette.panel))
      c.hline(r.y, from: r.x, to: r.maxX, style: Palette.accent.with(bg: Palette.panel))
      c.put(" \(title) ", x: r.x + 2, y: r.y, style: Palette.accent.with(bg: Palette.panel, bold: true), limit: r.width - 4)
      return Rect(x: r.x + 2, y: r.y + 2, width: r.width - 4, height: r.height - 3)
    }
    switch overlay {
    case .menu(let title, let items, var state):
      let inner = box(max(40, (items.map { Width.of($0.label) }.max() ?? 0) + 10), items.count + 4, title)
      Draw.list(&c, inner, count: items.count, state: &state, focused: true) { i in
        let item = items[i]
        return [Span(item.key.map { " \($0)  " } ?? "    ", Palette.accent), Span(item.label, item.enabled ? Palette.text : Palette.tertiary)]
      }
    case .confirm(let confirmation):
      let lines = Width.wrap(confirmation.message, to: 56)
      let inner = box(62, lines.count + 6, confirmation.title)
      for (i, line) in lines.enumerated() { c.draw([Span(line, Palette.text)], in: inner, row: i, bg: Palette.panel) }
      c.draw([Span("y", Palette.accent), Span(" \(confirmation.confirm)   ", Palette.text), Span("n", Palette.accent), Span(" cancel", Palette.text)], in: inner, row: lines.count + 1, bg: Palette.panel)
    case .prompt(let prompt, let field, let cursor):
      let inner = box(64, prompt.fields.count * 3 + 4, prompt.title)
      for (i, f) in prompt.fields.enumerated() {
        c.draw([Span(f.label, Palette.secondary)], in: inner, row: i * 3, bg: Palette.panel)
        let shown = f.value.isEmpty && i != field ? f.placeholder : f.value
        let row = Rect(x: inner.x, y: inner.y + i * 3 + 1, width: inner.width, height: 1)
        c.fill(row, style: Style(bg: Palette.selection))
        c.put(shown, x: row.x + 1, y: row.y, style: (f.value.isEmpty ? Palette.tertiary : Palette.text).with(bg: Palette.selection), limit: row.width - 2)
        if i == field {
          let x = row.x + 1 + Width.of(String(f.value.prefix(cursor)))
          let ch = cursor < f.value.count ? String(Array(f.value)[cursor]) : " "
          c.put(ch, x: x, y: row.y, style: Style(fg: TermColor(hex: 0x121214), bg: TermColor(hex: 0xECECEF)))
        }
      }
      c.draw([Span("⏎", Palette.accent), Span(" \(prompt.confirm)   ", Palette.text), Span("tab", Palette.accent), Span(" next field   ", Palette.text), Span("esc", Palette.accent), Span(" cancel", Palette.text)], in: inner, row: prompt.fields.count * 3, bg: Palette.panel)
    case .pager(let title, let lines, var scroll):
      let inner = box(width - 4, height - 2, title)
      Draw.lines(&c, inner, lines, scroll: &scroll)
    }
  }

  private func helpLines() -> [Line] {
    let groups: [(String, [(String, String)])] = [
      ("Everywhere", [("1…7", "Local changes, History, Requests, Issues, CI/CD, Review, Accounts"), ("tab / ← →", "move between sidebar, list and detail"), ("↑↓ j k", "move"), ("PgUp PgDn g G", "page, top, bottom"), ("F U P", "fetch, pull, push"), ("S", "stash changes"), ("esc", "back, or dismiss an error"), ("q", "quit")]),
      ("Sidebar", [("⏎", "open a section; actions on a branch, tag or stash")]),
    ] + Section.allCases.compactMap { s in
      let hints = panes[s]!.hints(detail: false) + panes[s]!.hints(detail: true)
      return hints.isEmpty ? nil : (sectionTitle(s), hints.map { ($0.key, $0.label) })
    }
    var lines: [Line] = []
    for (title, keys) in groups {
      lines.append([Span(title, Palette.accent.with(bold: true))])
      for (key, label) in keys { lines.append([Span("  " + key.rightPad(16), Palette.yellow), Span(label, Palette.text)]) }
      lines.append([])
    }
    return lines
  }
}
