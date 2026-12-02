import Foundation
import Testing
@testable import TextFoldIntelligence

private let source = SourceUnit(
    id: "u1",
    full: "Twenty residents completed the survey.  Offline reading was their top request.",
    sentences: [
        .init(id: "setup", text: "Twenty residents completed the survey."),
        .init(id: "finding", text: "Offline reading was their top request."),
    ]
)

private let other = SourceUnit(
    id: "u2",
    full: "Offline reading worked in all 24 tests.",
    sentences: [.init(id: "result", text: "Offline reading worked in all 24 tests.")]
)

private let foldReply = """
{"topic":"Offline reading","takeaway":"Offline reading led the survey.","reason":"Twenty residents answered it.","evidence":[2,1]}
"""

private let otherReply = """
{"topic":"Offline reading","takeaway":"Offline reading worked.","reason":"It worked in all 24 tests.","evidence":[1]}
"""

@Test func foldUsesOriginalTextAndStableCitations() async throws {
    let directory = try TestDirectory()
    let provider = StubProvider([.json(foldReply)])
    let engine = IntelligenceEngine(resultsDirectory: directory.url, provider: provider)
    let results = try await engine.fold(documentID: "survey", units: [source])
    let fold = try #require(results.first)

    #expect(fold.topic == "Offline reading")
    #expect(fold.key == "Offline reading led the survey. Twenty residents answered it.")
    #expect(fold.full.utf8.elementsEqual(source.full.utf8))
    #expect(fold.brief == source.sentences.map(\.text).joined(separator: " "))
    #expect(fold.citations.map(\.id.sentenceID) == ["setup", "finding"])
    #expect(fold.provenance == .model("Fixture"))
    let request = try #require(await provider.requests.first)
    #expect(request.instructions.contains("14 words"))
    #expect(request.instructions.contains("22 words"))
    #expect(request.instructions.contains("3 words"))
    #expect(request.instructions.contains("conclusion first"))
    #expect(try await engine.savedFolds(documentID: "survey", units: [source]) == results)
}

@Test(arguments: [
    "跨境支付系统通过银行清算网络向境外收款人划拨资金。",
    "越境決済網は銀行間の清算を通じて受取人に送金する。",
])
func foldUsesCJKRulesForUnspacedText(takeaway: String) async throws {
    let directory = try TestDirectory()
    let topic = String(takeaway.prefix(6))
    let unit = SourceUnit(id: "cjk", full: takeaway, sentences: [.init(id: "s0", text: takeaway)])
    let json = try JSONSerialization.data(withJSONObject: [
        "topic": topic, "takeaway": takeaway, "reason": "", "evidence": [1],
    ])
    let provider = StubProvider([.json(String(decoding: json, as: UTF8.self))])
    let engine = IntelligenceEngine(resultsDirectory: directory.url, provider: provider)

    let result = try #require(try await engine.fold(documentID: "cjk", units: [unit]).first)
    let request = try #require(await provider.requests.first)
    #expect(request.instructions.contains("40 characters"))
    #expect(request.instructions.contains("60 characters"))
    #expect(request.instructions.contains("8 characters"))
    #expect(request.instructions.contains("Never introduce a fact"))
    #expect(request.instructions.contains("punctuation of the source language"))
    #expect(result.topic == topic)
    #expect(result.takeaway == takeaway)
    #expect(result.reason == nil)
    #expect(result.citations.map(\.quote) == [takeaway])
}

