import Darwin
import Foundation

/// One binary, two faces: the Mac app, or the full-screen terminal version when run as `fourchette` (a symlink to
/// this executable) or with `--tui`. Both read the same settings and accounts.
@main
enum Entry {
  static func main() {
    let args = CommandLine.arguments
    let invokedAs = URL(fileURLWithPath: args.first ?? "").lastPathComponent
    guard invokedAs == "fourchette" || args.contains("--tui") else {
      MainActor.assumeIsolated { FourchetteApp.main() }
      return
    }
    reexecFromBundle(args)
    MainActor.assumeIsolated { TUIHost.launch(arguments: args.dropFirst().filter { $0 != "--tui" }) }
  }

  /// Run through the symlink, macOS doesn't see the app bundle around the executable, so settings and accounts would
  /// land in another defaults domain. Starting again from the real path inside the bundle fixes that.
  private static func reexecFromBundle(_ args: [String]) {
    var size: UInt32 = 0
    _ = _NSGetExecutablePath(nil, &size)
    var buffer = [CChar](repeating: 0, count: Int(size))
    guard _NSGetExecutablePath(&buffer, &size) == 0, let resolved = realpath(buffer, nil) else { return }
    defer { free(resolved) }
    let real = String(cString: resolved)
    guard real != String(cString: buffer), real.hasSuffix(".app/Contents/MacOS/Fourchette") else { return }
    let argv = [real, "--tui"] + args.dropFirst().filter { $0 != "--tui" }
    var cArgs = argv.map { strdup($0) } + [nil]
    execv(real, &cArgs)
    // execv only returns on failure: carry on from the symlink, with the settings of its own domain.
    FileHandle.standardError.write(Data("fourchette: couldn't restart from \(real): \(String(cString: strerror(errno)))\n".utf8))
  }
}
