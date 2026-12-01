import Foundation
import GitKit
import TerminalKit

/// Owns the terminal and the open repositories. Started inside a repository it shows just that one; started anywhere
/// else it lists the repositories below that folder (and the Mac app's recent ones) and opens each in a tab.
@MainActor
final class TUIHost {
  let term = Terminal()
  /// Several repositories in tabs, picked from a list; false when started inside one repository.
  let multi: Bool
  private let root: URL
  private var tabs: [TUIApp] = []
  private var current = 0
  private var picker: (repos: [URL], state: ListState)?
  private var opening: String?
  private var timer: DispatchSourceTimer?

  /// Keeps the host alive: every callback holds it weakly.
  private static var running: TUIHost?

  static func launch(arguments: [String]) {
    if arguments.contains("-h") || arguments.contains("--help") {
      print(
        """
        fourchette [path]   Fourchette in the terminal. Inside a repository: that repository. Elsewhere: the
                            repositories below that folder, in tabs. Keys: ? in the app.
        Settings and accounts are shared with the Mac app.
        """)
      exit(0)
    }
    guard Terminal.isInteractive else {
      FileHandle.standardError.write(Data("fourchette: needs an interactive terminal\n".utf8))
      exit(1)
    }
    let url = URL(fileURLWithPath: arguments.first ?? FileManager.default.currentDirectoryPath).standardizedFileURL
    Task { @MainActor in
      let repository: Repository?
      do {
        repository = try await Repository.open(url)
      } catch GitError.notARepository {
        repository = nil
      } catch {
        FileHandle.standardError.write(Data("fourchette: \(error.localizedDescription)\n".utf8))
        exit(1)
      }
      let host = TUIHost(root: url, multi: repository == nil)
      running = host
      host.start()
      if let repository { host.add(repository) } else { host.showPicker() }
      if let frame = ProcessInfo.processInfo.environment["FOURCHETTE_TUI_FRAME"] { host.snapshot(frame) }
    }
    // Not dispatchMain(): it drains the main queue from a worker thread, which the main actor refuses. A run loop
    // with nothing attached returns at once without draining the main queue, hence the idle timer.
    RunLoop.main.add(Timer(timeInterval: 3600, repeats: true) { _ in }, forMode: .common)
    while true { RunLoop.main.run() }
  }

  private init(root: URL, multi: Bool) {
    self.root = root
    self.multi = multi
  }

