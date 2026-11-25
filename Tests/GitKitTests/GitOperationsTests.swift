import Foundation
import Testing

@testable import GitKit

/// Write operations against a fresh test repo: on main, with staged, unstaged and untracked changes.
@Suite struct GitOperationsTests {
  let client: GitClient

  init() async throws {
    client = try await TestRepo.make()
  }

  private func cleanWorktree() async throws {
    _ = try await client.run(["reset", "--hard", "--quiet"])
    _ = try await client.run(["clean", "-fdq"])
  }

  private func write(_ text: String, to path: String) throws {
    try text.write(to: client.root.appendingPathComponent(path), atomically: true, encoding: .utf8)
  }

  private func headSubject() async throws -> String? {
    try await client.log(limit: 1, revisions: ["HEAD"]).first?.subject
  }

  @Test func commitAndAmend() async throws {
    try await client.commit(message: "feat: add staged file", amend: false)
    #expect(try await headSubject() == "feat: add staged file")
    #expect(try await client.status().entries.allSatisfy { $0.staged == nil })
    let count = try await client.log(limit: 100).count
    try await client.commit(message: "feat: add staged file, amended", amend: true)
    #expect(try await client.headMessage() == "feat: add staged file, amended")
    #expect(try await client.log(limit: 100).count == count)
  }

