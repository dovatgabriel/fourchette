import AppKit
import GitKit
import SwiftUI

/// Detail pane of the main window: header actions plus the commit content.
struct CommitDetailView: View {
    @Environment(\.theme) private var theme
    @Environment(\.openWindow) private var openWindow
    @Bindable var repo: Repository
    let close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: theme.s1) {
                Spacer(minLength: 0)
                IconButton(symbol: "macwindow.on.rectangle", label: "Open in New Window (⇧⌘M)") { openInWindow() }
                    .disabled(repo.detail == nil)
                IconButton(symbol: "xmark", label: "Close Detail (⌘B)", action: close)
            }
            .padding(.horizontal, theme.s2)
            .frame(height: 36)

            // Keep showing the previous commit until the next one has loaded, then cross-fade: no blank flash.
            ZStack {
                if let d = repo.detail {
                    CommitDetailContent(detail: d, files: repo.files, selectedFile: $repo.selectedFile,
                                        fileActions: FileAction.inspect(repo, revision: d.sha),
                                        checks: repo.ci.map { ChecksView(monitor: $0, sha: d.sha) }) { repo.selectedSHA = $0 }
                        .id(d.sha)
                        .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: 4)), removal: .opacity))
                }
            }
            .animation(theme.appear, value: repo.detail?.sha)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .background {
            Button("Open in New Window") { openInWindow() }.keyboardShortcut("m", modifiers: [.command, .shift]).hidden()
        }
    }

    private func openInWindow() {
        guard let sha = repo.detail?.sha else { return }
        openWindow(id: CommitWindow.id, value: CommitWindow.Ref(path: repo.root.path, sha: sha))
    }
}

/// Message, metadata, file tree and the selected file's diff. Shared by the pane and the separate window.
struct CommitDetailContent: View {
    @Environment(\.theme) private var theme
    let detail: CommitDetail
    let files: [FileDiff]
    @Binding var selectedFile: String?
    var fileActions: [FileAction] = []
    var checks: ChecksView? = nil
    let selectParent: (String) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: theme.s6) {
                Message(detail: detail)
                Metadata(detail: detail, selectParent: selectParent)
                if let checks { checks }
                FileTree(files: files.map(\.change),
                         stats: Dictionary(files.map { ($0.path, ($0.additions, $0.deletions)) }, uniquingKeysWith: { a, _ in a }),
                         selection: $selectedFile, actions: fileActions)
                if let file = files.first(where: { $0.path == selectedFile }) {
                    DiffView(file: file).id(detail.sha + file.path)
                }
            }
            .padding([.horizontal, .bottom], theme.s6)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct Message: View {
    @Environment(\.theme) private var theme
    let detail: CommitDetail

    var body: some View {
        let lines = detail.message.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
        let subject = String(lines.first ?? "")
        let body = lines.count > 1 ? lines[1].trimmingCharacters(in: .whitespacesAndNewlines) : ""
        let split = Commit.conventionalSplit(subject)
        VStack(alignment: .leading, spacing: theme.s2) {
            (Text(split.prefix).foregroundColor(theme.textTertiary) + Text(split.rest))
                .font(theme.title)
                .textSelection(.enabled)
            if !body.isEmpty {
                Text(body).foregroundStyle(theme.textSecondary).lineSpacing(3).textSelection(.enabled)
            }
        }
    }
}

private struct Metadata: View {
    @Environment(\.theme) private var theme
    let detail: CommitDetail
    let selectParent: (String) -> Void

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: theme.s3, verticalSpacing: theme.s2) {
            GridRow {
                label("Author")
                HStack(spacing: theme.s2) {
                    Avatar(name: detail.authorName, email: detail.authorEmail, size: 18)
                    Text(detail.authorName)
                    Text(detail.authorEmail).foregroundStyle(theme.textTertiary).lineLimit(1)
                }
            }
            if detail.committerEmail != detail.authorEmail {
                GridRow {
                    label("Committer")
                    HStack(spacing: theme.s2) {
                        Text(detail.committerName).foregroundStyle(theme.textSecondary)
                        Text(detail.committerEmail).foregroundStyle(theme.textTertiary).lineLimit(1)
                    }
                }
            }
            GridRow {
                label("Date")
                // The relative form only adds information within the last week.
                if Date.now.timeIntervalSince(detail.authorDate) < 7 * 86_400 {
                    (Text(RelativeDate.short(detail.authorDate)).foregroundColor(theme.textSecondary)
                     + Text(" · " + RelativeDate.full.string(from: detail.authorDate)).foregroundColor(theme.textTertiary))
                } else {
                    Text(RelativeDate.full.string(from: detail.authorDate)).foregroundStyle(theme.textSecondary)
                }
            }
            GridRow {
                label("Commit")
                HStack(spacing: theme.s2) {
                    Text(String(detail.sha.prefix(12))).font(theme.code).foregroundStyle(theme.textSecondary).textSelection(.enabled)
                    IconButton(symbol: "doc.on.doc", label: "Copy hash") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(detail.sha, forType: .string)
                    }
                }
            }
            if !detail.parents.isEmpty {
                GridRow {
                    label(detail.parents.count > 1 ? "Parents" : "Parent")
                    HStack(spacing: theme.s3) {
                        ForEach(detail.parents, id: \.self) { p in
                            Button(String(p.prefix(7))) { selectParent(p) }
                                .buttonStyle(.plain).font(theme.code).foregroundStyle(theme.accent)
                        }
                    }
                }
            }
        }
        .font(theme.small)
    }

    private func label(_ s: String) -> some View {
        Text(s).foregroundStyle(theme.textTertiary).gridColumnAlignment(.leading).frame(minWidth: 64, alignment: .leading)
    }
}

