import AppKit
import GitKit
import SwiftUI

/// ⌘, window: one pane per topic, picked in a sidebar.
struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("settingsPane") private var pane = Pane.review

    enum Pane: String, CaseIterable, Identifiable {
        case review, accounts, ci, about

        var id: String { rawValue }

        var title: String {
            switch self {
            case .review: "Code Review"
            case .accounts: "GitHub & GitLab"
            case .ci: "Continuous Integration"
            case .about: "About"
            }
        }

        var symbol: String {
            switch self {
            case .review: "sparkles"
            case .accounts: "person.2"
            case .ci: "checkmark.seal"
            case .about: "info.circle"
            }
        }
    }

    static let size = CGSize(width: 760, height: 600)
    static let sidebarWidth: CGFloat = 190

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            List(Pane.allCases, selection: Binding(get: { pane }, set: { if let p = $0 { pane = p } })) { p in
                Label(p.title, systemImage: p.symbol).tag(p)
            }
            .navigationSplitViewColumnWidth(Self.sidebarWidth)
            .toolbar(removing: .sidebarToggle)
        } detail: {
            Form {
                switch pane {
                case .review: ReviewSettingsSection()
                case .accounts: ForgeAccountsSection()
                case .ci:
                    Section("Continuous Integration") {
                        Toggle("Show pipelines and pull/merge requests", isOn: $model.ciEnabled)
                        Text("Checks every 10 seconds while a pipeline runs, every minute otherwise, and not while Fourchette is in the background.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                case .about: AboutSection()
                }
            }
            .formStyle(.grouped)
            .navigationTitle(pane.title)
        }
        .frame(width: Self.size.width, height: Self.size.height)
    }
}

/// One tile per vendor, then login or API key, then the model, key or server address, and where the code goes.
private struct ReviewSettingsSection: View {
    @AppStorage(ReviewSettings.providerKey) private var provider = ReviewProvider.claudeCode
    @AppStorage(ReviewSettings.skillKey) private var skill = ""
    @State private var skills: [ReviewSkills.Skill] = []
    @State private var model = ""
    @State private var key = ""
    @State private var address = ""
    @State private var localModels: [String] = []
    @State private var localError: String?
    @State private var keyError: String?
    /// A key is in the Keychain. It isn't read into the field: that would ask for the Keychain password.
    @State private var keySaved = false

    var body: some View {
        Section("Code Review") {
            HStack(spacing: 8) {
                ForEach(ReviewVendor.allCases, id: \.self) { vendor in
                    VendorTile(vendor: vendor, selected: vendor == provider.vendor) {
                        if vendor != provider.vendor { provider = vendor.providers[0] }
                    }
                }
            }
            .padding(.vertical, 4)

            if provider.vendor.providers.count > 1 {
                Picker("Connect with", selection: $provider) {
                    ForEach(provider.vendor.providers, id: \.self) { p in
                        Text(p.cli != nil ? "Account login" : "API key").tag(p)
                    }
                }
                .pickerStyle(.segmented)
            }
            if provider.cli != nil { CLIRow(provider: provider) }

            Picker("Model", selection: $model) {
                ForEach(choices, id: \.self) { name in Text(ReviewCatalog.label(name)).tag(name) }
            }
            .disabled(choices.isEmpty)
            .onChange(of: model) { saveModel() }
            if provider.needsKey {
                HStack {
                    SecureField("API key", text: $key, prompt: Text(keySaved ? "Saved in the Keychain · paste a new key to replace it" : "Paste your \(provider.vendor.displayName) key"))
                        .onChange(of: key) { if !key.isEmpty { saveKey() } }
                    if keySaved {
                        Button("Remove") {
                            key = ""
                            saveKey()
                        }
                    }
                }
                if let keyError { Text(keyError).font(.callout).foregroundStyle(.red) }
            }
            if provider.isLocal {
                TextField("Server", text: $address, prompt: Text(provider.defaultBaseURL ?? ""))
                    .onSubmit { Task { await loadLocalModels() } }
                    .onChange(of: address) { UserDefaults.standard.set(address, forKey: ReviewSettings.baseURLKey(provider)) }
                if let localError { Text(localError).font(.callout).foregroundStyle(.secondary) }
            }
            Picker("Review skill", selection: $skill) {
                Text("None").tag("")
                ForEach(skills, id: \.file) { Text($0.name).tag($0.file.path) }
                if !skill.isEmpty, !skills.contains(where: { $0.file.path == skill }) { Text("Missing skill").tag(skill) }
            }
            Text("Added to the project's CLAUDE.md, AGENTS.md and review skills, which every review follows.")
                .font(.callout).foregroundStyle(.secondary)
            Text(provider.privacyNote).font(.callout).foregroundStyle(.secondary)
        }
        .task(id: provider) { await load() }
        .task { skills = ReviewSkills.personal() }
    }

