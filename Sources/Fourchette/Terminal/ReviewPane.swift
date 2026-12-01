import Foundation
import GitKit
import TerminalKit

/// The AI review of the current branch: run it, read each comment with the lines around it, apply or dismiss its
/// suggestion, copy it as a prompt, then commit the fixes.
@MainActor
final class ReviewPane: Pane {
  private unowned let ui: TUIApp
  private var list = ListState()
  private var scroll = ScrollState()
  private var shown: UUID?
  private var detailLines = 0

  init(ui: TUIApp) { self.ui = ui }

  private var repo: Repository { ui.repo }
  private var review: ReviewModel { repo.review }
  var title: String { "Review" }

  func appear() {
    Task { await review.prepare() }
    ReviewCatalog.shared.refresh()
  }

  private var using: String {
    let provider = ReviewSettings.provider
    return "\(provider.displayName) · \(ReviewCatalog.label(ReviewSettings.model(for: provider)))"
  }

  // MARK: list

  func drawList(_ c: inout Canvas, _ r: Rect, focused: Bool) {
    c.title("Review vs \(review.base ?? "…") · \(using)", in: r, row: 0, focused: focused)
    let body = Rect(x: r.x, y: r.y + 1, width: r.width, height: r.height - 1)
    switch review.phase {
    case .idle:
      Draw.centered(&c, body, "R reviews this branch against \(review.base ?? "its base") · B base · P provider")
    case .running:
      let elapsed = review.startedAt.map { formatDuration(Date().timeIntervalSince($0)) } ?? ""
      Draw.centered(&c, body, "Reviewing with \(review.runningWith)… \(elapsed)   X cancels", style: Palette.yellow)
    case .failed(let message):
      var s = ScrollState()
      Draw.lines(&c, body, [[Span("Review failed", Palette.red.with(bold: true))]] + Width.wrap(message, to: body.width).map { [Span($0, Palette.secondary)] } + [[], [Span("R tries again", Palette.accent)]], scroll: &s)
    case .done:
      let comments = review.comments
      if comments.isEmpty {
        Draw.centered(&c, body, review.appliedTitles.isEmpty ? "Clean branch. Nothing to nitpick." : "All comments handled · c commits the fixes", style: Palette.green)
        return
      }
      var summary: Line = ReviewSeverity.allCases.reversed().compactMap { severity in
        let n = comments.filter { $0.severity == severity }.count
        return n == 0 ? nil : Span("\(n) \(severity.rawValue.lowercased())  ", Self.style(severity))
      }
      if !review.appliedTitles.isEmpty { summary.append(Span("· \(review.appliedTitles.count) applied, c commits them", Palette.green)) }
      c.draw(summary, in: body, row: 0)
      let rows = Rect(x: body.x, y: body.y + 1, width: body.width, height: body.height - 1)
      Draw.list(&c, rows, count: comments.count, state: &list, focused: focused) { i in
        let comment = comments[i]
        let place = comment.isFileLevel ? comment.filePath : "\(comment.filePath):\(comment.startLine)"
        return [
          Span(" " + Self.mark(comment.severity) + " ", Self.style(comment.severity)), Span(comment.title.isEmpty ? comment.category : comment.title, Palette.text),
          Span("  " + place, Palette.tertiary), Span(comment.canApply ? "  ✎" : "", Palette.green),
        ]
      }
    }
  }

  private var current: ReviewComment? { list.index < review.comments.count ? review.comments[list.index] : nil }

  func keyList(_ k: Key, page: Int) -> Bool {
    if review.phase == .done, list.handle(k, count: review.comments.count, page: page) { return true }
    return reviewKey(k)
  }

