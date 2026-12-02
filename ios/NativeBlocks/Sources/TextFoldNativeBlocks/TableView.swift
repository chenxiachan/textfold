import SwiftUI

struct NativeTableView: View {
    let table: NativeTable
    let document: TextFoldNativeDocument
    let asset: (String) -> Data?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !table.caption.isEmpty {
                NativeInlineText(runs: document.inline(table.caption))
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
            }
            ScrollView(.horizontal) {
                TableGrid(cells: table.cells, rows: table.rowCount, columns: table.columnCount) {
                    ForEach(table.cells.indices, id: \.self) { index in
                        let cell = table.cells[index]
                        let headers = table.columnHeaders(for: cell).map {
                            document.inline($0.content).map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines)
                        }.filter { !$0.isEmpty }.joined(separator: ", ")
                        let parts = BlockContent.blocks(cell.content, document: document)
                        VStack(alignment: cell.trailing ? .trailing : .leading, spacing: 4) {
                            ForEach(parts.indices, id: \.self) { part in
                                NativeContentView(content: parts[part], document: document, asset: asset)
                            }
                        }
                        .fontWeight(cell.header ? .semibold : .regular)
                        .frame(maxWidth: .infinity, maxHeight: .infinity,
                               alignment: cell.trailing ? .topTrailing : .topLeading)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(cell.header ? Color.primary.opacity(0.10) : Color.primary.opacity(0.03))
                        .accessibilityAddTraits(cell.header ? .isHeader : [])
                        .accessibilityHint(Text(verbatim: headers))
                    }
                }
                .background(Color.primary.opacity(0.18))
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Table")
            .accessibilityHint(Text("\(table.rowCount) rows, \(table.columnCount) columns. Scroll horizontally to see more columns."))
        }
    }
}

private struct TableGrid: Layout {
    let cells: [NativeTable.Cell]
    let rows: Int
    let columns: Int

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let grid = measure(subviews)
        return CGSize(width: grid.x.last ?? 0, height: grid.y.last ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let grid = measure(subviews)
        for (cell, view) in zip(cells, subviews) {
            let left = grid.x[cell.column]
            let top = grid.y[cell.row]
            let width = grid.x[cell.column + cell.columns] - left - 1
            let height = grid.y[cell.row + cell.rows] - top - 1
            view.place(at: CGPoint(x: bounds.minX + left, y: bounds.minY + top), anchor: .topLeading,
                       proposal: ProposedViewSize(width: width, height: height))
        }
    }

    private func measure(_ subviews: Subviews) -> (x: [CGFloat], y: [CGFloat]) {
        var widths = Array(repeating: CGFloat(44), count: columns)
        var heights = Array(repeating: CGFloat(32), count: rows)
        let pairs = Array(zip(cells, subviews))
        for (cell, view) in pairs.sorted(by: { $0.0.columns < $1.0.columns }) {
            let size = view.sizeThatFits(.unspecified)
            Self.expand(&widths, at: cell.column, length: cell.columns, to: min(size.width, 280) + 1)
        }
        for (cell, view) in pairs.sorted(by: { $0.0.rows < $1.0.rows }) {
            let width = widths[cell.column..<(cell.column + cell.columns)].reduce(0, +) - 1
            let size = view.sizeThatFits(ProposedViewSize(width: width, height: nil))
            Self.expand(&heights, at: cell.row, length: cell.rows, to: size.height + 1)
        }
        return (Self.offsets(widths), Self.offsets(heights))
    }

    private static func expand(_ sizes: inout [CGFloat], at start: Int, length: Int, to total: CGFloat) {
        let indices = start..<(start + length)
        let extra = (total - sizes[indices].reduce(0, +)) / CGFloat(length)
        if extra > 0 {
            for index in indices { sizes[index] += extra }
        }
    }

    private static func offsets(_ sizes: [CGFloat]) -> [CGFloat] {
        var offsets: [CGFloat] = [0]
        var total: CGFloat = 0
        for size in sizes {
            total += size
            offsets.append(total)
        }
        return offsets
    }
}
