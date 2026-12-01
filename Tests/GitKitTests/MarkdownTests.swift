import Testing

@testable import GitKit

@Suite struct MarkdownTests {
  @Test func splitsHeadingsListsQuotesAndCode() {
    let text = "## Quoi\r\nUne page\nsur deux lignes.\n\n- un\n* deux\n> cité\n```swift\nlet x = 1\n\n```\n#hashtag pas un titre"
    #expect(MarkdownBlock.parse(text) == [
      .heading(2, "Quoi"), .paragraph("Une page\nsur deux lignes."), .item("un"), .item("deux"), .quote("cité"),
      .code("let x = 1\n"), .paragraph("#hashtag pas un titre"),
    ])
  }

  @Test func hidesHTMLComments() {
    #expect(MarkdownBlock.parse("a <!-- bot -->b\n<!-- one\ntwo -->\nc") == [.paragraph("a b"), .paragraph("c")])
    #expect(MarkdownBlock.parse("```html\n<!-- kept -->\n```") == [.code("<!-- kept -->")])
  }

  @Test func readsTaskListItems() {
    #expect(MarkdownBlock.parse("- [x] done\n- [ ] todo\n* [X] also") == [
      .task(done: true, "done"), .task(done: false, "todo"), .task(done: true, "also"),
    ])
  }

  @Test func keepsAnUnclosedFenceAsCode() {
    #expect(MarkdownBlock.parse("texte\n```\nfn()") == [.paragraph("texte"), .code("fn()")])
  }
}
