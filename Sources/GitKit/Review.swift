import Foundation

/// Ordered so a sort puts bugs first.
public enum ReviewSeverity: String, Codable, Comparable, CaseIterable, Sendable {
  case info = "INFO", suggestion = "SUGGESTION", warning = "WARNING", bug = "BUG"

  private var rank: Int { Self.allCases.firstIndex(of: self) ?? 0 }
  public static func < (a: ReviewSeverity, b: ReviewSeverity) -> Bool { a.rank < b.rank }
}

/// One finding. Lines are 1-based in the new version of the file; 0...0 means the whole file.
public struct ReviewComment: Identifiable, Hashable, Sendable {
  public let id: UUID
  public let filePath: String
  public var startLine: Int
  public var endLine: Int
  public let severity: ReviewSeverity
  public let category: String
  public let title: String
  public let message: String
  /// The model's copy of lines startLine...endLine, used to find them again if numbers drift.
  public let originalSnippet: String
  public let suggestion: String?

  public var isFileLevel: Bool { startLine == 0 }
  public var canApply: Bool { suggestion != nil && !isFileLevel }

  public init(
    id: UUID = UUID(), filePath: String, startLine: Int, endLine: Int, severity: ReviewSeverity, category: String,
    title: String, message: String, originalSnippet: String, suggestion: String?
  ) {
    self.id = id
    self.filePath = filePath
    self.startLine = startLine
    self.endLine = endLine
    self.severity = severity
    self.category = category
    self.title = title
    self.message = message
    self.originalSnippet = originalSnippet
    self.suggestion = suggestion
  }
}

extension ReviewComment {
  static let maxCommitSubject = 72

  /// The comment as a request to paste into a coding agent that already has the repository open.
  public var prompt: String {
    let place = isFileLevel ? filePath : startLine == endLine ? "\(filePath):\(startLine)" : "\(filePath):\(startLine)-\(endLine)"
    var text = "Review comment on \(place) (\(severity.rawValue.lowercased())): \(title.isEmpty ? category : title)\n\n\(message)"
    if let suggestion { text += "\n\nSuggested change:\n```\n\(suggestion)\n```" }
    return text + "\n\nCheck it against the code and fix it if it holds."
  }

  /// "fix: a, b and c" ("refactor:" when no bug was fixed), cut to fit a commit subject line.
  public static func commitSubject(fixes titles: [String], fixesBug: Bool) -> String {
    let prefix = fixesBug ? "fix: " : "refactor: "
    let list =
      titles.count > 1
      ? titles.dropLast().joined(separator: ", ") + " and " + (titles.last ?? "") : titles.first ?? "apply review fixes"
    let subject = prefix + list
    return subject.count <= maxCommitSubject ? subject : String(subject.prefix(maxCommitSubject - 1)) + "…"
  }
}

extension ReviewComment {
  /// Comments a diff can't carry under one of its lines: whole-file ones, and ones whose last line it doesn't show
  /// (the model sees whole files, the diff only the changes and a little context). No diff: all of them.
  public static func outside(_ diff: FileDiff?, _ comments: [ReviewComment]) -> [ReviewComment] {
    guard let diff else { return comments }
    let shown = Set(diff.hunks.flatMap { $0.lines.compactMap(\.newLine) })
    return comments.filter { $0.isFileLevel || !shown.contains($0.endLine) }
  }
}

extension FileDiff {
  /// Only the diff lines within `context` lines of a comment, regrouped into hunks: a new or rewritten file would
  /// otherwise show whole. A removed line counts as sitting where the next line of the new version is.
  public func excerpt(around comments: [ReviewComment], context: Int = 3) -> FileDiff {
    let ranges = comments.filter { !$0.isFileLevel }.map { ($0.startLine - context)...($0.endLine + context) }
    let hunks = hunks.flatMap { hunk -> [DiffHunk] in
      var anchors = [Int](repeating: 0, count: hunk.lines.count)
      var next = hunk.newStart + hunk.newCount
      for (i, line) in hunk.lines.enumerated().reversed() {
        if let n = line.newLine { next = n }
        anchors[i] = next
      }
      var kept: [[DiffLine]] = []
      var previousKept = false
      for (i, line) in hunk.lines.enumerated() {
        let keep = line.kind == .noNewline ? previousKept : ranges.contains { $0.contains(anchors[i]) }
        if keep { previousKept ? kept[kept.count - 1].append(line) : kept.append([line]) }
        previousKept = keep
      }
      return kept.map(DiffHunk.init(lines:))
    }
    return FileDiff(change: change, isBinary: isBinary, hunks: hunks)
  }
}

extension DiffHunk {
  /// A hunk made of a run of another hunk's lines, with its header recomputed.
  init(lines: [DiffLine]) {
    let old = lines.compactMap(\.oldLine)
    let new = lines.compactMap(\.newLine)
    let oldStart = old.first ?? max((lines.first?.newLine ?? 1) - 1, 0)
    let newStart = new.first ?? max((lines.first?.oldLine ?? 1) - 1, 0)
    self.init(
      header: "@@ -\(oldStart),\(old.count) +\(newStart),\(new.count) @@", oldStart: oldStart, oldCount: old.count,
      newStart: newStart, newCount: new.count, lines: lines)
  }
}

public struct ReviewResult: Hashable, Sendable {
  public let summary: String
  public var comments: [ReviewComment]
}

