import GitKit
import SwiftUI

/// A commit's detail in its own window. Loads independently of the main window's selection.
struct CommitWindow: View {
    static let id = "commit"

    struct Ref: Codable, Hashable {
        let path: String
        let sha: String
    }

    @Environment(\.theme) private var theme
    let ref: Ref
    @State private var sha: String
    @State private var detail: CommitDetail?
    @State private var files: [FileDiff] = []
    @State private var selectedFile: String?
    @State private var error: String?

    init(ref: Ref) {
        self.ref = ref
        _sha = State(initialValue: ref.sha)
    }

    var body: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: 36)  // traffic lights
            ZStack {
                if let detail {
                    CommitDetailContent(detail: detail, files: files, selectedFile: $selectedFile) { sha = $0 }
                        .id(detail.sha)
                        .transition(.opacity)
                } else if let error {
                    Text(error).foregroundStyle(theme.textSecondary).padding(theme.s6)
                }
            }
            .animation(theme.appear, value: detail?.sha)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .font(theme.body)
        .foregroundStyle(theme.textPrimary)
        .background(theme.surfaceRaised)
        .ignoresSafeArea()
        .navigationTitle(detail.map { "\(String($0.sha.prefix(7))) · \(URL(fileURLWithPath: ref.path).lastPathComponent)" } ?? "Commit")
        .task(id: sha) { await load() }
    }

    private func load() async {
        let client = GitClient(root: URL(fileURLWithPath: ref.path))
        do {
            async let d = client.detail(sha)
            async let f = client.diff(commit: sha)
            let (newDetail, newFiles) = try await (d, f)
            detail = newDetail
            files = newFiles
            selectedFile = newFiles.first?.path
        } catch {
            self.error = error.localizedDescription
        }
    }
}
