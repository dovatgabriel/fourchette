import Foundation
import GitKit

/// Accounts added with a personal access token, beside the CLI's own login: glab holds one account per host,
/// so a second one on the same host needs its own token. Tokens live in the Keychain, the list in UserDefaults,
/// and the account a repository acts as is remembered per project.
enum ForgeAccounts {
  struct Account: Codable, Hashable, Identifiable {
    let host: String
    let user: String

    var id: String { "\(host)/\(user)" }
    fileprivate var keychainKey: String { "forge:\(host):\(user)" }
  }

  enum AddError: Error, LocalizedError {
    case unknownHost, missingCLI(String), rejected

    var errorDescription: String? {
      switch self {
      case .unknownHost: "Only hosts with “github” or “gitlab” in their name are supported."
      case .missingCLI(let tool): "Install \(tool) first."
      case .rejected: "That token doesn't work on this host: check it and its api scope."
      }
    }
  }

  private static let listKey = "forgeAccounts"

  static var all: [Account] {
    get {
      guard let data = UserDefaults.standard.data(forKey: listKey) else { return [] }
      do {
        return try JSONDecoder().decode([Account].self, from: data)
      } catch {
        NSLog("forge accounts: unreadable list: \(error.localizedDescription)")
        return []
      }
    }
    set {
      do {
        UserDefaults.standard.set(try JSONEncoder().encode(newValue), forKey: listKey)
      } catch {
        NSLog("forge accounts: couldn't save the list: \(error.localizedDescription)")
      }
    }
  }

  static func provider(of host: String) -> CIClient.Provider? {
    host.contains("github") ? .github : host.contains("gitlab") ? .gitlab : nil
  }

  /// Checks the token by asking who it belongs to, then keeps it.
  static func add(host: String, token: String) async throws -> Account {
    let host = host.trimmingCharacters(in: .whitespaces).lowercased()
    guard let provider = provider(of: host) else { throw AddError.unknownHost }
    guard let client = CIClient.checking(provider, host: host, token: token) else { throw AddError.missingCLI(provider == .github ? "gh" : "glab") }
    let user: String
    do {
      user = try await client.viewer()
    } catch {
      NSLog("forge accounts: token check failed: \(error.localizedDescription)")
      throw AddError.rejected
    }
    let account = Account(host: host, user: user)
    try Keychain.save(token, for: account.keychainKey)
    all = all.filter { $0 != account } + [account]
    return account
  }

  static func remove(_ account: Account) throws {
    try Keychain.save("", for: account.keychainKey)
    all = all.filter { $0 != account }
  }

  private static func choiceKey(_ client: CIClient) -> String { "forgeAccount.\(client.host)/\(client.project)" }

  /// The account a repository acts as, nil for the CLI's own login.
  static func choice(for client: CIClient) -> Account? {
    let id = UserDefaults.standard.string(forKey: choiceKey(client))
    return all.first { $0.id == id && $0.host == client.host }
  }

  static func choose(_ account: Account?, for client: CIClient) {
    UserDefaults.standard.set(account?.id, forKey: choiceKey(client))
  }

  /// The client acting as the repository's chosen account; the CLI's login when none is chosen or its token is gone.
  static func apply(to client: CIClient) -> CIClient {
    guard let account = choice(for: client), let token = Keychain.read(account.keychainKey) else { return client }
    return client.signedIn(with: token)
  }
}
