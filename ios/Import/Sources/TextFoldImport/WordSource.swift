import Foundation

struct WordSource {
    private let archive: ImportArchive
    private let root: ArchiveXML
    private let relationships: [String: ImportArchive.Relationship]
    private let styleNames: [String: String]
    private let noteParts: [String: NotePart]
    private var noteNumbers: [String: Int] = [:]
    private var noteBodies: [String: (body: [Content], bytes: Int)] = [:]
    private var noteBudget = NoteBudget()
    private var remainingCells = 250_000

    private struct NotePart {
        let nodes: [String: ArchiveXML]
        let relationships: [String: ImportArchive.Relationship]
    }

    static func read(_ archive: ImportArchive, title: String) throws -> ImportSource {
        var reader = try Self(archive)
        let elements = try reader.blocks(reader.root, relationships: reader.relationships)
        let leadingTitle = elements.first.flatMap { $0.attributes["office-title"] == "1" ? $0.visibleText.trimmed.nonempty : nil }
        var source = try archive.officeMetadata(title: leadingTitle ?? title, elements: elements)
        if leadingTitle == source.title {
            if elements.count > 1 { source.elements.removeFirst() }
            else if let heading = elements.first { source.elements = [Element("p", children: heading.children)] }
        }
        return source
    }

    private init(_ archive: ImportArchive) throws {
        self.archive = archive
        let main = try archive.officePart("word/document.xml")
        let document = try archive.xml(main)
        guard document.name == "document", let body = document.first("body") else { throw TextFoldImportError.invalidArchive }
        root = body
        relationships = try archive.relationships(main)
        let stylePart = relationships.values.first { $0.type.hasSuffix("/styles") && !$0.external }?.target
        let styles = try stylePart.map { try archive.xml($0) } ?? archive.optionalXML("word/styles.xml")
        var names: [String: String] = [:]
        for style in styles?.all("style") ?? [] {
            if let id = style["styleId"], let name = style.first("name")?["val"] { names[id] = name }
        }
        styleNames = names
        var parts: [String: NotePart] = [:]
        for kind in ["footnote", "endnote"] {
            let type = kind + "s"
            let declared = relationships.values.first { $0.type.hasSuffix("/" + type) && !$0.external }?.target
            let target = declared ?? "word/\(type).xml"
            guard let notes = try declared.map({ try archive.xml($0) }) ?? archive.optionalXML(target) else { continue }
            var nodes: [String: ArchiveXML] = [:]
            for node in notes.all(kind) {
                if let id = node["id"], node["type"] == nil || node["type"] == "normal" { nodes[id] = node }
            }
            parts[kind] = NotePart(nodes: nodes, relationships: try archive.relationships(target))
        }
        noteParts = parts
    }

    private mutating func blocks(_ container: ArchiveXML, relationships: [String: ImportArchive.Relationship],
                                 inNote: Bool = false) throws -> [Element] {
        var elements: [Element] = []
        for node in container.children {
            switch node.name {
            case "p":
                let paragraph = try self.paragraph(node, relationships: relationships, inNote: inNote)
                // Word commonly keeps a drawing and its caption in adjacent paragraphs.
                let parts = paragraph.tag == "p" ? HTMLSource.grouped(paragraph.children) : []
                if parts.isEmpty || (parts.count == 1 && parts.first?.tag == "p") {
                    elements.append(paragraph)
                } else { elements += parts }
            case "tbl": elements.append(try table(node, relationships: relationships, inNote: inNote))
            case "oMathPara": elements.append(OfficeMath.element(node))
            case "sdt":
                if let content = node.first("sdtContent") {
                    elements += try blocks(content, relationships: relationships, inNote: inNote)
                }
            case "ins", "customXml", "smartTag":
                elements += try blocks(node, relationships: relationships, inNote: inNote)
            default: break
            }
        }
        return attachCaptions(elements)
    }

