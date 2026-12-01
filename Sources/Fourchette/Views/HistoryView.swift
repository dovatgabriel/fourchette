import AppKit
import GitKit
import SwiftUI

/// Filter field + commit table. While a query is active the table shows search results without the graph.
struct HistoryView: View {
    @Environment(\.theme) private var theme
    @Bindable var repo: Repository
    @FocusState private var filterFocused: Bool
    @State private var width: CGFloat = 800

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: theme.s3) {
                HStack(spacing: theme.s2) {
                    Image(systemName: "magnifyingglass").font(.system(size: theme.iconSize)).foregroundStyle(theme.textTertiary)
                    TextField("Message, author or hash", text: $repo.query)
                        .textFieldStyle(.plain)
                        .focused($filterFocused)
                        .onExitCommand { repo.query = ""; filterFocused = false }
                        .accessibilityLabel("Filter commits")
                    if repo.query.isEmpty {
                        Text("⌘F").font(theme.small).foregroundStyle(theme.textTertiary)
                    } else {
                        Button { repo.query = "" } label: {
                            Image(systemName: "xmark.circle.fill").font(.system(size: theme.iconSize)).foregroundStyle(theme.textTertiary)
                        }
                        .buttonStyle(.plain)
                        .help("Clear filter")
                        .accessibilityLabel("Clear filter")
                    }
                }
                .padding(.horizontal, theme.s2)
                .frame(maxWidth: 360, minHeight: 28)
                .background(theme.hover, in: RoundedRectangle(cornerRadius: theme.radius))
                Spacer(minLength: 0)
                Text(countLabel).font(theme.small).foregroundStyle(theme.textTertiary)
                ReviewButton(repo: repo)
            }
            .padding(.horizontal, theme.s4)
            .frame(height: 48)
            .background {
                Button("Find") { filterFocused = true }.keyboardShortcut("f").hidden()
            }

            CommitTable(repo: repo, theme: theme, columns: .init(width: width))
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }

    private var countLabel: String {
        if let r = repo.searchResults { return r.count == 1 ? "1 match" : "\(r.count) matches" }
        let n = repo.commits.count.formatted()
        return repo.isLoadingHistory ? "\(n) commits…" : "\(n) commits"
    }
}

/// NSTableView for virtualization at 50k+ rows; each cell hosts a reused SwiftUI row.
struct CommitTable: NSViewRepresentable {
    let repo: Repository
    let theme: Theme
    let columns: CommitRow.Columns

    func makeCoordinator() -> Coordinator { Coordinator(repo: repo) }

    func makeNSView(context: Context) -> NSScrollView {
        let table = NSTableView()
        table.headerView = nil
        table.backgroundColor = .clear
        table.selectionHighlightStyle = .none  // rows draw their own selection
        table.intercellSpacing = .zero
        table.rowHeight = theme.rowHeight
        table.usesAutomaticRowHeights = false
        table.style = .plain
        table.allowsEmptySelection = true
        table.addTableColumn(NSTableColumn(identifier: .init("commit")))
        table.dataSource = context.coordinator
        table.delegate = context.coordinator
        table.target = context.coordinator
        table.action = #selector(Coordinator.rowClicked)
        table.setAccessibilityLabel("Commits")
        table.menu = NSMenu()
        table.menu?.delegate = context.coordinator

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: 16, right: 0)
        context.coordinator.table = table
        // Keyboard goes to the list, not the filter field SwiftUI would otherwise focus first.
        DispatchQueue.main.async { table.window?.makeFirstResponder(table) }
        return scroll
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        coordinator.stopMonitoring()
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let c = context.coordinator
        let columnsChanged = c.columns != columns
        c.theme = theme
        c.columns = columns
        c.sync()
        if columnsChanged { c.refreshVisibleRows() }
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
        let repo: Repository
        var theme = Theme()
        var columns = CommitRow.Columns(width: 800)
        weak var table: NSTableView?
        private var shownGeneration = -1
        private var shownCount = 0
        private var shownSearch: [Commit]?
        private var shownRowHeight: CGFloat = 0
        private var syncingSelection = false
        private var shownSelection: String?
        private var keyMonitor: Any?

