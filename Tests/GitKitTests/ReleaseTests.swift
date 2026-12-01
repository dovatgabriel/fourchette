import Foundation
import Testing

@testable import GitKit

@Suite struct ReleaseTests {
  @Test func readsTheInputsOfADispatchableWorkflow() throws {
    let yaml = """
      name: Release
      on:
        push:
          tags: ["v*"]
        workflow_dispatch:
          inputs:
            version:
              description: "Version to release, e.g. 0.3.0 # not a comment"
              required: true
            channel:
              type: choice
              default: stable
              options:
                - stable
                - beta
            dry_run:   # a comment
              type: boolean
              options: [yes, no]
      jobs:
        release:
          runs-on: macos-15
      """
    let inputs = try #require(ReleaseParse.dispatchInputs(yaml))
    #expect(inputs.map(\.name) == ["version", "channel", "dry_run"])
    #expect(inputs[0].required && inputs[0].description == "Version to release, e.g. 0.3.0 # not a comment" && inputs[0].isVersion)
    #expect(inputs[1].defaultValue == "stable" && inputs[1].options == ["stable", "beta"])
    #expect(inputs[2].options == ["yes", "no"])
  }

  @Test func knowsWhenAWorkflowCanBeStartedByHand() {
    #expect(ReleaseParse.dispatchInputs("on: workflow_dispatch\njobs: {}") == [])
    #expect(ReleaseParse.dispatchInputs("on: [push, workflow_dispatch]") == [])
    #expect(ReleaseParse.dispatchInputs("on:\n  - push\n  - workflow_dispatch\n") == [])
    #expect(ReleaseParse.dispatchInputs("on:\n  workflow_dispatch:\njobs:\n  a: {}") == [])
    #expect(ReleaseParse.dispatchInputs("on:\n  push:\n    tags: [\"v*\"]\njobs:\n  workflow_dispatch: {}") == nil)
    #expect(ReleaseParse.dispatchInputs("on: push") == nil)
  }

  @Test func decodesTheContentsAPI() {
    let body = Data(#"{"content":"b246IHB1c2gK\nam9iczoge30K"}"#.utf8)
    #expect(ReleaseParse.decodeContent(body) == "on: push\njobs: {}\n")
  }

  @Test func suggestsTheNextVersions() throws {
    let latest = try #require(SemanticVersion.latest(in: ["v0.9.0", "v0.10.0", "nightly", "v0.2.1"]))
    #expect(latest.tag == "v0.10.0")
    #expect(latest.nextPatch.tag == "v0.10.1" && latest.nextMinor.tag == "v0.11.0" && latest.nextMajor.number == "1.0.0")
    #expect(SemanticVersion("1.2") == nil && SemanticVersion("1.2.3")?.tag == "1.2.3")
  }
}
