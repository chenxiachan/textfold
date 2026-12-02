import Foundation
import libxml2

indirect enum Markup: Sendable {
    case text(String)
    case element(Element)

    struct Element: Sendable {
        let tag: String
        let attributes: [String: String]
        let children: [Markup]

        var elements: [Element] { children.compactMap(\.element) }
        var classes: [Substring] { (attributes["class"] ?? "").split(whereSeparator: \.isWhitespace) }
        var text: String { children.map(\.text).joined() }

        func descendants(_ tag: String) -> [Element] {
            elements.flatMap { $0.tag == tag ? [$0] : $0.descendants(tag) }
        }

        func containsClass(_ name: String) -> Bool { classes.contains(Substring(name)) }

        func first(withClass name: String) -> Element? {
            if containsClass(name) { return self }
            for child in elements {
                if let result = child.first(withClass: name) { return result }
            }
            return nil
        }

        var hasBlockContent: Bool {
            elements.contains {
                ["img", "svg", "pre", "table"].contains($0.tag)
                    || ($0.tag == "math" && $0.attributes["display"] == "block")
                    || $0.hasBlockContent
            }
        }
    }

    var element: Element? {
        guard case .element(let element) = self else { return nil }
        return element
    }

    var text: String {
        switch self {
        case .text(let text): return text
        case .element(let element): return element.text
        }
    }

    var ids: [String] {
        guard let element else { return [] }
        return [element.attributes["id"], element.attributes["name"]]
            .compactMap { $0 }.filter { !$0.isEmpty } + element.children.flatMap(\.ids)
    }

    var source: String {
        guard let element else { return text.markupEscaped }
        let attributes = element.attributes.sorted(by: { $0.key < $1.key }).map {
            " \($0.key)=\"\($0.value.markupEscaped)\""
        }.joined()
        return "<\(element.tag)\(attributes)>"
            + element.children.map(\.source).joined() + "</\(element.tag)>"
    }

    static func parse(_ source: String) -> [Self] {
        guard !source.isEmpty else { return [] }
        // A body wrapper keeps leading text and mixed block fragments in their original order.
        let bytes = Array(("<html><body>" + source + "</body></html>").utf8)
        let options = HTML_PARSE_NONET.rawValue | HTML_PARSE_NOERROR.rawValue
            | HTML_PARSE_NOWARNING.rawValue | HTML_PARSE_RECOVER.rawValue
        guard let count = Int32(exactly: bytes.count), let document = bytes.withUnsafeBytes({
            htmlReadMemory($0.baseAddress?.assumingMemoryBound(to: CChar.self), count, nil, "UTF-8", Int32(options))
        }) else { return [.text(source)] }
        defer { xmlFreeDoc(document) }
        guard let root = xmlDocGetRootElement(document),
              let html = convert(root)?.element,
              let body = html.elements.first(where: { $0.tag == "body" }) else { return [.text(source)] }
        return body.children
    }

    private static func convert(_ pointer: xmlNodePtr) -> Self? {
        switch pointer.pointee.type {
        case XML_TEXT_NODE, XML_CDATA_SECTION_NODE:
            return pointer.pointee.content.map { .text(String(cString: $0)) }
        case XML_ELEMENT_NODE:
            guard let name = pointer.pointee.name else { return nil }
            let tag = String(cString: name)
            guard !["script", "style", "template"].contains(tag) else { return nil }
            var attributes: [String: String] = [:]
            var property = pointer.pointee.properties
            while let attribute = property {
                defer { property = attribute.pointee.next }
                guard let value = xmlNodeListGetString(pointer.pointee.doc, attribute.pointee.children, 1) else { continue }
                attributes[String(cString: attribute.pointee.name)] = String(cString: value)
                xmlFree(value)
            }
            var children: [Self] = []
            var child = pointer.pointee.children
            while let node = child {
                defer { child = node.pointee.next }
                if let value = convert(node) { children.append(value) }
            }
            return .element(Element(tag: tag, attributes: attributes, children: children))
        default:
            return nil
        }
    }
}

private extension String {
    var markupEscaped: String {
        replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}
