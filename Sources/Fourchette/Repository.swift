import Foundation
import GitKit
import Observation

enum SidebarItem: Hashable {
  case localChanges, allCommits, pullRequests, issues, pipelines
  case ref(sha: String, name: String)  // branch or tag: jump to its commit
  case stash(Stash)
}

/// State of one open repository. Views read it; only it talks to GitClient.
@MainActor @Observable
final class Repository: Identifiable {
  let id = UUID()
  let client: GitClient
  var root: URL { client.root }
  var name: String { root.lastPathComponent }

  // refs
  var branches: [Branch] = []
  var remotes: [Remote] = []
  var tags: [Tag] = []
  var stashes: [Stash] = []
  var status = WorkingTreeStatus()
  private(set) var remoteNames: Set<String> = []

  // history
  private(set) var commits: [Commit] = []
  private(set) var graph: [GraphRow] = []
  private(set) var graphWidth = 1
  private(set) var isLoadingHistory = false
  /// Bumped when `commits` is replaced (not appended), so the table knows to reload instead of insert.
  private(set) var historyGeneration = 0
  private var indexBySHA: [String: Int] = [:]

  // search
  var query = "" { didSet { scheduleSearch() } }
  private(set) var searchResults: [Commit]?

  // selection
  var sidebar: SidebarItem = .allCommits
  /// The detail pane shows the branch review instead of a commit, until a commit is picked again.
  var detailShowsReview = false
  var selectedSHA: String? {
    didSet {
      guard selectedSHA != oldValue else { return }
      detailShowsReview = false
      loadDetail()
    }
  }
  private(set) var detail: CommitDetail?
  private(set) var files: [FileDiff] = []
  var selectedFile: String?

  // local changes
  var selectedChange: (path: String, staged: Bool)? { didSet { loadChangeDiff() } }
  private(set) var changeDiff: FileDiff?
  private(set) var operation: PendingOperation?
  var commitMessage = ""
  var amend = false { didSet { if amend && !oldValue { prefillAmendMessage() } } }

  /// What a fetch, pull or push is doing right now ("Pushing"…), nil when idle.
  var syncing: String?
  var prompt: Prompt?
  var confirmation: Confirmation?
  var inspectedFile: InspectedFile?
  /// Pipelines and pull/merge requests, when the remote is on GitHub or GitLab and its CLI is installed.
  private(set) var ci: CIMonitor?
  /// Whenever the remote is on GitHub or GitLab and its CLI is installed; nothing loads until their tab is opened.
  private(set) var pullRequests: ForgeModel?
  private(set) var issues: ForgeModel?
  private(set) var pipelines: PipelinesModel?
  @ObservationIgnored private(set) lazy var review = ReviewModel(repo: self)

  var error: String?

  private var historyTask: Task<Void, Never>?
  private var detailTask: Task<Void, Never>?
  private var searchTask: Task<Void, Never>?
  private var changeTask: Task<Void, Never>?
  private var watcher: FileWatcher?
  /// A change seen while a refresh from disk runs, handled by one more pass when it ends so git runs never overlap.
  /// The value says whether the git dir changed, i.e. whether refs may have moved.
  private var pendingDiskChange: Bool?
  private var isRefreshingFromDisk = false
  private var refsSignature = ""

  static let firstPage = 300
  static let pageSize = 5_000

  init(client: GitClient) {
    self.client = client
  }

  static func open(_ url: URL) async throws -> Repository {
    let repo = Repository(client: try await GitClient.open(url))
    await repo.refreshRefs()
    await repo.refreshStatus()
    repo.reloadHistory()
    await repo.startWatching()
    await repo.startForge()
    // FOURCHETTE_SIDEBAR=pullRequests|issues|pipelines opens that entry at launch, with FOURCHETTE_SNAPSHOT to check the forge views.
    switch ProcessInfo.processInfo.environment["FOURCHETTE_SIDEBAR"] {
    case "pullRequests": repo.sidebar = .pullRequests
    case "issues": repo.sidebar = .issues
    case "pipelines": repo.sidebar = .pipelines
    default: break
    }
    return repo
  }

  func close() {
    historyTask?.cancel()
    detailTask?.cancel()
    searchTask?.cancel()
    changeTask?.cancel()
    ci?.stop()
    watcher = nil
  }

  // MARK: refresh

