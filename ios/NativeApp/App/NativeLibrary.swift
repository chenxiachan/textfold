import CryptoKit
import Foundation
import TextFoldAnnotations
import TextFoldImport
import TextFoldNativeBlocks
import TextFoldIntelligence
import TextFoldSourcesImport
import TextFoldTransfer

struct NativeReadingState: Codable, Equatable, Sendable {
    var unitID: String?
    var level: ReadingLevel = .full
    var scale: Double = 1
    var language: String?
    var sentence: Int?
    var folds: [String: FoldResult] = [:]
    var translations: [String: [String: TranslationResult]] = [:]
}

struct NativeEntry: Codable, Identifiable, Hashable, Sendable {
    let id: UUID
    let title: String
    let documentID: String
    let importedAt: Date
    let digest: String
    var name: String?
    var originalName: String?
    var bundleID: String?
    var revision: String?
    var isExample: Bool?

    var displayTitle: String { name ?? title }
}

struct OpenDocument: Sendable {
    let entry: NativeEntry
    let document: NativeDocument
    let richBlocks: TextFoldNativeDocument
    let directory: URL
    let original: URL?
    var state: NativeReadingState
    var notes: NotesStore { NotesStore(documentDirectory: directory, paper: document.paper) }
}

actor NativeLibrary {
    let root: URL

    init(root: URL) throws {
        self.root = root
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    static func applicationSupport() throws -> NativeLibrary {
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                  appropriateFor: nil, create: true)
        return try NativeLibrary(root: support.appendingPathComponent("TextFold Native", isDirectory: true))
    }

    func entries(inTrash: Bool = false) throws -> [NativeEntry] {
        let directories = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil,
                                                                       options: .skipsHiddenFiles)
        return try directories.filter { folder in
            UUID(uuidString: folder.lastPathComponent) != nil &&
            FileManager.default.fileExists(atPath: folder.appendingPathComponent(".trashed").path) == inTrash
        }.map { url in
            try read(NativeEntry.self, from: url.appendingPathComponent("entry.json"))
        }.sorted { $0.importedAt > $1.importedAt }
    }

    func setTrashed(_ id: UUID, _ trashed: Bool) throws {
        let marker = directory(id).appendingPathComponent(".trashed")
        guard FileManager.default.fileExists(atPath: directory(id).appendingPathComponent("entry.json").path) else {
            throw NativeError.missingDocument
        }
        if trashed {
            try Data().write(to: marker, options: .atomic)
        } else if FileManager.default.fileExists(atPath: marker.path) {
            try FileManager.default.removeItem(at: marker)
        }
    }

    func example() throws -> NativeEntry {
        if let hidden = try entries(inTrash: true).first(where: { $0.isExample == true }) { return hidden }
        if let example = try entries().first(where: { $0.isExample == true }) { return example }
        guard let rich = Bundle.main.url(forResource: "example-rich", withExtension: "json"),
              let source = Bundle.main.url(forResource: "example", withExtension: "md") else {
            throw NativeError.missingExample
        }
        return try install(rich: Data(contentsOf: rich), example: true, original: (source.lastPathComponent, source))
    }

    func importFile(_ url: URL, fileName: String? = nil) throws -> [NativeEntry] {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let isDirectory = try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
        if isDirectory { return try importBundle(url) }
        let name = fileName ?? url.lastPathComponent
        let bytes = try coordinatedRead(url)
        switch URL(fileURLWithPath: name).pathExtension.lowercased() {
        case "json":
            return [try install(rich: PortableTextFoldDocument.convert(bytes) ?? bytes)]
        case "html", "htm", "xhtml":
            if let embedded = NativeDocument.embeddedJSON(bytes) {
                return [try install(rich: embedded)]
            }
        default:
            break
        }
        return [try importSource(bytes, name: name)]
    }

    func importSource(_ data: Data, name: String, url: URL? = nil, language: String? = nil) throws -> NativeEntry {
        let imported = try TextFoldImporter.importData(data, fileName: name, sourceURL: url, language: language)
        return try install(rich: imported.assembledJSON, source: (imported.fileName, imported.original))
    }

    func importFetched(_ source: SourceDocument, originalPDF: Data? = nil) throws -> NativeEntry {
        let safeName = source.title.replacingOccurrences(of: "/", with: "–").replacingOccurrences(of: "\\", with: "–")
        let suffix = originalPDF != nil ? "pdf" : (source.format == .markdown ? "md" : "txt")
        let bytes = originalPDF ?? Data(source.content.utf8)
        let imported = try TextFoldImporter.importData(bytes, fileName: safeName + "." + suffix,
                                                       sourceURL: source.provenance.linkBaseURL,
                                                       language: source.provenance.language)
        var payload = try imported.assembled
        var metadata = payload["meta"] as? [String: Any] ?? [:]
        metadata["title"] = source.title
        if !source.provenance.authors.isEmpty { metadata["authors"] = source.provenance.authors }
        metadata["html_url"] = source.provenance.pageURL.absoluteString
        metadata["abs_url"] = source.inputURL.absoluteString
        if let date = source.provenance.publicationDate { metadata["date"] = date }
        if let license = source.provenance.licenseURL { metadata["license"] = license.absoluteString }
        metadata["native_coverage"] = source.coverage.rawValue
        payload["meta"] = metadata
        let rich = try JSONSerialization.data(withJSONObject: payload, options: .sortedKeys)
        return try install(rich: rich, source: (imported.fileName, imported.original))
    }

    func open(_ id: UUID) throws -> OpenDocument {
        let folder = directory(id)
        let entry = try read(NativeEntry.self, from: folder.appendingPathComponent("entry.json"))
        let bytes = try Data(contentsOf: folder.appendingPathComponent("document.json"))
        let document = try NativeDocument(bytes: bytes)
        let richBlocks = try TextFoldNativeDocument(data: bytes)
        let state: NativeReadingState
        do {
            state = try read(NativeReadingState.self, from: folder.appendingPathComponent("position.json"))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            state = NativeReadingState()
        }
        let original = entry.originalName.map { folder.appendingPathComponent("source", isDirectory: true).appendingPathComponent($0) }
        return OpenDocument(entry: entry, document: document, richBlocks: richBlocks, directory: folder, original: original, state: state)
    }

    func rename(_ id: UUID, to name: String) throws {
        let url = directory(id).appendingPathComponent("entry.json")
        var entry = try read(NativeEntry.self, from: url)
        let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
        entry.name = value.isEmpty ? nil : value
        try JSONEncoder().encode(entry).write(to: url, options: .atomic)
    }

    func save(_ state: NativeReadingState, for id: UUID) throws {
        guard FileManager.default.fileExists(atPath: directory(id).path) else { throw NativeError.missingDocument }
        let url = directory(id).appendingPathComponent("position.json")
        try JSONEncoder().encode(state).write(to: url, options: .atomic)
    }

    func richExport(_ id: UUID) async throws -> Data {
        let open = try open(id)
        let bytes = try Data(contentsOf: open.directory.appendingPathComponent("document.json"))
        guard var payload = try JSONSerialization.jsonObject(with: bytes) as? [String: Any] else {
            throw NativeError.invalidDocument
        }
        let annotations = try await open.notes.load().notes
        NativeRichExport.mergeLayers(open.state, from: open.document, into: &payload)
        payload["notes"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(annotations))
        return try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
    }

    func editsExport(_ open: OpenDocument, notes: NotesDocument) throws -> Data {
        guard let bundleID = open.entry.bundleID else { throw TransferError.invalidEdits }
        let bundle = try TransferBundle.open(at: bundles.appendingPathComponent(bundleID))
        let baselineURL = try bundle.fileURL("notes.json", for: open.entry.documentID)
        let baseline = try NotesDocument(json: Data(contentsOf: baselineURL), fallbackPaper: open.document.paper)
        let languages = Set([open.document.sourceLanguage] + (open.document.meta.langs ?? []))
        let export = try NativeTransferEdits.changes(from: baseline.notes, to: notes.notes, languages: languages)
        let payload: [String: Any] = [
            "format": "textfold/mobile-edits", "version": 1, "bundle": bundleID,
            "document": open.entry.documentID, "revision": open.entry.revision ?? "", "changes": export
        ]
        let json = String(decoding: try JSONSerialization.data(withJSONObject: payload, options: .sortedKeys), as: UTF8.self)
        return try TransferEditsFile(readerJSON: json, bundle: bundle, documentID: open.entry.documentID).data
    }

    private var bundles: URL { root.appendingPathComponent(".bundles", isDirectory: true) }

    private func importBundle(_ url: URL) throws -> [NativeEntry] {
        let validated = try TransferBundle.open(at: url)
        let destination = bundles.appendingPathComponent(validated.id, isDirectory: true)
        try FileManager.default.createDirectory(at: bundles, withIntermediateDirectories: true)
        let bundle: TransferBundle
        if FileManager.default.fileExists(atPath: destination.path) {
            bundle = try TransferBundle.open(at: destination)
        } else {
            bundle = try TransferBundle.copyFromFiles(url, to: destination)
        }
        let ready = try bundle.documents.map { item in
            let bytes = try Data(contentsOf: bundle.fileURL("document.json", for: item.id))
            let doc = try NativeDocument(bytes: bytes)
            guard doc.meta.id == item.id else { throw NativeError.invalidDocument }
            let notes = try NotesDocument(json: Data(contentsOf: bundle.fileURL("notes.json", for: item.id)),
                                          fallbackPaper: doc.paper)
            guard notes.paper.id == doc.paper.id else { throw NotesError.wrongPaper }
            let path = item.originalPaths.first(where: { $0.lowercased().hasSuffix(".pdf") }) ?? item.originalPaths.first
            let original = try path.map { path in
                let file = try bundle.fileURL(path, for: item.id)
                return (file.lastPathComponent, file)
            }
            return (item, bytes, notes, original)
        }
        return try ready.map { item, bytes, notes, original in
            try install(rich: bytes, original: original, notes: notes, bundleID: bundle.id, revision: item.revision)
        }
    }

    private func install(
        rich: Data, example: Bool = false, original: (String, URL)? = nil, source: (String, Data)? = nil,
        notes: NotesDocument? = nil, bundleID: String? = nil, revision: String? = nil
    ) throws -> NativeEntry {
        let document = try NativeDocument(bytes: rich)
        let digest = SHA256.hash(data: rich).map { String(format: "%02x", $0) }.joined()
        if let existing = try entries().first(where: { entry in
            entry.digest == digest && entry.bundleID == bundleID && entry.revision == revision
                && (!example || entry.isExample == true)
        }) { return existing }
        let originalName = (original?.0 ?? source?.0).map { URL(fileURLWithPath: $0).lastPathComponent }
        let entry = NativeEntry(id: UUID(), title: document.meta.title, documentID: document.meta.id, importedAt: .now,
                                digest: digest, originalName: originalName, bundleID: bundleID, revision: revision,
                                isExample: example)
        let stage = root.appendingPathComponent("." + entry.id.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: stage) }
        try rich.write(to: stage.appendingPathComponent("document.json"))
        let initial = try notes ?? document.embeddedNotes()
        try initial.json().write(to: stage.appendingPathComponent("notes.json"))
        try JSONEncoder().encode(entry).write(to: stage.appendingPathComponent("entry.json"))
        if let originalName {
            let sourceDirectory = stage.appendingPathComponent("source", isDirectory: true)
            try FileManager.default.createDirectory(at: sourceDirectory, withIntermediateDirectories: false)
            let target = sourceDirectory.appendingPathComponent(originalName)
            if let original { try FileManager.default.copyItem(at: original.1, to: target) }
            if let source { try source.1.write(to: target) }
        } else if let pdf = document.pdf, let data = Data(base64Encoded: pdf), data.starts(with: Data("%PDF-".utf8)) {
            let sourceDirectory = stage.appendingPathComponent("source", isDirectory: true)
            try FileManager.default.createDirectory(at: sourceDirectory, withIntermediateDirectories: false)
            try data.write(to: sourceDirectory.appendingPathComponent("original.pdf"))
            var withPDF = entry
            withPDF.originalName = "original.pdf"
            try JSONEncoder().encode(withPDF).write(to: stage.appendingPathComponent("entry.json"), options: .atomic)
            try FileManager.default.moveItem(at: stage, to: directory(entry.id))
            return withPDF
        }
        try FileManager.default.moveItem(at: stage, to: directory(entry.id))
        return entry
    }

    private func coordinatedRead(_ url: URL) throws -> Data {
        var failure: NSError?
        var data: Result<Data, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &failure) { coordinated in
            data = Result { try Data(contentsOf: coordinated) }
        }
        if let failure { throw failure }
        guard let data else { throw NativeError.missingDocument }
        return try data.get()
    }

    private func directory(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString, isDirectory: true) }

    private func read<T: Decodable>(_ type: T.Type, from url: URL) throws -> T {
        try JSONDecoder().decode(type, from: Data(contentsOf: url))
    }
}