  private func reviewKey(_ k: Key) -> Bool {
    switch k {
    case .char("R"):
      guard review.phase != .running else { return true }
      review.run()
    case .char("X") where review.phase == .running: review.cancel()
    case .char("B"):
      repo.prompt = Prompt(title: "Review Base", fields: [.init(label: "Branch to compare with", value: review.base ?? "")], confirm: "Use") { [weak self] values in
        if !values[0].isEmpty { self?.review.base = values[0] }
      }
    case .char("P"): providerMenu()
    case .char("a"):
      guard let comment = current, comment.canApply else { return true }
      review.apply(comment)
    case .char("A"):
      guard let comment = current else { return true }
      review.applyAll(in: comment.filePath)
    case .char("x"):
      if let comment = current { review.dismiss(comment) }
    case .char("y"):
      if let comment = current { ui.copy(comment.prompt) }
    case .char("c") where !review.appliedTitles.isEmpty:
      Task {
        await review.commitFixes()
        ui.open(.changes)
      }
    default: return false
    }
    return true
  }

  /// Every provider and model ready on this Mac, as in the app's model menu.
  private func providerMenu() {
    let entries = ReviewCatalog.shared.entries
    guard !entries.isEmpty else {
      ui.show(ReviewCatalog.shared.isLoading ? "Looking for providers…" : "No provider ready: set one up in the Mac app's Settings")
      return
    }
    var items: [TUIAction] = []
    for entry in entries {
      for model in entry.models {
        let chosen = entry.provider == ReviewSettings.provider && model == ReviewSettings.model(for: entry.provider)
        items.append(TUIAction(label: (chosen ? "● " : "  ") + "\(entry.provider.displayName) · \(ReviewCatalog.label(model))") {
          UserDefaults.standard.set(model, forKey: ReviewSettings.modelKey(entry.provider))
          ReviewSettings.provider = entry.provider
        })
      }
    }
    ui.menu("Review with", items)
  }

  // MARK: detail

  func drawDetail(_ c: inout Canvas, _ r: Rect, focused: Bool) {
    guard review.phase == .done, let comment = current else {
      Draw.centered(&c, r, review.phase == .done ? "" : "Each comment shows here with the lines around it")
      return
    }
    if shown != comment.id {
      shown = comment.id
      scroll = ScrollState()
    }
    var lines: [Line] = [[Span(" " + Self.mark(comment.severity) + " " + comment.severity.rawValue.lowercased() + " ", Self.style(comment.severity).with(bold: true)), Span(" " + (comment.title.isEmpty ? comment.category : comment.title), Palette.text.with(bold: true))]]
    let place = comment.isFileLevel ? "whole file" : comment.startLine == comment.endLine ? "line \(comment.startLine)" : "lines \(comment.startLine)–\(comment.endLine)"
    lines.append([Span(comment.filePath + " · " + place, Palette.tertiary)])
    lines.append([])
    lines += MarkdownText.lines(comment.message, width: r.width)
    if let suggestion = comment.suggestion {
      lines += [[], [Span("Suggested change", Palette.secondary.with(bold: true))]]
      lines += comment.originalSnippet.split(separator: "\n", omittingEmptySubsequences: false).map { [Span("- " + $0, Palette.red)] }
      lines += suggestion.split(separator: "\n", omittingEmptySubsequences: false).map { [Span("+ " + $0, Palette.green)] }
    }
    if let diff = review.fileDiffs[comment.filePath]?.excerpt(around: [comment]), !diff.hunks.isEmpty {
      lines += [[], [Span("In the diff", Palette.secondary.with(bold: true))]] + DiffText.lines(diff)
    }
    detailLines = lines.count
    Draw.lines(&c, r, lines, scroll: &scroll)
  }

  func keyDetail(_ k: Key, page: Int) -> Bool {
    scroll.handle(k, total: detailLines, height: page) || reviewKey(k)
  }

  func hints(detail: Bool) -> [(key: String, label: String)] {
    (detail ? [("j/k", "scroll")] : []) + [("R", "run"), ("a", "apply"), ("x", "dismiss"), ("y", "copy prompt"), ("c", "commit fixes"), ("P", "provider"), ("B", "base")]
  }

  static func mark(_ s: ReviewSeverity) -> String {
    switch s {
    case .bug: "✗"
    case .warning: "!"
    case .suggestion: "✎"
    case .info: "i"
    }
  }

  static func style(_ s: ReviewSeverity) -> Style {
    switch s {
    case .bug: Palette.red
    case .warning: Palette.yellow
    case .suggestion: Palette.accent
    case .info: Palette.tertiary
    }
  }
}
