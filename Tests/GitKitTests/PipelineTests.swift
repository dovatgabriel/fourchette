import Foundation
import Testing

@testable import GitKit

@Suite struct PipelineTests {
  @Test func githubRunsAndJobs() throws {
    let runs = """
      {"total_count":1,"workflow_runs":[{"id":11,"run_number":42,"name":"CI","display_title":"fix: y","head_branch":"main",
        "head_sha":"abc","status":"completed","conclusion":"failure","event":"push","actor":{"login":"ana"},
        "created_at":"2026-11-25T21:00:00Z","updated_at":"2026-11-25T21:03:00Z","html_url":"https://github.com/o/r/actions/runs/11"}]}
      """
    let run = try #require(try PipelineParse.githubRuns(Data(runs.utf8)).first)
    #expect(run.number == 42 && run.workflow == "CI" && run.title == "fix: y" && run.ref == "main" && run.actor == "ana")
    #expect(run.status == .failed && run.duration == 180)

    let jobs = """
      {"jobs":[{"id":1,"name":"build","status":"completed","conclusion":"success","html_url":null,
        "started_at":"2026-11-25T21:00:00Z","completed_at":"2026-11-25T21:01:00Z"},
       {"id":2,"name":"deploy","status":"queued","conclusion":null,"html_url":null,"started_at":"2026-11-25T21:00:00Z","completed_at":null}]}
      """
    let parsed = try PipelineParse.githubJobs(Data(jobs.utf8))
    #expect(parsed.map(\.status) == [.success, .pending])
    #expect(parsed[0].duration == 60 && parsed[1].duration == nil)
  }

  @Test func gitlabRuns() throws {
    let data = """
      [{"id":900,"iid":12,"sha":"def","ref":"feat/x","status":"running","source":"push",
        "created_at":"2026-11-25T21:22:31.601Z","updated_at":"2026-11-25T21:22:31.601Z","web_url":"https://gitlab.com/g/p/-/pipelines/900"}]
      """
    let run = try #require(try PipelineParse.gitlabRuns(Data(data.utf8)).first)
    #expect(run.id == "900" && run.number == 12 && run.ref == "feat/x" && run.status == .running && run.title == nil)
  }
}
