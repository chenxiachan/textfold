import Foundation

public struct TextFoldNativeDocument: Decodable, Sendable {
    public let blocks: [Block]
    public var title: String { meta.title ?? "" }
    public var language: String? { meta.lang }

    let meta: Metadata
    let atoms: [String: Atom]
    let atomMarkup: [String: [Markup]]
    let units: [String: Unit]
    let chunks: [String: Chunk]
    private let aliases: [String: String]
    private let anchors: [String: String]
    private let referenceEdges: [String: [Edge]]

    public init(data: Data) throws {
        self = try JSONDecoder().decode(Self.self, from: data)
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        meta = try values.decode(Metadata.self, forKey: .meta)
        atoms = try values.decode([String: Atom].self, forKey: .atoms)
        atomMarkup = atoms.mapValues { Markup.parse($0.html ?? "") }
        units = try values.decode([String: Unit].self, forKey: .units)
        let chunks = try values.decode([Chunk].self, forKey: .chunks)
        self.chunks = Dictionary(chunks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let records = try values.decode([Block.Record].self, forKey: .blocks)
        let bib = Markup.parse(try values.decodeIfPresent(String.self, forKey: .bib) ?? "")
        var blocks = records.enumerated().map { Block(index: $0.offset, record: $0.element) }
        if !bib.isEmpty {
            blocks.append(Block(index: blocks.count, record: .init(k: "bib", id: "textfold-bibliography")))
            let entries = bib.flatMap { item in
                if let element = item.element, ["ol", "ul"].contains(element.tag) { return element.children }
                return [item]
            }
            for entry in entries where entry.element != nil || !entry.text.allSatisfy(\.isWhitespace) {
                blocks.append(Block(index: blocks.count, record: .init(k: "bib_entry"), markup: [entry]))
            }
        }
        self.blocks = blocks
        let aliases = try values.decodeIfPresent([String: String].self, forKey: .alias) ?? [:]
        self.aliases = aliases
        let edges = try values.decodeIfPresent([Edge].self, forKey: .edges) ?? []
        referenceEdges = Dictionary(grouping: edges.filter { $0.rel == "ref" }, by: \.f)

        var anchors: [String: String] = [:]
        for block in blocks {
            guard let anchor = block.anchor else { continue }
            anchors[anchor] = anchor
        }
        for block in blocks {
            guard let anchor = block.anchor else { continue }
            if let caption = block.record.cap, anchors[caption] == nil { anchors[caption] = anchor }
            for fragment in block.markup.flatMap(\.ids) where anchors[fragment] == nil {
                anchors[fragment] = anchor
            }
        }
        self.anchors = anchors
    }

    private enum CodingKeys: String, CodingKey {
        case meta, atoms, units, chunks, blocks, bib, alias, edges
    }

    public struct Block: Identifiable, Sendable {
        public let id: Int
        public var kind: String { record.k }
        public var sectionID: String? { record.chunk }
        public var unitID: String? { record.u }
        public var captionUnitID: String? { record.cap }
        public var anchor: String? {
            switch kind {
            case "h": return sectionID
            case "u": return unitID
            case "box_end": return nil
            default: return record.id ?? markup.lazy.flatMap(\.ids).first
            }
        }

        fileprivate init(index: Int, record: Record, markup: [Markup]? = nil) {
            self.id = index
            self.record = record
            self.markup = markup ?? Markup.parse(record.html ?? "")
        }

        let record: Record
        let markup: [Markup]

        struct Record: Decodable, Sendable {
            let k: String
            let u: String?
            let id: String?
            let chunk: String?
            let html: String?
            let kind: String?
            let label: String?
            let cap: String?
            let title: String?
            let text: String?

            init(k: String, id: String? = nil) {
                self.k = k
                self.id = id
                u = nil
                chunk = nil
                html = nil
                kind = nil
                label = nil
                cap = nil
                title = nil
                text = nil
            }
        }
    }

    struct Metadata: Decodable, Sendable {
        let title: String?
        let lang: String?
        let html_url: String?
        let abs_url: String?
    }

    struct Atom: Decodable, Sendable {
        let kind: String
        let html: String?
        let alt: String?
        let text: String?
    }

    struct Unit: Decodable, Sendable {
        let toks: [Token]
        let marker: String?
        let depth: Int?
    }

    public struct Token: Decodable, Sendable {
        let t: String?
        let a: String?
        let x: String?
        let f: String?
        let spaced: Bool

        public init(
            text: String? = nil, atomID: String? = nil, tex: String? = nil,
            font: String? = nil, spaceAfter: Bool = false
        ) {
            t = text
            a = atomID
            x = tex
            f = font
            spaced = spaceAfter
        }

        public init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: Keys.self)
            t = try values.decodeIfPresent(String.self, forKey: .t)
            a = try values.decodeIfPresent(String.self, forKey: .a)
            x = try values.decodeIfPresent(String.self, forKey: .x)
            f = try values.decodeIfPresent(String.self, forKey: .f)
            spaced = (try? values.decode(Int.self, forKey: .s)).map { $0 != 0 }
                ?? (try? values.decode(Bool.self, forKey: .s)) ?? false
        }