  /// Returns true when any ref moved, which means history must be reloaded.
  @discardableResult
  func refreshRefs() async -> Bool {
    do {
      let r = try await client.refs()
      branches = r.branches
      remotes = r.remotes
      tags = r.tags
      remoteNames = Set(r.remotes.map(\.name))
      stashes = try await client.stashes()
      let head = (try? await client.string(["rev-parse", "HEAD"])) ?? ""
      let sig =
        head
        + (r.branches.map(\.sha) + r.remotes.flatMap { $0.branches.map(\.sha) } + r.tags.map(\.sha))
        .joined()
      defer { refsSignature = sig }
      return sig != refsSignature
    } catch {
      self.error = error.localizedDescription
      return false
    }
  }

  func refreshStatus() async {
    do {
      status = try await client.status()
      operation = try await client.pendingOperation()
    } catch { self.error = error.localizedDescription }
    if let c = selectedChange { selectedChange = c }  // reload the shown diff
  }

  private func startWatching() async {
    let gitDir = (try? await client.gitDir()) ?? root.appendingPathComponent(".git")
    watcher = FileWatcher(paths: [root.path, gitDir.path]) { [weak self] paths in
      Task { @MainActor in await self?.filesChanged(paths, gitDir: gitDir.path) }
    }
  }

  private func filesChanged(_ paths: [String], gitDir: String) async {
    let inGit = paths.contains {
      $0.hasPrefix(gitDir) && !$0.hasSuffix(".lock") && !$0.contains("/objects/")
    }
    let inTree = paths.contains { !$0.hasPrefix(gitDir) }
    guard inGit || inTree else { return }
    pendingDiskChange = (pendingDiskChange ?? false) || inGit
    guard !isRefreshingFromDisk else { return }
    isRefreshingFromDisk = true
    defer { isRefreshingFromDisk = false }
    while let gitChanged = pendingDiskChange {
      pendingDiskChange = nil
      if gitChanged, await refreshRefs() {
        reloadHistory()
        refreshCI()
      }
      await refreshStatus()
    }
  }

  /// Starts or stops following CI. Opt-in: it runs gh/glab in the background and spends the user's API quota.
  func setCIEnabled(_ enabled: Bool) async {
    guard enabled else {
      ci?.stop()
      ci = nil
      return
    }
    guard ci == nil, let monitor = await CIMonitor.make(for: client), ci == nil else { return }
    ci = monitor
    refreshCI()
  }

  func refreshCI() { ci?.refresh() }

  private func startForge() async {
    guard let client = await CIMonitor.client(for: client) else { return }
    let report: (String) -> Void = { [weak self] in self?.error = $0 }
    pullRequests = ForgeModel(kind: .pullRequest, client: client, report: report)
    issues = ForgeModel(kind: .issue, client: client, report: report)
    pipelines = PipelinesModel(client: client, report: report)
  }

  /// Acts as another account on the same host: the lists, actions and CI all switch to it.
  func useForgeAccount(_ account: ForgeAccounts.Account?) async {
    guard let current = pullRequests?.client else { return }
    ForgeAccounts.choose(account, for: current)
    await startForge()
    if ci != nil {
      await setCIEnabled(false)
      await setCIEnabled(true)
    }
  }

  /// The model behind the selected Pull Requests or Issues entry.
  var forge: ForgeModel? {
    switch sidebar {
    case .pullRequests: pullRequests
    case .issues: issues
    default: nil
    }
  }

  // MARK: history

  func reloadHistory() {
    historyTask?.cancel()
    isLoadingHistory = true
    historyTask = Task {
      let started = ContinuousClock.now
      let timing = ProcessInfo.processInfo.environment["FOURCHETTE_TIMING"] != nil
      var layout = GraphLayout(paletteSize: 8)
      var loaded: [Commit] = []
      var rows: [GraphRow] = []
      var limit = Self.firstPage
      do {
        while !Task.isCancelled {
          let page = try await client.log(skip: loaded.count, limit: limit)
          loaded += page
          rows += layout.append(page)
          if loaded.count == page.count {
            // First page replaces whatever was shown; later pages append.
            replaceHistory(loaded, rows)
            if timing { NSLog("history: first page in \(ContinuousClock.now - started)") }
          } else {
            appendHistory(page, Array(rows.suffix(page.count)))
          }
          if page.count < limit { break }
          limit = Self.pageSize
        }
      } catch is CancellationError {
      } catch GitError.cancelled {
      } catch {
        self.error = error.localizedDescription
      }
      if !Task.isCancelled {
        isLoadingHistory = false
        if timing { NSLog("history: \(loaded.count) commits in \(ContinuousClock.now - started)") }
      }
    }
  }

