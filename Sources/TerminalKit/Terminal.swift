import Darwin
import Dispatch
import Foundation

/// The controlling terminal in full-screen mode: raw input, alternate screen, hidden cursor. Whatever happens
/// (normal exit, Ctrl-C, kill, crash), the terminal is put back the way it was.
@MainActor
public final class Terminal {
  public private(set) var size: (width: Int, height: Int) = (80, 24)
  public var onKeys: (([Key]) -> Void)?
  public var onResize: (() -> Void)?

  private var decoder = KeyDecoder()
  private var input: DispatchSourceRead?
  private var signals: [DispatchSourceSignal] = []
  private var last: Canvas?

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
      source.setEventHandler {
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
    input?.cancel()
    input = nil
    TerminalState.restore()
  }

  /// Hands the terminal to another program (an editor, a login prompt), then takes it back and redraws everything.
  public func suspend(_ body: () throws -> Void) rethrows {
    input?.cancel()
    input = nil
    TerminalState.restore()
    defer {
      enter()
      last = nil
      listen()
    }
    try body()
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
    let source = DispatchSource.makeReadSource(fileDescriptor: STDIN_FILENO, queue: .main)
    source.setEventHandler { [weak self] in
      var buffer = [UInt8](repeating: 0, count: 4096)
      let n = read(STDIN_FILENO, &buffer, buffer.count)
      guard n > 0 else { return }
      MainActor.assumeIsolated {
        guard let self else { return }
        let keys = self.decoder.feed(Array(buffer[0..<n]))
        if !keys.isEmpty { self.onKeys?(keys) }
      }
    }
    source.resume()
    input = source
  }

  private func readSize() {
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
