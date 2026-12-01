import Foundation
import GitKit
import TerminalKit

/// The commit graph, newest first, and the selected commit's message, files and diff.
@MainActor
final class HistoryPane: Pane {
  private unowned let ui: TUIApp
  private var list = ListState()
  private var scroll = ScrollState()
  private var fileIndex = 0
  private var shownSHA: String?
  private var detailLines = 0

  init(ui: TUIApp) { self.ui = ui }

  private var repo: Repository { ui.repo }
  private var commits: [Commit] { repo.searchResults ?? repo.commits }
  var title: String { repo.searchResults == nil ? "History" : "Search: \(repo.query)" }

  func appear() {
    if let sha = repo.selectedSHA { select(sha) }
  }

  func select(_ sha: String) {
    if let i = commits.firstIndex(where: { $0.sha == sha }) { list.index = i }
  }

  // MARK: list

  func drawList(_ c: inout Canvas, _ r: Rect, focused: Bool) {
    c.title(title + (repo.isLoadingHistory ? " …" : ""), in: r, row: 0, focused: focused)
    let body = Rect(x: r.x, y: r.y + 1, width: r.width, height: r.height - 1)
    let commits = commits
    if commits.isEmpty {
      Draw.centered(&c, body, repo.isLoadingHistory ? "Loading…" : repo.searchResults == nil ? "No commits yet" : "No match")
      return
    }
    let showsGraph = repo.searchResults == nil
    let graphColumns = showsGraph ? min(repo.graphWidth, 12) * 2 + 1 : 0
    let wide = r.width >= 70
    Draw.list(&c, body, count: commits.count, state: &list, focused: focused) { i in
      let commit = commits[i]
      var line: Line = showsGraph && i < repo.graph.count ? Self.graph(repo.graph[i], merge: commit.isMerge, columns: graphColumns) : []
      line += Self.badges(commit.refs)
      let tail = wide ? "  " + commit.authorName.rightPad(14) + " " + RelativeDate.short(commit.authorDate).leftPad(12) : ""
      let used = line.reduce(0) { $0 + Width.of($1.text) }
      line.append(Span(commit.subject.rightPad(max(4, r.width - used - Width.of(tail))), Palette.text))
      line.append(Span(tail, Palette.tertiary))
      return line
    }
  }

  func keyList(_ k: Key, page: Int) -> Bool {
    let commits = commits
    if list.handle(k, count: commits.count, page: page) {
      if list.index < commits.count { repo.selectedSHA = commits[list.index].sha }
      return true
    }
    switch k {
    case .char("/"):
      repo.prompt = Prompt(title: "Search Commits", fields: [.init(label: "Message, author or hash", value: repo.query)], confirm: "Search") {
        [weak self] values in self?.repo.query = values[0]
        self?.list.index = 0
      }
    case .escape where repo.searchResults != nil:
      repo.query = ""
    case .enter, .char("m"):
      guard list.index < commits.count else { return true }
      commitMenu(commits[list.index])
    case .char("c"):
      if list.index < commits.count { ui.copy(commits[list.index].sha) }
    default: return false
    }
    return true
  }

  private func commitMenu(_ commit: Commit) {
    let label = commit.shortSHA
    ui.menu("\(label) \(commit.subject)", [
      TUIAction(key: "o", label: "Check out (detached)") { [weak self] in Task { await self?.repo.checkout(detached: commit.sha) } },
      TUIAction(key: "b", label: "New branch here") { [weak self] in self?.repo.promptNewBranch(at: commit.sha, label: label) },
      TUIAction(key: "t", label: "New tag here") { [weak self] in self?.repo.promptNewTag(at: commit.sha, label: label) },
      TUIAction(key: "p", label: "Cherry-pick onto the current branch") { [weak self] in Task { await self?.repo.cherryPick(commit) } },
      TUIAction(key: "r", label: "Revert") { [weak self] in Task { await self?.repo.revert(commit) } },
      TUIAction(key: "c", label: "Copy hash") { [weak self] in self?.ui.copy(commit.sha) },
      TUIAction(key: "s", label: "Copy subject") { [weak self] in self?.ui.copy(commit.subject) },
    ])
  }

  // MARK: detail

  func drawDetail(_ c: inout Canvas, _ r: Rect, focused: Bool) {
    guard let detail = repo.detail, detail.sha == repo.selectedSHA else {
      Draw.centered(&c, r, repo.selectedSHA == nil ? "No commit selected" : "Loading…")
      return
    }
    if shownSHA != detail.sha {
      shownSHA = detail.sha
      scroll = ScrollState()
      fileIndex = 0
    }
    let lines = lines(detail, width: r.width)
    detailLines = lines.count
    Draw.lines(&c, r, lines, scroll: &scroll)
  }

