import Foundation

/// One pipeline (GitLab) or workflow run (GitHub), for the CI/CD list.
public struct CIRun: Identifiable, Hashable, Sendable {
  public let id: String
  /// GitLab's per-project pipeline number, GitHub's run number.
  public let number: Int
  /// The commit title on GitHub; GitLab's list doesn't send it.
  public let title: String?
  /// GitHub's workflow name; nil on GitLab.
  public let workflow: String?
  public let ref: String
  public let sha: String
  public let status: CIStatus
  public let actor: String?
  /// What started it: push, pull_request, schedule, merge_request_event…
  public let event: String?
  public let createdAt: Date?
  public let updatedAt: Date?
  public let url: URL?

  /// Wall time so far, or until its last update once finished.
  public var duration: TimeInterval? {
    guard let createdAt else { return nil }
    return ((status.isActive ? nil : updatedAt) ?? .now).timeIntervalSince(createdAt)
  }
}

extension CIClient {
  /// shortcut: the 50 most recent runs only, paginate if someone needs older ones in the app.
  public static let runListLimit = 50

  public func runs(failedOnly: Bool = false) async throws -> [CIRun] {
    switch provider {
    case .github:
      let filter = failedOnly ? "&status=failure" : ""
      return try PipelineParse.githubRuns(try await api("repos/\(project)/actions/runs?per_page=\(Self.runListLimit)\(filter)"))
    case .gitlab:
      let filter = failedOnly ? "&status=failed" : ""
      return try PipelineParse.gitlabRuns(try await api("projects/\(encodedProject)/pipelines?per_page=\(Self.runListLimit)\(filter)"))
    }
  }

  /// shortcut: the first 100 jobs only, paginate if a pipeline ever runs more.
  public func jobs(of run: CIRun) async throws -> [CIJob] {
    switch provider {
    case .github: try PipelineParse.githubJobs(try await api("repos/\(project)/actions/runs/\(run.id)/jobs?per_page=100"))
    case .gitlab: try CIParse.gitlabJobs(try await api("projects/\(encodedProject)/pipelines/\(run.id)/jobs?per_page=100"))
    }
  }

  /// Runs the failed jobs again (GitHub) or retries the pipeline's failed jobs (GitLab).
  public func retry(_ run: CIRun) async throws {
    switch provider {
    case .github: _ = try await self.run(["run", "rerun", run.id, "--failed", "--repo", "\(host)/\(project)"])
    case .gitlab: _ = try await api("projects/\(encodedProject)/pipelines/\(run.id)/retry", method: "POST")
    }
  }

  public func cancel(_ run: CIRun) async throws {
    switch provider {
    case .github: _ = try await self.run(["run", "cancel", run.id, "--repo", "\(host)/\(project)"])
    case .gitlab: _ = try await api("projects/\(encodedProject)/pipelines/\(run.id)/cancel", method: "POST")
    }
  }
}

enum PipelineParse {
  private struct GithubRuns: Decodable {
    struct Run: Decodable {
      struct Actor: Decodable { let login: String }
      let id: Int
      let runNumber: Int
      let name: String?
      let displayTitle: String?
      let headBranch: String?
      let headSha: String
      let status: String
      let conclusion: String?
      let event: String?
      let actor: Actor?
      let createdAt: Date?
      let updatedAt: Date?
      let htmlUrl: URL?
    }
    let workflowRuns: [Run]
  }

  static func githubRuns(_ data: Data) throws -> [CIRun] {
    try CIParse.decode(GithubRuns.self, data).workflowRuns.map {
      CIRun(
        id: String($0.id), number: $0.runNumber, title: $0.displayTitle, workflow: $0.name, ref: $0.headBranch ?? "",
        sha: $0.headSha, status: .github(status: $0.status, conclusion: $0.conclusion), actor: $0.actor?.login,
        event: $0.event, createdAt: $0.createdAt, updatedAt: $0.updatedAt, url: $0.htmlUrl)
    }
  }

  private struct GithubJobs: Decodable {
    struct Job: Decodable {
      let id: Int
      let name: String
      let status: String
      let conclusion: String?
      let htmlUrl: URL?
      let startedAt: Date?
      let completedAt: Date?
    }
    let jobs: [Job]
  }

  /// A job that hasn't started yet carries a placeholder start date; it's dropped so no duration is shown.
  static func githubJobs(_ data: Data) throws -> [CIJob] {
    try CIParse.decode(GithubJobs.self, data).jobs.map {
      let status = CIStatus.github(status: $0.status, conclusion: $0.conclusion)
      return CIJob(
        id: String($0.id), name: $0.name, stage: nil, status: status, url: $0.htmlUrl,
        startedAt: status == .pending ? nil : $0.startedAt, finishedAt: $0.completedAt, isManaged: true)
    }
  }

  private struct GitlabRun: Decodable {
    let id: Int
    let iid: Int?
    let sha: String
    let ref: String
    let status: String
    let source: String?
    let createdAt: Date?
    let updatedAt: Date?
    let webUrl: URL?
  }

  static func gitlabRuns(_ data: Data) throws -> [CIRun] {
    try CIParse.decode([GitlabRun].self, data).map {
      CIRun(
        id: String($0.id), number: $0.iid ?? $0.id, title: nil, workflow: nil, ref: $0.ref, sha: $0.sha,
        status: .gitlab($0.status), actor: nil, event: $0.source, createdAt: $0.createdAt, updatedAt: $0.updatedAt, url: $0.webUrl)
    }
  }
}
