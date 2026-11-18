import SwiftUI

struct WelcomeView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: theme.s6) {
            VStack(alignment: .leading, spacing: theme.s2) {
                Text("Fourchette").font(theme.title)
                Text("Open a repository, or drop its folder here.").foregroundStyle(theme.textSecondary)
            }
            TextButton(title: "Open Repository…", shortcut: "⌘O") { model.showOpenPanel() }

            if !model.recents.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Recent").font(theme.small).foregroundStyle(theme.textTertiary)
                        .padding(.horizontal, theme.s2).padding(.bottom, theme.s1)
                    ForEach(model.recents, id: \.self) { url in
                        RecentRow(url: url)
                    }
                }
            }
        }
        .frame(width: 420, alignment: .leading)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.surface, in: UnevenRoundedRectangle(topLeadingRadius: theme.radius, topTrailingRadius: theme.radius))
    }
}

private struct RecentRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let url: URL
    @State private var hovering = false

    var body: some View {
        HStack(spacing: theme.s3) {
            Text(url.lastPathComponent).foregroundStyle(theme.textPrimary)
            Text(url.deletingLastPathComponent().path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                .foregroundStyle(theme.textTertiary).lineLimit(1).truncationMode(.head)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, theme.s2)
        .frame(height: theme.sidebarRowHeight)
        .background(hovering ? theme.hover : .clear, in: RoundedRectangle(cornerRadius: theme.radius))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { Task { await model.open(url) } }
        .contextMenu { Button("Remove from Recents") { model.forgetRecent(url) } }
        .accessibilityAddTraits(.isButton)
    }
}

/// Text-only action: no background until hovered.
struct TextButton: View {
    @Environment(\.theme) private var theme
    let title: String
    var shortcut: String? = nil
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: theme.s2) {
                Text(title).foregroundStyle(theme.accent)
                if let shortcut { Text(shortcut).font(theme.small).foregroundStyle(theme.textTertiary) }
            }
            .padding(.horizontal, theme.s2)
            .frame(height: 28)
            .background(hovering ? theme.hover : .clear, in: RoundedRectangle(cornerRadius: theme.radius))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}
