import Foundation
import Testing

@testable import GitKit

@Suite struct CITests {
  @Test func remoteURLs() {
    #expect(CIClient.parseRemote("git@github.com:owner/repo.git")! == ("github.com", "owner/repo"))
    #expect(CIClient.parseRemote("https://github.com/owner/repo")! == ("github.com", "owner/repo"))
    #expect(CIClient.parseRemote("ssh://git@gitlab.example.com:2222/group/sub/project.git")! == ("gitlab.example.com", "group/sub/project"))
    #expect(CIClient.parseRemote("https://gitlab.com/group/sub/project.git/")! == ("gitlab.com", "group/sub/project"))
    #expect(CIClient.parseRemote("/Users/me/repos/local.git") == nil)
  }

  @Test func detectNeedsAKnownHost() {
    #expect(CIClient.detect(remoteURL: "git@bitbucket.org:a/b.git", root: URL(fileURLWithPath: "/")) == nil)
  }

  @Test func githubChecksRollUpToTheWorstStatus() throws {
    let json = """
      {"total_count": 3, "check_runs": [
        {"id": 1, "name": "build", "status": "completed", "conclusion": "success", "html_url": "https://github.com/o/r/runs/1",
         "started_at": "2026-11-25T21:16:20Z", "completed_at": "2026-11-25T21:17:30Z", "app": {"slug": "github-actions"}},
        {"id": 2, "name": "test", "status": "in_progress", "conclusion": null, "html_url": null,
         "started_at": "2026-11-25T21:16:20Z", "completed_at": null, "app": {"slug": "github-actions"}},
        {"id": 3, "name": "codecov", "status": "completed", "conclusion": "failure", "html_url": null,
         "started_at": null, "completed_at": null, "app": {"slug": "codecov"}}
      ]}
      """
    let pipeline = try #require(try CIParse.githubChecks(Data(json.utf8), workflows: Self.noWorkflows))
    // Started jobs first, in start order; never-started ones last.
    #expect(pipeline.jobs.map(\.status) == [.success, .running, .failed])
    #expect(pipeline.status == .failed)
    #expect(pipeline.jobs[0].duration == 70)
    #expect(pipeline.jobs.map(\.isManaged) == [true, true, false])
    #expect(try CIParse.githubChecks(Data(#"{"total_count": 0, "check_runs": []}"#.utf8), workflows: Self.noWorkflows) == nil)
  }

