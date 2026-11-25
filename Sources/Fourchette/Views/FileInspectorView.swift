import GitKit
import SwiftUI

/// History (following renames) or blame of one file. Picking a commit selects it in the history.
struct FileInspectorView: View {
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    let repo: Repository
    @State var file: InspectedFile
    @State private var history: [Commit]?
    @State private var blame: [BlameLine]?
    @State private var failure: String?

    static let size = CGSize(width: 860, height: 580)

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: theme.s4) {
                Text(file.path).font(theme.code).foregroundStyle(theme.textSecondary)
                    .lineLimit(1).truncationMode(.head).textSelection(.enabled)
                Text(file.revision.map { "at " + String($0.prefix(7)) } ?? "working tree")
                    .font(theme.small).foregroundStyle(theme.textTertiary)
                Spacer(minLength: 0)
                Picker("View", selection: $file.showsBlame) {
                    Text("History").tag(false)
                    Text("Blame").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(theme.s4)

            ScrollView([.vertical, .horizontal]) {
                Group {
                    if let failure {
                        Text(failure).foregroundStyle(theme.textTertiary).padding(theme.s4)
                    } else if file.showsBlame, let blame {
                        BlameList(lines: blame, path: file.path, select: select)
                    } else if !file.showsBlame, let history {
                        HistoryList(commits: history, select: select)
                    } else {
                        ProgressView().controlSize(.small).padding(theme.s6)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(theme.surface)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .background(theme.surfaceRaised)
        .task(id: file.showsBlame) { await load() }
    }

    private func load() async {
        failure = nil
        do {
            if file.showsBlame, blame == nil {
                blame = try await repo.client.blame(file.path, at: file.revision)
            } else if !file.showsBlame, history == nil {
                history = try await repo.client.fileHistory(file.path)
            }
        } catch {
            failure = error.localizedDescription
        }
    }

    private func select(_ sha: String) {
        repo.query = ""
        repo.sidebar = .allCommits
        repo.selectedSHA = sha
        dismiss()
    }
}

private struct HistoryList: View {
    @Environment(\.theme) private var theme
    let commits: [Commit]
    let select: (String) -> Void

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(commits) { c in
                Button { select(c.sha) } label: {
                    HStack(spacing: theme.s3) {
                        Text(c.subject).foregroundStyle(theme.textPrimary).lineLimit(1)
                        Spacer(minLength: theme.s4)
                        Text(c.authorName).foregroundStyle(theme.textSecondary).lineLimit(1)
                        Text(RelativeDate.short(c.authorDate)).foregroundStyle(theme.textTertiary).frame(width: 88, alignment: .leading)
                        Text(c.shortSHA).font(theme.code).foregroundStyle(theme.textTertiary)
                    }
                    .padding(.horizontal, theme.s4)
                    .frame(width: FileInspectorView.size.width, height: theme.rowHeight)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, theme.s2)
    }
}

private struct BlameList: View {
    @Environment(\.theme) private var theme
    let lines: [BlameLine]
    let path: String
    let select: (String) -> Void

    static let gutterWidth: CGFloat = 260

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(Array(lines.enumerated()), id: \.offset) { i, line in
                // Commit info only on the first line of each run from the same commit.
                let startsRun = i == 0 || lines[i - 1].sha != line.sha
                HStack(spacing: 0) {
                    Group {
                        if startsRun { gutter(line) } else { Color.clear }
                    }
                    .frame(width: Self.gutterWidth, alignment: .leading)
                    Text("\(line.line)").foregroundStyle(theme.lineNumber).frame(width: 44, alignment: .trailing)
                        .padding(.trailing, theme.s3)
                    Highlighter.text(line.text, path: path, theme: theme).fixedSize()
                }
                .font(theme.code)
                .frame(height: theme.codeLineHeight)
                .overlay(alignment: .top) {
                    if startsRun && i > 0 { Rectangle().fill(theme.fill).frame(height: 1) }
                }
            }
        }
        .padding(theme.s2)
    }

    private func gutter(_ line: BlameLine) -> some View {
        HStack(spacing: theme.s2) {
            if line.isCommitted {
                Button(String(line.sha.prefix(7))) { select(line.sha) }.buttonStyle(.plain).foregroundStyle(theme.accent)
                Text(line.author).foregroundStyle(theme.textSecondary).lineLimit(1)
                Text(RelativeDate.short(line.date)).foregroundStyle(theme.textTertiary).lineLimit(1)
            } else {
                Text("Not committed yet").foregroundStyle(theme.textTertiary)
            }
        }
        .font(theme.small)
        .padding(.horizontal, theme.s2)
    }
}
