import GitKit
import SwiftUI

/// Stages or unstages from the diff: a whole hunk, or only the lines picked in it.
struct HunkAction {
  let verb: String
  let perform: (_ hunk: Int, _ lines: Set<Int>?) -> Void
}

/// Unified or side-by-side diff of one file. Large files start folded.
struct DiffView: View {
  @Environment(\.theme) private var theme
  let file: FileDiff
  var hunkAction: HunkAction? = nil
  var folds = true
  /// Extra content under a line of the new version, e.g. review comments.
  var accessory: ((DiffLine) -> AnyView?)? = nil
  @AppStorage("diffSplit") private var split = false
  @State private var expanded = false
  /// Lines picked for partial staging, by hunk. Clicking a changed line in the unified view toggles it.
  @State private var picked: [Int: Set<Int>] = [:]
  @State private var viewport: CGFloat = 400

  static let foldThreshold = 400

  var body: some View {
    let lineCount = file.hunks.reduce(0) { $0 + $1.lines.count }
    VStack(alignment: .leading, spacing: theme.s2) {
      HStack(spacing: theme.s4) {
        Text(file.path).font(theme.code).foregroundStyle(theme.textSecondary)
          .lineLimit(1).truncationMode(.head).textSelection(.enabled)
        Spacer(minLength: 0)
        HStack(spacing: theme.s3) {
          toggle("Unified", on: !split) { split = false }.help("Old and new lines in one column")
          toggle("Split", on: split) { split = true }.help("Old version left, new version right")
        }
      }
      .font(theme.small)

      if file.isBinary {
        note("Binary file")
      } else if file.hunks.isEmpty {
        note(file.change.kind == .renamed ? "Renamed without changes" : "No content changes")
      } else if folds && lineCount > Self.foldThreshold && !expanded {
        VStack(alignment: .leading, spacing: theme.s2) {
          note("Large diff · \(lineCount.formatted()) lines")
          TextButton(title: "Show diff") { withAnimation(theme.appear) { expanded = true } }
        }
      } else {
        ScrollView(.horizontal) {
          LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(Array(file.hunks.enumerated()), id: \.offset) { h, hunk in
              HStack(spacing: theme.s3) {
                Text(hunk.header).font(theme.codeSmall).foregroundStyle(theme.textTertiary)
                if let hunkAction { hunkButton(hunkAction, hunk: h) }
              }
              .padding(.leading, split ? theme.s3 : 92).padding(.vertical, theme.s1)
              if split {
                // Row ids carry the hunk: bare offsets repeat across hunks and the lazy stack then drops a row.
                ForEach(Array(SplitRow.pair(hunk.lines).enumerated()).map { (id: "\(h)-\($0.offset)", row: $0.element) }, id: \.id) { _, row in
                  // Exactly half each, so the right column never runs past the pane; long lines clip inside their side.
                  SplitLine(row: row, path: file.path, sideWidth: viewport / 2)
                  if let line = row.right, let extra = accessory?(line) { extra.frame(maxWidth: viewport, alignment: .leading) }
                }
              } else {
                ForEach(Array(hunk.lines.enumerated()).map { (id: "\(h)-\($0.offset)", index: $0.offset, line: $0.element) }, id: \.id) { _, i, line in
                  UnifiedLine(line: line, path: file.path, picked: picked[h]?.contains(i) == true)
                    .onTapGesture {
                      guard hunkAction != nil, line.kind == .added || line.kind == .removed else { return }
                      picked[h, default: []].formSymmetricDifference([i])
                    }
                  if let extra = accessory?(line) { extra.frame(maxWidth: viewport, alignment: .leading) }
                }
              }
            }
          }
          .padding(.vertical, theme.s1)
          // Not while lines can be picked: selectable text swallows the click that picks a line.
          .selectable(hunkAction == nil)
          // At least as wide as the viewport so line tints span the whole row.
          .frame(minWidth: viewport, alignment: .leading)
        }
        .onGeometryChange(for: CGFloat.self) {
          $0.size.width
        } action: {
          viewport = $0
        }
        .background(theme.surface, in: RoundedRectangle(cornerRadius: theme.radius))
      }
    }
    .onChange(of: file) { picked = [:] }
  }

  private func hunkButton(_ action: HunkAction, hunk: Int) -> some View {
    let lines = picked[hunk] ?? []
    let title = lines.isEmpty ? "\(action.verb) Hunk" : "\(action.verb) \(lines.count == 1 ? "Line" : "\(lines.count) Lines")"
    return Button(title) {
      action.perform(hunk, lines.isEmpty ? nil : lines)
      picked = [:]
    }
    .buttonStyle(.plain).font(theme.small).foregroundStyle(theme.accent)
    .help(lines.isEmpty ? "Click changed lines to pick only some of them" : "")
  }

  private func toggle(_ title: String, on: Bool, action: @escaping () -> Void) -> some View {
    Button(title, action: action).buttonStyle(.plain)
      .foregroundStyle(on ? theme.textPrimary : theme.textTertiary)
      .accessibilityAddTraits(on ? .isSelected : [])
  }

  private func note(_ s: String) -> some View {
    Text(s).font(theme.small).foregroundStyle(theme.textTertiary)
      .padding(theme.s3).frame(maxWidth: .infinity, alignment: .leading)
      .background(theme.surface, in: RoundedRectangle(cornerRadius: theme.radius))
  }
}

