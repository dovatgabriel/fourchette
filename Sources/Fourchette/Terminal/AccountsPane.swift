import Foundation
import GitKit
import TerminalKit

/// The gh/glab logins, the extra accounts (browser login or token), the one this repository uses, and the CI setting.
/// Logins run right here: the terminal is handed to `gh` / `glab` and taken back after.
@MainActor
final class AccountsPane: Pane {
  private unowned let ui: TUIApp
  private var list = ListState()
  private var logins: [CIClient.Provider: [ForgeLogin.Login]]?
  private var refreshing = false

  init(ui: TUIApp) { self.ui = ui }

  private var repo: Repository { ui.repo }
  var title: String { "Accounts" }

  func appear() { refresh() }

  private func refresh() {
    guard !refreshing else { return }
    refreshing = true
    Task {
      await ForgeAccounts.completePending()
      async let github = ForgeLogin.logins(.github)
      async let gitlab = ForgeLogin.logins(.gitlab)
      logins = [.github: await github, .gitlab: await gitlab]
      refreshing = false
    }
  }

  private enum Row {
    case login(CIClient.Provider, [ForgeLogin.Login]), account(ForgeAccounts.Account), pending(ForgeAccounts.Pending), ci
  }

  private var rows: [Row] {
    var rows: [Row] = [.login(.github, logins?[.github] ?? []), .login(.gitlab, logins?[.gitlab] ?? [])]
    rows += ForgeAccounts.all.map(Row.account) + ForgeAccounts.pending.map(Row.pending)
    return rows + [.ci]
  }

  func drawList(_ c: inout Canvas, _ r: Rect, focused: Bool) {
    c.title("Accounts" + (refreshing ? " …" : ""), in: r, row: 0, focused: focused)
    let rows = rows
    let current = repo.pullRequests.flatMap { ForgeAccounts.choice(for: $0.client) }
    Draw.list(&c, Rect(x: r.x, y: r.y + 1, width: r.width, height: r.height - 1), count: rows.count, state: &list, focused: focused) { i in
      switch rows[i] {
      case .login(let provider, let held):
        let name = provider == .github ? "GitHub (gh)" : "GitLab (glab)"
        if logins == nil { return [Span(" ◷ ", Palette.tertiary), Span(name + ": checking…", Palette.tertiary)] }
        if !ForgeLogin.isInstalled(provider) { return [Span(" ↓ ", Palette.tertiary), Span(name + ": not installed (brew install \(provider == .github ? "gh" : "glab"))", Palette.secondary)] }
        if held.isEmpty { return [Span(" ! ", Palette.yellow), Span(name + ": not signed in · ⏎ signs in", Palette.text)] }
        return [Span(" ✓ ", Palette.green), Span(name + ": " + held.map { "\($0.user) on \($0.host)" }.joined(separator: ", "), Palette.text)]
      case .account(let a):
        return [Span(a.id == current?.id ? " ● " : "   ", Palette.accent), Span(a.configDir == nil ? "⚿ " : "☺ ", Palette.tertiary), Span("\(a.user) on \(a.host)", Palette.text), Span(a.id == current?.id ? "  used here" : "", Palette.accent)]
      case .pending(let p):
        return [Span(" ◷ ", Palette.yellow), Span("Signing in to \(p.host)… · x cancels", Palette.secondary)]
      case .ci:
        let on = UserDefaults.standard.bool(forKey: "ciEnabled")
        return [Span(on ? " ✓ " : " ○ ", on ? Palette.green : Palette.tertiary), Span("Live CI status on branches and commits: " + (on ? "on" : "off") + " · ⏎ toggles", Palette.text)]
      }
    }
  }

  func keyList(_ k: Key, page: Int) -> Bool {
    let rows = rows
    if list.handle(k, count: rows.count, page: page) { return true }
    let row = list.index < rows.count ? rows[list.index] : nil
    switch k {
    case .enter:
      switch row {
      case .login(let provider, _):
        ui.runInteractive("\(provider == .github ? "gh" : "glab") auth login")
        refresh()
      case .account(let a): Task { await repo.useForgeAccount(a) }
      case .ci:
        let on = !UserDefaults.standard.bool(forKey: "ciEnabled")
        UserDefaults.standard.set(on, forKey: "ciEnabled")
        Task { await repo.setCIEnabled(on) }
      default: break
      }
    case .char("n"):
      repo.prompt = Prompt(title: "Connect an Account", fields: [.init(label: "Host", value: repo.pullRequests?.client.host ?? "gitlab.com")], confirm: "Sign In") { [weak self] values in
        do {
          try ForgeAccounts.startLogin(host: values[0])
        } catch {
          self?.repo.error = error.localizedDescription
        }
        self?.refresh()
      }
    case .char("t"):
      repo.prompt = Prompt(title: "Add an Account with a Token", fields: [.init(label: "Host", value: repo.pullRequests?.client.host ?? "gitlab.com"), .init(label: "Personal access token (api scope)")], confirm: "Add") { [weak self] values in
        do {
          _ = try await ForgeAccounts.add(host: values[0], token: values[1])
          self?.ui.show("Account added")
        } catch {
          self?.repo.error = error.localizedDescription
        }
      }
    case .char("d"): Task { await repo.useForgeAccount(nil) }
    case .char("x"):
      switch row {
      case .account(let a):
        ui.confirm("Remove \(a.user) on \(a.host)?", "Fourchette forgets this account and its login.", "Remove") { [weak self] in
          do { try ForgeAccounts.remove(a) } catch { self?.repo.error = error.localizedDescription }
        }
      case .pending(let p): ForgeAccounts.cancel(p)
      default: break
      }
    case .char("R"): refresh()
    default: return false
    }
    return true
  }

  func drawDetail(_ c: inout Canvas, _ r: Rect, focused: Bool) {
    let text = """
      Fourchette talks to GitHub and GitLab through gh and glab. Their own login is the default for every repository.

      More accounts, even several on the same host: n signs one in with the browser, t adds one with a token. A repository uses the first account that can see it, or the one picked here with ⏎ (d goes back to the default login).

      These settings are shared with the Mac app.
      """
    var s = ScrollState()
    Draw.lines(&c, r, Width.wrap(text, to: r.width).map { [Span($0, Palette.secondary)] }, scroll: &s)
  }

  func keyDetail(_ k: Key, page: Int) -> Bool { keyList(k, page: page) }

  func hints(detail: Bool) -> [(key: String, label: String)] {
    [("⏎", "sign in / use / toggle"), ("n", "connect account"), ("t", "token"), ("x", "remove"), ("d", "default login")]
  }
}