        init(repo: Repository) {
            self.repo = repo
            super.init()
            observe()
            observeCI()
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self else { return event }
                // Local monitors run on the main thread; NSEvent just isn't marked Sendable.
                nonisolated(unsafe) let e = event
                return MainActor.assumeIsolated { self.handleArrow(e) } ? nil : event
            }
        }

        func stopMonitoring() {
            if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
            keyMonitor = nil
        }

        /// ↑/↓ change the selected commit even when focus is in the detail pane; text fields keep their arrows.
        private func handleArrow(_ event: NSEvent) -> Bool {
            // An open review keeps its arrows for scrolling; moving the selection would replace it with a commit.
            guard !repo.detailShowsReview, let table, let window = table.window, event.window === window,
                  event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
                  !(window.firstResponder is NSTextView), !items.isEmpty else { return false }
            let delta: Int
            switch event.keyCode {
            case 125: delta = 1    // down
            case 126: delta = -1   // up
            default: return false
            }
            let current = table.selectedRow
            let next = current < 0 ? 0 : min(max(current + delta, 0), items.count - 1)
            guard next != current else { return true }
            repo.selectedSHA = items[next].sha
            return true
        }

        /// Re-sync whenever the repository's history, search or selection changes.
        private func observe() {
            withObservationTracking {
                _ = repo.commits.count; _ = repo.historyGeneration; _ = repo.searchResults; _ = repo.selectedSHA
                _ = repo.remoteNames
            } onChange: { [weak self] in
                Task { @MainActor in self?.sync(); self?.observe() }
            }
        }

        /// Pipeline badges change without the list changing: redraw the visible rows only.
        private func observeCI() {
            withObservationTracking {
                _ = repo.ci?.statuses; _ = repo.ci?.pipelines; _ = repo.ci?.changeRequests
            } onChange: { [weak self] in
                Task { @MainActor in self?.refreshVisibleRows(); self?.observeCI() }
            }
        }

        private var items: [Commit] { repo.searchResults ?? repo.commits }

        func sync() {
            guard let table else { return }
            if table.rowHeight != theme.rowHeight { table.rowHeight = theme.rowHeight }
            if repo.searchResults != shownSearch || repo.historyGeneration != shownGeneration || shownRowHeight != theme.rowHeight {
                shownSearch = repo.searchResults
                shownGeneration = repo.historyGeneration
                shownRowHeight = theme.rowHeight
                shownCount = items.count
                table.reloadData()
            } else if items.count != shownCount {
                // Pages appended: insert without disturbing scroll position or selection.
                let old = shownCount
                shownCount = items.count
                table.insertRows(at: IndexSet(old..<shownCount), withAnimation: [])
            }
            syncSelection()
        }

        private func syncSelection() {
            guard let table else { return }
            let target = repo.selectedSHA.flatMap { sha in
                repo.searchResults == nil ? repo.index(of: sha) : repo.searchResults?.firstIndex { $0.sha == sha }
            }
            if target != (table.selectedRow >= 0 ? table.selectedRow : nil) {
                syncingSelection = true
                if let target {
                    table.selectRowIndexes([target], byExtendingSelection: false)
                    table.scrollRowToVisible(target)
                } else {
                    table.deselectAll(nil)
                }
                syncingSelection = false
            }
            // Rows draw their own highlight, so they must be told whenever the selection moves (clicks included).
            if shownSelection != repo.selectedSHA {
                shownSelection = repo.selectedSHA
                refreshVisibleRows()
            }
        }

        func refreshVisibleRows() {
            table?.enumerateAvailableRowViews { _, row in self.refresh(row: row) }
        }

        func numberOfRows(in tableView: NSTableView) -> Int { shownCount }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            let id = NSUserInterfaceItemIdentifier("row")
            let cell = tableView.makeView(withIdentifier: id, owner: nil) as? NSHostingView<AnyView>
                ?? { let v = NSHostingView(rootView: AnyView(EmptyView())); v.identifier = id; return v }()
            cell.rootView = rowView(row)
            return cell
        }

        private func rowView(_ row: Int) -> AnyView {
            let list = items
            guard row < list.count else { return AnyView(EmptyView()) }
            let commit = list[row]
            let graph = repo.searchResults == nil && row < repo.graph.count ? repo.graph[row] : nil
            return AnyView(CommitRow(commit: commit, graph: graph, graphWidth: repo.searchResults == nil ? repo.graphWidth : 0,
                                     decorations: commit.decorations(remotes: repo.remoteNames),
                                     ci: repo.ci?.status(of: commit.sha),
                                     selected: commit.sha == repo.selectedSHA, columns: columns)
                .environment(\.theme, theme))
        }

        private func refresh(row: Int) {
            guard let cell = table?.view(atColumn: 0, row: row, makeIfNecessary: false) as? NSHostingView<AnyView> else { return }
            cell.rootView = rowView(row)
        }

        /// A click on a commit always brings the detail back, even on the already-selected row. Arrows don't.
        @objc func rowClicked() {
            guard let table, table.clickedRow >= 0 else { return }
            UserDefaults.standard.set(true, forKey: "detailVisible")
        }

        func menuNeedsUpdate(_ menu: NSMenu) {
            guard let row = table?.clickedRow, row >= 0, row < items.count else { return menu.removeAllItems() }
            ActionMenuItem.fill(menu, with: RefMenus.commit(items[row], repo: repo))
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !syncingSelection, let table, table.selectedRow >= 0, table.selectedRow < items.count else { return }
            repo.selectedSHA = items[table.selectedRow].sha
        }
    }
}

