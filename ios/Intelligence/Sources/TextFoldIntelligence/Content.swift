import Foundation

public struct EvidenceSentence: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let text: String
    public let protectedText: [String]

    public init(id: String, text: String, protectedText: [String] = []) {
        self.id = id
        self.text = text
        self.protectedText = protectedText
    }
}

public struct SourceUnit: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let full: String
    public let sentences: [EvidenceSentence]

    public let documentTitle: String?
    public let sectionTitle: String?

    public init(id: String, full: String, sentences: [EvidenceSentence],
                documentTitle: String? = nil, sectionTitle: String? = nil) {
        self.documentTitle = documentTitle
        self.sectionTitle = sectionTitle
        self.id = id
        self.full = full
        self.sentences = sentences
    }
}

public struct SourceCitation: Codable, Equatable, Sendable, Identifiable {
    public struct ID: Codable, Hashable, Sendable {
        public let unitID: String
        public let sentenceID: String
    }

    public let id: ID
    public let quote: String

    public init(unitID: String, sentenceID: String, quote: String) {
        self.id = ID(unitID: unitID, sentenceID: sentenceID)
        self.quote = quote
    }
}

public enum FoldProvenance: Codable, Equatable, Sendable {
    case firstSentence
    case model(String)
}

public struct FoldResult: Codable, Equatable, Sendable, Identifiable {
    public var id: String { unitID }
    public let unitID: String
    public let topic: String
    public let takeaway: String
    public let reason: String?
    public var key: String { [takeaway, reason].compactMap { $0 }.joined(separator: " ") }
    public var brief: String { citations.map(\.quote).joined(separator: " ") }
    public let full: String
    public let citations: [SourceCitation]
    public let provenance: FoldProvenance
}

public struct TranslatedSentence: Codable, Equatable, Sendable, Identifiable {
    public var id: String { source.id.sentenceID }
    public let source: SourceCitation
    public let text: String
}

public struct TranslatedFold: Codable, Equatable, Sendable {
    public let topic: String
    public let takeaway: String
    public let reason: String
    public let citations: [SourceCitation]
    public var key: String { reason.isEmpty ? takeaway : takeaway + " " + reason }
}

public struct TranslationResult: Codable, Equatable, Sendable, Identifiable {
    public var id: String { unitID }
    public let unitID: String
    public let language: String
    public let sentences: [TranslatedSentence]
    public let fold: TranslatedFold?
    public var brief: String? {
        guard let fold else { return nil }
        let evidence = Set(fold.citations.map(\.id))
        return sentences.filter { evidence.contains($0.source.id) }.map(\.text).joined(separator: " ")
    }
    public let model: String
}

public struct AskTurn: Codable, Equatable, Sendable {
    public let question: String
    public let answer: String

    public init(question: String, answer: String) {
        self.question = question
        self.answer = answer
    }
}

public struct AskAnswer: Codable, Equatable, Sendable {
    public let turn: AskTurn
    public let answered: Bool
    public let citations: [SourceCitation]
    public let model: String
}

public enum IntelligenceError: LocalizedError, Equatable, Sendable {
    case invalidSource(String)
    case invalidQuestion
    case noEvidence
    case invalidLanguage
    case invalidResponse
    case invalidEndpoint
    case missingModelName
    case invalidKey
    case keychain(Int32)
    case modelDisabled
    case modelUnavailable(String)
    case contextTooLarge
    case modelFailed
    case connectionFailed
    case invalidHTTPResponse
    case providerHTTP(Int)
    case alreadyRunning
    case storageFailed

    public var errorDescription: String? {
        switch self {
        case .invalidSource(let id):
            "Check the source text and sentence IDs for unit \(id)."
        case .invalidQuestion:
            "Enter a question about the selected text."
        case .noEvidence:
            "Select a source passage before asking a question."
        case .invalidLanguage:
            "Enter a language tag such as es or zh-Hant."
        case .invalidResponse:
            "The model returned incomplete or invalid evidence. Try again."
        case .invalidEndpoint:
            "Enter the HTTPS chat completions URL without a query, fragment, or credentials."
        case .missingModelName:
            "Enter the provider’s model name."
        case .invalidKey:
            "Enter an API key without spaces or line breaks."
        case .keychain:
            "Unlock your device and try saving or reading the provider key again."
        case .modelDisabled:
            "Choose a model in AI settings to use this action."
        case .modelUnavailable(let reason):
            reason
        case .contextTooLarge:
            "The selected text is too long for this model. Select a shorter passage or choose another model."
        case .modelFailed:
            "The on-device model could not complete this request. Try again or choose another model."
        case .connectionFailed:
            "Could not reach the provider. Check its HTTPS endpoint and your network, then retry."
        case .invalidHTTPResponse:
            "The provider returned an unreadable response. Check the chat completions URL and try again."
        case .providerHTTP(401), .providerHTTP(403):
            "The provider rejected access. Check the API key and model access in AI settings."
        case .providerHTTP(429):
            "The provider is rate limiting requests. Wait and retry to resume."
        case .providerHTTP(let status):
            "The provider returned HTTP \(status). Check its settings and try again."
        case .alreadyRunning:
            "An AI action is running. Cancel it or wait for it to finish."
        case .storageFailed:
            "Could not access saved AI results. Check available storage and retry."
        }
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }

    func occurrences(of text: String) -> [Range<String.Index>] {
        guard !text.isEmpty else { return [] }
        var matches: [Range<String.Index>] = []
        var start = startIndex
        while let match = range(of: text, options: .literal, range: start..<endIndex) {
            matches.append(match)
            start = match.upperBound
        }
        return matches
    }
}

extension SourceUnit {
    func validate() throws {
        guard !id.trimmed.isEmpty, !sentences.isEmpty else {
            throw IntelligenceError.invalidSource(id)
        }
        var ids: Set<String> = []
        var start = full.startIndex
        for sentence in sentences {
            guard !sentence.id.trimmed.isEmpty, ids.insert(sentence.id).inserted,
                  !sentence.text.trimmed.isEmpty,
                  let match = full.range(of: sentence.text, options: .literal, range: start..<full.endIndex),
                  sentence.protectedText.allSatisfy({ !sentence.text.occurrences(of: $0).isEmpty })
            else { throw IntelligenceError.invalidSource(id) }
            start = match.upperBound
        }
    }

    var citations: [SourceCitation] {
        sentences.map { SourceCitation(unitID: id, sentenceID: $0.id, quote: $0.text) }
    }

    var firstSentenceFold: FoldResult {
        let sentence = sentences[0]
        let first = sentence.text
        let words = first.split(maxSplits: 6, whereSeparator: \.isWhitespace)
        let start = words[0].startIndex
        var end = if words.count > 1 {
            words[min(5, words.count - 1)].endIndex
        } else {
            first.index(start, offsetBy: 24, limitedBy: words[0].endIndex) ?? words[0].endIndex
        }
        let protected = sentence.protectedText.flatMap { first.occurrences(of: $0) }
            .sorted { $0.lowerBound < $1.lowerBound }
        for range in protected where range.lowerBound < end && end < range.upperBound {
            end = range.upperBound
        }
        return FoldResult(
            unitID: id, topic: String(first[start..<end]), takeaway: first, reason: nil, full: full,
            citations: [citations[0]], provenance: .firstSentence
        )
    }
}
