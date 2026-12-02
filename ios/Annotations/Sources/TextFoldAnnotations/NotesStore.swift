import Foundation

/// The host supplies the directory of the document, including its stable paper ID.
public actor NotesStore {
    private static let fileLock = NSLock()
    public nonisolated let fileURL: URL
    public nonisolated let paper: NotePaper

    public init(documentDirectory: URL, paper: NotePaper) {
        fileURL = documentDirectory.appendingPathComponent("notes.json")
        self.paper = paper
    }

    public func load() throws -> NotesDocument {
        try Self.fileLock.withLock { try read() }
    }

    public func exportJSON() throws -> Data {
        try load().json()
    }

    /// Add imported IDs and missing metadata. On a collision the local note wins.
    @discardableResult
    public func importJSON(_ data: Data) throws -> NotesDocument {
        let incoming = try NotesDocument(json: data, fallbackPaper: paper)
        try checkPaper(incoming)
        return try write { current in
            let existing = Set(current.notes.map(\.id))
            current.notes += incoming.notes.filter { !existing.contains($0.id) }
            let localPaper = current.paper.fields
            current.fields = incoming.fields.merging(current.fields) { _, local in local }
            current.fields["paper"] = .object(incoming.paper.fields.merging(localPaper) { imported, local in
                local.string == "" ? imported : local
            })
        }
    }

    /// Put a complete note, such as the JSON object returned by the web reader.
    @discardableResult
    public func put(_ note: Annotation, at date: Date = .now) throws -> NotesDocument {
        try write { document in
            var record = note
            let index = document.notes.firstIndex { $0.id == note.id }
            let previous = index.map { document.notes[$0] }
            stamp(&record, created: previous?.created, at: date)
            if let index { document.notes[index] = record }
            else { document.notes.append(record) }
        }
    }

    @discardableResult
    public func putJSON(_ data: Data) throws -> NotesDocument {
        try put(JSONDecoder().decode(Annotation.self, from: data))
    }

    /// Save the static reader's complete localStorage note array, against its last saved state.
    @discardableResult
    public nonisolated func saveReaderNotes(
        _ json: Data, expected: [Annotation], at date: Date = .now
    ) throws -> NotesDocument {
        let notes = try NotesDocument.checked(JSONDecoder().decode([Annotation].self, from: json))
        return try write { document in
            guard document.notes == expected else { throw NotesError.notesChanged }
            let previous = Dictionary(uniqueKeysWithValues: expected.map { ($0.id, $0) })
            document.notes = notes.map { note in
                let old = previous[note.id]
                var record = note
                if let old {
                    // The web view still holds its own timestamps after a native save.
                    record.fields["created"] = old.fields["created"] ?? record.fields["created"]
                    record.fields["updated"] = old.fields["updated"] ?? record.fields["updated"]
                    if record == old { return old }
                }
                stamp(&record, created: old?.created, at: date)
                return record
            }
        }
    }

    /// Edit the current note inside the write lock, retaining fields the editor did not touch.
    @discardableResult
    public func updateNote(
        id: String, at date: Date = .now, _ edit: @Sendable (inout Annotation) throws -> Void
    ) throws -> NotesDocument {
        try write { document in
            guard let index = document.notes.firstIndex(where: { $0.id == id }) else { throw NotesError.noteRemoved }
            let created = document.notes[index].created
            try edit(&document.notes[index])
            guard document.notes[index].id == id else { throw NotesError.invalidNote }
            stamp(&document.notes[index], created: created, at: date)
        }
    }

    @discardableResult
    public func remove(id: String) throws -> NotesDocument {
        try write { $0.notes.removeAll { $0.id == id } }
    }

    @discardableResult
    public func reattach(
        from old: AnchorDocument, to new: AnchorDocument, at date: Date = .now
    ) throws -> NotesDocument {
        try write { $0.reattach(from: old, to: new, at: date) }
    }

    @discardableResult
    public func settleLegacyEnglish(sourceLanguage: String, availableLanguages: Set<String>) throws -> NotesDocument {
        try write { $0.relabelLegacyEnglish(sourceLanguage: sourceLanguage, availableLanguages: availableLanguages) }
    }

    private nonisolated func checkPaper(_ document: NotesDocument) throws {
        guard !paper.id.isEmpty else { throw NotesError.missingPaper }
        guard document.paper.id == paper.id else { throw NotesError.wrongPaper }
    }

    private nonisolated func read() throws -> NotesDocument {
        let data: Data
        do { data = try Data(contentsOf: fileURL) }
        catch let error as CocoaError where [.fileReadNoSuchFile, .fileNoSuchFile].contains(error.code) {
            let document = NotesDocument(paper: paper)
            try checkPaper(document)
            return document
        }
        let document = try NotesDocument(json: data, fallbackPaper: paper)
        try checkPaper(document)
        return document
    }

    private nonisolated func write(_ change: (inout NotesDocument) throws -> Void) throws -> NotesDocument {
        try Self.fileLock.withLock {
            var document = try read()
            try change(&document)
            let data = try document.json()
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: fileURL, options: .atomic)
            return document
        }
    }

    private nonisolated func stamp(_ note: inout Annotation, created: String?, at date: Date) {
        let timestamp = noteTimestamp(date)
        note.fields["created"] = .string(created ?? note.created ?? timestamp)
        note.fields["updated"] = .string(timestamp)
    }
}

func noteTimestamp(_ date: Date) -> String {
    ISO8601DateFormatter().string(from: date)
}