    private mutating func paragraph(_ node: ArchiveXML, relationships: [String: ImportArchive.Relationship],
                                    inNote: Bool) throws -> Element {
        let pr = node.first("pPr")
        let style = pr?.first("pStyle")?["val"] ?? ""
        let name = (styleNames[style] ?? style).lowercased().filter { $0.isLetter || $0.isNumber }
        var tag = "p"
        if name == "title" { tag = "h1" }
        else if name.hasPrefix("heading"), let level = Int(name.dropFirst(7)), (1...6).contains(level) { tag = "h\(level)" }
        else if let outline = pr?.first("outlineLvl")?["val"].flatMap(Int.init), (0..<6).contains(outline) { tag = "h\(outline + 1)" }
        else if name.hasSuffix("caption") { tag = "figcaption" }
        else if name == "sourcecode" { tag = "pre" }
        var attributes: [String: String] = name == "title" ? ["office-title": "1"] : [:]
        if let bookmark = node.all("bookmarkStart").compactMap({ $0["name"] }).first { attributes["id"] = bookmark }
        let content = try inline(node.children, relationships: relationships, inNote: inNote)
        // Keep Word list paragraphs readable even when a custom numbering scheme is unavailable.
        if let numbering = pr?.first("numPr"), numbering.first("numId")?["val"] != "0", tag == "p" {
            return Element("ul", attributes: attributes, children: [.element(Element("li", children: content))])
        }
        return Element(tag, attributes: attributes, children: content)
    }

    private mutating func inline(_ nodes: [ArchiveXML], relationships: [String: ImportArchive.Relationship],
                                 inNote: Bool) throws -> [Content] {
        var result: [Content] = []
        for node in nodes {
            switch node.name {
            case "t": result.append(.text(node.text))
            case "tab", "ptab": result.append(.text(" "))
            case "noBreakHyphen": result.append(.text("‑"))
            case "br", "cr": result.append(.element(Element("br")))
            case "oMath", "oMathPara": result.append(.element(OfficeMath.element(node)))
            case "r":
                let pr = node.first("rPr")
                func on(_ tag: String) -> Bool { pr?.first(tag).map { officeFlag($0["val"] ?? "1") } ?? false }
                let content = try inline(node.children, relationships: relationships, inNote: inNote)
                let vertical = pr?.first("vertAlign")?["val"]
                // Keep drawings and display math at block level even when the run has styling.
                let styled = content.contains {
                    if case .element(let e) = $0 { return e.tag == "img" || e.displayMath }
                    return false
                } ? content : styledOfficeRun(content, bold: on("b"), italic: on("i"),
                    script: vertical == "superscript" ? "sup" : vertical == "subscript" ? "sub" : nil)
                result += styled
            case "hyperlink":
                let rel = node["r:id"].flatMap { relationships[$0] }
                let href = rel.flatMap { $0.external ? $0.target : nil } ?? node["anchor"].map { "#" + $0 }
                let content = try inline(node.children, relationships: relationships, inNote: inNote)
                if let href { result.append(.element(Element("a", attributes: ["href": href], children: content))) }
                else { result += content }
            case "bookmarkStart":
                if let id = node["name"] { result.append(.element(Element("span", attributes: ["id": id]))) }
            case "drawing", "pict":
                let properties = node.descendant("docPr") ?? node.descendant("cNvPr")
                let vector = node.descendant("imagedata")
                let description = properties?["descr"]?.nonempty ?? properties?["title"] ?? vector?["title"] ?? ""
                let key = node.descendant("blip")?["r:embed"] ?? vector?["r:id"]
                let rel = key.flatMap { relationships[$0] }
                if key != nil || !description.isEmpty {
                    result.append(.element(try archive.image(rel.flatMap { $0.external ? nil : $0.target }, alt: description)))
                }
            case "footnoteReference", "endnoteReference":
                guard !inNote, let id = node["id"] else { continue }
                let kind = String(node.name.dropLast("Reference".count))
                if let note = try footnote(kind: kind, id: id) { result.append(.element(note)) }
            case "AlternateContent":
                if let branch = node.first("Choice") ?? node.first("Fallback") {
                    result += try inline(branch.children, relationships: relationships, inNote: inNote)
                }
            case "ins", "smartTag", "customXml", "fldSimple", "sdt", "sdtContent":
                result += try inline(node.children, relationships: relationships, inNote: inNote)
            default: break
            }
        }
        return result
    }

