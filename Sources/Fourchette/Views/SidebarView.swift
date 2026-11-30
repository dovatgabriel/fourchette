import AppKit
import GitKit
import SwiftUI

/// No background of its own: sections separated by space only.
struct SidebarView: View {
    @Environment(\.theme) private var theme
    let repo: Repository

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: theme.s5) {
                VStack(spacing: 2) {
                    SidebarRow(title: "Local Changes", symbol: "circle.dotted", count: repo.status.entries.count,
                               selected: repo.sidebar == .localChanges) { repo.sidebar = .localChanges }
                    SidebarRow(title: "All Commits", symbol: "list.bullet", selected: repo.sidebar == .allCommits) {
                        repo.sidebar = .allCommits
                    }
                    if let pulls = repo.pullRequests {
                        SidebarRow(title: pulls.client.provider.requestNoun, symbol: "arrow.triangle.pull", count: repo.ci?.changeRequests.count,
                                   selected: repo.sidebar == .pullRequests) { repo.sidebar = .pullRequests }
                    }
                    if repo.issues != nil {
                        SidebarRow(title: "Issues", symbol: "smallcircle.filled.circle", selected: repo.sidebar == .issues) {
                            repo.sidebar = .issues
                        }
                    }
                }
                if let ci = repo.ci, !ci.changeRequests.isEmpty {
                    Section(title: ci.requestNoun) {
                        ForEach(ci.changeRequests) { request in
                            ChangeRequestRow(repo: repo, ci: ci, request: request)
                        }
                    }
                }
                if !repo.branches.isEmpty {
                    Section(title: "Branches") {
                        ForEach(BranchGroup.make(repo.branches.map { ($0.name, $0) }), id: \.name) { group in
                            BranchGroupView(repo: repo, group: group, depth: 0)
                        }
                    }
                }
                if !repo.remotes.isEmpty {
                    Section(title: "Remotes") {
                        ForEach(repo.remotes) { remote in
                            Folder(title: remote.name, count: remote.branches.count, depth: 0) {
                                ForEach(BranchGroup.make(remote.branches.map { (String($0.name.dropFirst(remote.name.count + 1)), $0) }), id: \.name) { group in
                                    BranchGroupView(repo: repo, group: group, depth: 1)
                                }
                            }
                        }
                    }
                }
                if !repo.tags.isEmpty {
                    Section(title: "Tags") {
                        ForEach(repo.tags.reversed()) { tag in
                            RefRow(repo: repo, title: tag.name, sha: tag.sha, depth: 0, tag: tag)
                        }
                    }
                }
                if !repo.stashes.isEmpty {
                    Section(title: "Stashes") {
                        ForEach(repo.stashes) { stash in
                            SidebarRow(title: stash.message.replacingOccurrences(of: #"^On [^:]+: "#, with: "", options: .regularExpression),
                                       trailing: RelativeDate.short(stash.date),
                                       selected: repo.sidebar == .stash(stash)) {
                                repo.sidebar = .stash(stash)
                                repo.selectedSHA = stash.sha
                            }
                            .contextMenu { MenuItems(items: RefMenus.stash(stash, repo: repo)) }
                        }
                    }
                }
            }
            .padding(.horizontal, theme.s2)
            .padding(.top, theme.s2)
            .padding(.bottom, theme.s6)
        }
        .scrollIndicators(.never)
    }
}

/// Branches grouped by `/` prefix: `feat/login` and `feat/ui` live under `feat`.
struct BranchGroup {
    let name: String
    var branch: Branch?
    var children: [BranchGroup] = []

    static func make(_ items: [(path: String, branch: Branch)]) -> [BranchGroup] {
        var groups: [String: [(String, Branch)]] = [:], order: [String] = [], leaves: [String: Branch] = [:]
        for (path, b) in items {
            if let slash = path.firstIndex(of: "/") {
                let head = String(path[..<slash])
                if groups[head] == nil { order.append(head) }
                groups[head, default: []].append((String(path[path.index(after: slash)...]), b))
            } else {
                order.append(path); leaves[path] = b
            }
        }
        return order.map { key in
            if let leaf = leaves[key], groups[key] == nil { return BranchGroup(name: key, branch: leaf) }
            return BranchGroup(name: key, branch: leaves[key], children: make(groups[key] ?? []))
        }
    }
}

private struct BranchGroupView: View {
    let repo: Repository
    let group: BranchGroup
    let depth: Int

    var body: some View {
        if group.children.isEmpty, let b = group.branch {
            RefRow(repo: repo, title: group.name, sha: b.sha, depth: depth, branch: b)
        } else {
            Folder(title: group.name, count: group.children.count, depth: depth) {
                if let b = group.branch { RefRow(repo: repo, title: group.name, sha: b.sha, depth: depth + 1, branch: b) }
                ForEach(group.children, id: \.name) { BranchGroupView(repo: repo, group: $0, depth: depth + 1) }
            }
        }
    }
}

