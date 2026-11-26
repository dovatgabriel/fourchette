import Foundation

/// Review skills in Claude Code's layout (`skills/<name>/SKILL.md`): the repository's own, read on every review,
/// and the user's personal and plugin ones, one of which can be picked in Settings.
public enum ReviewSkills {
  public struct Skill: Sendable, Hashable {
    public let name: String
    public let file: URL
  }

  static let projectFolder = ".claude/skills"

  /// Only skills named after reviewing: a general skill would pull the model away from the review itself.
  static func skills(in folder: URL, prefix: String = "") -> [Skill] {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
    return names.filter { $0.localizedCaseInsensitiveContains("review") }.sorted()
      .map { Skill(name: prefix + $0, file: folder.appendingPathComponent($0).appendingPathComponent("SKILL.md")) }
      .filter { FileManager.default.fileExists(atPath: $0.file.path) }
  }

  /// `~/.claude/skills`, then the skills of every installed plugin not disabled in `~/.claude/settings.json`.
  public static func personal(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [Skill] {
    let claude = home.appendingPathComponent(".claude")
    return skills(in: claude.appendingPathComponent("skills"))
      + plugins(claude).flatMap { skills(in: $0.folder.appendingPathComponent("skills"), prefix: "\($0.name):") }
  }

  private struct Installed: Decodable {
    struct Entry: Decodable { let installPath: String }
    let plugins: [String: [Entry]]
  }

  private struct Settings: Decodable { let enabledPlugins: [String: Bool]? }

  static func plugins(_ claude: URL) -> [(name: String, folder: URL)] {
    let decoder = JSONDecoder()
    guard let data = try? Data(contentsOf: claude.appendingPathComponent("plugins/installed_plugins.json")),
      let installed = try? decoder.decode(Installed.self, from: data)
    else { return [] }
    let enabled = (try? Data(contentsOf: claude.appendingPathComponent("settings.json")))
      .flatMap { try? decoder.decode(Settings.self, from: $0) }?.enabledPlugins ?? [:]
    return installed.plugins.filter { enabled[$0.key] != false }.sorted { $0.key < $1.key }.compactMap { id, entries in
      entries.first.map { (String(id.prefix { $0 != "@" }), URL(fileURLWithPath: $0.installPath)) }
    }
  }

  /// A rule or skill file without its front matter, nil when missing or empty.
  static func instructions(in file: URL) -> String? {
    guard var text = try? String(contentsOf: file, encoding: .utf8) else { return nil }
    if text.hasPrefix("---\n"), let end = text.range(of: "\n---\n", range: text.index(text.startIndex, offsetBy: 3)..<text.endIndex) {
      text = String(text[end.upperBound...])
    }
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
  }
}