struct CommitRow: View {
    @Environment(\.theme) private var theme
    let commit: Commit
    let graph: GraphRow?
    let graphWidth: Int
    let decorations: [Decoration]
    var ci: CIStatus? = nil
    let selected: Bool
    let columns: Columns
    @State private var hovering = false

    /// Secondary columns step aside as the list narrows: author name, then avatar, then date. The hash stays.
    struct Columns: Equatable {
        let author: Bool, avatar: Bool, date: Bool
        init(width: CGFloat) {
            author = width >= 720
            avatar = width >= 560
            date = width >= 440
        }
    }

    var body: some View {
        let split = commit.conventionalSplit
        HStack(spacing: theme.s3) {
            Group {
                if let graph { GraphCell(row: graph, isMerge: commit.isMerge) } else { Color.clear }
            }
            // Cap lane count so a pathological history can't push the message off screen.
            .frame(width: graphWidth == 0 ? theme.s1 : theme.laneSpacing * CGFloat(min(graphWidth, 24) + 1))

            HStack(spacing: theme.s2) {
                ForEach(decorations, id: \.self) { Badge(decoration: $0) }
                (Text(split.prefix).foregroundColor(theme.textTertiary)
                 + Text(split.rest).foregroundColor(commit.isMerge ? theme.textSecondary : theme.textPrimary))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if columns.avatar {
                HStack(spacing: theme.s2) {
                    Avatar(name: commit.authorName, email: commit.authorEmail)
                    if columns.author {
                        Text(commit.authorName).foregroundStyle(theme.textSecondary).lineLimit(1)
                    }
                }
                .frame(width: columns.author ? 148 : theme.avatarSize, alignment: .leading)
                .help(commit.authorName)
            }
            if columns.date {
                Text(RelativeDate.short(commit.authorDate)).foregroundStyle(theme.textTertiary).lineLimit(1)
                    .frame(width: 88, alignment: .leading)
            }
            Group {
                if let ci { CIStatusIcon(status: ci) }
            }
            .frame(width: 14)
            Text(commit.shortSHA).font(theme.code).foregroundStyle(theme.textTertiary)
                .frame(width: 64, alignment: .leading)
        }
        .padding(.trailing, theme.s4)
        .frame(height: theme.rowHeight)
        .frame(maxWidth: .infinity)
        .background(selected ? theme.selection : hovering ? theme.hover : .clear)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .animation(theme.quick, value: selected)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(commit.subject), \(commit.authorName), \(RelativeDate.short(commit.authorDate))")
    }
}
