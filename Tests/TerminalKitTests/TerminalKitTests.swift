import Testing

@testable import TerminalKit

@Suite struct KeyDecoderTests {
  @Test func decodesKeysAndSequences() {
    var d = KeyDecoder()
    #expect(d.feed(Array("aé\r\u{7F}\t".utf8)) == [.char("a"), .char("é"), .enter, .backspace, .tab])
    #expect(d.feed([0x1B, 0x5B, 0x41, 0x1B, 0x4F, 0x42, 0x1B, 0x5B, 0x35, 0x7E, 0x1B, 0x5B, 0x5A]) == [.up, .down, .pageUp, .backTab])
    #expect(d.feed([0x03, 0x1B]) == [.ctrl("c"), .escape])
  }

  @Test func waitsForTheRestOfASplitSequence() {
    var d = KeyDecoder()
    #expect(d.feed([0x1B, 0x5B]) == [])
    #expect(d.feed([0x33, 0x7E]) == [.delete])
    let euro = Array("€".utf8)
    #expect(d.feed(Array(euro[0..<2])) == [])
    #expect(d.feed(Array(euro[2...])) == [.char("€")])
  }
}

@Suite struct WidthTests {
  @Test func countsWideCharactersTwice() {
    #expect(Width.of("abc") == 3 && Width.of("日本") == 4 && Width.of("🚀") == 2 && Width.of("é") == 1)
  }

  @Test func truncatesAndWrapsByColumns() {
    #expect(Width.truncate("hello world", to: 6) == "hello…")
    #expect(Width.truncate("日本語", to: 4) == "日…")
    #expect(Width.truncate("short", to: 10) == "short")
    #expect(Width.wrap("one two three", to: 7) == ["one two", "three"])
    #expect(Width.wrap("abcdefghij", to: 4) == ["abcd", "efgh", "ij"])
    #expect(Width.wrap("a\n\nb", to: 5) == ["a", "", "b"])
  }
}

@Suite struct CanvasTests {
  @Test func putsWideCharactersAndStopsAtTheLimit() {
    var c = Canvas(width: 6, height: 1)
    #expect(c.put("a日b\tc", x: 0, y: 0, style: .plain, limit: 5) == 5)
    #expect(c[1, 0].char == "日" && c[2, 0].continuation && c[4, 0].char == " ")
  }

  @Test func rendersOnlyChangedRows() {
    var a = Canvas(width: 3, height: 2)
    a.put("abc", x: 0, y: 0, style: .plain)
    var b = a
    b.put("x", x: 0, y: 1, style: Style(bold: true))
    let out = Renderer.diff(from: a, to: b)
    #expect(!out.contains("abc") && out.contains("\u{1B}[2;1H") && out.contains("x"))
    #expect(Renderer.diff(from: nil, to: a).contains("\u{1B}[2J"))
  }
}
