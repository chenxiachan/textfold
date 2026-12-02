import SwiftUI
import TextFoldAnnotations
import TextFoldDuoLayout
import TextFoldIntelligence
import TextFoldNativeBlocks
import UniformTypeIdentifiers

struct NativeReaderHost: View {
    let library: NativeLibrary
    let entry: NativeEntry
    let settings: ModelSettings
    let keychain: ProviderKeychain
    let preference: DuoReaderPreference
    let incomingLink: NativeReaderLink?

    @State private var opened: OpenDocument?
    @State private var error: String?

    var body: some View {
        Group {
            if let opened {
                NativeReader(library: library, opened: opened, settings: settings, keychain: keychain, preference: preference,
                             incomingLink: incomingLink)
                    .id(entry.id)
            } else if let error {
                ContentUnavailableView("Can’t open document", systemImage: "exclamationmark.triangle", description: Text(error))
            } else {
                ProgressView("Opening document…")
            }
        }
        .task(id: entry.id) {
            do { opened = try await library.open(entry.id) }
            catch { self.error = error.localizedDescription }
        }
    }
}

struct NativeReader: View {
    private enum Sheet: String, Identifiable {
        case outline, search, intelligence, appearance
        var id: String { rawValue }
    }

    private enum Export: String {
        case rich, notes, obsidian, original, desktop
    }

    let library: NativeLibrary
    let opened: OpenDocument
    let settings: ModelSettings
    let keychain: ProviderKeychain
    let preference: DuoReaderPreference
    let incomingLink: NativeReaderLink?
    private let unplacedUnitIDs: [String]
    private let translatedUnits: [String: Set<String>]

    @State private var reading: NativeReadingState
    @State private var pane: DuoReaderPane?
    @State private var originalTab = false
    @State private var sheet: Sheet?
    @State private var search = ""
    @State private var position = ScrollPosition(idType: String.self)
    @State private var annotationsByAnchor: [String: [Annotation]] = [:]
    @State private var activeNoteID: String?
    @State private var editingNote: Annotation?
    @State private var saveTask: Task<Void, Never>?
    @State private var noteDraft: NoteAnchor?
    @State private var focusedAsk: Annotation?
    @State private var refreshNotes = 0
    @State private var importingNotes = false
    @State private var shownAskHistory: [TextFoldAnnotations.AskTurn] = []
    @State private var wholeDocument = false
    @State private var engine: IntelligenceEngine?
    @State private var error: String?
    @State private var exporting = false
    @State private var exported: NativeExportFile?
    @Environment(\.layoutDirection) private var layoutDirection
    @Namespace private var topicGeometry
    @AppStorage("native.topicMap") private var topicMap = false
    @State private var collapsedTopicSections: Set<NativeTopics.ID> = []
    @GestureState private var magnifying = false
    @State private var gesture = ReadingPinchState()
    @State private var motionText = MotionTextCache()
    @State private var pinchEnded: ContinuousClock.Instant?
    @State private var passageWidth: CGFloat = 0
    @State private var levelMotion: NativeLevelMotion?
    @State private var motionCompletion: Task<Void, Never>?
    @Environment(\.scenePhase) private var scenePhase
    @State private var focalScroll = NativePinchScroll()
    @State private var retainPinchAnchor = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @AppStorage("native.readerMargins") private var readerMargins = NativeReaderSpacing.standard
    @AppStorage("native.readerLineSpacing") private var readerLineSpacing = NativeReaderSpacing.standard
    @ScaledMetric(relativeTo: .body) private var baseSize = 18

    private var passageTextSize: CGFloat { baseSize * reading.scale }

    init(library: NativeLibrary, opened: OpenDocument, settings: ModelSettings, keychain: ProviderKeychain,
         preference: DuoReaderPreference, incomingLink: NativeReaderLink?) {
        self.library = library
        self.opened = opened
        self.settings = settings
        self.keychain = keychain
        self.preference = preference
        self.incomingLink = incomingLink
        let rendered = Set(opened.richBlocks.blocks.compactMap(\.unitID))
        unplacedUnitIDs = opened.document.unitOrder.filter { !rendered.contains($0) }
        var translated: [String: Set<String>] = [:]
        for unit in opened.document.units.values {
            for (code, layer) in unit.tr ?? [:] where layer.toks != nil {
                translated[code, default: []].insert(unit.id)
            }
        }
        translatedUnits = translated
        var saved = opened.state
        if saved.unitID.flatMap({ opened.document.units[$0] }) == nil {
            saved.unitID = opened.document.unitOrder.first
            saved.sentence = nil
        }
        saved.scale = min(1.65, max(0.75, saved.scale))
        _reading = State(initialValue: saved)
    }

    private var document: NativeDocument { opened.document }
    private var unit: NativeDocument.Unit? { reading.unitID.flatMap { document.units[$0] } }
    private var language: String { reading.language ?? document.sourceLanguage }
    private var sources: [SourceUnit] { unit.map { [document.source($0)].filter { !$0.sentences.isEmpty } } ?? [] }
    private var languages: [String] {
        Set(translatedUnits.keys).union(reading.translations.keys).subtracting([document.sourceLanguage]).sorted()
    }

