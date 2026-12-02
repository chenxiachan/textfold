import Foundation

enum DelimitedTable {
    private enum State { case start, unquoted, quoted, closed }

    static func rows(_ source: String, separator: Character) throws -> [[String]] {
        let input = source.normalLines
        guard !input.isEmpty else { return [] }
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var state = State.start

        func finishField() {
            row.append(field)
            field = ""
            state = .start
        }
        for character in input {
            switch (state, character) {
            case (.quoted, "\""): state = .closed
            case (.closed, "\""):
                field.append(character)
                state = .quoted
            case (.quoted, _): field.append(character)
            case (_, let ch) where ch == separator: finishField()
            case (_, "\n"):
                finishField()
                rows.append(row)
                row = []
            case (.start, "\""): state = .quoted
            case (.unquoted, "\""), (.closed, _): throw TextFoldImportError.invalidTable
            case (.start, _), (.unquoted, _):
                field.append(character)
                state = .unquoted
            }
        }
        guard state != .quoted else { throw TextFoldImportError.invalidTable }
        if !row.isEmpty || state != .start {
            finishField()
            rows.append(row)
        }
        return rows
    }
}

func tableElement(_ rows: [[String]]) -> Element {
    let tableRows = rows.enumerated().map { index, row in
        return Content.element(Element("tr", children: row.map { cell in
            let lines = cell.components(separatedBy: "\n")
            var content: [Content] = []
            for (index, line) in lines.enumerated() {
                if index > 0 { content.append(.element(Element("br"))) }
                content.append(.text(line))
            }
            return .element(Element(index == 0 ? "th" : "td", children: content))
        }))
    }
    return Element("table", children: tableRows)
}
