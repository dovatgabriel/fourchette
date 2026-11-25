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

/// Provider grid, then that provider's model, key or server address, and where the code goes.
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
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                ForEach(ReviewProvider.allCases, id: \.self) { p in
                    ProviderTile(provider: p, selected: p == provider) { provider = p }
                }
            }
            .padding(.vertical, 4)

            HStack {
                TextField("Model", text: $model, prompt: Text(provider.isLocal ? "Pick an installed model" : "Model name"))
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
                SecureField("API key", text: $key, prompt: Text("Paste your \(provider.displayName) key"))
                    .onChange(of: key) { saveKey() }
                if let keyError { Text(keyError).font(.callout).foregroundStyle(.red) }
            }
            if provider.isLocal {
                TextField("Server", text: $address, prompt: Text(provider.defaultBaseURL ?? ""))
                    .onSubmit { Task { await loadLocalModels() } }
                    .onChange(of: address) { UserDefaults.standard.set(address, forKey: ReviewSettings.baseURLKey(provider)) }
                if let localError { Text(localError).font(.callout).foregroundStyle(.secondary) }
            }
            Text(note).font(.callout).foregroundStyle(.secondary)
        }
        .task(id: provider) { await load() }
    }

    private var choices: [String] { provider.isLocal ? localModels : provider.suggestedModels }

    private var note: String {
        let keyNote = provider.needsKey ? " The key is stored in your macOS Keychain." : ""
        let toolsNote = provider == .claudeCode ? " It can also read related files of the repository; other providers only see the diff and the changed files." : ""
        return provider.privacyNote + keyNote + toolsNote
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
            localModels = try await APIReviewer.localModels(provider, baseURL: url)
            localError = localModels.isEmpty ? "No model installed in \(provider.displayName) yet." : nil
            if model.isEmpty, let first = localModels.first { model = first }
        } catch {
            localModels = []
            localError = "\(provider.displayName) isn't answering at \(url.absoluteString). Start it, then reopen Settings."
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

private struct ProviderTile: View {
    let provider: ReviewProvider
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                ProviderIcon(provider: provider).frame(width: 22, height: 22)
                Text(provider.displayName).font(.callout).lineLimit(1)
                Text(provider.isLocal ? "Local" : provider.needsKey ? "API key" : "Signed-in CLI")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(selected ? Color.accentColor.opacity(0.15) : Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 1.5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(provider.displayName)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// The provider's mark, tinted like text. LM Studio has no bundled mark and uses a system symbol.
struct ProviderIcon: View {
    let provider: ReviewProvider

    var body: some View {
        if let image = Self.image(for: provider) {
            Image(nsImage: image).resizable().scaledToFit()
        } else {
            Image(systemName: "desktopcomputer").resizable().scaledToFit()
        }
    }

    @MainActor private static var cache: [ReviewProvider: NSImage] = [:]

    @MainActor static func image(for provider: ReviewProvider) -> NSImage? {
        if let cached = cache[provider] { return cached }
        let name: String
        switch provider {
        case .claudeCode, .anthropic: name = "anthropic"
        case .openAI: name = "openai"
        case .gemini: name = "google"
        case .ollama: name = "ollama"
        case .lmStudio: return nil
        }
        guard let url = AppResources.bundle.url(forResource: name, withExtension: "svg", subdirectory: "ProviderIcons"),
              let image = NSImage(contentsOf: url) else { return nil }
        image.isTemplate = true
        cache[provider] = image
        return image
    }
}
