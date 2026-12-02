import Foundation

func sourceFootnote(_ mark: String, body: [Content]) -> Element {
    Element("source-note", attributes: ["mark": mark], children: body)
}

func footnoteContent(_ nodes: [Content]) -> [Content] {
    var result: [Content] = []
    func append(_ nodes: [Content]) {
        let isBlock = nodes.map { node in
            if case .element(let element) = node { return HTMLSource.blocks.contains(element.tag) && element.tag != "img" }
            return false
        }
        for (index, node) in nodes.enumerated() {
            guard case .element(let element) = node else {
                if node.visibleText.trimmed.isEmpty,
                   index == 0 || index == nodes.count - 1 || isBlock[index - 1] || isBlock[index + 1] { continue }
                result.append(node)
                continue
            }
            if element.attributes["role"] == "doc-backlink" || element.css.contains("footnote-backref") {
                continue
            }
            if isBlock[index] {
                if !result.isEmpty { result.append(.element(Element("br"))) }
                append(element.children)
            } else {
                result.append(node)
            }
        }
    }
    append(nodes)
    return result
}

struct NoteBudget {
    private var remaining = 8 * 1024 * 1024

    mutating func consume(_ bytes: Int) throws {
        guard bytes <= remaining else { throw TextFoldImportError.archiveTooLarge }
        remaining -= bytes
    }
}

enum SourceFootnotes {
    static func attach(to elements: [Element], markdown: Bool = false) throws -> [Element] {
        var definitions: [String: (body: [Content], bytes: Int)] = [:]
        var referenced: Set<String> = []
        func collect(_ element: Element) {
            if let id = element.attributes["id"], isDefinition(element), definitions[id] == nil {
                let body = footnoteContent(element.children)
                definitions[id] = (body, body.reduce(0) { $0 + $1.html(base: nil).utf8.count })
            }
            if element.attributes["role"] == "doc-noteref", let target = fragment(element) { referenced.insert(target) }
            for child in element.elements { collect(child) }
        }
        for element in elements { collect(element) }

        var numbers: [String: Int] = [:]
        var budget = NoteBudget()
        func replace(_ original: Element) throws -> Content? {
            if isDefinition(original), markdown || original.attributes["id"].map(referenced.contains) == true { return nil }
            if original.attributes["role"] == "doc-noteref" {
                if let target = fragment(original), let note = definitions[target] {
                    let number = numbers[target, default: numbers.count + 1]
                    numbers[target] = number
                    try budget.consume(note.bytes)
                    return .element(sourceFootnote(markdown ? String(number) : original.text.trimmed.nonempty ?? String(number),
                                                   body: note.body))
                }
                if markdown { return .text(original.text) }
            }
            var element = original
            element.children = try element.children.compactMap { node in
                if case .element(let nested) = node { return try replace(nested) }
                return node
            }
            return .element(element)
        }
        return HTMLSource.grouped(try elements.compactMap(replace))
    }

    private static func isDefinition(_ element: Element) -> Bool {
        ["doc-footnote", "doc-endnote"].contains(element.attributes["role"] ?? "")
    }

    private static func fragment(_ element: Element) -> String? {
        guard let href = element.attributes["href"], href.hasPrefix("#") else { return nil }
        return String(href.dropFirst()).removingPercentEncoding
    }
}
