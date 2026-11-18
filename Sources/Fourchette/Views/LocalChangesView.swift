import GitKit
import SwiftUI

/// Read-only in phase 1: unstaged and staged files, and the diff of the selected one.
struct LocalChangesView: View {
    @Environment(\.theme) private var theme
    @Bindable var repo: Repository
    @AppStorage("detailWidth") private var diffWidth: Double = 480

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
                        section("Unstaged", files: unstaged, staged: false)
                    }
                    if !staged.isEmpty {
                        section("Staged", files: staged, staged: true)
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
    }

    private func section(_ title: String, files: [FileChange], staged: Bool) -> some View {
        VStack(alignment: .leading, spacing: theme.s1) {
            Text(title).font(theme.small).foregroundStyle(theme.textTertiary).padding(.horizontal, theme.s2)
            FileTree(files: files, selection: Binding(
                get: { repo.selectedChange?.staged == staged ? repo.selectedChange?.path : nil },
                set: { if let p = $0 { repo.selectedChange = (p, staged) } }))
        }
    }
}
