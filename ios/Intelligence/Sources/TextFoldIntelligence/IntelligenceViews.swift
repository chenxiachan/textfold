import SwiftUI

public struct ModelSettingsView: View {
    @Binding private var settings: ModelSettings
    @State private var draft: ModelSettings
    @State private var key = ""
    @State private var message: String?
    private let keychain: ProviderKeychain

    public init(settings: Binding<ModelSettings>, keychain: ProviderKeychain) {
        self._settings = settings
        self._draft = State(initialValue: settings.wrappedValue)
        self.keychain = keychain
    }

    public var body: some View {
        Form {
            Picker("Model", selection: $draft.mode) {
                Text("Off").tag(ModelSettings.Mode.off)
                Text("Apple Intelligence").tag(ModelSettings.Mode.apple)
                Text("HTTPS provider").tag(ModelSettings.Mode.https)
            }
            switch draft.mode {
            case .off:
                Text("Folds use the first sentence. Translation and Ask require a model.")
                    .foregroundStyle(.secondary)
            case .apple:
                Text(AppleModelProvider().unavailableReason ?? "The model runs on this device.")
                    .foregroundStyle(.secondary)
            case .https:
                Section {
                    TextField("HTTPS chat completions URL", text: $draft.endpoint)
                        .autocorrectionDisabled()
#if os(iOS)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
#endif
                    TextField("Model name", text: $draft.model)
                        .autocorrectionDisabled()
#if os(iOS)
                        .textInputAutocapitalization(.never)
#endif
                    SecureField("New API key (optional)", text: $key)
                        .autocorrectionDisabled()
                    Button("Remove saved key", role: .destructive, action: removeKey)
                } footer: {
                    Text("AI actions send selected text and Ask history to this provider. Leave the key field empty to keep the saved key.")
                }
            }

            Button("Save AI settings", action: save)
            if let message { Text(message) }
        }
    }

    private func save() {
        do {
            if draft.mode == .https {
                let configuration = try draft.httpsConfiguration()
                if !key.isEmpty { try keychain.saveKey(key, for: configuration) }
            }
            settings = draft
            key = ""
            message = "AI settings saved."
        } catch {
            message = error.localizedDescription
        }
    }

    private func removeKey() {
        do {
            let configuration = try draft.httpsConfiguration()
            try keychain.removeKey(for: configuration)
            key = ""
            message = "Saved key removed."
        } catch {
            message = error.localizedDescription
        }
    }
}

public struct IntelligenceActionsView: View {
    private let engine: IntelligenceEngine
    private let documentID: String
    private let units: [SourceUnit]
    private let allowsQuestions: Bool
    private let existingFolds: [String: FoldResult]
    private let onFold: @MainActor @Sendable (FoldResult) -> Void
    private let onTranslation: @MainActor @Sendable (TranslationResult) -> Void
    private let onAnswer: @MainActor @Sendable (AskAnswer) -> Void
    private let onCitation: (@MainActor @Sendable (SourceCitation) -> Void)?

    @State private var language = ""
    @State private var question = ""
    @State private var task: Task<Void, Never>?
    @State private var message: String?
    @State private var completed = 0
    @State private var folds: [String: FoldResult] = [:]
    @State private var translations: [String: TranslationResult] = [:]
    @State private var answers: [AskAnswer] = []
    @State private var priorTurns: [AskTurn]

    public init(
        engine: IntelligenceEngine,
        documentID: String,
        units: [SourceUnit],
        folds: [String: FoldResult] = [:],
        history: [AskTurn] = [],
        allowsQuestions: Bool = true,
        onFold: @escaping @MainActor @Sendable (FoldResult) -> Void = { _ in },
        onTranslation: @escaping @MainActor @Sendable (TranslationResult) -> Void = { _ in },
        onAnswer: @escaping @MainActor @Sendable (AskAnswer) -> Void = { _ in },
        onCitation: (@MainActor @Sendable (SourceCitation) -> Void)? = nil
    ) {
        self.engine = engine
        self.documentID = documentID
        self.units = units
        self.allowsQuestions = allowsQuestions
        self.existingFolds = folds
        self._priorTurns = State(initialValue: history)
        self.onFold = onFold
        self.onTranslation = onTranslation
        self.onAnswer = onAnswer
        self.onCitation = onCitation
    }

