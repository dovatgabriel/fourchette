import GitKit
import SwiftUI

/// Unstaged and staged files with stage / unstage / discard, and the diff of the selected one.
struct LocalChangesView: View {
    @Environment(\.theme) private var theme
    @Bindable var repo: Repository
    @State private var pendingDiscard: [String]?

    var body: some View {
        let unstaged = repo.status.entries.compactMap { e in e.unstaged.map { FileChange(path: e.path, oldPath: nil, kind: $0) } }
        let staged = repo.status.entries.compactMap { e in e.staged.map { FileChange(path: e.path, oldPath: e.oldPath, kind: $0) } }
        HStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: theme.s6) {
                    if unstaged.isEmpty && staged.isEmpty {
                        Text("Working tree clean").foregroundStyle(theme.textTertiary)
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
                                ])
                    }
                    if !staged.isEmpty {
                        section("Staged", files: staged, staged: true,
                                bulk: [("Unstage All", false, { Task { await repo.unstage(staged.map(\.path)) } })],
                                actions: [
                                    FileAction(symbol: "minus", label: "Unstage") { f in
                                        // A staged rename lives under both names in the index; unstage both.
                                        Task { await repo.unstage([f.path] + (f.oldPath.map { [$0] } ?? [])) }
                                    },
                                ])
                    }
                }
                .padding(theme.s6)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minWidth: 280, maxWidth: 420)
            .background(theme.surface)

            ScrollView {
                Group {
                    if let diff = repo.changeDiff, diff.path == repo.selectedChange?.path {
                        DiffView(file: diff)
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