    var body: some View {
        DuoReaderLayout(selection: Binding(get: { pane }, set: { selection in
            if selection == .evidence { showEvidence() } else { pane = selection }
        }), preference: preference) {
            reader
        } evidence: {
            companion
        } notes: {
            AnnotationsList(store: opened.notes, newAnchor: currentAnchor, onOpen: openNote)
                .id(refreshNotes)
        }
        .navigationTitle(opened.entry.displayTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button { sheet = .appearance } label: {
                    Image(systemName: "textformat.size")
                }
                .accessibilityLabel("Reader appearance")
                readerTools
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { controls }
        .sheet(item: $sheet) { item in
            NavigationStack {
                sheetContent(item)
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { sheet = nil } } }
            }
        }
        .sheet(isPresented: Binding(get: { noteDraft != nil }, set: { if !$0 { noteDraft = nil } })) {
            if let noteDraft {
                NavigationStack {
                    AnnotationEditor(store: opened.notes, adding: noteDraft) { _ in refreshNotes += 1 }
                }
            }
        }
        .sheet(item: $editingNote) { note in
            NavigationStack {
                AnnotationEditor(store: opened.notes, editing: note) { _ in refreshNotes += 1 }
            }
        }
        .fileExporter(isPresented: $exporting, document: exported, contentType: exported?.type ?? .data,
                      defaultFilename: exported?.name) { result in
            if case .failure(let error) = result { self.error = error.localizedDescription }
        }
        .alert("TextFold", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) { error = nil }
        } message: { Text(error ?? "") }
        .fileImporter(isPresented: $importingNotes, allowedContentTypes: [.json]) { result in
            Task { await importNotes(result) }
        }
        .onChange(of: reading) { previous, value in
            if previous.language != value.language || previous.folds != value.folds || previous.translations != value.translations {
                motionText.clear()
            }
            save(value)
        }
        .onDisappear { stopMotion() }
        .onChange(of: scenePhase) { _, phase in if phase != .active { stopMotion() } }
        .onChange(of: reduceMotion) { _, enabled in if enabled { stopMotion() } }
        .onChange(of: sheet) { _, value in if value != nil { stopMotion() } }
        .task { await observeAnnotations() }
        .task(id: incomingLink?.id) { await followLink() }
    }

    private var topics: NativeTopics {
        NativeTopics(document: document, anchors: opened.richBlocks.blocks.compactMap(\.anchor)) { unit in
            generatedText(unit, at: .topic) ?? document.text(document.tokens(unit, at: .topic, language: language))
        }
    }

    private var topicPassageID: String? {
        (gesture.isActive || reading.level == .topic ? focalScroll.anchor?.id : nil) ?? reading.unitID
    }

    private var reader: some View {
        ZStack {
            if showsTopic {
                let selectedID = topicPassageID
                let preserveViewport = selectedID.map(focalScroll.topicContains) ?? true
                NativeTopicView(
                    title: opened.entry.displayTitle,
                    topics: topics,
                    textSize: passageTextSize,
                    map: topicMap,
                    collapsed: $collapsedTopicSections,
                    focalScroll: focalScroll,
                    selectedID: selectedID,
                    initialOffset: preserveViewport ? focalScroll.topicOffsets[topicMap] : nil,
                    namespace: reduceMotion ? nil : topicGeometry,
                    onOpen: jump
                )
                .transition(.opacity)
            } else {
                passageReader
                    .transition(.opacity)
                    .zIndex(1)
            }
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.36), value: showsTopic)
        .coordinateSpace(name: NativePinchFrames.space)
        .simultaneousGesture(MagnifyGesture()
            .updating($magnifying) { _, active, _ in active = true }
            .onChanged { value in
                let preview = NativeReadingPinch(from: reading.level, magnification: value.magnification)
                if !gesture.isActive {
                    guard preview.lower != reading.level || preview.upper != reading.level else { return }
                    stopMotion()
                    retainPinchAnchor = true
                    focalScroll.begin(at: value.startLocation, fallback: reading.unitID, topic: showsTopic)
                }
                gesture.update(preview)
            }
            .onEnded { value in
                let destination = NativeReadingPinch(from: reading.level, magnification: value.magnification)
                finishPinch(at: destination.nearest)
            })
        .onChange(of: magnifying) { _, active in
            if !active, gesture.isActive { finishPinch(at: nil) }
        }
        .background(Color(uiColor: .systemBackground))
    }

    private var showsTopic: Bool {
        reading.level == .topic
    }

    private func finishPinch(at destination: ReadingLevel?) {
        guard let last = gesture.preview else { return }
        pinchEnded = .now
        let wasTopic = showsTopic
        if let destination, destination != reading.level {
            reading.level = destination
            if let id = focalScroll.anchor?.id, document.units[id] != nil {
                if destination == .topic, topicMap, !collapsedTopicSections.isEmpty {
                    collapsedTopicSections.subtract(topics.ancestors(of: .passage(id)))
                }
                if reading.unitID != id {
                    reading.unitID = id
                    reading.sentence = nil
                    activeNoteID = nil
                }
            }
        }
        if !reduceMotion, last.lower != last.upper {
            let target = destination ?? reading.level
            startMotion(from: last.lower, to: last.upper, initial: last.fraction,
                        final: target == last.upper ? 1 : 0, duration: 0.50)
        }
        gesture.end()
        focalScroll.isPinching = false
        if wasTopic && !showsTopic { revealPinchPassage() }
    }

    private func revealPinchPassage() {
        if let id = focalScroll.anchor?.id { position.scrollTo(id: id, anchor: .center) }
    }

    private var passageReader: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 9) {
                    title
                    annotationMarks(at: Self.paperAnchor)
                }
                .id(Self.paperAnchor)
                ForEach(opened.richBlocks.blocks) { block in
                    let id = block.anchor ?? "block-\(block.id)"
                    VStack(alignment: .leading, spacing: 9) {
                        row(block)
                        annotationMarks(at: id)
                    }
                    .id(id)
                }
                ForEach(unplacedUnitIDs, id: \.self) { id in
                    if let unit = document.units[id] {
                        VStack(alignment: .leading, spacing: 9) {
                            unitRow(unit)
                            annotationMarks(at: id)
                        }
                        .id(id)
                    }
                }
            }
            .scrollTargetLayout()
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { passageWidth = $0 }
            .padding(.horizontal, readerMargins.margin)
            .padding(.vertical, 28)
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
            .coordinateSpace(name: NativePinchFrames.contentSpace)
            .background(NativePinchScrollProbe(attach: { focalScroll.passage = $0 }))
        }
        .onPreferenceChange(NativePinchFrames.self) { focalScroll.update($0, topic: false) }
        .scrollPosition($position, anchor: .top)
        .onChange(of: position.viewID(type: String.self)) { _, id in
            if !retainPinchAnchor, !gesture.isActive, position.isPositionedByUser, let id, document.units[id] != nil, id != reading.unitID {
                reading.unitID = id
                reading.sentence = nil
                activeNoteID = nil
            }
        }
        .onAppear {
            if opened.state.unitID != nil, let id = reading.unitID, position.viewID == nil {
                position.scrollTo(id: id, anchor: .top)
            }
        }
        .onScrollPhaseChange { _, phase in
            if phase == .interacting, !gesture.isActive {
                retainPinchAnchor = false
                focalScroll.anchor = nil
            }
        }
    }

    private var title: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(opened.entry.displayTitle)
                .font(.system(.largeTitle, design: .serif, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            if let authors = document.meta.authors, !authors.isEmpty {
                Text(authors.joined(separator: ", ")).font(.subheadline).foregroundStyle(.secondary)
            }
            if document.meta.native_coverage == "abstract" {
                Text("Abstract").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func row(_ block: TextFoldNativeDocument.Block) -> some View {
        if let id = block.unitID, let unit = document.units[id] {
            unitRow(unit, block: block)
        } else {
            TextFoldNativeBlockView(block: block, document: opened.richBlocks, asset: localAsset, onNavigate: jump)
        }
    }

    private func unitRow(_ unit: NativeDocument.Unit, block: TextFoldNativeDocument.Block? = nil) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            ReadingPinchContent(gesture: gesture) { pinch in
                let from = pinch?.lower ?? levelMotion?.from
                let to = pinch?.upper ?? levelMotion?.to
                if !reduceMotion, let from, let to, from != to, from != .topic, to != .topic {
                    // Keep the same text layout mounted when the clock takes over from the fingers.
                    TimelineView(.animation(paused: pinch != nil)) { clock in
                        movingPassage(unit, block: block, from: from, to: to,
                                      progress: pinch?.fraction ?? levelMotion?.progress(at: clock.date) ?? 0)
                    }
                } else {
                    unitText(unit, block: block, level: reduceMotion ? reading.level : pinch?.passageLevel ?? reading.level)
                }
            }
            .modifier(NativeTopicMatch(
                id: unit.id,
                namespace: !reduceMotion && topicPassageID == unit.id ? topicGeometry : nil
            ))
            .nativePinchFrame(unit.id)
            if reading.unitID == unit.id {
                ViewThatFits {
                    HStack(spacing: 14) { unitActions }
                    VStack(alignment: .leading, spacing: 8) { unitActions }
                }
                .font(.footnote)
                .buttonStyle(.borderless)
                if let selected = reading.sentence,
                   let sentence = document.source(unit).sentences.first(where: { $0.id == String(selected) }) {
                    Label(sentence.text, systemImage: "text.quote")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Selected source sentence. \(sentence.text)")
                }
            }
        }
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture {
            if reading.unitID != unit.id {
                focalScroll.anchor = nil
                reading.unitID = unit.id
                reading.sentence = nil
                activeNoteID = nil
            }
        }
        .accessibilityAction(named: "Select passage") {
            focalScroll.anchor = nil
            reading.unitID = unit.id
            reading.sentence = nil
            activeNoteID = nil
        }
    }

    @ViewBuilder private func movingPassage(_ unit: NativeDocument.Unit, block: TextFoldNativeDocument.Block?,
                               from: ReadingLevel, to: ReadingLevel, progress: Double) -> some View {
        if let source = movingText(unit, level: from), let destination = movingText(unit, level: to),
           passageWidth > 0, !source.isEmpty, !destination.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                let sourceRole = NativePassageRole.badge(unit.lad?.role, level: from)
                let destinationRole = NativePassageRole.badge(unit.lad?.role, level: to)
                if sourceRole != nil || destinationRole != nil {
                    let visibility = sourceRole == nil ? progress : destinationRole == nil ? 1 - progress : 1
                    ReadingLevelBlend(progress: visibility) {
                        Color.clear.frame(height: 0)
                        passageBadge(unit, sourceRole == nil ? to : from)
                            .padding(.bottom, 5).opacity(visibility)
                    }
                    .clipped()
                }
                if source == destination {
                    Text(verbatim: source)
                        .font(.system(size: passageTextSize, design: .serif))
                        .lineSpacing(readerLineSpacing.lineSpacing * passageTextSize / 18)
                } else {
                    let descriptor = UIFont.systemFont(ofSize: passageTextSize).fontDescriptor
                    let font = UIFont(descriptor: descriptor.withDesign(.serif) ?? descriptor, size: passageTextSize)
                    ReadingWordMorphView(from: source, to: destination, width: passageWidth, font: font,
                                         lineSpacing: readerLineSpacing.lineSpacing * passageTextSize / 18, progress: progress) { fraction in
                        ReadingLevelBlend(progress: fraction) {
                            Text(verbatim: source).opacity(1 - fraction)
                            Text(verbatim: destination).opacity(fraction)
                        }
                        .font(.system(size: passageTextSize, design: .serif))
                        .lineSpacing(readerLineSpacing.lineSpacing * passageTextSize / 18)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(progress < 0.5 ? source : destination)
                }
            }
            .allowsHitTesting(false)
        } else {
            ReadingLevelBlend(progress: progress) {
                unitText(unit, block: block, level: from).opacity(1 - progress).accessibilityHidden(progress >= 0.5)
                unitText(unit, block: block, level: to).opacity(progress).accessibilityHidden(progress < 0.5)
            }
            .clipped()
            .allowsHitTesting(false)
        }
    }

    private func unitText(_ unit: NativeDocument.Unit, block: TextFoldNativeDocument.Block?, level: ReadingLevel) -> some View {
        let notes = annotationsByAnchor[unit.id] ?? []
        let visible = document.tokens(unit, at: level, language: language)
        let highlights = notes.compactMap { note -> (range: ClosedRange<Int>, style: TextFoldHighlight)? in
            guard let span = document.highlightTokens(note, in: unit, at: level, language: language, visible: visible),
                  let style = note.passageHighlight else { return nil }
            return (span, style)
        }
        func attributed(_ passage: String, marks: [(NSRange, TextFoldHighlight)]) -> AttributedString {
            var value = AttributedString(passage)
            for (span, style) in marks {
                guard let textRange = Range(span, in: passage),
                      let range = Range(textRange, in: value) else { continue }
                value[range].backgroundColor = Color(uiColor: UIColor { traits in
                    UIColor(cgColor: style.fill(dark: traits.userInterfaceStyle == .dark))
                })
            }
            return value
        }
        let prose = Group {
            if let override = generatedText(unit, at: level) {
                let marks = notes.compactMap { note -> (NSRange, TextFoldHighlight)? in
                    guard let span = note.generatedHighlight(in: override, level: level, language: language, unitID: unit.id),
                          let style = note.passageHighlight else { return nil }
                    return (span, style)
                }
                Text(attributed(override, marks: marks))
            } else if let block {
                let tokens = visible.map {
                    TextFoldNativeDocument.Token(text: $0.t, atomID: $0.a, tex: $0.x, font: $0.f, spaceAfter: $0.spaceAfter)
                }
                TextFoldNativeBlockView(block: block, document: opened.richBlocks, tokens: tokens,
                                        highlights: highlights, textSize: passageTextSize, asset: localAsset, onNavigate: jump)
            } else {
                let words = visible.map { document.tokenText($0) + ($0.spaceAfter ? " " : "") }
                let raw = words.joined()
                let passage = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                let leading = raw.prefix(while: \.isWhitespace).utf16.count
                let marks = highlights.compactMap { mark -> (NSRange, TextFoldHighlight)? in
                    let offset = words[..<mark.range.lowerBound].reduce(0) { $0 + $1.utf16.count } - leading
                    let last = document.tokenText(visible[mark.range.upperBound])
                    let length = words[mark.range.lowerBound..<mark.range.upperBound].reduce(last.utf16.count) { $0 + $1.utf16.count }
                    let start = max(0, offset)
                    let end = min(offset + length, passage.utf16.count)
                    guard start < end else { return nil }
                    return (NSRange(location: start, length: end - start), mark.style)
                }
                Text(attributed(passage, marks: marks))
            }
        }
        .font(.system(size: passageTextSize, design: .serif))
        .lineSpacing(readerLineSpacing.lineSpacing * passageTextSize / 18)
        .textSelection(.enabled)

        return VStack(alignment: .leading, spacing: 5) {
            passageBadge(unit, level)
            prose
        }
    }

    @ViewBuilder private func passageBadge(_ unit: NativeDocument.Unit, _ level: ReadingLevel) -> some View {
        if let role = NativePassageRole.badge(unit.lad?.role, level: level) {
            Label {
                Text(role.label)
            } icon: {
                Image(systemName: "circle.fill").foregroundStyle(role.color)
            }
                .font(.caption.weight(.medium))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(role.color.opacity(0.13), in: Capsule())
                .accessibilityLabel("Passage role: \(role.label)")
        }
    }

    private func movingText(_ unit: NativeDocument.Unit, level: ReadingLevel) -> String? {
        motionText.text(unit.id, at: level) { plainText(unit, level: level) }
    }

    private func plainText(_ unit: NativeDocument.Unit, level: ReadingLevel) -> String? {
        let marked = (annotationsByAnchor[unit.id] ?? []).filter { $0.passageHighlight != nil }
        if let generated = generatedText(unit, at: level) {
            guard !marked.contains(where: {
                $0.generatedHighlight(in: generated, level: level, language: language, unitID: unit.id) != nil
            }) else { return nil }
            return generated
        }
        guard (unit.marker ?? "").isEmpty, (unit.depth ?? 0) == 0 else { return nil }
        let tokens = document.tokens(unit, at: level, language: language)
        guard tokens.allSatisfy({ $0.a == nil && $0.x == nil && ($0.f ?? "").isEmpty }) else { return nil }
        guard !marked.contains(where: {
            document.highlightTokens($0, in: unit, at: level, language: language, visible: tokens) != nil
        }) else { return nil }
        return document.text(tokens)
    }

    private func passageAction(_ action: () -> Void) {
        // A second finger can lift over a button that moved there during reflow.
        guard !gesture.isActive, !magnifying,
              pinchEnded.map({ $0.duration(to: .now) >= .milliseconds(180) }) ?? true else { return }
        action()
    }

    @ViewBuilder private var unitActions: some View {
        Button("Evidence", systemImage: "text.quote") { passageAction { showEvidence() } }
        Button("Add note", systemImage: "square.and.pencil") { passageAction { noteDraft = currentAnchor } }
        Button("Ask", systemImage: "sparkle.magnifyingglass") { passageAction { showIntelligence() } }
    }

    private var controls: some View {
        VStack(spacing: 0) {
            Divider()
            VStack(spacing: 0) {
                if reading.level == .topic {
                    Picker("Topic view", selection: $topicMap) {
                        Label("Cards", systemImage: "rectangle.grid.1x2").tag(false)
                        Label("Map", systemImage: "point.3.connected.trianglepath.dotted").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 320)
                    .padding(.horizontal, 12)
                    .padding(.top, 8)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
            }
            .clipped()
            .animation(reduceMotion ? nil : .smooth(duration: 0.32), value: showsTopic)
            HStack(spacing: 6) {
                ForEach(ReadingLevel.allCases) { level in
                    Button { setLevel(level) } label: {
                        Text(level.label)
                            .font(.caption.weight(.medium))
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(reading.level == level ? .isSelected : [])
                }
            }
            .background {
                ReadingPinchContent(gesture: gesture) { pinch in
                    TimelineView(.animation(paused: levelMotion == nil || reduceMotion)) { clock in
                        let selected = Double(reading.level.rawValue)
                        let depth = reduceMotion ? selected : pinch?.depth ?? levelMotion?.levelPosition(at: clock.date) ?? selected
                        GeometryReader { geometry in
                            let count = CGFloat(ReadingLevel.allCases.count)
                            let width = max(0, (geometry.size.width - (count - 1) * 6) / count)
                            let index = layoutDirection == .rightToLeft ? count - 1 - depth : depth
                            Capsule().fill(Color.accentColor.opacity(0.17))
                                .frame(width: width)
                                .position(x: width / 2 + index * (width + 6), y: geometry.size.height / 2)
                        }
                    }
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            .padding(.horizontal, 12)
        }
        .background(.regularMaterial)
    }

    private var readerTools: some View {
        Menu {
            Button("Sections", systemImage: "list.bullet.indent") { sheet = .outline }
            Button("Find in document", systemImage: "magnifyingglass") { sheet = .search }
            Button("Original", systemImage: "doc") {
                originalTab = true
                pane = .evidence
            }
            Button("Import annotations", systemImage: "square.and.arrow.down") { importingNotes = true }
            if !languages.isEmpty {
                Picker("Reading language", selection: Binding(get: { language }, set: { reading.language = $0 })) {
                    ForEach([document.sourceLanguage] + languages, id: \.self) { code in
                        let name = Locale.current.localizedString(forIdentifier: code) ?? code
                        let count = code == document.sourceLanguage ? document.units.count :
                            (translatedUnits[code] ?? []).union(reading.translations[code]?.keys.map { $0 } ?? []).count
                        Text(count < document.units.count ? "\(name) · \(count)/\(document.units.count) passages" : name).tag(code)
                    }
                }
            }
            Button("Fold, translate, or ask about this passage", systemImage: "sparkles") { showIntelligence() }
            Button("Fold or translate entire document", systemImage: "doc.text") {
                showIntelligence(wholeDocument: true)
            }
            Menu("Export", systemImage: "square.and.arrow.up") {
                Button("Document and annotations (JSON)") { export(.rich) }
                Button("Notes JSON") { export(.notes) }
                Button("Notes for Obsidian") { export(.obsidian) }
                if opened.original != nil { Button("Original file") { export(.original) } }
                if opened.entry.bundleID != nil { Button("Annotation edits for desktop") { export(.desktop) } }
            }
        } label: { Label("Reader actions", systemImage: "ellipsis.circle") }
    }

    @ViewBuilder private var companion: some View {
        VStack(spacing: 0) {
            Picker("Source panel", selection: $originalTab) {
                Text("Evidence").tag(false)
                Text("Original").tag(true)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            if originalTab { original }
            else { evidence }
        }
        .background(Color(uiColor: .secondarySystemBackground))
    }

    private var evidence: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let unit {
                    let source = document.source(unit)
                    let cited = Set(reading.folds[unit.id]?.citations.compactMap { Int($0.id.sentenceID) }
                                    ?? document.evidence(unit))
                    Text("Source sentences").font(.headline).accessibilityAddTraits(.isHeader)
                    if let model = reading.folds[unit.id]?.provenance, case .model(let name) = model {
                        Text("Fold by \(name)").font(.caption).foregroundStyle(.secondary)
                    } else if let model = unit.lad?.model, !model.isEmpty {
                        Text(model == "local" ? "Local fold" : "Fold by \(model)").font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(source.sentences) { sentence in
                        let index = Int(sentence.id)
                        VStack(alignment: .leading, spacing: 6) {
                            if index.map(cited.contains) == true {
                                Label("Evidence", systemImage: "text.quote").font(.caption.weight(.medium))
                                    .foregroundStyle(Color.accentColor)
                            }
                            Button {
                                reading.sentence = index
                            } label: {
                                Text(sentence.text).font(.system(.body, design: .serif))
                                    .multilineTextAlignment(.leading)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .buttonStyle(.plain)
                            if index != nil, index == reading.sentence {
                                HStack {
                                    Button("Show in reader") { showSentence(unit.id, index) }
                                    Button("Add note") {
                                        noteDraft = document.anchor(unit, level: .full, sentence: index,
                                                                    language: document.sourceLanguage, displayed: sentence.text)
                                    }
                                }
                                .font(.caption)
                                .buttonStyle(.borderless)
                            }
                        }
                        .padding(10)
                        .background(index != nil && reading.sentence == index
                                    ? Color.accentColor.opacity(0.12) : Color(uiColor: .systemBackground),
                                    in: RoundedRectangle(cornerRadius: 10))
                    }
                    ForEach(Array((document.edges ?? []).filter { $0.f == unit.id && $0.t != nil }.enumerated()), id: \.offset) { _, link in
                        if let target = link.t {
                            Button(link.rel?.capitalized ?? "Related passage", systemImage: "arrow.turn.down.right") { jump(target) }
                        }
                    }
                } else {
                    ContentUnavailableView("Select a passage", systemImage: "text.quote")
                }
            }
            .padding()
        }
    }

    @ViewBuilder private var original: some View {
        if let url = opened.original {
            OriginalDocumentView(url: url, location: unit.flatMap { document.pdfmap?[$0.id] })
        } else if let url = document.meta.url {
            VStack(spacing: 12) {
                Text("Source page").font(.headline)
                Link(url.host ?? "Open original", destination: url)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ContentUnavailableView("Original file unavailable", systemImage: "doc", description: Text("Import the original file or a desktop transfer folder to view it here."))
        }
    }

    @ViewBuilder private func sheetContent(_ item: Sheet) -> some View {
        switch item {
        case .appearance:
            Form {
                Stepper(value: $reading.scale, in: 0.75...1.65, step: 0.1) {
                    LabeledContent("Text size", value: reading.scale.formatted(.percent.precision(.fractionLength(0))))
                }
                .accessibilityLabel("Text size")
                .accessibilityValue(reading.scale.formatted(.percent.precision(.fractionLength(0))))
                Button("Reset text size") { reading.scale = 1 }
                Picker("Page margins", selection: $readerMargins) {
                    ForEach(NativeReaderSpacing.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                Picker("Line spacing", selection: $readerLineSpacing) {
                    ForEach(NativeReaderSpacing.allCases, id: \.self) { Text($0.label).tag($0) }
                }
            }
            .navigationTitle("Reader Appearance")
        case .outline:
            List(document.chunks) { section in
                Button(section.title.isEmpty ? "Introduction" : section.title) {
                    sheet = nil
                    jump(section.id)
                }
                .padding(.leading, CGFloat(min(3, max(0, (section.level ?? 2) - 2))) * 12)
            }
            .navigationTitle("Sections")
        case .search:
            let matches = document.search(search, language: language) { unit, level, code in
                generatedText(unit, at: level, in: code)
            }
            List(matches) { result in
                Button {
                    sheet = nil
                    reading.level = result.level
                    reading.language = result.language
                    jump(result.id)
                } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(result.unit.chunk.flatMap { document.sectionTitles[$0] } ?? "Passage").font(.headline)
                        Text(result.text).lineLimit(4)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .overlay {
                if !search.isEmpty && matches.isEmpty {
                    ContentUnavailableView.search(text: search)
                }
            }
            .searchable(text: $search, prompt: "Find a word or phrase")
            .navigationTitle("Find")
        case .intelligence:
            if let engine {
                VStack(spacing: 0) {
                    if !shownAskHistory.isEmpty {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 8) {
                                ForEach(shownAskHistory.indices, id: \.self) { index in
                                    Text(shownAskHistory[index].question).font(.headline)
                                    Text(shownAskHistory[index].answer)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding()
                        }
                        .frame(maxHeight: 168)
                    }
                    IntelligenceActionsView(
                        engine: engine, documentID: document.meta.id, units: wholeDocument ? document.documentSources : sources, folds: reading.folds,
                        history: askHistory, allowsQuestions: !wholeDocument,
                        onFold: { result in
                            if result.provenance != .firstSentence || document.units[result.unitID]?.lad?.model == nil {
                                reading.folds[result.unitID] = result
                            }
                        },
                        onTranslation: { result in
                            reading.translations[result.language, default: [:]][result.unitID] = result
                            reading.language = result.language
                        },
                        onAnswer: storeAnswer,
                        onCitation: { source in
                            sheet = nil
                            showSentence(source.id.unitID, Int(source.id.sentenceID))
                        }
                    )
                }
                .navigationTitle(wholeDocument ? "Entire document" : "Reading tools")
            }
        }
    }

    private var askHistory: [TextFoldIntelligence.AskTurn] {
        (focusedAsk?.turns ?? []).map { .init(question: $0.question, answer: $0.answer) }
    }

    private var currentAnchor: NoteAnchor {
        guard let unit else { return .paper(language: language, level: reading.level.rawValue) }
        if let sentence = reading.sentence,
           let source = document.source(unit).sentences.first(where: { $0.id == String(sentence) }) {
            return document.anchor(unit, level: .full, sentence: sentence,
                                   language: document.sourceLanguage, displayed: source.text)
        }
        let displayed = generatedText(unit, at: reading.level) ?? document.text(document.tokens(unit, at: reading.level, language: language))
        return document.anchor(unit, level: reading.level, sentence: reading.sentence, language: language, displayed: displayed)
    }

    private func setLevel(_ level: ReadingLevel) {
        guard reading.level != level else { return }
        let previous = reading.level
        let ongoing = levelMotion
        stopMotion()
        if !reduceMotion, level != .topic, previous != .topic {
            if let ongoing, level == ongoing.from || level == ongoing.to {
                startMotion(from: ongoing.from, to: ongoing.to, initial: ongoing.progress(at: Date()),
                            final: level == ongoing.to ? 1 : 0, duration: 0.42)
            } else {
                startMotion(from: previous, to: level, initial: 0, final: 1, duration: 0.42)
            }
            focalScroll.holdSelected(reading.unitID)
        } else {
            if !reduceMotion { startMotion(from: previous, to: level, initial: 0, final: 1, duration: 0.36) }
            focalScroll.anchor = nil
            if let id = reading.unitID { position.scrollTo(id: id, anchor: .top) }
        }
        reading.level = level
    }

    private func startMotion(from: ReadingLevel, to: ReadingLevel, initial: Double, final: Double, duration: Double) {
        stopMotion()
        guard abs(final - initial) > 0.005 else { return }
        let motion = NativeLevelMotion(from: from, to: to, initial: initial, final: final,
                                      duration: duration * sqrt(abs(final - initial)))
        levelMotion = motion
        motionCompletion = Task { @MainActor in
            try? await Task.sleep(for: .seconds(motion.duration))
            if !Task.isCancelled { levelMotion = nil }
        }
    }

    private func stopMotion() {
        motionCompletion?.cancel()
        motionCompletion = nil
        levelMotion = nil
    }

    private func jump(_ anchor: String) {
        stopMotion()
        focalScroll.anchor = nil
        if reading.level == .topic { reading.level = .key }
        retainPinchAnchor = true
        if document.units[anchor] != nil {
            reading.unitID = anchor
        } else if let first = document.chunks.first(where: { $0.id == anchor })?.units.first,
                  document.units[first] != nil {
            reading.unitID = first
        }
        reading.sentence = nil
        if pane == .notes || pane == .evidence { pane = nil }
        activeNoteID = nil
        position.scrollTo(id: anchor, anchor: .top)
    }

    private func showSentence(_ id: String, _ index: Int?) {
        jump(id)
        reading.level = .full
        reading.language = document.sourceLanguage
        reading.sentence = index
    }

    private func showEvidence() {
        originalTab = false
        pane = .evidence
    }

    static let paperAnchor = "textfold-document-title"

    struct AnnotationDestination: Equatable {
        let row: String
        let unit: String?
        var sentence: Int? = nil
    }

    static func destination(for anchor: NoteAnchor, in document: NativeDocument,
                            equationIDs: Set<String>, sectionIDs: Set<String>) -> AnnotationDestination? {
        if anchor.on == "paper" { return AnnotationDestination(row: paperAnchor, unit: nil) }
        if let id = anchor.unit, let unit = document.units[id] {
            let sentenceIDs = Set(document.source(unit).sentences.map(\.id))
            let sentence = anchor.lost == nil
                ? anchor.sentences?.first { sentenceIDs.contains(String($0)) } : nil
            let equation = anchor.lost == nil ? anchor.equation : nil
            let row = equation.flatMap { equationIDs.contains($0) ? $0 : nil } ?? id
            return AnnotationDestination(row: row, unit: id, sentence: sentence)
        }
        if let id = anchor.section, sectionIDs.contains(id) {
            let first = document.chunks.first { $0.id == id }?.units.first { document.units[$0] != nil }
            return AnnotationDestination(row: id, unit: first)
        }
        return nil
    }

    private func openNote(_ note: Annotation) {
        if let target = Self.destination(for: note.anchor, in: document,
                                         equationIDs: equationIDs, sectionIDs: sectionIDs) {
            if let id = target.unit {
                reading.unitID = id
                reading.sentence = target.sentence
            }
            if reading.level == .topic { reading.level = .key }
            focalScroll.anchor = nil
            retainPinchAnchor = true
            activeNoteID = note.id
            if pane == .notes || pane == .evidence { pane = nil }
            position.scrollTo(id: target.row, anchor: .top)
        } else if note.kind != .ask {
            error = "This annotation’s passage is unavailable."
        }
        if note.kind == .ask { showIntelligence(thread: note) }
    }

    private var equationIDs: Set<String> {
        Set(opened.richBlocks.blocks.filter { $0.kind == "eq" }.compactMap(\.anchor))
    }

    private var sectionIDs: Set<String> {
        Set(opened.richBlocks.blocks.filter { $0.kind == "h" }.compactMap(\.anchor))
    }

    @ViewBuilder
    private func annotationMarks(at row: String) -> some View {
        ForEach(annotationsByAnchor[row] ?? []) { note in
            let description = Self.annotationDescription(note)
            let selected = activeNoteID == note.id
            let tint = note.passageHighlight.map { style in
                Color(uiColor: UIColor { traits in
                    UIColor(cgColor: style.fill(dark: traits.userInterfaceStyle == .dark))
                }).opacity(selected ? 0.55 : 0.28)
            } ?? Color.accentColor.opacity(selected ? 0.23 : 0.10)
            Button {
                openNote(note)
                if note.kind != .ask { editingNote = note }
            } label: {
                Label(description, systemImage: note.kind == .ask ? "sparkle.magnifyingglass" : "note.text")
                    .font(.footnote)
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(tint,
                                in: RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(description)
            .accessibilityHint(note.kind == .ask ? "Opens the saved conversation" : "Opens the annotation editor")
            .accessibilityAddTraits(activeNoteID == note.id ? .isSelected : [])
            .accessibilityIdentifier("reader-annotation-\(note.id)")
        }
    }

    static func annotationDescription(_ note: Annotation) -> String {
        let kind: String
        switch note.kind {
        case .ask: kind = "Saved question"
        case .highlight: kind = "Highlight"
        case .note: kind = "Note"
        }
        let quote = note.anchor.shown?.exact ?? note.anchor.quote.exact
        let summary = [note.turns.first?.question ?? "", note.text, quote]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        return [kind, summary, note.anchor.lost == nil ? nil : "Original passage unavailable"]
            .compactMap { $0 }.joined(separator: ". ")
    }

    private func observeAnnotations() async {
        // The notes store atomically replaces the file, so watch its parent directory.
        let descriptor = open(opened.directory.path, O_EVTONLY)
        guard descriptor >= 0 else {
            await reloadAnnotations()
            return
        }
        let changes = AsyncStream<Void>(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: .write,
                                                                   queue: .global())
            source.setEventHandler { continuation.yield(()) }
            source.setCancelHandler { close(descriptor) }
            continuation.onTermination = { _ in source.cancel() }
            source.resume()
            continuation.yield(())
        }
        for await _ in changes { await reloadAnnotations() }
    }

    private func reloadAnnotations() async {
        do {
            let notes = try await opened.notes.load()
            guard !Task.isCancelled else { return }
            let equations = equationIDs
            let sections = sectionIDs
            var marks: [String: [Annotation]] = [:]
            for note in notes.notes {
                if let target = Self.destination(for: note.anchor, in: document,
                                                 equationIDs: equations, sectionIDs: sections) {
                    marks[target.row, default: []].append(note)
                }
            }
            if marks != annotationsByAnchor {
                motionText.clear()
                annotationsByAnchor = marks
            }
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    private func showIntelligence(thread: Annotation? = nil, wholeDocument: Bool = false) {
        do {
            let provider = try settings.makeProvider(keychain: keychain)
            self.wholeDocument = wholeDocument
            focusedAsk = thread
            shownAskHistory = thread?.turns ?? []
            engine = IntelligenceEngine(resultsDirectory: opened.directory.appendingPathComponent("intelligence"), provider: provider)
            sheet = .intelligence
        } catch { self.error = error.localizedDescription }
    }

    private func storeAnswer(_ answer: AskAnswer) {
        let turn = TextFoldAnnotations.AskTurn(fields: [
            "q": .string(answer.turn.question), "a": .string(answer.turn.answer), "model": .string(answer.model),
            "lang": .string(language), "at": .string(ISO8601DateFormatter().string(from: .now)),
            "cites": .array(answer.citations.map { .string($0.id.unitID) })
        ])
        var note = focusedAsk ?? Annotation(kind: .ask, anchor: currentAnchor)
        note.turns += [turn]
        focusedAsk = note
        let saved = note
        Task {
            do {
                _ = try await opened.notes.put(saved)
                refreshNotes += 1
            } catch { self.error = error.localizedDescription }
        }
    }

    private func generatedText(_ unit: NativeDocument.Unit, at level: ReadingLevel, in requestedLanguage: String? = nil) -> String? {
        let language = requestedLanguage ?? self.language
        if let translated = reading.translations[language]?[unit.id] {
            switch level {
            case .full: return translated.sentences.map(\.text).joined(separator: " ")
            case .brief:
                let cited = Set((reading.folds[unit.id]?.citations.compactMap { Int($0.id.sentenceID) }) ?? document.evidence(unit))
                return translated.sentences.filter { Int($0.id).map(cited.contains) == true }.map(\.text).joined(separator: " ")
            case .key: return translated.fold?.key ?? translated.sentences.first?.text
            case .takeaway: return translated.fold?.takeaway ?? translated.sentences.first?.text
            case .topic: return translated.fold?.topic ?? translated.sentences.first?.text
            }
        }
        guard language == document.sourceLanguage, let fold = reading.folds[unit.id] else { return nil }
        switch level {
        case .full: return nil
        case .brief: return fold.brief
        case .key: return fold.key
        case .takeaway: return fold.takeaway
        case .topic: return fold.topic
        }
    }

    private func save(_ value: NativeReadingState) {
        let previous = saveTask
        saveTask = Task {
            await previous?.value
            do { try await library.save(value, for: opened.entry.id) }
            catch { self.error = error.localizedDescription }
        }
    }

    private func importNotes(_ result: Result<URL, Error>) async {
        do {
            let url = try result.get()
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            _ = try await opened.notes.importJSON(Data(contentsOf: url))
            refreshNotes += 1
            pane = .notes
        } catch { self.error = error.localizedDescription }
    }

    private func followLink() async {
        guard let incomingLink else { return }
        do {
            if let id = incomingLink.note {
                let notes = try await opened.notes.load()
                guard let note = notes.notes.first(where: { $0.id == id }) else { throw NativeError.missingDocument }
                openNote(note)
            } else if let id = incomingLink.unit {
                jump(id)
            }
        } catch { self.error = error.localizedDescription }
    }

    private func localAsset(_ reference: String) -> Data? {
        guard let bundleID = opened.entry.bundleID, !reference.hasPrefix("data:") else { return nil }
        let desktopName = reference.components(separatedBy: "/").last?
            .replacingOccurrences(of: #"[^\p{L}\p{N}_.-]"#, with: "_", options: .regularExpression) ?? ""
        var candidates: [String] = []
        if !desktopName.isEmpty, desktopName != ".", desktopName != ".." {
            candidates = ["img/" + desktopName, "img/" + desktopName + ".webp"]
        }
        if let decoded = reference.removingPercentEncoding {
            let name = decoded.replacingOccurrences(of: #"^(?:\./|/)+"#, with: "", options: .regularExpression)
            if !name.isEmpty, !name.contains(":"), !name.contains("\\"), !name.contains("?"), !name.contains("#"),
               !name.split(separator: "/").contains(where: { $0 == ".." || $0 == "." }) {
                candidates += [name, "figures/" + name, "assets/" + name]
            }
        }
        let folder = opened.directory.deletingLastPathComponent().appending(path: ".bundles", directoryHint: .isDirectory)
            .appending(path: bundleID, directoryHint: .isDirectory)
            .appending(path: "documents", directoryHint: .isDirectory)
            .appending(path: opened.entry.documentID, directoryHint: .isDirectory)
            .appending(path: "files", directoryHint: .isDirectory)
        for path in candidates {
            let candidate = folder.appending(path: path).resolvingSymlinksInPath()
            if candidate.pathComponents.starts(with: folder.resolvingSymlinksInPath().pathComponents),
               let bytes = try? Data(contentsOf: candidate, options: .mappedIfSafe) {
                return bytes
            }
        }
        return nil
    }

    private func export(_ format: Export) {
        Task {
            do {
                let id = opened.entry.documentID.replacingOccurrences(of: #"[^a-zA-Z0-9._-]"#, with: "-", options: .regularExpression)
                switch format {
                case .rich:
                    exported = NativeExportFile(data: try await library.richExport(opened.entry.id), type: .json, name: id + ".json")
                case .notes:
                    exported = NativeExportFile(data: try await opened.notes.exportJSON(), type: .json, name: id + ".notes.json")
                case .obsidian:
                    let notes = try await opened.notes.load()
                    let out = ObsidianExport.notes(notes, sectionTitles: document.sectionTitles)
                    let markdown = out.markdown.replacingOccurrences(of: "(textfold://open?", with: "(textfold-native://open?")
                    exported = NativeExportFile(data: Data(markdown.utf8),
                                                type: UTType(filenameExtension: "md") ?? .plainText, name: out.filename)
                case .original:
                    guard let url = opened.original else { throw NativeError.missingDocument }
                    exported = NativeExportFile(data: try Data(contentsOf: url),
                                                type: UTType(filenameExtension: url.pathExtension) ?? .data, name: url.lastPathComponent)
                case .desktop:
                    let notes = try await opened.notes.load()
                    let data = try await library.editsExport(opened, notes: notes)
                    exported = NativeExportFile(data: data, type: .json, name: id + ".mobile-edits.json")
                }
                exporting = true
            } catch { self.error = error.localizedDescription }
        }
    }
}

struct NativeExportFile: FileDocument {
    static var readableContentTypes: [UTType] { [.data] }
    let data: Data
    let type: UTType
    let name: String

    init(data: Data, type: UTType, name: String) {
        self.data = data
        self.type = type
        self.name = name
    }

    init(configuration: ReadConfiguration) throws {
        guard let bytes = configuration.file.regularFileContents else { throw NativeError.invalidDocument }
        self.init(data: bytes, type: configuration.contentType, name: configuration.file.filename ?? "document")
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

enum NativeReaderSpacing: String, CaseIterable {
    case compact, standard, wide

    var label: String { rawValue.capitalized }

    var margin: CGFloat {
        switch self {
        case .compact: 12
        case .standard: 22
        case .wide: 32
        }
    }

    var lineSpacing: CGFloat {
        switch self {
        case .compact: 2
        case .standard: 5
        case .wide: 9
        }
    }
}
