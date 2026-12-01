import Foundation

/// Markdown split into the blocks a comment shows: headings, list items, quotes, fenced code, paragraphs.
/// shortcut: no tables, images or nested lists; they stay paragraphs. A full parser would need a dependency.
public enum MarkdownBlock: Hashable, Sendable {
  case heading(Int, String), item(String), task(done: Bool, String), quote(String), code(String), paragraph(String)

  public static func parse(_ text: String) -> [MarkdownBlock] {
    var blocks: [MarkdownBlock] = []
    var paragraph: [String] = []
    var code: [String]?
    func flush() {
      if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: "\n"))) }
      paragraph = []
    }
    for raw in withoutHTMLComments(text.replacingOccurrences(of: "\r\n", with: "\n")).split(separator: "\n", omittingEmptySubsequences: false) {
      let line = String(raw)
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      if trimmed.hasPrefix("```") {
        if let lines = code {
          blocks.append(.code(lines.joined(separator: "\n")))
          code = nil
        } else {
          flush()
          code = []
        }
      } else if code != nil {
        code?.append(line)
      } else if trimmed.isEmpty {
        flush()
      } else if let hashes = trimmed.firstIndex(where: { $0 != "#" }), hashes != trimmed.startIndex,
           trimmed[hashes] == " ", trimmed.distance(from: trimmed.startIndex, to: hashes) <= 6 {
        flush()
        blocks.append(.heading(trimmed.distance(from: trimmed.startIndex, to: hashes), String(trimmed[hashes...].dropFirst())))
      } else if let marker = ["- ", "* ", "+ "].first(where: trimmed.hasPrefix) {
        flush()
        let text = String(trimmed.dropFirst(marker.count))
        if let box = ["[ ] ", "[x] ", "[X] "].first(where: text.hasPrefix) {
          blocks.append(.task(done: box != "[ ] ", String(text.dropFirst(box.count))))
        } else {
          blocks.append(.item(text))
        }
      } else if trimmed.hasPrefix(">") {
        flush()
        blocks.append(.quote(String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)))
      } else {
        paragraph.append(line)
      }
    }
    flush()
    if let code { blocks.append(.code(code.joined(separator: "\n"))) }
    return blocks
  }

  /// Forges hide HTML comments (bots leave them in descriptions), except inside fenced code.
  static func withoutHTMLComments(_ text: String) -> String {
    var out: [String] = []
    var prose: [String] = []
    var inFence = false
    func flushProse() {
      guard !prose.isEmpty else { return }
      out.append(prose.joined(separator: "\n").replacingOccurrences(of: "<!--[\\s\\S]*?-->", with: "", options: .regularExpression))
      prose = []
    }
    for line in text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
      if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
        flushProse()
        inFence.toggle()
        out.append(line)
      } else if inFence {
        out.append(line)
      } else {
        prose.append(line)
      }
    }
    flushProse()
    return out.joined(separator: "\n")
  }
}
