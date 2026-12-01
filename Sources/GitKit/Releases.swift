import Foundation

/// A GitHub Actions workflow that can be started by hand (`workflow_dispatch`) and looks like it ships releases.
public struct ReleaseWorkflow: Equatable, Sendable {
  public let name: String
  /// `.github/workflows/release.yml`
  public let path: String
  public let inputs: [WorkflowInput]

  public var file: String { (path as NSString).lastPathComponent }
}

public struct WorkflowInput: Equatable, Sendable {
  public let name: String
  public var description: String = ""
  public var required = false
  public var defaultValue: String = ""
  /// Allowed values of a `choice` input, empty otherwise.
  public var options: [String] = []

  /// Whether the release version goes in this input.
  public var isVersion: Bool { ["version", "tag", "release", "release_version", "tag_name"].contains(name.lowercased()) }
}

/// How a release starts: the repository's own workflow, or a release (and its tag) created directly.
public enum ReleasePlan: Equatable, Sendable {
  case workflow(ReleaseWorkflow)
  case direct
}

/// MAJOR.MINOR.PATCH with an optional "v", the way release tags are written.
public struct SemanticVersion: Comparable, Hashable, Sendable {
  public let major, minor, patch: Int
  public let prefixed: Bool

  public init?(_ tag: String) {
    let prefixed = tag.hasPrefix("v")
    let parts = (prefixed ? String(tag.dropFirst()) : tag).split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count == 3, let a = Int(parts[0]), let b = Int(parts[1]), let c = Int(parts[2]), a >= 0, b >= 0, c >= 0 else { return nil }
    (major, minor, patch, self.prefixed) = (a, b, c, prefixed)
  }

  init(_ major: Int, _ minor: Int, _ patch: Int, prefixed: Bool) {
    (self.major, self.minor, self.patch, self.prefixed) = (major, minor, patch, prefixed)
  }

  public var number: String { "\(major).\(minor).\(patch)" }
  public var tag: String { (prefixed ? "v" : "") + number }

  public var nextPatch: SemanticVersion { SemanticVersion(major, minor, patch + 1, prefixed: prefixed) }
  public var nextMinor: SemanticVersion { SemanticVersion(major, minor + 1, 0, prefixed: prefixed) }
  public var nextMajor: SemanticVersion { SemanticVersion(major + 1, 0, 0, prefixed: prefixed) }

  public static func < (a: SemanticVersion, b: SemanticVersion) -> Bool { (a.major, a.minor, a.patch) < (b.major, b.minor, b.patch) }

  /// The highest version among tags; non-version tags are ignored.
  public static func latest(in tags: [String]) -> SemanticVersion? { tags.compactMap(SemanticVersion.init).max() }
}

extension CIClient {
  /// The workflow to start for a release: dispatchable, and named or filed as release or deploy. `release` wins over
  /// `deploy`. GitLab has no such workflow: nil, and the release is created directly (its tag pipeline then runs).
  public func releasePlan(ref: String) async throws -> ReleasePlan {
    guard provider == .github else { return .direct }
    let listed = try ReleaseParse.workflows(try await api("repos/\(project)/actions/workflows?per_page=100"))
    let candidates = listed.filter { w in
      let text = (w.name + " " + w.path).lowercased()
      return w.state == "active" && (text.contains("release") || text.contains("deploy"))
    }
    .sorted { a, _ in (a.name + a.path).lowercased().contains("release") }
    for candidate in candidates {
      let encodedRef = ref.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ref
      let yaml = ReleaseParse.decodeContent(try await api("repos/\(project)/contents/\(candidate.path)?ref=\(encodedRef)"))
      if let inputs = ReleaseParse.dispatchInputs(yaml) {
        return .workflow(ReleaseWorkflow(name: candidate.name, path: candidate.path, inputs: inputs))
      }
    }
    return .direct
  }

  /// Starts the workflow on `ref` with its inputs.
  public func run(_ workflow: ReleaseWorkflow, ref: String, inputs: [String: String]) async throws {
    let fields = inputs.sorted { $0.key < $1.key }.flatMap { ["-f", "\($0.key)=\($0.value)"] }
    _ = try await run(["workflow", "run", workflow.file, "--repo", "\(host)/\(project)", "--ref", ref] + fields)
  }

  /// Creates the release and its tag on `ref`. GitHub writes the notes from the merged pull requests; GitLab gets
  /// `notes`.
  public func createRelease(tag: String, ref: String, notes: String) async throws {
    switch provider {
    case .github:
      _ = try await run(["release", "create", tag, "--repo", "\(host)/\(project)", "--target", ref, "--title", tag, "--generate-notes"])
    case .gitlab:
      _ = try await run(["release", "create", tag, "-R", "https://\(host)/\(project)", "--ref", ref, "--name", tag, "--notes", notes])
    }
  }