@Test func aShortPassageCanStayVerbatimWithoutAnotherRequest() async throws {
    let directory = try TestDirectory()
    let provider = StubProvider([.json(#"{"topic":"","takeaway":"","reason":"","evidence":[1]}"#)])
    let engine = IntelligenceEngine(resultsDirectory: directory.url, provider: provider)
    let results = try await engine.fold(documentID: "survey", units: [other])

    #expect(results.first?.takeaway == other.full)
    #expect(results.first?.reason == nil)
    #expect(try await engine.fold(documentID: "survey", units: [other]) == results)
    #expect(await provider.requests.count == 1)
}

@Test func oldFoldRecordsMissTheCurrentPromptCache() async throws {
    let directory = try TestDirectory()
    let store = ResultStore(directory: directory.url)
    let oldKey = try store.makeKey(documentID: "survey", providerID: "fixture", operation: .fold, input: source)
    try store.write(source.firstSentenceFold, key: oldKey)
    let provider = StubProvider([.json(foldReply)])
    let engine = IntelligenceEngine(resultsDirectory: directory.url, provider: provider)

    #expect(try await engine.savedFolds(documentID: "survey", units: [source]).isEmpty)
    let current = try await engine.fold(documentID: "survey", units: [source])
    #expect(current.first?.provenance == .model("Fixture"))
    #expect(try await engine.savedFolds(documentID: "survey", units: [source]) == current)
    #expect(await provider.requests.count == 1)
}

@Test(arguments: [6, 7])
func thirdEvidenceSentenceRequiresSevenSourceSentences(count: Int) async throws {
    let directory = try TestDirectory()
    let sentences = (1...count).map { EvidenceSentence(id: "s\($0)", text: "Offline reading passed trial \($0).") }
    let unit = SourceUnit(id: "test", full: sentences.map(\.text).joined(separator: " "), sentences: sentences)
    let provider = StubProvider([.json(#"{"topic":"Offline reading","takeaway":"Offline reading passed every trial.","reason":"","evidence":[3,1,2]}"#)])
    let engine = IntelligenceEngine(resultsDirectory: directory.url, provider: provider)

    if count == 7 {
        let result = try #require(try await engine.fold(documentID: "trials", units: [unit]).first)
        #expect(result.citations.map(\.id.sentenceID) == ["s1", "s2", "s3"])
    } else {
        await #expect(throws: IntelligenceError.invalidResponse) {
            try await engine.fold(documentID: "trials", units: [unit])
        }
    }
}

@Test(arguments: [
    #"{"topic":"offline reading","takeaway":"Offline reading led the survey.","reason":"","evidence":[2]}"#,
    #"{"topic":"Offline reading led the","takeaway":"Offline reading led the survey.","reason":"","evidence":[2]}"#,
    #"{"topic":"Offline reading","takeaway":"Offline reading was the most requested feature across all of the responses from the twenty residents.","reason":"","evidence":[2]}"#,
    #"{"topic":"Public transit","takeaway":"Offline reading led the survey.","reason":"Twenty replied.","evidence":[2]}"#,
    #"{"topic":"Offline reading","takeaway":"Offline reading led the survey.","reason":"Twenty replied.","evidence":[3]}"#,
    #"{"topic":"Offline reading","takeaway":"Offline reading led the survey.","reason":"Twenty replied.","evidence":[2,2]}"#,
    #"{"topic":"Offline reading","takeaway":"Offline reading led the survey. It was optional.","reason":"Twenty replied.","evidence":[2]}"#,
    #"{"topic":"Offline reading","takeaway":"Offline reading led the survey.","reason":"Twenty replied.","evidence":[]"#,
])
func rejectsInvalidFoldWithoutSaving(reply: String) async throws {
    let directory = try TestDirectory()
    let engine = IntelligenceEngine(resultsDirectory: directory.url, provider: StubProvider([.json(reply)]))

    await #expect(throws: IntelligenceError.invalidResponse) {
        try await engine.fold(documentID: "survey", units: [source])
    }
    #expect(try await engine.savedFolds(documentID: "survey", units: [source]).isEmpty)
}

@Test func refusesSourceWithInventedQuoteOrDuplicateUnits() async throws {
    let directory = try TestDirectory()
    let provider = StubProvider([])
    let engine = IntelligenceEngine(resultsDirectory: directory.url, provider: provider)
    let incorrect = SourceUnit(
        id: source.id, full: source.full, sentences: [.init(id: "false", text: "The survey failed.")]
    )

    await #expect(throws: IntelligenceError.invalidSource(source.id)) {
        try await engine.fold(documentID: "survey", units: [incorrect])
    }
    await #expect(throws: IntelligenceError.invalidSource(source.id)) {
        try await engine.fold(documentID: "survey", units: [source, source])
    }
    #expect(await provider.requests.isEmpty)
}

@Test func fallbackIsVerbatimAndDoesNotReplaceModelResult() async throws {
    let directory = try TestDirectory()
    let disabled = IntelligenceEngine(resultsDirectory: directory.url)
    let results = try await disabled.fold(documentID: "survey", units: [source])
    let fallback = try #require(results.first)

    #expect(fallback.provenance == .firstSentence)
    #expect(fallback.takeaway == source.sentences[0].text)
    #expect(fallback.brief == fallback.takeaway)
    #expect(fallback.full == source.full)
    let formula = "This unit reports the formula $a = F/m$ exactly."
    let math = SourceUnit(
        id: "math", full: formula,
        sentences: [.init(id: "formula", text: formula, protectedText: ["$a = F/m$"])]
    )
    let mathFolds = try await disabled.fold(documentID: "survey", units: [math])
    #expect(mathFolds.first?.topic == "This unit reports the formula $a = F/m$")
    await #expect(throws: IntelligenceError.modelDisabled) {
        try await disabled.translate(documentID: "survey", units: [source], language: "es")
    }

    let provider = StubProvider([
        .failure(.modelUnavailable("Fixture model unavailable.")), .json(foldReply),
    ])
    let engine = IntelligenceEngine(resultsDirectory: directory.url, provider: provider)
    #expect(try await engine.fold(documentID: "survey", units: [source]) == results)
    #expect(try await engine.savedFolds(documentID: "survey", units: [source]).isEmpty)
    let generated = try await engine.fold(documentID: "survey", units: [source])
    #expect(generated.first?.provenance == .model("Fixture"))
}

@Test func cancelsInFlightModelAndResumesWithOnlyMissingUnits() async throws {
    let directory = try TestDirectory()
    let provider = PausedProvider()
    let engine = IntelligenceEngine(resultsDirectory: directory.url, provider: provider)

    let job = Task {
        try await engine.fold(documentID: "survey", units: [source, other])
    }
    await provider.waitForSecondRequest()
    await #expect(throws: IntelligenceError.alreadyRunning) {
        try await engine.fold(documentID: "survey", units: [other])
    }
    job.cancel()
    await provider.finishSecondRequest()

    await #expect(throws: CancellationError.self) { try await job.value }

    let resumed = StubProvider([.json(otherReply)])
    let reopened = IntelligenceEngine(resultsDirectory: directory.url, provider: resumed)
    #expect(try await reopened.savedFolds(documentID: "survey", units: [source, other]).map(\.id) == ["u1"])
    let completed = try await reopened.fold(documentID: "survey", units: [source, other])
    #expect(completed.map(\.id) == ["u1", "u2"])
    #expect(await resumed.requests.count == 1)
    #expect(await resumed.requests.first?.inputJSON.contains("24 tests") == true)
}

