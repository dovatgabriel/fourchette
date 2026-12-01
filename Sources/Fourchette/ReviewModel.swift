import Foundation
import GitKit
import Observation

/// One branch review: running it, its comments, and applying their suggestions to the working tree.
/// Kept in memory only; a new review replaces it.
@MainActor @Observable
final class ReviewModel {
  enum Phase: Equatable {
    case idle, running, failed(String), done
  }

  private unowned let repo: Repository
  private(set) var phase = Phase.idle
  var base: String?
  private(set) var result: ReviewResult?
  /// The commit the reviewed diffs start from, kept so file diffs shown later match what was reviewed.
  private(set) var baseCommit: String?
  private(set) var reviewedFiles: [String] = []
  /// Each reviewed file's diff against the review base, reloaded after a suggestion lands in it.
  private(set) var fileDiffs: [String: FileDiff] = [:]
  private(set) var appliedTitles: [String] = []
  private(set) var appliedPaths: Set<String> = []
  private(set) var startedAt: Date?
  /// "opus · Claude Code", shown while the review runs.
  private(set) var runningWith = ""
  private var appliedBug = false
  private var task: Task<Void, Never>?


  init(repo: Repository) {
    self.repo = repo
  }

  var comments: [ReviewComment] { result?.comments ?? [] }

  func comments(in path: String) -> [ReviewComment] { comments.filter { $0.filePath == path } }

  /// Files with comments first, in review order, then the other reviewed files.
  var files: [String] {
    let commented = comments.map(\.filePath).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
    return commented + reviewedFiles.filter { !commented.contains($0) }
  }

  func prepare() async {
    if base == nil { base = await repo.client.defaultReviewBase() }
  }

  func run() {
    guard phase != .running else { return }
    guard let base else {
      phase = .failed("Pick a base branch to compare with.")
      return
    }
    let reviewer: any Reviewer, model: String
    switch ReviewSettings.reviewer() {
    case .success(let setup): (reviewer, model) = setup
    case .failure(let problem):
      phase = .failed(problem.localizedDescription)
      return
    }
    let skill = ReviewSettings.skill
    runningWith = "\(model) · \(ReviewSettings.provider.displayName)"
    phase = .running
    startedAt = .now
    task = Task {
      do {
        let context = try await repo.client.reviewContext(base: base, skill: skill)
        let result = try await reviewer.review(context, in: repo.root, model: model)
        guard !Task.isCancelled else { return }
        finish(result, context: context)
      } catch is CancellationError {
      } catch GitError.cancelled {
      } catch {
        if !Task.isCancelled { phase = .failed(error.localizedDescription) }
      }
    }
  }

  func cancel() {
    task?.cancel()
    phase = result == nil ? .idle : .done
  }

  private func finish(_ result: ReviewResult, context: ReviewContext) {
    self.result = result
    baseCommit = context.baseCommit
    reviewedFiles = context.diffs.map(\.path)
    appliedTitles = []
    appliedPaths = []
    appliedBug = false
    phase = .done
    loadDiffs()
  }

  func dismiss(_ comment: ReviewComment) {
    result?.comments.removeAll { $0.id == comment.id }
  }

  // MARK: applying suggestions

  func apply(_ comment: ReviewComment) {
    do {
      try write(comment)
    } catch {
      repo.error = error.localizedDescription
    }
    afterApplying(comment.filePath)
  }

  /// Bottom-up, so applying one suggestion doesn't shift the lines of the next.
  func applyAll(in path: String) {
    for comment in comments(in: path).filter(\.canApply).sorted(by: { $0.startLine > $1.startLine }) {
      guard let current = comments.first(where: { $0.id == comment.id }) else { continue }
      do {
        try write(current)
      } catch {
        repo.error = error.localizedDescription
      }
    }
    afterApplying(path)
  }

  /// Writes one suggestion, drops its comment and re-anchors the others in that file on the new content.
  private func write(_ comment: ReviewComment) throws {
    let url = repo.root.appendingPathComponent(comment.filePath)
    let content = try String(contentsOf: url, encoding: .utf8)
    let updated = try ReviewAnchoring.apply(comment, to: content)
    try updated.write(to: url, atomically: true, encoding: .utf8)
    // Built before assigning: reading `comments` inside the `result?.comments` write is an exclusivity violation.
    let remaining = comments.filter { $0.id != comment.id }
      .map { $0.filePath == comment.filePath ? ReviewAnchoring.anchor($0, in: updated) : $0 }
    result?.comments = remaining
    appliedTitles.append(comment.title.isEmpty ? comment.message : comment.title)
    appliedPaths.insert(comment.filePath)
    appliedBug = appliedBug || comment.severity == .bug
  }

  private func afterApplying(_ path: String) {
    loadDiffs(of: [path])
    Task { await repo.refreshStatus() }
  }

  /// Stages the files that received fixes and hands over to Local Changes with a message drafted from the fixes.
  func commitFixes() async {
    let paths = Array(appliedPaths)
    guard await repo.run({ try await $0.stage(paths) }) else { return }
    if repo.commitMessage.isEmpty { repo.commitMessage = ReviewComment.commitSubject(fixes: appliedTitles, fixesBug: appliedBug) }
    appliedPaths = []
    appliedTitles = []
    appliedBug = false
    repo.sidebar = .localChanges
  }

  // MARK: file diff

  private func loadDiffs(of paths: [String] = []) {
    guard let baseCommit else { return }
    Task {
      do {
        let diffs = try await repo.client.diff(from: baseCommit, paths: paths)
        if paths.isEmpty { fileDiffs = [:] }
        for path in paths { fileDiffs[path] = nil }
        for diff in diffs { fileDiffs[diff.path] = diff }
      } catch {
        repo.error = error.localizedDescription
      }
    }
  }
}
