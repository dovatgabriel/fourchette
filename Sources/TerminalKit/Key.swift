public enum Key: Hashable, Sendable {
  case char(Character)
  /// Ctrl plus a letter, as the lowercase letter.
  case ctrl(Character)
  case up, down, left, right, home, end, pageUp, pageDown
  case enter, tab, backTab, backspace, delete, escape
}

/// Bytes from a raw-mode terminal into keys. Keeps an incomplete UTF-8 or escape sequence for the next read.
public struct KeyDecoder: Sendable {
  private var pending: [UInt8] = []

  public init() {}

  public mutating func feed(_ bytes: [UInt8]) -> [Key] {
    pending += bytes
    var keys: [Key] = []
    var i = 0
    while i < pending.count {
      let b = pending[i]
      if b == 0x1B {
        // A lone ESC at the end of a read is the Escape key; a sequence comes in one read.
        guard i + 1 < pending.count else {
          keys.append(.escape)
          i += 1
          continue
        }
        if let (key, length) = escape(Array(pending[i...])) {
          if let key { keys.append(key) }
          i += length
        } else {
          break  // incomplete sequence: wait for more bytes
        }
        continue
      }
      switch b {
      case 0x0D, 0x0A: keys.append(.enter)
      case 0x09: keys.append(.tab)
      case 0x7F, 0x08: keys.append(.backspace)
      case 0x01...0x1A: keys.append(.ctrl(Character(Unicode.Scalar(b + 0x60))))
      case 0x00...0x1F: break
      default:
        let length = b < 0x80 ? 1 : b < 0xE0 ? 2 : b < 0xF0 ? 3 : 4
        guard i + length <= pending.count else {
          pending = Array(pending[i...])
          return keys
        }
        if let s = String(bytes: pending[i..<i + length], encoding: .utf8), let ch = s.first { keys.append(.char(ch)) }
        i += length
        continue
      }
      i += 1
    }
    pending = i < pending.count ? Array(pending[i...]) : []
    return keys
  }

  /// The key an escape sequence stands for and its length; nil key for an unknown complete sequence; nil when incomplete.
  private func escape(_ b: [UInt8]) -> (Key?, Int)? {
    guard b.count >= 2 else { return nil }
    if b[1] == 0x4F {  // SS3: ESC O A
      guard b.count >= 3 else { return nil }
      return (arrow(b[2]), 3)
    }
    guard b[1] == 0x5B else { return (.escape, 1) }  // ESC then another key: Escape, the rest decodes next
    var j = 2
    while j < b.count, (0x30...0x3F).contains(b[j]) { j += 1 }
    guard j < b.count else { return nil }
    let final = b[j]
    let params = String(decoding: b[2..<j], as: UTF8.self)
    if final == 0x7E {
      let key: Key? =
        switch params.split(separator: ";").first {
        case "1", "7": .home
        case "4", "8": .end
        case "3": .delete
        case "5": .pageUp
        case "6": .pageDown
        default: nil
        }
      return (key, j + 1)
    }
    if final == 0x5A { return (.backTab, j + 1) }
    return (arrow(final), j + 1)
  }

  private func arrow(_ b: UInt8) -> Key? {
    switch b {
    case 0x41: .up
    case 0x42: .down
    case 0x43: .right
    case 0x44: .left
    case 0x48: .home
    case 0x46: .end
    default: nil
    }
  }
}
