import SwiftUI

struct FlowchartView: View {
    let chart: Flowchart
    @ScaledMetric(relativeTo: .callout) private var scale = 1.0

    var body: some View {
        let placement = DiagramPlacement(chart, scale: scale)
        let nodesByID = Dictionary(uniqueKeysWithValues: chart.nodes.map { ($0.id, $0.label) })
        let outgoing = Dictionary(grouping: chart.edges, by: \.source)
        ScrollView(.horizontal) {
            ZStack(alignment: .topLeading) {
                Canvas { context, _ in
                    for (edge, line) in zip(chart.edges, placement.edges) {
                        context.stroke(line.path, with: .foreground,
                                       style: StrokeStyle(lineWidth: 1.35, dash: edge.dashed ? [4, 3] : []))
                        if edge.arrow { context.fill(line.arrowhead, with: .foreground) }
                    }
                }
                .accessibilityHidden(true)

                ForEach(Array(zip(chart.edges, placement.edges).enumerated()), id: \.offset) { entry in
                    if let label = entry.element.0.label, !label.isEmpty {
                        Text(verbatim: label)
                            .font(.caption2)
                            .padding(3)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 4))
                            .position(entry.element.1.label)
                            .accessibilityHidden(true)
                    }
                }

                ForEach(chart.nodes) { node in
                    if let rect = placement.nodes[node.id] {
                        let connections = (outgoing[node.id] ?? []).map { edge in
                            let target = nodesByID[edge.target] ?? edge.target
                            return edge.label.map { "\($0) to \(target)" } ?? "Connected to \(target)"
                        }.joined(separator: ". ")
                        Text(verbatim: node.label)
                            .font(.callout)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(width: rect.width * (node.shape == .diamond ? 0.62 : 0.82))
                            .frame(width: rect.width, height: rect.height)
                            .background {
                                FlowNodeShape(kind: node.shape).fill(.background)
                            }
                            .overlay {
                                FlowNodeShape(kind: node.shape).strokeBorder(.tint, lineWidth: 1.4)
                            }
                            .position(x: rect.midX, y: rect.midY)
                            .accessibilityHint(Text(verbatim: connections))
                    }
                }
            }
            .frame(width: placement.size.width, height: placement.size.height)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Flowchart")
    }
}

private struct FlowNodeShape: InsettableShape {
    let kind: Flowchart.Node.Shape
    var insetAmount: CGFloat = 0

    func path(in rect: CGRect) -> Path {
        let rect = rect.insetBy(dx: insetAmount, dy: insetAmount)
        switch kind {
        case .rectangle:
            return RoundedRectangle(cornerRadius: 3).path(in: rect)
        case .rounded:
            return RoundedRectangle(cornerRadius: 14).path(in: rect)
        case .circle:
            return Ellipse().path(in: rect)
        case .diamond:
            return Path { path in
                path.move(to: CGPoint(x: rect.midX, y: rect.minY))
                path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
                path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
                path.addLine(to: CGPoint(x: rect.minX, y: rect.midY))
                path.closeSubpath()
            }
        }
    }

    func inset(by amount: CGFloat) -> Self {
        Self(kind: kind, insetAmount: insetAmount + amount)
    }
}

private struct DiagramPlacement {
    struct Line {
        let start: CGPoint
        let first: CGPoint
        let second: CGPoint
        let end: CGPoint

        var path: Path {
            Path { path in
                path.move(to: start)
                path.addCurve(to: end, control1: first, control2: second)
            }
        }

        var label: CGPoint {
            CGPoint(x: (start.x + 3 * first.x + 3 * second.x + end.x) / 8,
                    y: (start.y + 3 * first.y + 3 * second.y + end.y) / 8 - 12)
        }

        var arrowhead: Path {
            let angle = atan2(end.y - second.y, end.x - second.x)
            func arm(_ offset: CGFloat) -> CGPoint {
                CGPoint(x: end.x - 8 * cos(angle + offset), y: end.y - 8 * sin(angle + offset))
            }
            return Path { path in
                path.move(to: end)
                path.addLine(to: arm(0.42))
                path.addLine(to: arm(-0.42))
                path.closeSubpath()
            }
        }

        init(_ from: CGRect, _ to: CGRect, horizontal: Bool) {
            if from == to {
                let x = from.maxX
                start = CGPoint(x: x, y: from.midY - 5)
                first = CGPoint(x: x + 30, y: from.midY - 35)
                second = CGPoint(x: x + 30, y: from.midY + 35)
                end = CGPoint(x: x, y: from.midY + 5)
            } else if abs(from.midX - to.midX) > 1 && horizontal
                        || abs(from.midY - to.midY) <= 1 {
                let forward = from.midX < to.midX
                start = CGPoint(x: forward ? from.maxX : from.minX, y: from.midY)
                end = CGPoint(x: forward ? to.minX : to.maxX, y: to.midY)
                let middle = (start.x + end.x) / 2
                first = CGPoint(x: middle, y: start.y)
                second = CGPoint(x: middle, y: end.y)
            } else {
                let forward = from.midY < to.midY
                start = CGPoint(x: from.midX, y: forward ? from.maxY : from.minY)
                end = CGPoint(x: to.midX, y: forward ? to.minY : to.maxY)
                let middle = (start.y + end.y) / 2
                first = CGPoint(x: start.x, y: middle)
                second = CGPoint(x: end.x, y: middle)
            }
        }
    }

    let size: CGSize
    let nodes: [String: CGRect]
    let edges: [Line]

    init(_ chart: Flowchart, scale: CGFloat) {
        let ranks = chart.ranks
        let horizontal = chart.direction.horizontal
        let countAcross = ranks.map(\.count).max() ?? 0
        let width = 180 * scale
        let lines = chart.nodes.map { node in
            node.label.split(separator: "\n", omittingEmptySubsequences: false).reduce(0) {
                $0 + max(1, ($1.count + 11) / 12)
            }
        }.max() ?? 1
        let height = max(56, CGFloat(lines) * 22 + 24) * scale
        let gutter = 48 * scale
        let columns = horizontal ? ranks.count : countAcross
        let rows = horizontal ? countAcross : ranks.count
        size = CGSize(width: CGFloat(columns) * (width + gutter) + gutter,
                      height: CGFloat(rows) * (height + gutter) + gutter)
        var positions: [String: CGRect] = [:]
        for (rank, group) in ranks.enumerated() {
            let offset = CGFloat(countAcross - group.count) / 2
            for (index, node) in group.enumerated() {
                let cross = CGFloat(index) + offset
                let x = (horizontal ? CGFloat(rank) : cross) * (width + gutter) + gutter
                let y = (horizontal ? cross : CGFloat(rank)) * (height + gutter) + gutter
                positions[node.id] = CGRect(x: x, y: y, width: width, height: height)
            }
        }
        nodes = positions
        edges = chart.edges.compactMap { edge in
            guard let start = positions[edge.source], let end = positions[edge.target] else { return nil }
            return Line(start, end, horizontal: horizontal)
        }
    }
}
