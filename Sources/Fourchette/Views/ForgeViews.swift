import AppKit
import GitKit
import SwiftUI

/// Filters, search and the list of pull/merge requests or issues, laid out like the forges' own lists.
struct ForgeListView: View {
    @Environment(\.theme) private var theme
    let repo: Repository
    @Bindable var model: ForgeModel
    @State private var creating = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: theme.s1) {
                ForEach(ForgeFilter.available(for: model.kind)) { filter in
                    FilterPill(title: filter.rawValue.capitalized, symbol: Self.symbol(filter, kind: model.kind),
                               on: model.filter == filter) { model.filter = filter }
                        .help("Show \(filter == .all ? "every" : filter.rawValue) \(model.kind == .issue ? "issue" : "request")s")
                }
                FilterPill(title: "Mine", symbol: "person", on: model.mine) { model.mine.toggle() }
                    .help("Only the ones you opened")
                Spacer(minLength: 0)
                if model.isLoading { ProgressView().controlSize(.small) }
                AccountMenu(repo: repo, model: model)
                IconButton(symbol: "arrow.clockwise", label: "Refresh") { model.reload() }
                if model.kind == .issue {
                    Button { creating = true } label: { Label("New", systemImage: "plus") }
                        .buttonStyle(.borderedProminent).controlSize(.small).tint(theme.stateOpen)
                        .help("Open a new issue")
                }
            }
            .padding(.horizontal, theme.s3)
            .frame(height: 40)
            HStack(spacing: theme.s2) {
                Image(systemName: "magnifyingglass").font(.system(size: theme.iconSize)).foregroundStyle(theme.textTertiary)
                TextField("Search, then ↩", text: $model.search)
                    .textFieldStyle(.plain)
                    .onSubmit { model.reload() }
                    .accessibilityLabel("Search")
            }
            .padding(.horizontal, theme.s2)
            .frame(height: 26)
            .background(theme.fill, in: RoundedRectangle(cornerRadius: theme.radius))
            .padding(.horizontal, theme.s3)
            .padding(.bottom, theme.s2)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if model.items.isEmpty && !model.isLoading {
                        Text(model.failure ?? "Nothing here").font(theme.small).foregroundStyle(theme.textTertiary)
                            .textSelection(.enabled).padding(theme.s4)
                    }
                    ForEach(model.items) { item in
                        ForgeRow(repo: repo, model: model, item: item, ci: item.sha.flatMap { repo.ci?.status(of: $0) } ?? item.status,
                                 selected: model.selected == item.number)
                        Divider()
                    }
                }
                .padding(.bottom, theme.s4)
            }
        }
        .task(id: ObjectIdentifier(model)) { model.loadIfNeeded() }
        .sheet(isPresented: $creating) { NewIssueSheet(model: model) }
    }

    private static func symbol(_ filter: ForgeFilter, kind: ForgeKind) -> String {
        switch filter {
        case .open: kind == .issue ? "smallcircle.filled.circle" : "arrow.triangle.pull"
        case .closed: kind == .issue ? "checkmark.circle" : "xmark.circle"
        case .merged: "arrow.triangle.merge"
        case .all: "tray.full"
        }
    }
}

/// Which login the forge calls go through: the CLI's own, or an account added with a token in Settings.
private struct AccountMenu: View {
    @Environment(\.theme) private var theme
    let repo: Repository
    let model: ForgeModel

