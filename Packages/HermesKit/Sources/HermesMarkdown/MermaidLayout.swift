import CoreGraphics
import Foundation

/// Where a `MermaidDiagram`'s nodes and lines go (docs/chat.md §3a): nodes in ranks by their
/// longest path from a start, ordered within a rank to cut crossings, rows centered, and each
/// line an elbow from one node to the next. A line back to an earlier rank runs in a lane beside
/// the nodes it passes, so it never lies on the lines going forward. The view measures the words;
/// this does the rest, so it can be tested without drawing.
public struct MermaidLayout: Hashable, Sendable {
    public struct Route: Hashable, Sendable {
        /// Index into the diagram's edges.
        public let edge: Int
        /// The line, first point on the source node, last on the target. The arrowhead points
        /// along the last segment.
        public let points: [CGPoint]
        /// The center of the edge's words, when it has any.
        public let labelCenter: CGPoint?
    }

    public let size: CGSize
    /// One frame per node, in the diagram's order.
    public let frames: [CGRect]
    public let routes: [Route]

    /// Room between ranks with no words on their lines, and the room a line drops before it
    /// turns.
    public static let rankGap: CGFloat = 22
    public static let drop: CGFloat = 10
    /// Room between neighbours in a rank (the design's branch gap).
    public static let nodeGap: CGFloat = 14
    /// How far the plate behind a line's words reaches past them.
    public static let labelPlate: CGFloat = 3
    /// Room between two lanes of lines going back up the diagram.
    public static let laneGap: CGFloat = 10

    /// `nodeSizes` holds each node's drawn size; `labelSizes` each edge's words, nil for none.
    public init(diagram: MermaidDiagram, nodeSizes: [CGSize], labelSizes: [CGSize?]) {
        let count = diagram.nodes.count
        precondition(nodeSizes.count == count && labelSizes.count == diagram.edges.count)
        let vertical = diagram.direction.isVertical
        // Work in (cross, main): main runs from rank to rank, cross along a rank.
        func main(_ size: CGSize) -> CGFloat { vertical ? size.height : size.width }
        func cross(_ size: CGSize) -> CGFloat { vertical ? size.width : size.height }

        let ranks = Self.ranks(count: count, edges: diagram.edges)
        let rankCount = (ranks.max() ?? 0) + 1
        let order = Self.order(ranks: ranks, rankCount: rankCount, edges: diagram.edges)

        // Rank depth and the gap after it, which grows to hold the words on lines leaving it.
        var depth = [CGFloat](repeating: 0, count: rankCount)
        for node in 0..<count { depth[ranks[node]] = max(depth[ranks[node]], main(nodeSizes[node])) }
        var labelRoom = [CGFloat](repeating: 0, count: rankCount)
        for (index, edge) in diagram.edges.enumerated() {
            // Words on a line going back sit in its lane, beside the ranks, not between them.
            guard let label = labelSizes[index], ranks[edge.to] > ranks[edge.from] else { continue }
            let leaving = min(ranks[edge.from], ranks[edge.to])
            labelRoom[leaving] = max(labelRoom[leaving], main(label))
        }
        var rankStart = [CGFloat](repeating: 0, count: rankCount)
        var cursor: CGFloat = 0
        for rank in 0..<rankCount {
            rankStart[rank] = cursor
            cursor += depth[rank]
            if rank < rankCount - 1 {
                cursor += labelRoom[rank] > 0
                    ? Self.drop + labelRoom[rank] + Self.rankGap - 4 : Self.rankGap
            }
        }
        let mainExtentGuess = cursor

        var rowWidth = [CGFloat](repeating: 0, count: rankCount)
        for rank in 0..<rankCount {
            let members = order[rank]
            rowWidth[rank] = members.reduce(0) { $0 + cross(nodeSizes[$1]) }
                + CGFloat(max(0, members.count - 1)) * Self.nodeGap
        }
        let crossExtent = rowWidth.max() ?? 0

        // Abstract frames: x is cross, y is main; each node centered in its rank's depth.
        var abstract = [CGRect](repeating: .zero, count: count)
        for rank in 0..<rankCount {
            var x = (crossExtent - rowWidth[rank]) / 2
            for node in order[rank] {
                let size = nodeSizes[node]
                let y = rankStart[rank] + (depth[rank] - main(size)) / 2
                abstract[node] = CGRect(x: x, y: y, width: cross(size), height: main(size))
                x += cross(size) + Self.nodeGap
            }
        }

        var abstractRoutes: [(Int, [CGPoint], CGPoint?)] = []
        // The outer edge of the lanes taken so far on each side, so lanes stack outwards.
        var outer: [CGFloat: CGFloat] = [:]
        for (index, edge) in diagram.edges.enumerated() where edge.from != edge.to {
            let source = abstract[edge.from]
            let target = abstract[edge.to]
            guard ranks[edge.to] > ranks[edge.from] else {
                let route = Self.lane(
                    from: edge.from, to: edge.to, label: labelSizes[index].map(cross), frames: abstract,
                    ranks: ranks, order: order, rankStart: rankStart, depth: depth, outer: &outer)
                abstractRoutes.append((index, route.points, route.labelCenter))
                continue
            }
            // Leave the source's edge facing the target, drop, cross over, then run into the
            // target.
            let start = CGPoint(x: source.midX, y: source.maxY)
            let end = CGPoint(x: target.midX, y: target.minY)
            let turn = start.y + Self.drop
            var points = [start]
            if abs(start.x - end.x) > 0.5 {
                points.append(CGPoint(x: start.x, y: turn))
                points.append(CGPoint(x: end.x, y: turn))
            }
            points.append(end)
            var labelCenter: CGPoint?
            if let label = labelSizes[index] {
                labelCenter = CGPoint(x: end.x, y: turn + main(label) / 2 + 1)
            }
            abstractRoutes.append((index, points, labelCenter))
        }

        // Lanes and words can reach past the rows: grow the bounds to hold everything, then move
        // it all so the top left is at zero.
        var bounds = CGRect(x: 0, y: 0, width: crossExtent, height: mainExtentGuess)
        for (index, points, center) in abstractRoutes {
            for point in points { bounds = bounds.union(CGRect(origin: point, size: .zero)) }
            if let center, let label = labelSizes[index] {
                let width = cross(label), height = main(label)
                // With room for the plate the view draws behind the words.
                bounds = bounds.union(CGRect(x: center.x - width / 2, y: center.y - height / 2, width: width, height: height)
                    .insetBy(dx: -Self.labelPlate, dy: -Self.labelPlate))
            }
        }
        let shift = CGPoint(x: -bounds.minX, y: -bounds.minY)
        func moved(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x + shift.x, y: point.y + shift.y) }
        let mainExtent = bounds.height

