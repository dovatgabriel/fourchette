import Foundation

public enum ReviewError: Error, Equatable, LocalizedError {
  case notInstalled(String)
  case notLoggedIn(String, String)
  case missingKey(String)
  case badKey(String)
  case rateLimited(String)
  case unreachable(String, String)
  case refused(String)
  case cutOff
  case failed(String)
  case unreadableAnswer

  public var errorDescription: String? {
    switch self {
    case .notInstalled(let tool): "\(tool) isn't installed. Install it from Settings (⌘,), then sign in."
    case .notLoggedIn(let tool, let command): "\(tool) isn't signed in. Sign in from Settings (⌘,), or run `\(command)` in a terminal, then retry."
    case .missingKey(let provider): "Add your \(provider) key in Settings to run reviews with it."
    case .badKey(let provider): "\(provider) rejected the API key. Check it in Settings."
    case .rateLimited(let provider): "\(provider) is rate limiting this key. Wait a moment, then retry."
    case .unreachable(let provider, let url): "\(provider) isn't answering at \(url). Start it, or fix the address in Settings."
    case .cutOff: "The answer was cut off before it finished. Retry, or review a smaller branch."
    case .refused(let why): "The model declined to review this diff\(why.isEmpty ? "." : ": \(why)")"
    case .failed(let message): "The review failed: \(message)"
    case .unreadableAnswer: "The model's answer couldn't be read. Retry the review."
    }
  }
}

/// Reviews a branch with the `claude` CLI in print mode, so the user's Claude login is used and no key is stored.
/// The run is isolated from the user's own Claude setup: no settings files (hooks, plugins), no MCP servers,
/// read-only file tools with secrets denied, no saved session.
public actor ClaudeReviewer: Reviewer {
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

  /// `claude auth status` reports `"loggedIn": true` once signed in.
  public static func isSignedIn(toolPath: String) async -> Bool {
    var env = ProcessInfo.processInfo.environment
    env["PATH"] = Subprocess.pathVariable
    guard let result = try? await Subprocess.run(toolPath, ["auth", "status"], in: FileManager.default.temporaryDirectory, environment: env),
      let json = try? JSONSerialization.jsonObject(with: result.stdout) as? [String: Any]
    else { return false }
    return json["loggedIn"] as? Bool == true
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
      throw ReviewError.notInstalled("Claude Code")
    }
    try Task.checkCancellation()
    return try Self.parse(stdout: result.stdout, stderr: result.stderr).result(for: context)
  }

  static func arguments(model: String) -> [String] {
    let settings = #"{"permissions":{"deny":[\#(ReviewFilter.secretReadRules.map { "\"\($0)\"" }.joined(separator: ","))]}}"#
    return [
      "-p", "--setting-sources", "", "--strict-mcp-config", "--no-session-persistence",
      "--model", model, "--effort", effort, "--max-turns", String(maxTurns),
      "--tools", "Read,Grep,Glob", "--settings", settings,
      "--system-prompt", ReviewPrompt.system(tools: true),
      "--output-format", "json", "--json-schema", ReviewPrompt.schema,
    ]
  }

  // MARK: answer

  private struct Envelope: Decodable {
    let isError: Bool?
    let subtype: String?
    let result: String?
    let stopReason: String?
    let structuredOutput: ReviewAnswer?
  }

  /// The CLI's JSON envelope: login and refusal problems become typed errors, the rest carries its own message.
  static func parse(stdout: Data, stderr: Data) throws -> ReviewAnswer {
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
      if lower.contains("log in") || lower.contains("login") || lower.contains("not logged") { throw ReviewError.notLoggedIn("Claude Code", "claude") }
      throw ReviewError.failed(String(message.prefix(500)))
    }
    guard let answer = envelope.structuredOutput else { throw ReviewError.unreadableAnswer }
    return answer
  }
}