    var body: some View {
        let accounts = model.accounts
        if !accounts.isEmpty {
            let current = model.account
            Menu {
                Toggle("\(model.client.provider == .github ? "gh" : "glab") login", isOn: Binding(
                    get: { current == nil }, set: { _ in Task { await repo.useForgeAccount(nil) } }))
                ForEach(accounts) { account in
                    Toggle(account.user, isOn: Binding(
                        get: { current == account }, set: { _ in Task { await repo.useForgeAccount(account) } }))
                }
                Divider()
                SettingsLink { Text("Accounts…") }
            } label: {
                HStack(spacing: theme.s1) {
                    Image(systemName: "person.crop.circle").font(.system(size: theme.iconSize + 1))
                    Text(current?.user ?? model.viewer ?? "Account").lineLimit(1)
                }
                .font(theme.small).foregroundStyle(theme.textSecondary)
            }
            .menuStyle(.borderlessButton).fixedSize()
            .help("Acting as \(current?.user ?? model.viewer ?? "the CLI's login")")
        }
    }
}

/// One row: state, title and labels, who and when, then checks, review and author; actions on hover or right click.
private struct ForgeRow: View {
    @Environment(\.theme) private var theme
    let repo: Repository
    let model: ForgeModel
    let item: ForgeItem
    let ci: CIStatus?
    let selected: Bool
    @State private var hovering = false

