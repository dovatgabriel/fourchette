import Foundation
import Testing

@testable import GitKit

@Suite struct ForgeTests {
  @Test func githubListsPullsAndIssues() throws {
    let pulls = """
      [{"number":7,"title":"Add x","state":"OPEN","isDraft":true,"author":{"login":"ana","is_bot":false},
        "updatedAt":"2026-11-25T21:16:20Z","labels":[{"name":"bug","color":"d73a4a"}],"url":"https://github.com/o/r/pull/7",
        "headRefName":"feat/x","baseRefName":"main","headRefOid":"abc",
        "statusCheckRollup":[
          {"__typename":"CheckRun","status":"COMPLETED","conclusion":"SUCCESS","name":"lint"},
          {"__typename":"CheckRun","status":"IN_PROGRESS","conclusion":"","name":"test"},
          {"__typename":"StatusContext","state":"SUCCESS","context":"ci/legacy"}]},
       {"number":6,"title":"Old","state":"MERGED","isDraft":false,"author":null,"updatedAt":null,"labels":[],"url":null,
        "headRefName":"feat/old","baseRefName":"main","headRefOid":"def"}]
      """
    let items = try ForgeParse.githubItems(Data(pulls.utf8))
    #expect(items.map(\.state) == [.open, .merged])
    #expect(items[0].isDraft && items[0].author == "ana" && items[0].labels == [ForgeLabel(name: "bug", color: "d73a4a")] && items[0].baseBranch == "main")
    #expect(items[1].author == "ghost")
    // The worst check wins; no checks, no badge.
    #expect(items.map(\.status) == [.running, nil])

    let issues = #"[{"number":3,"title":"Crash","state":"CLOSED","author":{"login":"bo"},"updatedAt":"2026-11-25T21:16:20Z","labels":[],"url":null}]"#
    let issue = try #require(try ForgeParse.githubItems(Data(issues.utf8)).first)
    #expect(issue.state == .closed && issue.branch == nil && !issue.isDraft)
  }

  @Test func githubDetailMergesCommentsAndReviewsInOrder() throws {
    let json = """
      {"number":7,"title":"Add x","state":"OPEN","isDraft":false,"author":{"login":"ana"},"updatedAt":null,"labels":[],"url":null,
       "headRefName":"feat/x","baseRefName":"main","headRefOid":"abc","body":"Does x.","assignees":[{"login":"bo"}],
       "comments":[{"id":"c1","author":{"login":"bo"},"body":"Looks good","createdAt":"2026-11-25T10:00:00Z"}],
       "reviews":[
         {"id":"r1","author":{"login":"cy"},"body":"","state":"CHANGES_REQUESTED","submittedAt":"2026-11-25T09:00:00Z"},
         {"id":"r2","author":{"login":"cy"},"body":"","state":"COMMENTED","submittedAt":"2026-11-25T09:30:00Z"},
         {"id":"r3","author":{"login":"cy"},"body":"Fixed, thanks","state":"APPROVED","submittedAt":"2026-11-25T11:00:00Z"}],
       "reviewDecision":"APPROVED","mergeable":"CONFLICTING"}
      """
    let d = try ForgeParse.githubDetail(Data(json.utf8))
    // The bare "commented" review only holds inline comments: dropped.
    #expect(d.comments.map(\.id) == ["r1", "c1", "r3"])
    #expect(d.comments.map(\.verdict) == ["changes requested", nil, "approved"])
    #expect(d.reviewDecision == "approved" && d.hasConflicts && d.assignees == ["bo"] && d.body == "Does x.")

    let issue = #"{"number":3,"title":"Crash","state":"OPEN","author":null,"updatedAt":null,"labels":[],"url":null,"body":"","assignees":[],"comments":[],"reviewDecision":""}"#
    let i = try ForgeParse.githubDetail(Data(issue.utf8))
    #expect(i.reviewDecision == nil && !i.hasConflicts && i.comments.isEmpty)
  }

  @Test func gitlabItemsAndDetailWithoutSystemNotes() throws {
    let merges = """
      [{"iid":9,"title":"Fix y","state":"opened","draft":true,"author":{"username":"ana"},"updated_at":"2026-11-25T21:22:31.601Z",
        "labels":["backend"],"web_url":"https://gitlab.com/g/p/-/merge_requests/9","source_branch":"fix/y","target_branch":"main",
        "sha":"def","description":"Fixes y","assignees":[{"username":"bo"}],"has_conflicts":false},
       {"iid":4,"title":"Locked","state":"locked","author":{"username":"bo"},"updated_at":null,
        "labels":[{"name":"ui","color":"#5319e7"}],"web_url":null}]
      """
    let items = try ForgeParse.gitlabItems(Data(merges.utf8))
    #expect(items.map(\.state) == [.open, .closed])
    #expect(items[0].isDraft && items[0].labels.map(\.name) == ["backend"] && items[0].sha == "def" && items[0].status == nil)
    #expect(items[1].labels == [ForgeLabel(name: "ui", color: "5319e7")])

    let issue = #"{"iid":2,"title":"Bug","state":"closed","author":{"username":"ana"},"updated_at":null,"labels":[],"web_url":null,"description":null,"assignees":[]}"#
    let notes = """
      [{"id":1,"body":"added 1 commit","author":{"username":"ana"},"created_at":"2026-11-25T21:22:31Z","system":true},
       {"id":2,"body":"Reproduced","author":{"username":"bo"},"created_at":"2026-11-25T21:23:31Z","system":false}]
      """
    let d = try ForgeParse.gitlabDetail(Data(issue.utf8), notes: Data(notes.utf8))
    #expect(d.item.state == .closed && d.body.isEmpty)
    #expect(d.comments.map(\.body) == ["Reproduced"])
  }

  @Test func unreadableJSONIsAnError() {
    #expect(throws: CIError.self) { try ForgeParse.githubItems(Data("nope".utf8)) }
  }

  @Test func filtersPerKind() {
    #expect(ForgeFilter.available(for: .issue) == [.open, .closed, .all])
    #expect(ForgeFilter.open.gitlab == "opened" && ForgeFilter.merged.gitlab == "merged")
    #expect(ForgeParse.queryEncoded("a b&c") == "a%20b%26c")
  }

  @Test func readsEveryLoginFromAuthStatus() {
    let gh = """
      github.com
        ✓ Logged in to github.com account ana (keyring)
        - Active account: true
        ✓ Logged in to github.com account bo (keyring)
        - Active account: false
      """
    #expect(ForgeLogin.parse(gh).map(\.user) == ["ana", "bo"])
    let glab = "gitlab.example.com\n  ✓ Logged in to gitlab.example.com as cy (keyring)\n  ✓ Token found: ****"
    #expect(ForgeLogin.parse(glab) == [ForgeLogin.Login(host: "gitlab.example.com", user: "cy")])
    #expect(ForgeLogin.parse("X You are not logged into any GitLab hosts.").isEmpty)
  }
}