    /// The provider's models, plus a saved one the list no longer has so the picker never shows a blank.
    private var choices: [String] {
        let listed = provider.isLocal ? localModels : provider.allowsDefaultModel ? [""] + provider.suggestedModels : provider.suggestedModels
        return listed.contains(model) || (model.isEmpty && !provider.allowsDefaultModel) ? listed : listed + [model]
    }

    private func load() async {
        model = ReviewSettings.model(for: provider)
        key = ""
        keySaved = provider.needsKey && Keychain.contains(provider.rawValue)
        address = UserDefaults.standard.string(forKey: ReviewSettings.baseURLKey(provider)) ?? ""
        keyError = nil
        localModels = []
        localError = nil
        if provider.isLocal { await loadLocalModels() }
    }

    private func loadLocalModels() async {
        guard let url = ReviewSettings.baseURL(for: provider) else {
            localError = "That address isn't a valid URL."
            return
        }
        do {
            localModels = try await APIReviewer.localModels(baseURL: url)
            localError = localModels.isEmpty ? "The server has no model loaded yet." : nil
            if model.isEmpty, let first = localModels.first { model = first }
        } catch {
            localModels = []
            localError = "Nothing is answering at \(url.absoluteString). Start LM Studio's or Ollama's server, then reopen Settings."
        }
    }

    private func saveModel() {
        UserDefaults.standard.set(model, forKey: ReviewSettings.modelKey(provider))
        ReviewCatalog.shared.refresh()
    }

    private func saveKey() {
        do {
            try Keychain.save(key.trimmingCharacters(in: .whitespacesAndNewlines), for: provider.rawValue)
            keySaved = !key.isEmpty
            keyError = nil
            ReviewCatalog.shared.refresh()
        } catch {
            keyError = error.localizedDescription
        }
    }
}

/// The gh and glab logins, plus accounts added with a token for a second account on the same host.
private struct ForgeAccountsSection: View {
    /// nil until `auth status` answers: it checks each token online and takes a moment.
    @State private var logins: [CIClient.Provider: [ForgeLogin.Login]]?
    @State private var accounts = ForgeAccounts.all
    @State private var pending = ForgeAccounts.pending
    @State private var host = "gitlab.com"
    @State private var token = ""
    @State private var adding = false
    @State private var showsToken = false
    @State private var problem: String?

