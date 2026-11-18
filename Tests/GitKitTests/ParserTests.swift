import Foundation
import Testing
@testable import GitKit

func fixture(_ name: String) throws -> String {
    let url = try #require(Bundle.module.url(forResource: "Fixtures/\(name)", withExtension: nil))
    return String(decoding: try Data(contentsOf: url), as: UTF8.self)
}

@Suite struct LogParserTests {
    @Test func parsesFixture() throws {
        let commits = try GitParse.log(try fixture("log.txt"))
        #expect(commits.count == 11)
        let head = commits[0]
        #expect(head.subject == "Merge branch 'feat/ui'")
        #expect(head.isMerge)
        #expect(head.refs == ["HEAD -> main"])
        #expect(head.authorName == "Ada Lovelace")
        #expect(head.authorDate == Date(timeIntervalSince1970: 1_700_043_200))
        #expect(commits.last?.parents.isEmpty == true)
        #expect(commits.contains { $0.refs.contains("tag: v1.0") })
    }

    @Test func rejectsTruncatedRecord() {
        #expect(throws: GitError.self) { try GitParse.log("abc\u{1f}def\u{1e}") }
    }

    @Test func emptyOutput() throws {
        #expect(try GitParse.log("").isEmpty)
    }
}

@Suite struct StatusParserTests {
    @Test func parsesFixture() throws {
        let st = try GitParse.status(try fixture("status.bin"))
        #expect(st.branch == "main")
        #expect(st.headSHA == "3551d74792f643f9df240bbac25f6af1ea21f113")
        #expect(st.entries.map(\.path) == ["docs.md", "staged.txt", "untracked.txt"])
        #expect(st.entries[0].staged == nil && st.entries[0].unstaged == .modified)
        #expect(st.entries[1].staged == .added && st.entries[1].unstaged == nil)
        #expect(st.entries[2].unstaged == .untracked)
    }

    @Test func parsesRenameUpstreamAndConflict() throws {
        let raw = [
            "# branch.oid (initial)", "# branch.head (detached)", "# branch.upstream origin/main", "# branch.ab +2 -3",
            "2 R. N... 100644 100644 100644 aaa aaa R100 new name.txt", "old name.txt",
            "u UU N... 100644 100644 100644 100644 a b c conflict.txt",
        ].joined(separator: "\0") + "\0"
        let st = try GitParse.status(raw)
        #expect(st.headSHA == nil && st.branch == nil)
        #expect(st.upstream == "origin/main" && st.ahead == 2 && st.behind == 3)
        #expect(st.entries[0] == StatusEntry(path: "new name.txt", oldPath: "old name.txt", staged: .renamed, unstaged: nil))
        #expect(st.entries[1].staged == .unmerged)
    }
}

@Suite struct RefsParserTests {
    @Test func parsesFixture() throws {
        let r = GitParse.refs(try fixture("refs.bin"))
        #expect(r.branches.map(\.name) == ["feat/login", "feat/ui", "fix/typo", "main"])
        #expect(r.branches.first { $0.isHead }?.name == "main")
        // Annotated tag resolves to the peeled commit, not the tag object.
        #expect(r.tags == [Tag(name: "v1.0", sha: "388b2d4aeaeb10732c9582c96c0a6b518de8cb3d")])
    }

    @Test func parsesRemotesAndTracking() {
        let raw = [
            "refs/heads/main\0aaa\0\0*\0origin/main\0ahead 1, behind 4",
            "refs/remotes/origin/HEAD\0aaa\0\0 \0\0",
            "refs/remotes/origin/main\0bbb\0\0 \0\0",
            "refs/remotes/upstream/dev\0ccc\0\0 \0\0",
        ].joined(separator: "\n")
        let r = GitParse.refs(raw)
        #expect(r.branches[0].upstream == "origin/main" && r.branches[0].ahead == 1 && r.branches[0].behind == 4)
        #expect(r.remotes.map(\.name) == ["origin", "upstream"])
        #expect(r.remotes[0].branches.map(\.name) == ["origin/main"])
    }
}

