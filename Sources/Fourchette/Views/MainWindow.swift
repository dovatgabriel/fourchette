import GitKit
import SwiftUI

/// Tab bar + the selected repository, or the welcome screen.
struct MainWindow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @State private var dropTargeted = false

    var body: some View {
        VStack(spacing: 0) {
            TopBar()
            if let repo = model.current {
                RepositoryView(repo: repo).id(repo.id)
            } else {
                WelcomeView()
            }
        }
        .font(theme.body)
        .foregroundStyle(theme.textPrimary)
        .background(theme.bg)
        .ignoresSafeArea()
        .dropDestination(for: URL.self) { urls, _ in
            Task { for url in urls { await model.open(url) } }
            return !urls.isEmpty
        } isTargeted: { dropTargeted = $0 }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: theme.radius)
                    .strokeBorder(theme.accent, lineWidth: 2)
                    .padding(theme.s1)
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .bottom) {
            if let error = model.error ?? model.current?.error {
                ErrorBanner(message: error) {
                    model.error = nil
                    model.current?.error = nil
                }
            }
        }
    }
}

/// Window controls area, repository tabs, current branch and the three network actions.
private struct TopBar: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @AppStorage("detailVisible") private var detailVisible = true

    var body: some View {
        HStack(spacing: theme.s4) {
            HStack(spacing: theme.s1) {
                ForEach(model.tabs) { repo in
                    TabButton(repo: repo, selected: repo.id == model.selectedTab)
                }
                IconButton(symbol: "plus", label: "Open Repository") { model.showOpenPanel() }
            }
            Spacer(minLength: 0)
            if let update = model.update {
                Button { model.installUpdate() } label: {
                    Label("Update \(update.version)", systemImage: "arrow.down.circle.fill")
                        .font(theme.small).foregroundStyle(theme.accent)
                        .padding(.horizontal, theme.s2).frame(height: 24)
                        .background(theme.accentTint, in: Capsule())
                }
                .buttonStyle(.plain)
                .help(
                    model.brew == nil
                        ? "Fourchette \(update.version) is out: download the DMG, then drag the app into Applications"
                        : "Fourchette \(update.version) is out: run brew upgrade in Terminal, then reopen the app")
            }
            if let repo = model.current {
                BranchIndicator(status: repo.status)
                IconButton(symbol: "sidebar.right", label: detailVisible ? "Hide Commit Detail (⌘B)" : "Show Commit Detail (⌘B)") {
                    detailVisible.toggle()
                }
                HStack(spacing: theme.s1) {
                    if let syncing = repo.syncing {
                        ProgressView().controlSize(.small).help("\(syncing)…")
                    }
                    IconButton(symbol: "arrow.clockwise", label: "Fetch") { Task { await repo.fetch() } }
                    IconButton(symbol: "arrow.down.to.line", label: "Pull") { Task { await repo.pull() } }
                    IconButton(symbol: "arrow.up.to.line", label: "Push") { Task { await repo.push() } }
                }
                .disabled(repo.syncing != nil)
            }
        }
        .padding(.leading, 80)  // traffic lights
        .padding(.trailing, theme.s3)
        .frame(height: 44)
        .background(WindowDragArea())
    }
}

private struct TabButton: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let repo: Repository
    let selected: Bool
    @State private var hovering = false

    var body: some View {
        HStack(spacing: theme.s2) {
            Text(repo.name)
                .foregroundStyle(selected ? theme.textPrimary : theme.textTertiary)
            if hovering || selected {
                Button { model.close(repo.id) } label: {
                    Image(systemName: "xmark").font(.system(size: 8, weight: .regular))
                        .foregroundStyle(theme.textTertiary)
                }
                .buttonStyle(.plain)
                .help("Close \(repo.name) (⌘W)")
                .accessibilityLabel("Close \(repo.name)")
            }
        }
        .padding(.horizontal, theme.s3)
        .frame(height: 28)
        .background(selected ? theme.fill : hovering ? theme.hover : .clear, in: RoundedRectangle(cornerRadius: theme.radius))
        .contentShape(Rectangle())
        .onTapGesture { model.selectedTab = repo.id }
        .onHover { hovering = $0 }
        .animation(theme.quick, value: hovering)
        .help(repo.root.path)
    }
}

private struct BranchIndicator: View {
    @Environment(\.theme) private var theme
    let status: WorkingTreeStatus

    var body: some View {
        HStack(spacing: theme.s2) {
            Image(systemName: "arrow.triangle.branch").font(.system(size: theme.iconSize))
                .foregroundStyle(theme.textSecondary)
            // Detached HEAD shows the short hash.
            Text(status.branch ?? status.headSHA.map { String($0.prefix(7)) } ?? "No commits").foregroundStyle(theme.accent)
            if status.ahead > 0 { Text("↑\(status.ahead)").font(theme.small).foregroundStyle(theme.textTertiary) }
            if status.behind > 0 { Text("↓\(status.behind)").font(theme.small).foregroundStyle(theme.textTertiary) }
        }
        .padding(.horizontal, theme.s2)
    }
}

struct IconButton: View {
    @Environment(\.theme) private var theme
    @Environment(\.isEnabled) private var enabled
    let symbol: String
    let label: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: theme.iconSize + 1, weight: .regular))
                .foregroundStyle(enabled ? theme.textSecondary : theme.textTertiary.opacity(0.5))
                .frame(width: 30, height: 28)
                .background(hovering && enabled ? theme.hover : .clear, in: RoundedRectangle(cornerRadius: theme.radius))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(label)
        .accessibilityLabel(label)
    }
}

private struct ErrorBanner: View {
    @Environment(\.theme) private var theme
    let message: String
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: theme.s3) {
            Text(message).foregroundStyle(theme.textPrimary).textSelection(.enabled)
            Spacer(minLength: 0)
            Button("Dismiss", action: dismiss).buttonStyle(.plain).foregroundStyle(theme.textSecondary)
        }
        .padding(theme.s3)
        .background(theme.surfaceRaised, in: RoundedRectangle(cornerRadius: theme.radius))
        .overlay(alignment: .leading) {
            RoundedRectangle(cornerRadius: 1).fill(theme.diffRemovedText).frame(width: 2).padding(.vertical, theme.s2)
        }
        .padding(theme.s4)
        .frame(maxWidth: 640)
    }
}

/// Drags the window from the top bar only, since the title bar is hidden. Not the whole background:
/// that turns every drag over text into a window move, so nothing can be selected.
private struct WindowDragArea: NSViewRepresentable {
    final class DragView: NSView {
        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 { window?.performZoom(nil) } else { window?.performDrag(with: event) }
        }
    }

    func makeNSView(context: Context) -> NSView { DragView() }
    func updateNSView(_ nsView: NSView, context: Context) {}
}