  private func replaceHistory(_ c: [Commit], _ g: [GraphRow]) {
    commits = c
    graph = g
    indexBySHA = Dictionary(c.enumerated().map { ($1.sha, $0) }, uniquingKeysWith: { a, _ in a })
    graphWidth = g.map(\.width).max() ?? 1
    historyGeneration += 1
    if selectedSHA == nil || indexBySHA[selectedSHA!] == nil { selectedSHA = c.first?.sha }
  }

  private func appendHistory(_ c: [Commit], _ g: [GraphRow]) {
    let base = commits.count
    for (i, x) in c.enumerated() where indexBySHA[x.sha] == nil { indexBySHA[x.sha] = base + i }
    commits += c
    graph += g
    graphWidth = max(graphWidth, g.map(\.width).max() ?? 1)
  }

  func index(of sha: String) -> Int? { indexBySHA[sha] }

  // MARK: search

  private func scheduleSearch() {
    searchTask?.cancel()
    let q = query.trimmingCharacters(in: .whitespaces)
    guard !q.isEmpty else {
      searchResults = nil
      return
    }
    searchTask = Task {
      try? await Task.sleep(for: .milliseconds(250))  // debounce typing
      guard !Task.isCancelled else { return }
      do {
        let r = try await client.search(q)
        if !Task.isCancelled { searchResults = r }
      } catch {
        if !Task.isCancelled { self.error = error.localizedDescription }
      }
    }
  }

  // MARK: detail

  private func loadDetail() {
    detailTask?.cancel()
    guard let sha = selectedSHA else {
      detail = nil
      files = []
      return
    }
    detailTask = Task {
      do {
        async let d = client.detail(sha)
        async let f = client.diff(commit: sha)
        let (detail, files) = try await (d, f)
        guard !Task.isCancelled else { return }
        self.detail = detail
        self.files = files
        self.selectedFile = files.first?.path
      } catch is CancellationError {
      } catch GitError.cancelled {
      } catch {
        if !Task.isCancelled { self.error = error.localizedDescription }
      }
    }
  }

  private func loadChangeDiff() {
    changeTask?.cancel()
    guard let c = selectedChange else {
      changeDiff = nil
      return
    }
    // Conflicted files show whole, markers included: their combined diff isn't a plain patch.
    let unstaged = status.entries.first { $0.path == c.path }?.unstaged
    let untracked = (unstaged == .untracked || unstaged == .unmerged) && !c.staged
    changeTask = Task {
      do {
        let d =
          untracked
          ? try await client.diff(untracked: c.path)
          : try await client.diff(staged: c.staged, paths: [c.path])
        if !Task.isCancelled { changeDiff = d.first }
      } catch {
        if !Task.isCancelled { self.error = error.localizedDescription }
      }
    }
  }

  // MARK: index and working tree

  func stage(_ paths: [String]) async {
    await perform { try await $0.stage(paths) }
    follow(paths, staged: true)
  }

  func unstage(_ paths: [String]) async {
    await perform { try await $0.unstage(paths) }
    follow(paths, staged: false)
  }

  /// Irreversible: the view confirms with the user before calling this.
  func discard(_ paths: [String]) async {
    let untracked = Set(status.entries.filter { $0.unstaged == .untracked }.map(\.path))
    await perform {
      try await $0.discard(
        tracked: paths.filter { !untracked.contains($0) }, untracked: paths.filter(untracked.contains))
    }
    if let c = selectedChange, paths.contains(c.path), !c.staged { selectedChange = nil }
  }

  private func perform(_ op: (GitClient) async throws -> Void) async {
    do { try await op(client) } catch { self.error = error.localizedDescription }
    await refreshStatus()
  }

  /// The shown diff follows a file that just moved between Unstaged and Staged.
  private func follow(_ paths: [String], staged: Bool) {
    guard let c = selectedChange, paths.contains(c.path) else { return }
    let entry = status.entries.first { $0.path == c.path }
    if staged ? entry?.staged != nil : entry?.unstaged != nil { selectedChange = (c.path, staged) }
  }
}