  @Test func branchLifecycle() async throws {
    try await client.createBranch("feat/new", at: "main", checkout: true)
    #expect(try await client.status().branch == "feat/new")
    try await client.renameBranch("feat/new", to: "feat/renamed")
    #expect(try await client.status().branch == "feat/renamed")
    try await client.checkout(branch: "main")
    try await client.deleteBranch("feat/renamed", force: false)
    #expect(try await !client.refs().branches.contains { $0.name == "feat/renamed" })
    await #expect(throws: GitError.invalidName("-oops")) {
      try await client.createBranch("-oops", at: "main", checkout: false)
    }
  }

  @Test func deletingAnUnmergedBranchNeedsForce() async throws {
    try await cleanWorktree()
    try await client.createBranch("scratch", at: "main", checkout: true)
    try write("scratch\n", to: "scratch.txt")
    try await client.stage(["scratch.txt"])
    try await client.commit(message: "wip", amend: false)
    try await client.checkout(branch: "main")
    await #expect(throws: GitError.self) { try await client.deleteBranch("scratch", force: false) }
    try await client.deleteBranch("scratch", force: true)
    #expect(try await !client.refs().branches.contains { $0.name == "scratch" })
  }

  @Test func detachedCheckout() async throws {
    try await cleanWorktree()
    try await client.checkout(detached: "v1.0")
    #expect(try await client.status().branch == nil)
  }

  @Test func tags() async throws {
    try await client.createTag("v2.0", at: "HEAD", message: "Release 2")
    try await client.createTag("light", at: "fix/typo", message: "")
    let names = try await client.refs().tags.map(\.name)
    #expect(names.contains("v2.0") && names.contains("light"))
    try await client.deleteTag("light")
    #expect(try await !client.refs().tags.contains { $0.name == "light" })
    await #expect(throws: GitError.invalidName("-x")) { try await client.createTag("-x", at: "HEAD", message: "") }
  }

  @Test func stashes() async throws {
    try await client.stash(message: "mine")
    #expect(try await client.status().entries.isEmpty)
    let stashes = try await client.stashes()
    #expect(stashes.count == 2 && stashes[0].message.hasSuffix("mine"))
    try await client.applyStash("stash@{0}", drop: true)
    #expect(try await client.status().entries.count == 3)
    #expect(try await client.stashes().count == 1)
    try await client.applyStash("stash@{0}", drop: false)
    #expect(try await client.stashes().count == 1)
    try await client.dropStash("stash@{0}")
    #expect(try await client.stashes().isEmpty)
  }

  /// main and fix/typo both change fix.txt after this, so merging them conflicts.
  private func prepareConflict() async throws {
    try await cleanWorktree()
    try write("main\n", to: "fix.txt")
    try await client.stage(["fix.txt"])
    try await client.commit(message: "fix: main wording", amend: false)
  }

  @Test func mergeConflictCanBeAborted() async throws {
    try await prepareConflict()
    await #expect(throws: GitError.self) { try await client.merge("fix/typo") }
    #expect(try await client.pendingOperation() == .merge)
    #expect(try await client.status().entries.contains { $0.path == "fix.txt" && $0.staged == .unmerged })
    try await client.abortOperation(.merge)
    #expect(try await client.pendingOperation() == nil)
    #expect(try await client.status().entries.isEmpty)
  }

  @Test func mergeConflictCanBeResolved() async throws {
    try await prepareConflict()
    await #expect(throws: GitError.self) { try await client.merge("fix/typo") }
    try write("resolved\n", to: "fix.txt")
    try await client.stage(["fix.txt"])
    try await client.continueOperation(.merge)
    #expect(try await client.pendingOperation() == nil)
    #expect(try await client.log(limit: 1, revisions: ["HEAD"]).first?.isMerge == true)
  }

  @Test func rebaseConflictIsDetected() async throws {
    try await prepareConflict()
    try await client.checkout(branch: "fix/typo")
    await #expect(throws: GitError.self) { try await client.rebase(onto: "main") }
    #expect(try await client.pendingOperation() == .rebase)
    try await client.abortOperation(.rebase)
    #expect(try await client.status().branch == "fix/typo")
  }

  @Test func cherryPickThenRevert() async throws {
    try await cleanWorktree()
    let typo = try #require(try await client.log(limit: 1, revisions: ["fix/typo"]).first)
    try await client.cherryPick(typo.sha, isMerge: false)
    #expect(try await headSubject() == "fix: typo")
    let picked = try #require(try await client.log(limit: 1, revisions: ["HEAD"]).first)
    try await client.revert(picked.sha, isMerge: false)
    #expect(try await headSubject() == "Revert \"fix: typo\"")
    let fix = try String(contentsOf: client.root.appendingPathComponent("fix.txt"), encoding: .utf8)
    #expect(fix == "fix\n")
  }

  @Test func revertAMergeUsesItsFirstParent() async throws {
    try await cleanWorktree()
    let merge = try #require(try await client.log(limit: 1, revisions: ["HEAD"]).first)
    try await client.revert(merge.sha, isMerge: true)
    #expect(!FileManager.default.fileExists(atPath: client.root.appendingPathComponent("logo.bin").path))
  }

  @Test func stageAndUnstageOneHunk() async throws {
    try await cleanWorktree()
    let original = (1...20).map { "line \($0)" }
    try write(original.joined(separator: "\n") + "\n", to: "long.txt")
    try await client.stage(["long.txt"])
    try await client.commit(message: "add long", amend: false)
    var changed = original
    changed[1] = "line two"
    changed[17] = "line eighteen"
    try write(changed.joined(separator: "\n") + "\n", to: "long.txt")

    let unstaged = try #require(try await client.diff(staged: false).first)
    #expect(unstaged.hunks.count == 2)
    try await client.applyToIndex(unstaged.patch(hunk: 0), reverse: false)
    let staged = try #require(try await client.diff(staged: true).first)
    #expect(staged.hunks.count == 1 && staged.hunks[0].lines.contains { $0.text == "line two" })
    #expect(try await client.diff(staged: false).first?.hunks.count == 1)

    try await client.applyToIndex(staged.patch(hunk: 0, reverse: true), reverse: true)
    #expect(try await client.diff(staged: true).isEmpty)
  }

  @Test func stageAndUnstageSelectedLines() async throws {
    try await cleanWorktree()
    try write("a\nb\nc\n", to: "abc.txt")
    try await client.stage(["abc.txt"])
    try await client.commit(message: "add abc", amend: false)
    try write("A\nB\nc\n", to: "abc.txt")

    // Hunk lines: -a -b +A +B  c. Pick "a → A" only.
    let unstaged = try #require(try await client.diff(staged: false).first)
    let lines = unstaged.hunks[0].lines
    let selection = Set(lines.indices.filter { ["a", "A"].contains(lines[$0].text) })
    try await client.applyToIndex(unstaged.patch(hunk: 0, lines: selection), reverse: false)
    let index = try await client.string(["show", ":abc.txt"])
    #expect(index == "A\nb\nc\n")

    // Then take "A" back out of the index, keeping nothing else staged.
    let staged = try #require(try await client.diff(staged: true).first)
    try await client.applyToIndex(staged.patch(hunk: 0, reverse: true), reverse: true)
    #expect(try await client.string(["show", ":abc.txt"]) == "a\nb\nc\n")
  }

  @Test func fileHistoryFollowsRenames() async throws {
    let subjects = try await client.fileHistory("docs.md").map(\.subject)
    #expect(subjects.first == "refactor: rename readme")
    #expect(subjects.last == "chore: initial commit")
  }

  @Test func blame() async throws {
    let committed = try await client.blame("docs.md", at: "HEAD")
    #expect(committed.map(\.text) == ["hello", "there", "world"])
    #expect(committed.allSatisfy { $0.isCommitted && $0.author == "Ada Lovelace" })
    #expect(committed.map(\.line) == [1, 2, 3])
    let worktree = try await client.blame("docs.md")
    #expect(worktree.last?.text == "hello?" && worktree.last?.isCommitted == false)
  }

  @Test func fetchPushAndPullThroughABareRemote() async throws {
    try await cleanWorktree()
    let bare = client.root.deletingLastPathComponent().appendingPathComponent("remote-\(UUID().uuidString).git")
    _ = try await client.run(["clone", "--quiet", "--bare", client.root.path, bare.path])
    _ = try await client.run(["remote", "add", "origin", bare.path])
    try await client.fetch()
    #expect(try await client.refs().remotes.first?.branches.contains { $0.name == "origin/main" } == true)

    try await client.push(branch: "main", publishTo: "origin")
    #expect(try await client.status().upstream == "origin/main")

    // Someone else pushes a commit; pull brings it in.
    let other = client.root.deletingLastPathComponent().appendingPathComponent("other-\(UUID().uuidString)")
    _ = try await client.run(["clone", "--quiet", bare.path, other.path])
    let otherClient = GitClient(root: other)
    _ = try await otherClient.run(["config", "user.email", "grace@example.com"])
    _ = try await otherClient.run(["config", "user.name", "Grace Hopper"])
    try "remote\n".write(to: other.appendingPathComponent("remote.txt"), atomically: true, encoding: .utf8)
    try await otherClient.stage(["remote.txt"])
    try await otherClient.commit(message: "feat: from elsewhere", amend: false)
    _ = try await otherClient.run(["push", "--quiet"])

    try await client.fetch()
    #expect(try await client.status().behind == 1)
    try await client.pull()
    #expect(try await headSubject() == "feat: from elsewhere")

    try await client.pushTag("v1.0", to: "origin")
    #expect(try await otherClient.string(["ls-remote", "--tags", "origin"]).contains("refs/tags/v1.0"))
  }
}

@Suite struct PatchTests {
  /// -a -b +A +B, with "c" as trailing context.
  private let file = GitParse.diff(
    """
    diff --git a/f b/f
    --- a/f
    +++ b/f
    @@ -1,3 +1,3 @@
    -a
    -b
    +A
    +B
     c

    """)[0]

  @Test func forwardPatchKeepsUnselectedRemovalsAsContext() {
    #expect(
      file.patch(hunk: 0, lines: [0, 2]) == "diff --git a/f b/f\n--- a/f\n+++ b/f\n@@ -1,3 +1,3 @@\n-a\n+A\n b\n c\n")
  }

  @Test func reversePatchKeepsUnselectedAdditionsAsContext() {
    #expect(
      file.patch(hunk: 0, lines: [0, 2], reverse: true)
        == "diff --git a/f b/f\n--- a/f\n+++ b/f\n@@ -1,3 +1,3 @@\n-a\n+A\n B\n c\n")
  }
}
