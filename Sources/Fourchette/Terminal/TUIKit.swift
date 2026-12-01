import Foundation
import GitKit
import TerminalKit

/// The app's dark palette in terminal colors. The background stays the terminal's own.
enum Palette {
  static let text = Style(fg: TermColor(hex: 0xECECEF))
  static let secondary = Style(fg: TermColor(hex: 0xA3A3AB))
  static let tertiary = Style(fg: TermColor(hex: 0x8F8F98))
  static let accent = Style(fg: TermColor(hex: 0x7AA2F7))
  static let green = Style(fg: TermColor(hex: 0x7FCB9A))
  static let red = Style(fg: TermColor(hex: 0xE89494))
  static let yellow = Style(fg: TermColor(hex: 0xCDB98F))
  static let purple = Style(fg: TermColor(hex: 0xB9A8DE))
  static let selection = TermColor(hex: 0x2A2B33)
  static let panel = TermColor(hex: 0x1B1B1E)
  static let addedBg = TermColor(hex: 0x1D2E23)
  static let removedBg = TermColor(hex: 0x35211F)
  static let lanes: [UInt32] = [0x8AA4C8, 0x93B48A, 0xC9A66B, 0xC48DA2, 0x8EBFB8, 0xA89BC9, 0xC99A7E, 0x9AA5B1]

  static func lane(_ i: Int) -> Style { Style(fg: TermColor(hex: lanes[i % lanes.count])) }

  static func ci(_ status: CIStatus) -> Style {
    switch status {
    case .success: green
    case .failed: red
    case .running: accent
    case .pending: yellow
    default: tertiary
    }
  }

  static func ciSymbol(_ status: CIStatus) -> String {
    switch status {
    case .success: "✓"
    case .failed: "✗"
    case .running: "●"
    case .pending: "◷"
    case .canceled: "⊘"
    case .skipped: "»"
    case .manual: "⚙"
    }
  }
}

struct Span {
  var text: String
  var style: Style
  init(_ text: String, _ style: Style = Palette.text) { (self.text, self.style) = (text, style) }
}

typealias Line = [Span]

extension Canvas {
  /// Draws spans left to right in one row of `rect`, cut at its right edge. `bg` paints the whole row first.
  mutating func draw(_ line: Line, in rect: Rect, row: Int, bg: TermColor? = nil) {
    guard row >= 0, row < rect.height else { return }
    if let bg { fill(Rect(x: rect.x, y: rect.y + row, width: rect.width, height: 1), style: Style(bg: bg)) }
    var x = rect.x
    let total = line.reduce(0) { $0 + Width.of($1.text) }
    for span in line {
      let room = rect.maxX - x
      guard room > 0 else { break }
      var style = span.style
      if let bg { style.bg = bg }
      let text = total > rect.width && Width.of(span.text) > room ? Width.truncate(span.text, to: room) : span.text
      x += put(text, x: x, y: rect.y + row, style: style, limit: room)
    }
  }

  /// A title row: bold text, a rule to the right edge.
  mutating func title(_ text: String, in rect: Rect, row: Int, focused: Bool) {
    let style = focused ? Palette.accent.with(bold: true) : Palette.secondary.with(bold: true)
    let w = put(" \(text) ", x: rect.x, y: rect.y + row, style: style, limit: rect.width)
    hline(rect.y + row, from: rect.x + w, to: rect.maxX, style: Palette.tertiary)
  }
}

/// Selection and scroll position of a list.
struct ListState {
  var index = 0
  var top = 0

  mutating func clamp(_ count: Int) {
    index = count == 0 ? 0 : min(max(0, index), count - 1)
  }

  /// Keeps the selection on screen.
  mutating func scroll(height: Int) {
    guard height > 0 else { return }
    if index < top { top = index }
    if index >= top + height { top = index - height + 1 }
    top = max(0, top)
  }

  /// Arrow keys, j/k, page keys, g/G. Returns whether the key moved the selection.
  mutating func handle(_ key: Key, count: Int, page: Int) -> Bool {
    let before = index
    switch key {
    case .up, .char("k"): index -= 1
    case .down, .char("j"): index += 1
    case .pageUp, .ctrl("b"): index -= max(1, page)
    case .pageDown, .ctrl("f"): index += max(1, page)
    case .home, .char("g"): index = 0
    case .end, .char("G"): index = count - 1
    default: return false
    }
    clamp(count)
    return index != before || [.home, .end, .char("g"), .char("G")].contains(key)
  }
}

/// Scroll position of text longer than its pane.
struct ScrollState {
  var top = 0

  mutating func handle(_ key: Key, total: Int, height: Int) -> Bool {
    let maxTop = max(0, total - height)
    switch key {
    case .up, .char("k"): top -= 1
    case .down, .char("j"): top += 1
    case .pageUp, .ctrl("b"), .ctrl("u"): top -= max(1, height - 2)
    case .pageDown, .ctrl("f"), .ctrl("d"), .char(" "): top += max(1, height - 2)
    case .home, .char("g"): top = 0
    case .end, .char("G"): top = maxTop
    default: return false
    }
    top = min(max(0, top), maxTop)
    return true
  }
}

