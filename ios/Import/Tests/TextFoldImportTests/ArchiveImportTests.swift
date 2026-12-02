import Foundation
import XCTest
import TextFoldImport

final class ArchiveImportTests: XCTestCase {
    private func fixture(_ name: String) throws -> URL {
        try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures"))
    }

    private func load(_ name: String) throws -> TextFoldImportedDocument {
        let url = try fixture(name)
        let result = try TextFoldImporter.importFile(url)
        XCTAssertEqual(result.original, try Data(contentsOf: url))
        return result
    }

    private func figures(_ assembled: [String: Any]) throws -> [[String: Any]] {
        try XCTUnwrap(assembled["blocks"] as? [[String: Any]]).filter { $0["k"] as? String == "fig" }
    }

    private func atoms(_ assembled: [String: Any], kind: String) throws -> [[String: String]] {
        try XCTUnwrap(assembled["atoms"] as? [String: [String: String]]).values.filter { $0["kind"] == kind }
    }

    private func sections(_ document: TextFoldImportedDocument) throws -> [[String: Any]] {
        try XCTUnwrap(document.projection["sections"] as? [[String: Any]])
    }

    private func prose(_ section: [String: Any]) throws -> [String] {
        try XCTUnwrap(section["units"] as? [[String: Any]]).compactMap { $0["full"] as? String }
    }

    func testWordPreservesParagraphsMathFootnotesMergedCellsAndReferenceTargets() throws {
        let document = try load("word.docx")
        let source = try document.assembled
        XCTAssertEqual(document.title, "Field word")
        XCTAssertEqual(try document.projection["authors"] as? [String], ["Field Team"])
        let contents = try sections(document)
        XCTAssertEqual(contents.compactMap { $0["title"] as? String }, ["Calibration"])
        XCTAssertEqual(try prose(XCTUnwrap(contents.first)), [
            "The calibration uses $x^{2}$.", "See observations or the protocol.",
            "Table 1. Station counts.", "Figure 1. Survey gate.", "Observations follow.",
        ])
        let notes = try atoms(source, kind: "note").compactMap { $0["html"] }
        XCTAssertEqual(notes.count, 2)
        XCTAssertTrue(notes.contains { $0.contains(">1</sup>Only duplicate readings were used.<br>The second note paragraph remains.") })
        XCTAssertTrue(notes.contains { $0.contains(">2</sup>The field log is archived.") })

        let blocks = try figures(source)
        XCTAssertEqual(blocks.compactMap { $0["kind"] as? String }, ["table", "figure"])
        let table = try XCTUnwrap(blocks[0]["html"] as? String)
        XCTAssertTrue(table.contains("<th><p>Station</p></th><th><p>Count</p></th>"))
        XCTAssertTrue(table.contains("<td rowspan=\"2\"><p>North</p></td><td><p>24</p></td></tr><tr><td><p>28</p></td>"))
        XCTAssertTrue((blocks[1]["html"] as? String)?.contains("alt=\"Survey gate, overhead\"") == true)
        XCTAssertTrue((blocks[1]["html"] as? String)?.contains("data:image/png;base64,") == true)
        XCTAssertTrue(blocks.allSatisfy { $0["cap"] is String })
        let aliases = try XCTUnwrap(source["alias"] as? [String: String])
        let edges = try XCTUnwrap(source["edges"] as? [[String: String]])
        XCTAssertEqual(edges.count, 1)
        XCTAssertEqual(edges.first?["t"], aliases["results"])
        XCTAssertTrue(try atoms(source, kind: "ref").contains { $0["html"]?.contains("https://example.org/protocol") == true })
    }

    func testWorkbookUsesWorkbookOrderAndPreservesSparseGridAndCachedValues() throws {
        let document = try load("workbook.xlsx")
        XCTAssertEqual(try sections(document).compactMap { $0["title"] as? String }, ["North", "South"])
        let tables = try figures(document.assembled).compactMap { $0["html"] as? String }
        XCTAssertEqual(tables.count, 2)
        XCTAssertTrue(tables[0].contains("<th><a class=\"ltx_ref\" href=\"https://example.org/station\">Station</a></th><th></th><th>Count</th>"))
        XCTAssertTrue(tables[0].contains("<td colspan=\"2\" rowspan=\"2\">North gate</td><td>24<span class=\"ltx_note ltx_role_footnote\">"))
        XCTAssertTrue(tables[0].contains("Verified in the field."))
        XCTAssertTrue(tables[0].contains("<tr><td>True</td></tr>"))
        XCTAssertTrue(tables[1].contains("<th>South gate</th><th>18</th>"))
    }

    func testPresentationUsesRelationshipAndReadingOrderWithSpeakerNotesAfterSlide() throws {
        let document = try load("slides.pptx")
        let pages = try sections(document)
        XCTAssertEqual(pages.compactMap { $0["title"] as? String }, ["First slide", "Second slide"])
        XCTAssertEqual(try prose(pages[0]), ["Read this first.", "Read this second.", "Figure 1. The survey gate.",
                                           "Speaker note for the first slide.", "Second speaker paragraph."])
        XCTAssertEqual(try prose(pages[1]), ["The final paragraph."])
        let blocks = try figures(document.assembled)
        XCTAssertEqual(blocks.compactMap { $0["kind"] as? String }, ["table", "figure"])
        XCTAssertTrue((blocks[0]["html"] as? String)?.contains("<td><p>Offline</p></td><td><p>24</p></td>") == true)
        XCTAssertTrue((blocks[1]["html"] as? String)?.contains("alt=\"Gate from above\"") == true)
        XCTAssertTrue(blocks[1]["cap"] is String)
    }

