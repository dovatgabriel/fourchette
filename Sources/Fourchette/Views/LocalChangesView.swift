import GitKit
import SwiftUI

/// Conflicted, unstaged and staged files with their actions, the commit box, and the diff of the selected file.
struct LocalChangesView: View {
    @Environment(\.theme) private var theme
    @Bindable var repo: Repository
    @State private var pendingDiscard: [String]?

    var body: some View {
        let entries = repo.status.entries
        let conflicts = entries.filter { $0.staged == .unmerged }.map { FileChange(path: $0.path, oldPath: nil, kind: .unmerged) }
        let resolved = entries.filter { $0.staged != .unmerged }
        let unstaged = resolved.compactMap { e in e.unstaged.map { FileChange(path: e.path, oldPath: nil, kind: $0) } }
        let staged = resolved.compactMap { e in e.staged.map { FileChange(path: e.path, oldPath: e.oldPath, kind: $0) } }
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                if let operation = repo.operation {
                    OperationBanner(repo: repo, operation: operation, conflicts: conflicts.count)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: theme.s6) {
                        if entries.isEmpty {
                            Text("Working tree clean").foregroundStyle(theme.textTertiary)
                        }
                        if !conflicts.isEmpty {
                            section("Conflicts", files: conflicts, staged: false,
                                    bulk: [],
                                    actions: [
                                        FileAction(symbol: "checkmark", label: "Mark Resolved") { f in Task { await repo.stage([f.path]) } },
                                    ])
                        }
                        if !unstaged.isEmpty {
                            section("Unstaged", files: unstaged, staged: false,
                                    bulk: [("Discard All", true, { pendingDiscard = unstaged.map(\.path) }),
                                           ("Stage All", false, { Task { await repo.stage(unstaged.map(\.path)) } })],
                                    actions: [
                                        FileAction(symbol: "arrow.uturn.backward", label: "Discard Changes", destructive: true) {
                                            pendingDiscard = [$0.path]
                                        },
                                        FileAction(symbol: "plus", label: "Stage") { f in Task { await repo.stage([f.path]) } },
                                    ] + FileAction.inspect(repo, revision: nil))
                        }
                        if !staged.isEmpty {
                            section("Staged", files: staged, staged: true,
                                    bulk: [("Unstage All", false, { Task { await repo.unstage(staged.map(\.path)) } })],
                                    actions: [
                                        FileAction(symbol: "minus", label: "Unstage") { f in
                                            // A staged rename lives under both names in the index; unstage both.
                                            Task { await repo.unstage([f.path] + (f.oldPath.map { [$0] } ?? [])) }
                                        },
                                    ] + FileAction.inspect(repo, revision: nil))
                        }
                    }
                    .padding(theme.s6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                CommitBox(repo: repo, hasStaged: !staged.isEmpty, hasChanges: !entries.isEmpty)
            }
            .frame(minWidth: 280, maxWidth: 420)
            .background(theme.surface)

            ScrollView {
                Group {
                    if let diff = repo.changeDiff, let selected = repo.selectedChange, diff.path == selected.path {
                        DiffView(file: diff, hunkAction: hunkAction(for: diff, staged: selected.staged))
                    } else {
                        Text("Select a file").foregroundStyle(theme.textTertiary)
                    }
                }
                .padding(theme.s6)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: .infinity)
            .background(theme.surfaceRaised)
        }
        .confirmationDialog(discardTitle, isPresented: Binding(get: { pendingDiscard != nil }, set: { if !$0 { pendingDiscard = nil } })) {
            Button("Discard", role: .destructive) {
                if let paths = pendingDiscard { Task { await repo.discard(paths) } }
                pendingDiscard = nil
            }
            Button("Cancel", role: .cancel) { pendingDiscard = nil }
        } message: {
            Text("Unstaged changes are lost and untracked files are deleted. This can't be undone.")
        }
    }

    /// Hunk and line staging only for plain modifications: new, deleted and renamed files need headers a hunk patch lacks.
    private func hunkAction(for diff: FileDiff, staged: Bool) -> HunkAction? {
        guard diff.change.kind == .modified, !diff.isBinary else { return nil }
        return HunkAction(verb: staged ? "Unstage" : "Stage") { hunk, lines in
            Task { await repo.apply(diff, hunk: hunk, lines: lines, unstage: staged) }
        }
    }

    private var discardTitle: String {
        guard let paths = pendingDiscard else { return "" }
        return paths.count == 1 ? "Discard changes to \((paths[0] as NSString).lastPathComponent)?" : "Discard changes to \(paths.count) files?"
    }

    private func section(_ title: String, files: [FileChange], staged: Bool,
                         bulk: [(String, Bool, () -> Void)], actions: [FileAction]) -> some View {
        VStack(alignment: .leading, spacing: theme.s1) {
            HStack(spacing: theme.s3) {
                Text("\(title) · \(files.count)")
                Spacer(minLength: 0)
                ForEach(bulk, id: \.0) { label, destructive, run in
                    Button(label, action: run).buttonStyle(.plain)
                        .foregroundStyle(destructive ? theme.diffRemovedText : theme.accent)
                }
            }
            .font(theme.small).foregroundStyle(theme.textTertiary)
            .padding(.horizontal, theme.s2)
            FileTree(files: files, selection: Binding(
                get: { repo.selectedChange?.staged == staged ? repo.selectedChange?.path : nil },
                set: { if let p = $0 { repo.selectedChange = (p, staged) } }),
                actions: actions, showsSummary: false)
        }
    }
}

