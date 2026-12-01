import AppKit
import GitKit
import SwiftUI

/// One context-menu entry, shared by SwiftUI menus (sidebar) and AppKit menus (commit table).
enum MenuItem {
  case action(String, destructive: Bool = false, run: @MainActor () -> Void)
  case divider
}

/// Context menus for branches, tags, stashes and commits.
@MainActor
enum RefMenus {
  static func branch(_ b: Branch, repo: Repository) -> [MenuItem] {
    let current = repo.status.branch.map { "“\($0)”" } ?? "HEAD"
    var items: [MenuItem] = []
    if !b.isHead { items.append(.action("Check Out \(b.name)") { Task { await repo.checkout(b) } }) }
    if !b.isHead {
      items += [
        .action("Merge \(b.name) into \(current)") { Task { await repo.merge(b.name) } },
        .action("Rebase \(current) onto \(b.name)") { Task { await repo.rebase(onto: b.name) } },
      ]
    }
    items += [
      .divider,
      .action("New Branch from \(b.name)…") { repo.promptNewBranch(at: b.name, label: b.name) },
      .action("New Tag at \(b.name)…") { repo.promptNewTag(at: b.name, label: b.name) },
    ]
    if !b.isRemote {
      items.append(.action("Rename…") { repo.promptRename(b) })
      if !b.isHead { items.append(.action("Delete…", destructive: true) { repo.confirmDelete(b) }) }
    }
    return items
  }

  static func tag(_ t: Tag, repo: Repository) -> [MenuItem] {
    [
      .action("Check Out \(t.name)") { Task { await repo.checkout(detached: t.name) } },
      .action("New Branch from \(t.name)…") { repo.promptNewBranch(at: t.name, label: t.name) },
      .divider,
      .action("Push Tag") { Task { await repo.push(t) } },
      .action("Delete…", destructive: true) { repo.confirmDelete(t) },
    ]
  }

  static func stash(_ s: Stash, repo: Repository) -> [MenuItem] {
    [
      .action("Apply") { Task { await repo.apply(s, drop: false) } },
      .action("Pop") { Task { await repo.apply(s, drop: true) } },
      .divider,
      .action("Drop…", destructive: true) { repo.confirmDrop(s) },
    ]
  }

  static func commit(_ c: Commit, repo: Repository) -> [MenuItem] {
    let current = repo.status.branch.map { "“\($0)”" } ?? "HEAD"
    // Merging a branch name gives a nicer merge message than a bare hash.
    let target =
      c.decorations(remotes: repo.remoteNames).first { $0.kind == .local || $0.kind == .remote }?.name ?? c.shortSHA
    return [
      .action("Check Out \(c.shortSHA)") { Task { await repo.checkout(detached: c.sha) } },
      .action("New Branch Here…") { repo.promptNewBranch(at: c.sha, label: c.shortSHA) },
      .action("New Tag Here…") { repo.promptNewTag(at: c.sha, label: c.shortSHA) },
      .divider,
      .action("Merge \(target) into \(current)") { Task { await repo.merge(target == c.shortSHA ? c.sha : target) } },
      .action("Rebase \(current) onto \(target)") { Task { await repo.rebase(onto: c.sha) } },
      .action("Cherry-pick \(c.shortSHA)") { Task { await repo.cherryPick(c) } },
      .action("Revert \(c.shortSHA)") { Task { await repo.revert(c) } },
      .divider,
      .action("Copy Hash") {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(c.sha, forType: .string)
      },
    ]
  }
}

/// Renders `MenuItem`s inside a SwiftUI `.contextMenu`.
struct MenuItems: View {
  let items: [MenuItem]

  var body: some View {
    ForEach(Array(items.enumerated()), id: \.offset) { _, item in
      switch item {
      case .action(let title, let destructive, let run):
        Button(title, role: destructive ? .destructive : nil, action: run)
      case .divider:
        Divider()
      }
    }
  }
}

/// Builds an `NSMenu` from `MenuItem`s. The menu keeps its targets alive.
@MainActor final class ActionMenuItem: NSMenuItem {
  private let handler: @MainActor () -> Void

  init(title: String, handler: @escaping @MainActor () -> Void) {
    self.handler = handler
    super.init(title: title, action: #selector(runHandler), keyEquivalent: "")
    target = self
  }

  required init(coder: NSCoder) { fatalError("not used from nibs") }

  @objc private func runHandler() { handler() }

  static func fill(_ menu: NSMenu, with items: [MenuItem]) {
    menu.removeAllItems()
    for item in items {
      switch item {
      case .action(let title, _, let run): menu.addItem(ActionMenuItem(title: title, handler: run))
      case .divider: menu.addItem(.separator())
      }
    }
  }
}
