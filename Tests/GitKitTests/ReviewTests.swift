import Foundation
import Testing

@testable import GitKit

@Suite struct ReviewFilterTests {
  @Test func keepsSourceAndDropsNoise() {
    for path in ["Sources/App.swift", "README.md", "scripts/run.sh", "src/env.ts"] {
      #expect(ReviewFilter.isReviewable(path), "\(path)")
    }
    for path in [
      ".env", "config/.env.production", "keys/server.pem", "id_rsa", "package-lock.json", "go.sum", "web/app.min.js",
      "node_modules/x/index.js", "build/out.swift", "Assets/icon.png", "App.xcodeproj/project.pbxproj",
    ] {
      #expect(!ReviewFilter.isReviewable(path), "\(path)")
    }
  }
}

@Suite struct ReviewAnchoringTests {
  private func comment(_ start: Int, _ end: Int, snippet: String, suggestion: String? = nil) -> ReviewComment {
    ReviewComment(
      filePath: "f.swift", startLine: start, endLine: end, severity: .bug, category: "logic", title: "fix",
      message: "m", originalSnippet: snippet, suggestion: suggestion)
  }

  private let file = "a\n  let x = 1\nb\n  let x = 1\nc\n"

  @Test func keepsTheStatedLineWhenItMatches() {
    let c = ReviewAnchoring.anchor(comment(4, 4, snippet: "let x = 1"), in: file)
    #expect((c.startLine, c.endLine) == (4, 4))
  }

  @Test func movesToTheNearestMatchWhenNumbersDrift() {
    let c = ReviewAnchoring.anchor(comment(5, 5, snippet: "  let x = 1  "), in: file)
    #expect((c.startLine, c.endLine) == (4, 4))
  }

  @Test func fallsBackToTheWholeFile() {
    #expect(ReviewAnchoring.anchor(comment(2, 2, snippet: "gone"), in: file).isFileLevel)
    #expect(ReviewAnchoring.anchor(comment(2, 2, snippet: "a"), in: nil).isFileLevel)
    #expect(ReviewAnchoring.anchor(comment(40, 41, snippet: ""), in: file).isFileLevel)
    #expect(!ReviewAnchoring.anchor(comment(2, 2, snippet: ""), in: file).isFileLevel)
  }

  @Test func applyReplacesTheSnippetAndIndentsLikeTheOriginal() throws {
    let applied = try ReviewAnchoring.apply(comment(2, 2, snippet: "let x = 1", suggestion: "let x = 2\nlet y = 3"), to: file)
    #expect(applied == "a\n  let x = 2\n  let y = 3\nb\n  let x = 1\nc\n")
  }

  @Test func applyKeepsCRLFAndAnIndentedSuggestionAsIs() throws {
    let crlf = "a\r\n    old\r\nb\r\n"
    let applied = try ReviewAnchoring.apply(comment(2, 2, snippet: "old", suggestion: "  new\n"), to: crlf)
    #expect(applied == "a\r\n  new\r\nb\r\n")
  }

  @Test func applyRefusesToGuess() {
    #expect(throws: ReviewAnchoring.ApplyError.snippetNotFound) {
      try ReviewAnchoring.apply(comment(2, 2, snippet: "nope", suggestion: "x"), to: file)
    }
    #expect(throws: ReviewAnchoring.ApplyError.nothingToApply) {
      try ReviewAnchoring.apply(comment(2, 2, snippet: "let x = 1"), to: file)
    }
  }
}

@Suite struct ReviewCommitSubjectTests {
  @Test func listsTheFixes() {
    #expect(ReviewComment.commitSubject(fixes: ["unlock on miss"], fixesBug: true) == "fix: unlock on miss")
    #expect(ReviewComment.commitSubject(fixes: ["a", "b", "c"], fixesBug: false) == "refactor: a, b and c")
    let long = ReviewComment.commitSubject(fixes: Array(repeating: "rename the cache key helper", count: 5), fixesBug: true)
    #expect(long.count == 72 && long.hasSuffix("…"))
  }
}

@Suite struct ReviewPromptTests {
  @Test func diffLinesCarryNewFileNumbers() {
    let diff = GitParse.diff(
      """
      diff --git a/f.swift b/f.swift
      --- a/f.swift
      +++ b/f.swift
      @@ -1,3 +1,3 @@
       keep
      -old
      +new
       tail

      """)[0]
    #expect(
      ReviewPrompt.numbered(diff)
        == "### f.swift (modified)\n@@ -1,3 +1,3 @@\n    1 | keep\n      | -old\n    2 | +new\n    3 | tail")
  }

  @Test func contentBudgetSkipsHugeFiles() {
    let small = FileDiff(change: FileChange(path: "a", oldPath: nil, kind: .modified), isBinary: false, hunks: [])
    let big = FileDiff(change: FileChange(path: "b", oldPath: nil, kind: .modified), isBinary: false, hunks: [])
    let context = ReviewContext(
      branch: "feat", base: "main", baseCommit: "x", diffs: [big, small],
      contents: ["a": "x\ny", "b": String(repeating: "z", count: ReviewContext.maxFileChars + 1)], recentCommits: [], readme: nil)
    #expect(ReviewPrompt.withinBudget(context).map(\.path) == ["a"])
    #expect(ReviewPrompt.user(context).contains("### a\n    1 | x\n    2 | y"))
  }
}

/// A branch off main with one committed change, one uncommitted change and one untracked file.
@Suite struct ReviewContextTests {
  let client: GitClient

