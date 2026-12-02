import Foundation

struct MarkupMarkdown {
    let base: URL
    let page: URL
    var jats = false

    private static let discarded: Set<String> = [
        "script", "style", "template", "noscript", "nav", "footer", "form", "button", "input",
        "select", "textarea", "iframe", "embed", "svg", "canvas", "audio", "video",
        "link", "meta", "annotation", "annotation-xml", "permissions", "object-id", "alt-text", "long-desc",
    ]
    private static let chrome: Set<Substring> = [
        "navbox", "sidebar", "mw-editsection", "mw-cite-backlink", "mw-empty-elt", "ltx_page_navbar",
        "ltx_page_footer", "ltx_page_header", "ltx_noprint", "hatnote",
    ]

    func url(_ href: String?) -> URL? {
        guard let href else { return nil }
        return webURL(href, relativeTo: href.hasPrefix("#") ? page : base)
    }

    func render(_ node: Markup, level: Int = 2) -> String {
        let name = node.name
        let style = node["style"]?.lowercased().filter { !$0.isWhitespace } ?? ""
        guard !Self.discarded.contains(name), node["hidden"] == nil, node["aria-hidden"]?.lowercased() != "true",
              node["role"] != "navigation", !style.contains("display:none"), !style.contains("visibility:hidden"),
              node.classes.isDisjoint(with: Self.chrome)
        else { return "" }

        if name == "math" || name == "mml:math" || ["inline-formula", "disp-formula", "tex-math"].contains(name)
            || node.classes.contains("mwe-math-element") {
            return formula(node)
        }
        if name.count == 2, name.first == "h", let depth = name.last?.wholeNumberValue, (1...6).contains(depth) {
            return heading(contents(node, level: level), level: depth)
        }
        switch name {
        case "section", "sec":
            return block(contents(node, level: jats ? min(level + 1, 6) : level))
        case "title" where jats:
            return heading(contents(node, level: level), level: max(2, level - 1))
        case "p":
            let text = contents(node, level: level).trimmed.replacingOccurrences(
                of: #"(?m)^(\d{1,9})?([#=+.-])(?=\s|$|[#=+-])"#, with: #"$1\\$2"#, options: .regularExpression
            )
            return block(text)
        case "article", "main", "div", "caption", "figcaption", "details", "summary", "dd", "dt",
             "back", "floats-group", "table-wrap", "fn", "ack", "app", "disp-quote":
            return block(contents(node, level: level))
        case "ref-list":
            let title = node.elements.contains { $0.name == "title" } ? "" : heading("References", level: level)
            return title + block(contents(node, level: level))
        case "ref":
            return block(contents(node, level: level))
        case "label":
            return contents(node, level: level).trimmed + " "
        case "element-citation":
            return node.elements.map { render($0, level: level).trimmed }.filter { !$0.isEmpty }.joined(separator: " ")
        case "person-group", "name", "string-name":
            return node.elements.isEmpty ? contents(node, level: level)
                : node.elements.map { render($0, level: level).trimmed }.filter { !$0.isEmpty }.joined(separator: " ")
        case "pub-id":
            if node["pub-id-type"] == "doi", let doi = try? SourceReference(node.text), doi.kind == .doi {
                return link(escaped(node.text), url: doi.url)
            }
            return contents(node, level: level)
        case "a", "ext-link", "uri", "xref":
            return hyperlink(node, level: level)
        case "img", "graphic", "inline-graphic", "object":
            guard let target = imageURL(node) else { return escaped(node["alt"] ?? "") }
            return "!" + link(escaped(node["alt"] ?? ""), url: target)
        case "figure", "fig":
            return block(contents(node, level: level))
        case "br": return "  \n"
        case "hr": return block("---")
        case "b", "strong", "bold": return styled(contents(node, level: level), marker: "**")
        case "em", "i", "italic": return styled(contents(node, level: level), marker: "*")
        case "del", "s", "strike": return styled(contents(node, level: level), marker: "~~")
        case "code", "monospace", "kbd", "samp":
            return inlineCode(node.rawText)
        case "pre", "preformat":
            let code = node.rawText
            let language = node.first("code")?.classes.first { $0.hasPrefix("language-") }
                .map { String($0.dropFirst(9)) } ?? node["language"] ?? ""
            let fence = delimiter(for: code, minimum: 3)
            let syntax = language.matches(#"^[A-Za-z0-9_+.-]+$"#) ? language : ""
            return block(fence + syntax + "\n" + code + (code.hasSuffix("\n") ? "" : "\n") + fence)
        case "ul", "ol", "list":
            return list(node, level: level)
        case "blockquote":
            let lines = contents(node, level: level).trimmed.components(separatedBy: "\n")
            return block(lines.map { "> " + $0 }.joined(separator: "\n"))
        case "table":
            return table(node, level: level)
        default:
            return contents(node, level: level)
        }
    }

    private func contents(_ node: Markup, level: Int) -> String {
        node.children.map { child in
            switch child {
            case .text(let text): return escaped(text)
            case .element(let element): return render(element, level: level)
            }
        }.joined()
    }

    private func list(_ node: Markup, level: Int) -> String {
        let ordered = node.name == "ol" || ["order", "ordered"].contains(node["list-type"] ?? "")
        var index = node["start"].flatMap(Int.init) ?? 1
        var lines: [String] = []
        if let heading = node.elements.first(where: { $0.name == "title" }) {
            lines.append(render(heading, level: level).trimmed)
        }
        for child in node.elements where child.name == "li" || child.name == "list-item" {
            let item = (child["value"].flatMap(Int.init) ?? index)
            let marker = ordered ? "\(item). " : "- "
            let prefix = String(repeating: " ", count: marker.count)
            let content = contents(child, level: level).trimmed.replacingOccurrences(
                of: #"\n[ \t]*\n(?:[ \t]*\n)+"#, with: "\n\n", options: .regularExpression
            )
            guard !content.isEmpty else { continue }
            lines.append(marker + content.replacingOccurrences(of: "\n", with: "\n" + prefix))
            if item < Int.max { index = item + 1 }
        }
        return block(lines.joined(separator: "\n"))
    }

    private func table(_ node: Markup, level: Int) -> String {
        if node.classes.contains(where: { $0.hasPrefix("ltx_equation") }) {
            let formulas = node.find { $0.name == "math" || $0.name == "mml:math" }.map { formula($0) }
            if !formulas.isEmpty { return block(formulas.joined(separator: "\n")) }
        }
        let rows = node.elements.flatMap { child -> [Markup] in
            if child.name == "tr" { return [child] }
            if ["thead", "tbody", "tfoot"].contains(child.name) { return child.elements.filter { $0.name == "tr" } }
            return []
        }
        var result = ""
        if let caption = node.elements.first(where: { $0.name == "caption" }) {
            result += block(contents(caption, level: level))
        }
        let cells = rows.map { row in row.elements.filter { $0.name == "th" || $0.name == "td" } }
        let columns = cells.map(\.count).max() ?? 0
        guard columns > 0 else { return result }

        // GFM has no merged cells. Keep every cell's text in its original row.
        let values = cells.map { row in
            row.map { cell in
                contents(cell, level: level).prose.replacingOccurrences(of: "|", with: "\\|")
            } + Array(repeating: "", count: columns - row.count)
        }
        let hasHeader = cells.first?.contains { $0.name == "th" } == true
        let table = [hasHeader ? values[0] : Array(repeating: "", count: columns),
                     Array(repeating: "---", count: columns)] + (hasHeader ? Array(values.dropFirst()) : values)
        result += block(table.map { "| " + $0.joined(separator: " | ") + " |" }.joined(separator: "\n"))
        return result
    }

    private func formula(_ node: Markup) -> String {
        let isDisplay = node.name == "disp-formula" || node["display"] == "block"
            || node.classes.contains("mwe-math-element-display")
        let math = node.first { $0.name == "math" || $0.name == "mml:math" } ?? node
        let tex = node.first("tex-math")?.snippet ?? math["alttext"]?.trimmed
            ?? math.first { $0.name == "annotation" && $0["encoding"] == "application/x-tex" }?.snippet
            ?? (node.name == "tex-math" ? node.snippet : nil)
        guard var value = tex, !value.isEmpty else {
            return math.elements.filter { $0.name != "annotation" }.map { mathText($0) }.joined()
        }
        for (open, close) in [("\\displaystyle{", "}"), ("{\\displaystyle ", "}"), ("$$", "$$"),
                              ("\\[", "\\]"), ("\\(", "\\)"), ("$", "$")] {
            if value.hasPrefix(open), value.hasSuffix(close), value.count > open.count + close.count {
                value = String(value.dropFirst(open.count).dropLast(close.count)).trimmed
            }
        }
        return isDisplay ? block("$$\n" + value + "\n$$") : "$" + value + "$"
    }

    private func mathText(_ node: Markup) -> String {
        if ["annotation", "annotation-xml"].contains(node.name) { return "" }
        return node.elements.isEmpty ? escaped(node.rawText) : node.elements.map { mathText($0) }.joined()
    }

    private func hyperlink(_ node: Markup, level: Int) -> String {
        let text = contents(node, level: level)
        let rid = node["rid"]?.split(whereSeparator: \.isWhitespace).first.map(String.init)
        let href = node["href"] ?? (node.name == "uri" ? node.snippet : nil) ?? rid.map { "#" + $0 }
        let safe = url(href) ?? href.flatMap { value in
            let target = URL(string: value)
            return ["mailto", "tel"].contains(target?.scheme?.lowercased() ?? "") ? target : nil
        }
        guard let safe else { return text }
        return link(text.isEmpty ? escaped(safe.absoluteString) : text, url: safe)
    }

    private func link(_ label: String, url: URL) -> String {
        let destination = url.absoluteString
            .replacingOccurrences(of: "<", with: "%3C").replacingOccurrences(of: ">", with: "%3E")
            .replacingOccurrences(of: "\\", with: "%5C")
        let text = label.replacingOccurrences(of: "\\[", with: "&#91;")
            .replacingOccurrences(of: "\\]", with: "&#93;")
        return "[\(text)](<\(destination)>)"
    }

    func figure(_ node: Markup) -> SourceFigure? {
        let caption = node.first("figcaption")?.snippet ?? node.first("caption")?.snippet ?? ""
        let label = node.first("label")?.snippet
        let images = node.find { ["img", "graphic", "inline-graphic", "object"].contains($0.name) }
        let urls = images.compactMap(imageURL).uniqued()
        let references = images.compactMap { imageURL($0) == nil && jats ? $0["href"] : nil }.uniqued()
        guard !urls.isEmpty || !references.isEmpty || !caption.isEmpty else { return nil }
        return SourceFigure(id: node["id"], caption: ([label].compactMap { $0 } + [caption])
            .filter { !$0.isEmpty }.joined(separator: " "), imageURLs: urls, assetReferences: references)
    }

    private func imageURL(_ node: Markup) -> URL? {
        if node.name == "object" {
            guard let source = url(node["data"]),
                  node["type"] == "image/svg+xml" || source.pathExtension.lowercased() == "svg" else { return nil }
            return source
        }
        guard let value = node["data-src"] ?? node["src"] ?? node["href"] else { return nil }
        if jats, !value.hasPrefix("//"), URL(string: value)?.scheme == nil { return nil }
        return url(value)
    }

    private func delimiter(for text: String, minimum: Int) -> String {
        let longest = text.split(whereSeparator: { $0 != "`" }).map(\.count).max() ?? 0
        return String(repeating: "`", count: max(minimum, longest + 1))
    }

    private func inlineCode(_ text: String) -> String {
        guard !text.isEmpty else { return "" }
        let fence = delimiter(for: text, minimum: 1)
        let pad = text.first?.isWhitespace == true || text.last?.isWhitespace == true
            || text.hasPrefix("`") || text.hasSuffix("`") ? " " : ""
        return fence + pad + text + pad + fence
    }

    private func styled(_ content: String, marker: String) -> String {
        let text = content.trimmed
        guard !text.isEmpty else { return content }
        let leading = content.first?.isWhitespace == true ? " " : ""
        let trailing = content.last?.isWhitespace == true ? " " : ""
        return leading + marker + text + marker + trailing
    }

    private func heading(_ content: String, level: Int) -> String {
        let text = content.trimmed
        return text.isEmpty ? "" : block(String(repeating: "#", count: level) + " " + text)
    }

    private func block(_ content: String) -> String {
        let text = content.trimmed
        return text.isEmpty ? "" : "\n\n" + text + "\n\n"
    }

    private func escaped(_ value: String) -> String {
        var result = ""
        var spacing = false
        for character in value {
            if character.isWhitespace && character != "\u{00a0}" {
                if !spacing { result.append(" ") }
                spacing = true
                continue
            }
            spacing = false
            switch character {
            case "&": result += "&amp;"
            case "<": result += "&lt;"
            case ">": result += "&gt;"
            case "\\", "`", "*", "_", "[", "]", "$", "~": result.append("\\"); result.append(character)
            default: result.append(character)
            }
        }
        return result
    }
}

private extension Array where Element: Hashable {
    func uniqued() -> Self {
        var seen = Set<Element>()
        return filter { seen.insert($0).inserted }
    }
}
