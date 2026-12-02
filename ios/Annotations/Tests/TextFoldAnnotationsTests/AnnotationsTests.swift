import Foundation
import XCTest
@testable import TextFoldAnnotations

final class AnnotationsTests: XCTestCase {
    private let paper = NotePaper(id: "md-notes", title: "Notes on 東京")
    private let date = Date(timeIntervalSince1970: 1_791_019_200)

    func testDesktopFileSurvivesNativeEditAndObsidianExport() async throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "DesktopNotes", withExtension: "json", subdirectory: "Fixtures"))
        let data = try Data(contentsOf: url)
        let desktop = try NotesDocument(json: data)
        let original = try XCTUnwrap(desktop.notes.first)
        XCTAssertEqual(original.anchor.quote.exact, "café and 東京")
        XCTAssertEqual(original.anchor.shown, NoteShown(words: 0...2, exact: "River levels rise"))
        XCTAssertEqual(original.turns.map(\.status), [.answered, .pending])
        XCTAssertEqual(original.turns.first?.citations, [try XCTUnwrap(original.anchor.unit)])

        let dir = try temporaryDirectory()
        let store = NotesStore(documentDirectory: dir, paper: desktop.paper)
        try await store.importJSON(data)
        try await store.updateNote(id: original.id, at: date) { $0.text = "À vérifier\n第二 ligne" }

        let reopened = NotesStore(documentDirectory: dir, paper: desktop.paper)
        let exported = try NotesDocument(json: await reopened.exportJSON())
        let note = try XCTUnwrap(exported.notes.first)
        XCTAssertEqual(note.id, original.id)
        XCTAssertEqual(note.text, "À vérifier\n第二 ligne")
        XCTAssertEqual(note.created, original.created)
        XCTAssertEqual(note.updated, noteTimestamp(date))
        XCTAssertEqual(note.anchor, original.anchor)
        XCTAssertEqual(note.turns, original.turns)
        XCTAssertEqual(try Data(contentsOf: store.fileURL), try exported.json())

        let obsidian = ObsidianExport.notes(exported, at: date)
        XCTAssertTrue(obsidian.markdown.contains("> [!question] What does this show?"))
        XCTAssertTrue(obsidian.markdown.contains("> _Model wording · Key_"))
        XCTAssertTrue(obsidian.markdown.contains("> _Answer in progress_"))
        XCTAssertTrue(obsidian.markdown.contains("^n-river-fixture"))
        let link = "textfold://open?paper=\(desktop.paper.id)&n=n-river-fixture&lang=en"
        XCTAssertEqual(note.readerLink(paperID: desktop.paper.id).absoluteString, link)
        XCTAssertTrue(obsidian.markdown.contains(link))
        let record = ObsidianExport.readingRecord([(exported.paper, [note])], at: date)
        XCTAssertTrue(record.markdown.contains("type: textfold/reading-record"))
        XCTAssertTrue(record.markdown.contains("[[\(obsidian.filename.dropLast(3))#^n-river-fixture|Source note]]"))
        XCTAssertTrue(record.markdown.contains(link))
    }

    func testLegacyAliasesUnicodeAndUnknownFieldsSurviveEditing() async throws {
        let legacy = Data("""
            {"format":"dynamic-reader/notes","version":1,
             "notes":[{"id":"n-legacy","kind":"ask","anchor":{
                "unit":"p-old","lang":"en","level":4,"tokens":[0,2],
                "quote":{"exact":"café 👩‍🔬 東京","future":true},"native":{"pressure":[1.25,null]}},
                "ask":{"q":"为什么？","a":"","error":"回答失败","lang":"en","future":{"count":9007199254740993}},
                "marker":"手書き","text":"原文"}],
             "corrections":{"zh":{"lines":[]}},"future":{"payload":[true,1,"𐐷"]}}
            """.utf8)
        let expected = try NotesDocument(json: legacy, fallbackPaper: paper)
        let dir = try temporaryDirectory()
        let store = NotesStore(documentDirectory: dir, paper: paper)
        try await store.importJSON(legacy)
        try await store.updateNote(id: "n-legacy", at: date) { $0.text = "編集 👋🏽" }
        let current = try await store.load()
        XCTAssertEqual(current.fields["format"], .string("textfold/notes"))
        XCTAssertEqual(current.fields["corrections"], expected.fields["corrections"])
        XCTAssertEqual(current.fields["future"], expected.fields["future"])
        XCTAssertEqual(current.notes[0].fields["marker"], .string("手書き"))
        XCTAssertEqual(current.notes[0].fields["ask"], expected.notes[0].fields["ask"])
        XCTAssertEqual(current.notes[0].anchor, expected.notes[0].anchor)
        XCTAssertTrue(String(decoding: try current.json(), as: UTF8.self).contains("9007199254740993"))
        XCTAssertEqual(current.notes[0].text, "編集 👋🏽")
        XCTAssertEqual(current.notes[0].turns[0].status, .failed("回答失败"))

        let alias = Data(String(decoding: legacy, as: UTF8.self)
            .replacingOccurrences(of: "dynamic-reader/notes", with: "paperfold/notes").utf8)
        let reimported = try await store.importJSON(alias)
        XCTAssertEqual(reimported.notes.count, 1)
        XCTAssertEqual(reimported.notes[0].text, "編集 👋🏽")
        let settled = try await store.settleLegacyEnglish(sourceLanguage: "zh", availableLanguages: ["zh"])
        XCTAssertEqual(settled.notes[0].anchor.language, "zh")
        XCTAssertEqual(settled.notes[0].turns[0].language, "zh")
        XCTAssertNotNil(settled.notes[0].fields["ask"])
        XCTAssertTrue(ObsidianExport.notes(settled).markdown.contains("回答失败"))
    }

    func testConcurrentWritesAndRejectedImportsLeaveDurablePerDocumentState() async throws {
        let dir = try temporaryDirectory()
        let first = NotesStore(documentDirectory: dir, paper: paper)
        let second = NotesStore(documentDirectory: dir, paper: paper)
        let differentPaper = NotePaper(id: "md-other", title: "Other")
        let other = NotesStore(documentDirectory: dir.appendingPathComponent("other"), paper: differentPaper)
        let a = Annotation(kind: .note, anchor: .paper(language: "en"), text: "first")
        let b = Annotation(kind: .note, anchor: .paper(language: "en"), text: "second")
        async let aSave = first.put(a)
        async let bSave = second.put(b)
        _ = try await (aSave, bSave)
        let saved = try await second.load()
        XCTAssertEqual(Set(saved.notes.map(\.id)), [a.id, b.id])
        let otherDocument = try await other.load()
        XCTAssertTrue(otherDocument.notes.isEmpty)

        let bytes = try Data(contentsOf: first.fileURL)
        let otherJSON = try await other.exportJSON()
        let versionTwo = Data(String(decoding: bytes, as: UTF8.self)
            .replacingOccurrences(of: "\"version\" : 1", with: "\"version\" : 2").utf8)
        for (invalid, expected) in [(otherJSON, NotesError.wrongPaper), (versionTwo, .unsupportedVersion)] {
            do {
                try await first.importJSON(invalid)
                XCTFail("Accepted an incompatible notes file")
            } catch {
                XCTAssertEqual(error as? NotesError, expected)
            }
        }
        XCTAssertEqual(try Data(contentsOf: first.fileURL), bytes)

        try await first.remove(id: a.id)
        let remaining = try await second.load()
        XCTAssertEqual(remaining.notes.map(\.id), [b.id])
    }

    func testWebReaderSnapshotRejectsAStaleEdit() async throws {
        let store = NotesStore(documentDirectory: try temporaryDirectory(), paper: paper)
        let encoder = JSONEncoder()
        var note = Annotation(kind: .note, anchor: .paper(language: "en"), text: "first")
        let initial = try store.saveReaderNotes(encoder.encode([note]), expected: [], at: date)
        let unchanged = try store.saveReaderNotes(encoder.encode([note]), expected: initial.notes)
        XCTAssertEqual(unchanged.notes, initial.notes)

        let edited = try await store.updateNote(id: note.id) { $0.text = "updated natively" }
        note.text = "stale web edit"
        XCTAssertThrowsError(try store.saveReaderNotes(encoder.encode([note]), expected: initial.notes)) {
            XCTAssertEqual($0 as? NotesError, .notesChanged)
        }
        let reopened = try await store.load()
        XCTAssertEqual(reopened.notes, edited.notes)
    }

    func testMovesUnicodePassageAndRewritesCitationsWhileKeepingUnknownQuoteFields() throws {
        let original = unit("p-old", section: "sec-a", ["Before", "🌊", "café", "and", "東京", "after."])
        let duplicate = unit("p-duplicate", ["café", "and", "東京", "elsewhere."])
        let moved = unit("p-new", section: "sec-b", ["New", "Before", "🌊", "café", "and", "東京", "after."])
        var anchor = try XCTUnwrap(original.anchor(language: "en", level: 4, tokens: 2...4))
        anchor.fields["quote"] = .object(anchor.quote.fields.merging(["future": .bool(true)]) { old, _ in old })
        let turns = [AskTurn(fields: ["q": .string("Which?"), "a": .string("[[p-old]] [[?]] [[!12]]"),
                                     "cites": .array([.string("p-old")])])]
        let note = Annotation(kind: .ask, anchor: anchor, turns: turns)

        var document = NotesDocument(paper: paper)
        document.notes = [note]
        document.reattach(from: snapshot([original]), to: snapshot([duplicate, moved]))
        let movedAnchor = document.notes[0].anchor
        XCTAssertEqual(movedAnchor.unit, "p-new")
        XCTAssertEqual(movedAnchor.section, "sec-b")
        XCTAssertEqual(movedAnchor.tokens, 3...5)
        XCTAssertEqual(movedAnchor.sentences, [0])
        XCTAssertEqual(movedAnchor.quote.exact, "café and 東京")
        XCTAssertEqual(movedAnchor.quote.fields["future"], .bool(true))

        let renamed = unit("p-renamed", section: "sec-b", original.tokens.map(\.text))
        document.notes = [note]
        document.reattach(from: snapshot([original]), to: snapshot([renamed]))
        XCTAssertEqual(document.notes[0].turns[0].citations, ["p-renamed"])
        XCTAssertEqual(document.notes[0].turns[0].answer, "[[p-renamed]] [[?]] [[!12]]")
    }

    func testKeepsLostPassageInNotesUntilItReturns() async throws {
        let initial = unit("p-source", ["An", "ocean", "reading."])
        let edited = unit("p-source", ["Something", "unrelated."])
        let reintroduced = unit("p-return", ["Now", "an", "ocean", "reading", "again."])
        let anchor = try XCTUnwrap(initial.anchor(language: "en", level: 4, tokens: 1...1))
        let store = NotesStore(documentDirectory: try temporaryDirectory(), paper: paper)
        try await store.put(Annotation(kind: .highlight, anchor: anchor), at: date)

        let lost = try await store.reattach(from: snapshot([initial]), to: snapshot([edited]), at: date).notes[0].anchor
        XCTAssertEqual(lost.lost?.tokens, 1...1)
        XCTAssertEqual(lost.lost?.fields["since"], .string(noteTimestamp(date)))
        XCTAssertEqual(lost.target(in: snapshot([edited]), language: "en"), .unit(id: "p-source", mark: nil))
        XCTAssertEqual(lost.quote.exact, "ocean")

        let missing = try await store.reattach(from: snapshot([edited]), to: snapshot([])).notes[0].anchor
        XCTAssertEqual(missing.target(in: snapshot([]), language: "en"), .section(id: "sec-a", on: "title", tokens: nil))
        XCTAssertEqual(missing.lost, lost.lost)
        let recovered = try await store.reattach(from: snapshot([]), to: snapshot([reintroduced])).notes[0].anchor
        XCTAssertNil(recovered.lost)
        XCTAssertEqual(recovered.target(in: snapshot([reintroduced]), language: "en"), .unit(id: "p-return", mark: .tokens(2...2)))
        let reopened = try await store.load()
        XCTAssertEqual(reopened.notes[0].anchor, recovered)
    }

    func testChangedQuoteUsesContextAndAmbiguousDuplicatesStayLost() throws {
        let old = unit("p-stable", ["The", "reference", "value", "was", "seven", "today", "at", "the", "gauge."])
        let edited = unit("p-stable", ["The", "reference", "value", "was", "nine", "today", "at", "the", "gauge."])
        let anchor = try XCTUnwrap(old.anchor(language: "en", level: 4, tokens: 4...4))
        var document = NotesDocument(paper: paper)
        document.notes = [Annotation(kind: .highlight, anchor: anchor)]
        document.reattach(from: snapshot([old]), to: snapshot([edited]))
        XCTAssertEqual(document.notes[0].anchor.quote.exact, "nine")
        XCTAssertEqual(document.notes[0].anchor.tokens, 4...4)
        XCTAssertNil(document.notes[0].anchor.lost)

        let duplicated = unit("p-stable", ["x", "seven", "x", "seven", "x"])
        document.notes = [Annotation(kind: .highlight, anchor: anchor)]
        document.reattach(from: snapshot([old]), to: snapshot([duplicated]))
        XCTAssertNotNil(document.notes[0].anchor.lost)
        XCTAssertNil(document.notes[0].anchor.tokens)
    }

    func testWrittenWordsEquationAndTranslatedSentencesResolveInTheirOwnCoordinates() throws {
        let original = unit("p-source", ["The", "river", "rises."])
        let shown = NoteShown(words: 0...1, exact: "River rises")
        let written = try XCTUnwrap(original.anchor(language: "en", level: 1, shown: shown))
        let equation = AnchorEquation(id: "eq-river", unit: original.id, latex: "x=2")
        let source = snapshot([original], equations: [equation])
        XCTAssertEqual(written.target(in: source, language: "en", shownTokens: tokens(["River", "rises"])),
                       .unit(id: original.id, mark: .shown(0...1)))
        XCTAssertEqual(written.target(in: source, language: "en", shownTokens: tokens(["River", "drops"])),
                       .unit(id: original.id, mark: nil))
        let formula = equation.anchor(section: original.section, language: "en", level: 4)
        XCTAssertEqual(formula.target(in: source, language: "zh"), .equation(id: equation.id, unit: original.id))

        let translation = NoteAnchor(unit: original.id, section: original.section, language: "zh", tokens: 0...0,
                                     sentences: [0], quote: NoteQuote(exact: "河水上涨"))
        XCTAssertEqual(translation.target(in: source, language: "en"), .unit(id: original.id, mark: .sentences([0])))
        let shifted = AnchorUnit(id: "p-source", section: "sec-a",
                                 tokens: tokens(["News.", "The", "river", "rises."]), sentences: [0..<1, 1..<4])
        let newEquation = AnchorEquation(id: "eq-shifted", unit: shifted.id, latex: equation.latex)
        var document = NotesDocument(paper: paper)
        document.notes = [written, formula, translation].map { Annotation(kind: .highlight, anchor: $0) }
        let destination = snapshot([shifted], equations: [newEquation])
        document.reattach(from: source, to: destination)
        let anchors = document.notes.map(\.anchor)
        XCTAssertEqual(anchors[0].shown, shown)
        XCTAssertEqual(anchors[1].equation, "eq-shifted")
        XCTAssertEqual(anchors[2].sentences, [1])
        XCTAssertNil(anchors[2].tokens)
        XCTAssertEqual(anchors[2].quote.exact, "河水上涨")

        document.reattach(from: destination, to: snapshot([]))
        XCTAssertEqual(document.notes[2].anchor.lost?.quote.exact, "The river rises.")
        document.reattach(from: snapshot([]), to: destination)
        XCTAssertEqual(document.notes[2].anchor.sentences, [1])
        XCTAssertNil(document.notes[2].anchor.lost)
    }

    private func tokens(_ words: [String]) -> [AnchorToken] { words.map { AnchorToken($0, spaceAfter: true) } }

    private func unit(_ id: String, section: String = "sec-a", _ words: [String]) -> AnchorUnit {
        AnchorUnit(id: id, section: section, tokens: tokens(words), sentences: [0..<words.count])
    }

    private func snapshot(_ units: [AnchorUnit], equations: [AnchorEquation] = []) -> AnchorDocument {
        AnchorDocument(sourceLanguage: "en", units: units, sections: ["sec-a", "sec-b"], equations: equations)
    }

    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        return directory
    }
}
