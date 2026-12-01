/// Turns canvases into the escape sequences that bring the screen from one to the next: only changed rows are sent.
public enum Renderer {
  public static func diff(from old: Canvas?, to new: Canvas) -> String {
    var out = ""
    let full = old == nil || old!.width != new.width || old!.height != new.height
    if full { out += "\u{1B}[0m\u{1B}[2J" }
    for y in 0..<new.height {
      if !full, let old, (0..<new.width).allSatisfy({ old[$0, y] == new[$0, y] }) { continue }
      out += "\u{1B}[\(y + 1);1H"
      var current: Style?
      for x in 0..<new.width {
        let cell = new[x, y]
        if cell.continuation { continue }
        if cell.style != current {
          out += sgr(cell.style)
          current = cell.style
        }
        out.append(cell.char)
      }
    }
    return out + "\u{1B}[0m"
  }

  static func sgr(_ s: Style) -> String {
    var codes = ["0"]
    if s.bold { codes.append("1") }
    if s.dim { codes.append("2") }
    if s.underline { codes.append("4") }
    if s.reverse { codes.append("7") }
    if case .rgb(let r, let g, let b) = s.fg { codes.append("38;2;\(r);\(g);\(b)") }
    if case .rgb(let r, let g, let b) = s.bg { codes.append("48;2;\(r);\(g);\(b)") }
    return "\u{1B}[" + codes.joined(separator: ";") + "m"
  }
}