extension View {
  @ViewBuilder fileprivate func selectable(_ on: Bool) -> some View {
    if on { textSelection(.enabled) } else { self }
  }
}

private struct UnifiedLine: View {
  @Environment(\.theme) private var theme
  let line: DiffLine
  let path: String
  var picked = false

  var body: some View {
    if line.kind == .noNewline {
      Text("No newline at end of file").font(theme.codeSmall).foregroundStyle(theme.textTertiary)
        .padding(.leading, 92).frame(height: theme.codeLineHeight * 0.8)
    } else {
      content
    }
  }

  private var content: some View {
    HStack(spacing: 0) {
      number(line.oldLine)
      number(line.newLine)
      Text(sign).foregroundStyle(signColor).frame(width: 20)
      Highlighter.text(line.text, path: path, theme: theme, dim: line.kind == .noNewline)
        .fixedSize()
        .padding(.trailing, theme.s4)
    }
    .font(theme.code)
    .frame(height: theme.codeLineHeight)
    .frame(maxWidth: .infinity, alignment: .leading)
    // An explicit Rectangle: a bare color takes the container's rounded shape, which splits a run of lines into pills.
    .background(background, in: Rectangle())
    .overlay(alignment: .leading) {
      if picked { Rectangle().fill(theme.accent).frame(width: 3) }
    }
    .contentShape(Rectangle())
  }

  private func number(_ n: Int?) -> some View {
    Text(n.map(String.init) ?? "").foregroundStyle(theme.lineNumber).frame(
      width: 36, alignment: .trailing)
  }

  private var sign: String {
    switch line.kind {
    case .added: "+"
    case .removed: "−"
    default: ""
    }
  }
  private var signColor: Color { line.kind == .added ? theme.diffAddedText : theme.diffRemovedText }
  private var background: Color {
    switch line.kind {
    case .added: theme.diffAdded
    case .removed: theme.diffRemoved
    default: .clear
    }
  }
}

/// One side-by-side row: a removed line facing its replacement, or context on both sides.
struct SplitRow {
  var left: DiffLine?
  var right: DiffLine?

  /// Pairs each run of removals with the following run of additions, line by line.
  static func pair(_ lines: [DiffLine]) -> [SplitRow] {
    var rows: [SplitRow] = []
    var removed: [DiffLine] = []
    var added: [DiffLine] = []
    func flush() {
      for i in 0..<max(removed.count, added.count) {
        rows.append(
          SplitRow(
            left: i < removed.count ? removed[i] : nil, right: i < added.count ? added[i] : nil))
      }
      removed = []
      added = []
    }
    for l in lines {
      switch l.kind {
      case .removed:
        if !added.isEmpty { flush() }
        removed.append(l)
      case .added: added.append(l)
      case .context:
        flush()
        rows.append(SplitRow(left: l, right: l))
      case .noNewline: break
      }
    }
    flush()
    return rows
  }
}

