import AppKit
import GitKit
import SwiftUI

/// The branch review in the detail pane: run it, then read each comment under its line in the file's diff,
/// apply or dismiss it.
struct ReviewPanel: View {
    @Environment(\.theme) private var theme
    @Bindable var repo: Repository
    let close: () -> Void

    var body: some View {
        let review = repo.review
        VStack(spacing: 0) {
            HStack(spacing: theme.s1) {
                Text("Branch Review").font(theme.small).foregroundStyle(theme.textTertiary).padding(.leading, theme.s4)
                Spacer(minLength: 0)
                IconButton(symbol: "xmark", label: "Close Review", action: close)
            }
            .padding(.horizontal, theme.s2)
            .frame(height: 36)
            ReviewHeader(repo: repo, review: review)
            Group {
                switch review.phase {
                case .idle:
                    Placeholder(text: "Reviews this branch's changes against \(review.base ?? "the base branch"): committed and uncommitted work, untracked files left out. \(ReviewSettings.provider.privacyNote)") {
                        TextButton(title: "Review Branch") { review.run() }
                    }
                case .running:
                    Running(review: review)
                case .failed(let message):
                    Placeholder(text: message) { TextButton(title: "Retry") { review.run() } }
                case .done:
                    if review.files.isEmpty {
                        Placeholder(text: "Nothing to review: no changes against \(review.base ?? "the base").") {}
                    } else {
                        Results(review: review)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .task { await review.prepare() }
    }
}

/// Top right of the history: opens the review in the detail pane, with its comment count once it has run.
struct ReviewButton: View {
    @Environment(\.theme) private var theme
    let repo: Repository
    @AppStorage("detailVisible") private var detailVisible = true
    @State private var hovering = false

    var body: some View {
        let active = repo.detailShowsReview && detailVisible
        let count = repo.review.comments.count
        Button {
            repo.detailShowsReview = true
            detailVisible = true
        } label: {
            HStack(spacing: theme.s1) {
                Image(systemName: "sparkles").font(.system(size: theme.iconSize))
                Text("Review")
                if count > 0 { Text("\(count)").foregroundStyle(theme.textTertiary) }
            }
            .font(theme.small)
            .foregroundStyle(active ? theme.accent : theme.textSecondary)
            .padding(.horizontal, theme.s2)
            .frame(height: 26)
            .background(active ? theme.accentTint : hovering ? theme.hover : theme.fill, in: RoundedRectangle(cornerRadius: theme.radius))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Review this branch")
        .accessibilityLabel(count > 0 ? "Review, \(count) comments" : "Review")
    }
}

private struct ReviewHeader: View {
    @Environment(\.theme) private var theme
    let repo: Repository
    @Bindable var review: ReviewModel
    @AppStorage(ReviewSettings.providerKey) private var provider = ReviewProvider.claudeCode

    var body: some View {
        // Two lines: the detail pane can be as narrow as 320 pt.
        VStack(alignment: .leading, spacing: theme.s2) {
            HStack(spacing: theme.s2) {
                Text(repo.status.branch ?? "HEAD").foregroundStyle(theme.accent).lineLimit(1)
                Text("against").foregroundStyle(theme.textTertiary)
                Menu(review.base ?? "Base") {
                    ForEach(repo.branches.filter { !$0.isHead } + repo.remotes.flatMap(\.branches)) { branch in
                        Button(branch.name) { review.base = branch.name }
                    }
                }
                .menuStyle(.borderlessButton).fixedSize()
                .disabled(review.phase == .running)
            }
            HStack(spacing: theme.s3) {
                ModelMenu(provider: $provider).id(provider)
                Spacer(minLength: 0)
                if !review.appliedPaths.isEmpty {
                    TextButton(title: review.appliedTitles.count == 1 ? "Commit 1 Fix…" : "Commit \(review.appliedTitles.count) Fixes…") {
                        Task { await review.commitFixes() }
                    }
                }
                if review.phase == .running {
                    TextButton(title: "Cancel") { review.cancel() }
                } else if review.phase != .idle {
                    TextButton(title: "Review Again") { review.run() }
                }
            }
        }
        .padding(.horizontal, theme.s6)
        .padding(.bottom, theme.s3)
    }
}

/// The current provider and model; opens a menu of every model this Mac can review with, by provider.
private struct ModelMenu: View {
    @Environment(\.theme) private var theme
    @Binding var provider: ReviewProvider
    @AppStorage private var model: String
    private let catalog = ReviewCatalog.shared

    init(provider: Binding<ReviewProvider>) {
        _provider = provider
        _model = AppStorage(wrappedValue: provider.wrappedValue.defaultModel ?? "", ReviewSettings.modelKey(provider.wrappedValue))
    }

    var body: some View {
        Menu {
            ForEach(catalog.entries) { entry in
                Section(entry.provider.displayName) {
                    ForEach(entry.models, id: \.self) { name in
                        Toggle(ReviewCatalog.label(name), isOn: Binding(
                            get: { entry.provider == provider && name == model },
                            set: { _ in choose(entry.provider, name) }))
                    }
                }
            }
            if catalog.entries.isEmpty {
                Text(catalog.isLoading ? "Looking for providers…" : "No provider ready: set one up in Settings")
            }
            Divider()
            SettingsLink { Text("Review Settings…") }
        } label: {
            HStack(spacing: theme.s2) {
                VendorIcon(vendor: provider.vendor).frame(width: 12, height: 12)
                Text(ReviewCatalog.label(model)).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
            }
            .font(theme.small).foregroundStyle(theme.textTertiary)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help("\(provider.displayName) · \(ReviewCatalog.label(model))")
        .onAppear { catalog.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            catalog.refresh()
        }
    }

    private func choose(_ newProvider: ReviewProvider, _ newModel: String) {
        UserDefaults.standard.set(newModel, forKey: ReviewSettings.modelKey(newProvider))
        provider = newProvider
        model = newModel
    }
}

private struct Placeholder<Actions: View>: View {
    @Environment(\.theme) private var theme
    let text: String
    @ViewBuilder let actions: Actions

    static var maxWidth: CGFloat { 460 }

    var body: some View {
        VStack(spacing: theme.s4) {
            Text(text).foregroundStyle(theme.textSecondary).multilineTextAlignment(.center).textSelection(.enabled)
            actions
        }
        .frame(maxWidth: Self.maxWidth)
        .padding(theme.s6)
    }
}

private struct Running: View {
    @Environment(\.theme) private var theme
    let review: ReviewModel

    var body: some View {
        VStack(spacing: theme.s3) {
            ProgressView().controlSize(.small)
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                let seconds = Int(Date.now.timeIntervalSince(review.startedAt ?? .now))
                Text("Reviewing with \(review.runningWith)… \(seconds)s").foregroundStyle(theme.textSecondary)
            }
        }
    }
}

/// One column: the summary, then every file with comments, its diff carrying them under their lines.
private struct Results: View {
    @Environment(\.theme) private var theme
    let review: ReviewModel

    var body: some View {
        let commented = review.files.filter { !review.comments(in: $0).isEmpty }
        let quiet = review.files.count - commented.count
        ScrollView {
            VStack(alignment: .leading, spacing: theme.s6) {
                Summary(review: review)
                ForEach(commented, id: \.self) { FileReview(review: review, path: $0) }
                if quiet > 0 {
                    Text(quiet == 1 ? "1 other file reviewed, nothing to say." : "\(quiet) other files reviewed, nothing to say.")
                        .font(theme.small).foregroundStyle(theme.textTertiary)
                }
            }
            .padding([.horizontal, .bottom], theme.s6)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct Summary: View {
    @Environment(\.theme) private var theme
    let review: ReviewModel

    var body: some View {
        VStack(alignment: .leading, spacing: theme.s2) {
            if review.comments.isEmpty {
                Text(review.appliedTitles.isEmpty ? "Clean branch. Nothing to nitpick." : "All comments handled.")
                    .foregroundStyle(theme.diffAddedText)
            } else {
                HStack(spacing: theme.s2) {
                    ForEach(ReviewSeverity.allCases.reversed(), id: \.self) { severity in
                        let count = review.comments.filter { $0.severity == severity }.count
                        if count > 0 { SeverityBadge(severity: severity, count: count) }
                    }
                }
            }
            if let summary = review.result?.summary, !summary.isEmpty {
                Text(ReviewText.styled(summary, theme: theme)).foregroundStyle(theme.textSecondary).lineSpacing(3).textSelection(.enabled)
            }
        }
    }
}

/// One file: its whole-file comments, then its diff against the review base with comments under their lines.
private struct FileReview: View {
    @Environment(\.theme) private var theme
    let review: ReviewModel
    let path: String

    var body: some View {
        let comments = review.comments(in: path)
        VStack(alignment: .leading, spacing: theme.s4) {
            // The diff below names the file; this row only carries the bulk action.
            let applicable = comments.filter(\.canApply).count
            if applicable > 1 {
                HStack {
                    Spacer(minLength: 0)
                    TextButton(title: "Apply All (\(applicable))") { review.applyAll(in: path) }
                }
            }
            let excerpt = review.fileDiffs[path]?.excerpt(around: comments)
            ForEach(ReviewComment.outside(excerpt, comments)) { NitCard(comment: $0, review: review) }
            if let excerpt, !excerpt.hunks.isEmpty {
                // Never folded here: a folded diff would hide its comments behind "Show diff".
                DiffView(file: excerpt, folds: false, accessory: { line in
                    let here = comments.filter { !$0.isFileLevel && $0.endLine == line.newLine && line.kind != .removed }
                    return here.isEmpty ? nil : AnyView(VStack(spacing: theme.s2) {
                        ForEach(here) { NitCard(comment: $0, review: review) }
                    }.padding(.vertical, theme.s3).padding(.horizontal, theme.s4))
                })
            }
        }
    }
}

struct NitCard: View {
    @Environment(\.theme) private var theme
    let comment: ReviewComment
    let review: ReviewModel

    static let maxWidth: CGFloat = 720

    var body: some View {
        VStack(alignment: .leading, spacing: theme.s3) {
            HStack(spacing: theme.s2) {
                SeverityBadge(severity: comment.severity)
                Text(comment.title.isEmpty ? comment.category : comment.title)
                    .fontWeight(.semibold).foregroundStyle(theme.textPrimary).lineLimit(2)
                Spacer(minLength: theme.s2)
                Text(comment.isFileLevel ? "whole file" : comment.startLine == comment.endLine ? "line \(comment.startLine)" : "lines \(comment.startLine)–\(comment.endLine)")
                    .font(theme.small).foregroundStyle(theme.textTertiary)
                CardAction(symbol: "doc.on.doc", label: "Copy as a Prompt", color: theme.textSecondary) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(comment.prompt, forType: .string)
                }
                CardAction(symbol: "xmark", label: "Dismiss", color: theme.diffRemovedText) { review.dismiss(comment) }
                if comment.canApply {
                    CardAction(symbol: "checkmark", label: "Apply Suggestion", color: theme.diffAddedText) { review.apply(comment) }
                }
            }
            Text(ReviewText.styled(comment.message, theme: theme))
                .foregroundStyle(theme.textSecondary).lineSpacing(4)
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            if let suggestion = comment.suggestion {
                VStack(alignment: .leading, spacing: theme.s1) {
                    Text("Suggested change").font(theme.small).foregroundStyle(theme.textTertiary)
                    SuggestionPreview(original: comment.originalSnippet, suggestion: suggestion, path: comment.filePath)
                }
            }
        }
        .padding(theme.s4)
        .padding(.leading, theme.s1)
        .frame(maxWidth: Self.maxWidth, alignment: .leading)
        .background(theme.surfaceRaised, in: RoundedRectangle(cornerRadius: theme.radius))
        .overlay {
            RoundedRectangle(cornerRadius: theme.radius).strokeBorder(theme.fill, lineWidth: 1)
        }
        .overlay(alignment: .leading) {
            RoundedRectangle(cornerRadius: 1).fill(SeverityBadge.color(comment.severity, theme)).frame(width: 3).padding(.vertical, theme.s3)
        }
        .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
    }
}

/// A tinted icon button: red to throw away, green to accept.
private struct CardAction: View {
    @Environment(\.theme) private var theme
    let symbol: String
    let label: String
    let color: Color
    let action: () -> Void
    @State private var hovering = false

    static let size: CGFloat = 24

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: theme.iconSize, weight: .semibold))
                .foregroundStyle(color)
                .frame(width: Self.size, height: Self.size)
                .background(color.opacity(hovering ? 0.28 : 0.14), in: RoundedRectangle(cornerRadius: theme.radiusSmall))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(theme.quick, value: hovering)
        .help(label)
        .accessibilityLabel(label)
    }
}

/// Model prose with its `code spans` set apart, instead of raw backticks.
enum ReviewText {
    static func styled(_ text: String, theme: Theme) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        guard var styled = try? AttributedString(markdown: text, options: options) else { return AttributedString(text) }
        for run in styled.runs where run.inlinePresentationIntent?.contains(.code) == true {
            styled[run.range].foregroundColor = theme.textPrimary
            styled[run.range].backgroundColor = theme.fill
        }
        return styled
    }
}

private struct SuggestionPreview: View {
    @Environment(\.theme) private var theme
    let original: String
    let suggestion: String
    let path: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(lines(original).enumerated()), id: \.offset) { _, line in
                row("−", line, theme.diffRemoved, theme.diffRemovedText)
            }
            ForEach(Array(lines(suggestion).enumerated()), id: \.offset) { _, line in
                row("+", line, theme.diffAdded, theme.diffAddedText)
            }
        }
        .font(theme.codeSmall)
    }

