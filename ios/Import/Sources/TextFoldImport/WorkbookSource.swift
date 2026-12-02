import Foundation

enum WorkbookSource {
    static func read(_ archive: ImportArchive, title: String) throws -> ImportSource {
        let part = try archive.officePart("xl/workbook.xml")
        let workbook = try archive.xml(part)
        guard workbook.name == "workbook", let sheets = workbook.first("sheets") else {
            throw TextFoldImportError.invalidArchive
        }
        let relationships = try archive.relationships(part)
        func related(_ type: String) throws -> ArchiveXML? {
            guard let rel = relationships.values.first(where: { !$0.external && $0.type.hasSuffix("/" + type) }) else { return nil }
            return try archive.xml(rel.target)
        }
        let strings = try related("sharedStrings")?.all("si").map(string) ?? []
        let styles = try related("styles")
        let formatIDs = styles?.first("cellXfs")?.all("xf").map { $0["numFmtId"].flatMap(Int.init) ?? 0 } ?? []
        var customFormats: [Int: String] = [:]
        for format in styles?.first("numFmts")?.all("numFmt") ?? [] {
            if let id = format["numFmtId"].flatMap(Int.init), let code = format["formatCode"] { customFormats[id] = code }
        }
        let date1904 = officeFlag(workbook.first("workbookPr")?["date1904"])
        var sheetsWithContent: [(String, Element)] = []
        var remainingCells = 250_000
        var remainingText = 16 * 1024 * 1024
        let worksheets = sheets.all("sheet")
        var sheetIDs: [String: String] = [:]
        for (index, sheet) in worksheets.enumerated() {
            if let name = sheet["name"] { sheetIDs[name] = "sheet-\(index + 1)" }
        }
        for (index, sheet) in worksheets.enumerated() {
            let sheetID = "sheet-\(index + 1)"
            guard let relationship = sheet["r:id"].flatMap({ relationships[$0] }), !relationship.external else {
                throw TextFoldImportError.invalidArchive
            }
            // A workbook may include chart sheets alongside worksheets.
            guard relationship.type.hasSuffix("/worksheet") else { continue }
            let root = try archive.xml(relationship.target)
            guard root.name == "worksheet", let data = root.first("sheetData") else { throw TextFoldImportError.invalidArchive }
            var rows: [Int: [Int: String]] = [:]
            var row = 0
            for record in data.all("row") {
                row = record["r"].flatMap(Int.init) ?? row + 1
                guard (1...1_048_576).contains(row) else { throw TextFoldImportError.invalidArchive }
                var col = 0
                for cell in record.all("c") {
                    if let reference = cell["r"] {
                        guard let address = address(reference), address.row == row else { throw TextFoldImportError.invalidArchive }
                        col = address.col
                    } else {
                        col += 1
                    }
                    guard (1...16_384).contains(col) else { throw TextFoldImportError.invalidArchive }
                    let raw = cell.first("v")?.text ?? ""
                    let value: String
                    switch cell["t"] {
                    case "s":
                        guard let index = Int(raw), strings.indices.contains(index) else { throw TextFoldImportError.invalidArchive }
                        value = strings[index]
                    case "inlineStr": value = cell.first("is").map(string) ?? ""
                    case "b": value = officeFlag(raw) ? "True" : raw == "0" ? "False" : raw
                    case nil, "n":
                        let style = cell["s"].flatMap(Int.init) ?? 0
                        let id = formatIDs.indices.contains(style) ? formatIDs[style] : 0
                        value = date(raw, id: id, custom: customFormats[id], date1904: date1904) ?? raw
                    default: value = raw
                    }
                    let text = value.isEmpty ? cell.first("f")?.text.nonempty.map { "=" + $0 } ?? "" : value
                    let size = text.utf8.count
                    guard size <= remainingText else { throw TextFoldImportError.archiveTooLarge }
                    remainingText -= size
                    if !text.isEmpty { rows[row, default: [:]][col] = text }
                }
            }
            let sheetRels = try archive.relationships(relationship.target)
            var links: [Address: String] = [:]
            for link in root.first("hyperlinks")?.all("hyperlink") ?? [] {
                guard let address = link["ref"]?.split(separator: ":").first.flatMap({ address(String($0)) }) else { continue }
                let href = link["r:id"].flatMap { sheetRels[$0] }.flatMap { $0.external ? $0.target : nil }
                    ?? link["location"].flatMap { internalLink($0, sheetID: sheetID, sheetIDs: sheetIDs) }
                if let href {
                    links[address] = href
                    if rows[address.row]?[address.col] == nil {
                        rows[address.row, default: [:]][address.col] = link["display"] ?? link["location"] ?? href
                    }
                }
            }
            var notes: [Address: String] = [:]
            if let comments = sheetRels.values.first(where: { !$0.external && $0.type.hasSuffix("/comments") }) {
                let root = try archive.xml(comments.target)
                for note in root.first("commentList")?.all("comment") ?? [] {
                    if let cell = note["ref"].flatMap(address), let body = note.first("text").map(string)?.nonempty {
                        notes[cell] = body
                        if rows[cell.row]?[cell.col] == nil { rows[cell.row, default: [:]][cell.col] = "" }
                    }
                }
            }
            guard !rows.isEmpty else { continue }
            var merges: [Int: [Int: Merge]] = [:]
            var covered: [Int: Set<Int>] = [:]
            var width = rows.values.compactMap { $0.keys.max() }.max() ?? 0
            for cell in root.first("mergeCells")?.all("mergeCell") ?? [] {
                let range = (cell["ref"] ?? "").split(separator: ":")
                guard range.count == 2, let start = address(String(range[0])), let end = address(String(range[1])),
                      start.row <= end.row, start.col <= end.col else { throw TextFoldImportError.invalidArchive }
                guard rows[start.row]?[start.col] != nil else { continue }
                let height = end.row - start.row + 1
                let span = end.col - start.col + 1
                guard height <= 1_000, span <= 1_000, height * span <= remainingCells else {
                    throw TextFoldImportError.archiveTooLarge
                }
                remainingCells -= height * span
                width = max(width, end.col)
                merges[start.row, default: [:]][start.col] = Merge(rows: height, cols: span)
                for r in start.row...end.row {
                    for c in start.col...end.col where r != start.row || c != start.col { covered[r, default: []].insert(c) }
                }
            }
            let rowOrder = Set(rows.keys).union(covered.keys).sorted()
            let cells = rowOrder.count * width
            guard cells <= remainingCells else { throw TextFoldImportError.archiveTooLarge }
            remainingCells -= cells
            var noteNumber = 0
            let grid = rowOrder.enumerated().map { index, row in
                let tag = index == 0 ? "th" : "td"
                return Element("tr", children: (1...width).compactMap { col in
                    guard covered[row]?.contains(col) != true else { return nil }
                    let text = rows[row]?[col] ?? ""
                    let cell = Address(row: row, col: col)
                    var attributes: [String: String] = [:]
                    if rows[row]?[col] != nil { attributes["id"] = cell.anchor(sheetID) }
                    if let merge = merges[row]?[col] {
                        if merge.cols > 1 { attributes["colspan"] = String(merge.cols) }
                        if merge.rows > 1 { attributes["rowspan"] = String(merge.rows) }
                    }
                    let lines = text.normalLines.components(separatedBy: "\n")
                    var content: [Content] = lines.enumerated().flatMap {
                        $0.offset == 0 ? [.text($0.element)] : [.element(Element("br")), .text($0.element)]
                    }
                    if let href = links[cell] {
                        content = [.element(Element("a", attributes: ["href": href], children: content))]
                    }
                    if let note = notes[cell] {
                        noteNumber += 1
                        content.append(.element(sourceFootnote(String(noteNumber), body: [.text(note)])))
                    }
                    return .element(Element(tag, attributes: attributes, children: content))
                })
            }
            let table = Element("table", attributes: ["id": sheetID], children: grid.map(Content.element))
            sheetsWithContent.append((sheet["name"] ?? "", table))
        }
        let elements = sheetsWithContent.flatMap { name, table in
            sheetsWithContent.count > 1 && !name.isEmpty ? [importText("h2", name), table] : [table]
        }
        return try archive.officeMetadata(title: title, elements: elements)
    }

