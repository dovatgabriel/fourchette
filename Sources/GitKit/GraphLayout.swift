/// Lane layout for the commit graph.
///
/// Pass-through lanes never move sideways: a freed lane becomes a hole that a later branch reuses.
/// Only edges that start or end at a node are diagonal, so lines never cross confusingly.
public struct GraphRow: Hashable, Sendable {
    public struct Edge: Hashable, Sendable {
        /// Lanes at the start and end of this half-row segment.
        public let from: Int
        public let to: Int
        public let color: Int
    }
    public let lane: Int
    public let color: Int
    /// Segments from the top of the row to its middle (where the node sits).
    public let top: [Edge]
    /// Segments from the middle of the row to its bottom.
    public let bottom: [Edge]
    /// Number of lanes used by this row, for sizing the graph column.
    public let width: Int
}

public struct GraphLayout: Sendable {
    private struct Lane: Sendable { var sha: String; var color: Int }
    private var lanes: [Lane?] = []
    private var nextColor = 0
    public let paletteSize: Int

    public init(paletteSize: Int = 8) { self.paletteSize = paletteSize }

    /// Lays out commits in the order git returned them. Call repeatedly with consecutive pages.
    public mutating func append(_ commits: [Commit]) -> [GraphRow] {
        commits.map { row(for: $0) }
    }

    private mutating func newColor() -> Int {
        defer { nextColor = (nextColor + 1) % paletteSize }
        return nextColor
    }

    private func freeSlot() -> Int? { lanes.firstIndex { $0 == nil } }

    private mutating func row(for c: Commit) -> GraphRow {
        // Lanes waiting for this commit converge on the first of them; the others end here.
        let waiting = lanes.indices.filter { lanes[$0]?.sha == c.sha }
        let lane: Int, color: Int
        if let first = waiting.first {
            lane = first; color = lanes[first]!.color
        } else {
            color = newColor()
            if let free = freeSlot() { lane = free; lanes[free] = Lane(sha: c.sha, color: color) }
            else { lane = lanes.count; lanes.append(Lane(sha: c.sha, color: color)) }
        }

        var top: [GraphRow.Edge] = []
        for (i, l) in lanes.enumerated() {
            guard let l else { continue }
            if l.sha == c.sha {
                if waiting.contains(i) { top.append(.init(from: i, to: lane, color: l.color)) }
            } else {
                top.append(.init(from: i, to: i, color: l.color))
            }
        }
        for i in waiting where i != lane { lanes[i] = nil }

        // The node's lane continues with the first parent; extra parents join an existing lane or open a new one.
        var bottom: [GraphRow.Edge] = []
        if let p0 = c.parents.first {
            if let existing = lanes.indices.first(where: { $0 != lane && lanes[$0]?.sha == p0 }) {
                // First parent already expected elsewhere: route there and free this lane.
                lanes[lane] = nil
                bottom.append(.init(from: lane, to: existing, color: lanes[existing]!.color))
            } else {
                lanes[lane] = Lane(sha: p0, color: color)
                bottom.append(.init(from: lane, to: lane, color: color))
            }
        } else {
            lanes[lane] = nil
        }
        for p in c.parents.dropFirst() {
            if let existing = lanes.indices.first(where: { lanes[$0]?.sha == p }) {
                bottom.append(.init(from: lane, to: existing, color: lanes[existing]!.color))
            } else {
                let col = newColor()
                let slot = freeSlot() ?? lanes.count
                if slot == lanes.count { lanes.append(nil) }
                lanes[slot] = Lane(sha: p, color: col)
                bottom.append(.init(from: lane, to: slot, color: col))
            }
        }
        for (i, l) in lanes.enumerated() where i != lane {
            guard let l else { continue }
            if top.contains(where: { $0.from == i && $0.to == i }) { bottom.append(.init(from: i, to: i, color: l.color)) }
        }
        while let last = lanes.last, last == nil { lanes.removeLast() }

        let width = max(top.map { max($0.from, $0.to) }.max() ?? 0, bottom.map { max($0.from, $0.to) }.max() ?? 0, lane) + 1
        return GraphRow(lane: lane, color: color, top: top, bottom: bottom, width: width)
    }
}
