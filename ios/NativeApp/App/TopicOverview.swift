import SwiftUI

struct NativeTopics {
    enum ID: Hashable {
        case root, section(String), passage(String)
    }

    struct Node {
        let title: String
        var role: String? = nil
        var children: [ID] = []
    }

    struct Link: Hashable {
        let target: String
        let title: String
        let relation: String
        var incoming = false
    }

    private(set) var nodes: [ID: Node] = [.root: Node(title: "")]
    private(set) var links: [String: [Link]] = [:]

    func ancestors(of target: ID) -> [ID] {
        func path(from id: ID) -> [ID]? {
            if id == target { return [] }
            for child in nodes[id]?.children ?? [] {
                if let remainder = path(from: child) { return [id] + remainder }
            }
            return nil
        }
        return path(from: .root) ?? []
    }

    init(document: NativeDocument, anchors: [String], topic: (NativeDocument.Unit) -> String) {
        var stack: [(level: Int, id: ID)] = [(0, .root)]
        var seen: Set<String> = []
        let sectionIDs = Set(document.chunks.map(\.id))
        let unitsBySection = Dictionary(grouping: document.unitOrder) { document.units[$0]?.chunk }
        let listed = Set(document.chunks.flatMap(\.units))

        func addPassage(_ id: String, to parent: ID) {
            guard seen.insert(id).inserted, let unit = document.units[id] else { return }
            let title = topic(unit).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { return }
            nodes[.passage(id)] = Node(title: title, role: unit.lad?.role ?? unit.role)
            nodes[parent]?.children.append(.passage(id))
        }

        for section in document.chunks {
            let id = ID.section(section.id)
            let title = [section.num, section.title].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
            if !title.isEmpty, nodes[id] == nil {
                let level = max(1, section.level ?? 2)
                while let parent = stack.last, parent.level >= level { stack.removeLast() }
                nodes[id] = Node(title: title)
                nodes[stack.last?.id ?? .root]?.children.append(id)
                stack.append((level, id))
            }
            let parent = nodes[id] == nil ? stack.last?.id ?? .root : id
            for unit in section.units { addPassage(unit, to: parent) }
            for unit in unitsBySection[section.id] ?? [] where !listed.contains(unit) {
                addPassage(unit, to: parent)
            }
        }
        for id in document.unitOrder { addPassage(id, to: .root) }

        let anchors = Set(anchors)
        for edge in document.edges ?? [] {
            guard let source = edge.f, let target = edge.t, let relation = edge.rel,
                  let sourceNode = nodes[.passage(source)] else { continue }
            let row: String
            let title: String
            switch edge.tk {
            case "unit":
                guard target != source, let node = nodes[.passage(target)] else { continue }
                row = target
                title = node.title
                links[target, default: []].append(Link(target: source, title: sourceNode.title, relation: relation, incoming: true))
            case "chunk":
                guard sectionIDs.contains(target), anchors.contains(target) else { continue }
                row = target
                title = nodes[.section(target)]?.title ?? target
            case "eq", "fig", "bib", "box":
                let prefixed = "eq:" + target
                row = edge.tk == "eq" && anchors.contains(prefixed) ? prefixed : target
                guard anchors.contains(row) else { continue }
                title = document.blocks.first { $0.id == row }?.label.flatMap { $0.isEmpty ? nil : $0 } ?? target
            default:
                continue
            }
            links[source, default: []].append(Link(target: row, title: title, relation: relation))
        }
        links = links.mapValues { entries in
            var seen: Set<Link> = []
            return entries.filter { seen.insert($0).inserted }
        }
    }
}

struct NativeTopicView: View {
    let title: String
    let topics: NativeTopics
    let textSize: CGFloat
    var sectionFont: Font { .system(size: textSize * 0.9, weight: .semibold, design: .serif) }
    let map: Bool
    @Binding var collapsed: Set<NativeTopics.ID>
    let focalScroll: NativePinchScroll
    @State private var position = ScrollPosition()
    let selectedID: String?
    let initialOffset: CGPoint?
    let namespace: Namespace.ID?
    let onOpen: (String) -> Void

