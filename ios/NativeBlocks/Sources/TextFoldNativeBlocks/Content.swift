import CoreGraphics
import Foundation

public struct TextFoldHighlight: Equatable {
    public enum Tone { case source, key, takeaway }

    public let tone: Tone
    public let shade: Int

    public init(tone: Tone, shade: Int) {
        self.tone = tone
        self.shade = (1...3).contains(shade) ? shade : 2
    }

    public func fill(dark: Bool) -> CGColor {
        // reader.css defaults, with the light and deep shades precomputed in Oklab.
        let shades: [UInt32]
        let opacity: CGFloat
        switch tone {
        case .source:
            shades = dark ? [0x4A3E20, 0x8A7024, 0xA78930] : [0xFCEEC3, 0xFFE07A, 0xF3CD5F]
            opacity = 0.78
        case .key:
            shades = dark ? [0x2E2B4B, 0x4A3F94, 0x695FB0] : [0xE8E4FB, 0xD3CAFF, 0xAFA8F9]
            opacity = 0.85
        case .takeaway:
            shades = dark ? [0x24343E, 0x2B5675, 0x447499] : [0xE3EFF7, 0xC6E2F7, 0x9AC3E7]
            opacity = 0.90
        }
        let rgb = shades[shade - 1]
        return CGColor(red: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                       blue: CGFloat(rgb & 255) / 255, alpha: opacity)
    }
}

struct InlineRun: Equatable {
    enum Value: Equatable {
        case text(String)
        case math(MathFormula)
    }

    struct Style: OptionSet {
        let rawValue: Int

        static let bold = Self(rawValue: 1 << 0)
        static let italic = Self(rawValue: 1 << 1)
        static let code = Self(rawValue: 1 << 2)
        static let superscript = Self(rawValue: 1 << 3)
        static let lowered = Self(rawValue: 1 << 4)
        static let strike = Self(rawValue: 1 << 5)
        static let underline = Self(rawValue: 1 << 6)
    }

    var value: Value
    var style: Style = []
    var url: URL?
    var highlight: TextFoldHighlight?

    var text: String {
        switch value {
        case .text(let text): return text
        case .math(let formula): return formula.source
        }
    }
}

enum BlockContent {
    case prose([InlineRun])
    case table(NativeTable)
    case image(source: String, label: String)
    case equation(MathFormula)
    case diagram(Flowchart)
    case code(String)
    case source(title: String, text: String)
    case rule