  private func lines(_ d: CommitDetail, width: Int) -> [Line] {
    let message = d.message.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    var out: [Line] = Width.wrap(message.first ?? "", to: width).map { [Span($0, Palette.text.with(bold: true))] }
    let body = message.dropFirst().joined(separator: "\n").trimmingCharacters(in: .newlines)
    if !body.isEmpty { out += [[]] + Width.wrap(body, to: width).map { [Span($0, Palette.secondary)] } }
    out += [
      [], [Span("Author     ", Palette.tertiary), Span("\(d.authorName) <\(d.authorEmail)>", Palette.text)],
      [Span("Date       ", Palette.tertiary), Span(RelativeDate.full.string(from: d.authorDate), Palette.text)],
      [Span("Commit     ", Palette.tertiary), Span(d.sha, Palette.yellow)],
    ]
    if !d.parents.isEmpty { out.append([Span("Parents    ", Palette.tertiary), Span(d.parents.map { String($0.prefix(7)) }.joined(separator: " "), Palette.yellow)]) }
    let files = repo.files
    guard !files.isEmpty else { return out }
    fileIndex = min(fileIndex, files.count - 1)
    out += [[], [Span("\(files.count) files  ", Palette.tertiary), Span("+\(files.reduce(0) { $0 + $1.additions }) ", Palette.green), Span("−\(files.reduce(0) { $0 + $1.deletions })", Palette.red)]]
    for (i, f) in files.enumerated() {
      let selected = i == fileIndex
      out.append([
        Span(selected ? " › " : "   ", Palette.accent), Span(String(f.change.kind.rawValue) + " ", Palette.yellow),
        Span(f.path, selected ? Palette.accent : Palette.secondary), Span("  +\(f.additions)", Palette.green), Span(" −\(f.deletions)", Palette.red),
      ])
    }
    out += [[], [Span("── " + files[fileIndex].path + " ", Palette.accent)]] + DiffText.lines(files[fileIndex])
    return out
  }

  func keyDetail(_ k: Key, page: Int) -> Bool {
    let files = repo.files
    switch k {
    case .char("n"), .char("]"):
      fileIndex = min(fileIndex + 1, max(0, files.count - 1))
      scroll.top = 0
    case .char("p"), .char("["):
      fileIndex = max(0, fileIndex - 1)
      scroll.top = 0
    default:
      return scroll.handle(k, total: detailLines, height: page)
    }
    return true
  }

  func hints(detail: Bool) -> [(key: String, label: String)] {
    detail ? [("j/k", "scroll"), ("n/p", "next/previous file")] : [("⏎", "actions"), ("/", "search"), ("c", "copy hash")]
  }

  // MARK: graph

  /// One row of the commit graph as box-drawing characters, two columns per lane. Each cell collects which sides
  /// its lines leave from (up, down, left, right), then takes the glyph joining exactly those sides.
  static func graph(_ row: GraphRow, merge: Bool, columns: Int) -> Line {
    let lanes = columns / 2
    struct Cell {
      var up = false, down = false, left = false, right = false
      var color = 0
    }
    var cells = [Cell](repeating: Cell(), count: max(columns, 1))
    func mark(_ col: Int, _ color: Int, _ change: (inout Cell) -> Void) {
      guard col >= 0, col < cells.count else { return }
      change(&cells[col])
      cells[col].color = color
    }
    for (edges, isTop) in [(row.top, true), (row.bottom, false)] {
      for e in edges where e.from < lanes && e.to < lanes {
        if e.from == e.to {
          mark(e.from * 2, e.color) { if isTop { $0.up = true } else { $0.down = true } }
          continue
        }
        let far = isTop ? e.from : e.to
        let near = isTop ? e.to : e.from
        let (lo, hi) = (min(far, near), max(far, near))
        for col in (lo * 2 + 1)..<(hi * 2) { mark(col, e.color) { $0.left = true; $0.right = true } }
        mark(far * 2, e.color) {
          if isTop { $0.up = true } else { $0.down = true }
          if far > near { $0.left = true } else { $0.right = true }
        }
      }
    }
    var line: Line = []
    for (col, cell) in cells.enumerated() {
      let ch: String
      if col == row.lane * 2 && row.lane < lanes {
        line.append(Span(merge ? "○" : "●", Palette.lane(row.color)))
        continue
      }
      switch (cell.up, cell.down, cell.left, cell.right) {
      case (false, false, false, false): ch = " "
      case (_, _, true, true) where cell.up || cell.down: ch = "┼"
      case (true, true, true, false): ch = "┤"
      case (true, true, false, true): ch = "├"
      case (true, false, true, false): ch = "╯"
      case (true, false, false, true): ch = "╰"
      case (false, true, true, false): ch = "╮"
      case (false, true, false, true): ch = "╭"
      case (false, false, _, _): ch = "─"
      default: ch = "│"
      }
      line.append(Span(ch, Palette.lane(cell.color)))
    }
    return line
  }

  /// "HEAD -> main", "origin/main", "tag: v1" as short colored badges before the subject.
  static func badges(_ refs: [String]) -> Line {
    refs.flatMap { ref -> Line in
      if ref.hasPrefix("HEAD -> ") { return [Span("[" + ref.dropFirst(8) + "] ", Palette.accent.with(bold: true))] }
      if ref.hasPrefix("tag: ") { return [Span("⌂" + ref.dropFirst(5) + " ", Palette.yellow)] }
      if ref == "HEAD" { return [Span("[HEAD] ", Palette.accent.with(bold: true))] }
      return [Span("[" + ref + "] ", Palette.purple)]
    }
  }
}
