import CoreGraphics
import Foundation
import SwiftUI
import TextFoldImport
import XCTest
@testable import TextFoldNativeBlocks

final class NativeBlocksTests: XCTestCase {
    @MainActor
    func testInlineTextReuseAndInvalidation() {
        let cache = InlineTextCache()
        let formula = InlineRun(value: .math(MathFormula(tex: "a/b")))
        var compositions = 0
        func compose(_ runs: [InlineRun], size: CGFloat? = 18, dynamicSize: CGFloat = 18,
                     displayMath: Bool = false, scale: CGFloat = 2, scheme: ColorScheme = .light) {
            _ = cache.text(for: .init(runs: runs, textSize: size, mathSize: dynamicSize, displayMath: displayMath,
                                      displayScale: scale, colorScheme: scheme)) {
                compositions += 1
                return Text(verbatim: runs.map(\.text).joined())
            }
        }
        for _ in 0..<10 { compose([formula]) }
        XCTAssertEqual(compositions, 1)
        var marked = formula
        marked.highlight = TextFoldHighlight(tone: .key, shade: 1)
        compose([marked])
        compose([marked], size: nil)
        compose([marked], size: nil, dynamicSize: 24)
        compose([marked], size: nil, dynamicSize: 24, displayMath: true)
        compose([marked], size: nil, dynamicSize: 24, displayMath: true, scale: 3)
        compose([marked], size: nil, dynamicSize: 24, displayMath: true, scale: 3, scheme: .dark)
        XCTAssertEqual(compositions, 7)
    }

    func testDesktopAssembledExample() throws {
        let bytes = try Data(contentsOf: fixture("example-rich", "json"))
        let document = try TextFoldNativeDocument(data: bytes)
        XCTAssertEqual(document.title, "Reading the River")
        XCTAssertEqual(document.blocks.map(\.kind), ["h", "u", "h", "u", "eq", "fig", "raw", "u"])
        let units = document.blocks.compactMap(\.unitID)
        XCTAssertTrue(unitText(document, id: units[0]).contains("Côte du Pin."))
        XCTAssertTrue(unitText(document, id: units[2]).contains("These numbers illustrate the calculation."))

        let runs = document.inline(tokens: try XCTUnwrap(document.units[units[1]]).toks, unit: units[1])
        let math = runs.compactMap { run -> MathFormula? in
            if case .math(let formula) = run.value { return formula }
            return nil
        }
        XCTAssertEqual(math.map(\.source), ["v", "A"])
        XCTAssertEqual(math[0].expression?.spoken, "v")

        let rendered = contents(document)
        guard case .equation(let equation) = rendered.first else { return XCTFail("Missing display equation") }
        XCTAssertEqual(equation.source, "Q = A v")
        XCTAssertNotNil(equation.expression)
        XCTAssertTrue(rendered.contains { part in
            if case .prose(let lines) = part { return lines.map(\.text).joined() == "(1)" }
            return false
        })
        let table = try XCTUnwrap(tables(rendered).first)
        XCTAssertEqual(table.rowCount, 3)
        XCTAssertEqual(table.columnCount, 3)
        XCTAssertEqual(table.cells.map { $0.content.map(\.text).joined() },
                       ["Season", "Area (m²)", "Speed (m/s)", "Winter", "4", "0.5", "Spring", "8", "1.5"])
        let chart = try XCTUnwrap(charts(rendered).first)
        XCTAssertEqual(chart.ranks.map { $0.map(\.label) }, [["Mountain snow"], ["Snowmelt"], ["River gauge"]])
        XCTAssertEqual(chart.edges.map(\.target), ["B", "C"])
    }