@Test func aChangedUnitOrProviderUsesADifferentRecord() async throws {
    let directory = try TestDirectory()
    let first = IntelligenceEngine(resultsDirectory: directory.url, provider: StubProvider([.json(foldReply)]))
    _ = try await first.fold(documentID: "survey", units: [source])
    let edited = SourceUnit(
        id: source.id, full: source.full + " Participants could choose more than one option.",
        sentences: source.sentences + [.init(id: "qualification", text: "Participants could choose more than one option.")]
    )
    #expect(try await first.savedFolds(documentID: "survey", units: [edited]).isEmpty)
    #expect(try await first.savedFolds(documentID: "different", units: [source]).isEmpty)
    let second = IntelligenceEngine(resultsDirectory: directory.url, provider: StubProvider([], id: "other"))
    #expect(try await second.savedFolds(documentID: "survey", units: [source]).isEmpty)
}

@Test func translationPreservesFormulaCitationAndFoldEvidenceAcrossResume() async throws {
    let directory = try TestDirectory()
    let equation = SourceUnit(
        id: "unit-math", full: "加速度は $a=F/m$ です。[1]",
        sentences: [.init(id: "formula", text: "加速度は $a=F/m$ です。[1]", protectedText: ["$a=F/m$", "[1]"])]
    )
    let equationFold = """
    {"topic":"加速度","takeaway":"加速度は $a=F/m$ です。","reason":"式 [1] が関係を示します。","evidence":[1]}
    """
    let translation = """
    {"sentences":[{"number":1,"text":"La aceleración es $a=F/m$. [1]"}],"fold":    {"topic":"aceleración","takeaway":"La aceleración es $a=F/m$.","reason":"La fórmula [1] indica la relación."}}
    """
    let otherTranslation = """
    {"sentences":[{"number":1,"text":"La lectura sin conexión funcionó en las 24 pruebas."}]}
    """
    let first = IntelligenceEngine(
        resultsDirectory: directory.url,
        provider: StubProvider([.json(equationFold), .json(translation), .failure(.providerHTTP(429))])
    )
    let folds = try await first.fold(documentID: "survey", units: [equation])
    let foldsByID = [equation.id: try #require(folds.first)]
    await #expect(throws: IntelligenceError.providerHTTP(429)) {
        try await first.translate(documentID: "survey", units: [equation, other], language: "es", folds: foldsByID)
    }

    let provider = StubProvider([.json(otherTranslation)])
    let reopened = IntelligenceEngine(resultsDirectory: directory.url, provider: provider)
    let saved = try await reopened.savedTranslations(
        documentID: "survey", units: [equation, other], language: "es", folds: foldsByID
    )
    #expect(saved.map(\.unitID) == [equation.id])
    let result = try #require(saved.first)
    #expect(result.brief == "La aceleración es $a=F/m$. [1]")
    #expect(result.fold?.citations == folds.first?.citations)
    #expect(result.sentences[0].source.id.sentenceID == "formula")
    #expect(result.sentences[0].source.quote == equation.full)
    let resumed = try await reopened.translate(
        documentID: "survey", units: [equation, other], language: "ES", folds: foldsByID
    )
    #expect(resumed.map(\.unitID) == [equation.id, other.id])
    #expect(await provider.requests.count == 1)
}