private struct SplitLine: View {
  @Environment(\.theme) private var theme
  let row: SplitRow
  let path: String
  let sideWidth: CGFloat

  var body: some View {
    HStack(spacing: 0) {
      side(row.left, number: row.left?.oldLine)
      side(row.right, number: row.right?.newLine)
    }
    .font(theme.code)
    .frame(height: theme.codeLineHeight)
  }

  private func side(_ line: DiffLine?, number: Int?) -> some View {
    HStack(spacing: 0) {
      Text(number.map(String.init) ?? "").foregroundStyle(theme.lineNumber).frame(
        width: 36, alignment: .trailing
      )
      .padding(.trailing, theme.s2)
      if let line { Highlighter.text(line.text, path: path, theme: theme) }
      Spacer(minLength: 0)
    }
    .frame(width: sideWidth, alignment: .leading)
    .clipped()
    .background(
      line?.kind == .added ? theme.diffAdded : line?.kind == .removed ? theme.diffRemoved : .clear, in: Rectangle())
  }
}

/// Light syntax tinting: keywords, strings and comments only. Deliberately not a parser.
enum Highlighter {
  private static let keywords: Set<String> = [
    "func", "let", "var", "if", "else", "guard", "return", "switch", "case", "default", "for",
    "while", "in",
    "struct", "class", "enum", "protocol", "extension", "import", "public", "private", "static",
    "throw", "throws",
    "try", "await", "async", "self", "nil", "true", "false", "def", "fn", "const", "function",
    "export", "from",
    "type", "interface", "impl", "pub", "use", "mut", "match", "package", "new", "this", "null",
    "None", "True",
    "False", "elif", "except", "finally", "catch", "with", "yield", "lambda", "break", "continue",
    "do",
  ]

  static func commentPrefix(for path: String) -> String {
    switch (path as NSString).pathExtension.lowercased() {
    case "py", "rb", "sh", "zsh", "bash", "yml", "yaml", "toml", "r", "pl", "conf", "dockerfile",
      "mk":
      "#"
    case "sql", "lua", "hs": "--"
    default: "//"
    }
  }

  static func text(_ s: String, path: String, theme: Theme, dim: Bool = false) -> Text {
    let s = s.hasSuffix("\r") ? String(s.dropLast()) : s
    var out = AttributedString(s)
    out.foregroundColor = dim ? theme.textTertiary : theme.textPrimary
    guard !dim else { return Text(out) }
    let comment = commentPrefix(for: path)
    func tint(_ r: Range<String.Index>, _ color: Color) {
      guard let lo = AttributedString.Index(r.lowerBound, within: out),
        let hi = AttributedString.Index(r.upperBound, within: out)
      else { return }
      out[lo..<hi].foregroundColor = color
    }
    var i = s.startIndex
    while i < s.endIndex {
      let c = s[i]
      if s[i...].hasPrefix(comment) {
        tint(i..<s.endIndex, theme.synComment)
        break
      }
      if c == "\"" || c == "'" {
        var j = s.index(after: i)
        while j < s.endIndex, s[j] != c {
          j = s.index(after: s[j] == "\\" && s.index(after: j) < s.endIndex ? s.index(after: j) : j)
        }
        let end = j < s.endIndex ? s.index(after: j) : j
        tint(i..<end, theme.synString)
        i = end
        continue
      }
      if c.isLetter || c == "_" {
        var j = i
        while j < s.endIndex, s[j].isLetter || s[j].isNumber || s[j] == "_" {
          j = s.index(after: j)
        }
        if keywords.contains(String(s[i..<j])) { tint(i..<j, theme.synKeyword) }
        i = j
        continue
      }
      i = s.index(after: i)
    }
    return Text(out)
  }
}
