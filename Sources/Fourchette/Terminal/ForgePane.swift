import Foundation
import GitKit
import TerminalKit

/// Pull/merge requests or issues: the filtered list, then the selected one's conversation or changed files, and every
/// action on it. Long text (comments, a new issue) is written in the editor.
@MainActor
final class ForgePane: Pane {
  private unowned let ui: TUIApp
  let kind: ForgeKind
  private var list = ListState()
  private var scroll = ScrollState()
  private var showsFiles = false
  private var fileIndex = 0
  private var shown: Int?
  private var detailLines = 0

  init(ui: TUIApp, kind: ForgeKind) { (self.ui, self.kind) = (ui, kind) }

  private var repo: Repository { ui.repo }
  /// Looked up each time: switching account replaces the model.
  private var model: ForgeModel? { kind == .issue ? repo.issues : repo.pullRequests }
  var title: String { kind == .issue ? "Issues" : model?.client.provider.requestNoun ?? "Pull Requests" }

  func appear() { model?.loadIfNeeded() }

  // MARK: list

  func drawList(_ c: inout Canvas, _ r: Rect, focused: Bool) {
    guard let model else { return }
    var header = "\(title) · \(model.filter.rawValue)"
    if model.mine { header += " · mine" }
    if !model.search.isEmpty { header += " · \"\(model.search)\"" }
    if let account = model.account { header += " · as \(account.user)" }
    c.title(header + (model.isLoading ? " …" : ""), in: r, row: 0, focused: focused)
    let body = Rect(x: r.x, y: r.y + 1, width: r.width, height: r.height - 1)
    let items = model.items
    if items.isEmpty {
      if !model.isLoading { Draw.centered(&c, body, model.failure ?? "Nothing here") }
      return
    }
    if let selected = model.selected, let i = items.firstIndex(where: { $0.number == selected }), !focused { list.index = i }
    Draw.list(&c, body, count: items.count, state: &list, focused: focused) { i in
      let item = items[i]
      var line: Line = [Span(" " + Self.stateSymbol(item) + " ", Self.stateStyle(item)), Span("\(model.numberPrefix)\(item.number) ", Palette.tertiary)]
      var tail: Line = []
      if let status = item.sha.flatMap({ repo.ci?.status(of: $0) }) ?? item.status { tail.append(Span(" " + Palette.ciSymbol(status), Palette.ci(status))) }
      if let decision = item.reviewDecision { tail.append(Span(" " + Self.decisionSymbol(decision), Self.decisionStyle(decision))) }
      tail.append(Span("  " + item.author.rightPad(12), Palette.tertiary))
      let labels = item.labels.prefix(2).map { "[\($0.name)]" }.joined(separator: " ")
      let used = line.reduce(0) { $0 + Width.of($1.text) } + tail.reduce(0) { $0 + Width.of($1.text) }
      let room = max(4, r.width - used)
      line.append(Span(item.title.rightPad(max(4, room - Width.of(labels) - 1)), Palette.text))
      if !labels.isEmpty { line.append(Span(" " + labels, Palette.purple)) }
      return line + tail
    }
  }

  func keyList(_ k: Key, page: Int) -> Bool {
    guard let model else { return false }
    if list.handle(k, count: model.items.count, page: page) {
      if list.index < model.items.count { model.selected = model.items[list.index].number }
      return true
    }
    switch k {
    case .char("i"): model.mine.toggle()
    case .char("/"):
      repo.prompt = Prompt(title: "Search \(title)", fields: [.init(label: "Search", value: model.search)], confirm: "Search") { [weak self] values in
        guard let model = self?.model else { return }
        model.search = values[0]
        model.reload()
      }
    case .char("R"): model.reload()
    case .char("n") where kind == .issue: newIssue()
    case .char("A"): accountMenu()
    case .char("f"): ui.menu("Show", ForgeFilter.available(for: kind).map { f in TUIAction(key: f.rawValue.first, label: f.rawValue.capitalized) { model.filter = f } })
    default: return itemKey(k)
    }
    return true
  }

  // MARK: actions

  private var item: ForgeItem? {
    guard let model, let number = model.selected else { return nil }
    return model.detail?.item.number == number ? model.detail?.item : model.items.first { $0.number == number }
  }