    public var body: some View {
        Form {
            Section("Fold") {
                Button("Generate or resume folds") { start(.fold) }
                    .disabled(task != nil || units.isEmpty)
                ForEach(units) { unit in
                    if let fold = folds[unit.id] ?? existingFolds[unit.id] {
                        DisclosureGroup(fold.topic) {
                            if fold.provenance == .firstSentence {
                                Text("First sentence").foregroundStyle(.secondary)
                            } else if case .model(let name) = fold.provenance {
                                Text("Generated by \(name)").foregroundStyle(.secondary)
                            }
                            Text(fold.key)
                            citations(fold.citations)
                        }
                    }
                }
            }
            Section("Translate") {
                TextField("Language tag, for example es", text: $language)
                    .autocorrectionDisabled()
                Button("Translate or resume") { start(.translate) }
                    .disabled(task != nil || language.trimmed.isEmpty || units.isEmpty)
                ForEach(units) { unit in
                    if let result = translations[unit.id] {
                        DisclosureGroup("Translation (\(result.language))") {
                            if let fold = result.fold { Text(fold.key) }
                            ForEach(result.sentences) { sentence in
                                Text(sentence.text)
                                citation(sentence.source)
                            }
                        }
                    }
                }
            }
            if allowsQuestions {
                Section("Ask") {
                    TextField("Question about the selected text", text: $question, axis: .vertical)
                    Button("Ask") { start(.ask) }
                        .disabled(task != nil || question.trimmed.isEmpty || units.isEmpty)
                    ForEach(answers.indices, id: \.self) { index in
                        let answer = answers[index]
                        Text(answer.turn.question).font(.headline)
                        Text(answer.turn.answer)
                        citations(answer.citations)
                    }
                }
            }
            if let task {
                HStack {
                    ProgressView()
                    Text(completed > 0 ? "\(completed) of \(units.count) units processed" : "Working…")
                }
                Button("Cancel") { task.cancel() }
            }
            if let message { Text(message) }
        }
        .onDisappear { task?.cancel() }
    }

    @ViewBuilder
    private func citations(_ sources: [SourceCitation]) -> some View {
        ForEach(sources) { citation($0) }
    }

    @ViewBuilder
    private func citation(_ source: SourceCitation) -> some View {
        if let onCitation {
            Button { onCitation(source) } label: {
                Text(source.quote).multilineTextAlignment(.leading)
            }
        } else {
            Text(source.quote).foregroundStyle(.secondary)
        }
    }

    private func start(_ operation: ModelRequest.Operation) {
        let requestedLanguage = language
        let askedQuestion = question
        message = nil
        completed = 0
        task = Task {
            defer { task = nil }
            do {
                switch operation {
                case .fold:
                    _ = try await engine.fold(documentID: documentID, units: units) { result in
                        await MainActor.run {
                            completed += 1
                            let previous = folds[result.unitID] ?? existingFolds[result.unitID]
                            if result.provenance != .firstSentence || previous == nil || previous?.provenance == .firstSentence {
                                folds[result.unitID] = result
                                onFold(result)
                            }
                        }
                    }
                case .translate:
                    translations = translations.filter { $0.value.language == requestedLanguage.trimmed.lowercased() }
                    let selectedFolds = existingFolds.merging(folds) { _, new in new }
                        .filter { $0.value.provenance != .firstSentence }
                    _ = try await engine.translate(
                        documentID: documentID, units: units, language: requestedLanguage, folds: selectedFolds
                    ) { result in
                        await MainActor.run {
                            translations[result.unitID] = result
                            completed += 1
                            onTranslation(result)
                        }
                    }
                case .ask:
                    let answer = try await engine.ask(
                        documentID: documentID, units: units, question: askedQuestion,
                        history: priorTurns + answers.map(\.turn)
                    )
                    answers.append(answer)
                    if question == askedQuestion { question = "" }
                    onAnswer(answer)
                }
            } catch is CancellationError {
                message = "Canceled."
            } catch {
                message = error.localizedDescription
            }
        }
    }
}