    var body: some View {
        Section("Default Logins") {
            loginRow(.github, name: "GitHub", tool: "gh")
            loginRow(.gitlab, name: "GitLab", tool: "glab")
            Text("The gh and glab logins every repository uses unless one of the accounts below fits it better. Sign-in opens a Terminal window; come back here once it's done.")
                .font(.callout).foregroundStyle(.secondary)
        }
        Section("More Accounts") {
            ForEach(accounts) { account in
                HStack {
                    Image(systemName: account.configDir == nil ? "key" : "person.crop.circle").foregroundStyle(.secondary)
                    Text("\(account.user) on \(account.host)")
                    Spacer(minLength: 0)
                    Button("Remove") { remove(account) }
                }
            }
            ForEach(pending) { login in
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Finish signing in to \(login.host) in Terminal…").foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Button("Cancel") {
                        ForgeAccounts.cancel(login)
                        pending = ForgeAccounts.pending
                    }
                }
            }
            HStack {
                TextField("Host", text: $host, prompt: Text("gitlab.com or github.com"))
                Button("Connect Account…") { connect() }
                    .help("Sign in to another account in the browser, through a Terminal window")
            }
            .labelsHidden()
            Text("Any number of GitHub or GitLab accounts, even on the same host. A repository uses the first account that can see it, or the one picked above its request list.")
                .font(.callout).foregroundStyle(.secondary)
            DisclosureGroup("Use a token instead", isExpanded: $showsToken) {
                HStack {
                    SecureField("Token", text: $token, prompt: Text("Personal access token for \(host)"))
                    if adding {
                        ProgressView().controlSize(.small)
                    } else {
                        Button("Add") { Task { await add() } }
                            .disabled(token.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
                .labelsHidden()
                Text("For hosts where the browser login isn't possible. The token (api scope) stays in the macOS Keychain.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if let problem { Text(problem).font(.callout).foregroundStyle(.red).textSelection(.enabled) }
        }
        .task { await refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await refresh() }
        }
    }

    @ViewBuilder private func loginRow(_ provider: CIClient.Provider, name: String, tool: String) -> some View {
        let held = logins?[provider] ?? []
        HStack(spacing: 8) {
            if logins == nil {
                ProgressView().controlSize(.small)
                Text("Checking \(name)…").foregroundStyle(.secondary)
            } else if !ForgeLogin.isInstalled(provider) {
                Image(systemName: "arrow.down.circle").foregroundStyle(.secondary)
                Text("\(name): install it with `brew install \(tool)`.").textSelection(.enabled)
            } else if held.isEmpty {
                Image(systemName: "person.crop.circle.badge.exclamationmark").foregroundStyle(.orange)
                Text("\(name) isn't signed in.")
                Spacer(minLength: 0)
                Button("Sign In…") { signIn(tool) }
            } else {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                Text("\(name): " + held.map { "\($0.user) on \($0.host)" }.joined(separator: ", ")).lineLimit(2)
            }
        }
    }

    private func refresh() async {
        await ForgeAccounts.completePending()
        accounts = ForgeAccounts.all
        pending = ForgeAccounts.pending
        async let github = ForgeLogin.logins(.github)
        async let gitlab = ForgeLogin.logins(.gitlab)
        logins = [.github: await github, .gitlab: await gitlab]
    }

    private func signIn(_ tool: String) {
        do {
            try ReviewSettings.openInTerminal("\(tool) auth login")
            problem = nil
        } catch {
            problem = error.localizedDescription
        }
    }

    private func connect() {
        do {
            try ForgeAccounts.startLogin(host: host)
            problem = nil
        } catch {
            problem = error.localizedDescription
        }
        pending = ForgeAccounts.pending
    }

    private func add() async {
        adding = true
        defer { adding = false }
        do {
            _ = try await ForgeAccounts.add(host: host, token: token.trimmingCharacters(in: .whitespacesAndNewlines))
            token = ""
            problem = nil
        } catch {
            problem = error.localizedDescription
        }
        accounts = ForgeAccounts.all
    }

    private func remove(_ account: ForgeAccounts.Account) {
        do {
            try ForgeAccounts.remove(account)
            problem = nil
        } catch {
            problem = error.localizedDescription
        }
        accounts = ForgeAccounts.all
    }
}

/// Whether the provider's CLI is there and signed in, with the step that's missing: install, then sign in.
private struct CLIRow: View {
    let provider: ReviewProvider
    @State private var status: ReviewCLI.Status?
    @State private var installing = false
    @State private var problem: String?

    var body: some View {
        let name = provider.displayName
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                switch status {
                case nil:
                    ProgressView().controlSize(.small)
                    Text("Checking \(name)…").foregroundStyle(.secondary)
                case .signedIn:
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    Text("\(name) is installed and signed in.")
                case .signedOut:
                    Image(systemName: "person.crop.circle.badge.exclamationmark").foregroundStyle(.orange)
                    Text("\(name) isn't signed in.")
                    Spacer(minLength: 0)
                    Button("Sign In…") { signIn() }
                case .missing:
                    Image(systemName: "arrow.down.circle").foregroundStyle(.secondary)
                    Text("\(name) isn't installed.")
                    Spacer(minLength: 0)
                    if installing {
                        ProgressView().controlSize(.small)
                    } else if ReviewCLI.canInstall {
                        Button("Install") { Task { await install() } }
                    }
                }
            }
            if status == .missing, !ReviewCLI.canInstall, let cask = provider.cli?.brewCask {
                Text("Install Homebrew, or run `brew install --cask \(cask)` once it's there.").font(.callout).foregroundStyle(.secondary)
            }
            if status == .signedOut {
                Text("Sign-in opens a Terminal window; come back here once it's done.").font(.callout).foregroundStyle(.secondary)
            }
            if let problem { Text(problem).font(.callout).foregroundStyle(.red).textSelection(.enabled) }
        }
        .task(id: provider) { await refresh() }
        // Sign-in happens in Terminal: check again when the user comes back.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await refresh() }
        }
    }

    private func refresh() async {
        status = await ReviewCLI.status(of: provider)
    }

    private func install() async {
        installing = true
        problem = nil
        do {
            try await ReviewCLI.install(provider)
        } catch {
            problem = error.localizedDescription
        }
        installing = false
        await refresh()
    }

    private func signIn() {
        do {
            try ReviewSettings.openSignIn(for: provider)
            problem = nil
        } catch {
            problem = error.localizedDescription
        }
    }
}

