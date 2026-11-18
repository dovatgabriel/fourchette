import Foundation

public struct Commit: Identifiable, Hashable, Sendable {
    public var id: String { sha }
    public let sha: String
    public let parents: [String]
    public let authorName: String
    public let authorEmail: String
    public let authorDate: Date
    public let subject: String
    /// Decorations from `%D`, e.g. "HEAD -> main", "origin/main", "tag: v1.0".
    public let refs: [String]

    public var shortSHA: String { String(sha.prefix(7)) }
    public var isMerge: Bool { parents.count > 1 }
}

/// Full metadata of a single commit, loaded on demand for the detail view.
public struct CommitDetail: Hashable, Sendable {
    public let sha: String
    public let parents: [String]
    public let authorName: String
    public let authorEmail: String
    public let authorDate: Date
    public let committerName: String
    public let committerEmail: String
    public let committerDate: Date
    public let message: String
}

public struct Branch: Identifiable, Hashable, Sendable {
    public var id: String { fullName }
    public let fullName: String      // refs/heads/feat/x or refs/remotes/origin/x
    public let name: String          // feat/x or origin/x
    public let sha: String
    public let isRemote: Bool
    public let isHead: Bool
    public let upstream: String?
    public let ahead: Int
    public let behind: Int
}

public struct Remote: Identifiable, Hashable, Sendable {
    public var id: String { name }
    public let name: String
    public let branches: [Branch]
}

public struct Tag: Identifiable, Hashable, Sendable {
    public var id: String { name }
    public let name: String
    /// The commit the tag points to (peeled for annotated tags).
    public let sha: String
}

public struct Stash: Identifiable, Hashable, Sendable {
    public var id: String { sha }
    public let sha: String
    public let ref: String           // stash@{0}
    public let message: String
    public let date: Date
}

public struct FileChange: Identifiable, Hashable, Sendable {
    public enum Kind: Character, Sendable {
        case added = "A", modified = "M", deleted = "D", renamed = "R", copied = "C"
        case typeChanged = "T", unmerged = "U", untracked = "?"
    }
    public var id: String { path }
    public let path: String
    public let oldPath: String?
    public let kind: Kind

    public init(path: String, oldPath: String?, kind: Kind) {
        self.path = path; self.oldPath = oldPath; self.kind = kind
    }
}

/// One entry of `git status`: index and worktree states are separate so staging can show both.
public struct StatusEntry: Identifiable, Hashable, Sendable {
    public var id: String { path }
    public let path: String
    public let oldPath: String?
    public let staged: FileChange.Kind?
    public let unstaged: FileChange.Kind?
}

public struct WorkingTreeStatus: Hashable, Sendable {
    public var branch: String?       // nil when detached
    public var headSHA: String?      // nil before the first commit
    public var upstream: String?
    public var ahead = 0
    public var behind = 0
    public var entries: [StatusEntry] = []
    public init() {}
}

public struct DiffLine: Hashable, Sendable {
    public enum Kind: Sendable { case context, added, removed, noNewline }
    public let kind: Kind
    public let text: String
    public let oldLine: Int?
    public let newLine: Int?
}

public struct DiffHunk: Hashable, Sendable {
    public let header: String        // "@@ -1,4 +1,5 @@ func foo()"
    public let oldStart: Int
    public let oldCount: Int
    public let newStart: Int
    public let newCount: Int
    public let lines: [DiffLine]
}

public struct FileDiff: Identifiable, Hashable, Sendable {
    public var id: String { path }
    public let change: FileChange
    public let isBinary: Bool
    public let hunks: [DiffHunk]

    public var path: String { change.path }
    public var additions: Int { hunks.reduce(0) { $0 + $1.lines.filter { $0.kind == .added }.count } }
    public var deletions: Int { hunks.reduce(0) { $0 + $1.lines.filter { $0.kind == .removed }.count } }
}

/// A ref shown as a badge on a commit row.
public struct Decoration: Hashable, Sendable {
    public enum Kind: Sendable { case head, local, remote, tag }
    public let kind: Kind
    public let name: String
}

extension Commit {
    /// Typed badges from `%D`. `remotes` disambiguates `origin/main` (remote) from `feat/x` (local).
    public func decorations(remotes: Set<String>) -> [Decoration] {
        refs.compactMap { ref in
            if ref.hasPrefix("HEAD -> ") { return Decoration(kind: .head, name: String(ref.dropFirst(8))) }
            if ref == "HEAD" { return Decoration(kind: .head, name: "HEAD") }
            if ref.hasPrefix("tag: ") { return Decoration(kind: .tag, name: String(ref.dropFirst(5))) }
            if ref.hasSuffix("/HEAD") { return nil }
            if let slash = ref.firstIndex(of: "/"), remotes.contains(String(ref[..<slash])) {
                return Decoration(kind: .remote, name: ref)
            }
            return Decoration(kind: .local, name: ref)
        }
    }

    /// Splits "feat(ui): add x" into ("feat(ui): ", "add x"). Prefix is empty when the subject isn't a Conventional Commit.
    public var conventionalSplit: (prefix: String, rest: String) { Self.conventionalSplit(subject) }

    public static func conventionalSplit(_ subject: String) -> (prefix: String, rest: String) {
        guard let r = subject.range(of: #"^[a-zA-Z]+(\([^)]*\))?!?: "#, options: .regularExpression) else { return ("", subject) }
        return (String(subject[r]), String(subject[r.upperBound...]))
    }
}
