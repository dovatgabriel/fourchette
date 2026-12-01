/// 24-bit color, or the terminal's own default.
public enum TermColor: Hashable, Sendable {
  case `default`
  case rgb(UInt8, UInt8, UInt8)

  public init(hex: UInt32) { self = .rgb(UInt8((hex >> 16) & 0xFF), UInt8((hex >> 8) & 0xFF), UInt8(hex & 0xFF)) }
}

public struct Style: Hashable, Sendable {
  public var fg: TermColor
  public var bg: TermColor
  public var bold: Bool
  public var dim: Bool
  public var underline: Bool
  public var reverse: Bool

  public init(fg: TermColor = .default, bg: TermColor = .default, bold: Bool = false, dim: Bool = false, underline: Bool = false, reverse: Bool = false) {
    (self.fg, self.bg, self.bold, self.dim, self.underline, self.reverse) = (fg, bg, bold, dim, underline, reverse)
  }

  public static let plain = Style()

  public func with(fg: TermColor? = nil, bg: TermColor? = nil, bold: Bool? = nil) -> Style {
    var s = self
    if let fg { s.fg = fg }
    if let bg { s.bg = bg }
    if let bold { s.bold = bold }
    return s
  }
}

public struct Rect: Hashable, Sendable {
  public var x, y, width, height: Int
  public init(x: Int, y: Int, width: Int, height: Int) { (self.x, self.y, self.width, self.height) = (x, y, max(0, width), max(0, height)) }

  public var maxX: Int { x + width }
  public var maxY: Int { y + height }

  /// Splits off `width` columns on the left; the rest goes right.
  public func splitLeft(_ width: Int) -> (Rect, Rect) {
    let w = min(max(0, width), self.width)
    return (Rect(x: x, y: y, width: w, height: height), Rect(x: x + w, y: y, width: self.width - w, height: height))
  }

  /// Splits off `height` rows at the top; the rest goes below.
  public func splitTop(_ height: Int) -> (Rect, Rect) {
    let h = min(max(0, height), self.height)
    return (Rect(x: x, y: y, width: width, height: h), Rect(x: x, y: y + h, width: width, height: self.height - h))
  }

  public func inset(_ dx: Int, _ dy: Int = 0) -> Rect { Rect(x: x + dx, y: y + dy, width: width - 2 * dx, height: height - 2 * dy) }
}

/// One frame of the screen: a grid of styled cells. A wide character fills its cell and blanks the next one.
public struct Canvas: Equatable, Sendable {
  public struct Cell: Equatable, Sendable {
    public var char: Character
    public var style: Style
    /// The right half of a wide character: drawn by the cell before it.
    public var continuation: Bool
  }

  public let width: Int
  public let height: Int
  public private(set) var cells: [Cell]

  public init(width: Int, height: Int, style: Style = .plain) {
    self.width = max(0, width)
    self.height = max(0, height)
    cells = Array(repeating: Cell(char: " ", style: style, continuation: false), count: self.width * self.height)
  }

  public subscript(x: Int, y: Int) -> Cell { cells[y * width + x] }

  /// The characters only, one line per row: for snapshots and tests.
  public var text: String {
    (0..<height).map { y in String((0..<width).compactMap { x in self[x, y].continuation ? nil : self[x, y].char }) }
      .joined(separator: "\n")
  }

  public mutating func fill(_ rect: Rect, style: Style) {
    for y in max(0, rect.y)..<min(height, rect.maxY) {
      for x in max(0, rect.x)..<min(width, rect.maxX) { cells[y * width + x] = Cell(char: " ", style: style, continuation: false) }
    }
  }

  /// Writes `text` from (x, y), cut at `limit` columns (and the canvas edge). Returns the columns used.
  /// Control characters and tabs become spaces so nothing can move the cursor.
  @discardableResult
  public mutating func put(_ text: String, x: Int, y: Int, style: Style, limit: Int? = nil) -> Int {
    guard y >= 0, y < height, x < width else { return 0 }
    let end = min(width, limit.map { x + max(0, $0) } ?? width)
    var col = x
    for raw in text {
      let ch: Character = raw.isASCII && (raw.asciiValue ?? 32) < 32 ? " " : raw
      let w = Width.of(ch)
      if w == 0 { continue }
      if col + w > end { break }
      if col >= 0 {
        cells[y * width + col] = Cell(char: ch, style: style, continuation: false)
        if w == 2 { cells[y * width + col + 1] = Cell(char: " ", style: style, continuation: true) }
      }
      col += w
    }
    return max(0, col - x)
  }

  /// Text that may be wider than `width`: cut with an ellipsis, padded with the style's background otherwise.
  @discardableResult
  public mutating func line(_ text: String, in rect: Rect, row: Int, style: Style, align right: Bool = false) -> Int {
    let shown = Width.truncate(text, to: rect.width)
    let w = Width.of(shown)
    return put(shown, x: right ? rect.maxX - w : rect.x, y: rect.y + row, style: style, limit: rect.width)
  }

  public mutating func hline(_ y: Int, from x: Int, to maxX: Int, style: Style, char: Character = "─") {
    for c in max(0, x)..<min(width, maxX) { put(String(char), x: c, y: y, style: style) }
  }

  public mutating func vline(_ x: Int, from y: Int, to maxY: Int, style: Style, char: Character = "│") {
    for r in max(0, y)..<min(height, maxY) { put(String(char), x: x, y: r, style: style) }
  }
}
