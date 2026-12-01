import Foundation
import GitKit
import Observation

/// The pull/merge requests or the issues of a repository: the filtered list, the selected one with its comments
/// (and changed files for a request), and the actions on it. Loaded on demand, never polled.
@MainActor @Observable
final class ForgeModel {
  let kind: ForgeKind
  let client: CIClient
  /// Action failures go to the repository's banner; load failures stay quiet in `failure`.
  @ObservationIgnored private let report: (String) -> Void

  var filter: ForgeFilter = .open { didSet { reload() } }
  var mine = false { didSet { reload() } }
  var search = ""
  private(set) var items: [ForgeItem] = []
  private(set) var isLoading = false
  private(set) var failure: String?

  var selected: Int? {
    didSet {
      guard selected != oldValue else { return }
      files = nil
      loadDetail()
    }
  }
  private(set) var detail: ForgeDetail?
  /// Why the selected item or its files couldn't be loaded, shown in the detail pane instead of a spinner.
  private(set) var detailFailure: String?
  /// nil until the selected request's diff has loaded.
  private(set) var files: [FileDiff]?
  var selectedFile: String?
  /// The comment being written, kept per model so switching tabs doesn't lose it.
  var draft = ""
  /// The action running, e.g. "merge:12": its button shows a spinner, the others are disabled meanwhile.
  private(set) var busy: String?
  /// Who the CLI acts as: GitHub and GitLab refuse an approval of one's own request, so it isn't offered.
  private(set) var viewer: String?

  private var listTask: Task<Void, Never>?
  private var detailTask: Task<Void, Never>?
  private var loaded = false

  init(kind: ForgeKind, client: CIClient, report: @escaping (String) -> Void) {
    self.kind = kind
    self.client = client
    self.report = report
  }

  var numberPrefix: String { kind == .issue ? "#" : client.provider.numberPrefix }

  func loadIfNeeded() {
    guard !loaded else { return }
    reload()
    Task {
      do {
        viewer = try await client.viewer()
      } catch {
        NSLog("forge: couldn't tell who is signed in: \(error.localizedDescription)")
      }
    }
  }

  func isOwn(_ item: ForgeItem) -> Bool { viewer?.caseInsensitiveCompare(item.author) == .orderedSame }

  /// Token accounts on this host, for the account picker.
  var accounts: [ForgeAccounts.Account] { ForgeAccounts.all.filter { $0.host == client.host } }
  var account: ForgeAccounts.Account? { ForgeAccounts.choice(for: client) }

  func reload() {
    loaded = true
    listTask?.cancel()
    isLoading = true
    let (kind, filter, mine, search) = (kind, filter, mine, search)
    listTask = Task {
      do {
        let items = try await client.items(kind, filter: filter, mine: mine, search: search)
        guard !Task.isCancelled else { return }
        self.items = items
        failure = nil
        if selected == nil { selected = items.first?.number }
      } catch {
        if !Task.isCancelled { failure = error.localizedDescription }
      }
      if !Task.isCancelled { isLoading = false }
    }
  }

  private func loadDetail() {
    detailTask?.cancel()
    detailFailure = nil
    guard let number = selected else {
      detail = nil
      return
    }
    detailTask = Task {
      do {
        let d = try await client.detail(kind, number: number)
        if !Task.isCancelled { detail = d }
      } catch {
        if !Task.isCancelled { detailFailure = error.localizedDescription }
      }
    }
  }

  func loadFiles() async {
    guard kind == .pullRequest, let number = selected, files == nil else { return }
    do {
      let f = try await client.diff(ofRequest: number)
      guard selected == number else { return }
      files = f
      selectedFile = f.first?.path
    } catch {
      if selected == number { detailFailure = error.localizedDescription }
    }
  }

  // MARK: actions

  func comment() async {
    guard let number = selected else { return }
    let body = draft.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !body.isEmpty else { return }
    if await perform("comment", { try await $0.comment(self.kind, number: number, body: body) }) { draft = "" }
  }

  func review(_ verdict: ReviewVerdict) async {
    guard let number = selected else { return }
    let body = draft.trimmingCharacters(in: .whitespacesAndNewlines)
    if await perform(verdict == .approve ? "approve" : "requestChanges", { try await $0.review(number, verdict: verdict, body: body) }) { draft = "" }
  }

  /// Closes or reopens. From the composer (`withComment`), the draft is posted first when there is one.
  func setOpen(_ open: Bool, number: Int, withComment: Bool = false) async {
    let body = withComment && number == selected ? draft.trimmingCharacters(in: .whitespacesAndNewlines) : ""
    let key = "\(open ? "reopen" : "close"):\(number)"
    if !body.isEmpty {
      guard await perform(key, { try await $0.comment(self.kind, number: number, body: body) }) else { return }
      draft = ""
    }
    await perform(key) { try await $0.setOpen(self.kind, number: number, open: open) }
  }

  func merge(_ number: Int, method: MergeMethod) async {
    await perform("merge:\(number)") { try await $0.merge(number, method: method) }
  }

  func setDraft(_ draft: Bool, number: Int) async {
    await perform("draft:\(number)") { try await $0.setDraft(number, draft: draft) }
  }

  func checkout(_ number: Int) async {
    await perform("checkout:\(number)") { try await $0.checkout(number) }
  }

  func createIssue(title: String, body: String) async {
    await perform("issue") { try await $0.createIssue(title: title, body: body) }
  }

  /// Runs an action, then reloads the list and the open item so they show its effect. Returns false when it failed.
  @discardableResult
  private func perform(_ key: String, _ action: (CIClient) async throws -> Void) async -> Bool {
    busy = key
    defer { busy = nil }
    do {
      try await action(client)
    } catch {
      report(error.localizedDescription)
      return false
    }
    reload()
    loadDetail()
    return true
  }
}
