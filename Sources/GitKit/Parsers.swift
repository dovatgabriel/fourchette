import Foundation

/// Pure parsers for git's machine-readable outputs. No process access here, so they are tested with fixtures.
public enum GitParse {
  // MARK: log

  /// Fields separated by 0x1F, records by 0x1E. Subjects never contain newlines, so these bytes never collide in practice.
  public static let logFormat = "%H%x1f%P%x1f%an%x1f%ae%x1f%at%x1f%D%x1f%s%x1e"

  public static func log(_ output: String) throws -> [Commit] {
    try output.split(separator: "\u{1e}", omittingEmptySubsequences: true).compactMap { record in
      let r = record.drop { $0 == "\n" }  // git puts a newline between records
      if r.isEmpty { return nil }
      let f = r.split(separator: "\u{1f}", omittingEmptySubsequences: false)
      guard f.count == 7, let ts = TimeInterval(f[4]) else {
        throw GitError.parse("log record: \(r.prefix(80))")
      }
      return Commit(
        sha: String(f[0]),
        parents: f[1].split(separator: " ").map(String.init),
        authorName: String(f[2]),
        authorEmail: String(f[3]),
        authorDate: Date(timeIntervalSince1970: ts),
        subject: String(f[6]),
        refs: f[5].isEmpty ? [] : f[5].components(separatedBy: ", ")
      )
    }
  }

  // MARK: show (detail)

  public static let detailFormat = "%H%x00%P%x00%an%x00%ae%x00%at%x00%cn%x00%ce%x00%ct%x00%B"

  public static func detail(_ output: String) throws -> CommitDetail {
    let f = output.split(separator: "\0", maxSplits: 8, omittingEmptySubsequences: false)
    guard f.count == 9, let at = TimeInterval(f[4]), let ct = TimeInterval(f[7]) else {
      throw GitError.parse("commit detail")
    }
    return CommitDetail(
      sha: String(f[0]), parents: f[1].split(separator: " ").map(String.init),
      authorName: String(f[2]), authorEmail: String(f[3]),
      authorDate: Date(timeIntervalSince1970: at),
      committerName: String(f[5]), committerEmail: String(f[6]),
      committerDate: Date(timeIntervalSince1970: ct),
      message: f[8].trimmingCharacters(in: .whitespacesAndNewlines)
    )
  }

  // MARK: refs

  public static let refFormat =
    "%(refname)%00%(objectname)%00%(*objectname)%00%(HEAD)%00%(upstream:short)%00%(upstream:track,nobracket)"

  public static func refs(_ output: String) -> (branches: [Branch], remotes: [Remote], tags: [Tag])
  {
    var branches: [Branch] = []
    var remoteBranches: [String: [Branch]] = [:]
    var tags: [Tag] = []
    for line in output.split(separator: "\n") {
      let f = line.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
      guard f.count == 6 else { continue }
      let ref = f[0]
      if ref.hasPrefix("refs/heads/") {
        let (ahead, behind) = track(f[5])
        branches.append(
          Branch(
            fullName: ref, name: String(ref.dropFirst(11)), sha: f[1], isRemote: false,
            isHead: f[3] == "*", upstream: f[4].isEmpty ? nil : f[4], ahead: ahead, behind: behind))
      } else if ref.hasPrefix("refs/remotes/") {
        let name = String(ref.dropFirst(13))
        if name.hasSuffix("/HEAD") { continue }
        let remote = String(name.prefix { $0 != "/" })
        remoteBranches[remote, default: []].append(
          Branch(
            fullName: ref, name: name, sha: f[1], isRemote: true,
            isHead: false, upstream: nil, ahead: 0, behind: 0))
      } else if ref.hasPrefix("refs/tags/") {
        tags.append(Tag(name: String(ref.dropFirst(10)), sha: f[2].isEmpty ? f[1] : f[2]))
      }
    }
    let remotes = remoteBranches.keys.sorted().map {
      Remote(name: $0, branches: remoteBranches[$0]!)
    }
    return (branches, remotes, tags)
  }

  /// "ahead 2, behind 3" / "gone" / "".
  static func track(_ s: String) -> (Int, Int) {
    var ahead = 0
    var behind = 0
    for part in s.components(separatedBy: ", ") {
      let kv = part.split(separator: " ")
      guard kv.count == 2, let n = Int(kv[1]) else { continue }
      if kv[0] == "ahead" { ahead = n } else if kv[0] == "behind" { behind = n }
    }
    return (ahead, behind)
  }

  // MARK: stash

  public static let stashFormat = "%H%x1f%gd%x1f%ct%x1f%s"

