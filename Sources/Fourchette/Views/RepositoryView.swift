import SwiftUI

/// Sidebar | history or local changes | detail.
struct RepositoryView: View {
    @Environment(\.theme) private var theme
    @Bindable var repo: Repository
    @AppStorage("sidebarVisible") private var sidebarVisible = true
    @AppStorage("detailWidth") private var detailWidth: Double = 480

    var body: some View {
        HStack(spacing: 0) {
            if sidebarVisible {
                SidebarView(repo: repo)
                    .frame(width: 220)
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }
            Group {
                switch repo.sidebar {
                case .localChanges:
                    LocalChangesView(repo: repo)
                default:
                    HStack(spacing: 0) {
                        HistoryView(repo: repo)
                            .frame(minWidth: 360, maxWidth: .infinity)
                            .background(theme.surface)
                        ResizeHandle(width: $detailWidth, range: 320...900)
                        CommitDetailView(repo: repo)
                            .frame(width: detailWidth)
                            .background(theme.surfaceRaised)
                    }
                }
            }
            .clipShape(UnevenRoundedRectangle(topLeadingRadius: theme.radius))
        }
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
