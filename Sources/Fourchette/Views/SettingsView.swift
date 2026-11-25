import AppKit
import GitKit
import SwiftUI

/// ⌘, window.
struct SettingsView: View {
    @Environment(AppModel.self) private var model

    static let width: CGFloat = 540

    var body: some View {
        @Bindable var model = model
        Form {
            ReviewSettingsSection()
            Section("Continuous Integration") {
                Toggle("Show pipelines and pull/merge requests", isOn: $model.ciEnabled)
                Text("Uses the gh (GitHub) or glab (GitLab) command-line tool you're logged into; no token is stored. Checks every 10 seconds while a pipeline runs, every minute otherwise, and not while Fourchette is in the background.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: Self.width)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// One tile per vendor, then login or API key, then the model, key or server address, and where the code goes.
private struct ReviewSettingsSection: View {
    @AppStorage(ReviewSettings.providerKey) private var provider = ReviewProvider.claudeCode
    @State private var model = ""
    @State private var key = ""
    @State private var address = ""
    @State private var localModels: [String] = []
    @State private var localError: String?
    @State private var keyError: String?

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

            HStack {
                TextField("Model", text: $model, prompt: Text(modelPrompt))
                    .onSubmit(saveModel)
                    .onChange(of: model) { saveModel() }
                Menu {
                    ForEach(choices, id: \.self) { name in Button(name) { model = name } }
                } label: {
                    Image(systemName: "chevron.down")
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .disabled(choices.isEmpty)
            }
            if provider.needsKey {
                SecureField("API key", text: $key, prompt: Text("Paste your \(provider.vendor.displayName) key"))
                    .onChange(of: key) { saveKey() }
                if let keyError { Text(keyError).font(.callout).foregroundStyle(.red) }
            }
            if provider.isLocal {
                TextField("Server", text: $address, prompt: Text(provider.defaultBaseURL ?? ""))
                    .onSubmit { Task { await loadLocalModels() } }
                    .onChange(of: address) { UserDefaults.standard.set(address, forKey: ReviewSettings.baseURLKey(provider)) }
                if let localError { Text(localError).font(.callout).foregroundStyle(.secondary) }
            }
            Text(provider.privacyNote).font(.callout).foregroundStyle(.secondary)
        }
        .task(id: provider) { await load() }
    }

    private var choices: [String] { provider.isLocal ? localModels : provider.suggestedModels }

    private var modelPrompt: String {
        if provider.allowsDefaultModel { return "Codex's default model" }
        return provider.isLocal ? "Pick a model the server offers" : "Model name"
    }

    private func load() async {
        model = ReviewSettings.model(for: provider)
        key = provider.needsKey ? Keychain.read(provider.rawValue) ?? "" : ""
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
        UserDefaults.standard.set(model.trimmingCharacters(in: .whitespaces), forKey: ReviewSettings.modelKey(provider))
    }

    private func saveKey() {
        do {
            try Keychain.save(key.trimmingCharacters(in: .whitespacesAndNewlines), for: provider.rawValue)
            keyError = nil
        } catch {
            keyError = error.localizedDescription
        }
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
