import Foundation
import Testing

@testable import GitKit

@Suite struct UpdatesTests {
  @Test func comparesVersionsNumerically() {
    #expect(Updates.isNewer("0.10.0", than: "0.9.1"))
    #expect(Updates.isNewer("1.0.1", than: "1.0"))
    #expect(!Updates.isNewer("1.0", than: "1.0.0"))
    #expect(!Updates.isNewer("0.2.0", than: "0.3.0"))
  }

  @Test func readsTheVersionAndTheDMG() throws {
    let json = """
      {"tag_name":"v0.3.0","html_url":"https://github.com/o/r/releases/tag/v0.3.0","assets":[
        {"name":"notes.txt","browser_download_url":"https://x/notes.txt"},
        {"name":"Fourchette.dmg","browser_download_url":"https://github.com/o/r/releases/download/v0.3.0/Fourchette.dmg"}]}
      """
    let release = try Updates.parse(Data(json.utf8))
    #expect(release.version == "0.3.0" && release.download?.lastPathComponent == "Fourchette.dmg")
    #expect(try Updates.parse(Data(#"{"tag_name":"0.4.0","html_url":"https://x","assets":[]}"#.utf8)).download == nil)
  }

  @Test func readsTheCaskVersion() throws {
    let cask = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../../Casks/fourchette.rb").standardized, encoding: .utf8)
    #expect(Updates.caskVersion(cask).map { $0.split(separator: ".").count } == 3)
    #expect(Updates.caskVersion("cask \"x\" do\n  url \"y\"\nend") == nil)
  }
}
