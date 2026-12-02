import Foundation
import libxml2

struct Markup {
    let name: String
    let attributes: [String: String]
    let children: [Child]

    enum Child {
        case text(String)
        case element(Markup)
    }

    subscript(_ key: String) -> String? { attributes[key] }
    var classes: Set<Substring> { Set((self["class"] ?? "").split(whereSeparator: \.isWhitespace)) }
    var elements: [Markup] {
        children.compactMap { if case .element(let element) = $0 { return element }; return nil }
    }
    var rawText: String {
        children.map {
            switch $0 {
            case .text(let text): return text
            case .element(let element): return element.rawText
            }
        }.joined()
    }
    var text: String { rawText.prose }
    var snippet: String? { text.isEmpty ? nil : text }

    func first(_ name: String) -> Markup? { first { $0.name == name } }

    func first(_ match: (Markup) -> Bool) -> Markup? {
        for child in elements {
            if match(child) { return child }
            if let nested = child.first(match) { return nested }
        }
        return nil
    }

    func find(_ match: (Markup) -> Bool) -> [Markup] {
        var result: [Markup] = []
        collect(match, into: &result)
        return result
    }

    private func collect(_ match: (Markup) -> Bool, into result: inout [Markup]) {
        for child in elements {
            if match(child) { result.append(child) }
            child.collect(match, into: &result)
        }
    }

    static func parse(_ response: SourceResponse, xml: Bool) throws -> Markup {
        try Task.checkCancellation()
        guard let count = Int32(exactly: response.data.count), count > 0 else {
            throw SourceImportError.invalidResponse(response.url)
        }
        let htmlEncoding = response.encoding ?? (String(data: response.data, encoding: .utf8) == nil ? nil : "UTF-8")
        let document = response.data.withUnsafeBytes { bytes -> xmlDocPtr? in
            let pointer = bytes.baseAddress?.assumingMemoryBound(to: CChar.self)
            if xml {
                // Avoid entity substitution, external DTD loading, and network access.
                let options = XML_PARSE_NONET.rawValue | XML_PARSE_NOERROR.rawValue | XML_PARSE_NOWARNING.rawValue
                return xmlReadMemory(pointer, count, nil, response.encoding, Int32(options))
            }
            let options = HTML_PARSE_RECOVER.rawValue | HTML_PARSE_NONET.rawValue
                | HTML_PARSE_NOERROR.rawValue | HTML_PARSE_NOWARNING.rawValue
            return htmlReadMemory(pointer, count, nil, htmlEncoding, Int32(options))
        }
        guard let document else { throw SourceImportError.invalidResponse(response.url) }
        defer { xmlFreeDoc(document) }
        guard let root = xmlDocGetRootElement(document) else {
            throw SourceImportError.invalidResponse(response.url)
        }
        return try read(root, depth: 0, url: response.url)
    }

    private static func read(_ node: xmlNodePtr, depth: Int, url: URL) throws -> Markup {
        guard depth < 256 else { throw SourceImportError.invalidResponse(url) }
        try Task.checkCancellation()
        var attributes: [String: String] = [:]
        var current = node.pointee.properties
        while let attribute = current {
            defer { current = attribute.pointee.next }
            guard let name = attribute.pointee.name else { continue }
            let key = String(cString: name).lowercased()
            var value = ""
            var next = attribute.pointee.children
            while let part = next {
                defer { next = part.pointee.next }
                if part.pointee.type == XML_TEXT_NODE, let content = part.pointee.content {
                    value += String(cString: content)
                } else if part.pointee.type == XML_ENTITY_REF_NODE, let name = part.pointee.name {
                    value += "&" + String(cString: name) + ";"
                }
            }
            attributes[key] = value
        }
        var children: [Child] = []
        var next = node.pointee.children
        while let child = next {
            defer { next = child.pointee.next }
            switch child.pointee.type {
            case XML_ELEMENT_NODE:
                children.append(.element(try read(child, depth: depth + 1, url: url)))
            case XML_TEXT_NODE, XML_CDATA_SECTION_NODE:
                if let value = child.pointee.content { children.append(.text(String(cString: value))) }
            case XML_ENTITY_REF_NODE:
                if let name = child.pointee.name { children.append(.text("&" + String(cString: name) + ";")) }
            default: break
            }
        }
        // libxml2 strips XML namespace prefixes. HTML can retain them on extension elements.
        let name = node.pointee.name.map { String(cString: $0).lowercased() } ?? ""
        return Markup(name: name, attributes: attributes, children: children)
    }
}
