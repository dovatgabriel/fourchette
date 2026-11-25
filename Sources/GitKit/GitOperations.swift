import Foundation

/// A multi-step operation git left half done, usually because of conflicts.
public enum PendingOperation: String, Sendable {
  case merge, rebase, cherryPick = "cherry-pick", revert

  /// Files in the git dir that mark an operation in progress. Rebase first: it cherry-picks internally.
  static let markers: [(file: String, operation: PendingOperation)] = [
    ("rebase-merge", .rebase), ("rebase-apply", .rebase), ("MERGE_HEAD", .merge),
    ("CHERRY_PICK_HEAD", .cherryPick), ("REVERT_HEAD", .revert),
  ]

  public var title: String {
    switch self {
    case .merge: "Merge"
    case .rebase: "Rebase"
    case .cherryPick: "Cherry-pick"
    case .revert: "Revert"
    }
  }
}

public struct BlameLine: Hashable, Sendable {
  public let sha: String
  public let author: String
  public let date: Date
  public let line: Int
  public let text: String

  /// Lines not committed yet carry the all-zero hash.
  public var isCommitted: Bool { sha.contains { $0 != "0" } }
}

extension GitClient {
  // MARK: commit

  public func commit(message: String, amend: Bool) async throws {
    _ = try await run(["commit", "--quiet", "--message=\(message)"] + (amend ? ["--amend"] : []))
  }

  public func headMessage() async throws -> String {
    try await string(["log", "-1", "--format=%B"]).trimmingCharacters(in: .whitespacesAndNewlines)
  }

  // MARK: remotes

  /// Configured remotes, including ones never fetched (which have no refs yet).
  public func remoteNames() async throws -> [String] {
    try await string(["remote"]).split(separator: "\n").map(String.init)
  }

  public func fetch() async throws {
    _ = try await run(["fetch", "--all", "--prune"])
  }

  /// Follows the user's `pull.rebase` / `pull.ff` config; git explains divergent branches itself.
  public func pull() async throws {
    _ = try await run(["pull"])
  }

  /// Pushes the current branch to its upstream, or publishes it to `remote` and tracks it there.
  public func push(branch: String, publishTo remote: String? = nil) async throws {
    _ = try await run(remote.map { ["push", "--set-upstream", $0, branch] } ?? ["push"])
  }

  // MARK: branches

  /// Throws when `name` isn't a valid new branch name (spaces, `..`, a leading dash…).
  public func validateBranchName(_ name: String) async throws {
    do {
      _ = try await run(["check-ref-format", "--branch", name])
    } catch GitError.commandFailed {
      throw GitError.invalidName(name)
    }
  }

  public func validateTagName(_ name: String) async throws {
    guard !name.hasPrefix("-") else { throw GitError.invalidName(name) }
    do {
      _ = try await run(["check-ref-format", "refs/tags/\(name)"])
    } catch GitError.commandFailed {
      throw GitError.invalidName(name)
    }
  }

  public func checkout(branch: String) async throws {
    _ = try await run(["switch", branch])
  }

  /// Creates a local branch tracking `remoteBranch` (e.g. `origin/feat/x`) and switches to it.
  public func checkout(remoteBranch: String) async throws {
    _ = try await run(["switch", "--track", remoteBranch])
  }

  public func checkout(detached revision: String) async throws {
    _ = try await run(["switch", "--detach", revision])
  }

  public func createBranch(_ name: String, at start: String, checkout: Bool) async throws {
    try await validateBranchName(name)
    _ = try await run(checkout ? ["switch", "--create", name, start] : ["branch", name, start])
  }

  public func renameBranch(_ name: String, to newName: String) async throws {
    try await validateBranchName(newName)
    _ = try await run(["branch", "--move", name, newName])
  }

  /// `-d` refuses to delete a branch whose commits aren't merged anywhere; `force` overrides that.
  public func deleteBranch(_ name: String, force: Bool) async throws {
    _ = try await run(["branch", force ? "-D" : "-d", name])
  }

  // MARK: tags

  /// Annotated when `message` isn't empty, lightweight otherwise.
  public func createTag(_ name: String, at revision: String, message: String) async throws {
    try await validateTagName(name)
    let annotation = message.isEmpty ? [] : ["--annotate", "--message=\(message)"]
    _ = try await run(["tag"] + annotation + [name, revision])
  }

  public func deleteTag(_ name: String) async throws {
    _ = try await run(["tag", "--delete", name])
  }

  public func pushTag(_ name: String, to remote: String) async throws {
    _ = try await run(["push", remote, "refs/tags/\(name)"])
  }

  // MARK: stashes

  public func stash(message: String) async throws {
    _ = try await run(["stash", "push", "--include-untracked"] + (message.isEmpty ? [] : ["--message=\(message)"]))
  }