    private func lines(_ s: String) -> [String] {
        var lines = s.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if lines.last == "" { lines.removeLast() }
        return lines
    }

    private func row(_ sign: String, _ text: String, _ background: Color, _ signColor: Color) -> some View {
        HStack(spacing: theme.s2) {
            Text(sign).foregroundStyle(signColor)
            Highlighter.text(text, path: path, theme: theme).textSelection(.enabled)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, theme.s2)
        .frame(minHeight: theme.codeLineHeight)
        .background(background, in: Rectangle())
    }
}

struct SeverityBadge: View {
    @Environment(\.theme) private var theme
    let severity: ReviewSeverity
    var count: Int? = nil

    var body: some View {
        Text([count.map(String.init), severity.rawValue.lowercased()].compactMap { $0 }.joined(separator: " "))
            .font(theme.small)
            .foregroundStyle(Self.color(severity, theme))
            .padding(.horizontal, 6)
            .frame(height: theme.badgeHeight)
            .background(Self.color(severity, theme).opacity(0.14), in: Capsule())
            .fixedSize()
    }

    static func color(_ severity: ReviewSeverity, _ theme: Theme) -> Color {
        switch severity {
        case .bug: theme.diffRemovedText
        case .warning: theme.synString
        case .suggestion: theme.accent
        case .info: theme.textTertiary
        }
    }
}