  /// Keys acting on the selected item, the same from the list or the detail.
  private func itemKey(_ k: Key) -> Bool {
    guard let model, let item else { return false }
    let ref = "\(model.numberPrefix)\(item.number)"
    let isRequest = kind == .pullRequest
    switch k {
    case .enter, .char("m"): actionsMenu(item)
    case .char("c"): comment(item)
    case .char("a") where isRequest && item.state == .open:
      guard !model.isOwn(item) else {
        ui.show("You can't approve your own request")
        return true
      }
      ui.confirm("Approve \(ref)?", item.title, "Approve") { await model.review(.approve) }
    case .char("r") where isRequest && item.state == .open && model.client.supportsRequestChanges && !model.isOwn(item):
      guard let text = ui.edit("", help: "What should change in \(ref)? (markdown)") else { return true }
      model.draft = text
      Task { await model.review(.requestChanges) }
    case .char("M") where isRequest && item.state == .open: mergeMenu(item)
    case .char("x"):
      if item.state == .open {
        ui.confirm("Close \(ref)?", item.title, "Close") { await model.setOpen(false, number: item.number) }
      } else if item.state == .closed {
        Task { await model.setOpen(true, number: item.number) }
      }
    case .char("d") where isRequest && item.state == .open: Task { await model.setDraft(!item.isDraft, number: item.number) }
    case .char("O") where isRequest && item.state == .open: Task { await model.checkout(item.number) }
    case .char("b"): if let url = item.url { ui.openURL(url) }
    case .char("y"): if let url = item.url { ui.copy(url.absoluteString) }
    default: return false
    }
    return true
  }

  private func actionsMenu(_ item: ForgeItem) {
    guard let model else { return }
    let isRequest = kind == .pullRequest
    var items = [TUIAction(key: "c", label: "Comment") { [weak self] in self?.comment(item) }]
    if isRequest && item.state == .open {
      items.append(TUIAction(key: "M", label: "Merge…", enabled: !item.isDraft) { [weak self] in self?.mergeMenu(item) })
      if !model.isOwn(item) {
        items.append(TUIAction(key: "a", label: "Approve") { [weak self] in _ = self?.itemKey(.char("a")) })
        if model.client.supportsRequestChanges { items.append(TUIAction(key: "r", label: "Request changes…") { [weak self] in _ = self?.itemKey(.char("r")) }) }
      }
      items.append(TUIAction(key: "d", label: item.isDraft ? "Ready for review" : "Mark as draft") { Task { await model.setDraft(!item.isDraft, number: item.number) } })
      items.append(TUIAction(key: "O", label: "Check out the branch") { Task { await model.checkout(item.number) } })
    }
    if item.state == .open { items.append(TUIAction(key: "x", label: "Close…") { [weak self] in _ = self?.itemKey(.char("x")) }) }
    if item.state == .closed { items.append(TUIAction(key: "x", label: "Reopen") { Task { await model.setOpen(true, number: item.number) } }) }
    if let url = item.url {
      items.append(TUIAction(key: "b", label: "Open in browser") { [weak self] in self?.ui.openURL(url) })
      items.append(TUIAction(key: "y", label: "Copy link") { [weak self] in self?.ui.copy(url.absoluteString) })
    }
    ui.menu("\(model.numberPrefix)\(item.number) \(item.title)", items)
  }

  /// The merge methods. Running checks don't block it here, but the confirmation says so.
  private func mergeMenu(_ item: ForgeItem) {
    guard let model else { return }
    guard !item.isDraft else {
      ui.show("It's a draft: d marks it ready first")
      return
    }
    let running = (item.sha.flatMap { repo.ci?.status(of: $0) } ?? item.status)?.isActive == true
    let ref = "\(model.numberPrefix)\(item.number)"
    ui.menu("Merge \(ref)", MergeMethod.allCases.map { method in
      TUIAction(key: method.rawValue.first, label: method.rawValue.capitalized) { [weak self] in
        self?.ui.confirm(
          "\(method.rawValue.capitalized) \(ref)?",
          "\(item.branch ?? "") goes into \(item.baseBranch ?? "the base branch").\(running ? " Its checks haven't finished." : "")",
          method.rawValue.capitalized) { await model.merge(item.number, method: method) }
      }
    })
  }