private struct RefRow: View {
    @Environment(\.theme) private var theme
    let repo: Repository
    let title: String
    let sha: String
    let depth: Int
    var branch: Branch? = nil
    var tag: Tag? = nil

    var body: some View {
        let current = branch?.isHead == true
        let trailing = [branch.flatMap { $0.ahead > 0 ? "↑\($0.ahead)" : nil }, branch.flatMap { $0.behind > 0 ? "↓\($0.behind)" : nil }]
            .compactMap { $0 }.joined(separator: " ")
        SidebarRow(title: title, trailing: trailing.isEmpty ? nil : trailing, ci: repo.ci?.status(of: sha),
                   indent: CGFloat(depth) * 14, emphasized: current, dot: current,
                   selected: repo.sidebar == .ref(sha: sha, name: title)) {
            repo.sidebar = .ref(sha: sha, name: title)
            repo.selectedSHA = sha
        }
        .contextMenu {
            if let branch {
                MenuItems(items: RefMenus.branch(branch, repo: repo))
            } else if let tag {
                MenuItems(items: RefMenus.tag(tag, repo: repo))
            }
        }
    }
}

/// An open pull/merge request. Its head commit gets selected when it's in the local history, otherwise it opens in the browser.
private struct ChangeRequestRow: View {
    let repo: Repository
    let ci: CIMonitor
    let request: ChangeRequest

    var body: some View {
        SidebarRow(title: "\(ci.numberPrefix)\(request.number) \(request.title)", symbol: request.isDraft ? "circle.dashed" : "arrow.triangle.pull",
                   ci: ci.status(of: request.sha),
                   selected: repo.sidebar == .ref(sha: request.sha, name: request.branch)) {
            if repo.index(of: request.sha) != nil {
                repo.sidebar = .ref(sha: request.sha, name: request.branch)
                repo.selectedSHA = request.sha
            } else if let url = request.url {
                NSWorkspace.shared.open(url)
            }
        }
        .help("\(request.branch)\(repo.index(of: request.sha) == nil ? " · not fetched, opens in the browser" : "")")
        .contextMenu {
            Button("Show in \(ci.requestNoun)") {
                repo.sidebar = .pullRequests
                repo.pullRequests?.selected = request.number
            }
            if let url = request.url { Button("Open in Browser") { NSWorkspace.shared.open(url) } }
        }
    }
}

private struct Section<Content: View>: View {
    @Environment(\.theme) private var theme
    let title: String
    @ViewBuilder let content: Content
    @State private var expanded = true

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Button { withAnimation(theme.quick) { expanded.toggle() } } label: {
                HStack(spacing: theme.s1) {
                    Text(title)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.system(size: theme.iconSize - 3, weight: .semibold))
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                }
                .font(theme.small).foregroundStyle(theme.textTertiary)
                .padding(.horizontal, theme.s2).padding(.bottom, theme.s1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(title), \(expanded ? "expanded" : "collapsed")")
            if expanded { content }
        }
    }
}

private struct Folder<Content: View>: View {
    @Environment(\.theme) private var theme
    let title: String
    let count: Int
    let depth: Int
    @ViewBuilder let content: Content
    @State private var expanded = true

    var body: some View {
        SidebarRow(title: title, symbol: expanded ? "chevron.down" : "chevron.right", count: expanded ? nil : count,
                   indent: CGFloat(depth) * 14, selected: false) {
            withAnimation(theme.quick) { expanded.toggle() }
        }
        if expanded { content }
    }
}

struct SidebarRow: View {
    @Environment(\.theme) private var theme
    let title: String
    var symbol: String? = nil
    var count: Int? = nil
    var trailing: String? = nil
    var ci: CIStatus? = nil
    var indent: CGFloat = 0
    var emphasized = false
    var dot = false
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: theme.s2) {
                // Fixed icon slot so titles align whether or not a row has an icon.
                Group {
                    if dot {
                        Circle().fill(theme.accent).frame(width: 6, height: 6)
                    } else if let symbol {
                        Image(systemName: symbol).font(.system(size: theme.iconSize - 1)).foregroundStyle(theme.textTertiary)
                    }
                }
                .frame(width: 14)
                Text(title).lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(emphasized ? theme.accent : selected ? theme.textPrimary : theme.textSecondary)
                Spacer(minLength: 0)
                if let count, count > 0 { Text("\(count)").font(theme.small).foregroundStyle(theme.textTertiary) }
                if let trailing { Text(trailing).font(theme.small).foregroundStyle(theme.textTertiary) }
                if let ci { CIStatusIcon(status: ci) }
            }
            .padding(.leading, theme.s2 + indent)
            .padding(.trailing, theme.s2)
            .frame(height: theme.sidebarRowHeight)
            .background(selected ? theme.fill : hovering ? theme.hover : .clear, in: RoundedRectangle(cornerRadius: theme.radius))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(theme.quick, value: selected)
    }
}