    func testEPUBUsesSpineOrderAndResolvesRelativeAssetsAndCrossChapterLinks() throws {
        let document = try load("book.epub")
        XCTAssertEqual(document.title, "Field Book")
        XCTAssertEqual(try document.projection["lang"] as? String, "en")
        let pages = try sections(document)
        XCTAssertEqual(pages.compactMap { $0["title"] as? String }, ["First chapter", "Second chapter"])
        XCTAssertEqual(try prose(pages[0]), ["Initial reading. Skip to the result.", "Figure 1. River gate.", "Table 1. Readings."])
        XCTAssertEqual(try prose(pages[1]), ["Second chapter prose."])
        let source = try document.assembled
        let blocks = try figures(source)
        XCTAssertEqual(blocks.compactMap { $0["kind"] as? String }, ["figure", "table"])
        XCTAssertTrue((blocks[0]["html"] as? String)?.contains("alt=\"The gate from above\"") == true)
        XCTAssertTrue((blocks[0]["html"] as? String)?.contains("data:image/png;base64,") == true)
        XCTAssertTrue((blocks[1]["html"] as? String)?.contains("<td>North</td><td>24</td>") == true)
        let note = try XCTUnwrap(atoms(source, kind: "note").first?["html"])
        XCTAssertTrue(note.contains(">7</sup>Only repeat measurements were used.<br>The second note paragraph remains."))
        let edges = try XCTUnwrap(source["edges"] as? [[String: String]])
        XCTAssertEqual(edges.count, 1)
        XCTAssertEqual(edges.first?["tk"], "unit")
    }

    func testMarkdownFootnotesKeepFirstReferenceOrderAndLiteralCode() throws {
        let raw = #"""
        # Field notes

        First[^Z] and *second[^a]* and again[^z]. An unknown [^missing]. A literal \[^a] and `[^z]`.

        ```
        [^fake]: Not a definition.
        ```

        [^a]: Second note.
        [^z]: First **note**.

            Another paragraph with [the protocol](https://example.org).
        """#
        let result = try TextFoldImporter.importData(Data(raw.utf8), fileName: "notes.md")
        let assembled = try result.assembled
        let notes = try atoms(assembled, kind: "note").compactMap { $0["html"] }
        XCTAssertEqual(result.title, "Field notes")
        XCTAssertEqual(notes.count, 3)
        XCTAssertEqual(notes.filter { $0.contains(">1</sup>First <strong>note</strong>.<br>Another paragraph") }.count, 2, notes.joined(separator: "\n"))
        XCTAssertTrue(notes.contains { $0.contains(">2</sup>Second note.") })
        XCTAssertTrue(notes.contains { $0.contains("href=\"https://example.org\"") })
        let text = try prose(XCTUnwrap(sections(result).first)).joined(separator: " ")
        XCTAssertTrue(text.contains("First and second and again."))
        XCTAssertTrue(text.contains("[^missing]"))
        XCTAssertEqual(text.components(separatedBy: "[^a]").count - 1, 1)
        XCTAssertTrue(text.contains("[^z]"))
        let blocks = try XCTUnwrap(assembled["blocks"] as? [[String: Any]])
        XCTAssertTrue(blocks.contains { ($0["html"] as? String)?.contains("[^fake]: Not a definition.") == true })
    }

    func testRejectsTruncatedMislabeledEncryptedUnsupportedAndOversizeArchives() throws {
        let data = try Data(contentsOf: fixture("word.docx"))
        func expect(_ expected: TextFoldImportError, _ content: Data, _ name: String = "input.docx") {
            XCTAssertThrowsError(try TextFoldImporter.importData(content, fileName: name)) {
                XCTAssertEqual($0 as? TextFoldImportError, expected)
                XCTAssertFalse($0.localizedDescription.isEmpty)
            }
        }
        expect(.invalidArchive, Data(data.dropLast(12)))
        expect(.invalidArchive, data, "input.epub")
        expect(.invalidArchive, data, "input.pptx")
        expect(.unsupportedArchive, Data([0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]))
        let header = try XCTUnwrap(data.range(of: Data([0x50, 0x4B, 0x01, 0x02]))?.lowerBound)
        var unsupported = data
        unsupported[header + 10] = 99
        expect(.unsupportedArchive, unsupported)
        var locked = data
        locked[header + 8] |= 1
        expect(.unsupportedArchive, locked)
        var oversize = data
        oversize.replaceSubrange((header + 24)..<(header + 28), with: [0, 0, 0, 2])
        expect(.archiveTooLarge, oversize)
        expect(.archiveTooLarge, Data(count: 48 * 1024 * 1024 + 1))
        let path = "word/document.xml"
        let range = try XCTUnwrap(data.range(of: Data(path.utf8), options: .backwards))
        let documentHeader = range.lowerBound - 46
        var badCRC = data
        badCRC[documentHeader + 16] ^= 1
        expect(.invalidArchive, badCRC)
    }
}
