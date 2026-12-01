import Foundation
import GitKit
import Observation

/// The providers this Mac can review with right now, and their models: CLIs installed and signed in,
/// API keys present in the Keychain, local servers that answer.
@MainActor @Observable
final class ReviewCatalog {
  static let shared = ReviewCatalog()

  struct Entry: Identifiable {
    var id: ReviewProvider { provider }
    let provider: ReviewProvider
    /// "" stands for the CLI's own default model.
    let models: [String]
  }

  private(set) var entries: [Entry] = []
  private(set) var isLoading = false
  private var loading: Task<Void, Never>?
  private var stale = false

  /// Owned here, not by a view: SwiftUI cancels view tasks when it rebuilds them, which would abort the server probes.
  /// A refresh asked for while one runs is queued once, so a key saved meanwhile is still picked up.
  func refresh() {
    guard loading == nil else {
      stale = true
      return
    }
    isLoading = true
    loading = Task {
      repeat {
        stale = false
        var found: [Entry] = []
        for provider in ReviewProvider.allCases {
          if let models = await models(for: provider), !models.isEmpty { found.append(Entry(provider: provider, models: models)) }
        }
        entries = found
      } while stale
      isLoading = false
      loading = nil
    }
  }

  /// nil when the provider can't be used on this Mac yet.
  private func models(for provider: ReviewProvider) async -> [String]? {
    if provider.cli != nil {
      guard await ReviewCLI.status(of: provider) == .signedIn else { return nil }
      return provider.allowsDefaultModel ? [""] : provider.suggestedModels
    }
    // Presence only: reading the key here would ask for the Keychain password on every refresh.
    if provider.needsKey { return Keychain.contains(provider.rawValue) ? provider.suggestedModels : nil }
    guard let url = ReviewSettings.baseURL(for: provider) else { return nil }
    do {
      return try await APIReviewer.localModels(baseURL: url)
    } catch {
      return nil  // no local server running: nothing to offer, not an error
    }
  }

  static func label(_ model: String) -> String { model.isEmpty ? "Default model" : model }
}
