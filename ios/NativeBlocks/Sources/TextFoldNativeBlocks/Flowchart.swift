import Foundation

struct Flowchart: Equatable, Sendable {
    enum Direction: String, Sendable {
        case lr = "LR", rl = "RL", tb = "TB", td = "TD", bt = "BT"

        var horizontal: Bool { self == .lr || self == .rl }
        var reversed: Bool { self == .rl || self == .bt }
    }

    struct Node: Equatable, Identifiable, Sendable {
        enum Shape: Sendable { case rectangle, rounded, circle, diamond }

        let id: String
        let label: String
        let shape: Shape
    }

    struct Edge: Equatable, Sendable {
        let source: String
        let target: String
        let label: String?
        let arrow: Bool
        let dashed: Bool
    }

    let direction: Direction
    let nodes: [Node]
    let edges: [Edge]

    init?(_ source: String) {
        let lines = source.split(whereSeparator: \.isNewline)
            .flatMap { $0.split(separator: ";") }
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("%%") }
        guard let header = lines.first?.split(whereSeparator: \.isWhitespace),
              header.count == 2, ["flowchart", "graph"].contains(header[0]),
              let direction = Direction(rawValue: String(header[1])) else { return nil }
        var nodes: [Node] = []
        var edges: [Edge] = []
        var indices: [String: Int] = [:]

        func add(_ node: Node, explicit: Bool) {
            if let index = indices[node.id] {
                if explicit { nodes[index] = node }
            } else {
                indices[node.id] = nodes.count
                nodes.append(node)
            }
        }

        for line in lines.dropFirst() {
            var statement = line[...]
            guard var previous = Self.consumeNode(&statement, add: add) else { return nil }
            while !statement.isEmpty {
                guard let edgeStart = Self.edgeStart.firstMatch(in: String(statement), range: NSRange(location: 0, length: statement.utf16.count)),
                      let range = Range(edgeStart.range, in: statement),
                      let op = Range(edgeStart.range(at: 1), in: statement) else { return nil }
                let kind = statement[op]
                let labelRange = Range(edgeStart.range(at: 2), in: statement)
                let label = labelRange.map { Self.label(String(statement[$0])) }
                statement = statement[range.upperBound...]
                guard let target = Self.consumeNode(&statement, add: add) else { return nil }
                edges.append(Edge(source: previous, target: target, label: label, arrow: kind.hasSuffix(">"),
                                  dashed: kind == "-.->"))
                previous = target
            }
        }

        guard !nodes.isEmpty else { return nil }
        self.direction = direction
        self.nodes = nodes
        self.edges = edges
    }

    private static let identifier = try! NSRegularExpression(pattern: #"^[\p{L}\p{N}_][\p{L}\p{M}\p{N}_-]*?(?=\s|[\[\({]|--|-\.->|==>|$)"#)
    private static let edgeStart = try! NSRegularExpression(pattern: #"^\s*(-->|-\.->|==>|---)\s*(?:\|([^|]*)\|\s*)?"#)
    private static let shapes: [(opening: String, closing: String, shape: Node.Shape)] = [
        ("((", "))", .circle), ("([", "])", .rounded), ("[", "]", .rectangle),
        ("(", ")", .rounded), ("{", "}", .diamond),
    ]

    private static func consumeNode(_ source: inout Substring, add: (Node, Bool) -> Void) -> String? {
        source = source.drop(while: \.isWhitespace)
        let string = String(source)
        guard let match = identifier.firstMatch(in: string, range: NSRange(string.startIndex..., in: string)),
              let range = Range(match.range, in: source) else { return nil }
        let id = String(source[range])
        guard !["subgraph", "end", "direction", "classDef", "class", "style", "click", "linkStyle"].contains(id) else { return nil }
        source = source[range.upperBound...].drop(while: \.isWhitespace)
        if let shape = shapes.first(where: { source.hasPrefix($0.opening) }) {
            source = source.dropFirst(shape.opening.count)
            let quoted = source.first == "\""
            let closing = (quoted ? "\"" : "") + shape.closing
            if quoted { source = source.dropFirst() }
            guard let end = source.range(of: closing) else { return nil }
            let text = label(String(source[..<end.lowerBound]))
            source = source[end.upperBound...].drop(while: \.isWhitespace)
            add(Node(id: id, label: text, shape: shape.shape), true)
        } else {
            add(Node(id: id, label: id, shape: .rectangle), false)
        }
        return id
    }

    private static func label(_ source: String) -> String {
        let value = source.trimmingCharacters(in: .whitespaces)
        let unquoted = value.first == "\"" && value.last == "\"" ? String(value.dropFirst().dropLast()) : value
        return unquoted.replacingOccurrences(of: #"(?i)<br\s*/?>"#, with: "\n", options: .regularExpression)
    }

    var ranks: [[Node]] {
        var incoming = Dictionary(grouping: edges.filter { $0.source != $0.target }, by: \.target).mapValues(\.count)
        let outgoing = Dictionary(grouping: edges.filter { $0.source != $0.target }, by: \.source)
        var queue = nodes.filter { incoming[$0.id] == nil }.map(\.id)
        var rank: [String: Int] = [:]
        var cursor = 0
        while cursor < queue.count {
            let id = queue[cursor]
            cursor += 1
            for edge in outgoing[id] ?? [] {
                rank[edge.target] = max(rank[edge.target, default: 0], rank[id, default: 0] + 1)
                incoming[edge.target, default: 0] -= 1
                if incoming[edge.target] == 0 { queue.append(edge.target) }
            }
        }
        var visited = Set(queue)
        // Break cycles in statement order while still placing their back edges.
        for node in nodes where !visited.contains(node.id) {
            visited.insert(node.id)
            for edge in outgoing[node.id] ?? [] where !visited.contains(edge.target) {
                rank[edge.target] = max(rank[edge.target, default: 0], rank[node.id, default: 0] + 1)
            }
        }
        let grouped = Dictionary(grouping: nodes) { rank[$0.id, default: 0] }
        let ordered = grouped.keys.sorted().compactMap { grouped[$0] }
        return direction.reversed ? Array(ordered.reversed()) : ordered
    }
}
