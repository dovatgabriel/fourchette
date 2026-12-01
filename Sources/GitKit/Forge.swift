import Foundation

/// Pull/merge requests and issues: listing, reading and acting on them through the same `gh` / `glab` login as CI.
public enum ForgeKind: Sendable {
  case pullRequest, issue
}

public enum ForgeState: Sendable {
  case open, closed, merged

  /// GitHub says OPEN / CLOSED / MERGED, GitLab opened / closed / merged / locked.
  static func parse(_ raw: String) -> ForgeState {
    switch raw.lowercased() {
    case "open", "opened": .open
    case "merged": .merged
    default: .closed
    }
  }
}

public enum ForgeFilter: String, CaseIterable, Identifiable, Sendable {
  case open, closed, merged, all

  public var id: String { rawValue }

  public static func available(for kind: ForgeKind) -> [ForgeFilter] {
    kind == .pullRequest ? allCases : [.open, .closed, .all]
  }

  var gitlab: String { self == .open ? "opened" : rawValue }
}

public enum MergeMethod: String, CaseIterable, Identifiable, Sendable {
  case merge, squash, rebase

  public var id: String { rawValue }
}

public enum ReviewVerdict: Sendable {
  case approve, requestChanges
}

public struct ForgeLabel: Hashable, Sendable {
  public let name: String
  /// "d73a4a" without the hash, nil when the forge didn't send it.
  public let color: String?
}

/// One pull/merge request or issue in a list. The branch fields are nil for issues.
public struct ForgeItem: Identifiable, Hashable, Sendable {
  public var id: Int { number }
  public let number: Int
  public let title: String
  public let state: ForgeState
  public let isDraft: Bool
  public let author: String
  public let updatedAt: Date?
  public let labels: [ForgeLabel]
  public let url: URL?
  public let branch: String?
  public let baseBranch: String?
  public let sha: String?
  /// Rollup of the head commit's checks when the listing provides it (GitHub requests), nil otherwise.
  public let status: CIStatus?
  /// GitHub's review decision ("approved", "changes requested", "review required"), nil when none or on GitLab.
  public let reviewDecision: String?
}

/// A comment, or a review with its verdict ("approved", "changes requested").
public struct ForgeComment: Identifiable, Hashable, Sendable {
  public let id: String
  public let author: String
  public let body: String
  public let createdAt: Date?
  public let verdict: String?
}

public struct ForgeDetail: Hashable, Sendable {
  public let item: ForgeItem
  public let body: String
  public let assignees: [String]
  public let comments: [ForgeComment]
  public let hasConflicts: Bool

  public var reviewDecision: String? { item.reviewDecision }
}

extension CIClient {
  /// shortcut: the 100 most recently updated only, paginate if a repo ever needs more in one view.
  public static let forgeListLimit = 100

  public nonisolated var supportsRequestChanges: Bool { provider == .github }

  public func items(_ kind: ForgeKind, filter: ForgeFilter, mine: Bool, search: String) async throws -> [ForgeItem] {
    let search = search.trimmingCharacters(in: .whitespaces)
    switch provider {
    case .github:
      var args = [
        kind == .pullRequest ? "pr" : "issue", "list", "--repo", repoArg, "--state", filter.rawValue,
        "--limit", String(Self.forgeListLimit), "--json", ForgeParse.githubListFields(kind),
      ]
      if mine { args += ["--author", "@me"] }
      if !search.isEmpty { args += ["--search", search] }
      return try ForgeParse.githubItems(try await run(args))
    case .gitlab:
      var query = "state=\(filter.gitlab)&per_page=\(Self.forgeListLimit)&order_by=updated_at&with_labels_details=true"
      if mine { query += "&scope=created_by_me" }
      if !search.isEmpty { query += "&search=\(ForgeParse.queryEncoded(search))" }
      return try ForgeParse.gitlabItems(try await api("projects/\(encodedProject)/\(gitlabPath(kind))?\(query)"))
    }
  }

