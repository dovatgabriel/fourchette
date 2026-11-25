import Foundation

/// Ordered by how much it matters in a rollup: one failed job makes the whole pipeline failed.
public enum CIStatus: Int, Comparable, Sendable {
  case skipped, manual, success, canceled, pending, running, failed

  public static func < (a: CIStatus, b: CIStatus) -> Bool { a.rawValue < b.rawValue }

  /// Still worth polling.
  public var isActive: Bool { self == .pending || self == .running }

  static func github(status: String, conclusion: String?) -> CIStatus {
    switch status {
    case "in_progress": return .running
    case "completed": break
    default: return .pending  // queued, waiting, requested, pending
    }
    switch conclusion {
    case "success", "neutral": return .success
    case "cancelled": return .canceled
    case "skipped", "stale": return .skipped
    default: return .failed  // failure, timed_out, action_required, startup_failure
    }
  }

  static func gitlab(_ status: String) -> CIStatus {
    switch status {
    case "running": .running
    case "success": .success
    case "failed": .failed
    case "canceled", "canceling": .canceled
    case "skipped": .skipped
    case "manual": .manual
    default: .pending  // created, waiting_for_resource, preparing, pending, scheduled
    }
  }
}

public struct CIJob: Identifiable, Hashable, Sendable {
  public let id: String
  public let name: String
  /// GitLab stage; nil on GitHub.
  public let stage: String?
  public let status: CIStatus
  public let url: URL?
  public let startedAt: Date?
  public let finishedAt: Date?
  /// False for GitHub checks reported by apps other than Actions: their logs and reruns live elsewhere.
  public let isManaged: Bool

  public var duration: TimeInterval? {
    guard let startedAt else { return nil }
    return (finishedAt ?? .now).timeIntervalSince(startedAt)
  }
}

public struct CIPipeline: Hashable, Sendable {
  public let status: CIStatus
  public let url: URL?
  public let jobs: [CIJob]
}

/// A GitHub pull request or a GitLab merge request.
public struct ChangeRequest: Identifiable, Hashable, Sendable {
  public var id: Int { number }
  public let number: Int
  public let title: String
  public let branch: String
  public let sha: String
  public let url: URL?
  public let isDraft: Bool
  /// Rollup of the head commit's checks when the listing provides it (GitHub), nil otherwise.
  public let status: CIStatus?
}

public enum CIError: Error, LocalizedError, Equatable {
  case commandFailed(tool: String, stderr: String)
  case unreadable(String)

  public var errorDescription: String? {
    switch self {
    case .commandFailed(let tool, let stderr):
      "\(tool) failed: \(stderr.trimmingCharacters(in: .whitespacesAndNewlines))"
    case .unreadable(let what): "Unreadable CI data: \(what)"
    }
  }
}

