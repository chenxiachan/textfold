import Foundation

struct Markdown {
    let html: String
    let metadata: [String: String]

    init(_ source: String) {
        var lines = source.normalLines.components(separatedBy: "\n")
        var metadata: [String: String] = [:]
        if lines.first == "---", let end = lines.dropFirst().firstIndex(of: "---") {
            var active: String?
            for line in lines[1..<end] {
                if let entry = matches(#"^([a-zA-Z]+):\s*(.*)$"#, in: line).first {
                    active = entry[1].lowercased()
                    let value = entry[2].trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                    if let active { metadata[active] = value }
                } else if let active, ["author", "authors"].contains(active),
                          let entry = matches(#"^\s*-\s+(.+)$"#, in: line).first {
                    let value = entry[1].trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                    metadata[active] = [metadata[active] ?? "", value].filter { !$0.isEmpty }.joined(separator: "\n")
                }
            }
            lines.removeFirst(end + 1)
        }
        self.metadata = metadata
        html = Self.blocks(lines)
    }

    private static let footnote = #"^ {0,3}\[\^([^\]\s]+)\]:[ \t]*(.*)$"#
    private static let heading = #"^ {0,3}(#{1,6})(?:[ \t]+|$)(.*)$"#
    private static let fence = #"^ {0,3}(\x60{3,}|~{3,})[ \t]*(.*)$"#
    private static let list = #"^( *)([*+-]|[0-9]{1,9}[.)])(?: +|$)(.*)$"#
    private static let explicitBlock = #"^ {0,3}<(/?(?:article|main|div|section|p|h[1-6]|pre|ul|ol|table|figure|details|script|style|template|iframe|svg|math))\b[^>]*>"#
    private static let thematic = #"^ {0,3}(?:(?:\*[ \t]*){3,}|(?:-[ \t]*){3,}|(?:_[ \t]*){3,})$"#