        // Back to the screen: swap axes for side-by-side ranks, mirror for upward and leftward.
        let direction = diagram.direction
        func place(_ point: CGPoint) -> CGPoint {
            let point = moved(point)
            return switch direction {
            case .down: point
            case .up: CGPoint(x: point.x, y: mainExtent - point.y)
            case .right: CGPoint(x: point.y, y: point.x)
            case .left: CGPoint(x: mainExtent - point.y, y: point.x)
            }
        }
        func place(_ rect: CGRect) -> CGRect {
            let a = place(CGPoint(x: rect.minX, y: rect.minY))
            let b = place(CGPoint(x: rect.maxX, y: rect.maxY))
            return CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
        }
        frames = abstract.map(place)
        routes = abstractRoutes.map { Route(edge: $0.0, points: $0.1.map(place), labelCenter: $0.2.map(place)) }
        size = vertical
            ? CGSize(width: bounds.width, height: mainExtent)
            : CGSize(width: mainExtent, height: bounds.width)
    }

    /// A line to the same or an earlier rank, in (cross, main) terms. It runs in a lane past the
    /// outermost node of every rank it spans, on the side where both its ends are outermost in
    /// their rows, leaving and entering them from that side. When neither side has both ends
    /// outermost, it leaves the source's far edge off center, runs in the gap beside the source's
    /// row to the lane, and comes back through the gap beside the target's row.
    static func lane(
        from: Int, to: Int, label: CGFloat?, frames: [CGRect], ranks: [Int], order: [[Int]],
        rankStart: [CGFloat], depth: [CGFloat], outer: inout [CGFloat: CGFloat]
    ) -> (points: [CGPoint], labelCenter: CGPoint?) {
        let source = frames[from], target = frames[to]
        let (sourceRank, targetRank) = (ranks[from], ranks[to])
        func outermost(_ node: Int, _ side: CGFloat) -> Bool {
            side > 0 ? order[ranks[node]].last == node : order[ranks[node]].first == node
        }
        let side: CGFloat = [1, -1].first { outermost(from, $0) && outermost(to, $0) } ?? 1
        let besideRows = outermost(from, side) && outermost(to, side)

        // Past every node in the ranks the line spans, and past the lanes already on that side.
        let spanned = order[min(sourceRank, targetRank)...max(sourceRank, targetRank)].joined()
        let nodes = spanned.map { side > 0 ? frames[$0].maxX : frames[$0].minX }
        let edge = side > 0 ? nodes.max() ?? 0 : nodes.min() ?? 0
        let half = (label ?? 0) / 2
        var lane = edge + side * (nodeGap + half)
        if let taken = outer[side] {
            lane = side > 0 ? max(lane, taken + laneGap + half) : min(lane, taken - laneGap - half)
        }
        outer[side] = lane + side * half

        let points: [CGPoint]
        if besideRows {
            let start = CGPoint(x: side > 0 ? source.maxX : source.minX, y: source.midY)
            let end = CGPoint(x: side > 0 ? target.maxX : target.minX, y: target.midY)
            points = [start, CGPoint(x: lane, y: start.y), CGPoint(x: lane, y: end.y), end]
        } else {
            // Off center, so it never shares a point with a line going forward.
            let startX = source.midX + side * min(source.width / 4, 12)
            let endX = target.midX + side * min(target.width / 4, 12)
            let above = rankStart[sourceRank] - drop / 2
            let below = rankStart[targetRank] + depth[targetRank] + drop / 2
            points = [
                CGPoint(x: startX, y: source.minY), CGPoint(x: startX, y: above), CGPoint(x: lane, y: above),
                CGPoint(x: lane, y: below), CGPoint(x: endX, y: below), CGPoint(x: endX, y: target.maxY),
            ]
        }
        let labelCenter = label.map { _ in CGPoint(x: lane, y: (points[1].y + points[points.count - 2].y) / 2) }
        return (points, labelCenter)
    }

    /// Each node's rank: the longest path to it from a node nothing points at, with the lines
    /// that close a loop turned around first so every loop still has a start.
    static func ranks(count: Int, edges: [MermaidDiagram.Edge]) -> [Int] {
        var outgoing = [[Int]](repeating: [], count: count)
        for edge in edges where edge.from != edge.to { outgoing[edge.from].append(edge.to) }

        // Depth-first from each node in order: a line to a node still on the stack closes a loop.
        var state = [UInt8](repeating: 0, count: count) // 0 new, 1 on the stack, 2 done
        var acyclic = [[Int]](repeating: [], count: count)
        for root in 0..<count where state[root] == 0 {
            var stack: [(node: Int, next: Int)] = [(root, 0)]
            state[root] = 1
            while let top = stack.last {
                if top.next < outgoing[top.node].count {
                    stack[stack.count - 1].next += 1
                    let to = outgoing[top.node][top.next]
                    switch state[to] {
                    case 0:
                        acyclic[top.node].append(to)
                        state[to] = 1
                        stack.append((to, 0))
                    case 1:
                        acyclic[to].append(top.node)
                    default:
                        acyclic[top.node].append(to)
                    }
                } else {
                    state[top.node] = 2
                    stack.removeLast()
                }
            }
        }

        // Longest path over the loop-free lines, in topological order.
        var incoming = [Int](repeating: 0, count: count)
        for targets in acyclic { for to in targets { incoming[to] += 1 } }
        var rank = [Int](repeating: 0, count: count)
        var queue = (0..<count).filter { incoming[$0] == 0 }
        var head = 0
        while head < queue.count {
            let node = queue[head]
            head += 1
            for to in acyclic[node] {
                rank[to] = max(rank[to], rank[node] + 1)
                incoming[to] -= 1
                if incoming[to] == 0 { queue.append(to) }
            }
        }
        return rank
    }

    /// Nodes in each rank, first in the order they were written, then swept down and up a few
    /// times toward the average place of their neighbours in the rank before.
    static func order(ranks: [Int], rankCount: Int, edges: [MermaidDiagram.Edge]) -> [[Int]] {
        var order = [[Int]](repeating: [], count: rankCount)
        for (node, rank) in ranks.enumerated() { order[rank].append(node) }
        var neighbours = [[Int]](repeating: [], count: ranks.count)
        for edge in edges where edge.from != edge.to {
            neighbours[edge.from].append(edge.to)
            neighbours[edge.to].append(edge.from)
        }
        guard rankCount > 1 else { return order }

        func sweep(_ rank: Int, against other: Int) {
            var place = [Int: Double]()
            for (index, node) in order[other].enumerated() { place[node] = Double(index) }
            let keyed = order[rank].enumerated().map { index, node -> (Int, Double) in
                let around = neighbours[node].compactMap { place[$0] }
                let key = around.isEmpty ? Double(index) : around.reduce(0, +) / Double(around.count)
                return (node, key)
            }
            // A stable sort keeps the written order between equals.
            order[rank] = keyed.enumerated()
                .sorted { ($0.element.1, $0.offset) < ($1.element.1, $1.offset) }
                .map(\.element.0)
        }
        for _ in 0..<4 {
            for rank in 1..<rankCount { sweep(rank, against: rank - 1) }
            for rank in stride(from: rankCount - 2, through: 0, by: -1) { sweep(rank, against: rank + 1) }
        }
        return order
    }
}