    var body: some View {
        ScrollViewReader { reader in
            topicScroll
                .scrollPosition($position)
                .onScrollGeometryChange(for: CGPoint.self) { geometry in
                    CGPoint(x: geometry.contentOffset.x + geometry.contentInsets.leading,
                            y: geometry.contentOffset.y + geometry.contentInsets.top)
                } action: { _, offset in
                    focalScroll.topicOffsets[map] = offset
                }
                .onAppear {
                    if let initialOffset {
                        position.scrollTo(point: initialOffset)
                    } else if let id = selectedID, topics.nodes[.passage(id)] != nil {
                        reader.scrollTo(id, anchor: .center)
                    }
                }
        }
        .onPreferenceChange(NativePinchFrames.self) { focalScroll.update($0, topic: true) }
    }

    @ViewBuilder private var topicScroll: some View {
        if map {
            ScrollView([.horizontal, .vertical]) {
                NativeTopicBranch(id: .root, overview: self)
                    .backgroundPreferenceValue(NativeTopicAnchors.self) { anchors in
                        GeometryReader { proxy in
                            Path { path in
                                for (id, anchor) in anchors {
                                    let from = proxy[anchor]
                                    for child in topics.nodes[id]?.children ?? [] {
                                        guard let childAnchor = anchors[child] else { continue }
                                        let to = proxy[childAnchor]
                                        let mid = (from.maxX + to.minX) / 2
                                        path.move(to: CGPoint(x: from.maxX, y: from.midY))
                                        path.addCurve(to: CGPoint(x: to.minX, y: to.midY),
                                                      control1: CGPoint(x: mid, y: from.midY),
                                                      control2: CGPoint(x: mid, y: to.midY))
                                    }
                                }
                            }
                            .stroke(Color.secondary.opacity(0.5), lineWidth: 1)
                        }
                        .accessibilityHidden(true)
                    }
                    .padding(22)
                    .coordinateSpace(name: NativePinchFrames.contentSpace)
                    .background(NativePinchScrollProbe(attach: { focalScroll.topic = $0 }))
            }
            .defaultScrollAnchor(.topLeading)
            .onScrollPhaseChange { _, phase in
                if phase == .interacting { focalScroll.topicDidScroll() }
            }
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(title).font(.system(size: textSize * 1.22, weight: .semibold, design: .serif)).accessibilityAddTraits(.isHeader)
                    NativeTopicCards(id: .root, overview: self)
                }
                .frame(maxWidth: 716, alignment: .leading)
                .padding(22)
                .frame(maxWidth: .infinity)
                .coordinateSpace(name: NativePinchFrames.contentSpace)
                .background(NativePinchScrollProbe(attach: { focalScroll.topic = $0 }))
            }
            .onScrollPhaseChange { _, phase in
                if phase == .interacting { focalScroll.topicDidScroll() }
            }
        }
    }

    func tag(_ id: String, _ node: NativeTopics.Node) -> some View {
        let role = NativePassageRole(node.role)
        let color = role.color
        return HStack(spacing: 0) {
            Button { onOpen(id) } label: {
                HStack(spacing: 8) {
                    Circle().fill(color).frame(width: 6, height: 6).accessibilityHidden(true)
                    Text(node.title)
                        .font(.system(size: textSize, design: .serif))
                        .multilineTextAlignment(.leading)
                }
                .padding(.horizontal, 10)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("\(role.label). Opens the passage at Key.")
            if let links = topics.links[id], !links.isEmpty {
                Menu {
                    ForEach(links, id: \.self) { link in
                        let relation = link.relation == "ref" ? "Reference" : link.relation.replacingOccurrences(of: "_", with: " ").capitalized
                        Button { onOpen(link.target) } label: {
                            Label("\(relation) · \(link.title)",
                                  systemImage: link.incoming ? "arrow.left" : "arrow.right")
                        }
                        .accessibilityHint(link.incoming ? "Incoming link" : "Outgoing link")
                    }
                } label: {
                    Image(systemName: "link").frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel("Links for \(node.title)")
            }
        }
        .nativePinchFrame(id)
        .id(id)
        .foregroundStyle(.primary)
        .background(color.opacity(0.13), in: RoundedRectangle(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(color.opacity(0.4)).allowsHitTesting(false) }
        .modifier(NativeTopicMatch(id: id, namespace: namespace))
    }
}

struct NativeTopicMatch: ViewModifier {
    let id: String
    let namespace: Namespace.ID?

    func body(content: Content) -> some View {
        if let namespace {
            content.matchedGeometryEffect(id: id, in: namespace, properties: .position, anchor: .topLeading)
        } else {
            content
        }
    }
}

enum NativePassageRole: String {
    case context, gap, claim, method, setup, result, analysis, limitation

    init(_ role: String?) {
        self = role.flatMap(Self.init(rawValue:)) ?? .context
    }

    static func badge(_ role: String?, level: ReadingLevel) -> Self? {
        switch level {
        case .takeaway, .key, .brief: Self(role)
        case .topic, .full: nil
        }
    }

    var label: String { rawValue.capitalized }

    var color: Color {
        let rgb: UInt32 = switch self {
        case .context: 0xA39C93
        case .gap: 0xD9822B
        case .claim: 0x6B5CE7
        case .method: 0x3B82C4
        case .setup: 0x7C8BA1
        case .result: 0x2E9E6A
        case .analysis: 0x0F8B8D
        case .limitation: 0xC2453D
        }
        return Color(red: Double(rgb >> 16) / 255, green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255)
    }
}

private struct NativeTopicCards: View {
    let id: NativeTopics.ID
    let overview: NativeTopicView

    var body: some View {
        if let node = overview.topics.nodes[id] {
            VStack(alignment: .leading, spacing: 12) {
                if id != .root {
                    Text(node.title).font(overview.sectionFont).accessibilityAddTraits(.isHeader)
                }
                let passages = node.children.filter { if case .passage = $0 { true } else { false } }
                if !passages.isEmpty {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 155), alignment: .leading)], alignment: .leading, spacing: 8) {
                        ForEach(passages, id: \.self) { child in
                            if case .passage(let unit) = child, let topic = overview.topics.nodes[child] {
                                overview.tag(unit, topic)
                            }
                        }
                    }
                }
                ForEach(node.children.filter { if case .section = $0 { true } else { false } }, id: \.self) { child in
                    NativeTopicCards(id: child, overview: overview)
                }
            }
            .padding(id == .root ? 0 : 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(id == .root ? Color.clear : Color(uiColor: .secondarySystemBackground),
                        in: RoundedRectangle(cornerRadius: 14))
        }
    }
}

