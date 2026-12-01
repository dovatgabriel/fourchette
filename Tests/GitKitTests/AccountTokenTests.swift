import Foundation
import Testing

@testable import GitKit

/// `/usr/bin/env` stands in for gh/glab: it prints the environment the CLI would get.
@Suite struct AccountTokenTests {
  private func environment(_ provider: CIClient.Provider, token: String?) async throws -> Set<String> {
    let client = CIClient(
      provider: provider, toolPath: "/usr/bin/env", host: "h", project: "p", root: FileManager.default.temporaryDirectory)
    return Set(String(decoding: try await client.signedIn(with: token).run([]), as: UTF8.self).split(separator: "\n").map(String.init))
  }

  @Test func anAccountTokenReachesTheCLI() async throws {
    #expect(try await environment(.gitlab, token: "glpat-x").contains("GITLAB_TOKEN=glpat-x"))
    let github = try await environment(.github, token: "ghp-y")
    #expect(github.contains("GH_TOKEN=ghp-y") && github.contains("GH_ENTERPRISE_TOKEN=ghp-y"))
  }

  @Test func theCLILoginIsUsedWithoutAToken() async throws {
    #expect(!(try await environment(.gitlab, token: nil)).contains("GITLAB_TOKEN=glpat-x"))
  }
}