/// Which changed files may be sent for review: no binaries, lockfiles, secrets, generated or vendored code.
public enum ReviewFilter {
  static let lockfiles: Set<String> = [
    "package-lock.json", "yarn.lock", "pnpm-lock.yaml", "bun.lockb", "cargo.lock", "gemfile.lock", "poetry.lock",
    "composer.lock", "gradle.lockfile", "go.sum", "podfile.lock", "package.resolved",
  ]
  static let secretNames: Set<String> = [".env", "id_rsa", "id_ed25519", "local.properties"]
  static let secretExtensions: Set<String> = ["pem", "key", "p12", "jks", "keystore", "mobileprovision"]
  static let generatedSuffixes = [
    ".min.js", ".min.css", ".map", ".pb.go", ".g.dart", ".generated.kt", ".generated.swift", ".pbxproj",
  ]
  static let mediaExtensions: Set<String> = [
    "png", "jpg", "jpeg", "gif", "webp", "ico", "icns", "svg", "pdf", "ttf", "otf", "woff", "woff2", "mp3", "wav", "mp4",
    "mov", "zip", "gz", "psd", "sketch", "fig", "glb", "obj", "car",
  ]
  static let ignoredDirectories: Set<String> = [
    "build", "dist", "node_modules", ".gradle", "generated", "vendor", "pods", ".build", "deriveddata",
  ]

  /// Read deny rules for the model's own file tools, so it can't open what the diff never sends.
  public static let secretReadRules = [
    "Read(**/.env)", "Read(**/.env.*)", "Read(**/id_rsa)", "Read(**/id_ed25519)", "Read(**/local.properties)",
  ] + secretExtensions.sorted().map { "Read(**/*.\($0))" }

  public static func isReviewable(_ path: String) -> Bool {
    let lower = path.lowercased()
    let components = lower.split(separator: "/")
    let name = String(components.last ?? "")
    let ext = (name as NSString).pathExtension
    if components.dropLast().contains(where: { ignoredDirectories.contains(String($0)) }) { return false }
    if lockfiles.contains(name) || secretNames.contains(name) || name.hasPrefix(".env.") { return false }
    if secretExtensions.contains(ext) || mediaExtensions.contains(ext) { return false }
    return !generatedSuffixes.contains { lower.hasSuffix($0) }
  }
}

/// Finding a comment's lines again in the current file, and applying its suggestion there.
public enum ReviewAnchoring {
  public enum ApplyError: Error, Equatable, LocalizedError {
    case nothingToApply, snippetNotFound

    public var errorDescription: String? {
      switch self {
      case .nothingToApply: "This comment has no suggestion to apply."
      case .snippetNotFound: "The lines this suggestion replaces have changed since the review."
      }
    }
  }

  /// Trimmed lines without leading or trailing blank ones: whitespace drift must not lose an anchor.
  static func normalized(_ snippet: String) -> [String] {
    var lines = snippet.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false)
      .map { $0.trimmingCharacters(in: .whitespaces) }
    while lines.first?.isEmpty == true { lines.removeFirst() }
    while lines.last?.isEmpty == true { lines.removeLast() }
    return lines
  }

  /// 0-based index where `snippet` starts in `lines`: the stated position if it matches there, else the nearest match.
  static func find(_ snippet: [String], in lines: [String], near hint: Int) -> Int? {
    guard !snippet.isEmpty, snippet.count <= lines.count else { return nil }
    let trimmed = lines.map { $0.trimmingCharacters(in: .whitespaces) }
    func matches(at i: Int) -> Bool { Array(trimmed[i..<(i + snippet.count)]) == snippet }
    let candidates = 0...(lines.count - snippet.count)
    if candidates.contains(hint), matches(at: hint) { return hint }
    return candidates.filter(matches).min { abs($0 - hint) < abs($1 - hint) }
  }

  static func lines(of content: String) -> [String] {
    content.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
  }

  /// The comment moved onto the lines its snippet is on now, or onto the whole file when they can't be found.
  public static func anchor(_ comment: ReviewComment, in content: String?) -> ReviewComment {
    guard !comment.isFileLevel else { return comment }
    var anchored = comment
    guard let content else {
      anchored.startLine = 0
      anchored.endLine = 0
      return anchored
    }
    let fileLines = lines(of: content)
    let snippet = normalized(comment.originalSnippet)
    if snippet.isEmpty {
      if comment.endLine > fileLines.count { (anchored.startLine, anchored.endLine) = (0, 0) }
      return anchored
    }
    if let start = find(snippet, in: fileLines, near: comment.startLine - 1) {
      (anchored.startLine, anchored.endLine) = (start + 1, start + snippet.count)
    } else {
      (anchored.startLine, anchored.endLine) = (0, 0)
    }
    return anchored
  }

  /// `content` with the snippet's lines replaced by the suggestion. Keeps CRLF files CRLF, and indents an
  /// unindented suggestion like the line it replaces.
  public static func apply(_ comment: ReviewComment, to content: String) throws -> String {
    guard let suggestion = comment.suggestion else { throw ApplyError.nothingToApply }
    let snippet = normalized(comment.originalSnippet)
    var fileLines = lines(of: content)
    guard let start = find(snippet, in: fileLines, near: comment.startLine - 1) else { throw ApplyError.snippetNotFound }
    let indent = String(fileLines[start].prefix { $0 == " " || $0 == "\t" })
    var replacement = suggestion.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false)
      .map(String.init)
    if replacement.last == "" { replacement.removeLast() }
    if !indent.isEmpty, replacement.allSatisfy({ $0.isEmpty || !($0.first == " " || $0.first == "\t") }) {
      replacement = replacement.map { $0.isEmpty ? $0 : indent + $0 }
    }
    fileLines.replaceSubrange(start..<(start + snippet.count), with: replacement)
    return fileLines.joined(separator: content.contains("\r\n") ? "\r\n" : "\n")
  }
}