    private mutating func footnote(kind: String, id: String) throws -> Element? {
        guard let part = noteParts[kind], let node = part.nodes[id] else { return nil }
        let key = kind + ":" + id
        if noteBodies[key] == nil {
            let content = try blocks(node, relationships: part.relationships, inNote: true)
            let body = footnoteContent(content.map(Content.element))
            let bytes = body.reduce(0) { $0 + $1.html(base: nil).utf8.count }
            noteBodies[key] = (body, bytes)
        }
        guard let note = noteBodies[key], !note.body.isEmpty else { return nil }
        let number = noteNumbers[key, default: noteNumbers.count + 1]
        noteNumbers[key] = number
        try noteBudget.consume(note.bytes)
        return sourceFootnote(String(number), body: note.body)
    }

    private mutating func table(_ table: ArchiveXML, relationships: [String: ImportArchive.Relationship],
                                inNote: Bool) throws -> Element {
        var rows: [[Element]] = []
        struct Merge {
            let row: Int
            let cell: Int
            let width: Int
        }
        var active: [Int: Merge] = [:]
        for row in table.all("tr") {
            let properties = row.first("trPr")
            let header = properties?.first("tblHeader").map { officeFlag($0["val"] ?? "1") } ?? false
            let tag = header ? "th" : "td"
            let leading = properties?.first("gridBefore")?["val"].flatMap(Int.init) ?? 0
            guard (0...1000).contains(leading) else { throw TextFoldImportError.invalidArchive }
            let rowCells = row.all("tc")
            let cost = leading + rowCells.count
            guard cost <= remainingCells else { throw TextFoldImportError.archiveTooLarge }
            remainingCells -= cost
            var column = leading
            var cells = Array(repeating: Element(tag), count: leading)
            var next: [Int: Merge] = [:]
            for cell in rowCells {
                let pr = cell.first("tcPr")
                let width = pr?.first("gridSpan")?["val"].flatMap(Int.init) ?? 1
                guard (1...1000).contains(width) else { throw TextFoldImportError.invalidArchive }
                let merge = pr?.first("vMerge")
                defer { column += width }
                if merge != nil, merge?["val"] != "restart", let previous = active[column], previous.width == width {
                    let span = rows[previous.row][previous.cell].attributes["rowspan"].flatMap(Int.init) ?? 1
                    rows[previous.row][previous.cell].attributes["rowspan"] = String(span + 1)
                    next[column] = previous
                    continue
                }
                if merge?["val"] == "restart" { next[column] = Merge(row: rows.count, cell: cells.count, width: width) }
                let attributes = width == 1 ? [:] : ["colspan": String(width)]
                cells.append(Element(tag, attributes: attributes,
                    children: try blocks(cell, relationships: relationships, inNote: inNote).map(Content.element)))
            }
            if !cells.isEmpty || !next.isEmpty { rows.append(cells) }
            active = next
        }
        return Element("table", children: rows.map { .element(Element("tr", children: $0.map(Content.element))) })
    }

    private func attachCaptions(_ elements: [Element]) -> [Element] {
        var result: [Element] = []
        var index = 0
        while index < elements.count {
            let current = elements[index]
            let next = index + 1 < elements.count ? elements[index + 1] : nil
            if current.tag == "figcaption", next?.tag == "table", let next {
                var table = next
                table.children.insert(.element(current), at: 0)
                result.append(table)
                index += 2
            } else if ["img", "table"].contains(current.tag), next?.tag == "figcaption", let next {
                if current.tag == "img" {
                    result.append(Element("figure", children: [.element(current), .element(next)]))
                } else {
                    var table = current
                    table.children.insert(.element(next), at: 0)
                    result.append(table)
                }
                index += 2
            } else {
                result.append(current)
                index += 1
            }
        }
        return result
    }
}