/// A merge, rebase, cherry-pick or revert waiting on the user: what's left, and the way forward or back.
private struct OperationBanner: View {
    @Environment(\.theme) private var theme
    let repo: Repository
    let operation: PendingOperation
    let conflicts: Int

    var body: some View {
        HStack(spacing: theme.s3) {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(operation.title) in progress").foregroundStyle(theme.textPrimary)
                Text(conflicts == 0 ? "All conflicts resolved" : conflicts == 1 ? "1 conflict left" : "\(conflicts) conflicts left")
                    .font(theme.small).foregroundStyle(theme.textTertiary)
            }
            Spacer(minLength: 0)
            Button("Abort") { repo.confirmAbortOperation() }.buttonStyle(.plain).foregroundStyle(theme.diffRemovedText)
            Button("Continue") { Task { await repo.continueOperation() } }.buttonStyle(.plain)
                .foregroundStyle(conflicts == 0 ? theme.accent : theme.textTertiary)
                .disabled(conflicts > 0)
        }
        .padding(theme.s4)
        .background(theme.accentTint)
    }
}

/// Message, amend and commit, plus stashing the whole working tree.
private struct CommitBox: View {
    @Environment(\.theme) private var theme
    @Bindable var repo: Repository
    let hasStaged: Bool
    let hasChanges: Bool

    static let messageHeight: CGFloat = 72

    var body: some View {
        let hasMessage = !repo.commitMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        VStack(alignment: .leading, spacing: theme.s2) {
            TextEditor(text: $repo.commitMessage)
                .font(theme.body)
                .scrollContentBackground(.hidden)
                .frame(height: Self.messageHeight)
                .padding(theme.s1)
                .background(theme.hover, in: RoundedRectangle(cornerRadius: theme.radius))
                .overlay(alignment: .topLeading) {
                    if repo.commitMessage.isEmpty {
                        Text("Commit message").foregroundStyle(theme.textTertiary)
                            .padding(.horizontal, theme.s2).padding(.vertical, theme.s1)
                            .allowsHitTesting(false)
                    }
                }
                .accessibilityLabel("Commit message")
            HStack(spacing: theme.s3) {
                Toggle("Amend", isOn: $repo.amend).toggleStyle(.checkbox).foregroundStyle(theme.textSecondary)
                Spacer(minLength: 0)
                Button("Stash…") { repo.promptStash() }.buttonStyle(.plain)
                    .foregroundStyle(hasChanges ? theme.accent : theme.textTertiary)
                    .disabled(!hasChanges)
                Button(repo.amend ? "Amend Commit" : "Commit") { Task { await repo.commit() } }
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(!hasMessage || !(hasStaged || repo.amend))
                    .help("⌘↩")
            }
            .font(theme.small)
        }
        .padding(theme.s4)
    }
}