@Suite struct StashParserTests {
    @Test func parsesFixture() throws {
        let s = GitParse.stashes(try fixture("stash.txt"))
        #expect(s.count == 1)
        #expect(s[0].ref == "stash@{0}" && s[0].message == "On main: wip on fix")
    }
}

@Suite struct DiffParserTests {
    @Test func worktreeHunkLineNumbers() throws {
        let files = GitParse.diff(try fixture("diff-worktree.patch"))
        #expect(files.count == 1)
        let f = files[0]
        #expect(f.change == FileChange(path: "docs.md", oldPath: nil, kind: .modified))
        #expect(f.additions == 1 && f.deletions == 0)
        let lines = f.hunks[0].lines
        #expect(lines.count == 4)
        #expect(lines[3] == DiffLine(kind: .added, text: "hello?", oldLine: nil, newLine: 4))
        #expect(lines[2] == DiffLine(kind: .context, text: "world", oldLine: 3, newLine: 3))
    }

    @Test func pureRename() throws {
        let f = GitParse.diff(try fixture("diff-rename.patch"))
        #expect(f.map(\.change) == [FileChange(path: "docs.md", oldPath: "README.md", kind: .renamed)])
        #expect(f[0].hunks.isEmpty)
    }

    @Test func binaryFile() throws {
        let f = GitParse.diff(try fixture("diff-binary.patch"))
        #expect(f.count == 1 && f[0].isBinary && f[0].change.kind == .added && f[0].path == "logo.bin")
    }

    @Test func crlfLinesKeepTheirCarriageReturn() throws {
        let f = GitParse.diff(try fixture("diff-crlf.patch"))
        #expect(f[0].change.kind == .added)
        #expect(f[0].hunks[0].lines.map(\.text) == ["line1\r", "line2\r"])
    }

    @Test func multipleFilesDeletionAndNoNewline() {
        let raw = """
        diff --git a/a.txt b/a.txt
        deleted file mode 100644
        index 1111111..0000000
        --- a/a.txt
        +++ /dev/null
        @@ -1,2 +0,0 @@
        -one
        -two
        diff --git a/b.txt b/b.txt
        index 2222222..3333333 100644
        --- a/b.txt
        +++ b/b.txt
        @@ -1 +1 @@
        -old
        \\ No newline at end of file
        +new
        \\ No newline at end of file
        @@ -10,2 +10,3 @@ func x()
         ctx
        +added
         ctx2

        """
        let f = GitParse.diff(raw)
        #expect(f.map(\.path) == ["a.txt", "b.txt"])
        #expect(f[0].change.kind == .deleted && f[0].deletions == 2)
        #expect(f[1].hunks.count == 2)
        #expect(f[1].hunks[0].lines.map(\.kind) == [.removed, .noNewline, .added, .noNewline])
        #expect(f[1].hunks[1].oldStart == 10 && f[1].hunks[1].lines.last?.newLine == 12)
    }
}

@Suite struct CommitHelpersTests {
    private func commit(refs: [String] = [], subject: String = "") -> Commit {
        Commit(sha: "a", parents: [], authorName: "", authorEmail: "", authorDate: .distantPast, subject: subject, refs: refs)
    }

    @Test func decorationsAreTyped() {
        let c = commit(refs: ["HEAD -> main", "origin/main", "origin/HEAD", "feat/login", "tag: v1.0"])
        #expect(c.decorations(remotes: ["origin"]) == [
            Decoration(kind: .head, name: "main"), Decoration(kind: .remote, name: "origin/main"),
            Decoration(kind: .local, name: "feat/login"), Decoration(kind: .tag, name: "v1.0"),
        ])
    }

    @Test func conventionalSplit() {
        #expect(commit(subject: "feat(ui): add logo").conventionalSplit == ("feat(ui): ", "add logo"))
        #expect(commit(subject: "fix!: breaking").conventionalSplit == ("fix!: ", "breaking"))
        #expect(commit(subject: "Merge branch 'x'").conventionalSplit == ("", "Merge branch 'x'"))
        #expect(commit(subject: "note: see http://x").conventionalSplit.prefix == "note: ")
    }
}