  init() async throws {
    client = try await TestRepo.make()
    _ = try await client.run(["reset", "--hard", "--quiet"])
    _ = try await client.run(["clean", "-fdq"])
    try await client.createBranch("feat/review", at: "main", checkout: true)
    try "fix\ncommitted\n".write(to: client.root.appendingPathComponent("fix.txt"), atomically: true, encoding: .utf8)
    try await client.stage(["fix.txt"])
    try await client.commit(message: "feat: commit on branch", amend: false)
    try "hello\nthere\nworld\nuncommitted\n".write(to: client.root.appendingPathComponent("docs.md"), atomically: true, encoding: .utf8)
    try "secret\n".write(to: client.root.appendingPathComponent("untracked.txt"), atomically: true, encoding: .utf8)
  }

  @Test func coversCommittedAndUncommittedButNotUntracked() async throws {
    #expect(await client.defaultReviewBase() == "main")
    let context = try await client.reviewContext(base: "main")
    #expect(Set(context.diffs.map(\.path)) == ["fix.txt", "docs.md"])
    #expect(context.contents["fix.txt"] == "fix\ncommitted\n")
    #expect(context.branch == "feat/review" && context.recentCommits.first == "feat: commit on branch")
    #expect(!ReviewPrompt.user(context).contains("secret"))
  }

  @Test func emptyWhenNothingChanged() async throws {
    _ = try await client.run(["checkout", "--quiet", "--", "docs.md"])
    try await client.checkout(branch: "main")
    #expect(try await client.reviewContext(base: "main").isEmpty)
  }
}

@Suite struct ClaudeReviewerTests {
  private static let context = ReviewContext(
    branch: "feat", base: "main", baseCommit: "x",
    diffs: [FileDiff(change: FileChange(path: "f.swift", oldPath: nil, kind: .modified), isBinary: false, hunks: [])],
    contents: ["f.swift": "a\nlet x = 1\nb\n"], recentCommits: [], readme: nil)

  private func envelope(_ fields: String) -> Data { Data("{\"type\":\"result\",\(fields)}".utf8) }

  @Test func readsStructuredOutput() throws {
    let answer = try ClaudeReviewer.parse(
      stdout: envelope(#""is_error":false,"subtype":"success","structured_output":{"summary":"ok","comments":[]}"#),
      stderr: Data())
    #expect(answer.summary == "ok")
  }

  @Test func typesTheFailures() {
    #expect(throws: ReviewError.notLoggedIn) {
      try ClaudeReviewer.parse(stdout: envelope(#""is_error":true,"result":"Not logged in · Please run /login""#), stderr: Data())
    }
    #expect(throws: ReviewError.refused("no")) {
      try ClaudeReviewer.parse(stdout: envelope(#""is_error":false,"stop_reason":"refusal","result":"no""#), stderr: Data())
    }
    #expect(throws: ReviewError.failed("boom")) { try ClaudeReviewer.parse(stdout: Data(), stderr: Data("boom\n".utf8)) }
    #expect(throws: ReviewError.unreadableAnswer) {
      try ClaudeReviewer.parse(stdout: envelope(#""is_error":false,"result":"prose""#), stderr: Data())
    }
  }

  @Test func resultKeepsReviewedFilesAnchoredAndBugsFirst() throws {
    let json = """
      {"summary":"s","comments":[
        {"filePath":"f.swift","startLine":9,"endLine":9,"severity":"warning","category":"logic","title":"t1","message":"m1",
         "originalSnippet":"let x = 1","suggestion":"let x = 2"},
        {"filePath":"f.swift","startLine":1,"endLine":1,"severity":"BUG","category":"logic","title":"t2","message":"m2",
         "originalSnippet":"","suggestion":"ignored without a snippet"},
        {"filePath":"other.swift","startLine":1,"endLine":1,"severity":"BUG","category":"logic","title":"t3","message":"m3",
         "originalSnippet":"x","suggestion":null}]}
      """
    let answer = try JSONDecoder().decode(ClaudeReviewer.Answer.self, from: Data(json.utf8))
    let result = ClaudeReviewer.result(from: answer, context: Self.context)
    #expect(result.comments.map(\.title) == ["t2", "t1"])
    #expect(result.comments[0].suggestion == nil)
    #expect(result.comments[1].severity == .warning && result.comments[1].startLine == 2)
  }

  /// The real process path, against a stand-in `claude` that records what it was given.
  @Test func runsTheCLIIsolatedWithThePromptOnStdin() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("fake-claude-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let fake = dir.appendingPathComponent("claude")
    try """
      #!/bin/sh
      printf '%s\\n' "$@" > "\(dir.path)/args.txt"
      cat > "\(dir.path)/stdin.txt"
      printf '%s' '{"type":"result","is_error":false,"structured_output":{"summary":"fine","comments":[]}}'
      """.write(to: fake, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)

    let result = try await ClaudeReviewer(toolPath: fake.path).review(Self.context, in: dir, model: "opus")
    #expect(result.summary == "fine")
    let args = try String(contentsOf: dir.appendingPathComponent("args.txt"), encoding: .utf8)
    #expect(args.contains("--setting-sources\n\n--strict-mcp-config"))
    #expect(args.contains("Read(**/.env)") && args.contains("--tools\nRead,Grep,Glob"))
    #expect(try String(contentsOf: dir.appendingPathComponent("stdin.txt"), encoding: .utf8).contains("## Diff"))
  }
}