  public func detail(_ kind: ForgeKind, number: Int) async throws -> ForgeDetail {
    switch provider {
    case .github:
      let fields = ForgeParse.githubListFields(kind) + ",body,assignees,comments" + (kind == .pullRequest ? ",reviews,reviewDecision,mergeable" : "")
      return try ForgeParse.githubDetail(
        try await run([kind == .pullRequest ? "pr" : "issue", "view", String(number), "--repo", repoArg, "--json", fields]))
    case .gitlab:
      let base = "projects/\(encodedProject)/\(gitlabPath(kind))/\(number)"
      async let item = api(base)
      async let notes = api("\(base)/notes?sort=asc&order_by=created_at&per_page=\(Self.forgeListLimit)")
      return try ForgeParse.gitlabDetail(try await item, notes: try await notes)
    }
  }

  public func diff(ofRequest number: Int) async throws -> [FileDiff] {
    let args =
      provider == .github
      ? ["pr", "diff", String(number), "--repo", repoArg]
      : ["mr", "diff", String(number), "-R", repoArg, "--raw"]
    return GitParse.diff(String(decoding: try await run(args), as: UTF8.self))
  }

  public func comment(_ kind: ForgeKind, number: Int, body: String) async throws {
    let flag = provider == .github ? "--body" : "-m"
    _ = try await run([noun(kind), provider == .github ? "comment" : "note", String(number), repoFlag, repoArg, flag, body])
  }

  public func setOpen(_ kind: ForgeKind, number: Int, open: Bool) async throws {
    _ = try await run([noun(kind), open ? "reopen" : "close", String(number), repoFlag, repoArg])
  }

  public func merge(_ number: Int, method: MergeMethod) async throws {
    switch provider {
    case .github:
      _ = try await run(["pr", "merge", String(number), "--repo", repoArg, "--\(method.rawValue)"])
    case .gitlab:
      // Without `--auto-merge=false` glab waits for the pipeline instead of merging now.
      let strategy = method == .merge ? [] : ["--\(method.rawValue)"]
      _ = try await run(["mr", "merge", String(number), "-R", repoArg, "--yes", "--auto-merge=false"] + strategy)
    }
  }

  public func setDraft(_ number: Int, draft: Bool) async throws {
    switch provider {
    case .github: _ = try await run(["pr", "ready", String(number), "--repo", repoArg] + (draft ? ["--undo"] : []))
    case .gitlab: _ = try await run(["mr", "update", String(number), "-R", repoArg, draft ? "--draft" : "--ready"])
    }
  }

  /// GitLab has approvals only (no request for changes): the body, if any, goes in as a separate note.
  public func review(_ number: Int, verdict: ReviewVerdict, body: String) async throws {
    switch provider {
    case .github:
      let flag = verdict == .approve ? "--approve" : "--request-changes"
      _ = try await run(["pr", "review", String(number), "--repo", repoArg, flag] + (body.isEmpty ? [] : ["--body", body]))
    case .gitlab:
      _ = try await run(["mr", "approve", String(number), "-R", repoArg])
      if !body.isEmpty { try await comment(.pullRequest, number: number, body: body) }
    }
  }

  /// The login the CLI acts as, to tell the user's own requests apart.
  public func viewer() async throws -> String {
    switch provider {
    case .github: return String(decoding: try await run(["api", "--hostname", host, "user", "--jq", ".login"]), as: UTF8.self)
        .trimmingCharacters(in: .whitespacesAndNewlines)
    case .gitlab: return try ForgeParse.gitlabUsername(try await api("user"))
    }
  }

  /// Fetches the request's branch and switches the working tree to it.
  public func checkout(_ number: Int) async throws {
    _ = try await run([noun(.pullRequest), "checkout", String(number), repoFlag, repoArg])
  }

  public func createIssue(title: String, body: String) async throws {
    switch provider {
    case .github: _ = try await run(["issue", "create", "--repo", repoArg, "--title", title, "--body", body])
    case .gitlab: _ = try await run(["issue", "create", "-R", repoArg, "--title", title, "--description", body, "--yes"])
    }
  }

