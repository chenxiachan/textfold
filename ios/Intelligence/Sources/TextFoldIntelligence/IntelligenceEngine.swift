import Foundation
import NaturalLanguage

public actor IntelligenceEngine {
    private let store: ResultStore
    private let provider: (any ModelProvider)?
    private var running = false

    public init(resultsDirectory: URL, provider: (any ModelProvider)? = nil) {
        self.store = ResultStore(directory: resultsDirectory)
        self.provider = provider
    }

    public func fold(
        documentID: String, units: [SourceUnit],
        onResult: @Sendable (FoldResult) async -> Void = { _ in }
    ) async throws -> [FoldResult] {
        try begin(units)
        defer { running = false }

        var results: [FoldResult] = []
        for unit in units {
            try Task.checkCancellation()
            let result = try await fold(documentID: documentID, unit: unit)
            results.append(result)
            await onResult(result)
        }
        try Task.checkCancellation()
        return results
    }

    public func translate(
        documentID: String, units: [SourceUnit], language: String, folds: [String: FoldResult] = [:],
        onResult: @Sendable (TranslationResult) async -> Void = { _ in }
    ) async throws -> [TranslationResult] {
        let language = try languageTag(language)
        let prepared = try units.map { unit in
            let input = try TranslationInput(unit: unit, language: language, fold: folds[unit.id])
            return (unit, input)
        }
        try begin(units)
        defer { running = false }
        guard let provider else { throw IntelligenceError.modelDisabled }

        var results: [TranslationResult] = []
        for (unit, input) in prepared {
            try Task.checkCancellation()
            let key = try store.makeKey(
                documentID: documentID, providerID: provider.id, operation: .translate, input: input
            )
            let result: TranslationResult
            if let saved = try store.read(TranslationResult.self, key: key) {
                result = saved
            } else {
                let reply = try await generate(TranslationReply.self, .translate, input.prompt, with: provider)
                result = try reply.validated(unit: unit, input: input, model: provider.name)
                try store.write(result, key: key)
            }
            results.append(result)
            await onResult(result)
        }
        try Task.checkCancellation()
        return results
    }

    public func ask(
        documentID: String, units: [SourceUnit], question: String, history: [AskTurn] = []
    ) async throws -> AskAnswer {
        let question = question.trimmed
        guard !question.isEmpty else { throw IntelligenceError.invalidQuestion }
        guard !units.isEmpty else { throw IntelligenceError.noEvidence }
        try begin(units)
        defer { running = false }
        guard let provider else { throw IntelligenceError.modelDisabled }
        try Task.checkCancellation()

        let sources = units.flatMap(\.sentences)
        let citations = units.flatMap(\.citations)
        let input = AskInput(question: question, history: history, sentences: numbered(sources))
        let key = try store.makeKey(
            documentID: documentID, providerID: provider.id, operation: .ask,
            input: AskCacheInput(input: input, citations: citations)
        )
        if let saved = try store.read(AskAnswer.self, key: key) { return saved }
        let reply = try await generate(AskReply.self, .ask, input, with: provider)
        let answer = reply.answer.trimmed
        guard !answer.isEmpty, reply.answered == !reply.evidence.isEmpty else {
            throw IntelligenceError.invalidResponse
        }
        let result = AskAnswer(
            turn: AskTurn(question: question, answer: answer), answered: reply.answered,
            citations: try resolve(reply.evidence, citations), model: provider.name
        )
        try store.write(result, key: key)
        return result
    }

    public func savedFolds(documentID: String, units: [SourceUnit]) throws -> [FoldResult] {
        try validate(units)
        guard let provider else { return [] }
        return try units.compactMap { unit in
            let request = try foldRequest(unit, policy: FoldPolicy(unit: unit))
            let key = try foldKey(documentID: documentID, provider: provider, unit: unit, request: request)
            return try store.read(FoldResult.self, key: key)
        }
    }

    public func savedTranslations(
        documentID: String, units: [SourceUnit], language: String, folds: [String: FoldResult] = [:]
    ) throws -> [TranslationResult] {
        try validate(units)
        let language = try languageTag(language)
        guard let provider else { return [] }
        return try units.compactMap { unit in
            let input = try TranslationInput(unit: unit, language: language, fold: folds[unit.id])
            let key = try store.makeKey(
                documentID: documentID, providerID: provider.id, operation: .translate, input: input
            )
            return try store.read(TranslationResult.self, key: key)
        }
    }

    private func begin(_ units: [SourceUnit]) throws {
        guard !running else { throw IntelligenceError.alreadyRunning }
        try validate(units)
        running = true
    }

    private func fold(documentID: String, unit: SourceUnit) async throws -> FoldResult {
        guard let provider else { return unit.firstSentenceFold }
        let policy = FoldPolicy(unit: unit)
        let request = try foldRequest(unit, policy: policy)
        let key = try foldKey(documentID: documentID, provider: provider, unit: unit, request: request)
        if let saved = try store.read(FoldResult.self, key: key) { return saved }

        let reply: FoldReply
        do {
            reply = try await generate(FoldReply.self, request, with: provider)
        } catch IntelligenceError.modelUnavailable {
            try Task.checkCancellation()
            return unit.firstSentenceFold
        }
        let topic = reply.topic.trimmed
        let takeaway = reply.takeaway.trimmed
        let reason = reply.reason.trimmed
        guard (1...(unit.sentences.count >= 7 ? 3 : 2)).contains(reply.evidence.count) else {
            throw IntelligenceError.invalidResponse
        }
        let citations = try resolve(reply.evidence.sorted(), unit.citations)
        let result: FoldResult
        if topic.isEmpty, takeaway.isEmpty, reason.isEmpty {
            result = unit.firstSentenceFold
        } else {
            guard !topic.isEmpty, !topic.contains(where: \.isNewline),
                  takeaway.range(of: topic, options: .literal) != nil,
                  policy.length(topic) <= policy.topicLimit,
                  policy.length(takeaway) <= policy.takeawayLimit, isSingleSentence(takeaway),
                  reason.isEmpty || (policy.length(reason) <= policy.reasonLimit && isSingleSentence(reason)) else {
                throw IntelligenceError.invalidResponse
            }
            result = FoldResult(
                unitID: unit.id, topic: topic, takeaway: takeaway, reason: reason.isEmpty ? nil : reason,
                full: unit.full, citations: citations, provenance: .model(provider.name)
            )
        }
        try store.write(result, key: key)
        return result
    }

    private func foldRequest(_ unit: SourceUnit, policy: FoldPolicy) throws -> ModelRequest {
        let input = FoldInput(documentTitle: unit.documentTitle, sectionTitle: unit.sectionTitle, sentences: numbered(unit.sentences))
        let json = String(decoding: try JSONEncoder().encode(input), as: UTF8.self)
        return ModelRequest(operation: .fold, inputJSON: json, foldRules: policy.instructions)
    }

    private func foldKey(
        documentID: String, provider: any ModelProvider, unit: SourceUnit, request: ModelRequest
    ) throws -> String {
        try store.makeKey(
            documentID: documentID, providerID: provider.id, operation: .fold,
            input: FoldCacheInput(unit: unit, prompt: request.responseInstructions)
        )
    }

    private func generate<Reply: Decodable, Input: Encodable>(
        _ type: Reply.Type, _ operation: ModelRequest.Operation, _ input: Input, with provider: any ModelProvider
    ) async throws -> Reply {
        try Task.checkCancellation()
        let json = String(decoding: try JSONEncoder().encode(input), as: UTF8.self)
        return try await generate(type, ModelRequest(operation: operation, inputJSON: json), with: provider)
    }

    private func generate<Reply: Decodable>(
        _ type: Reply.Type, _ request: ModelRequest, with provider: any ModelProvider
    ) async throws -> Reply {
        try Task.checkCancellation()
        let data = try await provider.generate(request)
        try Task.checkCancellation()
        guard let reply = try? JSONDecoder().decode(type, from: data) else {
            throw IntelligenceError.invalidResponse
        }
        return reply
    }
}

