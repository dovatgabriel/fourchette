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

@Suite struct ReviewCommentPlacementTests {
  private func comment(_ line: Int) -> ReviewComment {
    ReviewComment(
      filePath: "f", startLine: line, endLine: line, severity: .bug, category: "logic", title: "\(line)", message: "m",
      originalSnippet: "", suggestion: nil)
  }

  /// Changes around line 5 only: lines 4-6 shown, line 40 isn't.
  @Test func commentsOffTheShownLinesGoOnTop() {
    let diff = GitParse.diff(
      """
      diff --git a/f b/f
      --- a/f
      +++ b/f
      @@ -4,3 +4,3 @@
       four
      -five
      +FIVE
       six

      """)[0]
    let comments = [comment(0), comment(5), comment(40)]
    #expect(ReviewComment.outside(diff, comments).map(\.title) == ["0", "40"])
    #expect(ReviewComment.outside(nil, comments).count == 3)
  }
}

@Suite struct ReviewExcerptTests {
  private func comment(_ start: Int, _ end: Int) -> ReviewComment {
    ReviewComment(
      filePath: "f", startLine: start, endLine: end, severity: .bug, category: "logic", title: "", message: "m",
      originalSnippet: "", suggestion: nil)
  }

  private let newFile = GitParse.diff(
    "diff --git a/f b/f\nnew file mode 100644\n--- /dev/null\n+++ b/f\n@@ -0,0 +1,20 @@\n"
      + (1...20).map { "+line \($0)\n" }.joined())[0]

  @Test func keepsOnlyTheLinesAroundEachComment() {
    let excerpt = newFile.excerpt(around: [comment(5, 5), comment(17, 18)], context: 1)
    #expect(excerpt.hunks.map { $0.lines.compactMap(\.newLine) } == [[4, 5, 6], [16, 17, 18, 19]])
    #expect(excerpt.hunks[1].header == "@@ -15,0 +16,4 @@")
  }

  @Test func mergesOverlappingRangesAndIgnoresFileLevelComments() {
    let excerpt = newFile.excerpt(around: [comment(0, 0), comment(3, 3), comment(5, 5)], context: 1)
    #expect(excerpt.hunks.map { $0.lines.compactMap(\.newLine) } == [[2, 3, 4, 5, 6]])
  }

  @Test func keepsARemovedLineNextToTheCommentedReplacement() {
    let diff = GitParse.diff(
      """
      diff --git a/f b/f
      --- a/f
      +++ b/f
      @@ -4,3 +4,3 @@
       four
      -five
      +FIVE
       six

      """)[0]
    #expect(diff.excerpt(around: [comment(5, 5)], context: 0).hunks.map { $0.lines.map(\.text) } == [["five", "FIVE"]])
    #expect(diff.excerpt(around: [comment(40, 40)]).hunks.isEmpty)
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
      contents: ["a": "x\ny", "b": String(repeating: "z", count: ReviewContext.maxFileChars + 1)], recentCommits: [], readme: nil, rules: nil)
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

  @Test func neverReadsThroughASymlink() async throws {
    let outside = FileManager.default.temporaryDirectory.appendingPathComponent("fourchette-secret-\(UUID().uuidString)")
    try "aws_secret_access_key = hunter2\n".write(to: outside, atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(at: outside) }
    try FileManager.default.createSymbolicLink(at: client.root.appendingPathComponent("notes.txt"), withDestinationURL: outside)
    try await client.stage(["notes.txt"])

    let context = try await client.reviewContext(base: "main")
    #expect(context.diffs.map(\.path).contains("notes.txt"))
    #expect(context.contents["notes.txt"] == .some(nil))
    #expect(!ReviewPrompt.user(context).contains("hunter2"))
  }