enum NativeTransferEdits {
    static func changes(from original: [Annotation], to notes: [Annotation], languages: Set<String>) throws -> [[String: Any]] {
        var previous = Dictionary(original.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var updated: [[String: Any]] = []
        for note in notes {
            if let old = previous.removeValue(forKey: note.id) {
                if old.kind != .ask, old.text != note.text || old.fields["shade"] != note.fields["shade"] {
                    let shade: Any = note.fields["shade"] == nil ? NSNull() : note.shade
                    updated.append(["op": "update", "id": note.id, "text": note.text, "shade": shade])
                }
            } else if note.kind == .note || note.kind == .highlight {
                if let language = note.anchor.language, !languages.contains(language) {
                    throw NativeError.desktopLanguage(language)
                }
                let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(note))
                updated.append(["op": "add", "note": encoded])
            }
        }
        updated += previous.keys.sorted().map { ["op": "delete", "id": $0] }
        return updated
    }
}


private enum NativeRichExport {
    static func mergeLayers(_ state: NativeReadingState, from document: NativeDocument, into payload: inout [String: Any]) {
        guard !state.folds.isEmpty || !state.translations.isEmpty,
              var units = payload["units"] as? [String: [String: Any]],
              var meta = payload["meta"] as? [String: Any] else { return }

        var translatedLanguages: Set<String> = []
        for (id, source) in document.units {
            guard var unit = units[id] else { continue }
            var ladder = unit["lad"] as? [String: Any] ?? ["role": "context", "ev": document.evidence(source)]
            let sentenceCount = source.sents.isEmpty && !source.toks.isEmpty ? 1 : source.sents.count
            var merged = false
            if let fold = state.folds[id], fold.unitID == id {
                let evidence = fold.citations.compactMap { citation -> Int? in
                    guard citation.id.unitID == id, let index = Int(citation.id.sentenceID),
                          (0..<sentenceCount).contains(index) else { return nil }
                    return index
                }
                ladder.merge(written(topic: fold.topic, takeaway: fold.takeaway, reason: fold.reason)) { _, new in new }
                ladder["ev"] = Set(evidence).sorted()
                ladder.removeValue(forKey: "glue")
                switch fold.provenance {
                case .firstSentence: ladder["model"] = "local"
                case .model(let name): ladder["model"] = name
                }
                unit["lad"] = ladder
                merged = true
            }

            var layers = unit["tr"] as? [String: Any] ?? [:]
            for (language, results) in state.translations {
                guard let result = results[id], result.unitID == id, result.language == language,
                      let layer = translation(result, sentenceCount: sentenceCount) else { continue }
                layers[language] = layer
                translatedLanguages.insert(language)
                unit["tr"] = layers
                if unit["lad"] == nil { unit["lad"] = ladder }
                merged = true
            }
            guard merged else { continue }
            if source.sents.isEmpty, sentenceCount == 1 { unit["sents"] = [[0, source.toks.count]] }
            units[id] = unit
        }

        if !translatedLanguages.isEmpty {
            var languages = meta["langs"] as? [String] ?? []
            var translated = meta["translated"] as? [String] ?? []
            for language in [document.sourceLanguage] + translatedLanguages.sorted() where !languages.contains(language) {
                languages.append(language)
            }
            for language in translatedLanguages.sorted() where !translated.contains(language) {
                translated.append(language)
            }
            meta["langs"] = languages
            meta["translated"] = translated
        }

        payload["units"] = units
        payload["meta"] = meta
    }

