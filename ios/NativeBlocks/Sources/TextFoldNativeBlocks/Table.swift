import Foundation

struct NativeTable {
    struct Cell {
        let row: Int
        let column: Int
        let rows: Int
        let columns: Int
        let header: Bool
        let trailing: Bool
        let content: [Markup]
    }

    let cells: [Cell]
    let rowCount: Int
    let columnCount: Int
    let caption: [Markup]

    init(_ element: Markup.Element) {
        var groups: [(header: Bool, rows: [Markup.Element])] = []
        var direct: [Markup.Element] = []
        for child in element.elements {
            if child.tag == "tr" {
                direct.append(child)
            } else if ["thead", "tbody", "tfoot"].contains(child.tag) {
                if !direct.isEmpty {
                    groups.append((false, direct))
                    direct.removeAll()
                }
                groups.append((child.tag == "thead", child.elements.filter { $0.tag == "tr" }))
            }
        }
        if !direct.isEmpty { groups.append((false, direct)) }

        var cells: [Cell] = []
        var row = 0
        var width = 0
        for group in groups {
            var occupiedUntil: [Int: Int] = [:]
            for (offset, element) in group.rows.enumerated() {
                var column = 0
                for cell in element.elements where cell.tag == "td" || cell.tag == "th" {
                    let declaredRows = Int(cell.attributes["rowspan"] ?? "") ?? 1
                    let remainingRows = group.rows.count - offset
                    let rows = declaredRows == 0 ? remainingRows : min(remainingRows, max(1, declaredRows))
                    let columns = min(1000, max(1, Int(cell.attributes["colspan"] ?? "") ?? 1))
                    while let occupied = (column..<(column + columns)).first(where: { occupiedUntil[$0, default: 0] > row }) {
                        column = occupied + 1
                    }
                    cells.append(Cell(row: row, column: column, rows: rows, columns: columns,
                                      header: group.header || cell.tag == "th",
                                      trailing: cell.attributes["align"] == "right" || cell.containsClass("ltx_align_right"),
                                      content: cell.children))
                    for index in column..<(column + columns) { occupiedUntil[index] = row + rows }
                    column += columns
                    width = max(width, column)
                }
                row += 1
            }
        }
        self.cells = cells
        rowCount = row
        columnCount = width
        caption = element.elements.filter { $0.tag == "caption" }.flatMap(\.children)
    }

    func columnHeaders(for cell: Cell) -> [Cell] {
        guard !cell.header else { return [] }
        return cells.filter { header in
            header.header && header.row < cell.row && header.column < cell.column + cell.columns
                && cell.column < header.column + header.columns
        }
    }
}