@Test(arguments: [
    #"{"sentences":[{"number":1,"text":"Uno."}]}"#,
    #"{"sentences":[{"number":2,"text":"Dos."},{"number":1,"text":"Uno $x$."}]}"#,
    #"{"sentences":[{"number":1,"text":"Uno."},{"number":2,"text":"Dos."}]}"#,
    #"{"sentences":[{"number":1,"text":"Uno $x$ y $x$."},{"number":2,"text":"Dos."}]}"#,
])
func rejectsMissingReorderedOrAlteredTranslation(reply: String) async throws {
    let directory = try TestDirectory()
    let unit = SourceUnit(
        id: "u3", full: "One $x$. Two.",
        sentences: [.init(id: "one", text: "One $x$.", protectedText: ["$x$"]), .init(id: "two", text: "Two.")]
    )
    let engine = IntelligenceEngine(resultsDirectory: directory.url, provider: StubProvider([.json(reply)]))
    await #expect(throws: IntelligenceError.invalidResponse) {
        try await engine.translate(documentID: "survey", units: [unit], language: "es")
    }
    #expect(try await engine.savedTranslations(documentID: "survey", units: [unit], language: "es").isEmpty)
}

@Test func askAttachesOriginalCitationsAcrossUnitsAndReplaysCompletedTurn() async throws {
    let directory = try TestDirectory()
    let provider = StubProvider([
        .json(#"{"answered":true,"answer":"Yes, in all 24 tests.","evidence":[3]}"#),
        .json(#"{"answered":false,"answer":"The source does not give the age.","evidence":[]}"#),
        .json(#"{"answered":true,"answer":"The age was 30.","evidence":[]}"#),
    ])
    let engine = IntelligenceEngine(resultsDirectory: directory.url, provider: provider)
    await #expect(throws: IntelligenceError.noEvidence) {
        try await engine.ask(documentID: "survey", units: [], question: "Did it work?")
    }
    let answer = try await engine.ask(documentID: "survey", units: [source, other], question: "Did it work?")
    #expect(answer.citations == [.init(unitID: other.id, sentenceID: "result", quote: other.full)])
    let history = [answer.turn]
    let followup = try await engine.ask(
        documentID: "survey", units: [source, other], question: "How old were they?", history: history
    )
    #expect(!followup.answered)
    #expect(followup.citations.isEmpty)
    #expect(await provider.requests.last?.inputJSON.contains("Did it work?") == true)
    await #expect(throws: IntelligenceError.invalidResponse) {
        try await engine.ask(documentID: "survey", units: [source, other], question: "Were they 30?", history: history)
    }

    let reopened = IntelligenceEngine(resultsDirectory: directory.url, provider: StubProvider([]))
    #expect(try await reopened.ask(documentID: "survey", units: [source, other], question: "Did it work?") == answer)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["TEXTFOLD_TEST_APPLE_MODEL"] == "1"))
func appleModelReadsTheFixture() async throws {
    let directory = try TestDirectory()
    let provider = AppleModelProvider()
    try #require(provider.unavailableReason == nil, "Apple Intelligence must be available for this opt-in test.")
    let engine = IntelligenceEngine(resultsDirectory: directory.url, provider: provider)
    let unit = SourceUnit(
        id: source.id, full: source.sentences[1].text, sentences: [source.sentences[1]]
    )
    let folds = try await engine.fold(documentID: "apple-test", units: [unit])
    let fold = try #require(folds.first)
    #expect(fold.provenance == .model(provider.name))
    #expect(fold.citations.map(\.quote) == [unit.full])
    #expect(fold.takeaway.lowercased().contains("offline"))

    let answer = try await engine.ask(documentID: "apple-test", units: [unit], question: "What was the top request?")
    #expect(answer.answered)
    #expect(answer.citations.map(\.quote) == [unit.full])
    #expect(answer.turn.answer.lowercased().contains("offline"))

    let translations = try await engine.translate(
        documentID: "apple-test", units: [unit], language: "es", folds: [unit.id: fold]
    )
    let translation = try #require(translations.first)
    #expect(translation.sentences.map(\.source.quote) == [unit.full])
    let translated = try #require(translation.brief).lowercased()
    #expect(translated.contains("lectura") || translated.contains("leer"), "Actual translation: \(translated)")
    #expect(
        ["sin conexión", "fuera de línea", "offline", "sin internet"].contains(where: translated.contains),
        "Actual translation: \(translated)"
    )
    #expect(translation.fold?.citations == fold.citations)

    let sourceOnly = try await engine.translate(documentID: "apple-test", units: [unit], language: "es")
    let sourceTranslation = try #require(sourceOnly.first)
    #expect(sourceTranslation.fold == nil)
    #expect(sourceTranslation.sentences.map(\.source.quote) == [unit.full])
    #expect(sourceTranslation.sentences.first?.text.lowercased().contains("lectura") == true)
}

private actor StubProvider: ModelProvider {
    enum Outcome: Sendable {
        case json(String)
        case failure(IntelligenceError)
    }

    let id: String
    let name = "Fixture"
    private var outcomes: [Outcome]
    private(set) var requests: [ModelRequest] = []

    init(_ outcomes: [Outcome], id: String = "fixture") {
        self.id = id
        self.outcomes = outcomes
    }

    func generate(_ request: ModelRequest) throws -> Data {
        requests.append(request)
        guard !outcomes.isEmpty else { throw IntelligenceError.modelFailed }
        switch outcomes.removeFirst() {
        case .json(let json): return Data(json.utf8)
        case .failure(let error): throw error
        }
    }
}

private actor PausedProvider: ModelProvider {
    let id = "fixture"
    let name = "Fixture"
    private var calls = 0
    private var entered: CheckedContinuation<Void, Never>?
    private var paused: CheckedContinuation<Void, Never>?

    func generate(_ request: ModelRequest) async -> Data {
        calls += 1
        if calls == 1 { return Data(foldReply.utf8) }
        await withCheckedContinuation { continuation in
            paused = continuation
            entered?.resume()
            entered = nil
        }
        return Data(otherReply.utf8)
    }

    func waitForSecondRequest() async {
        if calls < 2 { await withCheckedContinuation { entered = $0 } }
    }

    func finishSecondRequest() {
        paused?.resume()
        paused = nil
    }
}

private final class TestDirectory {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
    }

    deinit {
        try? FileManager.default.removeItem(at: url)
    }
}
