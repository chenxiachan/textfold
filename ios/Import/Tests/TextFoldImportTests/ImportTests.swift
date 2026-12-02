import CoreGraphics
import CoreText
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers
import XCTest
import TextFoldImport

final class ImportTests: XCTestCase {
    private func load(_ text: String, _ name: String = "field.md", url: URL? = nil) throws -> TextFoldImportedDocument {
        try TextFoldImporter.importData(Data(text.utf8), fileName: name, sourceURL: url, language: "en")
    }

    private func units(_ document: TextFoldImportedDocument) throws -> [[String: Any]] {
        let sections = try XCTUnwrap(document.projection["sections"] as? [[String: Any]])
        return try sections.flatMap { try XCTUnwrap($0["units"] as? [[String: Any]]) }
    }

    func testFiveLevelsCarryTheSameSourceTokensAndVerbatimEvidence() throws {
        let source = """
        # Field notes

        ## Trial

        Dr. Li measured the **same** value twice with $x_i < 2$. Then she recorded 2.50% change.
        """
        let first = try load(source)
        let second = try load(source)
        XCTAssertEqual(first.assembledJSON, second.assembledJSON)
        XCTAssertEqual(first.projectionJSON, second.projectionJSON)
        XCTAssertEqual(first.original, Data(source.utf8))
        XCTAssertEqual(first.title, "Field notes")
        XCTAssertEqual(try first.projection["levels"] as? [String], ["topic", "takeaway", "key", "brief", "full"])
        let unit = try XCTUnwrap(units(first).first)
        let lead = "Dr. Li measured the same value twice with $x_i < 2$."
        XCTAssertEqual(unit["sentences"] as? [String], [lead, "Then she recorded 2.50% change."])
        XCTAssertEqual(unit["full"] as? String, lead + " Then she recorded 2.50% change.")
        XCTAssertEqual(unit["brief"] as? [String], [lead])
        XCTAssertEqual(unit["evidence"] as? [Int], [0])
        XCTAssertEqual(unit["key"] as? String, lead)
        XCTAssertEqual(unit["takeaway"] as? String, String(lead.dropLast()))
        XCTAssertEqual(unit["topic"] as? String, "Dr. Li measured")
        let provenance = try XCTUnwrap(first.projection["provenance"] as? [String: Any])
        XCTAssertEqual(provenance["ai_generated"] as? Bool, false)
        XCTAssertEqual(provenance["local"] as? Bool, true)

        let id = try XCTUnwrap(unit["id"] as? String)
        let all = try XCTUnwrap(first.assembled["units"] as? [String: [String: Any]])
        let rich = try XCTUnwrap(all[id])
        let tokens = try XCTUnwrap(rich["toks"] as? [[String: Any]])
        let spans = try XCTUnwrap(rich["sents"] as? [[Int]])
        let ladder = try XCTUnwrap(rich["lad"] as? [String: Any])
        let key = try XCTUnwrap(ladder["brief"] as? [[String: Any]])
        let topic = try XCTUnwrap(ladder["topic"] as? [[String: Any]])
        XCTAssertEqual(key.compactMap { $0["m"] as? Int }, Array(spans[0][0]..<spans[0][1]))
        for token in key {
            let index = try XCTUnwrap(token["m"] as? Int)
            XCTAssertEqual(token["t"] as? String, tokens[index]["t"] as? String)
            XCTAssertEqual(token["a"] as? String, tokens[index]["a"] as? String)
        }
        for token in topic {
            let index = try XCTUnwrap(token["k"] as? Int)
            XCTAssertEqual(token["t"] as? String, key[index]["t"] as? String)
        }
        XCTAssertEqual(tokens.first { $0["t"] as? String == "same" }?["f"] as? String, "ltx_font_bold")
        XCTAssertEqual(tokens.filter { $0["a"] != nil }.count, 1)
        let moved = try XCTUnwrap(units(load("## Moved\n\n" + lead + " Then she recorded 2.50% change.")).first)
        XCTAssertEqual(moved["id"] as? String, id)
    }

