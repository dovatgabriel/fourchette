/// Columns a character takes in a terminal: 2 for East Asian wide characters and emoji, 0 for combining marks.
/// shortcut: a range table of the common wide blocks, not the full Unicode EastAsianWidth data.
public enum Width {
  public static func of(_ ch: Character) -> Int {
    guard let scalar = ch.unicodeScalars.first else { return 0 }
    if ch.unicodeScalars.count > 1, ch.unicodeScalars.contains(where: { $0.value == 0xFE0F || $0.properties.isEmojiPresentation }) { return 2 }
    let v = scalar.value
    if scalar.properties.generalCategory == .nonspacingMark || scalar.properties.generalCategory == .enclosingMark || v == 0x200B { return 0 }
    if scalar.properties.isEmojiPresentation { return 2 }
    switch v {
    case 0x1100...0x115F, 0x2E80...0x303E, 0x3041...0x33FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xA000...0xA4CF,
      0xAC00...0xD7A3, 0xF900...0xFAFF, 0xFE30...0xFE4F, 0xFF00...0xFF60, 0xFFE0...0xFFE6, 0x20000...0x3FFFD:
      return 2
    default:
      return 1
    }
  }

  public static func of(_ s: String) -> Int { s.reduce(0) { $0 + of($1) } }

  /// Cut to `width` columns, ending with "…" when something was cut.
  public static func truncate(_ s: String, to width: Int) -> String {
    guard width > 0 else { return "" }
    guard of(s) > width else { return s }
    var out = ""
    var used = 0
    for ch in s {
      let w = of(ch)
      if used + w > width - 1 { break }
      out.append(ch)
      used += w
    }
    return out + "…"
  }

  /// Splits `s` into lines of at most `width` columns, breaking at spaces when it can.
  public static func wrap(_ s: String, to width: Int) -> [String] {
    guard width > 0 else { return [] }
    var lines: [String] = []
    for paragraph in s.split(separator: "\n", omittingEmptySubsequences: false) {
      var line = ""
      var used = 0
      for word in paragraph.split(separator: " ", omittingEmptySubsequences: false).map(String.init) {
        let w = of(word)
        if used > 0 && used + 1 + w > width {
          lines.append(line)
          (line, used) = ("", 0)
        }
        if used > 0 {
          line += " "
          used += 1
        }
        var rest = word
        while of(rest) > width - used {
          var head = ""
          var hw = 0
          for ch in rest {
            if hw + of(ch) > width - used { break }
            head.append(ch)
            hw += of(ch)
          }
          if head.isEmpty { break }
          lines.append(line + head)
          rest.removeFirst(head.count)
          (line, used) = ("", 0)
        }
        line += rest
        used += of(rest)
      }
      lines.append(line)
    }
    return lines
  }
}