        private enum Keys: String, CodingKey { case t, a, x, f, s }
    }

    struct Chunk: Decodable, Sendable {
        let id: String
        let title: String?
        let html: String?
        let num: String?
        let level: Int?
    }

    struct Edge: Decodable, Sendable {
        let f: String
        let t: String
        let rel: String?
        let via: String?
    }

    private var webSource: URL? {
        [meta.html_url, meta.abs_url].compactMap { $0.flatMap { URL(string: $0) } }.first(where: Self.isWeb)
    }

    func link(_ href: String, unit: String? = nil, atom: String? = nil) -> URL? {
        let href = href.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !href.isEmpty else { return nil }
        let resolved = URL(string: href, relativeTo: webSource)?.absoluteURL
        let fragment = resolved?.fragment(percentEncoded: false)
            ?? (href.hasPrefix("#") ? String(href.dropFirst()).removingPercentEncoding : nil)
        if let fragment, !fragment.isEmpty,
           href.hasPrefix("#") || Self.page(resolved) == Self.page(webSource) {
            if let anchor = resolve(fragment) { return Self.anchorURL(anchor) }
            if let unit, let atom,
               let edge = referenceEdges[unit]?.first(where: { $0.via == atom }),
               let anchor = resolve(edge.t) { return Self.anchorURL(anchor) }
            if href.hasPrefix("#") { return nil }
        }
        guard let resolved, Self.isWeb(resolved) || resolved.scheme?.lowercased() == "mailto" else { return nil }
        return resolved
    }

    private func resolve(_ fragment: String) -> String? {
        var id = fragment
        var visited: Set<String> = []
        while visited.insert(id).inserted {
            if let anchor = anchors[id] { return anchor }
            guard let alias = aliases[id] else { return nil }
            id = alias
        }
        return nil
    }

    private static func isWeb(_ url: URL) -> Bool {
        ["https", "http"].contains(url.scheme?.lowercased() ?? "") && url.host != nil
    }

    private static func page(_ url: URL?) -> String? {
        guard let url, var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        components.fragment = nil
        if components.path.isEmpty { components.path = "/" }
        return components.string
    }

    private static let anchorScheme = "textfold-native-anchor"

    private static func anchorURL(_ id: String) -> URL? {
        var components = URLComponents()
        components.scheme = anchorScheme
        components.host = "document"
        components.queryItems = [URLQueryItem(name: "id", value: id)]
        return components.url
    }

    static func anchor(from url: URL) -> String? {
        guard url.scheme == anchorScheme else { return nil }
        return URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "id" }?.value
    }
}