  public static func stashes(_ output: String) -> [Stash] {
    output.split(separator: "\n").compactMap { line in
      let f = line.split(separator: "\u{1f}", maxSplits: 3, omittingEmptySubsequences: false)
      guard f.count == 4, let ts = TimeInterval(f[2]) else { return nil }
      return Stash(
        sha: String(f[0]), ref: String(f[1]), message: String(f[3]),
        date: Date(timeIntervalSince1970: ts))
    }
  }

  // MARK: status --porcelain=v2 -z --branch

  public static func status(_ output: String) throws -> WorkingTreeStatus {
    var st = WorkingTreeStatus()
    var tokens = output.split(separator: "\0", omittingEmptySubsequences: true)[...]
    func kind(_ c: Character) -> FileChange.Kind? { c == "." ? nil : FileChange.Kind(rawValue: c) }

    while let tok = tokens.popFirst() {
      switch tok.first {
      case "#":
        let parts = tok.split(separator: " ", maxSplits: 2)
        guard parts.count == 3 else { continue }
        let value = String(parts[2])
        switch parts[1] {
        case "branch.oid": st.headSHA = value == "(initial)" ? nil : value
        case "branch.head": st.branch = value == "(detached)" ? nil : value
        case "branch.upstream": st.upstream = value
        case "branch.ab":
          let ab = value.split(separator: " ")
          if ab.count == 2 {
            st.ahead = Int(ab[0].dropFirst()) ?? 0
            st.behind = Int(ab[1].dropFirst()) ?? 0
          }
        default: break
        }
      case "1":
        // 1 XY sub mH mI mW hH hI path
        let p = tok.split(separator: " ", maxSplits: 8)
        guard p.count == 9 else { throw GitError.parse("status: \(tok)") }
        let xy = Array(p[1])
        st.entries.append(
          StatusEntry(path: String(p[8]), oldPath: nil, staged: kind(xy[0]), unstaged: kind(xy[1])))
      case "2":
        // 2 XY sub mH mI mW hH hI Xscore path \0 origPath
        let p = tok.split(separator: " ", maxSplits: 9)
        guard p.count == 10, let orig = tokens.popFirst() else {
          throw GitError.parse("status: \(tok)")
        }
        let xy = Array(p[1])
        st.entries.append(
          StatusEntry(
            path: String(p[9]), oldPath: String(orig), staged: kind(xy[0]), unstaged: kind(xy[1])))
      case "u":
        // u XY sub m1 m2 m3 mW h1 h2 h3 path
        let p = tok.split(separator: " ", maxSplits: 10)
        guard p.count == 11 else { throw GitError.parse("status: \(tok)") }
        st.entries.append(
          StatusEntry(path: String(p[10]), oldPath: nil, staged: .unmerged, unstaged: .unmerged))
      case "?":
        st.entries.append(
          StatusEntry(
            path: String(tok.dropFirst(2)), oldPath: nil, staged: nil, unstaged: .untracked))
      default:
        break  // "!" ignored files
      }
    }
    return st
  }

  // MARK: blame --line-porcelain

  /// Each line is a header block ("<sha> <orig> <final> …", "author …", "author-time …") then "\t<text>".
  public static func blame(_ output: String) -> [BlameLine] {
    var result: [BlameLine] = []
    var sha = "", author = "", time: TimeInterval = 0, number = 0
    // Raw LF split keeps CRLF lines' "\r" in the text, like diffs.
    for raw in output.utf8.split(separator: 10, omittingEmptySubsequences: false) {
      let line = Substring(raw)
      if line.hasPrefix("\t") {
        result.append(
          BlameLine(sha: sha, author: author, date: Date(timeIntervalSince1970: time), line: number, text: String(line.dropFirst())))
      } else if line.hasPrefix("author ") {
        author = String(line.dropFirst(7))
      } else if line.hasPrefix("author-time ") {
        time = TimeInterval(line.dropFirst(12)) ?? 0
      } else {
        let parts = line.split(separator: " ")
        if parts.count >= 3, parts[0].count >= 40, parts[0].allSatisfy(\.isHexDigit) {
          sha = String(parts[0])
          number = Int(parts[2]) ?? 0
        }
      }
    }
    return result
  }

  // MARK: unified diff