  private func noun(_ kind: ForgeKind) -> String {
    kind == .issue ? "issue" : provider == .github ? "pr" : "mr"
  }

  private func gitlabPath(_ kind: ForgeKind) -> String { kind == .issue ? "issues" : "merge_requests" }

  private var repoFlag: String { provider == .github ? "--repo" : "-R" }

  /// gh takes HOST/OWNER/REPO; glab only reads the host from a full URL.
  private var repoArg: String { provider == .github ? "\(host)/\(project)" : "https://\(host)/\(project)" }
}

/// JSON from `gh … --json` (camelCase) and the GitLab REST API (snake_case) into forge models.
enum ForgeParse {
  static func githubListFields(_ kind: ForgeKind) -> String {
    "number,title,state,author,updatedAt,labels,url"
      + (kind == .pullRequest ? ",isDraft,headRefName,baseRefName,headRefOid,statusCheckRollup,reviewDecision" : "")
  }

  static func queryEncoded(_ s: String) -> String {
    s.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? s
  }

  private struct Login: Decodable { let login: String }
  private struct GithubLabel: Decodable {
    let name: String
    let color: String?
  }

  private struct GithubItem: Decodable {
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
    struct Comment: Decodable {
      let id: String
      let author: Login?
      let body: String
      let createdAt: Date?
    }
    struct Review: Decodable {
      let id: String
      let author: Login?
      let body: String
      let state: String
      let submittedAt: Date?
    }
    let number: Int
    let title: String
    let state: String
    let author: Login?
    let updatedAt: Date?
    let labels: [GithubLabel]?
    let url: URL?
    let isDraft: Bool?
    let headRefName: String?
    let baseRefName: String?
    let headRefOid: String?
    let statusCheckRollup: [Check]?
    let body: String?
    let assignees: [Login]?
    let comments: [Comment]?
    let reviews: [Review]?
    let reviewDecision: String?
    let mergeable: String?

    var item: ForgeItem {
      ForgeItem(
        number: number, title: title, state: .parse(state), isDraft: isDraft ?? false, author: author?.login ?? "ghost",
        updatedAt: updatedAt, labels: labels?.map { ForgeLabel(name: $0.name, color: $0.color) } ?? [], url: url,
        branch: headRefName, baseBranch: baseRefName, sha: headRefOid, status: statusCheckRollup?.map(\.ciStatus).max(),
        reviewDecision: reviewDecision.flatMap { $0.isEmpty ? nil : ForgeParse.humanized($0) })
    }
  }

  static func githubItems(_ data: Data) throws -> [ForgeItem] {
    try CIParse.decode([GithubItem].self, data).map(\.item)
  }

  /// Comments and reviews in one timeline. A bare "commented" review only carries inline comments, which aren't shown.
  static func githubDetail(_ data: Data) throws -> ForgeDetail {
    let g = try CIParse.decode(GithubItem.self, data)
    let comments = (g.comments ?? []).map {
      ForgeComment(id: $0.id, author: $0.author?.login ?? "ghost", body: $0.body, createdAt: $0.createdAt, verdict: nil)
    }
    let reviews = (g.reviews ?? []).filter { !($0.body.isEmpty && $0.state == "COMMENTED") }.map {
      ForgeComment(
        id: $0.id, author: $0.author?.login ?? "ghost", body: $0.body, createdAt: $0.submittedAt,
        verdict: $0.state == "COMMENTED" ? nil : humanized($0.state))
    }
    return ForgeDetail(
      item: g.item, body: g.body ?? "", assignees: g.assignees?.map(\.login) ?? [],
      comments: (comments + reviews).sorted { ($0.createdAt ?? .distantPast) < ($1.createdAt ?? .distantPast) },
      hasConflicts: g.mergeable == "CONFLICTING")
  }

  /// CHANGES_REQUESTED → "changes requested".
  static func humanized(_ constant: String) -> String {
    constant.lowercased().replacingOccurrences(of: "_", with: " ")
  }

  private struct Username: Decodable { let username: String }

  /// A bare name in a single request, `{name, color: "#d73a4a"}` in a list asked `with_labels_details`.
  private struct GitlabLabel: Decodable {
    let name: String
    let color: String?

