import AppKit
import GitKit
import Observation

/// CI state of one repository: a status per recent commit for badges, open pull/merge requests, and the jobs of the
/// commit open in the detail pane. Polls fast while something runs (or just after refs moved), slowly otherwise,
/// and not while the app is in the background.
@MainActor @Observable
final class CIMonitor {
  let client: CIClient
  private(set) var statuses: [String: CIStatus] = [:]
  private(set) var pipelines: [String: CIPipeline] = [:]
  /// Open pull/merge requests, for their check badges.
  private(set) var changeRequests: [ForgeItem] = []
  /// Why the last load failed (CLI not logged in, offline…). Shown quietly in the detail, never as a banner.
  private(set) var failure: String?
  /// The commit open in the detail pane: the only one whose jobs are loaded and kept live.
  private var focus: String?
  private var pollTask: Task<Void, Never>?

  static let activeInterval: Duration = .seconds(10)
  static let idleInterval: Duration = .seconds(60)
  /// After a push the provider takes a few seconds to register the pipeline, so a first empty answer proves nothing.
  static let settleTime: Duration = .seconds(120)

  init(client: CIClient) {
    self.client = client
  }

  /// A monitor for the repository's `origin` (or first) remote, nil when it isn't on a supported host or the CLI is missing.
  static func make(for git: GitClient) async -> CIMonitor? {
    await client(for: git).map(CIMonitor.init)
  }

  static func client(for git: GitClient) async -> CIClient? {
    do {
      let remotes = try await git.remoteNames()
      guard let remote = remotes.contains("origin") ? "origin" : remotes.first else { return nil }
      let url = try await git.string(["remote", "get-url", remote]).trimmingCharacters(in: .whitespacesAndNewlines)
      guard let client = await CIClient.detect(remoteURL: url, root: git.root) else { return nil }
      return await ForgeAccounts.pick(for: client)
    } catch {
      NSLog("ci: no remote to follow: \(error.localizedDescription)")
      return nil
    }
  }

  func status(of sha: String) -> CIStatus? {
    pipelines[sha]?.status ?? statuses[sha] ?? changeRequests.first { $0.sha == sha }?.status
  }

  func stop() { pollTask?.cancel() }

  /// Loads everything now, then keeps it live until the next refresh.
  func refresh() {
    pollTask?.cancel()
    let fastUntil = ContinuousClock.now + Self.settleTime
    pollTask = Task {
      var lastLoad: ContinuousClock.Instant?
      while !Task.isCancelled {
        let busy =
          ContinuousClock.now < fastUntil || statuses.values.contains(where: \.isActive)
          || changeRequests.contains { $0.status?.isActive == true }
          || focus.flatMap { pipelines[$0]?.status.isActive } == true
        let interval = busy ? Self.activeInterval : Self.idleInterval
        // No NSApp in the terminal version: there the screen is always in front.
        if NSApp?.isActive ?? true, lastLoad.map({ ContinuousClock.now - $0 >= interval }) ?? true {
          await load()
          lastLoad = .now
        }
        do { try await Task.sleep(for: Self.activeInterval) } catch { return }  // cancelled by a newer refresh or close
      }
    }
  }

  /// The detail pane opened `sha`: load its jobs now unless they're known and finished.
  func show(_ sha: String) async {
    focus = sha
    if let known = pipelines[sha], !known.status.isActive { return }
    await loadFocus()
  }

  func log(of job: CIJob) async throws -> String { try await client.log(of: job) }

  func retry(_ job: CIJob) async {
    do {
      try await client.retry(job)
      refresh()
    } catch {
      failure = error.localizedDescription
    }
  }

  /// The three loads run side by side and each shows up as soon as it lands: the open commit first, usually.
  private func load() async {
    async let focus: Void = loadFocus()
    async let requests: Void = loadRequests()
    async let recent: Void = loadStatuses()
    _ = await (focus, requests, recent)
  }

  private func loadRequests() async {
    do {
      changeRequests = try await client.items(.pullRequest, filter: .open, mine: false, search: "")
    } catch {
      failure = error.localizedDescription
    }
  }

  private func loadStatuses() async {
    do { statuses = try await client.recentStatuses() } catch { failure = error.localizedDescription }
  }

  private func loadFocus() async {
    guard let sha = focus else { return }
    do {
      pipelines[sha] = try await client.pipeline(for: sha)
      failure = nil
    } catch {
      failure = error.localizedDescription
    }
  }
}