private func validate(_ units: [SourceUnit]) throws {
    var seen: Set<String> = []
    for unit in units {
        guard seen.insert(unit.id).inserted else { throw IntelligenceError.invalidSource(unit.id) }
        try unit.validate()
    }
}

private func languageTag(_ raw: String) throws -> String {
    let tag = raw.trimmed
    let parts = tag.split(separator: "-", omittingEmptySubsequences: false)
    guard tag.utf8.count <= 63, let language = parts.first, (2...8).contains(language.utf8.count),
          language.utf8.allSatisfy(isASCIILetter), parts.dropFirst().allSatisfy({
              (1...8).contains($0.utf8.count) && $0.utf8.allSatisfy { isASCIILetter($0) || (48...57).contains($0) }
          }) else { throw IntelligenceError.invalidLanguage }
    return tag.lowercased()
}

private func isASCIILetter(_ byte: UInt8) -> Bool {
    (65...90).contains(byte) || (97...122).contains(byte)
}

private func writtenLines(topic: String, takeaway: String, reason: String, sourceHasReason: Bool) throws -> WrittenLines {
    let topic = topic.trimmed
    let takeaway = takeaway.trimmed
    let reason = reason.trimmed
    guard !topic.isEmpty, !takeaway.isEmpty,
          let phrase = takeaway.range(of: topic, options: [.literal, .caseInsensitive]),
          !topic.contains(where: \.isNewline), isSingleSentence(takeaway), sourceHasReason ? isSingleSentence(reason) : reason.isEmpty else {
        throw IntelligenceError.invalidResponse
    }
    return WrittenLines(topic: String(takeaway[phrase]), takeaway: takeaway, reason: reason)
}

