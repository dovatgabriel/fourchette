import Foundation
import Testing

@testable import GitKit

/// A fresh copy of the repo built by scripts/make-test-repo.sh.
enum TestRepo {
  static func make() async throws -> GitClient {
    let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .appendingPathComponent("../../scripts/make-test-repo.sh").standardized
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(
      "fourchette-\(UUID().uuidString)")
    let p = Process()
    p.executableURL = script
    p.arguments = [dir.path]
    p.standardOutput = FileHandle.nullDevice
    try p.run()
    p.waitUntilExit()
    try #require(p.terminationStatus == 0)
    return try await GitClient.open(dir)
  }
}