    init(from decoder: Decoder) throws {
      if let name = try? decoder.singleValueContainer().decode(String.self) {
        self.name = name
        color = nil
      } else {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        color = try c.decodeIfPresent(String.self, forKey: .color).map { String($0.drop { $0 == "#" }) }
      }
    }

    private enum CodingKeys: String, CodingKey { case name, color }
  }

  static func gitlabUsername(_ data: Data) throws -> String {
    try CIParse.decode(Username.self, data).username
  }

  private struct GitlabItem: Decodable {
    let iid: Int
    let title: String
    let state: String
    let draft: Bool?
    let author: Username?
    let updatedAt: Date?
    let labels: [GitlabLabel]?
    let webUrl: URL?
    let sourceBranch: String?
    let targetBranch: String?
    let sha: String?
    let description: String?
    let assignees: [Username]?
    let hasConflicts: Bool?

    var item: ForgeItem {
      ForgeItem(
        number: iid, title: title, state: .parse(state), isDraft: draft ?? false, author: author?.username ?? "ghost",
        updatedAt: updatedAt, labels: labels?.map { ForgeLabel(name: $0.name, color: $0.color) } ?? [], url: webUrl,
        branch: sourceBranch, baseBranch: targetBranch, sha: sha, status: nil, reviewDecision: nil)
    }
  }

  private struct GitlabNote: Decodable {
    let id: Int
    let body: String
    let author: Username?
    let createdAt: Date?
    let system: Bool
  }

  static func gitlabItems(_ data: Data) throws -> [ForgeItem] {
    try CIParse.decode([GitlabItem].self, data).map(\.item)
  }

  /// System notes ("added 1 commit", "changed the description") are left out.
  static func gitlabDetail(_ data: Data, notes: Data) throws -> ForgeDetail {
    let g = try CIParse.decode(GitlabItem.self, data)
    let comments = try CIParse.decode([GitlabNote].self, notes).filter { !$0.system }.map {
      ForgeComment(id: String($0.id), author: $0.author?.username ?? "ghost", body: $0.body, createdAt: $0.createdAt, verdict: nil)
    }
    return ForgeDetail(
      item: g.item, body: g.description ?? "", assignees: g.assignees?.map(\.username) ?? [], comments: comments,
      hasConflicts: g.hasConflicts ?? false)
  }
}

/// Who `gh` / `glab` are signed in as, read from `auth status`.
public enum ForgeLogin {
  public struct Login: Hashable, Sendable {
    public let host: String
    public let user: String
  }

  /// Every account the CLI holds (in `configDir` when given), empty when it holds none or isn't installed.
  public static func logins(_ provider: CIClient.Provider, configDir: String? = nil) async -> [Login] {
    guard let tool = Subprocess.findTool(provider.tool) else { return [] }
    var env = ProcessInfo.processInfo.environment
    env["PATH"] = Subprocess.pathVariable
    env["NO_COLOR"] = "1"
    if let configDir { env[provider == .github ? "GH_CONFIG_DIR" : "GLAB_CONFIG_DIR"] = configDir }
    guard let result = try? await Subprocess.run(tool, ["auth", "status"], in: FileManager.default.temporaryDirectory, environment: env)
    else { return [] }
    return parse(String(decoding: result.stdout + result.stderr, as: UTF8.self))
  }

  public static func isInstalled(_ provider: CIClient.Provider) -> Bool { Subprocess.findTool(provider.tool) != nil }

  /// gh: "✓ Logged in to github.com account ana (keyring)", glab: "✓ Logged in to gitlab.com as ana (keyring)".
  static func parse(_ status: String) -> [Login] {
    status.split(separator: "\n").compactMap { line in
      guard let range = line.range(of: "Logged in to ") else { return nil }
      let words = line[range.upperBound...].split(separator: " ")
      guard words.count >= 3, words[1] == "account" || words[1] == "as" else { return nil }
      return Login(host: String(words[0]), user: String(words[2]))
    }
  }
}
