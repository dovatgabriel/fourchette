import Foundation

public enum GitError: Error, Equatable, LocalizedError {
    case gitNotFound(String)
    case notARepository(URL)
    case commandFailed(args: [String], exitCode: Int32, stderr: String)
    case parse(String)
    case invalidName(String)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .gitNotFound(let p): "git not found at \(p)"
        case .notARepository(let u): "\(u.path) is not a git repository"
        case .commandFailed(let args, let code, let err):
            "git \(args.first ?? "") failed (\(code)): \(err.trimmingCharacters(in: .whitespacesAndNewlines))"
        case .parse(let what): "Unreadable git output: \(what)"
        case .invalidName(let name): "“\(name)” isn't a valid name"
        case .cancelled: "Cancelled"
        }
    }
}

/// The only place that spawns `git`. Everything else goes through it.
public actor GitClient {
    public nonisolated let root: URL
    let gitPath: String

    public init(root: URL, gitPath: String = "/usr/bin/git") {
        self.root = root
        self.gitPath = gitPath
    }

    /// Opens `url` (or any subdirectory of a work tree) and returns a client rooted at the top level.
    public static func open(_ url: URL, gitPath: String = "/usr/bin/git") async throws -> GitClient {
        let probe = GitClient(root: url, gitPath: gitPath)
        do {
            let top = try await probe.string(["rev-parse", "--show-toplevel"]).trimmingCharacters(in: .newlines)
            return GitClient(root: URL(fileURLWithPath: top), gitPath: gitPath)
        } catch GitError.commandFailed {
            throw GitError.notARepository(url)
        }
    }

    // MARK: execution

    /// Runs git and returns stdout. `input` is written to stdin. Task cancellation terminates the process.
    public func run(_ args: [String], input: Data? = nil, allowExitCodes: Set<Int32> = [0]) async throws -> Data {
        guard FileManager.default.isExecutableFile(atPath: gitPath) else { throw GitError.gitNotFound(gitPath) }
        try Task.checkCancellation()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: gitPath)
        // -c core.quotepath=off: keep non-ASCII paths readable in diff headers.
        process.arguments = ["-c", "core.quotepath=off", "-c", "color.ui=never"] + args
        process.currentDirectoryURL = root
        var env = ProcessInfo.processInfo.environment
        env["LC_ALL"] = "C"
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["GIT_OPTIONAL_LOCKS"] = "0"  // read commands must not fight with the user's own git for index.lock
        env["GIT_PAGER"] = "cat"
        env["GIT_EDITOR"] = "true"  // `merge --continue` and friends keep the prepared message instead of waiting on an editor
        process.environment = env
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        let stdin = input.map { _ in Pipe() }
        process.standardInput = stdin ?? FileHandle.nullDevice

        let result: (Data, Data, Int32) = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                // Drain both pipes off-thread before waiting, otherwise large outputs fill the pipe buffer and deadlock.
                DispatchQueue.global(qos: .userInitiated).async {
                    do { try process.run() } catch { cont.resume(throwing: GitError.gitNotFound(self.gitPath)); return }
                    if let stdin, let input {
                        DispatchQueue.global().async {
                            try? stdin.fileHandleForWriting.write(contentsOf: input)  // a failed write surfaces as git's own error
                            try? stdin.fileHandleForWriting.close()
                        }
                    }
                    nonisolated(unsafe) var stderr = Data()  // written once, read after group.wait()
                    let group = DispatchGroup()
                    group.enter()
                    DispatchQueue.global().async { stderr = err.fileHandleForReading.readDataToEndOfFile(); group.leave() }
                    let stdout = out.fileHandleForReading.readDataToEndOfFile()
                    group.wait()
                    process.waitUntilExit()
                    cont.resume(returning: (stdout, stderr, process.terminationStatus))
                }
            }
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
        if Task.isCancelled { throw GitError.cancelled }
        guard allowExitCodes.contains(result.2) else {
            throw GitError.commandFailed(args: args, exitCode: result.2, stderr: String(decoding: result.1, as: UTF8.self))
        }
        return result.0
    }

    public func string(_ args: [String], allowExitCodes: Set<Int32> = [0]) async throws -> String {
        String(decoding: try await run(args, allowExitCodes: allowExitCodes), as: UTF8.self)
    }

    // MARK: read API

    /// One page of history across all refs, newest first in topological order. Same args → same order, so pages line up.
    public func log(skip: Int = 0, limit: Int, revisions: [String] = ["--branches", "--remotes", "--tags", "HEAD"]) async throws -> [Commit] {
        do {
            return try GitParse.log(try await string(
                ["log", "--topo-order", "--format=\(GitParse.logFormat)", "--skip=\(skip)", "--max-count=\(limit)"] + revisions + ["--"]))
        } catch GitError.commandFailed(_, _, let stderr) where stderr.contains("does not have any commits") || stderr.contains("unknown revision") {
            return []  // empty repository
        }
    }

    /// Commits matching a search, newest first. `query` matches message, author, or a hash prefix.
    public func search(_ query: String, limit: Int = 500) async throws -> [Commit] {
        let base = ["log", "--format=\(GitParse.logFormat)", "--max-count=\(limit)", "--branches", "--remotes", "--tags", "HEAD", "-i", "--fixed-strings"]
        async let byMessage = string(base + ["--grep=\(query)", "--"])
        async let byAuthor = string(base + ["--author=\(query)", "--"])
        var seen = Set<String>()
        var result = (try GitParse.log(await byMessage) + GitParse.log(await byAuthor)).filter { seen.insert($0.sha).inserted }
        if query.count >= 4, query.allSatisfy(\.isHexDigit),
           let byHash = try? GitParse.log(await string(["log", "-1", "--format=\(GitParse.logFormat)", query, "--"])),
           let c = byHash.first, c.sha.hasPrefix(query.lowercased()), seen.insert(c.sha).inserted {
            result.insert(c, at: 0)
        }
        return result.sorted { $0.authorDate > $1.authorDate }
    }

    public func detail(_ sha: String) async throws -> CommitDetail {
        try GitParse.detail(try await string(["show", "-s", "--format=\(GitParse.detailFormat)", sha, "--"]))
    }

    /// Patch of a commit against its first parent (root commits diff against the empty tree).
    public func diff(commit sha: String) async throws -> [FileDiff] {
        GitParse.diff(try await string(["show", "--format=", "-M", "--diff-merges=first-parent", "--patch", "--no-ext-diff", sha, "--"]))
    }

    public func diff(staged: Bool, paths: [String] = []) async throws -> [FileDiff] {
        GitParse.diff(try await string(["diff", "-M", "--no-ext-diff"] + (staged ? ["--cached"] : []) + ["--"] + paths))
    }

    /// An untracked file shown as all-added. `diff --no-index` exits 1 when files differ, which here is always.
    public func diff(untracked path: String) async throws -> [FileDiff] {
        GitParse.diff(try await string(["diff", "--no-index", "--no-ext-diff", "--", "/dev/null", path], allowExitCodes: [0, 1]))
    }

    public func status() async throws -> WorkingTreeStatus {
        try GitParse.status(try await string(["status", "--porcelain=v2", "-z", "--branch", "--untracked-files=all"]))
    }

    public func refs() async throws -> (branches: [Branch], remotes: [Remote], tags: [Tag]) {
        GitParse.refs(try await string(["for-each-ref", "--format=\(GitParse.refFormat)", "refs/heads", "refs/remotes", "refs/tags"]))
    }

    public func stashes() async throws -> [Stash] {
        GitParse.stashes(try await string(["stash", "list", "--format=\(GitParse.stashFormat)"]))
    }

    // MARK: write API (index and working tree)

    /// Stages paths, including deletions.
    public func stage(_ paths: [String]) async throws {
        guard !paths.isEmpty else { return }
        _ = try await run(["add", "-A", "--"] + paths)
    }

    /// Unstages paths. Before the first commit there is no HEAD to restore from, so entries are just dropped from the index.
    public func unstage(_ paths: [String]) async throws {
        guard !paths.isEmpty else { return }
        if (try? await run(["rev-parse", "--verify", "--quiet", "HEAD"])) != nil {
            _ = try await run(["restore", "--staged", "--"] + paths)
        } else {
            _ = try await run(["rm", "--cached", "-r", "--quiet", "--"] + paths)
        }
    }

    /// Throws away working-tree changes. Tracked files go back to their index version; untracked files are deleted.
    /// Irreversible: callers must confirm with the user first.
    public func discard(tracked: [String], untracked: [String]) async throws {
        if !tracked.isEmpty { _ = try await run(["restore", "--worktree", "--"] + tracked) }
        if !untracked.isEmpty { _ = try await run(["clean", "-f", "-q", "--"] + untracked) }
    }

    /// Absolute path of the git dir (handles worktrees and `.git` files).
    public func gitDir() async throws -> URL {
        URL(fileURLWithPath: try await string(["rev-parse", "--absolute-git-dir"]).trimmingCharacters(in: .newlines))
    }
}