/// A per-file action shown on hover and in the context menu (stage, unstage, discard…).
struct FileAction {
    let symbol: String
    let label: String
    var destructive = false
    /// false: context menu only, no hover icon.
    var inline = true
    let perform: (FileChange) -> Void
}

extension FileAction {
    /// History and blame of a file, at `revision` or in the working tree when nil.
    @MainActor static func inspect(_ repo: Repository, revision: String?) -> [FileAction] {
        [
            FileAction(symbol: "clock", label: "File History", inline: false) {
                repo.inspectedFile = InspectedFile(path: $0.path, revision: revision, showsBlame: false)
            },
            FileAction(symbol: "text.alignleft", label: "Blame", inline: false) {
                repo.inspectedFile = InspectedFile(path: $0.path, revision: revision, showsBlame: true)
            },
        ]
    }
}

/// Files grouped under their directory: one dense header per folder, then its files.
struct FileTree: View {
    @Environment(\.theme) private var theme
    let files: [FileChange]
    var stats: [String: (Int, Int)] = [:]
    @Binding var selection: String?
    var actions: [FileAction] = []
    var showsSummary = true

    var body: some View {
        let groups = Dictionary(grouping: files) { ($0.path as NSString).deletingLastPathComponent }
        let added = stats.values.reduce(0) { $0 + $1.0 }, removed = stats.values.reduce(0) { $0 + $1.1 }
        VStack(alignment: .leading, spacing: 0) {
            if showsSummary { summary(added: added, removed: removed) }
            ForEach(groups.keys.sorted(), id: \.self) { dir in
                if !dir.isEmpty {
                    Text(dir).font(theme.small).foregroundStyle(theme.textTertiary).lineLimit(1).truncationMode(.head)
                        .padding(.horizontal, theme.s2)
                        .frame(height: theme.treeFolderHeight)
                }
                ForEach(groups[dir]!.sorted { $0.path < $1.path }) { f in
                    FileRow(file: f, stat: stats[f.path], indented: !dir.isEmpty, selected: selection == f.path,
                            actions: actions) {
                        selection = f.path
                    }
                }
            }
        }
    }

    private func summary(added: Int, removed: Int) -> some View {
        HStack(spacing: theme.s2) {
            Text(files.count == 1 ? "1 file" : "\(files.count) files")
            Spacer(minLength: 0)
            if added + removed > 0 {
                Text("+\(added)").foregroundStyle(theme.diffAddedText)
                Text("−\(removed)").foregroundStyle(theme.diffRemovedText)
            }
        }
        .font(theme.small).foregroundStyle(theme.textTertiary)
        .padding(.horizontal, theme.s2).padding(.bottom, theme.s1)
    }
}

private struct FileRow: View {
    @Environment(\.theme) private var theme
    let file: FileChange
    let stat: (Int, Int)?
    let indented: Bool
    let selected: Bool
    let actions: [FileAction]
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        // Row-wide select button with the file actions overlaid on the right, so their clicks don't select.
        Button(action: action) {
            HStack(spacing: theme.s2) {
                Text(String(file.kind.rawValue)).font(theme.codeSmall).foregroundStyle(theme.textTertiary).frame(width: 12)
                Text((file.path as NSString).lastPathComponent)
                    .foregroundStyle(selected ? theme.textPrimary : theme.textSecondary).lineLimit(1)
                if let old = file.oldPath {
                    Text("← " + (old as NSString).lastPathComponent).foregroundStyle(theme.textTertiary).lineLimit(1)
                }
                Spacer(minLength: 0)
                if let (a, d) = stat {
                    if a > 0 { Text("+\(a)").font(theme.codeSmall).foregroundStyle(theme.diffAddedText) }
                    if d > 0 { Text("−\(d)").font(theme.codeSmall).foregroundStyle(theme.diffRemovedText) }
                }
            }
            .font(theme.small)
            .padding(.leading, indented ? theme.s5 : theme.s2)
            .padding(.trailing, theme.s2)
            .frame(height: theme.treeFileHeight)
            .background(selected ? theme.fill : hovering ? theme.hover : .clear, in: RoundedRectangle(cornerRadius: theme.radius))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .trailing) {
            if hovering && actions.contains(where: \.inline) {
                HStack(spacing: 2) {
                    ForEach(actions.filter(\.inline), id: \.label) { a in
                        InlineIconButton(symbol: a.symbol, label: a.label) { a.perform(file) }
                    }
                }
                .padding(.trailing, theme.s1)
                // Same layers as the row underneath, so the icons sit on an opaque, matching patch.
                .background(selected ? theme.fill : theme.hover)
                .background(theme.surface)
            }
        }
        .contextMenu {
            ForEach(actions, id: \.label) { a in
                Button(a.label, role: a.destructive ? .destructive : nil) { a.perform(file) }
            }
        }
        .onHover { hovering = $0 }
        .animation(theme.quick, value: selected)
    }
}

/// Small icon button for dense rows: no background until hovered.
struct InlineIconButton: View {
    @Environment(\.theme) private var theme
    let symbol: String
    let label: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: theme.iconSize - 1))
                .foregroundStyle(hovering ? theme.textPrimary : theme.textSecondary)
                .frame(width: 18, height: 18)
                .background(hovering ? theme.fill : .clear, in: RoundedRectangle(cornerRadius: theme.radiusSmall))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(label)
        .accessibilityLabel(label)
    }
}
