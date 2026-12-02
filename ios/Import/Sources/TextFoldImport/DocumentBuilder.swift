import Foundation
import NaturalLanguage

final class DocumentBuilder {
    private struct Unit {
        let id: String
        let section: String
        let role: String
        let tokens: [FoldToken]
        let sentences: [Range<Int>]
        let ladder: LocalLadder
        let extra: [String: Any]

        var json: [String: Any] {
            var result = extra
            result["id"] = id
            result["chunk"] = section
            result["role"] = role
            result["toks"] = tokens.map { $0.json() }
            result["sents"] = sentences.map { [$0.lowerBound, $0.upperBound] }
            result["lad"] = ladder.json
            return result
        }

        func projection(_ atoms: [String: FoldAtom]) -> [String: Any] {
            let phrases = sentences.map { visibleText(tokens[$0], atoms: atoms) }
            return [
                "id": id, "kind": ["para": "paragraph", "item": "list item"][role] ?? role, "role": "context",
                "full": phrases.joined(separator: " "), "sentences": phrases, "evidence": [ladder.evidence],
                "brief": [phrases[ladder.evidence]], "key": visibleText(ladder.key, atoms: atoms),
                "takeaway": visibleText(ladder.key.prefix(ladder.takeawayCount), atoms: atoms),
                "topic": visibleText(ladder.key.prefix(ladder.topicCount), atoms: atoms),
            ]
        }
    }

    private struct Section {
        let id: String
        let title: String
        let html: String
        let level: Int
        var units: [String] = []
    }

    private struct Target {
        let id: String
        let kind: String
    }

    private let base: URL?
    private var atoms: [String: FoldAtom] = [:]
    private var units: [String: Unit] = [:]
    private var order: [String] = []
    private var sections: [Section] = []
    private var blocks: [[String: Any]] = []
    private var targets: [String: Target] = [:]
    private var locations: [String: SourceLocation] = [:]
    private var counts: [String: Int] = [:]
    private var listNumber = 0
    private var topHeading = 1

    init(base: URL?) { self.base = base }

    func read(_ elements: [Element]) {
        topHeading = elements.lazy.flatMap { [$0] + $0.descendants }.compactMap(\.heading).min() ?? 1
        walk(elements)
    }