private struct VendorTile: View {
    let vendor: ReviewVendor
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                VendorIcon(vendor: vendor).frame(width: 22, height: 22)
                Text(vendor.displayName).font(.callout).lineLimit(1)
                Text(subtitle).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(selected ? Color.accentColor.opacity(0.15) : Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 1.5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(vendor.displayName)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var subtitle: String {
        switch vendor {
        case .anthropic, .openAI: "Login or API key"
        case .google: "API key"
        case .local: "LM Studio, Ollama…"
        }
    }
}

/// The vendor's mark, tinted like text. Local has no mark and uses a system symbol.
struct VendorIcon: View {
    let vendor: ReviewVendor

    var body: some View {
        if let image = Self.image(for: vendor) {
            Image(nsImage: image).resizable().scaledToFit()
        } else {
            Image(systemName: "desktopcomputer").resizable().scaledToFit()
        }
    }

    @MainActor private static var cache: [ReviewVendor: NSImage] = [:]

    @MainActor static func image(for vendor: ReviewVendor) -> NSImage? {
        if let cached = cache[vendor] { return cached }
        let name: String
        switch vendor {
        case .anthropic: name = "anthropic"
        case .openAI: name = "openai"
        case .google: name = "google"
        case .local: return nil
        }
        guard let url = AppResources.bundle.url(forResource: name, withExtension: "svg", subdirectory: "ProviderIcons"),
              let image = NSImage(contentsOf: url) else { return nil }
        image.isTemplate = true
        cache[vendor] = image
        return image
    }
}

/// The app, its developer and the people who contributed, as GitHub counts them.
/// Installs `fourchette`, the terminal version: a symlink to this app's executable in a folder already on PATH.
private struct CommandLineRow: View {
    @State private var installed = TerminalCommand.installedPath
    @State private var problem: String?

    var body: some View {
        LabeledContent("Terminal") {
            if let installed {
                Text("`fourchette` → \(installed)").textSelection(.enabled).foregroundStyle(.secondary)
            } else if TerminalCommand.canInstall {
                Button("Install the fourchette Command") {
                    do {
                        let link = try TerminalCommand.install()
                        installed = link
                        let folder = (link as NSString).deletingLastPathComponent
                        let onPath = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").contains { $0 == folder }
                        problem = onPath ? nil : "\(folder) isn't on your PATH yet: add it in your shell profile."
                    } catch {
                        problem = error.localizedDescription
                    }
                }
            } else {
                Text("Available from the installed app").foregroundStyle(.secondary)
            }
        }
        if let problem { Text(problem).font(.callout).foregroundStyle(.red).textSelection(.enabled) }
    }
}

enum TerminalCommand {
    struct NoFolder: Error, LocalizedError {
        let command: String
        var errorDescription: String? { "No writable folder on your PATH. Run this in a terminal: \(command)" }
    }

