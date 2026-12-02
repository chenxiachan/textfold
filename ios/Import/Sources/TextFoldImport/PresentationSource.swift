import Foundation

enum PresentationSource {
    typealias Relationships = [String: ImportArchive.Relationship]

    static func read(_ archive: ImportArchive, title: String) throws -> ImportSource {
        let part = try archive.officePart("ppt/presentation.xml")
        let root = try archive.xml(part)
        guard root.name == "presentation", let slides = root.first("sldIdLst") else {
            throw TextFoldImportError.invalidArchive
        }
        let relationships = try archive.relationships(part)
        var elements: [Element] = []
        for (index, slide) in slides.all("sldId").enumerated() {
            guard let rel = slide["r:id"].flatMap({ relationships[$0] }), !rel.external,
                  rel.type.hasSuffix("/slide") else { throw TextFoldImportError.invalidArchive }
            let content = try archive.xml(rel.target)
            guard content.name == "sld", let tree = content.first("cSld")?.first("spTree") else {
                throw TextFoldImportError.invalidArchive
            }
            let rels = try archive.relationships(rel.target)
            let shapes = shapes(in: tree)
            let titles = shapes.filter { ["title", "ctrTitle"].contains(placeholder($0.node) ?? "") }
            let heading = titles.flatMap { $0.node.first("txBody")?.all("p") ?? [] }.map {
                paragraph($0, relationships: rels).visibleText.trimmed
            }.filter { !$0.isEmpty }.joined(separator: " ")

            var ordered = shapes.filter {
                !["title", "ctrTitle", "dt", "ftr", "sldNum", "hdr"].contains(placeholder($0.node) ?? "")
            }
            if ordered.allSatisfy({ $0.position != nil }) {
                ordered = ordered.enumerated().sorted {
                    let a = $0.element.position ?? (0, 0)
                    let b = $1.element.position ?? (0, 0)
                    return (Int(floor(Double(a.y) / 228_600)), a.x, $0.offset)
                        < (Int(floor(Double(b.y) / 228_600)), b.x, $1.offset)
                }.map(\.element)
            }
            var blocks: [Element] = []
            for shape in ordered {
                let node = shape.node
                switch node.name {
                case "sp":
                    guard let body = node.first("txBody") else { continue }
                    let ph = placeholder(node)
                    let paragraphs = paragraphs(body, relationships: rels, bulleted: ph == "body" || ph == "obj")
                    let name = node.descendant("cNvPr")?["name"]?.lowercased() ?? ""
                    if paragraphs.count == 1, let label = paragraphs.first, label.tag == "p",
                       let last = blocks.last, ["img", "table"].contains(last.tag),
                       name.contains("caption") || !matches(#"(?i)^(fig(?:ure)?\.?|table)\s+\d+\b"#, in: label.visibleText.trimmed).isEmpty {
                        blocks.removeLast()
                        let caption = Element("figcaption", children: label.children)
                        if last.tag == "img" {
                            blocks.append(Element("figure", children: [.element(last), .element(caption)]))
                        } else {
                            var table = last
                            table.children.insert(.element(caption), at: 0)
                            blocks.append(table)
                        }
                    } else { blocks += paragraphs }
                case "pic":
                    let key = node.descendant("blip")?["r:embed"]
                    let prop = node.descendant("cNvPr")
                    let alt = prop?["descr"]?.nonempty ?? prop?["title"] ?? ""
                    let target = key.flatMap { rels[$0] }.flatMap { $0.external ? nil : $0.target }
                    blocks.append(try archive.image(target, alt: alt))
                case "graphicFrame":
                    if let table = node.descendant("tbl") { blocks.append(tableElement(table, relationships: rels)) }
                default: break
                }
            }
            let noteLinks = rels.values.filter { !$0.external && $0.type.hasSuffix("/notesSlide") }
            for link in noteLinks.sorted(by: { $0.target < $1.target }) {
                let notes = try archive.xml(link.target)
                let noteRels = try archive.relationships(link.target)
                for shape in notes.descendants("sp") where placeholder(shape) == "body" {
                    if let body = shape.first("txBody") { blocks += paragraphs(body, relationships: noteRels) }
                }
            }
            if !heading.isEmpty || blocks.contains(where: { !$0.visibleText.trimmed.isEmpty || $0.tag == "img" || $0.tag == "table" }) {
                elements.append(importText("h2", heading.nonempty ?? "Slide \(index + 1)", attributes: ["id": rel.target]))
                elements += blocks
            }
        }
        return try archive.officeMetadata(title: title, elements: elements)
    }

