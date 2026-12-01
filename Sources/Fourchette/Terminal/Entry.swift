import Foundation

/// One binary, two faces: the Mac app, or the full-screen terminal version when run as `fourchette` (a symlink to
/// this executable) or with `--tui`. Both read the same settings and accounts.
@main
enum Entry {
  static func main() {
    let args = CommandLine.arguments
    let invokedAs = URL(fileURLWithPath: args.first ?? "").lastPathComponent
    if invokedAs == "fourchette" || args.contains("--tui") {
      MainActor.assumeIsolated { TUIHost.launch(arguments: args.dropFirst().filter { $0 != "--tui" }) }
    } else {
      MainActor.assumeIsolated { FourchetteApp.main() }
    }
  }
}