    /// Only from the app bundle: a development build's executable moves with every build.
    static var canInstall: Bool { Bundle.main.bundleURL.pathExtension == "app" }

    private static var executable: String { Bundle.main.executableURL?.resolvingSymlinksInPath().path ?? "" }

    /// The folders that usually hold user commands, in PATH order of preference.
    private static var folders: [String] {
        let path = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        let local = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin").path
        return ["/opt/homebrew/bin", "/usr/local/bin", local].filter { path.contains($0) || $0 == local }
    }

    /// Where `fourchette` already points to this app, if anywhere.
    static var installedPath: String? {
        folders.map { "\($0)/fourchette" }.first {
            (try? FileManager.default.destinationOfSymbolicLink(atPath: $0)).map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path } == executable
        }
    }

    static func install() throws -> String {
        let fm = FileManager.default
        guard let folder = folders.first(where: { fm.isWritableFile(atPath: $0) }) ?? folders.last else {
            throw NoFolder(command: "sudo ln -sf '\(executable)' /usr/local/bin/fourchette")
        }
        try fm.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let link = "\(folder)/fourchette"
        // Replaces only an older link to a Fourchette app, never someone else's `fourchette`.
        if let old = try? fm.destinationOfSymbolicLink(atPath: link), old.hasSuffix("/Contents/MacOS/Fourchette") { try fm.removeItem(atPath: link) }
        guard !fm.fileExists(atPath: link) else { throw NoFolder(command: "sudo ln -sf '\(executable)' \(link)") }
        try fm.createSymbolicLink(atPath: link, withDestinationPath: executable)
        return link
    }
}

private struct AboutSection: View {
    @State private var contributors: [Contributor]?
    @State private var failure: String?

    struct Contributor: Decodable, Identifiable {
        var id: String { login }
        let login: String
        let contributions: Int
        let htmlUrl: URL
        let type: String
    }

    static let repository = "dovatgabriel/fourchette"
    static let developer = (name: "Gabriel Dovat", login: "dovatgabriel")
    static let iconSize: CGFloat = 40

    var body: some View {
        Section("About") {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: Self.iconSize, height: Self.iconSize)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Fourchette").font(.headline)
                    Text(version).font(.callout).foregroundStyle(.secondary)
                }
            }
            LabeledContent("Developer") {
                Link("\(Self.developer.name) · @\(Self.developer.login)", destination: URL(string: "https://github.com/\(Self.developer.login)")!)
            }
            LabeledContent("Source code") {
                Link("github.com/\(Self.repository)", destination: URL(string: "https://github.com/\(Self.repository)")!)
            }
            CommandLineRow()
            VStack(alignment: .leading, spacing: 6) {
                Text("Contributors")
                if let contributors {
                    ForEach(contributors) { person in
                        HStack(spacing: 8) {
                            Avatar(name: person.login, email: person.login, size: 18)
                            Link(person.login, destination: person.htmlUrl)
                            Spacer(minLength: 0)
                            Text(person.contributions == 1 ? "1 commit" : "\(person.contributions) commits")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                    }
                } else if let failure {
                    Text(failure).font(.callout).foregroundStyle(.secondary)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
        }
        .task { await loadContributors() }
    }

    private var version: String {
        let info = Bundle.main.infoDictionary
        guard let short = info?["CFBundleShortVersionString"] as? String else { return "Development build" }
        return "Version \(short)" + ((info?["CFBundleVersion"] as? String).map { " (\($0))" } ?? "")
    }

    /// Public GitHub API, no token: well within its anonymous rate limit for a Settings window.
    private func loadContributors() async {
        guard contributors == nil else { return }
        do {
            var request = URLRequest(url: URL(string: "https://api.github.com/repos/\(Self.repository)/contributors")!)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                failure = "GitHub didn't list the contributors right now."
                return
            }
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            contributors = try decoder.decode([Contributor].self, from: data).filter { $0.type == "User" }
        } catch is CancellationError {
        } catch let error as URLError where error.code == .cancelled {
            // The view went away mid-request; the next appearance loads again.
        } catch {
            failure = "Couldn't reach GitHub to list the contributors."
        }
    }
}