/// Pipelines, jobs and pull/merge requests through the `gh` or `glab` CLI, so their login is reused and no token is stored.
public actor CIClient {
  public enum Provider: Sendable {
    case github, gitlab

    var tool: String { self == .github ? "gh" : "glab" }
    public var requestNoun: String { self == .github ? "Pull Requests" : "Merge Requests" }
    public var numberPrefix: String { self == .github ? "#" : "!" }
  }

  public nonisolated let provider: Provider
  let toolPath: String
  let host: String
  /// "owner/repo" on GitHub, "group/subgroup/project" on GitLab.
  let project: String
  let root: URL

  static let searchPaths = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"]
  public static let logTailLines = 400

  init(provider: Provider, toolPath: String, host: String, project: String, root: URL) {
    self.provider = provider
    self.toolPath = toolPath
    self.host = host
    self.project = project
    self.root = root
  }

  /// A client for the repository behind `remoteURL`, or nil when its host isn't recognised or the CLI isn't installed.
  /// shortcut: providers are recognised by "github" / "gitlab" in the host name; a self-hosted GitLab on another domain needs a setting.
  public static func detect(remoteURL: String, root: URL) -> CIClient? {
    guard let (host, project) = parseRemote(remoteURL) else { return nil }
    let provider: Provider
    if host.contains("github") {
      provider = .github
    } else if host.contains("gitlab") {
      provider = .gitlab
    } else {
      return nil
    }
    guard let tool = findTool(provider.tool) else { return nil }
    return CIClient(provider: provider, toolPath: tool, host: host, project: project, root: root)
  }

  /// Host and project path from an SSH (`git@host:a/b.git`, `ssh://git@host:22/a/b`) or HTTPS remote URL.
  static func parseRemote(_ url: String) -> (host: String, project: String)? {
    var host: String, path: String
    if let parsed = URL(string: url), let h = parsed.host, parsed.scheme != nil {
      host = h
      path = parsed.path
    } else if let at = url.firstIndex(of: "@"), let colon = url[at...].firstIndex(of: ":") {
      host = String(url[url.index(after: at)..<colon])
      path = String(url[url.index(after: colon)...])
    } else {
      return nil
    }
    path = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    if path.hasSuffix(".git") { path.removeLast(4) }
    guard !host.isEmpty, path.contains("/") else { return nil }
    return (host.lowercased(), path)
  }

  /// Apps launched from Finder get a minimal PATH, so Homebrew's directories are searched explicitly.
  static func findTool(_ name: String) -> String? {
    let path = ProcessInfo.processInfo.environment["PATH"]?.split(separator: ":").map(String.init) ?? []
    return (path + searchPaths).map { "\($0)/\(name)" }.first { FileManager.default.isExecutableFile(atPath: $0) }
  }

  // MARK: queries

  /// The pipeline (GitLab) or check runs (GitHub) of a commit, nil when it has none.
  /// shortcut: reads the first 100 check runs / jobs only, paginate if a repo ever runs more per commit.
  public func pipeline(for sha: String) async throws -> CIPipeline? {
    switch provider {
    case .github:
      // A job that `needs` another only becomes a check run once queued; its workflow run stays in progress meanwhile.
      async let checks = api("repos/\(project)/commits/\(sha)/check-runs?per_page=100")
      async let workflows = api("repos/\(project)/actions/runs?head_sha=\(sha)&per_page=100")
      return try CIParse.githubChecks(try await checks, workflows: try await workflows)
    case .gitlab:
      guard let pipeline = try CIParse.gitlabPipelines(try await api("projects/\(encodedProject)/pipelines?sha=\(sha)&per_page=1")).first
      else { return nil }
      let jobs = try CIParse.gitlabJobs(try await api("projects/\(encodedProject)/pipelines/\(pipeline.id)/jobs?per_page=100"))
      return CIPipeline(status: pipeline.status, url: pipeline.url, jobs: jobs)
    }
  }

  /// Overall status of the commits with the most recent pipelines (GitHub: Actions workflow runs), in one request.
  /// Enough for badges; jobs come from `pipeline(for:)` when a commit is opened.
  public func recentStatuses() async throws -> [String: CIStatus] {
    switch provider {
    case .github: try CIParse.githubRecentStatuses(try await api("repos/\(project)/actions/runs?per_page=100"))
    case .gitlab: try CIParse.gitlabRecentStatuses(try await api("projects/\(encodedProject)/pipelines?per_page=100"))
    }
  }

  public func changeRequests() async throws -> [ChangeRequest] {
    switch provider {
    case .github:
      return try CIParse.githubPulls(
        try await run(["pr", "list", "--repo", "\(host)/\(project)", "--json", "number,title,headRefName,headRefOid,url,isDraft,statusCheckRollup", "--limit", "50"]))
    case .gitlab:
      return try CIParse.gitlabMerges(try await api("projects/\(encodedProject)/merge_requests?state=opened&per_page=50"))
    }
  }

  /// The end of a finished job's log. On GitHub only failed steps are kept when the job failed.
  public func log(of job: CIJob) async throws -> String {
    let text: String
    switch provider {
    case .github:
      let which = job.status == .failed ? "--log-failed" : "--log"
      text = String(decoding: try await run(["run", "view", "--repo", "\(host)/\(project)", "--job", job.id, which]), as: UTF8.self)
    case .gitlab:
      text = CIParse.cleanTrace(String(decoding: try await api("projects/\(encodedProject)/jobs/\(job.id)/trace"), as: UTF8.self))
    }
    return text.split(separator: "\n", omittingEmptySubsequences: false).suffix(Self.logTailLines).joined(separator: "\n")
  }

  public func retry(_ job: CIJob) async throws {
    switch provider {
    case .github: _ = try await run(["run", "rerun", "--repo", "\(host)/\(project)", "--job", job.id])
    case .gitlab: _ = try await api("projects/\(encodedProject)/jobs/\(job.id)/retry", method: "POST")
    }
  }

  // MARK: execution

  private var encodedProject: String { project.replacingOccurrences(of: "/", with: "%2F") }

  private func api(_ endpoint: String, method: String = "GET") async throws -> Data {
    try await run(["api", "--hostname", host, "--method", method, endpoint])
  }

  private func run(_ args: [String]) async throws -> Data {
    var env = ProcessInfo.processInfo.environment
    env["PATH"] = ([env["PATH"]].compactMap { $0 } + Self.searchPaths).joined(separator: ":")  // both CLIs call git
    env["GH_PROMPT_DISABLED"] = "1"
    env["GH_NO_UPDATE_NOTIFIER"] = "1"
    env["NO_COLOR"] = "1"
    let result: Subprocess.Result
    do {
      result = try await Subprocess.run(toolPath, args, in: root, environment: env)
    } catch is Subprocess.LaunchFailed {
      throw CIError.commandFailed(tool: provider.tool, stderr: "could not start \(toolPath)")
    }
    guard result.status == 0 else {
      throw CIError.commandFailed(tool: provider.tool, stderr: String(decoding: result.stderr, as: UTF8.self))
    }
    return result.stdout
  }
}

