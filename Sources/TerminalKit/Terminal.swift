import Darwin
import Dispatch
import Foundation

/// The controlling terminal in full-screen mode: raw input, alternate screen, hidden cursor. Whatever happens
/// (normal exit, Ctrl-C, kill, crash), the terminal is put back the way it was.
@MainActor
public final class Terminal {
  public private(set) var size: (width: Int, height: Int) = (80, 24)
  /// Set for a snapshot: the size to draw at instead of the window's.
  public var fixedSize: (width: Int, height: Int)?
  public var onKeys: (([Key]) -> Void)?
  public var onResize: (() -> Void)?

  private var decoder = KeyDecoder()
  private let reader = InputReader()
  private var signals: [DispatchSourceSignal] = []
  private var last: Canvas?
  /// Another program owns the terminal: a Ctrl-C meant for it mustn't quit us too.
  private var suspended = false

  public init() {}

  public static var isInteractive: Bool { isatty(STDIN_FILENO) == 1 && isatty(STDOUT_FILENO) == 1 }

  public func start() {
    enter()
    atexit { TerminalState.restore() }
    for sig in [SIGSEGV, SIGBUS, SIGABRT, SIGILL, SIGFPE] {
      signal(sig) { code in
        TerminalState.restore()
        signal(code, SIG_DFL)
        raise(code)
      }
    }
    for sig in [SIGINT, SIGTERM, SIGHUP] {
      signal(sig, SIG_IGN)
      let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
      source.setEventHandler { [weak self] in
        if MainActor.assumeIsolated({ self?.suspended == true }) { return }
        TerminalState.restore()
        exit(128 + sig)
      }
      source.resume()
      signals.append(source)
    }
    signal(SIGWINCH, SIG_IGN)
    let resize = DispatchSource.makeSignalSource(signal: SIGWINCH, queue: .main)
    resize.setEventHandler { [weak self] in
      MainActor.assumeIsolated {
        self?.readSize()
        self?.last = nil
        self?.onResize?()
      }
    }
    resize.resume()
    signals.append(resize)
    listen()
  }

  public func stop() {
    reader.paused = true
    TerminalState.restore()
  }

  /// Hands the terminal to another program (an editor, a login prompt), then takes it back and redraws everything.
  public func suspend(_ body: () throws -> Void) rethrows {
    reader.paused = true
    suspended = true
    TerminalState.restore()
    defer {
      enter()
      last = nil
      listen()
      // Signal handlers queued while the other program ran come first on the main queue, and are skipped.
      DispatchQueue.main.async { MainActor.assumeIsolated { self.suspended = false } }
    }
    try body()
  }

  /// Runs a program in the foreground, in our process group so it may use the terminal (Foundation's Process starts
  /// a new group, where an editor is stopped as soon as it touches the terminal), with default signal handling.
  /// Returns its exit status, -1 when it couldn't start.
  public static func runForeground(_ path: String, _ arguments: [String], in directory: String) -> Int32 {
    var attributes = posix_spawnattr_t(nil as OpaquePointer?)
    posix_spawnattr_init(&attributes)
    defer { posix_spawnattr_destroy(&attributes) }
    var defaults = sigset_t()
    sigemptyset(&defaults)
    for sig in [SIGINT, SIGTERM, SIGHUP, SIGQUIT, SIGWINCH, SIGTSTP, SIGPIPE] { sigaddset(&defaults, sig) }
    var empty = sigset_t()
    sigemptyset(&empty)
    posix_spawnattr_setsigdefault(&attributes, &defaults)
    posix_spawnattr_setsigmask(&attributes, &empty)
    posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
    var actions = posix_spawn_file_actions_t(nil as OpaquePointer?)
    posix_spawn_file_actions_init(&actions)
    defer { posix_spawn_file_actions_destroy(&actions) }
    posix_spawn_file_actions_addchdir_np(&actions, directory)
    var argv = ([path] + arguments).map { strdup($0) } + [nil]
    defer { argv.forEach { free($0) } }
    var pid = pid_t()
    guard posix_spawn(&pid, path, &actions, &attributes, &argv, environ) == 0 else { return -1 }
    var status: Int32 = 0
    while waitpid(pid, &status, 0) == -1 && errno == EINTR {}
    return (status & 0x7F) == 0 ? (status >> 8) & 0xFF : 128 + (status & 0x7F)
  }