    private static func blocks(_ lines: [String], depth: Int = 0) -> String {
        guard depth < 64 else { return "<p>\(lines.joined(separator: "\n").htmlEscaped)</p>" }
        var out: [String] = []
        var index = 0
        while index < lines.count {
            let line = lines[index]
            if line.trimmed.isEmpty {
                index += 1
            } else if let start = matches(fence, in: line).first {
                index += 1
                var code: [String] = []
                while index < lines.count {
                    let candidate = lines[index]
                    index += 1
                    if let close = matches(fence, in: candidate).first, close[1].first == start[1].first,
                       close[1].count >= start[1].count, close[2].trimmed.isEmpty { break }
                    code.append(candidate)
                }
                let style = start[2].trimmed == "mermaid" ? " class=\"language-mermaid\"" : ""
                out.append("<pre><code\(style)>\(code.joined(separator: "\n").htmlEscaped)</code></pre>")
            } else if let note = matches(footnote, in: line).first {
                index += 1
                var contents = [note[2]]
                while index < lines.count {
                    let next = expandedIndent(lines[index])
                    if next.hasPrefix("    ") {
                        contents.append(String(next.dropFirst(4)))
                    } else if next.trimmed.isEmpty {
                        contents.append("")
                    } else { break }
                    index += 1
                }
                let id = footnoteID(note[1])
                out.append("<aside role=\"doc-footnote\" id=\"\(id)\">\(blocks(contents, depth: depth + 1))</aside>")
            } else if let display = formula(lines, at: index) {
                out.append(mathHTML(display.text, display: true))
                index = display.next
            } else if let head = matches(heading, in: line).first {
                let level = head[1].count
                let text = head[2].replacingOccurrences(of: #"[ \t]+#+[ \t]*$"#, with: "", options: .regularExpression)
                out.append("<h\(level)>\(inline(text))</h\(level)>")
                index += 1
            } else if !matches(thematic, in: line).isEmpty {
                out.append("<hr>")
                index += 1
            } else if listItem(line, maxIndent: 3) != nil {
                out.append(readList(lines, index: &index, depth: depth))
            } else if !matches(#"^ {0,3}>"#, in: line).isEmpty {
                var quote: [String] = []
                while index < lines.count, let row = matches(#"^ {0,3}> ?(.*)$"#, in: lines[index]).first {
                    quote.append(row[1])
                    index += 1
                }
                out.append("<blockquote>\(blocks(quote, depth: depth + 1))</blockquote>")
            } else if line.hasPrefix("    ") || line.hasPrefix("\t") {
                var code: [String] = []
                while index < lines.count {
                    let row = lines[index]
                    if row.hasPrefix("    ") { code.append(String(row.dropFirst(4))) }
                    else if row.hasPrefix("\t") { code.append(String(row.dropFirst())) }
                    else if row.trimmed.isEmpty { code.append("") }
                    else { break }
                    index += 1
                }
                while code.last == "" { code.removeLast() }
                out.append("<pre><code>\(code.joined(separator: "\n").htmlEscaped)</code></pre>")
            } else if let tag = matches(explicitBlock, in: line).first, !tag[1].hasPrefix("/") {
                let closing = "</\(tag[1])>"
                var raw: [String] = []
                repeat {
                    raw.append(lines[index])
                    index += 1
                } while index < lines.count && !raw.last!.contains(closing)
                out.append(raw.joined(separator: "\n"))
            } else if index + 1 < lines.count, let table = readTable(lines, at: index) {
                out.append(table.html)
                index = table.next
            } else {
                var paragraph: [String] = [line]
                index += 1
                while index < lines.count, !lines[index].trimmed.isEmpty {
                    let next = lines[index]
                    if let underline = matches(#"^ {0,3}(=+|-+)[ \t]*$"#, in: next).first {
                        let level = underline[1].first == "=" ? 1 : 2
                        out.append("<h\(level)>\(inline(paragraph.joined(separator: " ")))</h\(level)>")
                        paragraph = []
                        index += 1
                        break
                    }
                    if startsBlock(next) || formula(lines, at: index) != nil
                        || (index + 1 < lines.count && tableHeader(next, rule: lines[index + 1]) != nil) { break }
                    paragraph.append(next)
                    index += 1
                }
                if !paragraph.isEmpty { out.append("<p>\(inline(paragraph.joined(separator: "\n")))</p>") }
            }
        }
        return out.joined(separator: "\n")
    }

    private static func startsBlock(_ line: String) -> Bool {
        !matches(footnote, in: line).isEmpty || !matches(heading, in: line).isEmpty || !matches(fence, in: line).isEmpty
            || !matches(explicitBlock, in: line).isEmpty || !matches(thematic, in: line).isEmpty
            || listItem(line, maxIndent: 3) != nil || !matches(#"^ {0,3}>"#, in: line).isEmpty
    }

    private static func formula(_ lines: [String], at index: Int) -> (text: String, next: Int)? {
        let line = lines[index].trimmed
        let close: String
        if line.hasPrefix("$$") { close = "$$" }
        else if line.hasPrefix("\\[") { close = "\\]" }
        else { return nil }
        var contents = [String(line.dropFirst(2))]
        var next = index + 1
        while let last = contents.last {
            if last.trimmed.hasSuffix(close) {
                contents[contents.count - 1] = String(last.trimmed.dropLast(2))
                let latex = contents.joined(separator: "\n").trimmed
                return latex.isEmpty ? nil : (latex, next)
            }
            guard next < lines.count else { return nil }
            let following = lines[next].trimmed
            if following.hasPrefix(line.hasPrefix("$$") ? "$$" : "\\["), following != close {
                return nil
            }
            contents.append(lines[next])
            next += 1
        }
        return nil
    }

    private struct ListItem {
        var indent: Int
        var marker: String
        var text: String
        var ordered: Bool { marker.first?.isNumber == true }
    }

    private static func expandedIndent(_ line: String) -> String {
        var width = 0
        var first = line.startIndex
        while first < line.endIndex, line[first] == " " || line[first] == "\t" {
            width += line[first] == "\t" ? 4 - width % 4 : 1
            first = line.index(after: first)
        }
        return String(repeating: " ", count: width) + line[first...]
    }

    private static func listItem(_ line: String, maxIndent: Int) -> ListItem? {
        let line = expandedIndent(line)
        guard let match = matches(list, in: line).first, match[1].count <= maxIndent else { return nil }
        return ListItem(indent: match[1].count, marker: match[2], text: match[3])
    }

    private static func readList(_ lines: [String], index: inout Int, depth: Int) -> String {
        guard let first = listItem(lines[index], maxIndent: 3) else { return "" }
        let tag = first.ordered ? "ol" : "ul"
        let start = first.ordered ? " start=\"\(first.marker.dropLast())\"" : ""
        var items: [String] = ["<\(tag)\(start)>"]
        while index < lines.count, let row = listItem(lines[index], maxIndent: first.indent),
              row.indent == first.indent, row.ordered == first.ordered, matches(thematic, in: lines[index]).isEmpty {
            index += 1
            var contents = [row.text]
            let indent = row.indent + row.marker.count + 1
            while index < lines.count {
                let next = expandedIndent(lines[index])
                if next.trimmed.isEmpty {
                    contents.append("")
                } else if next.prefix(while: { $0 == " " }).count >= indent {
                    contents.append(String(next.dropFirst(indent)))
                } else if contents.last != "", !startsBlock(next),
                          listItem(next, maxIndent: Int.max) == nil {
                    contents.append(next)
                } else { break }
                index += 1
            }
            items.append("<li>\(blocks(contents, depth: depth + 1))</li>")
        }
        items.append("</\(tag)>")
        return items.joined(separator: "\n")
    }

    private static func footnoteID(_ label: String) -> String {
        "md-footnote-" + Data(label.lowercased().utf8).base64EncodedString()
    }

    private static let inlineSyntax = try! NSRegularExpression(pattern: [
        #"(?<ticks>\x60+)(?!\x60)(?<code>.+?)(?<!\x60)\k<ticks>(?!\x60)"#,
        #"\\\((?<parenMath>.+?)\\\)"#,
        #"(?<![\d\\])\$(?!\s|\$)(?<dollarMath>[^$\n]+?)(?<![\s\\])\$(?![\d$])"#,
        #"\\(?<escaped>[!-/:-@\[-\x60{-~])"#,
        #"!?\[(?<label>[^\]\n]*)\]\((?<target><[^<>\n]+>|[^\s()<>]+)\)"#,
        #"\[\^(?<note>[^\]\s]+)\]"#,
        #"(?<mark>\*\*|__|~~|\*|_)(?!\s)(?<styled>.+?)(?<!\s)\k<mark>"#,
        #"</?[a-zA-Z][^>\n]*>"#,
        #"&(?:#[0-9]+|#[xX][0-9a-fA-F]+|[a-zA-Z][a-zA-Z0-9]+);"#,
    ].joined(separator: "|"), options: [.dotMatchesLineSeparators])

    private static func inline(_ input: String, depth: Int = 0) -> String {
        guard depth < 24 else { return input.htmlEscaped }
        var out = ""
        var end = input.startIndex
        for match in inlineSyntax.matches(in: input, range: NSRange(input.startIndex..., in: input)) {
            guard let range = Range(match.range, in: input) else { continue }
            func part(_ name: String) -> String? {
                Range(match.range(withName: name), in: input).map { String(input[$0]) }
            }
            out += String(input[end..<range.lowerBound]).htmlEscaped
            end = range.upperBound
            if let literal = part("code") {
                var code = literal.replacingOccurrences(of: "\n", with: " ")
                if code.first == " ", code.last == " ", !code.trimmed.isEmpty { code = String(code.dropFirst().dropLast()) }
                out += "<code>\(code.htmlEscaped)</code>"
            } else if let latex = part("parenMath") ?? part("dollarMath") {
                out += mathHTML(latex, display: false)
            } else if let literal = part("escaped") {
                out += literal.htmlEscaped
            } else if let url = part("target"), let label = part("label") {
                let address = (url.hasPrefix("<") ? String(url.dropFirst().dropLast()) : url).htmlEscaped
                out += input[range].hasPrefix("!") ? "<img src=\"\(address)\" alt=\"\(label.htmlEscaped)\">"
                    : "<a href=\"\(address)\">\(inline(label, depth: depth + 1))</a>"
            } else if let note = part("note") {
                out += "<a role=\"doc-noteref\" href=\"#\(footnoteID(note))\">\(String(input[range]).htmlEscaped)</a>"
            } else if let mark = part("mark"), let styled = part("styled") {
                let tag = mark == "~~" ? "del" : mark.count == 2 ? "strong" : "em"
                let before = range.lowerBound == input.startIndex ? nil : input[input.index(before: range.lowerBound)]
                let after = range.upperBound == input.endIndex ? nil : input[range.upperBound]
                if mark.hasPrefix("_"), before?.isLetter == true || after?.isLetter == true {
                    out += String(input[range]).htmlEscaped
                } else {
                    out += "<\(tag)>\(inline(styled, depth: depth + 1))</\(tag)>"
                }
            } else {
                out += input[range]
            }
        }
        return out + String(input[end...]).htmlEscaped
    }

    private static func tableHeader(_ line: String, rule: String) -> [String]? {
        guard line.contains("|"), rule.contains("|") else { return nil }
        let columns = tableCells(line), separator = tableCells(rule)
        guard columns.count == separator.count, !columns.isEmpty,
              separator.allSatisfy({ !matches(#"^:?-{1,}:?$"#, in: $0).isEmpty }) else { return nil }
        return columns
    }

    private static func tableCells(_ line: String) -> [String] {
        var text = line.trimmed
        if text.hasPrefix("|") { text.removeFirst() }
        if text.hasSuffix("|"), !text.hasSuffix("\\|") { text.removeLast() }
        return text.components(separatedByPattern: #"(?<!\\)\|"#).map { $0.trimmed }
    }

    private static func readTable(_ lines: [String], at start: Int) -> (html: String, next: Int)? {
        guard let header = tableHeader(lines[start], rule: lines[start + 1]) else { return nil }
        func row(_ cells: [String], cell: String) -> String {
            "<tr>" + cells.map { "<\(cell)>\(inline($0))</\(cell)>" }.joined() + "</tr>"
        }
        var out = ["<table><thead>\(row(header, cell: "th"))</thead><tbody>"]
        var index = start + 2
        while index < lines.count, lines[index].contains("|"), !startsBlock(lines[index]) {
            let cells = tableCells(lines[index])
            let padded = Array(cells.prefix(header.count)) + Array(repeating: "", count: max(0, header.count - cells.count))
            out.append(row(padded, cell: "td"))
            index += 1
        }
        out.append("</tbody></table>")
        return (out.joined(), index)
    }
}

private extension String {
    func components(separatedByPattern pattern: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [self] }
        var pieces: [String] = []
        var start = startIndex
        for match in regex.matches(in: self, range: NSRange(startIndex..., in: self)) {
            guard let range = Range(match.range, in: self) else { continue }
            pieces.append(String(self[start..<range.lowerBound]))
            start = range.upperBound
        }
        pieces.append(String(self[start...]))
        return pieces
    }
}