    func testSwiftMarkdownImportKeepsMathLinksCodeAndDiagramSource() throws {
        let imported = try TextFoldImporter.importFile(fixture("native-rich", "md"), language: "ja")
        let document = try TextFoldNativeDocument(data: imported.assembledJSON)
        let rendered = contents(document)
        let runs = document.blocks.compactMap(\.unitID).flatMap { id in
            document.inline(tokens: document.units[id]?.toks ?? [], unit: id)
        }
        let text = runs.map(\.text).joined()
        XCTAssertTrue(text.contains("Côte du Pin reports 水位 and قياس النهر."))
        XCTAssertEqual(document.language, "ja")
        let inlineMath = try XCTUnwrap(runs.compactMap { run -> MathFormula? in
            if case .math(let formula) = run.value { return formula }
            return nil
        }.first)
        XCTAssertEqual(inlineMath.source, #"\frac{a_i}{b^{2}}"#)
        let expression = try XCTUnwrap(inlineMath.expression)
        XCTAssertTrue(expression.spoken.contains("fraction"))
        XCTAssertTrue(expression.spoken.contains("subscript i"))
        XCTAssertTrue(expression.spoken.contains("superscript 2"))
        let drawing = MathDrawing(expression, size: 20)
        let flat = MathDrawing(.text("a/b"), size: 20)
        XCTAssertGreaterThan(drawing.ascent, flat.ascent)
        XCTAssertGreaterThan(drawing.descent, flat.descent)
        let bitmap = try XCTUnwrap(drawing.image(scale: 2, lightInk: false))
        XCTAssertGreaterThan(bitmap.height, try XCTUnwrap(flat.image(scale: 2, lightInk: false)).height)
        XCTAssertTrue(hasInk(bitmap))

        guard let equation = rendered.compactMap({ part -> MathFormula? in
            if case .equation(let formula) = part { return formula }
            return nil
        }).first else { return XCTFail("Missing imported display equation") }
        XCTAssertTrue(try XCTUnwrap(equation.expression).spoken.contains("square root"))
        let table = try XCTUnwrap(tables(rendered).first)
        XCTAssertEqual(table.cells.map { $0.content.map(\.text).joined() },
                       ["Gauge", "Change", "Raw reading", "林間", "−2.50", "001", "النهر", "04.00", "007"])
        let href = try XCTUnwrap(runs.first { $0.text == "Open the calibration section" }?.url)
        XCTAssertEqual(TextFoldNativeDocument.anchor(from: href), "sec-calibration")
        XCTAssertEqual(runs.first { $0.text == "field guide" }?.url?.absoluteString, "https://example.org/guide?from=river&lang=ja")

        let chart = try XCTUnwrap(charts(rendered).first)
        XCTAssertEqual(chart.direction, .td)
        XCTAssertEqual(chart.nodes.map(\.label), ["مدخل", "Check?", "補正"])
        XCTAssertEqual(chart.edges.map(\.label), ["sample", nil, nil])
        XCTAssertEqual(chart.edges.map(\.dashed), [false, false, true])
        let code = rendered.compactMap { part -> String? in
            if case .code(let source) = part { return source }
            return nil
        }
        XCTAssertTrue(code.contains { $0.contains("let source = \"水 & < 4\"\n  let reading = 007") })
        XCTAssertTrue(rendered.contains {
            if case .source(let title, let source) = $0 {
                return title == "Diagram source" && source.contains("sequenceDiagram\n  測定->>記録: 7")
            }
            return false
        })
    }

    func testImportedHTMLPreservesSpansCaptionAnchorsAndRasterBytes() throws {
        let bytes = try Data(contentsOf: fixture("capture", "html"))
        let sourceURL = try XCTUnwrap(URL(string: "https://example.org/river/page.html"))
        let imported = try TextFoldImporter.importData(bytes, fileName: "capture.html", sourceURL: sourceURL, language: "ar")
        let document = try TextFoldNativeDocument(data: imported.assembledJSON)
        let rendered = contents(document)
        XCTAssertEqual(document.title, "معايرة النهر")
        XCTAssertEqual(document.language, "ar")
        let table = try XCTUnwrap(tables(rendered).first)
        XCTAssertEqual(table.rowCount, 4)
        XCTAssertEqual(table.columnCount, 3)
        XCTAssertEqual(table.cells.map { [$0.row, $0.column, $0.rows, $0.columns] },
                       [[0, 0, 2, 1], [0, 1, 1, 2], [1, 1, 1, 1], [1, 2, 1, 1],
                        [2, 0, 1, 1], [2, 1, 1, 1], [2, 2, 1, 1], [3, 0, 1, 1], [3, 1, 1, 2]])
        XCTAssertEqual(table.cells.map { $0.content.map(\.text).joined() },
                       ["Station", "Calibration", "Before", "After", "河", "001", "01.20 < 2", "نهر", "—"])
        let link = document.inline(table.cells[6].content).first?.url
        XCTAssertEqual(link?.absoluteString, "https://example.org/river/details.html")

        let picture = try XCTUnwrap(rendered.compactMap { part -> (String, String)? in
            if case .image(let source, let label) = part { return (source, label) }
            return nil
        }.first)
        XCTAssertEqual(picture.1, "قراءة 水位")
        let image = try XCTUnwrap(RasterPicture.image(data: RasterPicture.embedded(picture.0)))
        XCTAssertEqual(image.width, 1)
        XCTAssertEqual(image.height, 1)
        let figure = try XCTUnwrap(document.blocks.first { $0.record.kind == "figure" })
        XCTAssertEqual(unitText(document, id: try XCTUnwrap(figure.record.cap)), "Figure 1. River gauge.")
        let destination = try XCTUnwrap(document.link("#measurements"))
        XCTAssertEqual(TextFoldNativeDocument.anchor(from: destination), figure.anchor)
    }

    func testReferencesAndUnsupportedInputStaySafe() throws {
        let bytes = try Data(contentsOf: fixture("example-rich", "json"))
        var payload = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        payload["bib"] = "<ul><li id='bib-測定'>測定 &amp; the river.</li></ul>"
        payload["alias"] = ["archived": "fig5", "cycle1": "cycle2", "cycle2": "cycle1"]
        let document = try TextFoldNativeDocument(data: JSONSerialization.data(withJSONObject: payload))
        XCTAssertEqual(document.link("#archived").flatMap(TextFoldNativeDocument.anchor), "fig5")
        let bibliography = try XCTUnwrap(document.blocks.last)
        XCTAssertEqual(bibliography.kind, "bib_entry")
        XCTAssertEqual(bibliography.anchor, "bib-測定")
        XCTAssertEqual(document.link("#bib-%E6%B8%AC%E5%AE%9A").flatMap(TextFoldNativeDocument.anchor), bibliography.anchor)
        XCTAssertNil(document.link("#cycle1"))
        let markup = Markup.parse("<a href='javascript:alert(1)'>Open <em>report</em></a><script>hidden()</script>")
        let inline = document.inline(markup)
        XCTAssertEqual(inline.map(\.text).joined(), "Open report")
        XCTAssertTrue(inline.allSatisfy { $0.url == nil })
        XCTAssertNil(document.link("file:///etc/hosts"))
        XCTAssertNil(RasterPicture.embedded("data:image/svg+xml;base64,PHN2Zz4="))

        let unknown = #"\begin{aligned}x &= y\end{aligned}"#
        let formula = MathFormula(tex: unknown)
        XCTAssertNil(formula.expression)
        XCTAssertEqual(formula.source, unknown)
        XCTAssertNil(Flowchart("flowchart TB\nsubgraph S\nA --> B\nend"))
    }

    func testMathMLFractionWithScriptsUsesNativeGeometry() throws {
        let math = try XCTUnwrap(Markup.parse("""
            <math><semantics><mfrac><msubsup><mi>x</mi><mi>i</mi><mn>2</mn></msubsup>
            <mi>α</mi></mfrac><annotation encoding="application/x-tex">x_i^2/\\alpha</annotation></semantics></math>
            """).first?.element)
        let formula = MathFormula(math)
        let expression = try XCTUnwrap(formula.expression)
        XCTAssertEqual(expression.spoken, "fraction, x, subscript i, superscript 2, over α, end fraction")
        let drawing = MathDrawing(expression, size: 20)
        XCTAssertTrue(hasInk(try XCTUnwrap(drawing.image(scale: 2, lightInk: true))))
    }

    @MainActor
    func testSwiftUIRendersTheDesktopFixtureAtPhoneAndTabletWidths() throws {
        let document = try TextFoldNativeDocument(data: Data(contentsOf: fixture("example-rich", "json")))
        for width in [320.0, 768.0] {
            let renderer = ImageRenderer(content: VStack(alignment: .leading, spacing: 10) {
                ForEach(document.blocks) { block in
                    TextFoldNativeBlockView(block: block, document: document)
                }
            }.padding().frame(width: width))
            let image = try XCTUnwrap(renderer.cgImage)
            XCTAssertEqual(image.width, Int(width))
            XCTAssertGreaterThan(image.height, 500)
            XCTAssertTrue(hasInk(image))
        }
    }

    private func fixture(_ name: String, _ ext: String) throws -> URL {
        try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Fixtures"))
    }

    private func unitText(_ document: TextFoldNativeDocument, id: String) -> String {
        document.inline(tokens: document.units[id]?.toks ?? [], unit: id).map(\.text).joined()
    }

    private func contents(_ document: TextFoldNativeDocument) -> [BlockContent] {
        document.blocks.flatMap { BlockContent.blocks($0.markup, document: document, displayEquations: $0.kind == "eq") }
    }

    private func tables(_ content: [BlockContent]) -> [NativeTable] {
        content.compactMap { if case .table(let table) = $0 { return table }; return nil }
    }

    private func charts(_ content: [BlockContent]) -> [Flowchart] {
        content.compactMap { if case .diagram(let chart) = $0 { return chart }; return nil }
    }

    private func hasInk(_ image: CGImage) -> Bool {
        guard let storage = image.dataProvider?.data, let bytes = CFDataGetBytePtr(storage) else { return false }
        return UnsafeBufferPointer(start: bytes, count: CFDataGetLength(storage)).contains { $0 != 0 }
    }
}
