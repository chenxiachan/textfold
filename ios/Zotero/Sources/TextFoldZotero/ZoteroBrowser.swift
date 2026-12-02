import SwiftUI
import UniformTypeIdentifiers

/// Present this view as a sheet or an import screen. It owns its navigation stack.
public struct ZoteroBrowser: View {
    public typealias ImportHandler = @MainActor @Sendable (ZoteroImportSource) async throws -> Void

    private enum Route: Hashable {
        case library(ZoteroLibrary, ZoteroCollection?)
        case item(ZoteroLibrary, ZoteroItem)
    }

    private let keychain: ZoteroKeychain
    private let onImport: ImportHandler
    @State private var path: [Route] = []
    @State private var client: ZoteroClient?
    @State private var libraries: [ZoteroLibrary] = []
    @State private var key = ""
    @State private var rememberKey = false
    @State private var choosingFile = false
    @State private var connecting = false
    @State private var localFile: URL?
    @State private var message: String?

    public init(
        keychainService: String = (Bundle.main.bundleIdentifier ?? "TextFold") + ".zotero",
        onImport: @escaping ImportHandler
    ) {
        keychain = ZoteroKeychain(service: keychainService)
        self.onImport = onImport
    }

    public var body: some View {
        NavigationStack(path: $path) {
            List {
                if client != nil {
                    Section("Libraries") {
                        ForEach(libraries) { library in
                            NavigationLink(library.name, value: Route.library(library, nil))
                        }
                        if libraries.isEmpty {
                            Text("This key has no readable libraries. Check its permissions in Zotero.")
                        }
                    }
                    Button("Disconnect and Forget Key", role: .destructive) {
                        client = nil
                        path = []
                        libraries = []
                        do { try keychain.forget() }
                        catch { message = error.localizedDescription }
                    }
                } else {
                    Section("Zotero Web Library") {
                        Text("Create a dedicated read-only Zotero API key with access to the libraries you want to browse.")
                        Link("Create a Zotero API Key", destination: URL(string: "https://www.zotero.org/settings/keys/new")!)
                        SecureField("Zotero API Key", text: $key)
                            .autocorrectionDisabled()
                        Toggle("Save in Keychain", isOn: $rememberKey)
                        Button("Connect") { connecting = true }
                            .disabled(key.nilIfBlank == nil)
                        Button("Connect Using Saved Key") {
                            do {
                                guard let saved = try keychain.read() else {
                                    message = "There is no saved Zotero key. Enter a key to connect."
                                    return
                                }
                                key = saved
                                rememberKey = false
                                connecting = true
                            } catch { message = error.localizedDescription }
                        }
                        Button("Forget Saved Key") {
                            do { try keychain.forget() }
                            catch { message = error.localizedDescription }
                        }
                        if connecting { ProgressView("Connecting to Zotero…") }
                    }
                    .disabled(connecting)
                }
                Section("Local Import") {
                    Text("Export a document from Zotero or another app to Files, then select it here.")
                    Button("Import from Files") { choosingFile = true }
                        .disabled(localFile != nil)
                    if localFile != nil { ProgressView("Importing…") }
                }
                if let message { Text(message).foregroundStyle(.secondary) }
            }
            .navigationTitle("Import from Zotero")
            .navigationDestination(for: Route.self) { route in
                if let client {
                    switch route {
                    case let .library(library, collection):
                        LibraryContents(client: client, library: library, collection: collection)
                    case let .item(library, item):
                        ItemContents(client: client, library: library, item: item, onImport: onImport)
                    }
                }
            }
            .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.item]) { result in
                switch result {
                case .success(let url): localFile = url
                case .failure(let error): message = error.localizedDescription
                }
            }
            .task(id: connecting) {
                guard connecting else { return }
                defer {
                    key = ""
                    rememberKey = false
                    connecting = false
                }
                message = nil
                do {
                    let newClient = try ZoteroClient(apiKey: key)
                    let newLibraries = try await newClient.libraries()
                    try Task.checkCancellation()
                    if rememberKey {
                        do { try keychain.save(key.trimmingCharacters(in: .whitespacesAndNewlines)) }
                        catch { message = error.localizedDescription }
                    }
                    libraries = newLibraries
                    client = newClient
                } catch {
                    if !Task.isCancelled { message = error.localizedDescription }
                }
            }
            .task(id: localFile) {
                guard let url = localFile else { return }
                defer { localFile = nil }
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                message = nil
                do {
                    guard scoped || FileManager.default.isReadableFile(atPath: url.path) else {
                        throw ZoteroError.fileAccess
                    }
                    try await onImport(.file(url: url, fileName: url.lastPathComponent, reference: nil))
                    if !Task.isCancelled { message = "File imported." }
                } catch {
                    if !Task.isCancelled { message = error.localizedDescription }
                }
            }
        }
    }

    private struct LibraryContents: View {
        let client: ZoteroClient
        let library: ZoteroLibrary
        let collection: ZoteroCollection?
        @State private var collections: [ZoteroCollection] = []
        @State private var items: [ZoteroItem] = []
        @State private var next: URL?
        @State private var loaded = false
        @State private var loading = false
        @State private var message: String?
        @State private var pageRequest = 0
        @State private var completedRequest: Int?

        var body: some View {
            List {
                if !collections.isEmpty {
                    Section("Collections") {
                        ForEach(collections) { child in
                            NavigationLink(child.name, value: Route.library(library, child))
                        }
                    }
                }
                Section("Items") {
                    ForEach(items) { item in
                        NavigationLink(item.title, value: Route.item(library, item))
                    }
                    if loaded && items.isEmpty { Text("No items in this view.") }
                    if loading { ProgressView("Loading…") }
                    if let message { Text(message).foregroundStyle(.secondary) }
                    if !loading && (next != nil || message != nil) {
                        Button(message == nil ? "Load More Items" : "Retry") { pageRequest += 1 }
                    }
                }
            }
            .navigationTitle(collection?.name ?? library.name)
            .task(id: pageRequest) {
                let request = pageRequest
                guard completedRequest != request else { return }
                await load()
                if !Task.isCancelled { completedRequest = request }
            }
        }

        private func load() async {
            loading = true
            defer { loading = false }
            message = nil
            do {
                let children = loaded ? collections : try await client.collections(in: library, parent: collection)
                let page = try await client.items(in: library, collection: collection, continuingAt: next)
                try Task.checkCancellation()
                var knownKeys = Set(items.map(\.key))
                collections = children
                items += page.items.filter { knownKeys.insert($0.key).inserted }
                next = page.next
                loaded = true
            } catch {
                if !Task.isCancelled { message = error.localizedDescription }
            }
        }
    }

    private struct ItemContents: View {
        enum Action: Equatable {
            case file(ZoteroItem)
            case link(ZoteroItem?)
        }

        let client: ZoteroClient
        let library: ZoteroLibrary
        let item: ZoteroItem
        let onImport: ImportHandler
        @State private var attachments: [ZoteroItem]?
        @State private var request = 0
        @State private var loadError: String?
        @State private var action: Action?
        @State private var message: String?

        init(client: ZoteroClient, library: ZoteroLibrary, item: ZoteroItem, onImport: @escaping ImportHandler) {
            self.client = client
            self.library = library
            self.item = item
            self.onImport = onImport
        }

        var body: some View {
            List {
                Section("Item") {
                    Text(item.title)
                    if let citekey = item.citekey { Text(citekey) }
                    if item.url != nil {
                        Button("Import Item Link") { action = .link(nil) }
                            .disabled(action != nil)
                    }
                }
                Section("Attachments") {
                    if let attachments {
                        ForEach(attachments) { attachment in
                            VStack(alignment: .leading) {
                                Text(attachment.title)
                                if attachment.hasStoredFile {
                                    Button("Import File") { action = .file(attachment) }
                                }
                                if attachment.key != item.key && attachment.url != nil {
                                    Button("Import Attachment Link") { action = .link(attachment) }
                                }
                                if !attachment.hasStoredFile && attachment.url == nil {
                                    Text("This file is linked to a local device. Export it and use Import from Files.")
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .buttonStyle(.borderless)
                            .disabled(action != nil)
                        }
                        if attachments.isEmpty {
                            Text("No attachments. Use the item link if available, or export a copy and import it from Files.")
                        }
                    } else if let loadError {
                        Text(loadError).foregroundStyle(.secondary)
                        Button("Retry Attachments") { request += 1 }
                    } else {
                        ProgressView("Loading attachments…")
                    }
                    if action != nil { ProgressView("Importing…") }
                    if let message { Text(message).foregroundStyle(.secondary) }
                }
            }
            .navigationTitle("Zotero Item")
            .task(id: request) {
                guard attachments == nil else { return }
                loadError = nil
                do {
                    let children = item.itemType == "attachment" ? [item] : try await client.attachments(for: item, in: library)
                    try Task.checkCancellation()
                    attachments = children
                } catch {
                    if !Task.isCancelled { loadError = error.localizedDescription }
                }
            }
            .task(id: action) {
                guard let action else { return }
                defer { self.action = nil }
                message = nil
                do {
                    switch action {
                    case .file(let attachment):
                        try await client.importAttachment(attachment, of: item, in: library, onImport: onImport)
                    case .link(let attachment):
                        let reference = ZoteroReference(library: library, item: item, attachment: attachment)
                        guard let url = reference.sourceURL else { throw ZoteroError.invalidResponse }
                        try await onImport(.link(url: url, reference: reference))
                    }
                    if !Task.isCancelled { message = "Imported." }
                } catch {
                    if !Task.isCancelled { message = error.localizedDescription }
                }
            }
        }
    }
}