  public func applyStash(_ ref: String, drop: Bool) async throws {
    _ = try await run(["stash", drop ? "pop" : "apply", ref])
  }

  public func dropStash(_ ref: String) async throws {
    _ = try await run(["stash", "drop", ref])
  }

  // MARK: merge, rebase, cherry-pick, revert

  public func merge(_ revision: String) async throws {
    _ = try await run(["merge", "--no-edit", revision])
  }

  public func rebase(onto revision: String) async throws {
    _ = try await run(["rebase", revision])
  }

  /// Merge commits are picked relative to their first parent.
  public func cherryPick(_ sha: String, isMerge: Bool) async throws {
    _ = try await run(["cherry-pick"] + (isMerge ? ["-m", "1"] : []) + [sha])
  }

  public func revert(_ sha: String, isMerge: Bool) async throws {
    _ = try await run(["revert", "--no-edit"] + (isMerge ? ["-m", "1"] : []) + [sha])
  }

  public func pendingOperation() async throws -> PendingOperation? {
    let dir = try await gitDir()
    return PendingOperation.markers.first {
      FileManager.default.fileExists(atPath: dir.appendingPathComponent($0.file).path)
    }?.operation
  }

  public func continueOperation(_ operation: PendingOperation) async throws {
    _ = try await run([operation.rawValue, "--continue"])
  }

  public func abortOperation(_ operation: PendingOperation) async throws {
    _ = try await run([operation.rawValue, "--abort"])
  }

  // MARK: partial staging

  /// Applies `patch` to the index. `reverse` takes changes out of it instead.
  public func applyToIndex(_ patch: String, reverse: Bool) async throws {
    _ = try await run(
      ["apply", "--cached", "--whitespace=nowarn"] + (reverse ? ["--reverse"] : []) + ["-"], input: Data(patch.utf8))
  }

  // MARK: file history and blame

  public func fileHistory(_ path: String, limit: Int = 1_000) async throws -> [Commit] {
    try GitParse.log(try await string(["log", "--follow", "--format=\(GitParse.logFormat)", "--max-count=\(limit)", "--", path]))
  }

  /// Blame at `revision`, or of the working-tree file when nil.
  public func blame(_ path: String, at revision: String? = nil) async throws -> [BlameLine] {
    GitParse.blame(try await string(["blame", "--line-porcelain"] + (revision.map { [$0] } ?? []) + ["--", path]))
  }
}

extension FileDiff {
  /// A patch holding only the `selected` lines of hunk `index` (all of them when nil), ready for `git apply`.
  /// A forward patch applies to the old side, so every removal stays (unselected ones as context) and unselected
  /// additions go away; `reverse` swaps the roles. Within a change block the selected lines of the moving side sit
  /// next to their selected partners, so picking "a → A" out of "a b → A B" yields "A b", not "b A".
  public func patch(hunk index: Int, lines selected: Set<Int>? = nil, reverse: Bool = false) -> String {
    let lines = hunks[index].lines
    let isSelected = { (i: Int) in selected?.contains(i) ?? true }
    let isChange = { (i: Int) in lines[i].kind == .added || lines[i].kind == .removed }
    var order: [Int] = []
    var i = 0
    while i < lines.count {
      guard isChange(i) else {
        if lines[i].kind == .context { order.append(i) }
        i += 1
        continue
      }
      let block = Array(i..<(lines[i...].firstIndex { $0.kind == .context } ?? lines.count)).filter(isChange)
      let stays: DiffLine.Kind = reverse ? .added : .removed
      let kept = block.filter { lines[$0].kind == stays }
      let moved = block.filter { lines[$0].kind != stays && isSelected($0) }
      let anchor =
        reverse
        ? kept.firstIndex(where: isSelected) ?? 0
        : kept.lastIndex(where: isSelected).map { $0 + 1 } ?? kept.count
      order += kept[..<anchor] + moved + kept[anchor...]
      i = (block.last ?? i) + 1
    }

    var body: [String] = []
    var oldCount = 0, newCount = 0
    for i in order {
      let line = lines[i]
      if line.kind == .context || !isSelected(i) {
        body.append(" " + line.text)
        oldCount += 1
        newCount += 1
      } else if line.kind == .added {
        body.append("+" + line.text)
        newCount += 1
      } else {
        body.append("-" + line.text)
        oldCount += 1
      }
      if i + 1 < lines.count, lines[i + 1].kind == .noNewline { body.append("\\" + lines[i + 1].text) }
    }
    let hunk = hunks[index]
    let header = "@@ -\(hunk.oldStart),\(oldCount) +\(hunk.newStart),\(newCount) @@"
    return (["diff --git a/\(path) b/\(path)", "--- a/\(path)", "+++ b/\(path)", header] + body).joined(separator: "\n") + "\n"
  }
}
