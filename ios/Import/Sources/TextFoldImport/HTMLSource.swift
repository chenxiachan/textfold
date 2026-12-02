import Foundation
import libxml2

indirect enum Content {
    case text(String)
    case element(Element)

    var visibleText: String {
        switch self {
        case .text(let value): return value
        case .element(let element): return element.visibleText
        }
    }
}

struct Element {
    var tag: String
    var attributes: [String: String]
    var children: [Content]
    var location: SourceLocation?

    init(
        _ tag: String, attributes: [String: String] = [:], children: [Content] = [], location: SourceLocation? = nil
    ) {
        self.tag = tag
        self.attributes = attributes
        self.children = children
        self.location = location
    }

    var elements: [Element] { children.compactMap { if case .element(let value) = $0 { value } else { nil } } }
    var text: String { children.map(\.visibleText).joined() }
    var css: [Substring] { (attributes["class"] ?? "").split(whereSeparator: \.isWhitespace) }
    var heading: Int? {
        guard tag.count == 2, tag.first == "h" else { return nil }
        return tag.last?.wholeNumberValue.flatMap { (1...6).contains($0) ? $0 : nil }
    }
    var isMath: Bool { tag == "math" || (["div", "span"].contains(tag) && css.contains("math")) }
    var displayMath: Bool {
        isMath && (tag == "div" || attributes["display"] == "block" || css.contains("display") || css.contains("block"))
    }
    var latex: String {
        let annotation = descendants.first { $0.tag == "annotation" && $0.attributes["encoding"] == "application/x-tex" }
        let value = (attributes["alttext"] ?? attributes["data-latex"] ?? annotation?.text ?? text).trimmed
        for (open, close) in [("$$", "$$"), ("\\[", "\\]"), ("\\(", "\\)"), ("$", "$")] {
            if value.hasPrefix(open), value.hasSuffix(close), value.count > open.count + close.count {
                return String(value.dropFirst(open.count).dropLast(close.count)).trimmed
            }
        }
        return value
    }
    var visibleText: String {
        if ["annotation", "annotation-xml", "source-note"].contains(tag) { return "" }
        if tag == "img" { return attributes["alt"] ?? "" }
        if tag == "br" { return " " }
        if isMath { return "$" + latex + "$" }
        return text
    }
    var descendants: [Element] { elements.flatMap { [$0] + $0.descendants } }

    func html(base: URL?) -> String {
        if isMath {
            if tag == "math", attributes["alttext"] == nil, attributes["data-latex"] == nil,
               !css.contains("pf-tex"), elements.contains(where: { $0.tag != "mtext" }) {
                return "<math alttext=\"\(latex.htmlEscaped)\" display=\"\(displayMath ? "block" : "inline")\">"
                    + children.map { $0.html(base: base) }.joined() + "</math>"
            }
            return mathHTML(latex, display: displayMath)
        }
        let content = children.map { $0.html(base: base) }.joined()
        if tag == "source-note" {
            let mark = (attributes["mark"] ?? "").htmlEscaped
            let sup = "<sup class=\"ltx_note_mark\">\(mark)</sup>"
            return "<span class=\"ltx_note ltx_role_footnote\">\(sup)<span class=\"ltx_note_outer\">"
                + "<span class=\"ltx_note_content\">\(sup)\(content)</span></span></span>"
        }
        if tag == "a" {
            guard let href = attributes["href"], let safe = linkURL(href, base: base) else { return content }
            return "<a class=\"ltx_ref\" href=\"\(safe.htmlEscaped)\">\(content)</a>"
        }
        if tag == "img" {
            let alt = attributes["alt"] ?? ""
            guard let src = attributes["src"], safeImage(src) else { return alt.htmlEscaped }
            return "<img src=\"\(src.htmlEscaped)\" alt=\"\(alt.htmlEscaped)\">"
        }
        guard Self.renderedTags.contains(tag) else { return content }
        var extra = ""
        if tag == "table" { extra = " class=\"pf-grid\"" }
        if tag == "pre", css.contains("pf-mermaid") || elements.first?.css.contains("language-mermaid") == true {
            return "<pre class=\"pf-mermaid\">\(text.htmlEscaped)</pre>"
        }
        if tag == "td" || tag == "th" {
            for key in ["colspan", "rowspan"] {
                if let value = attributes[key].flatMap(Int.init), (1...1000).contains(value) { extra += " \(key)=\"\(value)\"" }
            }
        }
        if ["br", "hr"].contains(tag) { return "<\(tag)>" }
        return "<\(tag)\(extra)>\(content)</\(tag)>"
    }

