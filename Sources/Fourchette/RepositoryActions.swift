import Foundation
import GitKit

/// A request for text input, shown as a sheet. `run` receives the field values in order.
struct Prompt: Identifiable {
  struct Field {
    let label: String
    var value = ""
    var placeholder = ""
  }
  let id = UUID()
  let title: String
  var fields: [Field]
  let confirm: String
  let run: @MainActor ([String]) async -> Void
}

/// A yes/no question before something hard to undo.
struct Confirmation: Identifiable {
  let id = UUID()
  let title: String
  let message: String
  let confirm: String
  let run: @MainActor () async -> Void
}

/// A file opened in the history / blame sheet. `revision` nil means the working tree.
struct InspectedFile: Identifiable {
  let id = UUID()
  let path: String
  let revision: String?
  var showsBlame: Bool
}

/// Git write operations driven by the UI. Each refreshes whatever it may have moved.
extension Repository {
  /// Runs a write, then refreshes refs, history and status. A conflict it leaves behind isn't reported as an error:
  /// the operation banner explains it.
  @discardableResult
  func run(_ op: (GitClient) async throws -> Void) async -> Bool {
    let before = operation
    var failure: String?
    do { try await op(client) } catch { failure = error.localizedDescription }
    if await refreshRefs() {
      reloadHistory()
      refreshCI()
    }
    await refreshStatus()
    if let failure, !(before == nil && operation != nil) { error = failure }
    return failure == nil
  }

  // MARK: commit

  func commit() async {
    let message = commitMessage.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !message.isEmpty else { return }
    let amend = amend
    if await run({ try await $0.commit(message: message, amend: amend) }) {
      commitMessage = ""
      self.amend = false
    }
  }

  func prefillAmendMessage() {
    guard commitMessage.isEmpty else { return }
    Task {
      do {
        let message = try await client.headMessage()
        if amend && commitMessage.isEmpty { commitMessage = message }
      } catch { self.error = error.localizedDescription }
    }
  }

  // MARK: remotes

  func fetch() async { await sync("Fetching") { try await $0.fetch() } }

  func pull() async { await sync("Pulling") { try await $0.pull() } }

  /// A branch without an upstream gets published to `origin` (or the only remote) and tracks it.
  func push() async {
    guard let branch = status.branch else {
      error = "Check out a branch to push it."
      return
    }
    var publishTo: String?
    if status.upstream == nil {
      guard let remote = await defaultRemote() else { return }
      publishTo = remote
    }
    await sync("Pushing") { try await $0.push(branch: branch, publishTo: publishTo) }
  }

  private func sync(_ label: String, _ op: (GitClient) async throws -> Void) async {
    guard syncing == nil else { return }
    syncing = label
    defer { syncing = nil }
    await run(op)
  }

  private func defaultRemote() async -> String? {
    do {
      let names = try await client.remoteNames()
      guard let remote = names.contains("origin") ? "origin" : names.first else {
        error = "This repository has no remote."
        return nil
      }
      return remote
    } catch {
      self.error = error.localizedDescription
      return nil
    }
  }

  // MARK: branches

  /// A remote branch checks out its local counterpart, creating and tracking it if needed.
  func checkout(_ branch: Branch) async {
    guard branch.isRemote else {
      await run { try await $0.checkout(branch: branch.name) }
      return
    }
    let local = branch.name.split(separator: "/", maxSplits: 1).last.map(String.init) ?? branch.name
    if branches.contains(where: { $0.name == local }) {
      await run { try await $0.checkout(branch: local) }
    } else {
      await run { try await $0.checkout(remoteBranch: branch.name) }
    }
  }

  func checkout(detached sha: String) async {
    await run { try await $0.checkout(detached: sha) }
  }

  func promptNewBranch(at revision: String, label: String) {
    prompt = Prompt(
      title: "New Branch from \(label)", fields: [.init(label: "Name", placeholder: "feat/my-change")],
      confirm: "Create and Check Out"
    ) { [weak self] values in
      await self?.run { try await $0.createBranch(values[0], at: revision, checkout: true) }
    }
  }

  func promptRename(_ branch: Branch) {
    prompt = Prompt(
      title: "Rename \(branch.name)", fields: [.init(label: "Name", value: branch.name)], confirm: "Rename"
    ) { [weak self] values in
      await self?.run { try await $0.renameBranch(branch.name, to: values[0]) }
    }
  }