    var body: some View {
        HStack(alignment: .top, spacing: theme.s3) {
            StateIcon(item: item).frame(width: 16).padding(.top, 2)
            VStack(alignment: .leading, spacing: theme.s1) {
                Text(item.title).fontWeight(.semibold).foregroundStyle(theme.textPrimary).lineLimit(2)
                if !item.labels.isEmpty {
                    HStack(spacing: theme.s1) { ForEach(item.labels.prefix(4), id: \.name) { LabelChip(label: $0) } }
                }
                Text(byline).font(theme.small).foregroundStyle(theme.textTertiary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if hovering {
                RowActions(repo: repo, model: model, item: item)
            } else {
                HStack(spacing: theme.s2) {
                    if let ci { CIStatusIcon(status: ci) }
                    if let decision = item.reviewDecision { ReviewIcon(decision: decision) }
                    Avatar(name: item.author, email: item.author, size: 18).help(item.author)
                }
                .padding(.top, 1)
            }
        }
        .padding(.horizontal, theme.s3).padding(.vertical, theme.s2)
        .background(selected ? theme.selection : hovering ? theme.hover : .clear)
        .overlay(alignment: .leading) {
            if selected { Rectangle().fill(theme.accent).frame(width: 2) }
        }
        .contentShape(Rectangle())
        .onTapGesture { model.selected = item.number }
        .onHover { hovering = $0 }
        .contextMenu { ForgeMenu(repo: repo, model: model, item: item) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    private var byline: String {
        var parts = ["\(model.numberPrefix)\(item.number)", "by \(item.author)"]
        if let date = item.updatedAt { parts.append("updated \(RelativeDate.short(date))") }
        if let branch = item.branch { parts.append(branch) }
        return parts.joined(separator: " · ")
    }
}

private struct RowActions: View {
    @Environment(\.theme) private var theme
    let repo: Repository
    let model: ForgeModel
    let item: ForgeItem

    var body: some View {
        HStack(spacing: 0) {
            if model.busy == "checkout:\(item.number)" {
                ProgressView().controlSize(.small).frame(width: 30)
            } else if item.branch != nil && item.state == .open {
                IconButton(symbol: "arrow.down.to.line.compact", label: "Check Out") { Task { await model.checkout(item.number) } }
            }
            if let url = item.url {
                IconButton(symbol: "arrow.up.right.square", label: "Open in Browser") { NSWorkspace.shared.open(url) }
            }
            Menu { ForgeMenu(repo: repo, model: model, item: item) } label: {
                Image(systemName: "ellipsis").font(.system(size: theme.iconSize + 1)).foregroundStyle(theme.textSecondary)
                    .frame(width: 24, height: 24)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help("More actions: merge, close, draft, copy link")
            .accessibilityLabel("More Actions")
        }
        .disabled(model.busy != nil)
    }
}

/// Every action on one request or issue, for the row's context menu and its "…" button.
private struct ForgeMenu: View {
    let repo: Repository
    let model: ForgeModel
    let item: ForgeItem

    var body: some View {
        let ref = "\(model.numberPrefix)\(item.number)"
        if item.branch != nil && item.state == .open {
            Menu("Merge") {
                ForEach(MergeMethod.allCases) { method in
                    Button(MergeBox.title(method)) { confirmMerge(repo: repo, model: model, item: item, method: method) }
                }
            }
            .disabled(item.isDraft || checks(of: item, repo: repo)?.isActive == true)
            Button(item.isDraft ? "Ready for Review" : "Mark as Draft") { Task { await model.setDraft(!item.isDraft, number: item.number) } }
            Button("Check Out") { Task { await model.checkout(item.number) } }
            Divider()
        }
        if item.state == .open {
            Button("Close \(ref)…") {
                repo.confirmation = Confirmation(title: "Close \(ref)?", message: item.title, confirm: "Close") {
                    await model.setOpen(false, number: item.number)
                }
            }
        } else if item.state == .closed {
            Button("Reopen \(ref)") { Task { await model.setOpen(true, number: item.number) } }
        }
        if let url = item.url {
            Divider()
            Button("Open in Browser") { NSWorkspace.shared.open(url) }
            Button("Copy Link") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(url.absoluteString, forType: .string)
            }
        }
    }
}

@MainActor private func confirmMerge(repo: Repository, model: ForgeModel, item: ForgeItem, method: MergeMethod) {
    let ref = "\(model.numberPrefix)\(item.number)"
    repo.confirmation = Confirmation(
        title: "\(MergeBox.title(method)) \(ref)?", message: "\(item.branch ?? "") goes into \(item.baseBranch ?? "the base branch").",
        confirm: MergeBox.title(method)) { await model.merge(item.number, method: method) }
}

/// The selected request or issue: header, then its conversation or (requests only) its changed files.
struct ForgeDetailView: View {
    @Environment(\.theme) private var theme
    let repo: Repository
    @Bindable var model: ForgeModel
    @State private var showsFiles = false

    var body: some View {
        if let d = model.detail, d.item.number == model.selected {
            ScrollView {
                VStack(alignment: .leading, spacing: theme.s5) {
                    Header(repo: repo, model: model, detail: d)
                    if model.kind == .pullRequest {
                        HStack(spacing: theme.s4) {
                            Tab(title: "Conversation", count: d.comments.count, symbol: "bubble.left.and.bubble.right", on: !showsFiles) { showsFiles = false }
                                .help("Description, comments, reviews and merge")
                            Tab(title: "Files", count: model.files?.count, symbol: "doc.text", on: showsFiles) { showsFiles = true }
                                .help("Changed files and their diff")
                            Spacer(minLength: 0)
                        }
                        .overlay(alignment: .bottom) { Divider() }
                    } else {
                        Divider()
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

/// Title and number, the state pill with who wants what, then labels and assignees; quick actions top right.
private struct Header: View {
    @Environment(\.theme) private var theme
    let repo: Repository
    let model: ForgeModel
    let detail: ForgeDetail

    var body: some View {
        let item = detail.item
        VStack(alignment: .leading, spacing: theme.s3) {
            HStack(alignment: .firstTextBaseline, spacing: theme.s2) {
                (Text(item.title) + Text("  \(model.numberPrefix)\(String(item.number))").foregroundStyle(theme.textTertiary))
                    .font(theme.title).textSelection(.enabled)
                Spacer(minLength: theme.s2)
                RowActions(repo: repo, model: model, item: item)
            }
            HStack(spacing: theme.s2) {
                StatePill(item: item)
                if let ci = item.sha.flatMap({ repo.ci?.status(of: $0) }) ?? item.status { CIStatusPill(status: ci).help("Checks \(CIStatusIcon(status: ci).label)") }
                summary(item).font(theme.small).foregroundStyle(theme.textSecondary).lineLimit(2)
            }
            if model.kind == .pullRequest && item.state == .open {
                HStack(spacing: theme.s2) {
                    MergeButton(repo: repo, model: model, item: item)
                    if detail.hasConflicts {
                        Label("Conflicts", systemImage: "exclamationmark.triangle.fill").font(theme.small).foregroundStyle(theme.diffRemovedText)
                    }
                    if let decision = detail.reviewDecision { ReviewIcon(decision: decision, showsText: true) }
                }
                .controlSize(.small)
            }
            if !item.labels.isEmpty || !detail.assignees.isEmpty {
                HStack(spacing: theme.s2) {
                    ForEach(item.labels, id: \.name) { LabelChip(label: $0) }
                    if !detail.assignees.isEmpty {
                        Label(detail.assignees.joined(separator: ", "), systemImage: "person.2")
                            .font(theme.small).foregroundStyle(theme.textTertiary)
                    }
                }
            }
        }
    }

    private func summary(_ item: ForgeItem) -> Text {
        let author = Text(item.author).fontWeight(.semibold).foregroundStyle(theme.textPrimary)
        let when = item.updatedAt.map { Text(" · updated \(RelativeDate.short($0))") } ?? Text("")
        guard let branch = item.branch, let base = item.baseBranch else { return author + Text(" opened this issue") + when }
        let verb = item.state == .merged ? " merged " : " wants to merge "
        return author + Text(verb) + code(branch) + Text(" into ") + code(base) + when
    }

    private func code(_ s: String) -> Text { Text(s).font(theme.codeSmall).foregroundStyle(theme.accent) }
}

private struct Tab: View {
    @Environment(\.theme) private var theme
    let title: String
    let count: Int?
    let symbol: String
    let on: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: theme.s1) {
                Image(systemName: symbol).font(.system(size: theme.iconSize))
                Text(title)
                if let count {
                    Text("\(count)").font(theme.small).padding(.horizontal, 6).frame(height: theme.badgeHeight)
                        .background(theme.fill, in: Capsule())
                }
            }
            .foregroundStyle(on ? theme.textPrimary : theme.textTertiary)
            .padding(.bottom, theme.s2)
            .overlay(alignment: .bottom) { Rectangle().fill(on ? theme.accent : .clear).frame(height: 2) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// The description, checks, then every comment and review in order; the merge box and the composer close it.
private struct Conversation: View {
    @Environment(\.theme) private var theme
    let repo: Repository
    let model: ForgeModel
    let detail: ForgeDetail

    var body: some View {
        VStack(alignment: .leading, spacing: theme.s4) {
            CommentCard(author: detail.item.author, date: nil, verdict: nil, action: "opened",
                        text: detail.body.isEmpty ? "No description provided." : detail.body)
            if let ci = repo.ci, let sha = detail.item.sha, detail.item.state == .open {
                ChecksView(monitor: ci, sha: sha)
            }
            ForEach(detail.comments) { c in
                CommentCard(author: c.author, date: c.createdAt, verdict: c.verdict, action: c.verdict == nil ? "commented" : "reviewed", text: c.body)
            }
            if model.kind == .pullRequest && detail.item.state == .open {
                MergeBox(repo: repo, model: model, detail: detail)
            }
            Composer(repo: repo, model: model, item: detail.item)
        }
    }
}

private struct CommentCard: View {
    @Environment(\.theme) private var theme
    let author: String
    let date: Date?
    let verdict: String?
    let action: String
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: theme.s3) {
            Avatar(name: author, email: author, size: 24)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: theme.s2) {
                    Text(author).fontWeight(.semibold).foregroundStyle(theme.textPrimary)
                    Text([action, date.map { RelativeDate.short($0) }].compactMap { $0 }.joined(separator: " "))
                        .foregroundStyle(theme.textTertiary)
                    if let verdict { ReviewIcon(decision: verdict, showsText: true) }
                    Spacer(minLength: 0)
                }
                .font(theme.small)
                .padding(.horizontal, theme.s3).frame(height: 30)
                .background(theme.fill)
                if !text.isEmpty {
                    MarkdownBlocks(text: text).padding(theme.s3).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .background(theme.surface)
            .clipShape(RoundedRectangle(cornerRadius: theme.radius))
            .overlay { RoundedRectangle(cornerRadius: theme.radius).strokeBorder(theme.fill, lineWidth: 1) }
        }
    }
}

/// What stands between the request and its merge (draft, conflicts, reviews, checks), then the merge button.
/// The chosen method is remembered, like the forges do.
private struct MergeBox: View {
    @Environment(\.theme) private var theme
    let repo: Repository
    let model: ForgeModel
    let detail: ForgeDetail

    static func title(_ method: MergeMethod) -> String {
        switch method {
        case .merge: "Merge"
        case .squash: "Squash and Merge"
        case .rebase: "Rebase and Merge"
        }
    }

    var body: some View {
        let item = detail.item
        VStack(alignment: .leading, spacing: 0) {
            if item.isDraft {
                row("circle.dashed", theme.textTertiary, "This request is still a draft", "Mark it ready to merge it.")
            }
            if detail.hasConflicts {
                row("exclamationmark.triangle.fill", theme.diffRemovedText, "This branch has conflicts", "Resolve them before merging.")
            }
            if let decision = detail.reviewDecision {
                row(decision == "approved" ? "checkmark.circle.fill" : decision == "changes requested" ? "xmark.circle.fill" : "circle",
                    decision == "approved" ? theme.diffAddedText : decision == "changes requested" ? theme.diffRemovedText : theme.textTertiary,
                    decision.prefix(1).uppercased() + decision.dropFirst(), nil)
            }
            if let status = checks(of: item, repo: repo) {
                row(status == .success ? "checkmark.circle.fill" : status == .failed ? "xmark.circle.fill" : "clock",
                    status == .success ? theme.diffAddedText : status == .failed ? theme.diffRemovedText : theme.synString,
                    status == .success ? "All checks have passed" : status == .failed ? "Some checks failed" : "Checks are running", nil)
            }
            HStack(spacing: theme.s3) {
                MergeButton(repo: repo, model: model, item: item)
                let drafting = model.busy == "draft:\(item.number)"
                if item.isDraft {
                    LoadingButton(title: "Ready for Review", loading: drafting) { await model.setDraft(false, number: item.number) }
                        .help("Take it out of draft so it can be merged")
                } else {
                    LoadingButton(title: "Mark as Draft", loading: drafting) { await model.setDraft(true, number: item.number) }
                        .help("Back to draft: it can't be merged until marked ready")
                }
                Spacer(minLength: 0)
            }
            .font(theme.small)
            .padding(theme.s3)
        }
        .background(theme.surface)
        .clipShape(RoundedRectangle(cornerRadius: theme.radius))
        .overlay { RoundedRectangle(cornerRadius: theme.radius).strokeBorder(theme.stateOpen.opacity(0.6), lineWidth: 1) }
        .disabled(model.busy != nil)
    }

    private func row(_ symbol: String, _ color: Color, _ title: String, _ detail: String?) -> some View {
        HStack(spacing: theme.s3) {
            Image(systemName: symbol).font(.system(size: theme.iconSize + 2)).foregroundStyle(color).frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.semibold).foregroundStyle(theme.textPrimary)
                if let detail { Text(detail).font(theme.small).foregroundStyle(theme.textTertiary) }
            }
            Spacer(minLength: 0)
        }
        .padding(theme.s3)
        .overlay(alignment: .bottom) { Divider() }
    }
}

/// Green split button: a click merges with the last method used (asking first), the arrow picks another.
private struct MergeButton: View {
    @Environment(\.theme) private var theme
    let repo: Repository
    let model: ForgeModel
    let item: ForgeItem
    @AppStorage("mergeMethod") private var method = MergeMethod.merge

    static let height: CGFloat = 28

    var body: some View {
        // Drawn by hand: macOS greys out a prominent Menu, and the merge button has to stand out.
        let ciRunning = checks(of: item, repo: repo)?.isActive == true
        let merging = model.busy == "merge:\(item.number)"
        let enabled = !item.isDraft && !ciRunning && model.busy == nil
        HStack(spacing: 0) {
            Button { confirmMerge(repo: repo, model: model, item: item, method: method) } label: {
                HStack(spacing: theme.s2) {
                    if merging {
                        ProgressView().controlSize(.mini).tint(.white)
                    } else {
                        Image(systemName: ciRunning ? "clock" : "arrow.triangle.merge")
                    }
                    Text(merging ? "Merging…" : ciRunning ? "Waiting for Checks" : MergeBox.title(method))
                }
                .padding(.horizontal, theme.s3).frame(height: Self.height).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(item.isDraft ? "Mark it ready first" : ciRunning ? "Merging opens once the checks have finished" : "\(MergeBox.title(method)) (asks first)")
            Rectangle().fill(.white.opacity(0.3)).frame(width: 1, height: Self.height - 10)
            Menu {
                ForEach(MergeMethod.allCases) { m in
                    Button(MergeBox.title(m)) {
                        method = m
                        confirmMerge(repo: repo, model: model, item: item, method: m)
                    }
                }
            } label: {
                Image(systemName: "chevron.down").font(.system(size: theme.iconSize - 2, weight: .bold)).foregroundStyle(.white)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .frame(width: Self.height, height: Self.height)
            .help("Pick another merge method")
        }
        .font(theme.body.weight(.semibold))
        .foregroundStyle(.white)
        .background(theme.stateOpen, in: RoundedRectangle(cornerRadius: theme.radius))
        .fixedSize()
        .opacity(enabled || merging ? 1 : 0.45)
        .disabled(!enabled)
    }
}

/// The request's checks: live from CI when it's on, else the rollup the listing carried.
@MainActor private func checks(of item: ForgeItem, repo: Repository) -> CIStatus? {
    item.sha.flatMap { repo.ci?.status(of: $0) } ?? item.status
}

/// Comment box. On an open request the same text can go with an approval or a request for changes (not on one's own:
/// the forges refuse it); closing takes the text along as a last comment.
private struct Composer: View {
    @Environment(\.theme) private var theme
    let repo: Repository
    @Bindable var model: ForgeModel
    let item: ForgeItem

    static let height: CGFloat = 90

    var body: some View {
        let hasText = !model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let ref = "\(model.numberPrefix)\(item.number)"
        let noun = model.kind == .issue ? "Issue" : model.client.provider == .github ? "Pull Request" : "Merge Request"
        VStack(alignment: .leading, spacing: theme.s2) {
            TextEditor(text: $model.draft)
                .font(theme.body)
                .scrollContentBackground(.hidden)
                .frame(height: Self.height)
                .padding(theme.s2)
                .background(theme.surface, in: RoundedRectangle(cornerRadius: theme.radius))
                .overlay { RoundedRectangle(cornerRadius: theme.radius).strokeBorder(theme.fill, lineWidth: 1) }
                .overlay(alignment: .topLeading) {
                    if model.draft.isEmpty {
                        Text("Leave a comment (markdown)").foregroundStyle(theme.textTertiary)
                            .padding(.horizontal, theme.s3).padding(.vertical, theme.s2)
                            .allowsHitTesting(false)
                    }
                }
                .accessibilityLabel("Comment")
            HStack(spacing: theme.s2) {
                if item.state == .open {
                    LoadingButton(title: hasText ? "Close with Comment" : "Close \(noun)", loading: model.busy == "close:\(item.number)") {
                        repo.confirmation = Confirmation(title: "Close \(ref)?", message: item.title, confirm: "Close") {
                            await model.setOpen(false, number: item.number)
                        }
                    }
                    .foregroundStyle(theme.diffRemovedText)
                    .help(hasText ? "Post the comment, then close" : "Close without merging; asks first")
                } else if item.state == .closed {
                    LoadingButton(title: hasText ? "Reopen with Comment" : "Reopen \(noun)", loading: model.busy == "reopen:\(item.number)") {
                        await model.setOpen(true, number: item.number)
                    }
                    .help(hasText ? "Reopen, then post the comment" : "Reopen")
                }
                Spacer(minLength: 0)
                if model.kind == .pullRequest && item.state == .open && !model.isOwn(item) {
                    if model.client.supportsRequestChanges {
                        LoadingButton(title: "Request Changes", loading: model.busy == "requestChanges") { await model.review(.requestChanges) }
                            .disabled(!hasText)
                            .help(hasText ? "Ask for changes, with the comment" : "Write what should change first")
                    }
                    LoadingButton(title: "Approve", loading: model.busy == "approve", prominent: true, tint: theme.stateOpen) { await model.review(.approve) }
                        .help(hasText ? "Approve, with the comment" : "Approve")
                }
                LoadingButton(title: "Comment", loading: model.busy == "comment", prominent: true) { await model.comment() }
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(!hasText)
                    .help("Post the comment (⌘↩)")
            }
            .controlSize(.small)
            .disabled(model.busy != nil)
        }
    }
}

/// Changed files beside the selected file's diff, like the forges' file tree; stacked when the pane is narrow.
private struct Files: View {
    @Environment(\.theme) private var theme
    @Bindable var model: ForgeModel
    @State private var width: CGFloat = 0

    static let treeWidth: CGFloat = 220
    static let sideBySideWidth: CGFloat = 640

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let files = model.files, files.isEmpty {
                Text("No changes").foregroundStyle(theme.textTertiary)
            } else if let files = model.files {
                let tree = FileTree(files: files.map(\.change),
                                    stats: Dictionary(files.map { ($0.path, ($0.additions, $0.deletions)) }, uniquingKeysWith: { a, _ in a }),
                                    selection: $model.selectedFile)
                let diff = files.first { $0.path == model.selectedFile }.map {
                    DiffView(file: $0).id("\(model.selected ?? 0)\($0.path)")
                }
                if width >= Self.sideBySideWidth {
                    HStack(alignment: .top, spacing: theme.s4) {
                        tree.frame(width: Self.treeWidth)
                        Divider()
                        diff
                    }
                } else {
                    tree
                    diff.padding(.top, theme.s6)
                }
            } else if let failure = model.detailFailure {
                Text(failure).font(theme.small).foregroundStyle(theme.textTertiary).textSelection(.enabled)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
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

/// Headings, list items, quotes and fenced code as blocks, the rest as inline markdown.
private struct MarkdownBlocks: View {
    @Environment(\.theme) private var theme
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: theme.s2) {
            ForEach(Array(MarkdownBlock.parse(text).enumerated()), id: \.offset) { _, block in
                view(block)
            }
        }
        .foregroundStyle(theme.textPrimary)
        .textSelection(.enabled)
    }

    @ViewBuilder private func view(_ block: MarkdownBlock) -> some View {
        switch block {
        case .heading(let level, let s):
            inline(s).font(level <= 2 ? theme.title : theme.body.weight(.semibold)).padding(.top, theme.s1)
        case .item(let s):
            HStack(alignment: .firstTextBaseline, spacing: theme.s2) {
                Text("•").foregroundStyle(theme.textTertiary)
                inline(s)
            }
        case .quote(let s):
            inline(s).foregroundStyle(theme.textSecondary).padding(.leading, theme.s3)
                .overlay(alignment: .leading) { Rectangle().fill(theme.fill).frame(width: 3) }
        case .code(let s):
            Text(s).font(theme.codeSmall).padding(theme.s2).frame(maxWidth: .infinity, alignment: .leading)
                .background(theme.fill, in: RoundedRectangle(cornerRadius: theme.radiusSmall))
        case .paragraph(let s):
            inline(s)
        }
    }

    private func inline(_ s: String) -> some View {
        Text(ReviewText.styled(s, theme: theme)).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
    }

}

private struct FilterPill: View {
    @Environment(\.theme) private var theme
    let title: String
    let symbol: String
    let on: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(theme.small)
                .foregroundStyle(on ? theme.textPrimary : theme.textTertiary)
                .padding(.horizontal, theme.s2).frame(height: 24)
                .background(on ? theme.selection : hovering ? theme.hover : .clear, in: RoundedRectangle(cornerRadius: theme.radius))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

private struct StateIcon: View {
    @Environment(\.theme) private var theme
    let item: ForgeItem

    var body: some View {
        Image(systemName: StatePill.symbol(item)).font(.system(size: theme.iconSize + 1, weight: .medium))
            .foregroundStyle(StatePill.color(item, theme))
            .accessibilityLabel(StatePill.label(item))
    }
}

/// Solid state badge with its icon, as the forges show it at the top of a request or issue.
private struct StatePill: View {
    @Environment(\.theme) private var theme
    let item: ForgeItem

    var body: some View {
        Label(Self.label(item).capitalized, systemImage: Self.symbol(item))
            .font(theme.small.weight(.medium))
            .foregroundStyle(.white)
            .padding(.horizontal, theme.s2).frame(height: 24)
            .background(Self.color(item, theme), in: Capsule())
            .fixedSize()
    }

    static func label(_ item: ForgeItem) -> String {
        switch item.state {
        case .open: item.isDraft ? "draft" : "open"
        case .merged: "merged"
        case .closed: "closed"
        }
    }

    static func symbol(_ item: ForgeItem) -> String {
        let isRequest = item.branch != nil
        switch item.state {
        case .open: return item.isDraft ? "circle.dashed" : isRequest ? "arrow.triangle.pull" : "smallcircle.filled.circle"
        case .merged: return "arrow.triangle.merge"
        case .closed: return isRequest ? "xmark.circle" : "checkmark.circle"
        }
    }

    /// A closed issue was done (purple, like a merge); a closed request was dropped (red).
    static func color(_ item: ForgeItem, _ theme: Theme) -> Color {
        switch item.state {
        case .open: item.isDraft ? theme.stateDraft : theme.stateOpen
        case .merged: theme.stateMerged
        case .closed: item.branch == nil ? theme.stateMerged : theme.stateClosed
        }
    }
}

/// Review verdict as an icon (lists) or an icon with its words (timeline).
private struct ReviewIcon: View {
    @Environment(\.theme) private var theme
    let decision: String
    var showsText = false

    var body: some View {
        let (symbol, color) = style
        HStack(spacing: theme.s1) {
            Image(systemName: symbol).font(.system(size: theme.iconSize))
            if showsText { Text(decision) }
        }
        .font(theme.small)
        .foregroundStyle(color)
        .help(decision.prefix(1).uppercased() + decision.dropFirst())
        .accessibilityLabel(decision)
    }

    private var style: (String, Color) {
        switch decision {
        case "approved": ("checkmark.circle.fill", theme.diffAddedText)
        case "changes requested": ("exclamationmark.circle.fill", theme.diffRemovedText)
        case "review required": ("eye", theme.textTertiary)
        default: ("bubble.left", theme.textTertiary)
        }
    }
}

/// A label in its forge color: a dot and a tint, with the name in the regular text color so any color stays readable.
private struct LabelChip: View {
    @Environment(\.theme) private var theme
    let label: ForgeLabel

    var body: some View {
        let color = label.color.flatMap { UInt32($0, radix: 16) }.map { Color(nsColor: NSColor(hex: $0)) } ?? theme.textTertiary
        HStack(spacing: theme.s1) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(label.name).lineLimit(1)
        }
        .font(theme.small)
        .foregroundStyle(theme.textSecondary)
        .padding(.horizontal, 6)
        .frame(height: theme.badgeHeight + 2)
        .background(color.opacity(0.16), in: Capsule())
        .overlay { Capsule().strokeBorder(color.opacity(0.45), lineWidth: 1) }
        .fixedSize()
    }
}
