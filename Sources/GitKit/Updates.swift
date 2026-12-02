import Foundation

/// The latest published release on GitHub, to tell the user a newer version exists. Nothing is installed:
/// the DMG opens in the browser and the user drags the app over the old one.
public struct AppRelease: Equatable, Sendable {
  public let version: String
  public let page: URL
  /// The DMG asset, nil when the release has none yet (the workflow is still uploading it).
  public let download: URL?
}

public enum Updates {
  public static let dmgName = "Fourchette.dmg"
  public static let caskName = "fourchette"

  /// Public API, no token: one call per launch is far below the anonymous rate limit.
  public static func latest(repository: String) async throws -> AppRelease {
    var request = URLRequest(url: URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!)
    request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
    let (data, response) = try await URLSession.shared.data(for: request)
    guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
    return try parse(data)
  }

  /// The version the Homebrew cask on `main` installs: it trails the release until its bump is merged.
  public static func latestCask(repository: String) async throws -> String {
    let url = URL(string: "https://raw.githubusercontent.com/\(repository)/main/Casks/\(caskName).rb")!
    let (data, response) = try await URLSession.shared.data(from: url)
    guard (response as? HTTPURLResponse)?.statusCode == 200, let version = caskVersion(String(decoding: data, as: UTF8.self))
    else { throw URLError(.badServerResponse) }
    return version
  }

  static func caskVersion(_ cask: String) -> String? {
    cask.firstMatch(of: /\n\s*version "([^"]+)"/).map { String($0.1) }
  }

  private struct Release: Decodable {
    struct Asset: Decodable {
      let name: String
      let browserDownloadUrl: URL
    }
    let tagName: String
    let htmlUrl: URL
    let assets: [Asset]
  }

  static func parse(_ data: Data) throws -> AppRelease {
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    let release = try decoder.decode(Release.self, from: data)
    return AppRelease(
      version: release.tagName.hasPrefix("v") ? String(release.tagName.dropFirst()) : release.tagName, page: release.htmlUrl,
      download: release.assets.first { $0.name == dmgName }?.browserDownloadUrl)
  }

  /// "0.10.0" is newer than "0.9.1"; a missing part counts as 0, so "1.0" equals "1.0.0".
  public static func isNewer(_ candidate: String, than current: String) -> Bool {
    let a = candidate.split(separator: ".").map { Int($0) ?? 0 }, b = current.split(separator: ".").map { Int($0) ?? 0 }
    for i in 0..<max(a.count, b.count) where (i < a.count ? a[i] : 0) != (i < b.count ? b[i] : 0) {
      return (i < a.count ? a[i] : 0) > (i < b.count ? b[i] : 0)
    }
    return false
  }
}