  public func draw(_ canvas: Canvas) {
    let out = Renderer.diff(from: last, to: canvas)
    last = canvas
    write(out)
  }

  private func enter() {
    TerminalState.saveAndEnterRaw()
    readSize()
    write("\u{1B}[?1049h\u{1B}[?25l\u{1B}[H")
  }

  private func listen() {
    reader.paused = false
    reader.start { [weak self] bytes in
      guard let self else { return }
      let keys = self.decoder.feed(bytes)
      if !keys.isEmpty { self.onKeys?(keys) }
    }
  }

  private func readSize() {
    if let fixedSize {
      size = fixedSize
      return
    }
    var ws = winsize()
    if ioctl(STDOUT_FILENO, TIOCGWINSZ, &ws) == 0, ws.ws_col > 0, ws.ws_row > 0 { size = (Int(ws.ws_col), Int(ws.ws_row)) }
  }

  private func write(_ s: String) {
    let data = Array(s.utf8)
    data.withUnsafeBytes { buffer in
      var offset = 0
      while offset < buffer.count {
        let n = Darwin.write(STDOUT_FILENO, buffer.baseAddress! + offset, buffer.count - offset)
        if n <= 0 { break }
        offset += n
      }
    }
  }
}

/// Reads the terminal on its own thread and hands bytes to the main actor. Polls so that, while paused (another
/// program owns the terminal), it stops reading instead of stealing that program's input.
final class InputReader: @unchecked Sendable {
  private let lock = NSLock()
  private var _paused = true
  private var started = false

  var paused: Bool {
    get { lock.withLock { _paused } }
    set { lock.withLock { _paused = newValue } }
  }

  func start(_ deliver: @escaping @MainActor ([UInt8]) -> Void) {
    guard lock.withLock({ () -> Bool in
      defer { started = true }
      return !started
    }) else { return }
    let thread = Thread { [self] in
      var buffer = [UInt8](repeating: 0, count: 4096)
      var fds = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
      while true {
        if paused {
          usleep(20_000)
          continue
        }
        guard poll(&fds, 1, 50) > 0, !paused else { continue }
        let n = read(STDIN_FILENO, &buffer, buffer.count)
        guard n > 0 else { continue }
        let bytes = Array(buffer[0..<n])
        DispatchQueue.main.async { MainActor.assumeIsolated { deliver(bytes) } }
      }
    }
    thread.name = "fourchette.input"
    thread.start()
  }
}

/// The terminal settings to put back. Global and lock-free so a signal handler can restore them.
enum TerminalState {
  nonisolated(unsafe) static var saved = termios()
  nonisolated(unsafe) static var active = false

  static func saveAndEnterRaw() {
    tcgetattr(STDIN_FILENO, &saved)
    var raw = saved
    cfmakeraw(&raw)
    raw.c_oflag |= tcflag_t(OPOST | ONLCR)  // keep \n meaning a new line for anything printed
    tcsetattr(STDIN_FILENO, TCSAFLUSH, &raw)
    active = true
  }

  /// Async-signal-safe: only write() and tcsetattr().
  static func restore() {
    guard active else { return }
    active = false
    let reset = "\u{1B}[0m\u{1B}[?25h\u{1B}[?1049l"
    reset.withCString { _ = Darwin.write(STDOUT_FILENO, $0, strlen($0)) }
    tcsetattr(STDIN_FILENO, TCSAFLUSH, &saved)
  }
}