/// JSON from the GitHub and GitLab APIs into CI models.
enum CIParse {
  private static let decoder: JSONDecoder = {
    let d = JSONDecoder()
    d.keyDecodingStrategy = .convertFromSnakeCase
    d.dateDecodingStrategy = .custom { decoder in
      let s = try decoder.singleValueContainer().decode(String.self)
      let f = ISO8601DateFormatter()
      f.formatOptions = s.contains(".") ? [.withInternetDateTime, .withFractionalSeconds] : [.withInternetDateTime]
      guard let date = f.date(from: s) else { throw CIError.unreadable("date \(s)") }
      return date
    }
    return d
  }()

  private static func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
    do { return try decoder.decode(type, from: data) } catch { throw CIError.unreadable("\(T.self): \(error)") }
  }

  private struct GithubChecks: Decodable {
    struct Run: Decodable {
      struct App: Decodable { let slug: String? }
      let id: Int
      let name: String
      let status: String
      let conclusion: String?
      let htmlUrl: URL?
      let startedAt: Date?
      let completedAt: Date?
      let app: App?
    }
    let checkRuns: [Run]
  }

  private struct GithubWorkflowRuns: Decodable {
    struct Run: Decodable {
      let headSha: String
      let status: String
      let conclusion: String?
    }
    let workflowRuns: [Run]
  }

  /// Several workflows can run on one commit: the worst status wins.
  static func githubRecentStatuses(_ data: Data) throws -> [String: CIStatus] {
    try decode(GithubWorkflowRuns.self, data).workflowRuns.reduce(into: [:]) { result, run in
      let status = CIStatus.github(status: run.status, conclusion: run.conclusion)
      result[run.headSha] = max(result[run.headSha] ?? status, status)
    }
  }

  /// Check runs in start order, rolled up with the workflow runs so a workflow between two jobs still counts as running.
  static func githubChecks(_ checks: Data, workflows: Data) throws -> CIPipeline? {
    let runs = try decode(GithubChecks.self, checks).checkRuns
    let workflowStatuses = try decode(GithubWorkflowRuns.self, workflows).workflowRuns.map {
      CIStatus.github(status: $0.status, conclusion: $0.conclusion)
    }
    guard !runs.isEmpty || !workflowStatuses.isEmpty else { return nil }
    let jobs = runs.map {
      CIJob(
        id: String($0.id), name: $0.name, stage: nil, status: .github(status: $0.status, conclusion: $0.conclusion),
        url: $0.htmlUrl, startedAt: $0.startedAt, finishedAt: $0.completedAt, isManaged: $0.app?.slug == "github-actions")
    }
    .sorted { ($0.startedAt ?? .distantFuture) < ($1.startedAt ?? .distantFuture) }
    return CIPipeline(status: (jobs.map(\.status) + workflowStatuses).max() ?? .skipped, url: nil, jobs: jobs)
  }

  private struct GithubPull: Decodable {
    /// A check run (`status` + `conclusion`) or a legacy commit status (`state`), in GraphQL's upper case.
    struct Check: Decodable {
      let status: String?
      let conclusion: String?
      let state: String?

      var ciStatus: CIStatus {
        switch state {
        case "SUCCESS": .success
        case "FAILURE", "ERROR": .failed
        case .some: .pending  // PENDING, EXPECTED
        case nil: .github(status: status?.lowercased() ?? "", conclusion: conclusion?.lowercased())
        }
      }
    }
    let number: Int
    let title: String
    let headRefName: String
    let headRefOid: String
    let url: URL?
    let isDraft: Bool
    let statusCheckRollup: [Check]?
  }

  static func githubPulls(_ data: Data) throws -> [ChangeRequest] {
    // `gh --json` keeps GitHub's camelCase keys, which the snake_case strategy leaves untouched.
    try decode([GithubPull].self, data).map {
      ChangeRequest(
        number: $0.number, title: $0.title, branch: $0.headRefName, sha: $0.headRefOid, url: $0.url, isDraft: $0.isDraft,
        status: $0.statusCheckRollup?.map(\.ciStatus).max())
    }
  }

  struct GitlabPipeline: Decodable {
    let id: Int
    let sha: String
    let rawStatus: String
    let webUrl: URL?
    var status: CIStatus { .gitlab(rawStatus) }
    var url: URL? { webUrl }

    enum CodingKeys: String, CodingKey { case id, sha, rawStatus = "status", webUrl }
  }

  static func gitlabPipelines(_ data: Data) throws -> [GitlabPipeline] {
    try decode([GitlabPipeline].self, data)
  }

  /// Pipelines come newest first, so a commit's first one is its current state.
  static func gitlabRecentStatuses(_ data: Data) throws -> [String: CIStatus] {
    try gitlabPipelines(data).reduce(into: [:]) { result, pipeline in
      if result[pipeline.sha] == nil { result[pipeline.sha] = pipeline.status }
    }
  }

  private struct GitlabJob: Decodable {
    let id: Int
    let name: String
    let stage: String?
    let status: String
    let webUrl: URL?
    let startedAt: Date?
    let finishedAt: Date?
  }

  static func gitlabJobs(_ data: Data) throws -> [CIJob] {
    // The API lists newest first; pipeline order reads better.
    try decode([GitlabJob].self, data).reversed().map {
      CIJob(
        id: String($0.id), name: $0.name, stage: $0.stage, status: .gitlab($0.status), url: $0.webUrl,
        startedAt: $0.startedAt, finishedAt: $0.finishedAt, isManaged: true)
    }
  }

  private struct GitlabMerge: Decodable {
    let iid: Int
    let title: String
    let sourceBranch: String
    let sha: String
    let webUrl: URL?
    let draft: Bool?
  }

  static func gitlabMerges(_ data: Data) throws -> [ChangeRequest] {
    try decode([GitlabMerge].self, data).map {
      ChangeRequest(
        number: $0.iid, title: $0.title, branch: $0.sourceBranch, sha: $0.sha, url: $0.webUrl, isDraft: $0.draft ?? false,
        status: nil)
    }
  }

  /// GitLab traces carry ANSI colors and collapsible-section markers.
  static func cleanTrace(_ trace: String) -> String {
    trace
      .replacingOccurrences(of: #"\u001B\[[0-9;]*[A-Za-z]"#, with: "", options: .regularExpression)
      .replacingOccurrences(of: #"section_(start|end):\d+:[^\r\n]*\r?"#, with: "", options: .regularExpression)
      .replacingOccurrences(of: "\r\n", with: "\n")
  }
}