    private static let renderedTags: Set<String> = [
        "p", "blockquote", "div", "span", "em", "strong", "b", "i", "s", "del", "sub", "sup", "u",
        "br", "hr", "kbd", "samp", "code", "pre", "dl", "dt", "dd", "ul", "ol", "li", "figcaption",
        "table", "thead", "tbody", "tfoot", "tr", "td", "th", "caption",
        "mrow", "mi", "mn", "mo", "mtext", "mfrac", "msup", "msub", "msubsup", "msqrt", "mroot",
        "mover", "munder", "munderover", "mtable", "mtr", "mtd", "ms", "mspace", "semantics",
    ]
}

extension Content {
    func html(base: URL?) -> String {
        switch self {
        case .text(let value): return value.htmlEscaped
        case .element(let element): return element.html(base: base)
        }
    }
}

func mathHTML(_ latex: String, display: Bool) -> String {
    let text = latex.htmlEscaped
    return "<math class=\"pf-tex\" alttext=\"\(text)\" display=\"\(display ? "block" : "inline")\"><mtext>\(text)</mtext></math>"
}

func linkURL(_ value: String, base: URL?) -> String? {
    let value = value.trimmed
    if value.hasPrefix("#"), value.count > 1 {
        let fragment = String(value.dropFirst())
        let safe = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.~=")
        return (fragment.removingPercentEncoding ?? fragment).addingPercentEncoding(withAllowedCharacters: safe)
            .map { "#" + $0 }
    }
    return webURL(value, relativeTo: base)?.absoluteString
}

