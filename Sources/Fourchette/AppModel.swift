import AppKit
import Foundation
import GitKit
import Observation

/// Open tabs and recent repositories. Restores the tabs from the previous launch.
@MainActor @Observable
final class AppModel {
  private(set) var tabs: [Repository] = []
  var selectedTab: Repository.ID?
  private(set) var recents: [URL] = []
  var error: String?
  /// Pipelines and pull/merge requests, applied to every open tab when toggled in Settings.
  var ciEnabled = UserDefaults.standard.bool(forKey: AppModel.ciKey) {
    didSet {
      UserDefaults.standard.set(ciEnabled, forKey: Self.ciKey)
      for repo in tabs { Task { await repo.setCIEnabled(ciEnabled) } }
    }
  }

  /// A newer release than this build, shown in the top bar; nil when up to date, offline, or a development build.
  private(set) var update: AppRelease?
  /// The `brew` that installed this copy, so updates go through it and Homebrew keeps track; nil for a DMG install.
  let brew = AppModel.homebrewExecutable()

  static let repository = "dovatgabriel/fourchette"
  private static let ciKey = "ciEnabled"
  private let recentsKey = "recentRepositories"
  private let openKey = "openRepositories"

  init() {
    recents = (UserDefaults.standard.stringArray(forKey: recentsKey) ?? []).map {
      URL(fileURLWithPath: $0)
    }
    let reopen = (UserDefaults.standard.stringArray(forKey: openKey) ?? []).map {
      URL(fileURLWithPath: $0)
    }
    // `Fourchette <path>…` opens those repositories too.
    let args = CommandLine.arguments.dropFirst().filter { !$0.hasPrefix("-") }.map {
      URL(fileURLWithPath: $0)
    }
    Task {
      for url in reopen { await open(url, persist: false) }
      saveOpenTabs()  // drops tabs whose repository is gone, so their error doesn't come back at every launch
      for url in args { await open(url) }
    }
    Task { await checkForUpdate() }
  }

  /// shortcut: once per launch; a periodic check would help people who keep the app open for weeks.
  private func checkForUpdate() async {
    guard let current = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String else { return }
    do {
      let latest = try await Updates.latest(repository: Self.repository)
      guard Updates.isNewer(latest.version, than: current) else { return }
      if brew != nil, try await Updates.latestCask(repository: Self.repository) != latest.version { return }
      update = latest
    } catch {
      NSLog("update check failed: \(error.localizedDescription)")
    }
  }

  func installUpdate() {
    guard let update else { return }
    guard let brew else {
      NSWorkspace.shared.open(update.download ?? update.page)
      return
    }
    // shortcut: the running app isn't relaunched; quitting it from Terminal would need the Automation permission.
    let command = "'\(brew.path)' update --quiet && '\(brew.path)' upgrade --cask \(Updates.caskName) && echo 'Quit and reopen Fourchette to use \(update.version).'"
    do {
      try ReviewSettings.openInTerminal(command)
    } catch {
      self.error = "Couldn't open Terminal to run brew upgrade: \(error.localizedDescription)"
    }
  }

  private static func homebrewExecutable() -> URL? {
    ["/opt/homebrew", "/usr/local"].map { URL(fileURLWithPath: $0) }
      .first { FileManager.default.fileExists(atPath: $0.appendingPathComponent("Caskroom/\(Updates.caskName)").path) }?
      .appendingPathComponent("bin/brew")
  }

  var current: Repository? { tabs.first { $0.id == selectedTab } }

  func open(_ url: URL, persist: Bool = true) async {
    if let existing = tabs.first(where: { $0.root.standardizedFileURL == url.standardizedFileURL })
    {
      selectedTab = existing.id
      return
    }
    do {
      let repo = try await Repository.open(url)
      if let existing = tabs.first(where: { $0.root == repo.root }) {  // opened via a subdirectory
        repo.close()
        selectedTab = existing.id
        return
      }
      tabs.append(repo)
      selectedTab = repo.id
      remember(repo.root)
      await repo.setCIEnabled(ciEnabled)
    } catch {
      self.error = error.localizedDescription
    }
    if persist { saveOpenTabs() }
  }

  func close(_ id: Repository.ID) {
    guard let i = tabs.firstIndex(where: { $0.id == id }) else { return }
    tabs[i].close()
    tabs.remove(at: i)
    if selectedTab == id { selectedTab = tabs.isEmpty ? nil : tabs[min(i, tabs.count - 1)].id }
    saveOpenTabs()
  }

  func showOpenPanel() {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.allowsMultipleSelection = true
    panel.prompt = "Open"
    guard panel.runModal() == .OK else { return }
    Task { for url in panel.urls { await open(url) } }
  }

  func forgetRecent(_ url: URL) {
    recents.removeAll { $0 == url }
    UserDefaults.standard.set(recents.map(\.path), forKey: recentsKey)
  }

  private func remember(_ url: URL) {
    recents.removeAll { $0 == url }
    recents.insert(url, at: 0)
    recents = Array(recents.prefix(12))
    UserDefaults.standard.set(recents.map(\.path), forKey: recentsKey)
  }

  private func saveOpenTabs() {
    UserDefaults.standard.set(tabs.map(\.root.path), forKey: openKey)
  }
}