  @Test func readsProjectRulesAndSkills() async throws {
    #expect(try await client.reviewContext(base: "main").rules == nil)
    let root = client.root
    try write("No throw.\n", to: root.appendingPathComponent("CLAUDE.md"))
    try write("---\npaths: src\n---\nSmall functions.\n", to: root.appendingPathComponent(".claude/rules/style.md"))
    try write("Check errors.\n", to: root.appendingPathComponent(".claude/skills/team-review/SKILL.md"))
    try write("Unrelated.\n", to: root.appendingPathComponent(".claude/skills/deploy/SKILL.md"))
    let picked = FileManager.default.temporaryDirectory.appendingPathComponent("lean-review-\(UUID())/SKILL.md")
    try write("Be lean.\n", to: picked)
    let context = try await client.reviewContext(base: "main", skill: picked)
    #expect(
      context.rules == """
        ### CLAUDE.md
        No throw.

        ### .claude/rules/style.md
        Small functions.

        ### .claude/skills/team-review/SKILL.md
        Check errors.

        ### review skill \(picked.deletingLastPathComponent().lastPathComponent)
        Be lean.
        """)
    #expect(ReviewPrompt.user(context).contains("## Project rules and review skills\n\n### CLAUDE.md\nNo throw."))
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
    contents: ["f.swift": "a\nlet x = 1\nb\n"], recentCommits: [], readme: nil, rules: nil)

  private func envelope(_ fields: String) -> Data { Data("{\"type\":\"result\",\(fields)}".utf8) }

  @Test func readsStructuredOutput() throws {
    let answer = try ClaudeReviewer.parse(
      stdout: envelope(#""is_error":false,"subtype":"success","structured_output":{"summary":"ok","comments":[]}"#),
      stderr: Data())
    #expect(answer.summary == "ok")
  }

  @Test func typesTheFailures() {
    #expect(throws: ReviewError.notLoggedIn("Claude Code", "claude")) {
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
    let result = try ReviewAnswer.decode(json).result(for: Self.context)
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

@Suite struct APIReviewerTests {
  private static let context = ReviewContext(
    branch: "feat", base: "main", baseCommit: "x",
    diffs: [FileDiff(change: FileChange(path: "f.swift", oldPath: nil, kind: .modified), isBinary: false, hunks: [])],
    contents: ["f.swift": "a\nlet x = 1\nb\n"], recentCommits: [], readme: nil, rules: nil)
  private static let answer =
    #"{"summary":"s","comments":[{"filePath":"f.swift","startLine":2,"endLine":2,"severity":"BUG","category":"logic","title":"t","message":"m","originalSnippet":"let x = 1","suggestion":"let x = 2"}]}"#

  private func reviewer(_ provider: ReviewProvider, key: String? = "k", status: Int = 200, body: String) -> (APIReviewer, Box) {
    let box = Box()
    let reviewer = APIReviewer(provider: provider, baseURL: URL(string: provider.defaultBaseURL!)!, key: key) { request in
      box.request = request
      return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
    return (reviewer, box)
  }

  final class Box: @unchecked Sendable { var request: URLRequest? }

  private func json(_ request: URLRequest?) throws -> [String: Any] {
    let body = try #require(request?.httpBody)
    return try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
  }

  private func quoted(_ s: String) -> String { String(data: try! JSONSerialization.data(withJSONObject: [s]), encoding: .utf8)!.dropFirst().dropLast().description }

  @Test func anthropicUsesStructuredOutputAndDefaultFallbacks() async throws {
    let (r, box) = reviewer(.anthropic, body: #"{"stop_reason":"end_turn","content":[{"type":"text","text":\#(quoted(Self.answer))}]}"#)
    let result = try await r.review(Self.context, in: URL(fileURLWithPath: "/"), model: "claude-opus-5-5")
    #expect(result.comments.first?.title == "t")
    let request = try #require(box.request)
    #expect(request.url?.absoluteString == "https://api.anthropic.com/v1/messages")
    #expect(request.value(forHTTPHeaderField: "x-api-key") == "k" && request.value(forHTTPHeaderField: "anthropic-version") == "2026-10-21")
    #expect(request.value(forHTTPHeaderField: "anthropic-beta") == "server-side-fallback-2026-07-01")
    let body = try json(request)
    #expect(body["fallbacks"] as? String == "default")
    let config = try #require(body["output_config"] as? [String: Any])
    #expect((config["format"] as? [String: Any])?["type"] as? String == "json_schema" && config["effort"] as? String == "high")
    #expect(!(body["system"] as? String ?? "").contains("Tools:"))
  }

  @Test func haikuGetsNoFallback() throws {
    let (r, _) = reviewer(.anthropic, body: "{}")
    let request = try r.request(system: "s", user: "u", model: "claude-haiku-5-5")
    let body = try json(request)
    #expect(request.value(forHTTPHeaderField: "anthropic-beta") == nil && body["fallbacks"] == nil)
  }

  @Test func openAICompatibleAndGeminiAndOllamaShapes() async throws {
    let openAI = #"{"choices":[{"finish_reason":"stop","message":{"content":\#(quoted(Self.answer))}}]}"#
    for provider in [ReviewProvider.openAI, .local] {
      let (r, box) = reviewer(provider, key: provider == .local ? nil : "k", body: openAI)
      #expect(try await r.review(Self.context, in: URL(fileURLWithPath: "/"), model: "m").comments.count == 1)
      #expect(box.request?.url?.lastPathComponent == "completions")
      #expect(box.request?.value(forHTTPHeaderField: "Authorization") == (provider == .local ? nil : "Bearer k"))
      let body = try json(box.request)
      #expect((body["response_format"] as? [String: Any])?["type"] as? String == "json_schema")
    }

    let gemini = #"{"candidates":[{"finishReason":"STOP","content":{"parts":[{"text":\#(quoted(Self.answer))}]}}]}"#
    let (g, gbox) = reviewer(.gemini, body: gemini)
    #expect(try await g.review(Self.context, in: URL(fileURLWithPath: "/"), model: "gemini-3.7-flash").comments.count == 1)
    #expect(gbox.request?.url?.absoluteString.hasSuffix("models/gemini-3.7-flash:generateContent") == true)
    #expect(gbox.request?.value(forHTTPHeaderField: "x-goog-api-key") == "k")
  }

  @Test func failuresAreTyped() async {
    let root = URL(fileURLWithPath: "/")
    await #expect(throws: ReviewError.missingKey("OpenAI API")) {
      try await reviewer(.openAI, key: nil, body: "{}").0.review(Self.context, in: root, model: "m")
    }
    await #expect(throws: ReviewError.badKey("Anthropic API")) {
      try await reviewer(.anthropic, status: 401, body: #"{"error":{"message":"invalid x-api-key"}}"#).0.review(Self.context, in: root, model: "m")
    }
    await #expect(throws: ReviewError.rateLimited("Gemini API")) {
      try await reviewer(.gemini, status: 429, body: "{}").0.review(Self.context, in: root, model: "m")
    }
    await #expect(throws: ReviewError.failed("OpenAI API answered 400: bad schema")) {
      try await reviewer(.openAI, status: 400, body: #"{"error":{"message":"bad schema"}}"#).0.review(Self.context, in: root, model: "m")
    }
    await #expect(throws: ReviewError.cutOff) {
      try await reviewer(.anthropic, body: #"{"stop_reason":"max_tokens","content":[]}"#).0.review(Self.context, in: root, model: "m")
    }
    await #expect(throws: ReviewError.refused("no")) {
      try await reviewer(.openAI, body: #"{"choices":[{"message":{"refusal":"no","content":null}}]}"#).0.review(Self.context, in: root, model: "m")
    }
    let down = APIReviewer(provider: .local, baseURL: URL(string: "http://localhost:11434/v1")!, key: nil) { _ in throw URLError(.cannotConnectToHost) }
    await #expect(throws: ReviewError.unreachable("Local model", "http://localhost:11434/v1")) {
      try await down.review(Self.context, in: root, model: "m")
    }
  }

  @Test func listsLocalModels() async throws {
    let models = try await APIReviewer.localModels(baseURL: URL(string: "http://x/v1")!) { r in
      #expect(r.url?.path == "/v1/models")
      return (Data(#"{"data":[{"id":"qwen/qwen3-vl-8b"},{"id":"llama3.2:latest"},{"id":"text-embedding-nomic-embed-text-v1.5"}]}"#.utf8), URLResponse())
    }
    #expect(models == ["llama3.2:latest", "qwen/qwen3-vl-8b"])
  }

  @Test func vendorsOfferLoginBeforeKey() {
    #expect(ReviewVendor.anthropic.providers == [.claudeCode, .anthropic])
    #expect(ReviewVendor.openAI.providers == [.codex, .openAI])
    #expect(ReviewProvider.allCases.allSatisfy { $0.vendor.providers.contains($0) })
    #expect(ReviewProvider.allCases.filter { $0.cli != nil } == [.claudeCode, .codex])
  }
}

@Suite struct CodexReviewerTests {
  private static let context = ReviewContext(
    branch: "feat", base: "main", baseCommit: "x",
    diffs: [FileDiff(change: FileChange(path: "f.swift", oldPath: nil, kind: .modified), isBinary: false, hunks: [])],
    contents: ["f.swift": "a\nlet x = 1\nb\n"], recentCommits: [], readme: nil, rules: nil)

  /// A stand-in `codex` that records its arguments and stdin, then writes the answer where `-o` points.
  private func fakeCodex(exitCode: Int = 0, stderr: String = "") throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("fake-codex-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let fake = dir.appendingPathComponent("codex")
    let answer = #"{"summary":"ok","comments":[{"filePath":"f.swift","startLine":2,"endLine":2,"severity":"BUG","category":"logic","title":"t","message":"m","originalSnippet":"let x = 1","suggestion":"let x = 2"}]}"#
    try """
      #!/bin/sh
      printf '%s\\n' "$@" > "\(dir.path)/args.txt"
      cat > "\(dir.path)/stdin.txt"
      out=""; prev=""
      for a in "$@"; do [ "$prev" = "--output-last-message" ] && out="$a"; [ "$prev" = "--output-schema" ] && cp "$a" "\(dir.path)/schema.json"; prev="$a"; done
      [ \(exitCode) -eq 0 ] && printf '%s' '\(answer)' > "$out"
      printf '%s' '\(stderr)' >&2
      exit \(exitCode)
      """.write(to: fake, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
    return dir
  }

  @Test func runsReadOnlyWithTheSchemaAndReadsTheLastMessage() async throws {
    let dir = try fakeCodex()
    let result = try await CodexReviewer(toolPath: dir.appendingPathComponent("codex").path).review(Self.context, in: dir, model: "")
    #expect(result.comments.first?.startLine == 2 && result.comments.first?.canApply == true)
    let args = try String(contentsOf: dir.appendingPathComponent("args.txt"), encoding: .utf8)
    #expect(args.hasPrefix("exec\n--sandbox\nread-only\n") && args.contains("--ephemeral") && args.contains("--ignore-user-config"))
    #expect(!args.contains("--model") && args.hasSuffix("-\n"))
    #expect(try String(contentsOf: dir.appendingPathComponent("stdin.txt"), encoding: .utf8).contains("## Diff"))
    #expect(try String(contentsOf: dir.appendingPathComponent("schema.json"), encoding: .utf8).contains("originalSnippet"))
  }

  @Test func passesAChosenModel() {
    let args = CodexReviewer.arguments(root: URL(fileURLWithPath: "/r"), model: "gpt-5.5", schema: URL(fileURLWithPath: "/s"), answer: URL(fileURLWithPath: "/a"))
    #expect(args.suffix(3) == ["--model", "gpt-5.5", "-"])
  }

  @Test func mapsFailures() async throws {
    let signedOut = try fakeCodex(exitCode: 1, stderr: "Error: not logged in. Run codex login")
    await #expect(throws: ReviewError.notLoggedIn("Codex", "codex login")) {
      try await CodexReviewer(toolPath: signedOut.appendingPathComponent("codex").path).review(Self.context, in: signedOut, model: "")
    }
    #expect(CodexReviewer.failure("boom\nmodel overloaded") == .failed("boom model overloaded"))
  }
}

private func write(_ text: String, to file: URL) throws {
  try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
  try text.write(to: file, atomically: true, encoding: .utf8)
}

@Suite struct ReviewSkillsTests {
  @Test func listsPersonalAndEnabledPluginReviewSkills() throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent("home-\(UUID())")
    defer { try? FileManager.default.removeItem(at: home) }
    let claude = home.appendingPathComponent(".claude")
    let on = home.appendingPathComponent("cache/lean"), off = home.appendingPathComponent("cache/off")
    try write("x", to: claude.appendingPathComponent("skills/my-review/SKILL.md"))
    try write("x", to: claude.appendingPathComponent("skills/commit/SKILL.md"))
    try write("x", to: on.appendingPathComponent("skills/lean-review/SKILL.md"))
    try write("x", to: off.appendingPathComponent("skills/off-review/SKILL.md"))
    try write(
      #"{"plugins":{"lean@market":[{"installPath":"\#(on.path)"}],"off@market":[{"installPath":"\#(off.path)"}]}}"#,
      to: claude.appendingPathComponent("plugins/installed_plugins.json"))
    try write(#"{"enabledPlugins":{"off@market":false},"model":"opus"}"#, to: claude.appendingPathComponent("settings.json"))
    #expect(ReviewSkills.personal(home: home).map(\.name) == ["my-review", "lean:lean-review"])
  }
}