enum Draw {
  /// A list with the selected row highlighted, scrolled to keep it visible.
  static func list(_ c: inout Canvas, _ rect: Rect, count: Int, state: inout ListState, focused: Bool, row: (Int) -> Line) {
    state.clamp(count)
    state.scroll(height: rect.height)
    for i in 0..<rect.height {
      let index = state.top + i
      guard index < count else { break }
      let selected = index == state.index
      c.draw(row(index), in: rect, row: i, bg: selected ? (focused ? Palette.selection : Palette.panel) : nil)
    }
  }

  static func lines(_ c: inout Canvas, _ rect: Rect, _ lines: [Line], scroll: inout ScrollState) {
    scroll.top = min(scroll.top, max(0, lines.count - rect.height))
    for i in 0..<rect.height where scroll.top + i < lines.count {
      c.draw(lines[scroll.top + i], in: rect, row: i)
    }
  }

  static func centered(_ c: inout Canvas, _ rect: Rect, _ text: String, style: Style = Palette.tertiary) {
    let shown = Width.truncate(text, to: rect.width - 2)
    c.put(shown, x: rect.x + max(0, (rect.width - Width.of(shown)) / 2), y: rect.y + rect.height / 2, style: style)
  }
}

/// Unified diff as styled lines: hunk headers dim, additions green, removals red, both line numbers.
enum DiffText {
  static func lines(_ file: FileDiff, picked: [Int: Set<Int>] = [:], cursor: (hunk: Int, line: Int)? = nil) -> [Line] {
    if file.isBinary { return [[Span("Binary file", Palette.tertiary)]] }
    if file.hunks.isEmpty { return [[Span("No content changes", Palette.tertiary)]] }
    var out: [Line] = []
    for (h, hunk) in file.hunks.enumerated() {
      out.append([Span(hunk.header, Palette.purple)])
      for (i, line) in hunk.lines.enumerated() {
        let number = { (n: Int?) in n.map { String($0).leftPad(4) } ?? "    " }
        let (sign, style): (String, Style) =
          switch line.kind {
          case .added: ("+", Palette.green)
          case .removed: ("-", Palette.red)
          case .context: (" ", Palette.secondary)
          case .noNewline: ("\\", Palette.tertiary)
          }
        let mark = picked[h]?.contains(i) == true ? "▌" : cursor.map { $0 == (h, i) } == true ? "›" : " "
        out.append([
          Span(mark, Palette.accent), Span(number(line.oldLine) + " " + number(line.newLine) + " ", Palette.tertiary),
          Span(sign + line.text.replacingOccurrences(of: "\t", with: "    "), style),
        ])
      }
    }
    return out
  }
}

/// Markdown descriptions and comments as wrapped, styled lines.
enum MarkdownText {
  static func lines(_ text: String, width: Int) -> [Line] {
    var out: [Line] = []
    for block in MarkdownBlock.parse(text) {
      switch block {
      case .heading(_, let s): out += wrap(s, width, Palette.text.with(bold: true))
      case .item(let s): out += wrap(s, width, Palette.text, first: "• ", rest: "  ")
      case .task(let done, let s): out += wrap(s, width, Palette.text, first: done ? "☑ " : "☐ ", rest: "  ")
      case .quote(let s): out += wrap(s, width, Palette.secondary, first: "│ ", rest: "│ ")
      case .code(let s): out += s.split(separator: "\n", omittingEmptySubsequences: false).map { [Span("  " + $0, Palette.yellow)] }
      case .paragraph(let s): out += wrap(s, width, Palette.text)
      }
    }
    return out
  }

  /// Inline markdown made plain: `code` kept with its backticks dropped, **bold** and links reduced to their text.
  static func plain(_ s: String) -> String {
    s.replacingOccurrences(of: #"\[([^\]]+)\]\([^)]+\)"#, with: "$1", options: .regularExpression)
      .replacingOccurrences(of: "**", with: "")
      .replacingOccurrences(of: "`", with: "")
  }

  private static func wrap(_ s: String, _ width: Int, _ style: Style, first: String = "", rest: String = "") -> [Line] {
    Width.wrap(plain(s), to: max(10, width - Width.of(first))).enumerated().map { i, line in
      [Span(i == 0 ? first : rest, Palette.tertiary), Span(line, style)]
    }
  }
}

extension String {
  func leftPad(_ width: Int) -> String {
    let w = Width.of(self)
    return w >= width ? self : String(repeating: " ", count: width - w) + self
  }

  func rightPad(_ width: Int) -> String {
    let w = Width.of(self)
    return w >= width ? Width.truncate(self, to: width) : self + String(repeating: " ", count: width - w)
  }
}
