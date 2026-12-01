import Foundation
import Testing

@testable import GitKit

/// `/usr/bin/env` stands in for gh/glab: it prints the environment the CLI would get.
@Suite struct AccountTokenTests {
  private func environment(_ provider: CIClient.Provider, token: String?) async throws -> Set<String> {
    let client = CIClient(
      provider: provider, toolPath: "/usr/bin/env", host: "h", project: "p", root: FileManager.default.temporaryDirectory)
    return Set(String(decoding: try await client.signedIn(token: token).run([]), as: UTF8.self).split(separator: "\n").map(String.init))
  }

  @Test func anAccountTokenReachesTheCLI() async throws {
    let gitlab = try await environment(.gitlab, token: "glpat-x")
    #expect(gitlab.contains("GITLAB_TOKEN=glpat-x") && gitlab.contains("GITLAB_HOST=h"))
    let github = try await environment(.github, token: "ghp-y")
    #expect(github.contains("GH_TOKEN=ghp-y") && github.contains("GH_ENTERPRISE_TOKEN=ghp-y"))
  }

  @Test func aLoginAccountUsesItsOwnConfigDirectory() async throws {
    let client = CIClient(
      provider: .gitlab, toolPath: "/usr/bin/env", host: "h", project: "p", root: FileManager.default.temporaryDirectory)
    let env = String(decoding: try await client.signedIn(configDir: "/tmp/acct").run([]), as: UTF8.self)
    #expect(env.split(separator: "\n").contains("GLAB_CONFIG_DIR=/tmp/acct"))
  }

  @Test func theCLILoginIsUsedWithoutAToken() async throws {
    #expect(!(try await environment(.gitlab, token: nil)).contains("GITLAB_TOKEN=glpat-x"))
  }
}