private func isSingleSentence(_ text: String) -> Bool {
    let tokenizer = NLTokenizer(unit: .sentence)
    tokenizer.string = text
    return !text.contains(where: \.isNewline) && tokenizer.tokens(for: text.startIndex..<text.endIndex).count == 1
}

private func resolve(_ choices: [Int], _ citations: [SourceCitation]) throws -> [SourceCitation] {
    guard Set(choices).count == choices.count else { throw IntelligenceError.invalidResponse }
    return try choices.map { number in
        guard number > 0, number <= citations.count else { throw IntelligenceError.invalidResponse }
        return citations[number - 1]
    }
}

private struct NumberedSentence: Encodable {
    let number: Int
    let text: String
    let protected: [String]
}

private func numbered(_ sentences: [EvidenceSentence]) -> [NumberedSentence] {
    sentences.enumerated().map { offset, sentence in
        NumberedSentence(number: offset + 1, text: sentence.text, protected: sentence.protectedText)
    }
}

private struct FoldInput: Encodable {
    let documentTitle: String?
    let sectionTitle: String?
    let sentences: [NumberedSentence]
}

private struct FoldCacheInput: Encodable {
    let unit: SourceUnit
    let prompt: String
}

private struct AskInput: Encodable {
    let question: String
    let history: [AskTurn]
    let sentences: [NumberedSentence]
}

private struct AskCacheInput: Encodable {
    let input: AskInput
    let citations: [SourceCitation]
}

private struct WrittenLines: Encodable {
    let topic: String
    let takeaway: String
    let reason: String
}

private struct TranslationInput: Encodable {
    let formatVersion = 2
    struct Prompt: Encodable {
        let language: String
        let languageName: String?
        let sentences: [NumberedSentence]
        let fold: WrittenLines?
    }

    let unit: SourceUnit
    let language: String
    let fold: FoldResult?

    init(unit: SourceUnit, language: String, fold: FoldResult?) throws {
        if let fold {
            guard fold.unitID == unit.id, fold.full.utf8.elementsEqual(unit.full.utf8),
                  fold.provenance != .firstSentence, !fold.citations.isEmpty,
                  fold.citations.allSatisfy(unit.citations.contains) else {
                throw IntelligenceError.invalidSource(unit.id)
            }
        }
        self.unit = unit
        self.language = language
        self.fold = fold
    }

    var prompt: Prompt {
        Prompt(
            language: language,
            languageName: Locale(identifier: "en").localizedString(forIdentifier: language),
            sentences: numbered(unit.sentences),
            fold: fold.map { fold in
                WrittenLines(topic: fold.topic, takeaway: fold.takeaway, reason: fold.reason ?? "")
            }
        )
    }
}

private extension TranslationReply {
    func validated(unit: SourceUnit, input: TranslationInput, model: String) throws -> TranslationResult {
        guard sentences.count == unit.sentences.count else { throw IntelligenceError.invalidResponse }
        let translated = try zip(unit.sentences, sentences).enumerated().map { index, pair in
            let (source, response) = pair
            let text = response.text.trimmed
            guard response.number == index + 1, !text.isEmpty else { throw IntelligenceError.invalidResponse }
            try preserve(source.protectedText, in: source.text, translation: text)
            return TranslatedSentence(
                source: SourceCitation(unitID: unit.id, sentenceID: source.id, quote: source.text), text: text
            )
        }
        let translatedFold: TranslatedFold?
        switch (input.fold, fold) {
        case (nil, nil):
            translatedFold = nil
        case (let source?, let reply?):
            let lines = try writtenLines(topic: reply.topic, takeaway: reply.takeaway, reason: reply.reason, sourceHasReason: source.reason != nil)
            let spans = unit.sentences.flatMap(\.protectedText)
            try preserve(spans, in: source.takeaway, translation: lines.takeaway)
            try preserve(spans, in: source.reason ?? "", translation: lines.reason)
            translatedFold = TranslatedFold(
                topic: lines.topic, takeaway: lines.takeaway, reason: lines.reason, citations: source.citations
            )
        default:
            throw IntelligenceError.invalidResponse
        }
        return TranslationResult(
            unitID: unit.id, language: input.language, sentences: translated, fold: translatedFold, model: model
        )
    }
}

private func preserve(_ spans: some Sequence<String>, in source: String, translation: String) throws {
    guard spans.allSatisfy({ source.occurrences(of: $0).count == translation.occurrences(of: $0).count }) else {
        throw IntelligenceError.invalidResponse
    }
}
