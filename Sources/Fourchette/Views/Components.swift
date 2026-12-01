import GitKit
import SwiftUI

@MainActor
enum RelativeDate {
    private static let relative: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.locale = Locale(identifier: "en_US")
        f.unitsStyle = .short
        return f
    }()
    private static let day: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US")
        f.setLocalizedDateFormatFromTemplate("MMM d")
        return f
    }()
    private static let dayYear: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US")
        f.setLocalizedDateFormatFromTemplate("MMM d yyyy")
        return f
    }()
    static let full: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US")
        f.dateStyle = .medium
        f.timeStyle = .short
        return f
    }()

    /// "4 min ago" within a week, then "Nov 10", then "Nov 10 2023".
    static func short(_ date: Date, now: Date = .now) -> String {
        let age = now.timeIntervalSince(date)
        if age < 60 { return "just now" }
        if age < 7 * 86_400 { return relative.localizedString(for: date, relativeTo: now) }
        let sameYear = Calendar.current.isDate(date, equalTo: now, toGranularity: .year)
        return (sameYear ? day : dayYear).string(from: date)
    }
}

struct Avatar: View {
    @Environment(\.theme) private var theme
    let name: String
    let email: String
    var size: CGFloat? = nil

    var body: some View {
        let s = size ?? theme.avatarSize
        Text(initials)
            .font(.custom(theme.uiFamily, size: s * 0.5))
            .foregroundStyle(theme.textPrimary)
            .frame(width: s, height: s)
            .background(theme.avatars[stableHash % theme.avatars.count], in: Circle())
            .accessibilityHidden(true)
    }

    private var initials: String {
        let parts = name.split(separator: " ").prefix(2)
        return parts.compactMap(\.first).map(String.init).joined().uppercased()
    }

    /// Stable across launches, unlike `hashValue`.
    private var stableHash: Int { email.lowercased().unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0x7FFF_FFFF } }
}

struct Badge: View {
    @Environment(\.theme) private var theme
    let decoration: Decoration

    var body: some View {
        HStack(spacing: 3) {
            if decoration.kind == .tag {
                Image(systemName: "tag").font(.system(size: 8))
            }
            Text(decoration.name).lineLimit(1)
        }
        .font(theme.small)
        .foregroundStyle(foreground)
        .padding(.horizontal, 6)
        .frame(height: theme.badgeHeight)
        .background(background, in: Capsule())
        .fixedSize()
    }

    private var foreground: Color {
        switch decoration.kind {
        case .head: theme.accent
        case .remote: theme.textTertiary
        case .local, .tag: theme.textSecondary
        }
    }

    private var background: Color {
        switch decoration.kind {
        case .head: theme.accentTint
        case .remote: .clear
        case .local, .tag: theme.fill
        }
    }
}

/// Draws one row of the commit graph from its GraphRow.
struct GraphCell: View {
    @Environment(\.theme) private var theme
    let row: GraphRow
    let isMerge: Bool

    var body: some View {
        let theme = theme, row = row, isMerge = isMerge  // Canvas renders off the main actor
        Canvas { ctx, size in
            let h = size.height, mid = h / 2
            func x(_ lane: Int) -> CGFloat { theme.laneSpacing * CGFloat(lane) + theme.laneSpacing }
            func segment(_ e: GraphRow.Edge, from y0: CGFloat, to y1: CGFloat) {
                var p = Path()
                p.move(to: CGPoint(x: x(e.from), y: y0))
                if e.from == e.to {
                    p.addLine(to: CGPoint(x: x(e.to), y: y1))
                } else {
                    p.addCurve(to: CGPoint(x: x(e.to), y: y1),
                               control1: CGPoint(x: x(e.from), y: y1), control2: CGPoint(x: x(e.to), y: y0))
                }
                ctx.stroke(p, with: .color(theme.lane(e.color)), style: StrokeStyle(lineWidth: theme.lineWidth, lineCap: .round))
            }
            for e in row.top { segment(e, from: 0, to: mid) }
            for e in row.bottom { segment(e, from: mid, to: h) }

            let r = theme.nodeRadius
            let node = Path(ellipseIn: CGRect(x: x(row.lane) - r, y: mid - r, width: r * 2, height: r * 2))
            if isMerge {
                ctx.fill(node, with: .color(theme.surface))
                ctx.stroke(node, with: .color(theme.lane(row.color)), lineWidth: theme.lineWidth)
            } else {
                ctx.fill(node, with: .color(theme.lane(row.color)))
            }
        }
        .accessibilityHidden(true)
    }
}

/// A text button that shows a spinner in place of its title while its action runs, keeping its width.
struct LoadingButton: View {
    let title: String
    let loading: Bool
    var prominent = false
    var tint: Color? = nil
    let action: @MainActor () async -> Void

    var body: some View {
        let button = Button { Task { await action() } } label: {
            Text(title).opacity(loading ? 0 : 1)
                .overlay { if loading { ProgressView().controlSize(.mini) } }
        }
        .controlSize(.small)
        .tint(tint)
        Group {
            if prominent { button.buttonStyle(.borderedProminent) } else { button }
        }
        .accessibilityValue(loading ? "In progress" : "")
    }
}

/// Tab title with an icon and an optional count, underlined in the accent color when selected.
struct UnderlineTab: View {
    @Environment(\.theme) private var theme
    let title: String
    let count: Int?
    let symbol: String
    let on: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: theme.s1) {
                Image(systemName: symbol).font(.system(size: theme.iconSize))
                Text(title)
                if let count {
                    Text("\(count)").font(theme.small).padding(.horizontal, 6).frame(height: theme.badgeHeight)
                        .background(theme.fill, in: Capsule())
                }
            }
            .foregroundStyle(on ? theme.textPrimary : theme.textTertiary)
            .padding(.bottom, theme.s2)
            .overlay(alignment: .bottom) { Rectangle().fill(on ? theme.accent : .clear).frame(height: 2) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// A list filter: icon and title on a soft lift when on.
struct FilterPill: View {
    @Environment(\.theme) private var theme
    let title: String
    let symbol: String
    let on: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(theme.small)
                .foregroundStyle(on ? theme.textPrimary : theme.textTertiary)
                .padding(.horizontal, theme.s2).frame(height: 24)
                .background(on ? theme.selection : hovering ? theme.hover : .clear, in: RoundedRectangle(cornerRadius: theme.radius))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}
