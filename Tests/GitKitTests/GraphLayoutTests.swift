import Foundation
import Testing
@testable import GitKit

private func commit(_ sha: String, _ parents: String...) -> Commit {
    Commit(sha: sha, parents: parents, authorName: "", authorEmail: "", authorDate: .distantPast, subject: sha, refs: [])
}

/// Every lane leaving the bottom of a row must enter the top of the next one, and nothing else may.
private func assertContinuous(_ rows: [GraphRow], sourceLocation: SourceLocation = #_sourceLocation) {
    for (a, b) in zip(rows, rows.dropFirst()) {
        #expect(Set(a.bottom.map(\.to)) == Set(b.top.map(\.from)), sourceLocation: sourceLocation)
    }
    for r in rows {
        // Top edges either go straight down or converge on the node.
        #expect(r.top.allSatisfy { $0.from == $0.to || $0.to == r.lane }, sourceLocation: sourceLocation)
        // Bottom edges either go straight down or start at the node.
        #expect(r.bottom.allSatisfy { $0.from == $0.to || $0.from == r.lane }, sourceLocation: sourceLocation)
    }
}

@Suite struct GraphLayoutTests {
    @Test func linearHistoryStaysInOneLane() {
        var g = GraphLayout()
        let rows = g.append([commit("c", "b"), commit("b", "a"), commit("a")])
        #expect(rows.map(\.lane) == [0, 0, 0])
        #expect(rows.last?.bottom.isEmpty == true)
        assertContinuous(rows)
    }

    @Test func mergeOpensAndClosesASecondLane() {
        // m merges f into b; both come from a.
        var g = GraphLayout()
        let rows = g.append([commit("m", "b", "f"), commit("f", "a"), commit("b", "a"), commit("a")])
        #expect(rows.map(\.lane) == [0, 1, 0, 0])
        #expect(rows[0].bottom.contains { $0.from == 0 && $0.to == 1 })
        #expect(rows[3].top.contains { $0.from == 1 && $0.to == 0 })  // f's lane folds back into a
        #expect(rows[0].color != rows[1].color)
        assertContinuous(rows)
    }

    @Test func freedLaneIsReused() {
        // Two consecutive side branches should reuse lane 1.
        var g = GraphLayout()
        let rows = g.append([
            commit("m2", "m1", "y"), commit("y", "m1"),
            commit("m1", "a", "x"), commit("x", "a"), commit("a"),
        ])
        #expect(rows.map(\.lane) == [0, 1, 0, 1, 0])
        #expect(rows.map(\.width).max() == 2)
        assertContinuous(rows)
    }

    @Test func pagesProduceTheSameLayoutAsOneBatch() throws {
        let commits = try GitParse.log(try fixture("log.txt"))
        var whole = GraphLayout(), paged = GraphLayout()
        let a = whole.append(commits)
        let b = paged.append(Array(commits[..<5])) + paged.append(Array(commits[5...]))
        #expect(a == b)
        assertContinuous(a)
    }

    @Test func scalesToFiftyThousandCommits() {
        // A long history with a side branch merged every 10 commits.
        var commits: [Commit] = []
        for i in stride(from: 50_000, to: 0, by: -1) {
            if i % 10 == 0 { commits.append(commit("m\(i)", "m\(i - 1)", "s\(i)")); commits.append(commit("s\(i)", "m\(i - 1)")) }
            else { commits.append(commit("m\(i)", "m\(i - 1)")) }
        }
        commits.append(commit("m0"))
        var g = GraphLayout()
        let clock = ContinuousClock()
        var rows: [GraphRow] = []
        let elapsed = clock.measure { rows = g.append(commits) }
        #expect(rows.count == commits.count)
        #expect(rows.map(\.width).max() == 2)
        #expect(elapsed < .seconds(2))
    }
}