    func testListsTablesMathCodeAndPastedHTMLStayInTheRichDocument() throws {
        let tick = String(UnicodeScalar(96))
        let fence = String(repeating: tick, count: 3)
        let markdown = #"""
        ---
        title: Field report
        author: A. Writer
        ---

        3. Start here.
        \#t- Nested item.
        4. End with \(y = 2\).

        | Phase | Count |
        | --- | ---: |
        | A \| B | 10 |

        \[
        z = x + y
        \]

        """# + "\n" + fence + "\nlet\tvalue = \"$literal$\"\n" + fence
            + "\n\nInline \(tick)$also_literal$\(tick) costs $5 and $10. See [a link](https://example.com)."
        let document = try load(markdown)
        XCTAssertEqual(document.title, "Field report")
        XCTAssertEqual(try document.projection["authors"] as? [String], ["A. Writer"])
        let rich = try XCTUnwrap(document.assembled["units"] as? [String: [String: Any]])
        let items = try units(document).filter { $0["kind"] as? String == "list item" }
        XCTAssertEqual(items.compactMap { $0["full"] as? String }, ["Start here.", "Nested item.", "End with $y = 2$."])
        let itemIDs = items.compactMap { $0["id"] as? String }
        XCTAssertEqual(itemIDs.compactMap { rich[$0]?["depth"] as? Int }, [0, 1, 0])
        XCTAssertEqual(itemIDs.compactMap { rich[$0]?["marker"] as? String }, ["3.", "•", "4."])
        let blocks = try XCTUnwrap(document.assembled["blocks"] as? [[String: Any]])
        let table = try XCTUnwrap(blocks.first { $0["kind"] as? String == "table" }?["html"] as? String)
        XCTAssertTrue(table.contains("<td>A | B</td><td>10</td>"))
        let equation = try XCTUnwrap(blocks.first { $0["k"] as? String == "eq" }?["html"] as? String)
        XCTAssertTrue(equation.contains("alttext=\"z = x + y\""))
        let code = try XCTUnwrap(blocks.first { $0["k"] as? String == "raw" }?["html"] as? String)
        XCTAssertTrue(code.contains("let\tvalue = &quot;$literal$&quot;"))
        XCTAssertEqual(try units(document).last?["full"] as? String, "Inline $also_literal$ costs $5 and $10. See a link.")
        let atoms = try XCTUnwrap(document.assembled["atoms"] as? [String: [String: String]])
        XCTAssertTrue(atoms.values.contains { $0["kind"] == "ref" && $0["text"] == "a link" })
    }

    func testHTMLPreservesReferencesCaptionsAndMathWithoutLoadingPageContent() throws {
        let source = """
        <!DOCTYPE html><html lang="es"><head><title>Tab title</title></head><body>
        <nav>Navigation words</nav><main><h1>Article title</h1><p>See <a href="#result">the results</a>,
        <a href="/source">its source</a> and <a href="javascript:alert(1)">this text</a>.</p>
        <p id="result">It holds: <math><mi>x</mi><mo>+</mo><mn>1</mn></math>. It worked.</p>
        <figure id="table"><table style="position: fixed" onclick="show()"><tr><td colspan="2">Cell &amp; sample</td></tr></table>
        <figcaption>Measured result.</figcaption></figure><script>silent()</script>
        <p hidden>hidden text</p><img src="https://example.com/track.png" alt="An illustration">
        <p>&lt;script&gt;Literal angle brackets&lt;/script&gt; &nbsp; &eacute;</p>
        </main><aside>Outside the article</aside></body></html>
        """
        let url = try XCTUnwrap(URL(string: "https://example.com/article"))
        let document = try TextFoldImporter.importData(Data(source.utf8), fileName: "saved.html", sourceURL: url)
        XCTAssertEqual(document.title, "Article title")
        XCTAssertEqual(try document.projection["lang"] as? String, "es")
        let paragraphs = try units(document)
        XCTAssertEqual(paragraphs.first?["full"] as? String, "See the results, its source and this text.")
        XCTAssertEqual(paragraphs[1]["sentences"] as? [String], ["It holds: $x+1$.", "It worked."])
        XCTAssertTrue(paragraphs.contains { $0["kind"] as? String == "caption" && $0["full"] as? String == "Measured result." })
        let id = try XCTUnwrap(paragraphs[1]["id"] as? String)
        XCTAssertEqual((try document.assembled["alias"] as? [String: String])?["result"], id)
        XCTAssertEqual((try document.projection["links"] as? [[String: String]])?.first?["to"], id)
        let raw = String(decoding: document.assembledJSON, as: UTF8.self)
        for dropped in ["Navigation words", "Outside the article", "silent()", "hidden text", "javascript:", "track.png", "onclick"] {
            XCTAssertFalse(raw.contains(dropped), dropped)
        }
        let atoms = try XCTUnwrap(document.assembled["atoms"] as? [String: [String: String]])
        XCTAssertTrue(atoms.values.contains { $0["html"]?.contains("https://example.com/source") == true })
        let blocks = try XCTUnwrap(document.assembled["blocks"] as? [[String: Any]])
        XCTAssertTrue(blocks.contains { ($0["html"] as? String)?.contains("<td colspan=\"2\">Cell &amp; sample</td>") == true })
        XCTAssertTrue(blocks.contains { $0["html"] as? String == "An illustration" })
        XCTAssertEqual(paragraphs.last?["full"] as? String, "<script>Literal angle brackets</script> é")
    }

    func testCSVAndTabDelimitedCellsPreserveEmptyAndQuotedValues() throws {
        let document = try load("Name,Notes,Total\r\nAlice,\"two, words\nwith \"\"quotes\"\"\",42\r\nBob,,", "survey.csv")
        let blocks = try XCTUnwrap(document.assembled["blocks"] as? [[String: Any]])
        let table = try XCTUnwrap(blocks.first { $0["kind"] as? String == "table" }?["html"] as? String)
        XCTAssertTrue(table.contains("<th>Name</th><th>Notes</th><th>Total</th>"))
        XCTAssertTrue(table.contains("<td>Alice</td><td>two, words<br>with &quot;quotes&quot;</td><td>42</td>"))
        XCTAssertTrue(table.contains("<td>Bob</td><td></td><td></td>"))
        XCTAssertTrue(try units(document).isEmpty)
        let tsv = try load("Title\tValue\nA\t5", "survey.tsv")
        let tsvBlocks = try XCTUnwrap(tsv.assembled["blocks"] as? [[String: Any]])
        XCTAssertTrue(tsvBlocks.contains { ($0["html"] as? String)?.contains("<td>A</td><td>5</td>") == true })
    }

    func testPlainTextAndUnspacedSentences() throws {
        let text = "# literal title\tvalue\nThis is a wrapped line.\n\n中文第一句。第二句！ पहला पाठ। अगला पाठ।"
        let document = try load(text, "literal.txt")
        let paragraphs = try units(document)
        XCTAssertEqual(document.title, "literal")
        XCTAssertEqual(paragraphs[0]["full"] as? String, "# literal title value This is a wrapped line.")
        XCTAssertEqual(paragraphs[1]["sentences"] as? [String], ["中文第一句。", "第二句！", "पहला पाठ।", "अगला पाठ।"])
        let encoded = Data([0xFF, 0xFE]) + (try XCTUnwrap("mañana".data(using: .utf16LittleEndian)))
        let utf16 = try TextFoldImporter.importData(encoded, fileName: "mañana.txt")
        XCTAssertEqual(try units(utf16).first?["full"] as? String, "mañana")
    }

    func testInvalidAndEmptyInputsReturnActionableErrors() throws {
        func expect(_ error: TextFoldImportError, data: Data, name: String, line: UInt = #line) {
            XCTAssertThrowsError(try TextFoldImporter.importData(data, fileName: name), line: line) {
                XCTAssertEqual($0 as? TextFoldImportError, error, line: line)
                XCTAssertFalse($0.localizedDescription.isEmpty, line: line)
            }
        }
        expect(.invalidEncoding, data: Data([255]), name: "binary.md")
        expect(.invalidArchive, data: Data(), name: "book.xlsx")
        expect(.unsupportedFormat(".xls"), data: Data(), name: "book.xls")
        expect(.invalidTable, data: Data("\"missing close".utf8), name: "table.csv")
        expect(.invalidTable, data: Data("a,\"v\"bad\n".utf8), name: "table.csv")
        expect(.invalidPDF, data: Data("not a PDF".utf8), name: "paper.pdf")
        expect(.invalidImage, data: Data("not an image".utf8), name: "image.png")
        expect(.noReadableContent, data: Data(" \t\r\n".utf8), name: "empty.txt")
        expect(.noReadableContent, data: Data("<script>doSomething()</script>".utf8), name: "empty.html")
    }

    func testSelectablePDFUsesItsTextLayerAndMapsPageCoordinates() throws {
        let data = try pdf { context in
            self.draw("Selectable text stays in order.", in: context, x: 36, y: 300, size: 18)
            self.draw("Its second line remains attached.", in: context, x: 36, y: 276, size: 18)
        }
        let document = try TextFoldImporter.importData(data, fileName: "sample.pdf")
        XCTAssertEqual(document.original, data)
        XCTAssertTrue(document.id.hasPrefix("pdf-"))
        let unit = try XCTUnwrap(units(document).first)
        XCTAssertEqual(unit["full"] as? String, "Selectable text stays in order. Its second line remains attached.")
        let id = try XCTUnwrap(unit["id"] as? String)
        let location = try XCTUnwrap((document.assembled["pdfmap"] as? [String: [String: Any]])?[id])
        XCTAssertEqual(location["page"] as? Int, 1)
        let boxes = try XCTUnwrap(location["boxes"] as? [[Double]])
        XCTAssertEqual(boxes.count, 2)
        XCTAssertEqual(boxes[0][0], 36.0 / 600, accuracy: 0.015)
        XCTAssertLessThan(boxes[0][1], boxes[1][1])
        XCTAssertTrue(boxes.flatMap { $0 }.allSatisfy { (0...1).contains($0) })
    }

    func testSelectablePDFReadsTwoColumnsInOrder() throws {
        let data = try pdf { context in
            self.draw("Left column starts.", in: context, x: 36, y: 300, size: 16)
            self.draw("Right column starts.", in: context, x: 330, y: 300, size: 16)
            self.draw("Left column ends.", in: context, x: 36, y: 277, size: 16)
            self.draw("Right column ends.", in: context, x: 330, y: 277, size: 16)
        }
        let document = try TextFoldImporter.importData(data, fileName: "columns.pdf")
        XCTAssertEqual(try units(document).compactMap { $0["full"] as? String }, [
            "Left column starts. Left column ends.", "Right column starts. Right column ends.",
        ])
    }

    func testPasswordProtectedPDFReportsThatItNeedsUnlocking() throws {
        let data = try pdf(options: [
            kCGPDFContextOwnerPassword: "sample-owner", kCGPDFContextUserPassword: "sample-reader",
        ]) { context in
            self.draw("A protected page.", in: context, x: 36, y: 300, size: 18)
        }
        XCTAssertTrue(try XCTUnwrap(PDFDocument(data: data)).isLocked)
        XCTAssertThrowsError(try TextFoldImporter.importData(data, fileName: "locked.pdf")) {
            XCTAssertEqual($0 as? TextFoldImportError, .lockedPDF)
        }
    }

    func testScannedPDFAndImageUseVisionAndExposeOriginalCoordinates() throws {
        let image = try bitmap(text: "Offline reading works.")
        let pdfBytes = try pdf { $0.draw(image, in: CGRect(x: 36, y: 100, width: 520, height: 130)) }
        let page = try XCTUnwrap(PDFDocument(data: pdfBytes)?.page(at: 0))
        XCTAssertTrue(page.string?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let png = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        for (bytes, name, map) in [(pdfBytes, "scan.pdf", "pdfmap"), (png as Data, "scan.png", "imagemap")] {
            let document = try TextFoldImporter.importData(bytes, fileName: name)
            let unit = try XCTUnwrap(units(document).first)
            XCTAssertEqual(unit["full"] as? String, "Offline reading works.", name)
            let id = try XCTUnwrap(unit["id"] as? String)
            let location = try XCTUnwrap((document.assembled[map] as? [String: [String: Any]])?[id])
            XCTAssertEqual(location["page"] as? Int, 1)
            let boxes = try XCTUnwrap(location["boxes"] as? [[Double]])
            XCTAssertEqual(boxes.count, 1)
            XCTAssertTrue(boxes.flatMap { $0 }.allSatisfy { (0...1).contains($0) })
            XCTAssertLessThan(boxes[0][0], boxes[0][2])
            XCTAssertLessThan(boxes[0][1], boxes[0][3])
        }
    }

    private func pdf(options: [CFString: Any] = [:], draw paint: (CGContext) -> Void) throws -> Data {
        let data = NSMutableData()
        let consumer = try XCTUnwrap(CGDataConsumer(data: data))
        var bounds = CGRect(x: 0, y: 0, width: 600, height: 400)
        let context = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &bounds, options as CFDictionary))
        context.beginPDFPage(nil)
        paint(context)
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }

    private func bitmap(text: String) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: 1050, height: 260, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 1050, height: 260))
        draw(text, in: context, x: 45, y: 90, size: 72)
        return try XCTUnwrap(context.makeImage())
    }

    private func draw(_ text: String, in context: CGContext, x: CGFloat, y: CGFloat, size: CGFloat) {
        let font = CTFontCreateWithName("Helvetica" as CFString, size, nil)
        let attributed = NSAttributedString(string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
        context.textPosition = CGPoint(x: x, y: y)
        CTLineDraw(CTLineCreateWithAttributedString(attributed), context)
    }

}
