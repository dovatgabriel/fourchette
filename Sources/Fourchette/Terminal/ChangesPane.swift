import Foundation
import GitKit
import TerminalKit

/// Staged and unstaged files, the selected file's diff, staging by file, hunk or line, and the commit.
@MainActor
final class ChangesPane: Pane {
  private unowned let ui: TUIApp
  private var list = ListState()
  /// Diff rows of the selected file and the line under the cursor in it.
  private var cursor = 0
  private var picked: [Int: Set<Int>] = [:]
  private var scroll = ScrollState()
  private var shownDiff: String?

  init(ui: TUIApp) { self.ui = ui }

  private var repo: Repository { ui.repo }
  var title: String { "Local Changes" }

  private struct Row {
    let path: String
    let staged: Bool
    let kind: FileChange.Kind
  }

  /// Staged files first, then unstaged (untracked and conflicted included).
  private var rows: [Row] {
    let entries = repo.status.entries
    return entries.compactMap { e in e.staged.map { Row(path: e.path, staged: true, kind: $0) } }
      + entries.compactMap { e in e.unstaged.map { Row(path: e.path, staged: false, kind: $0) } }
  }

  func appear() { select() }

  private func select() {
    let rows = rows
    list.clamp(rows.count)
    guard list.index < rows.count else {
      repo.selectedChange = nil
      return
    }
    let row = rows[list.index]
    if repo.selectedChange?.path != row.path || repo.selectedChange?.staged != row.staged {
      repo.selectedChange = (row.path, row.staged)
    }
  }

  // MARK: list

  func drawList(_ c: inout Canvas, _ r: Rect, focused: Bool) {
    var y = 0
    c.title("Local Changes" + (repo.amend ? " · amending" : ""), in: r, row: y, focused: focused)
    y += 1
    if let op = repo.operation {
      let conflicts = repo.status.entries.filter { $0.unstaged == .unmerged }.count
      c.draw([Span(" \(op.title) in progress", Palette.red.with(bold: true)), Span(conflicts > 0 ? " · \(conflicts) conflicts" : " · resolved", Palette.secondary), Span("  C continue  X abort", Palette.accent)], in: r, row: y)
      y += 2
    }
    let rows = rows
    let body = Rect(x: r.x, y: r.y + y, width: r.width, height: r.height - y)
    if rows.isEmpty {
      Draw.centered(&c, body, "Nothing to commit, working tree clean")
      return
    }
    let stagedCount = rows.filter(\.staged).count
    Draw.list(&c, body, count: rows.count, state: &list, focused: focused) { i in
      let row = rows[i]
      let header = i == 0 && row.staged ? "Staged \(stagedCount) " : i == stagedCount ? "Unstaged \(rows.count - stagedCount) " : nil
      let kindStyle: Style =
        switch row.kind {
        case .added, .untracked: Palette.green
        case .deleted: Palette.red
        case .unmerged: Palette.red.with(bold: true)
        default: Palette.yellow
        }
      return [Span(row.staged ? " ● " : " ○ ", row.staged ? Palette.green : Palette.tertiary), Span(String(row.kind.rawValue) + " ", kindStyle), Span(row.path, Palette.text)]
        + (header.map { [Span("  ← " + $0, Palette.tertiary)] } ?? [])
    }
  }

  func keyList(_ k: Key, page: Int) -> Bool {
    let rows = rows
    if list.handle(k, count: rows.count, page: page) {
      select()
      return true
    }
    let row = list.index < rows.count ? rows[list.index] : nil
    switch k {
    case .char(" "), .enter:
      guard let row else { return true }
      Task {
        if row.staged { await repo.unstage([row.path]) } else { await repo.stage([row.path]) }
        select()
      }
    case .char("a"):
      let paths = rows.filter { !$0.staged }.map(\.path)
      if !paths.isEmpty { Task { await repo.stage(paths) } }
    case .char("A"):
      let paths = rows.filter(\.staged).map(\.path)
      if !paths.isEmpty { Task { await repo.unstage(paths) } }
    case .char("d"):
      guard let row, !row.staged else { return true }
      ui.confirm("Discard changes to \(row.path)?", row.kind == .untracked ? "The file is deleted." : "Its unstaged changes are lost.", "Discard") {
        [weak self] in await self?.repo.discard([row.path])
      }
    case .char("c"): commit()
    case .char("e"):
      repo.amend.toggle()
      ui.show(repo.amend ? "Next commit amends the last one" : "Amend off")
    case .char("C") where repo.operation != nil: Task { await repo.continueOperation() }
    case .char("X") where repo.operation != nil: repo.confirmAbortOperation()
    default: return false
    }
    return true
  }