  /// Whether the tag is already on the forge, so a release can't silently reuse it.
  public func tagExists(_ tag: String) async throws -> Bool {
    let endpoint =
      provider == .github
      ? "repos/\(project)/git/ref/tags/\(tag)"
      : "projects/\(encodedProject)/repository/tags/\(tag.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? tag)"
    do {
      _ = try await api(endpoint)
      return true
    } catch CIError.commandFailed(_, let stderr) where stderr.contains("404") || stderr.localizedCaseInsensitiveContains("not found") {
      return false
    }
  }
}

enum ReleaseParse {
  struct Listed: Decodable {
    let name: String
    let path: String
    let state: String
  }

  private struct Workflows: Decodable { let workflows: [Listed] }

  static func workflows(_ data: Data) throws -> [Listed] {
    try CIParse.decode(Workflows.self, data).workflows
  }

  /// The contents API sends files base64-encoded, with line breaks inside the base64.
  static func decodeContent(_ data: Data) -> String {
    struct File: Decodable { let content: String }
    guard let file = try? CIParse.decode(File.self, data),
      let decoded = Data(base64Encoded: file.content.replacingOccurrences(of: "\n", with: ""))
    else { return "" }
    return String(decoding: decoded, as: UTF8.self)
  }

  /// The inputs of a workflow's `workflow_dispatch` trigger, empty when it has none; nil when the workflow can't be
  /// started by hand. shortcut: an indentation reader for the usual layouts of `on:`, not a YAML parser.
  static func dispatchInputs(_ yaml: String) -> [WorkflowInput]? {
    let lines = yaml.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
      // Comments go, unless the # sits inside quotes (a default value may hold one).
      var out = ""
      var quote: Character?
      for ch in line {
        if ch == "#" && quote == nil { break }
        if ch == "\"" || ch == "'" { quote = quote == ch ? nil : quote ?? ch }
        out.append(ch)
      }
      return out
    }
    func indent(_ s: String) -> Int { s.prefix { $0 == " " }.count }
    func key(_ s: String) -> (String, String)? {
      let t = s.trimmingCharacters(in: .whitespaces)
      guard let colon = t.firstIndex(of: ":") else { return nil }
      let k = t[..<colon].trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
      return (k, t[t.index(after: colon)...].trimmingCharacters(in: .whitespaces))
    }
    func unquoted(_ s: String) -> String { s.trimmingCharacters(in: CharacterSet(charactersIn: " \"'")) }

    guard let on = lines.firstIndex(where: { indent($0) == 0 && ["on", "true"].contains(key($0)?.0 ?? "") }), let (_, inline) = key(lines[on]) else { return nil }
    // `on: workflow_dispatch` or `on: [push, workflow_dispatch]`
    if !inline.isEmpty { return inline.contains("workflow_dispatch") ? [] : nil }
    let block = lines[(on + 1)...].prefix { $0.trimmingCharacters(in: .whitespaces).isEmpty || indent($0) > 0 }
    // `on:` as a list: `- workflow_dispatch`
    if block.contains(where: { $0.trimmingCharacters(in: .whitespaces) == "- workflow_dispatch" }) { return [] }
    guard let dispatch = block.firstIndex(where: { key($0)?.0 == "workflow_dispatch" }) else { return nil }
    let dispatchIndent = indent(lines[dispatch])
    let body = lines[(dispatch + 1)...].prefix { $0.trimmingCharacters(in: .whitespaces).isEmpty || indent($0) > dispatchIndent }
    guard let inputsLine = body.firstIndex(where: { key($0)?.0 == "inputs" }) else { return [] }
    let inputsIndent = indent(lines[inputsLine])
    var inputs: [WorkflowInput] = []
    var nameIndent: Int?
    var inOptions = false
    for line in lines[(inputsLine + 1)...].prefix(while: { $0.trimmingCharacters(in: .whitespaces).isEmpty || indent($0) > inputsIndent }) {
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      guard !trimmed.isEmpty else { continue }
      let level = indent(line)
      if nameIndent == nil || level == nameIndent {
        guard let (name, _) = key(line) else { continue }
        nameIndent = level
        inputs.append(WorkflowInput(name: name))
        inOptions = false
        continue
      }
      guard !inputs.isEmpty else { continue }
      if inOptions, trimmed.hasPrefix("- ") {
        inputs[inputs.count - 1].options.append(unquoted(String(trimmed.dropFirst(2))))
        continue
      }
      guard let (k, v) = key(line) else { continue }
      inOptions = false
      switch k {
      case "description": inputs[inputs.count - 1].description = unquoted(v)
      case "required": inputs[inputs.count - 1].required = v.lowercased() == "true"
      case "default": inputs[inputs.count - 1].defaultValue = unquoted(v)
      case "options":
        if v.hasPrefix("[") {
          inputs[inputs.count - 1].options = v.trimmingCharacters(in: CharacterSet(charactersIn: "[]")).split(separator: ",").map { unquoted(String($0)) }
        } else {
          inOptions = true
        }
      default: break
      }
    }
    return inputs
  }
}