private struct NativeTopicAnchors: PreferenceKey {
    static var defaultValue: [NativeTopics.ID: Anchor<CGRect>] { [:] }

    static func reduce(value: inout [NativeTopics.ID: Anchor<CGRect>],
                       nextValue: () -> [NativeTopics.ID: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { first, _ in first })
    }
}

private struct NativeTopicBranch: View {
    let id: NativeTopics.ID
    let overview: NativeTopicView

    var body: some View {
        if let node = overview.topics.nodes[id] {
            HStack(alignment: .top, spacing: 26) {
                label(node)
                    .frame(width: 156)
                    .anchorPreference(key: NativeTopicAnchors.self, value: .bounds) { [id: $0] }
                if !overview.collapsed.contains(id), !node.children.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(node.children, id: \.self) { child in
                            NativeTopicBranch(id: child, overview: overview)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func label(_ node: NativeTopics.Node) -> some View {
        switch id {
        case .root:
            Text(overview.title).font(.system(size: overview.textSize, weight: .semibold, design: .serif)).padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
                .accessibilityAddTraits(.isHeader)
        case .section:
            let closed = overview.collapsed.contains(id)
            Button {
                overview.focalScroll.anchor = nil
                if closed { overview.collapsed.remove(id) } else { overview.collapsed.insert(id) }
            } label: {
                Label(node.title, systemImage: closed ? "chevron.right" : "chevron.down")
                    .font(overview.sectionFont)
                    .multilineTextAlignment(.leading)
                    .padding(.horizontal, 10)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
            .disabled(node.children.isEmpty)
            .accessibilityValue(closed ? "Collapsed" : "Expanded")
        case .passage(let unit):
            overview.tag(unit, node)
        }
    }
}
