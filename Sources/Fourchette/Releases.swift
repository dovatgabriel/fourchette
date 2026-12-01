import Foundation
import GitKit

/// What a release will do and with which values, edited before it starts.
struct ReleaseDraft {
  var plan: ReleasePlan
  /// The branch the release is cut from.
  var ref: String
  var latest: SemanticVersion?
  /// "0.3.0" or "v0.3.0"; the tag follows the style of the latest one.
  var version: String
  /// The workflow's inputs other than the version.
  var inputs: [String: String]

  var tag: String? {
    guard let v = SemanticVersion(version) ?? SemanticVersion("v" + version) else { return nil }
    return (latest?.prefixed ?? true ? "v" : "") + v.number
  }
}

enum ReleaseError: Error, LocalizedError {
  case badVersion(String), tagExists(String), noForge

  var errorDescription: String? {
    switch self {
    case .badVersion(let v): "“\(v)” isn't a version: write it as MAJOR.MINOR.PATCH, e.g. 1.4.0."
    case .tagExists(let t): "\(t) already exists: pick the next version."
    case .noForge: "This repository's remote isn't on GitHub or GitLab, or gh/glab isn't installed."
    }
  }
}

/// Releases from Fourchette: the repository's own release workflow when it has one that can be started by hand,
/// otherwise a release created directly (its tag starts whatever the repository runs on tags).
extension Repository {
  /// origin's default branch, the one releases are usually cut from.
  func releaseBranch() async -> String {
    do {
      let head = try await client.string(["symbolic-ref", "--short", "refs/remotes/origin/HEAD"]).trimmingCharacters(in: .whitespacesAndNewlines)
      return head.split(separator: "/", maxSplits: 1).last.map(String.init) ?? "main"
    } catch {
      return status.branch ?? "main"
    }
  }

  func prepareRelease() async throws -> ReleaseDraft {
    guard let pipelines else { throw ReleaseError.noForge }
    let ref = await releaseBranch()
    let plan = try await pipelines.client.releasePlan(ref: ref)
    let latest = SemanticVersion.latest(in: tags.map(\.name))
    var inputs: [String: String] = [:]
    if case .workflow(let w) = plan {
      for input in w.inputs where !input.isVersion { inputs[input.name] = input.defaultValue }
    }
    return ReleaseDraft(plan: plan, ref: ref, latest: latest, version: (latest?.nextPatch ?? SemanticVersion("0.1.0")!).number, inputs: inputs)
  }

  /// Checks the version and that its tag is new, then starts the release. Returns false when it didn't start.
  func release(_ draft: ReleaseDraft) async -> Bool {
    guard let pipelines else {
      error = ReleaseError.noForge.localizedDescription
      return false
    }
    guard let tag = draft.tag else {
      error = ReleaseError.badVersion(draft.version).localizedDescription
      return false
    }
    let notes = await releaseNotes(since: draft.latest?.tag, to: "origin/\(draft.ref)")
    return await pipelines.release { client in
      guard try await !client.tagExists(tag) else { throw ReleaseError.tagExists(tag) }
      switch draft.plan {
      case .workflow(let workflow):
        var inputs = draft.inputs
        for input in workflow.inputs where input.isVersion { inputs[input.name] = SemanticVersion(tag)?.number ?? draft.version }
        try await client.run(workflow, ref: draft.ref, inputs: inputs)
      case .direct:
        try await client.createRelease(tag: tag, ref: draft.ref, notes: notes)
      }
    }
  }

  /// The commit subjects since the last release, for forges that don't write notes themselves.
  private func releaseNotes(since tag: String?, to ref: String) async -> String {
    let range = tag.map { "\($0)..\(ref)" } ?? ref
    do {
      let subjects = try await client.string(["log", "--no-merges", "--format=- %s", range]).trimmingCharacters(in: .whitespacesAndNewlines)
      return subjects.isEmpty ? "No changes since \(tag ?? "the start")." : subjects
    } catch {
      return "Release \(tag ?? "")"
    }
  }
}