  /// Opens the editor on the message, like `git commit`; an empty message cancels.
  private func commit() {
    guard repo.status.entries.contains(where: { $0.staged != nil }) || repo.amend else {
      ui.show("Stage something first (space on a file, a for all)")
      return
    }
    if repo.amend && repo.commitMessage.isEmpty { repo.prefillAmendMessage() }
    guard let message = ui.edit(repo.commitMessage, help: repo.amend ? "Amending the last commit." : "Commit message: subject line, blank line, body.") else {
      ui.show("Commit cancelled")
      return
    }
    repo.commitMessage = message
    Task { await repo.commit() }
  }

  // MARK: detail

  /// Each diff row's hunk and line index, nil for hunk headers.
  private func positions(_ file: FileDiff) -> [(hunk: Int, line: Int)?] {
    file.hunks.enumerated().flatMap { h, hunk in [nil] + hunk.lines.indices.map { (h, $0) } }
  }

  func drawDetail(_ c: inout Canvas, _ r: Rect, focused: Bool) {
    guard let diff = repo.changeDiff, let change = repo.selectedChange, diff.path == change.path else {
      Draw.centered(&c, r, repo.selectedChange == nil ? "No file selected" : "Loading…")
      return
    }
    let key = "\(diff.path)|\(change.staged)"
    if shownDiff != key {
      shownDiff = key
      cursor = 0
      picked = [:]
      scroll = ScrollState()
    }
    let positions = positions(diff)
    cursor = min(cursor, max(0, positions.count - 1))
    let current = focused && cursor < positions.count ? positions[cursor] : nil
    c.title((change.staged ? "Staged · " : "Unstaged · ") + diff.path, in: r, row: 0, focused: focused)
    let body = Rect(x: r.x, y: r.y + 1, width: r.width, height: r.height - 1)
    let lines = DiffText.lines(diff, picked: picked, cursor: current)
    if focused {
      if cursor < scroll.top { scroll.top = cursor }
      if cursor >= scroll.top + body.height { scroll.top = cursor - body.height + 1 }
    }
    Draw.lines(&c, body, lines, scroll: &scroll)
  }

  func keyDetail(_ k: Key, page: Int) -> Bool {
    guard let diff = repo.changeDiff, let change = repo.selectedChange else { return false }
    let positions = positions(diff)
    switch k {
    case .up, .char("k"): cursor = max(0, cursor - 1)
    case .down, .char("j"): cursor = min(positions.count - 1, cursor + 1)
    case .pageUp: cursor = max(0, cursor - page)
    case .pageDown: cursor = min(positions.count - 1, cursor + page)
    case .char("n"): cursor = positions[(cursor + 1)...].firstIndex { $0 == nil } ?? cursor
    case .char("p"): cursor = positions[..<cursor].lastIndex { $0 == nil } ?? 0
    case .char(" "):
      guard let pos = positions[safe: cursor] ?? nil else { return true }
      let line = diff.hunks[pos.hunk].lines[pos.line]
      guard line.kind == .added || line.kind == .removed else { return true }
      picked[pos.hunk, default: []].formSymmetricDifference([pos.line])
    case .char("s"), .char("u"):
      guard let hunk = (positions[safe: cursor] ?? nil)?.hunk ?? positions[(cursor + 1)...].first(where: { $0 != nil })??.hunk else { return true }
      let unstage = k == .char("u")
      guard unstage == change.staged else {
        ui.show(change.staged ? "Already staged: u unstages" : "Not staged yet: s stages")
        return true
      }
      let entry = repo.status.entries.first { $0.path == diff.path }
      guard (change.staged ? entry?.staged : entry?.unstaged) == .modified else {
        ui.show("Hunks and lines can only be staged on modified files: stage the whole file with space in the list")
        return true
      }
      let lines = picked[hunk].flatMap { $0.isEmpty ? nil : $0 }
      picked = [:]
      Task { await repo.apply(diff, hunk: hunk, lines: lines, unstage: unstage) }
    default: return false
    }
    return true
  }

  func hints(detail: Bool) -> [(key: String, label: String)] {
    detail
      ? [("j/k", "line"), ("n/p", "hunk"), ("space", "pick line"), ("s/u", "stage/unstage hunk or picked lines")]
      : [("space", "stage/unstage"), ("a/A", "all"), ("d", "discard"), ("c", "commit"), ("e", "amend")]
  }
}

extension Array {
  subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
