import Foundation
import GitKit

/// Accounts beside the CLI's own login, any number per host: `gh` and `glab` keep one login per host, so each extra
/// account gets a CLI configuration directory of its own (signed in through the CLI's browser flow), or a pasted token
/// kept in the Keychain. A repository uses the account it was given, else the first one that can see its project.
enum ForgeAccounts {
  struct Account: Codable, Hashable, Identifiable {
    let host: String
    let user: String
    /// Set for a browser login: the CLI's configuration directory for this account. nil: a token in the Keychain.
    var configDir: String?

    var id: String { "\(host)/\(user)" }
    fileprivate var keychainKey: String { "forge:\(host):\(user)" }
  }

  /// A browser login started in Terminal and not finished yet.
  struct Pending: Codable, Hashable, Identifiable {
    let host: String
    let configDir: String
    var id: String { configDir }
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
  private static let pendingKey = "forgeAccountsPending"

  static var all: [Account] {
    get { load([Account].self, listKey) ?? [] }
    set { save(newValue, listKey) }
  }

  static var pending: [Pending] {
    get { load([Pending].self, pendingKey) ?? [] }
    set { save(newValue, pendingKey) }
  }

  static func provider(of host: String) -> CIClient.Provider? {
    host.contains("github") ? .github : host.contains("gitlab") ? .gitlab : nil
  }

  private static func tool(_ provider: CIClient.Provider) -> String { provider == .github ? "gh" : "glab" }

  // MARK: browser login

  /// Opens Terminal on the CLI's browser login, into a fresh configuration directory. SSH for git, so the login
  /// doesn't set itself up as the machine's git credential helper; plaintext storage in that directory, because the
  /// macOS keyring entry is per host and would overwrite the default login's token.
  @MainActor static func startLogin(host: String) throws {
    let host = host.trimmingCharacters(in: .whitespaces).lowercased()
    guard let provider = provider(of: host) else { throw AddError.unknownHost }
    guard ForgeLogin.isInstalled(provider) else { throw AddError.missingCLI(tool(provider)) }
    let dir = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
      .appendingPathComponent("Fourchette/Accounts/\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let login =
      provider == .github
      ? "GH_CONFIG_DIR='\(dir.path)' gh auth login --hostname \(host) --web --git-protocol ssh --skip-ssh-key --insecure-storage"
      : "GLAB_CONFIG_DIR='\(dir.path)' glab auth login --hostname \(host) --web --git-protocol ssh --insecure-storage"
    pending.append(Pending(host: host, configDir: dir.path))
    try ReviewSettings.openInTerminal(login)
  }

  /// Turns finished browser logins into accounts. Unfinished ones stay pending until cancelled.
  /// A login counts once its directory holds a token: before that, glab still answers with the keyring's login.
  static func completePending() async {
    for login in pending {
      guard let provider = provider(of: login.host), holdsToken(login.configDir, provider),
        let user = await ForgeLogin.logins(provider, configDir: login.configDir).first(where: { $0.host == login.host })?.user
      else { continue }
      let account = Account(host: login.host, user: user, configDir: login.configDir)
      if let old = all.first(where: { $0.id == account.id && $0.configDir != account.configDir }) { forget(old) }
      all = all.filter { $0.id != account.id } + [account]
      pending = pending.filter { $0 != login }
    }
  }

  private static func holdsToken(_ dir: String, _ provider: CIClient.Provider) -> Bool {
    let file = URL(fileURLWithPath: dir).appendingPathComponent(provider == .github ? "hosts.yml" : "config.yml")
    guard FileManager.default.fileExists(atPath: file.path) else { return false }
    let text: String
    do {
      text = try String(contentsOf: file, encoding: .utf8)
    } catch {
      NSLog("forge accounts: unreadable \(file.path): \(error.localizedDescription)")
      return false
    }
    return text.range(of: provider == .github ? #"oauth_token: \S+"# : #"\n\s+token: \S+"#, options: .regularExpression) != nil
  }

  static func cancel(_ login: Pending) {
    removeDirectory(login.configDir)
    pending = pending.filter { $0 != login }
  }

  // MARK: token

  /// Checks the token by asking who it belongs to, then keeps it.
  static func add(host: String, token: String) async throws -> Account {
    let host = host.trimmingCharacters(in: .whitespaces).lowercased()
    guard let provider = provider(of: host) else { throw AddError.unknownHost }
    guard let client = CIClient.checking(provider, host: host, token: token) else { throw AddError.missingCLI(tool(provider)) }
    let user: String
    do {
      user = try await client.viewer()
    } catch {
      NSLog("forge accounts: token check failed: \(error.localizedDescription)")
      throw AddError.rejected
    }
    let account = Account(host: host, user: user)
    try Keychain.save(token, for: account.keychainKey)
    all = all.filter { $0.id != account.id } + [account]
    return account
  }

  static func remove(_ account: Account) throws {
    if account.configDir == nil { try Keychain.save("", for: account.keychainKey) }
    forget(account)
  }

  private static func forget(_ account: Account) {
    if let dir = account.configDir { removeDirectory(dir) }
    all = all.filter { $0 != account }
  }

  // MARK: per repository

  private static func choiceKey(_ client: CIClient) -> String { "forgeAccount.\(client.host)/\(client.project)" }

  /// The account a repository acts as, nil for the CLI's own login.
  static func choice(for client: CIClient) -> Account? {
    let id = UserDefaults.standard.string(forKey: choiceKey(client))
    return all.first { $0.id == id && $0.host == client.host }
  }

  /// nil picks the CLI's own login on purpose, which `pick` then keeps instead of looking for another account.
  static func choose(_ account: Account?, for client: CIClient) {
    UserDefaults.standard.set(account?.id ?? "", forKey: choiceKey(client))
  }

  /// The client acting as `account`; the CLI's login when nil or when its token is gone.
  static func signedIn(_ client: CIClient, as account: Account?) -> CIClient {
    guard let account else { return client }
    if let dir = account.configDir { return client.signedIn(configDir: dir) }
    guard let token = Keychain.read(account.keychainKey) else { return client }
    return client.signedIn(token: token)
  }

  /// The repository's chosen account. With none chosen, the CLI's login if it can see the project, else the first
  /// account that can, remembered for next time. One request at most when the default login works.
  static func pick(for client: CIClient) async -> CIClient {
    if UserDefaults.standard.string(forKey: choiceKey(client)) != nil { return signedIn(client, as: choice(for: client)) }
    let others = all.filter { $0.host == client.host }
    guard !others.isEmpty, !(await client.canSeeProject()) else { return client }
    for account in others {
      let candidate = signedIn(client, as: account)
      if await candidate.canSeeProject() {
        choose(account, for: client)
        return candidate
      }
    }
    return client
  }

  // MARK: storage

  private static func load<T: Decodable>(_ type: T.Type, _ key: String) -> T? {
    guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
    do {
      return try JSONDecoder().decode(type, from: data)
    } catch {
      NSLog("forge accounts: unreadable \(key): \(error.localizedDescription)")
      return nil
    }
  }

  private static func save<T: Encodable>(_ value: T, _ key: String) {
    do {
      UserDefaults.standard.set(try JSONEncoder().encode(value), forKey: key)
    } catch {
      NSLog("forge accounts: couldn't save \(key): \(error.localizedDescription)")
    }
  }

  private static func removeDirectory(_ path: String) {
    guard FileManager.default.fileExists(atPath: path) else { return }
    do {
      try FileManager.default.removeItem(atPath: path)
    } catch {
      NSLog("forge accounts: couldn't remove \(path): \(error.localizedDescription)")
    }
  }
}
