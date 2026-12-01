import AppKit
import GitKit
import Security

/// Which provider and model reviews use, per-provider server addresses, and API keys (in the Keychain).
@MainActor
enum ReviewSettings {
  static let providerKey = "reviewProvider"

  static var provider: ReviewProvider {
    get { UserDefaults.standard.string(forKey: providerKey).flatMap(ReviewProvider.init(rawValue:)) ?? .claudeCode }
    set { UserDefaults.standard.set(newValue.rawValue, forKey: providerKey) }
  }

  static let skillKey = "reviewSkill"

  /// A personal or plugin review skill (its SKILL.md path) applied on top of the project's own, nil for none.
  static var skill: URL? {
    UserDefaults.standard.string(forKey: skillKey).flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
  }

  static func modelKey(_ provider: ReviewProvider) -> String { "reviewModel.\(provider.rawValue)" }
  static func baseURLKey(_ provider: ReviewProvider) -> String { "reviewBaseURL.\(provider.rawValue)" }

  static func model(for provider: ReviewProvider) -> String {
    UserDefaults.standard.string(forKey: modelKey(provider)) ?? provider.defaultModel ?? ""
  }

  static func baseURL(for provider: ReviewProvider) -> URL? {
    let stored = UserDefaults.standard.string(forKey: baseURLKey(provider)) ?? ""
    return URL(string: stored.isEmpty ? provider.defaultBaseURL ?? "" : stored)
  }

  /// The reviewer for the chosen provider, or the reason it can't run yet.
  static func reviewer() -> Result<(any Reviewer, model: String), ReviewSetupError> {
    let provider = provider
    let model = model(for: provider)
    guard !model.isEmpty || provider.allowsDefaultModel else { return .failure(.noModel(provider.displayName)) }
    switch provider {
    case .claudeCode:
      guard let claude = ClaudeReviewer.find() else { return .failure(.notInstalled(provider.displayName)) }
      return .success((claude, model))
    case .codex:
      guard let codex = CodexReviewer.find() else { return .failure(.notInstalled(provider.displayName)) }
      return .success((codex, model))
    default:
      guard let url = baseURL(for: provider) else { return .failure(.badAddress(provider.displayName)) }
      return .success((APIReviewer(provider: provider, baseURL: url, key: Keychain.read(provider.rawValue)), model))
    }
  }

  /// A Terminal window running the CLI's sign-in, through a throwaway .command file: no Automation permission needed.
  static func openSignIn(for provider: ReviewProvider) throws {
    guard let command = provider.cli?.signIn else { return }
    try openInTerminal(command)
  }

  /// Set by the terminal version, which runs the command right where it is instead of opening Terminal.
  static var commandRunner: ((String) throws -> Void)?

  static func openInTerminal(_ command: String) throws {
    if let commandRunner { return try commandRunner(command) }
    let script = FileManager.default.temporaryDirectory.appendingPathComponent("fourchette-sign-in-\(UUID().uuidString).command")
    try "#!/bin/zsh -l\n\(command)\n".write(to: script, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
    NSWorkspace.shared.open(script)
  }
}

enum ReviewSetupError: Error, LocalizedError {
  case noModel(String), notInstalled(String), badAddress(String)

  var errorDescription: String? {
    switch self {
    case .noModel(let provider): "Pick a \(provider) model in Settings (⌘,)."
    case .notInstalled(let tool): ReviewError.notInstalled(tool).localizedDescription
    case .badAddress(let provider): "The \(provider) address in Settings isn't a valid URL."
    }
  }
}

/// API keys and forge tokens as generic passwords in the login Keychain, one per provider or account.
enum Keychain {
  static let service = "ch.gabrieldovat.fourchette.review"

  struct Failure: Error, LocalizedError {
    let status: OSStatus
    var errorDescription: String? {
      "Keychain error \(status): \(SecCopyErrorMessageString(status, nil) as String? ?? "unknown")"
    }
  }

  private static func query(_ account: String) -> [String: Any] {
    [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
  }

  /// Whether a value is saved, without reading it: only reading the secret asks the user (for builds signed
  /// differently from the one that saved it), so checks that run on their own use this.
  static func contains(_ account: String) -> Bool {
    var q = query(account)
    q[kSecReturnAttributes as String] = true
    q[kSecMatchLimit as String] = kSecMatchLimitOne
    var item: CFTypeRef?
    let status = SecItemCopyMatching(q as CFDictionary, &item)
    if status != errSecSuccess && status != errSecItemNotFound { NSLog("keychain: lookup failed with status \(status)") }
    return status == errSecSuccess
  }

  static func read(_ account: String) -> String? {
    var q = query(account)
    q[kSecReturnData as String] = true
    q[kSecMatchLimit as String] = kSecMatchLimitOne
    var item: CFTypeRef?
    let status = SecItemCopyMatching(q as CFDictionary, &item)
    guard status == errSecSuccess, let data = item as? Data else {
      if status != errSecItemNotFound { NSLog("keychain: read failed with status \(status)") }
      return nil
    }
    return String(decoding: data, as: UTF8.self)
  }

  /// An empty value removes the key. A new value replaces the old one in place, so a failed save keeps the old key.
  static func save(_ value: String, for account: String) throws {
    guard !value.isEmpty else {
      let deleted = SecItemDelete(query(account) as CFDictionary)
      guard deleted == errSecSuccess || deleted == errSecItemNotFound else { throw Failure(status: deleted) }
      return
    }
    let data = Data(value.utf8)
    let updated = SecItemUpdate(query(account) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
    if updated == errSecSuccess { return }
    guard updated == errSecItemNotFound else { throw Failure(status: updated) }
    var q = query(account)
    q[kSecValueData as String] = data
    q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
    let added = SecItemAdd(q as CFDictionary, nil)
    guard added == errSecSuccess else { throw Failure(status: added) }
  }
}
