import Foundation

public enum ReviewError: Error, Equatable, LocalizedError {
  case claudeNotInstalled
  case notLoggedIn
  case refused(String)
  case failed(String)
  case unreadableAnswer

  public var errorDescription: String? {
    switch self {
    case .claudeNotInstalled: "Claude Code isn't installed. Install it, then sign in with `claude` in a terminal."
    case .notLoggedIn: "Claude Code isn't signed in. Run `claude` in a terminal and log in, then retry."
    case .refused(let why): "Claude declined to review this diff\(why.isEmpty ? "." : ": \(why)")"
    case .failed(let message): "The review failed: \(message)"
    case .unreadableAnswer: "Claude's answer couldn't be read. Retry the review."
    }
  }
}

/// Reviews a branch with the `claude` CLI in print mode, so the user's Claude login is used and no key is stored.
/// The run is isolated from the user's own Claude setup: no settings files (hooks, plugins), no MCP servers,
/// read-only file tools with secrets denied, no saved session.
public actor ClaudeReviewer {
  let toolPath: String

  public static let models = ["opus", "sonnet", "haiku"]
  public static let defaultModel = "opus"
  /// Reviewing is judgment-heavy: worth more thinking than the CLI's default.
  static let effort = "high"
  /// Tool calls plus the final structured answer.
  static let maxTurns = ReviewPrompt.maxToolCalls + 4

  public init(toolPath: String) {
    self.toolPath = toolPath
  }

  /// nil when Claude Code isn't installed.
  public static func find() -> ClaudeReviewer? {
    Subprocess.findTool("claude").map(ClaudeReviewer.init)
  }

  public func review(_ context: ReviewContext, in root: URL, model: String) async throws -> ReviewResult {
    guard !context.isEmpty else { return ReviewResult(summary: "", comments: []) }
    var env = ProcessInfo.processInfo.environment
    env["PATH"] = Subprocess.pathVariable
    let result: Subprocess.Result
    do {
      result = try await Subprocess.run(
        toolPath, Self.arguments(model: model), in: root, environment: env, input: Data(ReviewPrompt.user(context).utf8))
    } catch is Subprocess.LaunchFailed {
      throw ReviewError.claudeNotInstalled
    }
    try Task.checkCancellation()
    let answer = try Self.parse(stdout: result.stdout, stderr: result.stderr)
    return Self.result(from: answer, context: context)
  }

  static func arguments(model: String) -> [String] {
    let settings = #"{"permissions":{"deny":[\#(ReviewFilter.secretReadRules.map { "\"\($0)\"" }.joined(separator: ","))]}}"#
    return [
      "-p", "--setting-sources", "", "--strict-mcp-config", "--no-session-persistence",
      "--model", model, "--effort", effort, "--max-turns", String(maxTurns),
      "--tools", "Read,Grep,Glob", "--settings", settings,
      "--system-prompt", ReviewPrompt.system,
      "--output-format", "json", "--json-schema", ReviewPrompt.schema,
    ]
  }

  // MARK: answer

  struct Answer: Decodable {
    struct Comment: Decodable {
      let filePath: String
      let startLine: Int?
      let endLine: Int?
      let severity: String?
      let category: String?
      let title: String?
      let message: String
      let originalSnippet: String?
      let suggestion: String?
    }
    let summary: String?
    let comments: [Comment]?
  }

  private struct Envelope: Decodable {
    let isError: Bool?
    let subtype: String?
    let result: String?
    let stopReason: String?
    let structuredOutput: Answer?
  }

  /// The CLI's JSON envelope: login and refusal problems become typed errors, the rest carries its own message.
  static func parse(stdout: Data, stderr: Data) throws -> Answer {
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    guard let envelope = try? decoder.decode(Envelope.self, from: stdout) else {
      let message = String(decoding: stderr.isEmpty ? stdout : stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
      throw message.isEmpty ? ReviewError.unreadableAnswer : ReviewError.failed(String(message.prefix(500)))
    }
    if envelope.stopReason == "refusal" { throw ReviewError.refused(envelope.result ?? "") }
    if envelope.isError == true {
      let message = envelope.result ?? envelope.subtype ?? "unknown error"
      let lower = message.lowercased()
      if lower.contains("log in") || lower.contains("login") || lower.contains("not logged") { throw ReviewError.notLoggedIn }
      throw ReviewError.failed(String(message.prefix(500)))
    }
    guard let answer = envelope.structuredOutput else { throw ReviewError.unreadableAnswer }
    return answer
  }

  /// Comments on files outside the review are dropped; the rest are re-anchored on their snippet and sorted bugs first.
  static func result(from answer: Answer, context: ReviewContext) -> ReviewResult {
    let reviewed = Set(context.diffs.map(\.path))
    let comments = (answer.comments ?? []).compactMap { raw -> ReviewComment? in
      guard reviewed.contains(raw.filePath), !raw.message.isEmpty else { return nil }
      let start = max(0, raw.startLine ?? 0)
      let snippet = raw.originalSnippet ?? ""
      let suggestion = raw.suggestion.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty || snippet.isEmpty ? nil : $0 }
      let comment = ReviewComment(
        filePath: raw.filePath, startLine: start, endLine: max(start, raw.endLine ?? start),
        severity: ReviewSeverity(rawValue: raw.severity?.uppercased() ?? "") ?? .info, category: raw.category ?? "other",
        title: raw.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "", message: raw.message,
        originalSnippet: snippet, suggestion: suggestion)
      return ReviewAnchoring.anchor(comment, in: context.contents[raw.filePath] ?? nil)
    }
    return ReviewResult(
      summary: answer.summary ?? "",
      comments: comments.sorted { ($1.severity, $0.filePath, $0.startLine) < ($0.severity, $1.filePath, $1.startLine) })
  }
}
