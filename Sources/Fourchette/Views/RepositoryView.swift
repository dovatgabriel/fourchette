import SwiftUI

/// Sidebar | history or local changes | detail.
struct RepositoryView: View {
    @Environment(\.theme) private var theme
    @Bindable var repo: Repository
    @AppStorage("sidebarVisible") private var sidebarVisible = true
    @AppStorage("detailWidth") private var detailWidth: Double = 480
    @AppStorage("detailVisible") private var detailVisible = true
    @State private var totalWidth: CGFloat = 1200

    static let sidebarWidth: CGFloat = 220
    /// Below this the sidebar steps aside so the list keeps a usable width.
    static let sidebarAutoHide: CGFloat = 900

    var body: some View {
        let showSidebar = sidebarVisible && totalWidth >= Self.sidebarAutoHide
        let available = totalWidth - (showSidebar ? Self.sidebarWidth : 0)
        // Detail never takes more than 55% of what's left, so the history stays readable.
        let detail = min(detailWidth, max(280, available * 0.55))
        HStack(spacing: 0) {
            if showSidebar {
                SidebarView(repo: repo)
                    .frame(width: Self.sidebarWidth)
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }
            Group {
                switch repo.sidebar {
                case .localChanges:
                    LocalChangesView(repo: repo)
                case .pullRequests, .issues:
                    if let forge = repo.forge {
                        HStack(spacing: 0) {
                            ForgeListView(repo: repo, model: forge)
                                .frame(minWidth: 240, maxWidth: .infinity)
                                .background(theme.surface)
                            ResizeHandle(width: $detailWidth, range: 320...900)
                            ForgeDetailView(repo: repo, model: forge)
                                .frame(width: detail)
                                .background(theme.surfaceRaised)
                        }
                        .id(repo.sidebar)
                    }
                case .pipelines:
                    if let pipelines = repo.pipelines {
                        HStack(spacing: 0) {
                            PipelineListView(repo: repo, model: pipelines)
                                .frame(minWidth: 240, maxWidth: .infinity)
                                .background(theme.surface)
                            ResizeHandle(width: $detailWidth, range: 320...900)
                            PipelineDetailView(model: pipelines)
                                .frame(width: detail)
                                .background(theme.surfaceRaised)
                        }
                    }
                default:
                    HStack(spacing: 0) {
                        HistoryView(repo: repo)
                            .frame(minWidth: 240, maxWidth: .infinity)
                            .background(theme.surface)
                        if detailVisible {
                            ResizeHandle(width: $detailWidth, range: 320...900)
                            Group {
                                if repo.detailShowsReview {
                                    ReviewPanel(repo: repo) { withAnimation(theme.appear) { detailVisible = false; repo.detailShowsReview = false } }
                                } else {
                                    CommitDetailView(repo: repo) { withAnimation(theme.appear) { detailVisible = false } }
                                }
                            }
                                .frame(width: detail)
                                .background(theme.surfaceRaised)
                                .transition(.move(edge: .trailing).combined(with: .opacity))
                        }
                    }
                }
            }
            .clipShape(UnevenRoundedRectangle(topLeadingRadius: theme.radius))
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { totalWidth = $0 }
        .animation(theme.appear, value: detailVisible)
        .sheet(item: $repo.prompt) { PromptSheet(prompt: $0) }
        .sheet(item: $repo.inspectedFile) { FileInspectorView(repo: repo, file: $0) }
        .confirmationDialog(repo.confirmation?.title ?? "", isPresented: Binding(
            get: { repo.confirmation != nil }, set: { if !$0 { repo.confirmation = nil } }), presenting: repo.confirmation
        ) { c in
            Button(c.confirm, role: .destructive) { Task { await c.run() } }
            Button("Cancel", role: .cancel) {}
        } message: { Text($0.message) }
        .background {
            Button("Toggle Sidebar") { withAnimation(theme.appear) { sidebarVisible.toggle() } }
                .keyboardShortcut("s", modifiers: [.command, .control])
                .hidden()
        }
    }
}

/// Invisible drag strip between two panes. Shows a resize cursor, draws nothing.
struct ResizeHandle: View {
    @Binding var width: Double
    let range: ClosedRange<Double>
    @State private var start: Double?

    var body: some View {
        Color.clear
            .frame(width: 6)
            .contentShape(Rectangle())
            .onHover { inside in if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { g in
                    let s = start ?? width
                    start = s
                    width = min(max(s - g.translation.width, range.lowerBound), range.upperBound)
                }
                .onEnded { _ in start = nil })
            .padding(.horizontal, -3)
            .zIndex(1)
    }
}