  func confirmDelete(_ branch: Branch) {
    confirmation = Confirmation(
      title: "Delete branch \(branch.name)?", message: "Only the branch name goes away; merged commits stay.",
      confirm: "Delete"
    ) { [weak self] in await self?.deleteBranch(branch.name) }
  }

  /// Unmerged commits would become unreachable, so that case asks a second time before forcing.
  private func deleteBranch(_ name: String) async {
    do {
      try await client.deleteBranch(name, force: false)
      await run { _ in }
    } catch GitError.commandFailed(_, _, let stderr) where stderr.contains("not fully merged") {
      confirmation = Confirmation(
        title: "\(name) has unmerged commits", message: "Deleting it anyway can lose those commits.",
        confirm: "Delete Anyway"
      ) { [weak self] in await self?.run { try await $0.deleteBranch(name, force: true) } }
    } catch {
      self.error = error.localizedDescription
    }
  }

  func merge(_ revision: String) async {
    await run { try await $0.merge(revision) }
  }

  func rebase(onto revision: String) async {
    await run { try await $0.rebase(onto: revision) }
  }

  // MARK: commits

  func cherryPick(_ commit: Commit) async {
    await run { try await $0.cherryPick(commit.sha, isMerge: commit.isMerge) }
  }

  func revert(_ commit: Commit) async {
    await run { try await $0.revert(commit.sha, isMerge: commit.isMerge) }
  }

  // MARK: pending operation

  func continueOperation() async {
    guard let operation else { return }
    await run { try await $0.continueOperation(operation) }
  }

  func confirmAbortOperation() {
    guard let operation else { return }
    confirmation = Confirmation(
      title: "Abort \(operation.title.lowercased())?",
      message: "The branch goes back to where it was. Conflict resolutions made so far are lost.", confirm: "Abort"
    ) { [weak self] in await self?.run { try await $0.abortOperation(operation) } }
  }

  // MARK: tags

  func promptNewTag(at revision: String, label: String) {
    prompt = Prompt(
      title: "New Tag at \(label)",
      fields: [.init(label: "Name", placeholder: "v1.2.0"), .init(label: "Message", placeholder: "Optional: makes it annotated")],
      confirm: "Create Tag"
    ) { [weak self] values in
      await self?.run { try await $0.createTag(values[0], at: revision, message: values[1]) }
    }
  }

  func confirmDelete(_ tag: Tag) {
    confirmation = Confirmation(
      title: "Delete tag \(tag.name)?", message: "The tag is deleted locally. A pushed copy stays on the remote.",
      confirm: "Delete"
    ) { [weak self] in await self?.run { try await $0.deleteTag(tag.name) } }
  }

  func push(_ tag: Tag) async {
    guard let remote = await defaultRemote() else { return }
    await sync("Pushing") { try await $0.pushTag(tag.name, to: remote) }
  }

  // MARK: stashes

  func promptStash() {
    prompt = Prompt(
      title: "Stash Changes", fields: [.init(label: "Message", placeholder: "Optional")], confirm: "Stash"
    ) { [weak self] values in
      await self?.run { try await $0.stash(message: values[0]) }
    }
  }

  func apply(_ stash: Stash, drop: Bool) async {
    await run { try await $0.applyStash(stash.ref, drop: drop) }
  }

  func confirmDrop(_ stash: Stash) {
    confirmation = Confirmation(
      title: "Drop \(stash.ref)?", message: "Its changes are lost. This can't be undone.", confirm: "Drop"
    ) { [weak self] in
      await self?.run { try await $0.dropStash(stash.ref) }
      if case .stash(stash) = self?.sidebar { self?.sidebar = .allCommits }
    }
  }

  // MARK: file history and blame

  func fileHistory(_ path: String) async throws -> [Commit] {
    try await client.fileHistory(path)
  }

  func blame(_ path: String, at revision: String?) async throws -> [BlameLine] {
    try await client.blame(path, at: revision)
  }

  // MARK: partial staging

  /// Stages (or unstages) one hunk, or just `lines` of it.
  func apply(_ file: FileDiff, hunk: Int, lines: Set<Int>?, unstage: Bool) async {
    let patch = file.patch(hunk: hunk, lines: lines, reverse: unstage)
    await run { try await $0.applyToIndex(patch, reverse: unstage) }
  }
}