    private static func translation(_ result: TranslationResult, sentenceCount: Int) -> [String: Any]? {
        guard let first = result.sentences.first else { return nil }
        var byIndex: [Int: String] = [:]
        for sentence in result.sentences {
            guard let index = Int(sentence.id), (0..<sentenceCount).contains(index) else { return nil }
            byIndex[index] = sentence.text
        }
        var tokens: [[String: Any]] = []
        var ranges: [[Int]] = []
        for index in 0..<sentenceCount {
            let start = tokens.count
            if let sentence = byIndex[index] {
                if !tokens.isEmpty { tokens[tokens.count - 1]["s"] = 1 }
                tokens += NativeTokens.tokenize(sentence)
            }
            // Desktop Brief uses source sentence indices, including when some source ranges were empty.
            ranges.append([start, tokens.count])
        }
        let ladder = written(topic: result.fold?.topic ?? first.text,
                             takeaway: result.fold?.takeaway ?? first.text, reason: result.fold?.reason)
        return ["toks": tokens, "sents": ranges, "lad": ladder]
    }

    private static func written(topic: String, takeaway: String, reason: String?) -> [String: Any] {
        var brief = NativeTokens.tokenize(takeaway)
        let takeawayCount = brief.count
        if let reason, !brief.isEmpty {
            brief[brief.count - 1]["s"] = 1
            brief += NativeTokens.tokenize(reason)
        }
        return ["brief": brief, "tn": takeawayCount, "topic": NativeTokens.tokenize(topic)]
    }

}

enum NativeTokens {
    private static let tokenPattern = try! NSRegularExpression(pattern: #"\s+|\$[^\s$][^$\r\n]*\$|[\p{L}\p{M}\p{N}]+(?:['’-][\p{L}\p{M}\p{N}]+)*|\X"#)

    static func tokenize(_ text: String) -> [[String: Any]] {
        var tokens: [[String: Any]] = []
        tokenPattern.enumerateMatches(in: text, range: NSRange(text.startIndex..., in: text)) { match, _, _ in
            guard let match, let range = Range(match.range, in: text) else { return }
            let piece = text[range]
            if piece.allSatisfy(\.isWhitespace) {
                if !tokens.isEmpty { tokens[tokens.count - 1]["s"] = 1 }
            } else if piece.count > 2, piece.first == "$", piece.last == "$" {
                tokens.append(["x": String(piece.dropFirst().dropLast())])
            } else {
                tokens.append(["t": String(piece)])
            }
        }
        return tokens
    }
}
