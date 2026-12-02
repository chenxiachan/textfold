import SwiftUI

public struct AnnotationsList: View {
    private let store: NotesStore
    private let newAnchor: NoteAnchor?
    private let onOpen: (Annotation) -> Void
    @State private var notes: [Annotation] = []
    @State private var draft: Draft?
    @State private var removal: Annotation?
    @State private var error: String?

    public init(store: NotesStore, newAnchor: NoteAnchor? = nil, onOpen: @escaping (Annotation) -> Void) {
        self.store = store
        self.newAnchor = newAnchor
        self.onOpen = onOpen
    }

    public var body: some View {
        List {
            if let error {
                Section {
                    Text(error).foregroundStyle(.secondary)
                    Button("Reload notes") { Task { await reload() } }
                }
            }
            if notes.isEmpty, error == nil {
                Text("No annotations yet").foregroundStyle(.secondary)
            }
            ForEach(notes) { note in
                HStack {
                    Button { onOpen(note) } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(label(for: note)).lineLimit(2)
                            if note.anchor.lost != nil {
                                Label("Passage unavailable", systemImage: "link.badge.plus")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                    Button { draft = .existing(note) } label: {
                        Image(systemName: "square.and.pencil").padding(8)
                    }
                    .accessibilityLabel("Edit annotation")
                    .buttonStyle(.borderless)
                }
                .swipeActions(allowsFullSwipe: false) {
                    Button(role: .destructive) { removal = note } label: { Label("Delete", systemImage: "trash") }
                }
                .contextMenu {
                    Button(role: .destructive) { removal = note } label: { Label("Delete", systemImage: "trash") }
                }
            }
        }
        .navigationTitle("Annotations")
        .toolbar {
            if let newAnchor {
                Button { draft = .new(newAnchor) } label: { Label("Add note", systemImage: "plus") }
            }
        }
        .task(id: store.fileURL) { await reload() }
        .refreshable { await reload() }
        .sheet(item: $draft) { item in
            NavigationStack {
                switch item {
                case .existing(let note):
                    AnnotationEditor(store: store, editing: note) { notes = $0.notes }
                case .new(let anchor):
                    AnnotationEditor(store: store, adding: anchor) { notes = $0.notes }
                }
            }
        }
        .confirmationDialog("Delete annotation?", isPresented: Binding(
            get: { removal != nil },
            set: { if !$0 { removal = nil } }
        ), presenting: removal) { note in
            Button("Delete annotation", role: .destructive) {
                Task {
                    do {
                        notes = try await store.remove(id: note.id).notes
                        error = nil
                    } catch {
                        self.error = "Couldn’t delete the annotation. \(error.localizedDescription)"
                    }
                }
            }
        }
    }

    private func reload() async {
        do {
            let document = try await store.load()
            guard !Task.isCancelled else { return }
            notes = document.notes
            error = nil
        } catch {
            guard !Task.isCancelled else { return }
            self.error = "Couldn’t load the annotations. \(error.localizedDescription)"
        }
    }

    private func label(for note: Annotation) -> String {
        let candidates = [note.text, note.turns.first?.question ?? "", note.anchor.shown?.exact ?? note.anchor.quote.exact]
        return candidates.first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? "Whole document"
    }

    private enum Draft: Identifiable {
        case existing(Annotation), new(NoteAnchor)
        var id: String {
            switch self {
            case .existing(let note): return note.id
            case .new: return "new"
            }
        }
    }
}

public struct AnnotationEditor: View {
    private let store: NotesStore
    private let note: Annotation
    private let isNew: Bool
    private let onSave: (NotesDocument) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text: String
    @State private var shade: Int
    @State private var saving = false
    @State private var error: String?

    public init(store: NotesStore, editing note: Annotation, onSave: @escaping (NotesDocument) -> Void = { _ in }) {
        self.init(store: store, note: note, isNew: false, onSave: onSave)
    }

    public init(store: NotesStore, adding anchor: NoteAnchor, onSave: @escaping (NotesDocument) -> Void = { _ in }) {
        self.init(store: store, note: Annotation(kind: .note, anchor: anchor), isNew: true, onSave: onSave)
    }

    private init(store: NotesStore, note: Annotation, isNew: Bool, onSave: @escaping (NotesDocument) -> Void) {
        self.store = store
        self.note = note
        self.isNew = isNew
        self.onSave = onSave
        _text = State(initialValue: note.text)
        _shade = State(initialValue: note.shade)
    }

    public var body: some View {
        Form {
            let quote = note.anchor.shown?.exact ?? note.anchor.quote.exact
            if !quote.isEmpty || note.anchor.lost != nil {
                Section("Passage") {
                    if !quote.isEmpty { Text(verbatim: quote).textSelection(.enabled) }
                    if note.anchor.lost != nil {
                        Text("This passage could not be found after the document changed.")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Section("Note") {
                TextEditor(text: $text)
                    .frame(minHeight: 110)
                    .accessibilityLabel("Note text")
                if note.kind != .ask {
                    Picker("Shade", selection: $shade) {
                        Text("Light").tag(1)
                        Text("Normal").tag(2)
                        Text("Deep").tag(3)
                    }
                }
            }
            if !note.turns.isEmpty {
                Section("Conversation") {
                    ForEach(Array(note.turns.enumerated()), id: \.offset) { _, turn in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(verbatim: turn.question).font(.headline)
                            switch turn.status {
                            case .pending: Text("Answer in progress").foregroundStyle(.secondary)
                            case .failed(let message): Text(verbatim: message).foregroundStyle(.secondary)
                            case .answered: Text(verbatim: turn.answer).textSelection(.enabled)
                            case .unanswered: Text("No answer").foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            if let error {
                Text(error).foregroundStyle(.red)
            }
        }
        .navigationTitle(isNew ? "Add note" : "Edit annotation")
        .interactiveDismissDisabled(saving)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }.disabled(saving)
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { Task { await save() } }
                    .disabled(saving || (isNew && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
            }
        }
    }

    private func save() async {
        guard !saving else { return }
        saving = true
        defer { saving = false }
        let body = text
        let selectedShade = shade
        let changedText = body != note.text
        let changedShade = selectedShade != note.shade
        do {
            let saved: NotesDocument
            if isNew {
                var created = note
                created.text = body
                created.shade = selectedShade
                saved = try await store.put(created)
            } else {
                saved = try await store.updateNote(id: note.id) { current in
                    if changedText { current.text = body }
                    if changedShade { current.shade = selectedShade }
                }
            }
            onSave(saved)
            dismiss()
        } catch {
            self.error = "Couldn’t save the annotation. \(error.localizedDescription)"
        }
    }
}