  private static let noWorkflows = Data(#"{"total_count": 0, "workflow_runs": []}"#.utf8)

  /// Job A finished, job B (`needs: A`) not created yet: the workflow run is what says it isn't over.
  @Test func githubWorkflowBetweenTwoJobsIsStillRunning() throws {
    let checks = """
      {"total_count": 1, "check_runs": [
        {"id": 1, "name": "build", "status": "completed", "conclusion": "success", "html_url": null,
         "started_at": "2026-11-25T21:16:20Z", "completed_at": "2026-11-25T21:17:30Z", "app": {"slug": "github-actions"}}]}
      """
    let workflows = #"{"total_count": 1, "workflow_runs": [{"head_sha": "abc", "status": "in_progress", "conclusion": null}]}"#
    let pipeline = try #require(try CIParse.githubChecks(Data(checks.utf8), workflows: Data(workflows.utf8)))
    #expect(pipeline.status == .running && pipeline.status.isActive)

    // Pushed seconds ago: the workflow is queued before any job exists.
    let queued = #"{"total_count": 1, "workflow_runs": [{"head_sha": "abc", "status": "queued", "conclusion": null}]}"#
    let empty = Data(#"{"total_count": 0, "check_runs": []}"#.utf8)
    #expect(try CIParse.githubChecks(empty, workflows: Data(queued.utf8))?.status == .pending)
  }

  @Test func recentStatusesGiveOneBadgePerCommit() throws {
    let runs = """
      {"total_count": 3, "workflow_runs": [
        {"head_sha": "a", "status": "completed", "conclusion": "success"},
        {"head_sha": "a", "status": "completed", "conclusion": "failure"},
        {"head_sha": "b", "status": "in_progress", "conclusion": null}]}
      """
    #expect(try CIParse.githubRecentStatuses(Data(runs.utf8)) == ["a": .failed, "b": .running])

    // Newest first: commit "a" was rerun and now passes.
    let pipelines = """
      [{"id": 3, "sha": "a", "status": "success", "web_url": null},
       {"id": 2, "sha": "b", "status": "pending", "web_url": null},
       {"id": 1, "sha": "a", "status": "failed", "web_url": null}]
      """
    #expect(try CIParse.gitlabRecentStatuses(Data(pipelines.utf8)) == ["a": .success, "b": .pending])
  }

  @Test func githubPulls() throws {
    let json = """
      [{"headRefName":"feat/x","headRefOid":"abc","isDraft":true,"number":7,"title":"Add x","url":"https://github.com/o/r/pull/7",
        "statusCheckRollup":[
          {"__typename":"CheckRun","status":"COMPLETED","conclusion":"SUCCESS","name":"lint"},
          {"__typename":"CheckRun","status":"IN_PROGRESS","conclusion":"","name":"test"},
          {"__typename":"StatusContext","state":"SUCCESS","context":"ci/legacy"}]},
       {"headRefName":"feat/y","headRefOid":"def","isDraft":false,"number":8,"title":"Add y","url":null,"statusCheckRollup":[]}]
      """
    #expect(
      try CIParse.githubPulls(Data(json.utf8))
        == [
          ChangeRequest(
            number: 7, title: "Add x", branch: "feat/x", sha: "abc", url: URL(string: "https://github.com/o/r/pull/7"), isDraft: true,
            status: .running),
          ChangeRequest(number: 8, title: "Add y", branch: "feat/y", sha: "def", url: nil, isDraft: false, status: nil),
        ])
  }

  @Test func gitlabPipelinesJobsAndMerges() throws {
    let pipelines = #"[{"id": 42, "status": "running", "sha": "abc", "web_url": "https://gitlab.com/g/p/-/pipelines/42"}]"#
    let p = try #require(try CIParse.gitlabPipelines(Data(pipelines.utf8)).first)
    #expect(p.id == 42 && p.status == .running)

    let jobs = """
      [{"id": 2, "name": "test", "stage": "test", "status": "manual", "web_url": null, "started_at": null, "finished_at": null},
       {"id": 1, "name": "build", "stage": "build", "status": "success", "web_url": null,
        "started_at": "2026-11-25T21:22:31.601Z", "finished_at": "2026-11-25T21:23:34.153Z"}]
      """
    let parsed = try CIParse.gitlabJobs(Data(jobs.utf8))
    #expect(parsed.map(\.name) == ["build", "test"])
    #expect(parsed.map(\.status) == [.success, .manual])
    #expect(abs((parsed[0].duration ?? 0) - 62.552) < 0.01)

    let merges = #"[{"iid": 9, "title": "Fix y", "source_branch": "fix/y", "sha": "def", "web_url": "https://gitlab.com/g/p/-/merge_requests/9", "draft": false}]"#
    #expect(try CIParse.gitlabMerges(Data(merges.utf8)).map(\.number) == [9])
  }

  @Test func statusMapping() {
    #expect(CIStatus.github(status: "queued", conclusion: nil) == .pending)
    #expect(CIStatus.github(status: "completed", conclusion: "timed_out") == .failed)
    #expect(CIStatus.github(status: "completed", conclusion: "cancelled") == .canceled)
    #expect(CIStatus.gitlab("waiting_for_resource") == .pending)
    #expect(CIStatus.gitlab("canceled") == .canceled)
    #expect([CIStatus.success, .skipped, .manual].max() == .success)
    #expect([CIStatus.success, .pending].max()!.isActive)
  }

  @Test func gitlabTraceLosesColorsAndSectionMarkers() {
    let trace = "section_start:1700000000:step_script\r\u{1B}[0K\u{1B}[32;1mRunning\u{1B}[0;m\r\nok\nsection_end:1700000001:step_script\r\u{1B}[0K"
    #expect(CIParse.cleanTrace(trace) == "Running\nok\n")
  }

  @Test func unreadableJSONIsAnError() {
    #expect(throws: CIError.self) { try CIParse.githubPulls(Data("nope".utf8)) }
  }
}