  private func comment(_ item: ForgeItem) {
    guard let model else { return }
    guard let text = ui.edit("", help: "Comment on \(model.numberPrefix)\(item.number) \(item.title) (markdown)") else { return }
    model.draft = text
    Task { await model.comment() }
  }

  /// First line is the title, the rest the description.
  private func newIssue() {
    guard let model, let text = ui.edit("", help: "New issue: the first line is its title, the rest its description (markdown).") else { return }
    let lines = text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
    let title = String(lines[0]).trimmingCharacters(in: .whitespaces)
    let body = lines.count > 1 ? String(lines[1]).trimmingCharacters(in: .whitespacesAndNewlines) : ""
    Task { await model.createIssue(title: title, body: body) }
  }

  private func accountMenu() {
    guard let model else { return }
    let current = model.account
    let accounts = model.accounts
    guard !accounts.isEmpty else {
      ui.show("No other account for \(model.client.host): add one in Accounts (7)")
      return
    }
    ui.menu("Act as", [TUIAction(key: "0", label: (current == nil ? "● " : "  ") + "\(model.client.provider == .github ? "gh" : "glab") login") { [weak self] in Task { await self?.repo.useForgeAccount(nil) } }]
      + accounts.enumerated().map { i, account in
        TUIAction(key: Character("\(min(i + 1, 9))"), label: (account == current ? "● " : "  ") + account.user) { [weak self] in Task { await self?.repo.useForgeAccount(account) } }
      })
  }

  // MARK: detail

  func drawDetail(_ c: inout Canvas, _ r: Rect, focused: Bool) {
    guard let model else { return }
    guard let detail = model.detail, detail.item.number == model.selected else {
      Draw.centered(&c, r, model.detailFailure ?? (model.selected == nil ? "Nothing selected" : "Loading…"))
      return
    }
    if shown != detail.item.number {
      shown = detail.item.number
      scroll = ScrollState()
      fileIndex = 0
      showsFiles = false
    }
    let lines = header(detail, model: model, width: r.width) + (showsFiles ? fileLines(model) : conversation(detail, width: r.width))
    detailLines = lines.count
    Draw.lines(&c, r, lines, scroll: &scroll)
  }

  private func header(_ d: ForgeDetail, model: ForgeModel, width: Int) -> [Line] {
    let item = d.item
    var out = Width.wrap(item.title + "  \(model.numberPrefix)\(item.number)", to: width).map { [Span($0, Palette.text.with(bold: true))] }
    var status: Line = [Span(" " + Self.stateSymbol(item) + " " + Self.stateLabel(item) + " ", Self.stateStyle(item).with(bold: true)), Span(" " + item.author, Palette.text)]
    if let branch = item.branch, let base = item.baseBranch {
      status += [Span(item.state == .merged ? " merged " : " wants to merge ", Palette.secondary), Span(branch, Palette.accent), Span(" into ", Palette.secondary), Span(base, Palette.accent)]
    }
    out.append(status)
    var facts: Line = []
    if let ci = item.sha.flatMap({ repo.ci?.status(of: $0) }) ?? item.status { facts.append(Span(Palette.ciSymbol(ci) + " checks " + CIStatusIcon(status: ci).label + "  ", Palette.ci(ci))) }
    if let decision = d.reviewDecision { facts.append(Span(Self.decisionSymbol(decision) + " " + decision + "  ", Self.decisionStyle(decision))) }
    if d.hasConflicts { facts.append(Span("⚠ conflicts  ", Palette.red)) }
    let labels = (model.items.first { $0.number == item.number }?.labels ?? item.labels).map(\.name)
    if !labels.isEmpty { facts.append(Span(labels.map { "[\($0)]" }.joined(separator: " ") + "  ", Palette.purple)) }
    if !d.assignees.isEmpty { facts.append(Span("assigned to " + d.assignees.joined(separator: ", "), Palette.tertiary)) }
    if !facts.isEmpty { out.append(facts) }
    if kind == .pullRequest {
      out.append([Span(showsFiles ? "  conversation  " : "▸ conversation  ", showsFiles ? Palette.tertiary : Palette.accent), Span(showsFiles ? "▸ files" : "  files", showsFiles ? Palette.accent : Palette.tertiary), Span("   (f switches)", Palette.tertiary)])
    }
    return out + [[Span(String(repeating: "─", count: max(0, width)), Palette.tertiary)]]
  }