  private func start() {
    ReviewSettings.commandRunner = { [weak self] command in
      guard let self, let tab = self.tab else { return }
      tab.runInteractive(command)
    }
    term.onKeys = { [weak self] keys in
      guard let self else { return }
      for key in keys { self.handle(key) }
      self.redraw()
    }
    term.onResize = { [weak self] in self?.redraw() }
    term.start()
    let timer = DispatchSource.makeTimerSource(queue: .main)
    timer.schedule(deadline: .now(), repeating: .milliseconds(100))
    timer.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.redraw() } }
    timer.resume()
    self.timer = timer
  }

  func quit() -> Never {
    for tab in tabs { tab.repo.close() }
    term.stop()
    exit(0)
  }

  private var tab: TUIApp? { tabs.indices.contains(current) ? tabs[current] : nil }

  private func add(_ repo: Repository) {
    if let existing = tabs.firstIndex(where: { $0.repo.root == repo.root }) {
      current = existing
      repo.close()
      return
    }
    tabs.append(TUIApp(repo: repo, host: self))
    current = tabs.count - 1
  }

  private func open(_ url: URL) {
    opening = url.lastPathComponent
    Task {
      do {
        add(try await Repository.open(url))
      } catch {
        tab?.repo.error = "\(url.lastPathComponent): \(error.localizedDescription)"
      }
      opening = nil
    }
  }

  private func close() {
    guard let tab else { return }
    tab.repo.close()
    tabs.remove(at: current)
    current = max(0, min(current, tabs.count - 1))
    if tabs.isEmpty { showPicker() }
  }

  // MARK: picker

  /// Repositories one or two levels below the starting folder, then the Mac app's recent ones.
  private func showPicker() {
    let below = Self.repositories(under: root)
    picker = (repos: below + recents().filter { !below.contains($0) }, state: ListState())
  }

  private static func repositories(under root: URL) -> [URL] {
    let fm = FileManager.default
    func children(_ url: URL) -> [URL] {
      do {
        return try fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
          .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
      } catch {
        return []
      }
    }
    func isRepository(_ url: URL) -> Bool { fm.fileExists(atPath: url.appendingPathComponent(".git").path) }
    var found: [URL] = []
    for child in children(root) {
      if isRepository(child) {
        found.append(child)
      } else {
        found += children(child).filter(isRepository)
      }
    }
    return found.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
  }

  private func recents() -> [URL] {
    (UserDefaults.standard.stringArray(forKey: "recentRepositories") ?? []).map { URL(fileURLWithPath: $0) }
      .filter { FileManager.default.fileExists(atPath: $0.path) }
  }

  // MARK: keys

  private func handle(_ key: Key) {
    if var p = picker {
      if p.state.handle(key, count: p.repos.count, page: max(1, term.size.height - 6)) {
        picker = p
        return
      }
      switch key {
      case .enter:
        guard p.state.index < p.repos.count else { return }
        picker = nil
        open(p.repos[p.state.index])
      case .escape where !tabs.isEmpty: picker = nil
      case .char("q"), .ctrl("c"): quit()
      default: break
      }
      return
    }
    guard let tab else { return }
    if multi && !tab.isAsking {
      switch key {
      case .ctrl("t"):
        showPicker()
        return
      case .ctrl("w"):
        close()
        return
      case .char("}"):
        current = (current + 1) % tabs.count
        return
      case .char("{"):
        current = (current + tabs.count - 1) % tabs.count
        return
      default: break
      }
    }
    tab.handle(key)
  }

  /// FOURCHETTE_TUI_FRAME=WxH:keys:path draws at that size, types the keys (one per character, "~" for tab, "^" for
  /// enter), then writes the screen's text to path and quits. For checking layouts and showing them without a window.
  private func snapshot(_ spec: String) {
    let parts = spec.split(separator: ":", maxSplits: 2).map(String.init)
    let dims = parts.first?.split(separator: "x").compactMap { Int($0) } ?? []
    guard parts.count == 3, dims.count == 2 else { return }
    term.fixedSize = (dims[0], dims[1])
    Task {
      try? await Task.sleep(for: .seconds(4))
      for ch in parts[1] {
        handle(ch == "~" ? .tab : ch == "^" ? .enter : .char(ch))
        try? await Task.sleep(for: .seconds(1.5))
      }
      var c = Canvas(width: dims[0], height: dims[1])
      if let p = picker { drawPicker(&c, Rect(x: 0, y: multi ? 1 : 0, width: dims[0], height: dims[1] - (multi ? 1 : 0)), p) } else { tab?.draw(&c, area: Rect(x: 0, y: multi ? 1 : 0, width: dims[0], height: dims[1] - (multi ? 1 : 0))) }
      if multi { drawTabs(&c, width: dims[0]) }
      do { try c.text.write(toFile: parts[2], atomically: true, encoding: .utf8) } catch { tab?.repo.error = error.localizedDescription }
      quit()
    }
  }

  // MARK: drawing

  private func redraw() {
    let (w, h) = term.size
    var c = Canvas(width: w, height: h)
    var area = Rect(x: 0, y: 0, width: w, height: h)
    if multi {
      drawTabs(&c, width: w)
      area = Rect(x: 0, y: 1, width: w, height: h - 1)
    }
    if let p = picker {
      drawPicker(&c, area, p)
    } else if let tab {
      tab.draw(&c, area: area)
    }
    term.draw(c)
  }

  private func drawTabs(_ c: inout Canvas, width: Int) {
    var line: Line = [Span(" ⑂ ", Palette.accent.with(bold: true))]
    for (i, tab) in tabs.enumerated() {
      let on = i == current && picker == nil
      line.append(Span(" \(tab.repo.name) ", on ? Palette.text.with(bg: Palette.selection, bold: true) : Palette.tertiary))
      line.append(Span(" "))
    }
    if let opening { line.append(Span(" opening \(opening)… ", Palette.yellow)) }
    line.append(Span(" + ", picker != nil ? Palette.accent.with(bold: true) : Palette.tertiary))
    c.draw(line, in: Rect(x: 0, y: 0, width: width, height: 1), row: 0)
    c.line("ctrl-t open  ctrl-w close  { } switch ", in: Rect(x: 0, y: 0, width: width, height: 1), row: 0, style: Palette.tertiary, align: true)
  }

  private func drawPicker(_ c: inout Canvas, _ r: Rect, _ p: (repos: [URL], state: ListState)) {
    var state = p.state
    c.title("Open a repository · \(root.path)", in: r, row: 0, focused: true)
    let body = Rect(x: r.x, y: r.y + 1, width: r.width, height: r.height - 2)
    if p.repos.isEmpty {
      Draw.centered(&c, body, "No git repository below this folder. Start fourchette inside one, or with its path.")
    } else {
      let home = FileManager.default.homeDirectoryForCurrentUser.path
      let open = Set(tabs.map(\.repo.root.path))
      Draw.list(&c, body, count: p.repos.count, state: &state, focused: true) { i in
        let url = p.repos[i]
        let path = url.deletingLastPathComponent().path.replacingOccurrences(of: home, with: "~")
        return [Span(open.contains(url.path) ? " ● " : "   ", Palette.accent), Span(url.lastPathComponent.rightPad(28), Palette.text), Span(path, Palette.tertiary)]
      }
    }
    picker?.state = state
    c.draw([Span(" ↑↓ move  ⏎ open in a tab  " + (tabs.isEmpty ? "q quit" : "esc back"), Palette.tertiary)], in: Rect(x: r.x, y: r.maxY - 1, width: r.width, height: 1), row: 0, bg: Palette.panel)
  }
}