    private func walk(_ elements: [Element]) {
        for element in elements {
            if let heading = element.heading {
                let title = collapse(element.visibleText)
                let slug = title.lowercased().replacingOccurrences(of: #"[^\p{L}\p{M}\p{N}_\- ]"#, with: "",
                                                                    options: .regularExpression)
                    .replacingOccurrences(of: " ", with: "-")
                let anchor = slug.range(of: #"^[a-z0-9_-]{1,96}$"#, options: .regularExpression) != nil
                    ? slug : shortDigest(Data(title.utf8))
                let id = unique("sec-\(anchor)")
                startSection(id: id, title: title, html: element.children.map { $0.html(base: base) }.joined(),
                             level: 2 + min(3, heading - topHeading))
                register(element.attributes["id"], kind: "chunk", id: id)
                register(slug.isEmpty ? nil : slug, kind: "chunk", id: id)
            } else {
                readBlock(element)
            }
        }
    }

    private func readBlock(_ element: Element, item: (list: String, depth: Int, marker: String)? = nil) {
        if element.displayMath {
            guard !element.latex.isEmpty else { return }
            let id = unique("eq-\(shortDigest(Data(element.latex.utf8)))")
            let math = element.html(base: base)
            let html = "<table class=\"ltx_equation\" id=\"\(id)\"><tr><td class=\"ltx_eqn_cell\">\(math)</td></tr></table>"
            addBlock(["k": "eq", "id": id, "html": html])
            register(element.attributes["id"], kind: "eq", id: id)
            return
        }
        switch element.tag {
        case "ul", "ol", "dl":
            if item == nil { listNumber += 1 }
            readList(element, list: item?.list ?? "list-\(listNumber)", depth: item.map { $0.depth + 1 } ?? 0)
        case "article", "main", "section", "div", "aside", "details", "blockquote", "header":
            let count = order.count
            let firstBlock = blocks.count
            walk(HTMLSource.grouped(element.children))
            if let id = element.attributes["id"], blocks.indices.contains(firstBlock) {
                let first = blocks[firstBlock]
                if first["k"] as? String == "h", let chunk = first["chunk"] as? String, chunk != "abstract" {
                    register(id, kind: "chunk", id: chunk)
                } else if count < order.count {
                    register(id, kind: "unit", id: order[count])
                } else if let figure = first["id"] as? String, first["k"] as? String == "fig" {
                    register(id, kind: "fig", id: figure)
                }
            }
        case "table", "figure", "img":
            let table = element.tag == "table" || element.descendants.contains { $0.tag == "table" }
            addFigure(element, table: table)
        case "pre", "hr":
            if element.tag == "pre", element.text.isEmpty { return }
            addBlock(["k": "raw", "id": unique("raw"), "html": element.html(base: base)])
        default:
            let children = element.children
            if children.contains(where: {
                if case .element(let child) = $0 { return child.displayMath || ["img", "ul", "ol", "table"].contains(child.tag) }
                return false
            }) {
                for part in HTMLSource.grouped(children) { readBlock(part, item: item) }
                return
            }
            let list: [String: Any] = item.map { ["list": $0.list, "depth": $0.depth, "marker": $0.marker.htmlEscaped] } ?? [:]
            _ = addUnit(element, role: item == nil ? "para" : "item", extra: list, place: true)
        }
    }

    private func readList(_ element: Element, list: String, depth: Int) {
        var number = element.attributes["start"].flatMap(Int.init) ?? 1
        var term: [Content] = []
        for child in element.elements {
            if child.tag == "dt" { term = child.children; continue }
            if ["ul", "ol", "dl"].contains(child.tag) {
                readList(child, list: list, depth: depth + 1)
                continue
            }
            guard child.tag == "li" || child.tag == "dd" else { continue }
            let marker: String
            if element.tag == "ol" {
                if let value = child.attributes["value"].flatMap(Int.init) { number = value }
                marker = "\(number)."
                if number < Int.max { number += 1 }
            } else {
                marker = element.tag == "dl" ? "" : "•"
            }
            var parts = HTMLSource.grouped(child.children)
            if !term.isEmpty {
                if let first = parts.first, first.tag == "p" {
                    parts[0].children = term + [.text(" ")] + first.children
                } else { parts.insert(Element("p", children: term), at: 0) }
                term = []
            }
            let start = order.count
            for part in parts {
                readBlock(part, item: (list, depth, order.count == start ? marker : ""))
            }
            if start < order.count { register(child.attributes["id"], kind: "unit", id: order[start]) }
        }
    }

    private func addFigure(_ element: Element, table: Bool) {
        var figure = element
        let captionIndex = figure.children.firstIndex {
            if case .element(let child) = $0 { return ["caption", "figcaption"].contains(child.tag) }
            return false
        }
        let kind = table ? "table" : "figure"
        let id = unique("\(kind)-\(shortDigest(Data(element.visibleText.utf8)))")
        ensureSection()
        var caption: String?
        if let captionIndex, case .element(let child) = figure.children.remove(at: captionIndex) {
            caption = addUnit(child, role: "caption", extra: ["of": id], place: false)
        }
        if figure.tag == "figure",
           figure.children.allSatisfy({ $0.visibleText.trimmed.isEmpty }),
           !figure.descendants.contains(where: { $0.tag == "img" && $0.attributes["src"].map(safeImage) == true }) {
            // An empty figure with no caption adds nothing to the reader.
            if caption == nil { return }
        }
        let html = figure.html(base: base)
        if html.isEmpty && caption == nil { return }
        addBlock(["k": "fig", "id": id, "kind": kind, "html": html, "label": "", "cap": caption as Any? ?? NSNull()])
        register(element.attributes["id"], kind: caption == nil ? "fig" : "unit", id: caption ?? id)
        for node in element.descendants {
            register(node.attributes["id"], kind: caption == nil ? "fig" : "unit", id: caption ?? id)
        }
    }

    @discardableResult
    private func addUnit(_ element: Element, role: String, extra: [String: Any], place: Bool) -> String? {
        var tokens: [FoldToken] = []
        flatten(element.children, tokens: &tokens)
        guard tokens.contains(where: { $0.text != nil || $0.atom.flatMap { atoms[$0]?.source.isEmpty } == false }) else {
            return nil
        }
        let sentences = Sentences.ranges(tokens)
        // Match the desktop's paragraph splitting for long non-CJK prose. PDF locations are paragraph-wide.
        let cjk = tokens.filter { FoldToken.isCJK($0.text ?? "") }.count
        let split = place && sentences.count > 12 && cjk * 5 <= tokens.count && element.location == nil
        let partCount = split ? (sentences.count + 6) / 7 : 1
        let partSize = (sentences.count + partCount - 1) / partCount
        var first: String?
        ensureSection()
        for offset in stride(from: 0, to: sentences.count, by: partSize) {
            let group = sentences[offset..<min(offset + partSize, sentences.count)]
            guard let lower = group.first?.lowerBound, let upper = group.last?.upperBound else { continue }
            let full = Array(tokens[lower..<upper])
            let spans = group.map { ($0.lowerBound - lower)..<($0.upperBound - lower) }
            let id = unique("p-\(shortDigest(Data(visibleText(full, atoms: atoms).utf8)))")
            let section = sections[sections.count - 1].id
            var fields = extra
            if offset > 0 && role == "item" { fields["marker"] = "" }
            let unit = Unit(id: id, section: section, role: role, tokens: full, sentences: spans,
                            ladder: LocalLadder(tokens: full, sentences: spans), extra: fields)
            units[id] = unit
            order.append(id)
            sections[sections.count - 1].units.append(id)
            if place { addBlock(["k": "u", "u": id]) }
            if let location = element.location { locations[id] = location }
            if first == nil { first = id }
        }
        if let first {
            register(element.attributes["id"], kind: "unit", id: first)
            for node in element.descendants { register(node.attributes["id"], kind: "unit", id: first) }
        }
        return first
    }

    private func flatten(_ children: [Content], tokens: inout [FoldToken], fonts: Set<String> = []) {
        for child in children {
            switch child {
            case .text(let text):
                FoldToken.append(text: text, font: fonts.isEmpty ? nil : fonts.sorted().joined(separator: " "), to: &tokens)
            case .element(let element):
                if element.tag == "br" {
                    if !tokens.isEmpty { tokens[tokens.count - 1].space = true }
                } else if element.tag == "source-note" {
                    addAtom(FoldAtom(kind: "note", html: element.html(base: base), text: ""), to: &tokens)
                } else if element.tag == "img" {
                    let text = element.attributes["alt"] ?? ""
                    addAtom(FoldAtom(kind: "html", html: element.html(base: base), text: text), to: &tokens)
                } else if element.isMath {
                    if !element.latex.isEmpty {
                        addAtom(FoldAtom(kind: "math", html: element.html(base: base), text: "", latex: element.latex),
                                to: &tokens)
                    }
                } else if element.tag == "a", let href = element.attributes["href"], let safe = linkURL(href, base: base),
                          !element.text.trimmed.isEmpty {
                    let fragment = safe.hasPrefix("#") ? String(safe.dropFirst()).removingPercentEncoding : nil
                    addAtom(FoldAtom(kind: "ref", html: element.html(base: base), text: collapse(element.text),
                                     fragment: fragment), to: &tokens)
                } else if ["code", "kbd", "samp", "sub", "sup", "del", "s", "cite"].contains(element.tag) {
                    let text = element.text
                    if !text.isEmpty { addAtom(FoldAtom(kind: "html", html: element.html(base: base), text: text), to: &tokens) }
                } else {
                    var next = fonts
                    if ["b", "strong"].contains(element.tag) { next.insert("ltx_font_bold") }
                    if ["em", "i"].contains(element.tag) { next.insert("ltx_font_italic") }
                    flatten(element.children, tokens: &tokens, fonts: next)
                }
            }
        }
    }

    private func addAtom(_ atom: FoldAtom, to tokens: inout [FoldToken]) {
        let id = "a\(atoms.count)"
        atoms[id] = atom
        tokens.append(FoldToken(atom: id))
    }

    private func unique(_ stem: String) -> String {
        let number = counts[stem, default: 0] + 1
        counts[stem] = number
        guard number > 1 else { return stem }
        // Paragraph IDs use the desktop's duplicate suffix. Section slugs can already contain a numeric suffix.
        return stem.hasPrefix("sec-") ? "\(stem)~\(number)" : "\(stem)-\(number)"
    }

    private func register(_ name: String?, kind: String, id: String) {
        guard let name, !name.isEmpty, name != "__proto__", name != "constructor", name != "prototype",
              targets[name] == nil else { return }
        targets[name] = Target(id: id, kind: kind)
    }

    private func ensureSection() {
        if sections.isEmpty { startSection(id: "abstract", title: "", html: "", level: 2) }
    }

    private func startSection(id: String, title: String, html: String, level: Int) {
        sections.append(Section(id: id, title: title, html: html, level: level))
        register(id, kind: "chunk", id: id)
        addBlock(["k": "h"])
    }

    private func addBlock(_ fields: [String: Any]) {
        ensureSection()
        var block = fields
        block["chunk"] = sections[sections.count - 1].id
        blocks.append(block)
    }

    private func referenceEdges() -> [[String: String]] {
        var result: [[String: String]] = []
        var seen: Set<String> = []
        for id in order {
            guard let unit = units[id] else { continue }
            for token in unit.tokens {
                guard let atom = token.atom, let fragment = atoms[atom]?.fragment, let target = targets[fragment],
                      target.id != id, seen.insert("\(id):\(target.id)").inserted else { continue }
                result.append(["f": id, "t": target.id, "tk": target.kind, "rel": "ref", "via": atom])
            }
        }
        return result
    }

    func finish(
        id: String, kind: String, file: String, original: Data, source: ImportSource, language: String?, origin: URL?
    ) throws -> TextFoldImportedDocument {
        guard blocks.contains(where: { ($0["k"] as? String) != "h" }) || sections.contains(where: { !$0.title.isEmpty }) else {
            throw TextFoldImportError.noReadableContent
        }
        let sample = order.lazy.prefix(32).compactMap { self.units[$0] }.map {
            visibleText($0.tokens.prefix(100), atoms: self.atoms)
        }.joined(separator: " ")
        let requested = language?.trimmed ?? ""
        let lang = languageCode(requested.isEmpty ? detectLanguage(sample.isEmpty ? source.title : sample) : requested)
        let url = origin?.absoluteString ?? ""
        var meta: [String: Any] = [
            "id": id, "version": "", "title": source.title, "authors": source.authors, "date": source.date,
            "source": ["kind": kind, "name": file], "label": file, "abs_url": url, "html_url": url, "license": source.license,
            "unit_ids": "text", "lang": lang, "langs": [], "translated": [], "stale": [], "pending": [], "versions": [:],
            "history": false,
        ]
        if ["ja", "zh", "zh-Hant"].contains(lang) { meta["cjk"] = true }
        let edges = referenceEdges()
        let alias = targets.filter { $0.key != $0.value.id }.mapValues(\.id)
        let chunks: [[String: Any]] = sections.map { section in
            var data: [String: Any] = ["id": section.id, "title": section.title, "html": section.html, "num": "",
                                       "level": section.level, "app": false, "units": section.units]
            if let first = section.units.first.flatMap({ units[$0] })?.ladder {
                data["lad"] = ["take": first.key.prefix(first.takeawayCount).map { $0.json() },
                               "topic": Array(0..<first.topicCount)]
            }
            return data
        }
        var assembled: [String: Any] = [
            "meta": meta, "atoms": atoms.mapValues(\.json), "units": units.mapValues(\.json),
            "chunks": chunks, "blocks": blocks, "images": [String](), "bib": "", "edges": edges, "alias": alias,
        ]
        if !locations.isEmpty { assembled[kind == "pdf" ? "pdfmap" : "imagemap"] = locations.mapValues(\.json) }

        let projectedSections: [[String: Any]] = sections.map { section in
            let content = section.units.compactMap { units[$0]?.projection(atoms) }
            return ["id": section.id, "num": "", "title": section.title, "depth": max(1, section.level - 1),
                    "takeaway": content.first?["takeaway"] ?? "", "topic": content.first?["topic"] ?? "", "units": content]
        }
        let projection: [String: Any] = [
            "format": "textfold/doc", "version": 0, "id": id, "lang": lang,
            "title": source.title, "authors": source.authors, "date": source.date,
            "source": ["kind": kind, "url": url, "snapshot": "", "label": file, "license": source.license],
            "levels": ["topic", "takeaway", "key", "brief", "full"], "written": ["topic", "takeaway", "key"],
            "provenance": ["made_with": "TextFold Swift Import", "exported": "", "ai_generated": false,
                           "model": "", "levels_made": "", "local": true],
            "sections": projectedSections, "links": edges.filter { $0["tk"] == "unit" }.map {
                ["from": $0["f"] ?? "", "to": $0["t"] ?? "", "rel": $0["rel"] ?? ""]
            },
        ]
        return try TextFoldImportedDocument(id: id, title: source.title, fileName: file, original: original,
            assembledJSON: JSONSerialization.data(withJSONObject: assembled, options: [.sortedKeys]),
            projectionJSON: JSONSerialization.data(withJSONObject: projection, options: [.sortedKeys]))
    }

    private func languageCode(_ candidate: String) -> String {
        let value = candidate.replacingOccurrences(of: "_", with: "-").lowercased().trimmed
        if ["zh-hant", "zh-tw", "zh-hk", "zh-mo"].contains(value) { return "zh-Hant" }
        return value.split(separator: "-").first.map(String.init) ?? "en"
    }

    private func detectLanguage(_ sample: String) -> String {
        NLLanguageRecognizer.dominantLanguage(for: sample)?.rawValue ?? "en"
    }

    private func collapse(_ value: String) -> String { value.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
}