    private struct Shape {
        let node: ArchiveXML
        let position: (y: Int, x: Int)?
    }

    private static func shapes(in tree: ArchiveXML, at groupPosition: (y: Int, x: Int)? = nil) -> [Shape] {
        tree.children.flatMap { node in
            let offset = node.first("spPr")?.first("xfrm")?.first("off")
                ?? node.first("grpSpPr")?.first("xfrm")?.first("off")
                ?? node.first("xfrm")?.first("off")
            let position = groupPosition ?? offset.map { ($0["y"].flatMap(Int.init) ?? 0, $0["x"].flatMap(Int.init) ?? 0) }
            switch node.name {
            case "sp", "pic", "graphicFrame", "cxnSp": return [Shape(node: node, position: position)]
            case "grpSp": return shapes(in: node, at: position)
            case "AlternateContent":
                return (node.first("Choice") ?? node.first("Fallback")).map { shapes(in: $0, at: groupPosition) } ?? []
            default: return []
            }
        }
    }

    private static func placeholder(_ node: ArchiveXML) -> String? {
        node.descendant("ph").map { $0["type"] ?? "body" }
    }

    private static func paragraphs(_ body: ArchiveXML, relationships: Relationships, bulleted: Bool = false) -> [Element] {
        var result: [Element] = []
        var items: [Content] = []
        var listTag = "ul"
        var start = "1"
        func flush() {
            guard !items.isEmpty else { return }
            result.append(Element(listTag, attributes: ["start": start], children: items))
            items = []
        }
        for p in body.all("p") {
            let block = paragraph(p, relationships: relationships)
            let properties = p.first("pPr")
            let auto = properties?.first("buAutoNum")
            let bullet = properties?.first("buNone") == nil && (bulleted || auto != nil || properties?.first("buChar") != nil)
            if bullet, !block.visibleText.trimmed.isEmpty, !block.elements.contains(where: \.displayMath) {
                let tag = auto == nil ? "ul" : "ol"
                if tag != listTag { flush() }
                if items.isEmpty { start = auto?["startAt"] ?? "1" }
                listTag = tag
                items.append(.element(Element("li", children: block.children)))
            } else {
                flush()
                result.append(block)
            }
        }
        flush()
        return result
    }

    private static func paragraph(_ node: ArchiveXML, relationships: Relationships) -> Element {
        Element("p", children: runs(node, relationships: relationships))
    }

    private static func runs(_ node: ArchiveXML, relationships: Relationships) -> [Content] {
        node.children.flatMap { child -> [Content] in
            switch child.name {
            case "r", "fld":
                guard let text = child.first("t")?.text, !text.isEmpty else { return [] }
                let p = child.first("rPr")
                var result = styledOfficeRun([.text(text)], bold: officeFlag(p?["b"]), italic: officeFlag(p?["i"]))
                if let id = p?.first("hlinkClick")?["r:id"], let rel = relationships[id] {
                    let href = rel.external ? rel.target : "#" + rel.target
                    result = [.element(Element("a", attributes: ["href": href], children: result))]
                }
                return result
            case "br": return [.element(Element("br"))]
            case "m":
                return (child.descendant("oMathPara") ?? child.descendant("oMath")).map { [.element(OfficeMath.element($0))] } ?? []
            case "oMath", "oMathPara": return [.element(OfficeMath.element(child))]
            case "AlternateContent":
                return (child.first("Choice") ?? child.first("Fallback")).map { runs($0, relationships: relationships) } ?? []
            default: return []
            }
        }
    }

    private static func tableElement(_ table: ArchiveXML, relationships: Relationships) -> Element {
        let header = officeFlag(table.first("tblPr")?["firstRow"])
        let rows = table.all("tr").enumerated().map { index, row in
            let cells: [Content] = row.all("tc").compactMap { cell in
                guard !officeFlag(cell["hMerge"]), !officeFlag(cell["vMerge"]) else { return nil }
                var attributes: [String: String] = [:]
                attributes["colspan"] = cell["gridSpan"]
                attributes["rowspan"] = cell["rowSpan"]
                let paragraphs = cell.first("txBody")?.all("p") ?? []
                return .element(Element(index == 0 && header ? "th" : "td", attributes: attributes,
                                        children: paragraphs.map { .element(paragraph($0, relationships: relationships)) }))
            }
            return Element("tr", children: cells)
        }
        return Element("table", children: rows.map(Content.element))
    }
}
