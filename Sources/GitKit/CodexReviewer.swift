import Foundation

/// Reviews a branch with OpenAI's `codex exec`, so the user's ChatGPT login is used and no key is stored.
/// Runs in Codex's read-only sandbox, without the user's config, without saving the session; the answer is
/// constrained by `--output-schema` and read back from `--output-last-message`.
public actor CodexReviewer: Reviewer {
  let toolPath: String

  public init(toolPath: String) {
    self.toolPath = toolPath
  }

  /// nil when Codex isn't installed.
  public static func find() -> CodexReviewer? {
    Subprocess.findTool("codex").map(CodexReviewer.init)
  }

  /// `codex login status` exits 0 when a login is saved.
  public static func isSignedIn(toolPath: String) async -> Bool {
    let result = try? await Subprocess.run(
      toolPath, ["login", "status"], in: FileManager.default.temporaryDirectory, environment: environment)
    return result?.status == 0
  }

  static var environment: [String: String] {
    var env = ProcessInfo.processInfo.environment
    env["PATH"] = Subprocess.pathVariable
    return env
  }

  public func review(_ context: ReviewContext, in root: URL, model: String) async throws -> ReviewResult {
    guard !context.isEmpty else { return ReviewResult(summary: "", comments: []) }
    let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("fourchette-codex-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    defer {
      do { try FileManager.default.removeItem(at: scratch) } catch { NSLog("codex: could not remove \(scratch.path): \(error)") }
    }
    let schema = scratch.appendingPathComponent("schema.json"), answer = scratch.appendingPathComponent("answer.json")
    try ReviewPrompt.schema.write(to: schema, atomically: true, encoding: .utf8)

    let prompt = ReviewPrompt.system(tools: true) + "\n\n" + ReviewPrompt.user(context)
    let result: Subprocess.Result
    do {
      result = try await Subprocess.run(
        toolPath, Self.arguments(root: root, model: model, schema: schema, answer: answer), in: root,
        environment: Self.environment, input: Data(prompt.utf8))
    } catch is Subprocess.LaunchFailed {
      throw ReviewError.notInstalled("Codex")
    }
    try Task.checkCancellation()
    guard result.status == 0 else { throw Self.failure(String(decoding: result.stderr, as: UTF8.self)) }
    guard let text = try? String(contentsOf: answer, encoding: .utf8) else { throw ReviewError.unreadableAnswer }
    return try ReviewAnswer.decode(text).result(for: context)
  }

  static func arguments(root: URL, model: String, schema: URL, answer: URL) -> [String] {
    ["exec", "--sandbox", "read-only", "--skip-git-repo-check", "--ignore-user-config", "--ephemeral",
     "--cd", root.path, "--output-schema", schema.path, "--output-last-message", answer.path]
      + (model.isEmpty ? [] : ["--model", model]) + ["-"]
  }

  static func failure(_ stderr: String) -> ReviewError {
    let lower = stderr.lowercased()
    if lower.contains("login") || lower.contains("not logged in") || lower.contains("401") || lower.contains("unauthorized") {
      return .notLoggedIn("Codex", "codex login")
    }
    let lastLines = stderr.split(separator: "\n").suffix(3).joined(separator: " ").trimmingCharacters(in: .whitespaces)
    return .failed(lastLines.isEmpty ? "Codex stopped without an answer." : String(lastLines.prefix(500)))
  }
}