    static func blocks(
        _ nodes: [Markup], document: TextFoldNativeDocument, displayEquations: Bool = false
    ) -> [Self] {
        var content: [Self] = []
        var pending: [Markup] = []
        func flush() {
            let runs = document.inline(pending)
            if runs.contains(where: { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
                content.append(.prose(runs))
            }
            pending.removeAll()
        }

        for node in nodes {
            guard let element = node.element else { pending.append(node); continue }
            switch element.tag {
            case "pre":
                flush()
                if element.containsClass("pf-mermaid") || element.containsClass("language-mermaid")
                    || element.elements.first?.containsClass("language-mermaid") == true {
                    if let flowchart = Flowchart(element.text) {
                        content.append(.diagram(flowchart))
                    } else {
                        content.append(.source(title: "Diagram source", text: element.text))
                    }
                } else {
                    content.append(.code(element.text))
                }
            case "table":
                flush()
                if element.classes.contains(where: { $0.hasPrefix("ltx_equation") }) {
                    for row in element.descendants("tr") {
                        content += blocks(row.elements.flatMap(\.children), document: document, displayEquations: true)
                    }
                    if element.descendants("tr").isEmpty {
                        content += blocks(element.children, document: document, displayEquations: true)
                    }
                } else {
                    let table = NativeTable(element)
                    if table.cells.isEmpty {
                        content += blocks(element.children, document: document)
                    } else {
                        content.append(.table(table))
                    }
                }
            case "math" where displayEquations || element.attributes["display"] == "block":
                flush()
                content.append(.equation(MathFormula(element)))
            case "img":
                flush()
                let source = element.attributes["src"] ?? ""
                let label = [element.attributes["alt"], element.attributes["title"]]
                    .compactMap { $0 }.first { !$0.isEmpty } ?? ""
                content.append(.image(source: source, label: label))
            case "svg":
                flush()
                if let description = element.attributes["aria-label"] ?? element.descendants("title").first?.text {
                    content.append(.prose([InlineRun(value: .text(description))]))
                }
                content.append(.source(title: "SVG source", text: node.source))
            case "hr":
                flush()
                content.append(.rule)
            case "p", "div", "article", "section", "figure", "figcaption", "blockquote", "tr", "td", "th",
                 "li", "ol", "ul", "dl", "dt", "dd", "h1", "h2", "h3", "h4", "h5", "h6":
                flush()
                content += blocks(element.children, document: document, displayEquations: displayEquations)
            default:
                if element.hasBlockContent || (displayEquations && !element.descendants("math").isEmpty) {
                    flush()
                    content += blocks(element.children, document: document, displayEquations: displayEquations)
                } else {
                    pending.append(node)
                }
            }
        }
        flush()
        return content
    }
}

extension TextFoldNativeDocument {
    func inline(
        _ nodes: [Markup], unit: String? = nil, atom: String? = nil,
        style: InlineRun.Style = [], url: URL? = nil
    ) -> [InlineRun] {
        nodes.flatMap { node -> [InlineRun] in
            guard let element = node.element else {
                let value = style.contains(.code) ? node.text
                    : node.text.replacingOccurrences(of: #"[\t\n\r\f ]+"#, with: " ", options: .regularExpression)
                return [InlineRun(value: .text(value), style: style, url: url)]
            }
            var inherited = style
            switch element.tag {
            case "math": return [InlineRun(value: .math(MathFormula(element)), style: inherited, url: url)]
            case "br": return [InlineRun(value: .text("\n"))]
            case "b", "strong": inherited.insert(.bold)
            case "i", "em", "cite": inherited.insert(.italic)
            case "code", "kbd", "samp": inherited.insert(.code)
            case "sup": inherited.insert(.superscript)
            case "sub": inherited.insert(.lowered)
            case "s", "del": inherited.insert(.strike)
            case "u": inherited.insert(.underline)
            case "img", "svg", "video", "audio", "canvas", "iframe", "object", "embed":
                let source = element.attributes["src"] ?? element.attributes["data"]
                let name = [element.attributes["alt"], element.attributes["aria-label"], element.attributes["title"],
                            element.text, source].compactMap { $0 }.first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                    ?? "[\(element.tag)]"
                return [InlineRun(value: .text(name), style: inherited, url: source.flatMap { link($0) } ?? url)]
            case "annotation", "annotation-xml":
                return []
            default:
                break
            }
            let nextURL = element.attributes["href"].flatMap { link($0, unit: unit, atom: atom) } ?? url
            let items = inline(element.children, unit: unit, atom: atom, style: inherited, url: nextURL)
            if ["td", "th", "tr", "p", "li"].contains(element.tag), !items.isEmpty {
                return items + [InlineRun(value: .text(" "))]
            }
            return items
        }
    }

    func inline(tokens: [Token], unit: String, highlights: [(range: ClosedRange<Int>, style: TextFoldHighlight)] = []) -> [InlineRun] {
        var markedTokens: [Int: TextFoldHighlight] = [:]
        var markedSpaces: [Int: TextFoldHighlight] = [:]
        for (range, style) in highlights where tokens.indices.contains(range.lowerBound) && tokens.indices.contains(range.upperBound) {
            for index in range {
                markedTokens[index] = style
                if index < range.upperBound { markedSpaces[index] = style }
            }
        }
        var runs: [InlineRun] = []
        for (index, token) in tokens.enumerated() {
            let start = runs.count
            var style: InlineRun.Style = []
            let fonts = token.f?.split(separator: " ") ?? []
            if fonts.contains("ltx_font_bold") { style.insert(.bold) }
            if fonts.contains("ltx_font_italic") || fonts.contains("ltx_font_slanted") { style.insert(.italic) }
            if fonts.contains("ltx_font_typewriter") { style.insert(.code) }

            if let id = token.a, let atom = atoms[id] {
                let nodes = atomMarkup[id] ?? []
                if atom.kind == "math" {
                    let element = nodes.compactMap(\.element).first(where: { $0.tag == "math" })
                    let formula = element.map { MathFormula($0, alternate: atom.alt) }
                        ?? MathFormula(tex: atom.alt ?? atom.text ?? "")
                    runs.append(InlineRun(value: .math(formula), style: style))
                } else if atom.kind == "note",
                          let root = nodes.compactMap(\.element).first,
                          let note = root.first(withClass: "ltx_note_content") {
                    let marker = root.first(withClass: "ltx_note_mark")?.text ?? ""
                    let content = note.children.filter { $0.element?.containsClass("ltx_note_mark") != true }
                    runs.append(InlineRun(value: .text(marker.isEmpty ? " [" : " [\(marker) "), style: style))
                    runs += inline(content, unit: unit, atom: id, style: style)
                    runs.append(InlineRun(value: .text("]"), style: style))
                } else {
                    let parts = inline(nodes, unit: unit, atom: id, style: style)
                    runs += parts.isEmpty ? [InlineRun(value: .text(atom.text ?? atom.alt ?? ""), style: style)] : parts
                }
            } else if let tex = token.x {
                runs.append(InlineRun(value: .math(MathFormula(tex: tex)), style: style))
            } else if let text = token.t {
                runs.append(InlineRun(value: .text(text), style: style))
            }
            if let highlight = markedTokens[index] {
                for position in start..<runs.count { runs[position].highlight = highlight }
            }
            if token.spaced, index < tokens.count - 1 {
                let highlight = markedSpaces[index]
                runs.append(InlineRun(value: .text(" "), highlight: highlight))
            }
        }
        return runs
    }
}
