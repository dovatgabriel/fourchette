import Foundation

/// The CLIs behind login-based providers: whether they're installed and signed in, and installing them with Homebrew.
public enum ReviewCLI {
  public enum Status: Sendable, Equatable { case missing, signedOut, signedIn }

  public static func status(of provider: ReviewProvider) async -> Status {
    guard let cli = provider.cli, let path = Subprocess.findTool(cli.name) else { return .missing }
    let signedIn =
      provider == .codex ? await CodexReviewer.isSignedIn(toolPath: path) : await ClaudeReviewer.isSignedIn(toolPath: path)
    return signedIn ? .signedIn : .signedOut
  }

  public static var canInstall: Bool { Subprocess.findTool("brew") != nil }

  public struct InstallFailed: Error, LocalizedError {
    let output: String
    public var errorDescription: String? { "Homebrew couldn't install it: \(output)" }
  }

  /// `brew install --cask <cask>`. Both casks ship a plain binary, so no password prompt.
  public static func install(_ provider: ReviewProvider) async throws {
    guard let cask = provider.cli?.brewCask, let brew = Subprocess.findTool("brew") else { return }
    var env = ProcessInfo.processInfo.environment
    env["PATH"] = Subprocess.pathVariable
    env["NONINTERACTIVE"] = "1"
    env["HOMEBREW_NO_ENV_HINTS"] = "1"
    let result = try await Subprocess.run(brew, ["install", "--cask", cask], in: FileManager.default.temporaryDirectory, environment: env)
    guard result.status == 0 else {
      let lines = String(decoding: result.stderr, as: UTF8.self).split(separator: "\n").suffix(3).joined(separator: " ")
      throw InstallFailed(output: String(lines.prefix(400)))
    }
  }
}
