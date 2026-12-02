import Foundation

public enum NoteJSON: Codable, Equatable, Sendable {
    case null, bool(Bool), number(Decimal), string(String), array([NoteJSON]), object([String: NoteJSON])

    public init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if value.decodeNil() { self = .null }
        else if let bool = try? value.decode(Bool.self) { self = .bool(bool) }
        else if let number = try? value.decode(Decimal.self) { self = .number(number) }
        else if let string = try? value.decode(String.self) { self = .string(string) }
        else if let array = try? value.decode([NoteJSON].self) { self = .array(array) }
        else { self = .object(try value.decode([String: NoteJSON].self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var value = encoder.singleValueContainer()
        switch self {
        case .null: try value.encodeNil()
        case .bool(let bool): try value.encode(bool)
        case .number(let number): try value.encode(number)
        case .string(let string): try value.encode(string)
        case .array(let array): try value.encode(array)
        case .object(let object): try value.encode(object)
        }
    }

    public var string: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    public var object: [String: NoteJSON]? {
        if case .object(let value) = self { return value }
        return nil
    }

    var array: [NoteJSON]? {
        if case .array(let value) = self { return value }
        return nil
    }

    var integer: Int? {
        guard case .number(let number) = self else { return nil }
        let value = NSDecimalNumber(decimal: number).intValue
        return number == Decimal(value) ? value : nil
    }

    var integers: [Int]? {
        guard let array else { return nil }
        let values = array.compactMap(\.integer)
        return values.count == array.count && values.allSatisfy { $0 >= 0 } ? values : nil
    }

    var indices: ClosedRange<Int>? {
        guard let values = integers, values.count == 2, values[0] <= values[1] else { return nil }
        return values[0]...values[1]
    }

    static func int(_ value: Int) -> Self { .number(Decimal(value)) }

    static func indices(_ value: ClosedRange<Int>?) -> Self {
        guard let value else { return .null }
        return .array([.int(value.lowerBound), .int(value.upperBound)])
    }
}

public enum NotesError: LocalizedError, Equatable {
    case unsupportedFormat, unsupportedVersion, missingPaper, wrongPaper, invalidNote, duplicateNote, noteRemoved
    case notesChanged

    public var errorDescription: String? {
        switch self {
        case .unsupportedFormat: return "Choose a TextFold notes JSON file."
        case .unsupportedVersion: return "Open this notes file in a version of TextFold that supports it."
        case .missingPaper: return "The notes file has no document ID. Open the original document and try again."
        case .wrongPaper: return "These notes belong to another document. Open that document to import them."
        case .invalidNote: return "A note is missing its ID or anchor. Check the notes file before trying again."
        case .duplicateNote: return "The notes file contains duplicate IDs. Resolve them before importing it."
        case .noteRemoved: return "This note was removed. Close the editor to refresh the list."
        case .notesChanged: return "The annotations changed. Reload the document and try again."
        }
    }
}

public struct NotePaper: Equatable, Sendable {
    public private(set) var fields: [String: NoteJSON]
    public var id: String { fields["id"]?.string ?? "" }
    public var title: String { fields["title"]?.string ?? "" }

    public init(fields: [String: NoteJSON]) { self.fields = fields }

    public init(id: String, title: String, version: String = "", url: String = "") {
        fields = ["id": .string(id), "title": .string(title), "version": .string(version), "url": .string(url)]
    }
}

public struct NoteQuote: Equatable, Sendable {
    public private(set) var fields: [String: NoteJSON]
    public var exact: String { fields["exact"]?.string ?? "" }
    public var prefix: String { fields["prefix"]?.string ?? "" }
    public var suffix: String { fields["suffix"]?.string ?? "" }

    init(fields: [String: NoteJSON]) { self.fields = fields }

    public init(exact: String, prefix: String = "", suffix: String = "") {
        fields = ["exact": .string(exact), "prefix": .string(prefix), "suffix": .string(suffix)]
    }
}

public struct NoteShown: Equatable, Sendable {
    public let words: ClosedRange<Int>
    public let exact: String

    public init(words: ClosedRange<Int>, exact: String) {
        self.words = words
        self.exact = exact
    }
}

public struct NoteAnchor: Equatable, Sendable {
    public internal(set) var fields: [String: NoteJSON]
    public var unit: String? { fields["unit"]?.string }
    public var section: String? { fields["section"]?.string }
    public var on: String? { fields["on"]?.string }
    public var language: String? { fields["lang"]?.string }
    public var level: Int { fields["level"]?.integer ?? 4 }
    public var tokens: ClosedRange<Int>? { fields["tokens"]?.indices }
    public var sentences: [Int]? { fields["sents"]?.integers }
    public var quote: NoteQuote { NoteQuote(fields: fields["quote"]?.object ?? [:]) }
    public var equation: String? { fields["eq"]?.string }
    public var lost: NoteAnchor? { fields["lost"]?.object.map(NoteAnchor.init(fields:)) }
    public var shown: NoteShown? {
        guard let shown = fields["shown"]?.object, let words = shown["words"]?.indices,
              let exact = shown["exact"]?.string else { return nil }
        return NoteShown(words: words, exact: exact)
    }

    public init(fields: [String: NoteJSON]) { self.fields = fields }

    public init(
        unit: String? = nil, section: String? = nil, on: String? = nil, language: String, level: Int = 4,
        tokens: ClosedRange<Int>? = nil, sentences: [Int]? = nil, quote: NoteQuote = .init(exact: ""),
        shown: NoteShown? = nil, equation: String? = nil
    ) {
        fields = [
            "unit": unit.map(NoteJSON.string) ?? .null,
            "section": section.map(NoteJSON.string) ?? .null,
            "lang": .string(language), "level": .int(level), "tokens": .indices(tokens),
            "sents": sentences.map { .array($0.map(NoteJSON.int)) } ?? .null,
            "quote": .object(quote.fields),
        ]
        fields["on"] = on.map(NoteJSON.string)
        fields["eq"] = equation.map(NoteJSON.string)
        if let shown { fields["shown"] = .object(["words": .indices(shown.words), "exact": .string(shown.exact)]) }
    }

    public static func paper(language: String, level: Int = 4) -> Self {
        Self(on: "paper", language: language, level: level)
    }
}

public struct AskTurn: Equatable, Sendable {
    public enum Status: Equatable, Sendable { case answered, pending, failed(String), unanswered }

    public internal(set) var fields: [String: NoteJSON]
    public var question: String { fields["q"]?.string ?? "" }
    public var answer: String { fields["a"]?.string ?? "" }
    public var takeaway: String? { fields["takeaway"]?.string }
    public var citations: [String] { fields["cites"]?.array?.compactMap(\.string) ?? [] }
    public var suggestedQuestions: [String] { fields["next"]?.array?.compactMap(\.string) ?? [] }
    public var model: String? { fields["model"]?.string }
    public var language: String? { fields["lang"]?.string }
    public var date: String? { fields["at"]?.string }
    public var usedTools: Bool { fields["tools"] == .bool(true) }

    public var status: Status {
        if fields["pending"] == .bool(true) { return .pending }
        if let error = fields["error"]?.string, !error.isEmpty { return .failed(error) }
        return answer.isEmpty ? .unanswered : .answered
    }

    public init(fields: [String: NoteJSON]) { self.fields = fields }

    public init(question: String, language: String) {
        fields = ["q": .string(question), "a": .string(""), "lang": .string(language), "pending": .bool(true)]
    }
}

public struct Annotation: Identifiable, Codable, Equatable, Sendable {
    public enum Kind: String, Sendable { case highlight, note, ask }

    public internal(set) var fields: [String: NoteJSON]
    public var id: String { fields["id"]?.string ?? "" }
    public var kind: Kind {
        if fields["kind"]?.string == "ask" { return .ask }
        return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .highlight : .note
    }
    public var created: String? { fields["created"]?.string }
    public var updated: String? { fields["updated"]?.string }
    public var shade: Int {
        get { fields["shade"]?.integer ?? 2 }
        set { fields["shade"] = newValue == 2 ? nil : .int(newValue) }
    }
    public var text: String {
        get { fields["text"]?.string ?? "" }
        set { fields["text"] = .string(newValue) }
    }
    public var anchor: NoteAnchor {
        get { NoteAnchor(fields: fields["anchor"]?.object ?? [:]) }
        set { fields["anchor"] = .object(newValue.fields) }
    }
    public var turns: [AskTurn] {
        get {
            if let thread = fields["thread"]?.array, !thread.isEmpty {
                return thread.compactMap(\.object).map(AskTurn.init(fields:))
            }
            return fields["ask"]?.object.map { [AskTurn(fields: $0)] } ?? []
        }
        set {
            fields["thread"] = .array(newValue.map { .object($0.fields) })
            fields["ask"] = nil
            if !newValue.isEmpty { fields["kind"] = .string("ask") }
        }
    }

    public init(fields: [String: NoteJSON]) throws {
        guard let id = fields["id"]?.string, id.hasPrefix("n-"), id.count > 2,
              fields["anchor"]?.object != nil else { throw NotesError.invalidNote }
        self.fields = fields
    }

    public init(kind: Kind, anchor: NoteAnchor, text: String = "", turns: [AskTurn] = []) {
        fields = [
            "id": .string("n-" + UUID().uuidString.lowercased()), "kind": .string(kind.rawValue),
            "anchor": .object(anchor.fields), "text": .string(text),
            "thread": .array(turns.map { .object($0.fields) }),
        ]
    }

    public init(from decoder: Decoder) throws {
        try self.init(fields: decoder.singleValueContainer().decode([String: NoteJSON].self))
    }

    public func encode(to encoder: Encoder) throws {
        var value = encoder.singleValueContainer()
        try value.encode(fields)
    }

    mutating func relabelLegacyEnglish(as sourceLanguage: String) {
        if anchor.language == "en" { anchor.fields["lang"] = .string(sourceLanguage) }
        mutateTurns { turn in
            if turn.language == "en" { turn.fields["lang"] = .string(sourceLanguage) }
        }
    }

    mutating func mutateTurns(_ edit: (inout AskTurn) -> Void) {
        if let thread = fields["thread"]?.array, !thread.isEmpty {
            fields["thread"] = .array(thread.map { value in
                guard let fields = value.object else { return value }
                var turn = AskTurn(fields: fields)
                edit(&turn)
                return .object(turn.fields)
            })
        } else if let ask = fields["ask"]?.object {
            var turn = AskTurn(fields: ask)
            edit(&turn)
            fields["ask"] = .object(turn.fields)
        }
    }
}

public struct NotesDocument: Equatable, Sendable {
    public static let format = "textfold/notes"
    public static let version = 1
    public internal(set) var fields: [String: NoteJSON]
    public internal(set) var notes: [Annotation]
    public var paper: NotePaper { NotePaper(fields: fields["paper"]?.object ?? [:]) }

    public init(paper: NotePaper) {
        fields = [
            "format": .string(Self.format), "version": .int(Self.version),
            "paper": .object(paper.fields),
        ]
        notes = []
    }

    public init(json data: Data, fallbackPaper: NotePaper? = nil) throws {
        var fields = try JSONDecoder().decode([String: NoteJSON].self, from: data)
        let formats = [Self.format, "paperfold/notes", "dynamic-reader/notes"]
        guard let format = fields["format"]?.string, formats.contains(format) else { throw NotesError.unsupportedFormat }
        guard fields["version"]?.integer == Self.version else { throw NotesError.unsupportedVersion }
        if fields["paper"] == nil, let fallbackPaper { fields["paper"] = .object(fallbackPaper.fields) }
        guard let id = fields["paper"]?.object?["id"]?.string, !id.isEmpty else { throw NotesError.missingPaper }
        guard let values = fields.removeValue(forKey: "notes")?.array else { throw NotesError.invalidNote }
        notes = try Self.checked(values.map {
            guard let object = $0.object else { throw NotesError.invalidNote }
            return try Annotation(fields: object)
        })
        fields["format"] = .string(Self.format)
        self.fields = fields
    }

    public func json() throws -> Data {
        var object = fields
        object["notes"] = .array(notes.map { .object($0.fields) })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(object)
    }

    /// Settle pre-0.10.33 English labels before adding the first English translation.
    public mutating func relabelLegacyEnglish(sourceLanguage: String, availableLanguages: Set<String>) {
        guard sourceLanguage != "en", !availableLanguages.contains("en") else { return }
        for index in notes.indices { notes[index].relabelLegacyEnglish(as: sourceLanguage) }
    }

    static func checked(_ notes: [Annotation]) throws -> [Annotation] {
        guard Set(notes.map(\.id)).count == notes.count else { throw NotesError.duplicateNote }
        return notes
    }
}
