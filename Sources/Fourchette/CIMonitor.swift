import AppKit
import GitKit
import Observation

/// CI state of one repository: pipelines by commit and open pull/merge requests.
/// Polls fast while a pipeline is pending or running (or just after refs moved), slowly otherwise, and not while the app is in the background.
@MainActor @Observable
final class CIMonitor {
  let client: CIClient
  private(set) var pipelines: [String: CIPipeline] = [:]
  private(set) var changeRequests: [ChangeRequest] = []
  /// Why the last refresh failed (CLI not logged in, offline…). Shown quietly, never as a banner on every poll.
  private(set) var failure: String?
  private var checked: Set<String> = []
  private var pollTask: Task<Void, Never>?

  static let activeInterval: Duration = .seconds(10)
  static let idleInterval: Duration = .seconds(60)
  /// After a push the provider takes a few seconds to register the pipeline, so a first empty answer proves nothing.
  static let settleTime: Duration = .seconds(120)
  static let maxTrackedCommits = 20

  init(client: CIClient) {
    self.client = client
  }

  /// A monitor for the repository's `origin` (or first) remote, nil when it isn't on a supported host or the CLI is missing.
  static func make(for git: GitClient) async -> CIMonitor? {
    do {
      let remotes = try await git.remoteNames()
      guard let remote = remotes.contains("origin") ? "origin" : remotes.first else { return nil }
      let url = try await git.string(["remote", "get-url", remote]).trimmingCharacters(in: .whitespacesAndNewlines)
      return CIClient.detect(remoteURL: url, root: git.root).map(CIMonitor.init)
    } catch {
      NSLog("ci: no remote to follow: \(error.localizedDescription)")
      return nil
    }
  }

  var requestNoun: String { client.provider.requestNoun }
  var numberPrefix: String { client.provider.numberPrefix }

  func status(of sha: String) -> CIStatus? { pipelines[sha]?.status }

  func stop() { pollTask?.cancel() }

  /// Reloads requests and the pipelines of `shas` plus every request head now, then keeps them live until the next refresh.
  func refresh(_ shas: [String]) {
    pollTask?.cancel()
    let tracked = Array(shas.prefix(Self.maxTrackedCommits))
    let fastUntil = ContinuousClock.now + Self.settleTime
    pollTask = Task {
      var lastLoad: ContinuousClock.Instant?
      while !Task.isCancelled {
        let busy = ContinuousClock.now < fastUntil || pipelines.values.contains(where: \.status.isActive)
        let interval = busy ? Self.activeInterval : Self.idleInterval
        if NSApp.isActive, lastLoad.map({ ContinuousClock.now - $0 >= interval }) ?? true {
          await load(tracked)
          lastLoad = .now
        }
        do { try await Task.sleep(for: Self.activeInterval) } catch { return }  // cancelled by a newer refresh or close
      }
    }
  }

  /// Loads one commit's pipeline once, for the commit shown in the detail pane.
  func loadIfNeeded(_ sha: String) async {
    guard !checked.contains(sha) else { return }
    checked.insert(sha)
    await loadPipelines([sha])
  }

  func log(of job: CIJob) async throws -> String { try await client.log(of: job) }

  func retry(_ job: CIJob, of sha: String) async {
    do {
      try await client.retry(job)
      refresh([sha])
    } catch {
      failure = error.localizedDescription
    }
  }

  private func load(_ shas: [String]) async {
    do {
      changeRequests = try await client.changeRequests()
      failure = nil
    } catch {
      failure = error.localizedDescription
      return
    }
    // Known commits are reloaded too: a pipeline that was running may have finished.
    let tracked = Set(shas + changeRequests.map(\.sha) + pipelines.filter { $0.value.status.isActive }.map(\.key))
    await loadPipelines(Array(tracked))
  }

  private func loadPipelines(_ shas: [String]) async {
    let client = client
    let results = await withTaskGroup(of: (String, Result<CIPipeline?, Error>).self) { group in
      for sha in shas {
        group.addTask { (sha, await Result(catching: { try await client.pipeline(for: sha) })) }
      }
      var collected: [(String, Result<CIPipeline?, Error>)] = []
      for await result in group { collected.append(result) }
      return collected
    }
    for (sha, result) in results {
      checked.insert(sha)
      switch result {
      case .success(let pipeline): pipelines[sha] = pipeline
      case .failure(let error): failure = error.localizedDescription
      }
    }
  }
}

extension Result where Failure == Error {
  init(catching body: () async throws -> Success) async {
    do { self = .success(try await body()) } catch { self = .failure(error) }
  }
}