    private struct Merge {
        let rows: Int
        let cols: Int
    }

    private static func string(_ node: ArchiveXML) -> String {
        node.children.flatMap { child in child.name == "t" ? [child] : child.name == "r" ? child.all("t") : [] }
            .map(\.text).joined()
    }

    private struct Address: Hashable {
        let row: Int
        let col: Int

        func anchor(_ sheetID: String) -> String { "\(sheetID)-r\(row)c\(col)" }
    }

    private static func internalLink(_ location: String, sheetID: String, sheetIDs: [String: String]) -> String? {
        let parts = location.split(separator: "!", maxSplits: 1)
        guard let address = parts.last.flatMap({ address($0.replacingOccurrences(of: "$", with: "")) }) else { return nil }
        if parts.count == 1 { return "#" + address.anchor(sheetID) }
        let name = String(parts[0])
        let sheet = name.hasPrefix("'") && name.hasSuffix("'")
            ? name.dropFirst().dropLast().replacingOccurrences(of: "''", with: "'") : name
        return sheetIDs[sheet].map { "#" + address.anchor($0) }
    }

    private static func address(_ reference: String) -> Address? {
        var col = 0
        var index = reference.utf8.startIndex
        while index < reference.utf8.endIndex {
            let byte = reference.utf8[index]
            guard (65...90).contains(byte) else { break }
            col = col * 26 + Int(byte - 64)
            guard col <= 16_384 else { return nil }
            index = reference.utf8.index(after: index)
        }
        guard col > 0, let row = Int(reference[index...]), (1...1_048_576).contains(row) else { return nil }
        return Address(row: row, col: col)
    }

    private static func date(_ raw: String, id: Int, custom: String?, date1904: Bool) -> String? {
        guard id != 0, let value = Double(raw), value.isFinite, (0...2_958_465).contains(value) else { return nil }
        let code = custom?.lowercased().replacingOccurrences(of: #""[^"]*"|\\.|\[[^\]]*\]|_."#,
                                                            with: "", options: .regularExpression) ?? ""
        let hasDate = (14...17).contains(id) || (27...36).contains(id) || (50...58).contains(id) || id == 22
            || code.contains("y") || code.contains("d")
        let hasTime = (18...22).contains(id) || id == 45 || id == 47 || code.contains("h") || code.contains("s")
        guard hasDate || hasTime else { return nil }
        let seconds = (value * 86_400).rounded()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let epoch = date1904 ? DateComponents(year: 1904, month: 1, day: 1) : DateComponents(year: 1899, month: 12, day: 30)
        guard let base = calendar.date(from: epoch) else { return nil }
        let adjusted = !date1904 && value > 0 && value < 60 ? seconds + 86_400 : seconds
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second],
                                            from: base.addingTimeInterval(adjusted))
        let day = String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
        let time = String(format: "%02d:%02d:%02d", parts.hour ?? 0, parts.minute ?? 0, parts.second ?? 0)
        if hasDate, hasTime, time != "00:00:00" { return day + " " + time }
        return hasDate ? day : time
    }
}