  public static func diff(_ output: String) -> [FileDiff] {
    var files: [FileDiff] = []
    // Split on raw LF bytes: Swift treats "\r\n" as one Character, so a String split would miss CRLF lines.
    let lines = output.utf8.split(separator: 10, omittingEmptySubsequences: false).map {
      Substring($0)
    }
    var i = 0
    while i < lines.count {
      guard lines[i].hasPrefix("diff --git ") else {
        i += 1
        continue
      }
      var oldPath: String?
      var newPath: String?
      var kind = FileChange.Kind.modified
      var binary = false
      var hunks: [DiffHunk] = []
      // Fallback paths from the header, used when there are no ---/+++ lines (binary, pure rename, mode change).
      let headerPaths = parseGitHeader(lines[i])
      i += 1
      while i < lines.count, !lines[i].hasPrefix("diff --git ") {
        let l = lines[i]
        if l.hasPrefix("@@") {
          let (hunk, next) = parseHunk(lines, at: i)
          if let hunk { hunks.append(hunk) }
          i = next
          continue
        }
        if l.hasPrefix("new file mode") {
          kind = .added
        } else if l.hasPrefix("deleted file mode") {
          kind = .deleted
        } else if l.hasPrefix("rename from ") {
          oldPath = String(l.dropFirst(12))
          kind = .renamed
        } else if l.hasPrefix("rename to ") {
          newPath = String(l.dropFirst(10))
        } else if l.hasPrefix("copy from ") {
          oldPath = String(l.dropFirst(10))
          kind = .copied
        } else if l.hasPrefix("copy to ") {
          newPath = String(l.dropFirst(8))
        } else if l.hasPrefix("Binary files ") || l == "GIT binary patch" {
          binary = true
        } else if l.hasPrefix("--- ") {
          if l != "--- /dev/null" { oldPath = oldPath ?? stripPrefix(l.dropFirst(4)) }
        } else if l.hasPrefix("+++ ") {
          if l != "+++ /dev/null" { newPath = stripPrefix(l.dropFirst(4)) }
        }
        i += 1
      }
      let path = newPath ?? (kind == .deleted ? oldPath : nil) ?? headerPaths.new
      files.append(
        FileDiff(
          change: FileChange(
            path: path,
            oldPath: (kind == .renamed || kind == .copied) ? (oldPath ?? headerPaths.old) : nil,
            kind: kind),
          isBinary: binary, hunks: hunks))
    }
    return files
  }

  private static func stripPrefix(_ s: Substring) -> String {
    // Diffs are requested with the default a/ b/ prefixes; strip them (and a trailing tab git adds for paths with spaces).
    var p = s.hasSuffix("\t") ? s.dropLast() : s
    if p.hasPrefix("a/") || p.hasPrefix("b/") { p = p.dropFirst(2) }
    return String(p)
  }

  /// "diff --git a/x b/x". shortcut: assumes no " b/" inside paths, upgrade to -z raw output if that ever matters.
  private static func parseGitHeader(_ line: Substring) -> (old: String, new: String) {
    let rest = line.dropFirst("diff --git ".count)
    guard let r = rest.range(of: " b/") else { return (String(rest), String(rest)) }
    return (stripPrefix(rest[..<r.lowerBound]), String(rest[r.upperBound...]))
  }

  private static func parseHunk(_ lines: [Substring], at start: Int) -> (DiffHunk?, Int) {
    let header = lines[start]
    // @@ -a,b +c,d @@ section
    let scanner = Scanner(string: String(header))
    scanner.charactersToBeSkipped = nil
    guard scanner.scanString("@@ -") != nil, let a = scanner.scanInt() else {
      return (nil, start + 1)
    }
    let b = scanner.scanString(",") != nil ? (scanner.scanInt() ?? 1) : 1
    guard scanner.scanString(" +") != nil, let c = scanner.scanInt() else {
      return (nil, start + 1)
    }
    let d = scanner.scanString(",") != nil ? (scanner.scanInt() ?? 1) : 1

    var out: [DiffLine] = []
    var old = a
    var new = c
    var i = start + 1
    var remainingOld = b
    var remainingNew = d
    while i < lines.count, remainingOld > 0 || remainingNew > 0 || lines[i].hasPrefix("\\") {
      let l = lines[i]
      let text = String(l.dropFirst())
      switch l.first {
      case "+":
        out.append(DiffLine(kind: .added, text: text, oldLine: nil, newLine: new))
        new += 1
        remainingNew -= 1
      case "-":
        out.append(DiffLine(kind: .removed, text: text, oldLine: old, newLine: nil))
        old += 1
        remainingOld -= 1
      case "\\": out.append(DiffLine(kind: .noNewline, text: text, oldLine: nil, newLine: nil))
      case " ", nil:
        out.append(DiffLine(kind: .context, text: text, oldLine: old, newLine: new))
        old += 1
        new += 1
        remainingOld -= 1
        remainingNew -= 1
      default:
        return (
          DiffHunk(
            header: String(header), oldStart: a, oldCount: b, newStart: c, newCount: d, lines: out),
          i
        )
      }
      i += 1
    }
    return (
      DiffHunk(
        header: String(header), oldStart: a, oldCount: b, newStart: c, newCount: d, lines: out), i
    )
  }
}
