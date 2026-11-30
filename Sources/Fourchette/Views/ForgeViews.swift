import AppKit
import GitKit
import SwiftUI

/// Filters, search and the list of pull/merge requests or issues.
struct ForgeListView: View {
    @Environment(\.theme) private var theme
    let repo: Repository
    @Bindable var model: ForgeModel
    @State private var creating = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: theme.s3) {
                ForEach(ForgeFilter.available(for: model.kind)) { filter in
                    Chip(title: filter.rawValue.capitalized, on: model.filter == filter) { model.filter = filter }
                }
                Chip(title: "Mine", on: model.mine) { model.mine.toggle() }
                Spacer(minLength: 0)
                if model.isLoading { ProgressView().controlSize(.small) }
                if model.kind == .issue { IconButton(symbol: "plus", label: "New Issue") { creating = true } }
                IconButton(symbol: "arrow.clockwise", label: "Refresh") { model.reload() }
            }
            .padding(.horizontal, theme.s3)
            .frame(height: 36)
            HStack(spacing: theme.s2) {
                Image(systemName: "magnifyingglass").font(.system(size: theme.iconSize)).foregroundStyle(theme.textTertiary)
                TextField("Search, then ↩", text: $model.search)
                    .textFieldStyle(.plain)
                    .onSubmit { model.reload() }
                    .accessibilityLabel("Search")
            }
            .padding(.horizontal, theme.s3)
            .padding(.bottom, theme.s2)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if model.items.isEmpty && !model.isLoading {
                        Text(model.failure ?? "Nothing here").font(theme.small).foregroundStyle(theme.textTertiary)
                            .textSelection(.enabled).padding(theme.s2)
                    }
                    ForEach(model.items) { item in
                        ForgeRow(item: item, prefix: model.numberPrefix, ci: item.sha.flatMap { repo.ci?.status(of: $0) },
                                 selected: model.selected == item.number) { model.selected = item.number }
                    }
                }
                .padding(.horizontal, theme.s2)
                .padding(.bottom, theme.s4)
            }
        }
        .task { model.loadIfNeeded() }
        .sheet(isPresented: $creating) { NewIssueSheet(model: model) }
    }
}

private struct ForgeRow: View {
    @Environment(\.theme) private var theme
    let item: ForgeItem
    let prefix: String
    let ci: CIStatus?
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: theme.s2) {
                StateIcon(item: item).frame(width: 14).padding(.top, 1)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: theme.s2) {
                        Text(item.title).lineLimit(1).foregroundStyle(selected ? theme.textPrimary : theme.textSecondary)
                        Spacer(minLength: 0)
                        if let ci { CIStatusIcon(status: ci) }
                    }
                    HStack(spacing: theme.s2) {
                        Text(["\(prefix)\(item.number)", item.author, item.updatedAt.map { RelativeDate.short($0) }].compactMap { $0 }
                            .joined(separator: " · "))
                            .lineLimit(1)
                        ForEach(item.labels.prefix(3), id: \.self) { LabelChip(name: $0) }
                    }
                    .font(theme.small).foregroundStyle(theme.textTertiary)
                }
            }
            .padding(.horizontal, theme.s2).padding(.vertical, 6)
            .background(selected ? theme.selection : hovering ? theme.hover : .clear, in: RoundedRectangle(cornerRadius: theme.radius))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .contextMenu {
            if let url = item.url { Button("Open in Browser") { NSWorkspace.shared.open(url) } }
        }
    }
}

/// The selected request or issue: header, actions, then its conversation or (requests only) its changed files.
struct ForgeDetailView: View {
    @Environment(\.theme) private var theme
    let repo: Repository
    @Bindable var model: ForgeModel
    @State private var showsFiles = false

