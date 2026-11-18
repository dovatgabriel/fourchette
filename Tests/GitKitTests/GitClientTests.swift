import Foundation
import Testing
@testable import GitKit

/// Runs GitClient against a real repo built by scripts/make-test-repo.sh.
@Suite struct GitClientTests {
    let client: GitClient

    init() async throws {
        let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../scripts/make-test-repo.sh").standardized
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("fourchette-\(UUID().uuidString)")
        let p = Process()
        p.executableURL = script
        p.arguments = [dir.path]
        p.standardOutput = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        try #require(p.terminationStatus == 0)
        client = try await GitClient.open(dir)
    }

    @Test func pagedLogMatchesFullLog() async throws {
        let all = try await client.log(limit: 1000)
        #expect(all.count == 11)
        let paged = try await client.log(skip: 0, limit: 5) + client.log(skip: 5, limit: 1000)
        #expect(paged == all)
    }

    @Test func statusRefsAndStashes() async throws {
        let st = try await client.status()
        #expect(st.branch == "main" && st.entries.count == 3)
        let refs = try await client.refs()
        #expect(refs.branches.count == 4 && refs.tags.map(\.name) == ["v1.0"])
        #expect(try await client.stashes().count == 1)
    }

    @Test func commitDetailAndDiff() async throws {
        let head = try #require(try await client.log(limit: 1).first)
        let d = try await client.detail(head.sha)
        #expect(d.message == "Merge branch 'feat/ui'" && d.parents.count == 2)
        // Merge diff is against the first parent: everything feat/ui brought in.
        let files = try await client.diff(commit: head.sha)
        #expect(Set(files.map(\.path)) == ["docs.md", "logo.bin"])
        let root = try #require(try await client.log(limit: 100).last)
        #expect(try await client.diff(commit: root.sha).map(\.path) == ["README.md"])
    }

    @Test func worktreeAndIndexDiffs() async throws {
        #expect(try await client.diff(staged: false).map(\.path) == ["docs.md"])
        #expect(try await client.diff(staged: true).map(\.path) == ["staged.txt"])
    }

    @Test func search() async throws {
        #expect(try await client.search("AUTH").map(\.subject) == ["feat(auth): add logout", "feat(auth): add login"])
        #expect(try await client.search("lovelace").count == 11)
        let sha = try #require(try await client.log(limit: 1).first?.sha)
        #expect(try await client.search(String(sha.prefix(8))).first?.sha == sha)
    }

    @Test func notARepository() async {
        await #expect(throws: GitError.notARepository(FileManager.default.temporaryDirectory)) {
            try await GitClient.open(FileManager.default.temporaryDirectory)
        }
    }

    @Test func failuresCarryStderr() async {
        do {
            _ = try await client.run(["show", "does-not-exist"])
            Issue.record("expected failure")
        } catch let GitError.commandFailed(_, code, stderr) {
            #expect(code != 0 && stderr.contains("does-not-exist"))
        } catch { Issue.record("unexpected \(error)") }
    }

    @Test func cancellationStopsTheProcess() async {
        let task = Task { try await client.run(["-c", "alias.slow=!sleep 5", "slow"]) }
        try? await Task.sleep(for: .milliseconds(100))
        let start = ContinuousClock.now
        task.cancel()
        let result = await task.result
        #expect(ContinuousClock.now - start < .seconds(2))
        #expect(throws: GitError.cancelled) { try result.get() }
    }
}

extension GitClientTests {
    @Test func untrackedFileDiffsAsAllAdded() async throws {
        let f = try await client.diff(untracked: "untracked.txt")
        #expect(f.count == 1 && f[0].change.kind == .added && f[0].additions == 1)
    }
}