  private func conversation(_ d: ForgeDetail, width: Int) -> [Line] {
    var out: [Line] = [[Span(d.item.author, Palette.text.with(bold: true)), Span(" opened", Palette.tertiary)]]
    out += MarkdownText.lines(d.body.isEmpty ? "No description provided." : d.body, width: width - 2).map { [Span("  ")] + $0 }
    for comment in d.comments {
      var head: Line = [Span(comment.author, Palette.text.with(bold: true))]
      if let verdict = comment.verdict { head.append(Span(" " + Self.decisionSymbol(verdict) + " " + verdict, Self.decisionStyle(verdict))) } else { head.append(Span(" commented", Palette.tertiary)) }
      if let date = comment.createdAt { head.append(Span(" · " + RelativeDate.short(date), Palette.tertiary)) }
      out += [[], head] + MarkdownText.lines(comment.body, width: width - 2).map { [Span("  ")] + $0 }
    }
    return out
  }

  private func fileLines(_ model: ForgeModel) -> [Line] {
    guard let files = model.files else { return [[Span(model.detailFailure ?? "Loading files…", Palette.tertiary)]] }
    guard !files.isEmpty else { return [[Span("No changes", Palette.tertiary)]] }
    fileIndex = min(fileIndex, files.count - 1)
    var out: [Line] = files.enumerated().map { i, f in
      [Span(i == fileIndex ? " › " : "   ", Palette.accent), Span(String(f.change.kind.rawValue) + " ", Palette.yellow), Span(f.path, i == fileIndex ? Palette.accent : Palette.secondary), Span("  +\(f.additions)", Palette.green), Span(" −\(f.deletions)", Palette.red)]
    }
    out += [[], [Span("── " + files[fileIndex].path + " ", Palette.accent)]] + DiffText.lines(files[fileIndex])
    return out
  }

  func keyDetail(_ k: Key, page: Int) -> Bool {
    guard let model else { return false }
    switch k {
    case .char("f") where kind == .pullRequest:
      showsFiles.toggle()
      scroll.top = 0
      if showsFiles { Task { await model.loadFiles() } }
    case .char("n") where showsFiles:
      fileIndex = min(fileIndex + 1, max(0, (model.files?.count ?? 1) - 1))
      scroll.top = 0
    case .char("p") where showsFiles:
      fileIndex = max(0, fileIndex - 1)
      scroll.top = 0
    default:
      if scroll.handle(k, total: detailLines, height: page) { return true }
      return itemKey(k)
    }
    return true
  }

  func hints(detail: Bool) -> [(key: String, label: String)] {
    let actions: [(key: String, label: String)] = kind == .pullRequest
      ? [("⏎", "actions"), ("c", "comment"), ("a", "approve"), ("M", "merge"), ("x", "close")]
      : [("⏎", "actions"), ("c", "comment"), ("x", "close/reopen")]
    if detail { return (kind == .pullRequest ? [("f", "files"), ("n/p", "file")] : []) + actions }
    return actions + [("f", "filter"), ("i", "mine"), ("/", "search")] + (kind == .issue ? [("n", "new")] : []) + [("A", "account")]
  }

  // MARK: symbols

  static func stateSymbol(_ item: ForgeItem) -> String {
    switch item.state {
    case .open: item.isDraft ? "◌" : "●"
    case .merged: "⇣"
    case .closed: item.branch == nil ? "✓" : "✕"
    }
  }

  static func stateLabel(_ item: ForgeItem) -> String {
    switch item.state {
    case .open: item.isDraft ? "Draft" : "Open"
    case .merged: "Merged"
    case .closed: "Closed"
    }
  }

  static func stateStyle(_ item: ForgeItem) -> Style {
    switch item.state {
    case .open: item.isDraft ? Palette.tertiary : Palette.green
    case .merged: Palette.purple
    case .closed: item.branch == nil ? Palette.purple : Palette.red
    }
  }

  static func decisionSymbol(_ d: String) -> String {
    d == "approved" ? "✓" : d == "changes requested" ? "±" : "◎"
  }

  static func decisionStyle(_ d: String) -> Style {
    d == "approved" ? Palette.green : d == "changes requested" ? Palette.red : Palette.tertiary
  }
}