    var body: some View {
        if let d = model.detail, d.item.number == model.selected {
            ScrollView {
                VStack(alignment: .leading, spacing: theme.s5) {
                    Header(detail: d, prefix: model.numberPrefix)
                    Actions(repo: repo, model: model, item: d.item)
                    if model.kind == .pullRequest {
                        HStack(spacing: theme.s3) {
                            Chip(title: "Conversation · \(d.comments.count)", on: !showsFiles) { showsFiles = false }
                            Chip(title: "Files", on: showsFiles) { showsFiles = true }
                        }
                    }
                    if showsFiles && model.kind == .pullRequest {
                        Files(model: model)
                    } else {
                        Conversation(repo: repo, model: model, detail: d)
                    }
                }
                .padding(theme.s6)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .id(d.item.number)
        } else if let failure = model.detailFailure {
            Text(failure).font(theme.small).foregroundStyle(theme.textTertiary).textSelection(.enabled)
                .padding(theme.s6).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.selected != nil {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            Text(model.kind == .issue ? "No issue selected" : "No request selected").foregroundStyle(theme.textTertiary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private struct Header: View {
    @Environment(\.theme) private var theme
    let detail: ForgeDetail
    let prefix: String

    var body: some View {
        let item = detail.item
        VStack(alignment: .leading, spacing: theme.s2) {
            (Text(item.title) + Text("  \(prefix)\(String(item.number))").foregroundStyle(theme.textTertiary))
                .font(theme.title).textSelection(.enabled)
            HStack(spacing: theme.s2) {
                StateCapsule(item: item)
                if let decision = detail.reviewDecision { Capsuled(text: decision, color: theme.textSecondary) }
                if detail.hasConflicts { Capsuled(text: "conflicts", color: theme.diffRemovedText) }
                Text([item.author, item.updatedAt.map { "updated \(RelativeDate.short($0))" }].compactMap { $0 }.joined(separator: " · "))
                    .font(theme.small).foregroundStyle(theme.textTertiary)
            }
            if let branch = item.branch, let base = item.baseBranch {
                Text("\(branch) → \(base)").font(theme.codeSmall).foregroundStyle(theme.textSecondary).textSelection(.enabled)
            }
            if !item.labels.isEmpty || !detail.assignees.isEmpty {
                HStack(spacing: theme.s2) {
                    ForEach(item.labels, id: \.self) { LabelChip(name: $0) }
                    if !detail.assignees.isEmpty {
                        Text("assigned to \(detail.assignees.joined(separator: ", "))").font(theme.small).foregroundStyle(theme.textTertiary)
                    }
                }
            }
        }
    }
}

/// State changes. Merging and closing ask first: other people see them right away.
private struct Actions: View {
    @Environment(\.theme) private var theme
    let repo: Repository
    let model: ForgeModel
    let item: ForgeItem

    var body: some View {
        let ref = "\(model.numberPrefix)\(item.number)"
        HStack(spacing: theme.s4) {
            if model.kind == .pullRequest && item.state == .open {
                Menu("Merge") {
                    ForEach(MergeMethod.allCases) { method in
                        Button(method.rawValue.capitalized) {
                            confirm("\(method.rawValue.capitalized) \(ref)?", "\(item.branch ?? "") goes into \(item.baseBranch ?? "the base branch").",
                                    method.rawValue.capitalized) { await model.merge(method) }
                        }
                    }
                }
                .menuStyle(.borderlessButton).fixedSize()
                .disabled(item.isDraft)
                .help(item.isDraft ? "Mark it ready first" : "Merge, squash or rebase")
                action(item.isDraft ? "Ready for Review" : "Mark as Draft") { await model.setDraft(!item.isDraft) }
                action("Check Out") { await model.checkout() }
            }
            if item.state == .open {
                Button("Close") {
                    confirm("Close \(ref)?", item.title, "Close") { await model.setOpen(false) }
                }
                .buttonStyle(.plain).foregroundStyle(theme.diffRemovedText)
            } else if item.state == .closed {
                action("Reopen") { await model.setOpen(true) }
            }
            Spacer(minLength: 0)
            if let url = item.url {
                IconButton(symbol: "arrow.up.right.square", label: "Open in Browser") { NSWorkspace.shared.open(url) }
            }
        }
        .font(theme.small)
        .disabled(model.busy)
    }

    private func action(_ title: String, run: @escaping @MainActor () async -> Void) -> some View {
        Button(title) { Task { await run() } }.buttonStyle(.plain).foregroundStyle(theme.accent)
    }

    private func confirm(_ title: String, _ message: String, _ verb: String, run: @escaping @MainActor () async -> Void) {
        repo.confirmation = Confirmation(title: title, message: message, confirm: verb, run: run)
    }
}

private struct Conversation: View {
    @Environment(\.theme) private var theme
    let repo: Repository
    let model: ForgeModel
    let detail: ForgeDetail

    var body: some View {
        VStack(alignment: .leading, spacing: theme.s4) {
            CommentCard(author: detail.item.author, date: nil, verdict: nil,
                        text: detail.body.isEmpty ? "No description." : detail.body)
            if let ci = repo.ci, let sha = detail.item.sha, detail.item.state == .open {
                ChecksView(monitor: ci, sha: sha)
            }
            ForEach(detail.comments) { c in
                CommentCard(author: c.author, date: c.createdAt, verdict: c.verdict, text: c.body)
            }
            Composer(model: model, item: detail.item)
        }
    }
}

private struct CommentCard: View {
    @Environment(\.theme) private var theme
    let author: String
    let date: Date?
    let verdict: String?
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: theme.s2) {
            HStack(spacing: theme.s2) {
                Text(author).foregroundStyle(theme.textSecondary)
                if let verdict {
                    Capsuled(text: verdict, color: verdict == "approved" ? theme.diffAddedText : verdict == "changes requested" ? theme.diffRemovedText : theme.textSecondary)
                }
                Spacer(minLength: 0)
                if let date { Text(RelativeDate.short(date)).foregroundStyle(theme.textTertiary) }
            }
            .font(theme.small)
            if !text.isEmpty {
                // shortcut: inline markdown only, headings and lists show their raw markers; a block renderer would fix it.
                Text(ReviewText.styled(text, theme: theme)).foregroundStyle(theme.textPrimary).textSelection(.enabled)
            }
        }
        .padding(theme.s3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.surface, in: RoundedRectangle(cornerRadius: theme.radius))
    }
}

/// Comment box. On an open request the same text can go with an approval or a request for changes.
private struct Composer: View {
    @Environment(\.theme) private var theme
    @Bindable var model: ForgeModel
    let item: ForgeItem

    static let height: CGFloat = 80

    var body: some View {
        let hasText = !model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        VStack(alignment: .leading, spacing: theme.s2) {
            TextEditor(text: $model.draft)
                .font(theme.body)
                .scrollContentBackground(.hidden)
                .frame(height: Self.height)
                .padding(theme.s1)
                .background(theme.hover, in: RoundedRectangle(cornerRadius: theme.radius))
                .overlay(alignment: .topLeading) {
                    if model.draft.isEmpty {
                        Text("Leave a comment (markdown)").foregroundStyle(theme.textTertiary)
                            .padding(.horizontal, theme.s2).padding(.vertical, theme.s1)
                            .allowsHitTesting(false)
                    }
                }
                .accessibilityLabel("Comment")
            HStack(spacing: theme.s3) {
                Spacer(minLength: 0)
                if model.kind == .pullRequest && item.state == .open {
                    if model.client.supportsRequestChanges {
                        Button("Request Changes") { Task { await model.review(.requestChanges) } }.buttonStyle(.plain)
                            .foregroundStyle(hasText ? theme.diffRemovedText : theme.textTertiary)
                            .disabled(!hasText)
                            .help("Needs a comment")
                    }
                    Button("Approve") { Task { await model.review(.approve) } }.buttonStyle(.plain).foregroundStyle(theme.diffAddedText)
                }
                Button("Comment") { Task { await model.comment() } }
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(!hasText)
                    .help("⌘↩")
            }
            .font(theme.small)
            .disabled(model.busy)
        }
    }
}

private struct Files: View {
    @Environment(\.theme) private var theme
    @Bindable var model: ForgeModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let files = model.files, files.isEmpty {
                Text("No changes").foregroundStyle(theme.textTertiary)
            } else if let files = model.files {
                FileTree(files: files.map(\.change),
                         stats: Dictionary(files.map { ($0.path, ($0.additions, $0.deletions)) }, uniquingKeysWith: { a, _ in a }),
                         selection: $model.selectedFile)
                if let file = files.first(where: { $0.path == model.selectedFile }) {
                    DiffView(file: file).id("\(model.selected ?? 0)\(file.path)").padding(.top, theme.s6)
                }
            } else if let failure = model.detailFailure {
                Text(failure).font(theme.small).foregroundStyle(theme.textTertiary).textSelection(.enabled)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .task(id: model.selected) { await model.loadFiles() }
    }
}

private struct NewIssueSheet: View {
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    let model: ForgeModel
    @State private var title = ""
    @State private var text = ""

    static let size = CGSize(width: 520, height: 360)

    var body: some View {
        VStack(alignment: .leading, spacing: theme.s4) {
            Text("New Issue").font(theme.title)
            TextField("Title", text: $title).textFieldStyle(.roundedBorder)
            TextEditor(text: $text)
                .font(theme.body)
                .scrollContentBackground(.hidden)
                .padding(theme.s1)
                .background(theme.hover, in: RoundedRectangle(cornerRadius: theme.radius))
                .accessibilityLabel("Description")
            HStack(spacing: theme.s3) {
                Spacer(minLength: 0)
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Create") {
                    let (t, b) = (title.trimmingCharacters(in: .whitespaces), text.trimmingCharacters(in: .whitespacesAndNewlines))
                    dismiss()
                    Task { await model.createIssue(title: t, body: b) }
                }
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(theme.s6)
        .frame(width: Self.size.width, height: Self.size.height)
    }
}

// MARK: small pieces

private struct Chip: View {
    @Environment(\.theme) private var theme
    let title: String
    let on: Bool
    let action: () -> Void

    var body: some View {
        Button(title, action: action).buttonStyle(.plain)
            .font(theme.small)
            .foregroundStyle(on ? theme.textPrimary : theme.textTertiary)
            .accessibilityAddTraits(on ? .isSelected : [])
    }
}

private struct StateIcon: View {
    @Environment(\.theme) private var theme
    let item: ForgeItem

    var body: some View {
        Image(systemName: symbol).font(.system(size: theme.iconSize - 1)).foregroundStyle(StateCapsule.color(item, theme))
            .accessibilityLabel(StateCapsule.label(item))
    }

    private var symbol: String {
        let isRequest = item.branch != nil
        switch item.state {
        case .open: return item.isDraft ? "circle.dashed" : isRequest ? "arrow.triangle.pull" : "smallcircle.filled.circle"
        case .merged: return "arrow.triangle.merge"
        case .closed: return isRequest ? "xmark.circle" : "checkmark.circle"
        }
    }
}

private struct StateCapsule: View {
    @Environment(\.theme) private var theme
    let item: ForgeItem

    var body: some View { Capsuled(text: Self.label(item), color: Self.color(item, theme)) }

    static func label(_ item: ForgeItem) -> String {
        switch item.state {
        case .open: item.isDraft ? "draft" : "open"
        case .merged: "merged"
        case .closed: "closed"
        }
    }

    static func color(_ item: ForgeItem, _ theme: Theme) -> Color {
        switch item.state {
        case .open: item.isDraft ? theme.textTertiary : theme.diffAddedText
        case .merged: theme.synKeyword
        case .closed: theme.diffRemovedText
        }
    }
}

/// Same capsule as the review severities.
private struct Capsuled: View {
    @Environment(\.theme) private var theme
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(theme.small)
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .frame(height: theme.badgeHeight)
            .background(color.opacity(0.14), in: Capsule())
            .fixedSize()
    }
}

private struct LabelChip: View {
    @Environment(\.theme) private var theme
    let name: String

    var body: some View { Capsuled(text: name, color: theme.textSecondary) }
}