func safeImage(_ value: String) -> Bool {
    guard let comma = value.firstIndex(of: ","),
          ["data:image/png;base64", "data:image/jpeg;base64", "data:image/gif;base64", "data:image/webp;base64"]
            .contains(value[..<comma].lowercased()) else { return false }
    let payload = value[value.index(after: comma)...]
    return !payload.isEmpty && payload.utf8.allSatisfy {
        (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || [43, 47, 61].contains($0)
    }
}

enum HTMLSource {
    static func read(
        _ html: String, title: String, base: URL?, markdown: Bool = false, metadata: [String: String] = [:]
    ) throws -> ImportSource {
        let document = try parse(html)
        let head = document.elements.first { $0.tag == "head" }
        let body = document.elements.first { $0.tag == "body" } ?? document
        let candidates = body.descendants
        let article = candidates.first { $0.tag == "article" && $0.css.contains("ltx_document") }
            ?? candidates.first { $0.tag == "main" || $0.attributes["role"] == "main" }
            ?? candidates.first { $0.tag == "article" }
            ?? body
        var content = grouped(article.children)
        if markdown { content = try SourceFootnotes.attach(to: content, markdown: true) }
        let top = content.firstIndex { $0.tag == "h1" }
        let topTitle = top.map { content[$0].visibleText.trimmed }
        let headTitle = head?.elements.first { $0.tag == "title" }?.text.trimmed
        let onlyOpeningTitle = top == 0 && content.filter { $0.tag == "h1" }.count == 1
        let preferred = [metadata["title"], markdown && !onlyOpeningTitle ? nil : topTitle, headTitle]
            .compactMap { $0 }.first { !$0.isEmpty } ?? title
        if let top, (markdown ? onlyOpeningTitle : top == 0), topTitle == preferred,
           !content[top].descendants.contains(where: { $0.tag == "source-note" }) {
            content.remove(at: top)
        }
        // A heading-only source still has readable content.
        if content.isEmpty, let topTitle, !topTitle.isEmpty {
            content = [Element("p", children: [.text(topTitle)])]
        }
        let authors = head?.elements.filter {
            $0.tag == "meta" && ["author", "citation_author"].contains($0.attributes["name"]?.lowercased() ?? "")
        }.compactMap { $0.attributes["content"] } ?? []
        let license = metadata["license"].flatMap { webURL($0) }
            ?? head?.elements.first { $0.tag == "link" && $0.attributes["rel"] == "license" }?
                .attributes["href"].flatMap { webURL($0, relativeTo: base) }
        let author = metadata["authors"] ?? metadata["author"]
        return ImportSource(
            title: preferred, elements: content,
            authors: author.map { $0.split(separator: "\n").map { String($0).trimmed } } ?? authors,
            date: metadata["date"] ?? "", license: license?.absoluteString ?? "",
            language: document.attributes["lang"]
        )
    }

    static func parse(_ html: String) throws -> Element {
        if html.trimmed.isEmpty { throw TextFoldImportError.noReadableContent }
        let bytes = Array(html.utf8)
        guard let count = Int32(exactly: bytes.count) else { throw TextFoldImportError.invalidHTML }
        let options = HTML_PARSE_RECOVER.rawValue | HTML_PARSE_NONET.rawValue
            | HTML_PARSE_NOERROR.rawValue | HTML_PARSE_NOWARNING.rawValue
        guard let doc = bytes.withUnsafeBytes({
            htmlReadMemory($0.baseAddress?.assumingMemoryBound(to: CChar.self), count, nil, "UTF-8", Int32(options))
        }) else { throw TextFoldImportError.invalidHTML }
        defer { xmlFreeDoc(doc) }
        guard let root = xmlDocGetRootElement(doc), let document = try element(root, depth: 0) else {
            throw TextFoldImportError.invalidHTML
        }

        return document
    }

    static let blocks: Set<String> = [
        "article", "main", "section", "div", "p", "blockquote", "ul", "ol", "dl", "pre", "table",
        "figure", "figcaption", "img", "aside", "hr", "h1", "h2", "h3", "h4", "h5", "h6", "details", "summary",
    ]

    static func grouped(_ children: [Content]) -> [Element] {
        var result: [Element] = []
        var inline: [Content] = []
        func flush() {
            if !inline.map(\.visibleText).joined().trimmed.isEmpty {
                result.append(Element("p", children: inline))
            }
            inline = []
        }
        for child in children {
            if case .element(let e) = child,
               (blocks.contains(e.tag) && !(e.isMath && !e.displayMath)) || e.displayMath {
                flush()
                result.append(e)
            } else {
                inline.append(child)
            }
        }
        flush()
        return result
    }

    private static let discarded: Set<String> = [
        "script", "style", "template", "noscript", "iframe", "frame", "object", "embed", "applet",
        "form", "input", "button", "select", "textarea", "nav", "footer", "svg", "canvas",
        "audio", "video", "annotation-xml",
    ]
    private static let acceptedAttributes: Set<String> = [
        "id", "class", "style", "hidden", "aria-hidden", "lang", "role", "href", "src", "alt", "alttext",
        "data-latex", "display", "encoding", "start", "value", "rowspan", "colspan", "name", "content", "rel", "epub:type",
    ]

    private static func element(_ pointer: xmlNodePtr, depth: Int) throws -> Element? {
        guard depth < 128 else { throw TextFoldImportError.invalidHTML }
        guard let name = pointer.pointee.name else { return nil }
        let tag = String(cString: name)
        if discarded.contains(tag) || tag == "source-note" { return nil }
        var attributes: [String: String] = [:]
        var prop = pointer.pointee.properties
        while let attribute = prop {
            defer { prop = attribute.pointee.next }
            let key = String(cString: attribute.pointee.name)
            guard acceptedAttributes.contains(key),
                  let value = xmlNodeListGetString(pointer.pointee.doc, attribute.pointee.children, 1) else { continue }
            attributes[key] = String(cString: value)
            xmlFree(value)
        }
        let style = attributes["style"]?.lowercased().filter { !$0.isWhitespace } ?? ""
        if attributes["hidden"] != nil || attributes["aria-hidden"]?.lowercased() == "true"
            || style.contains("display:none") || style.contains("visibility:hidden") { return nil }
        var children: [Content] = []
        var child = pointer.pointee.children
        while let node = child {
            defer { child = node.pointee.next }
            switch node.pointee.type {
            case XML_TEXT_NODE, XML_CDATA_SECTION_NODE:
                if let value = node.pointee.content { children.append(.text(String(cString: value))) }
            case XML_ELEMENT_NODE:
                if let nested = try element(node, depth: depth + 1) { children.append(.element(nested)) }
            default: break
            }
        }
        return Element(tag, attributes: attributes, children: children)
    }
}
