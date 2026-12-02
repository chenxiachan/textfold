import Foundation

public struct ZoteroLibrary: Hashable, Identifiable, Sendable {
    public enum Kind: String, Sendable {
        case personal = "users"
        case group = "groups"
    }

    public let kind: Kind
    public let number: Int
    public let name: String
    public var id: String { "\(kind.rawValue)/\(number)" }
}

public struct ZoteroCollection: Decodable, Hashable, Identifiable, Sendable {
    public let key: String
    private let data: Fields
    public var id: String { key }
    public var name: String { data.name }

    private struct Fields: Decodable, Hashable, Sendable {
        let name: String
    }
}

public struct ZoteroItem: Decodable, Hashable, Identifiable, Sendable {
    public let key: String
    private let data: Fields
    public var id: String { key }
    public var title: String { data.title?.nilIfBlank ?? fileName ?? "Untitled item" }
    public var itemType: String { data.itemType }
    public var parentKey: String? { data.parentItem }
    public var fileName: String? { data.filename?.nilIfBlank }
    public var hasStoredFile: Bool { ["imported_file", "imported_url"].contains(data.linkMode ?? "") }
    public var url: URL? {
        guard let value = data.url?.nilIfBlank, let url = URL(string: value),
              ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
              url.host != nil, url.user == nil, url.password == nil else { return nil }
        return url
    }
    public var citekey: String? {
        if let key = data.citationKey?.nilIfBlank { return key }
        let prefix = "citation key:"
        for line in (data.extra ?? "").split(whereSeparator: \.isNewline) {
            let field = line.trimmingCharacters(in: .whitespaces)
            if field.lowercased().hasPrefix(prefix),
               let key = String(field.dropFirst(prefix.count)).nilIfBlank {
                return key
            }
        }
        return nil
    }

    private struct Fields: Decodable, Hashable, Sendable {
        let itemType: String
        let title: String?
        let parentItem: String?
        let filename: String?
        let linkMode: String?
        let url: String?
        let citationKey: String?
        let extra: String?
    }
}

public struct ZoteroReference: Equatable, Sendable {
    public let libraryID: String
    public let itemKey: String
    public let attachmentKey: String?
    public let title: String
    public let citekey: String?
    public let sourceURL: URL?

    public init(library: ZoteroLibrary, item: ZoteroItem, attachment: ZoteroItem? = nil) {
        libraryID = library.id
        itemKey = item.key
        attachmentKey = attachment?.key ?? (item.itemType == "attachment" ? item.key : nil)
        title = item.title
        citekey = item.citekey
        sourceURL = attachment?.url ?? item.url
    }
}

/// Consume file URLs during the async callback, or copy the file into app-owned storage there.
public enum ZoteroImportSource: Sendable {
    case file(url: URL, fileName: String, reference: ZoteroReference?)
    case link(url: URL, reference: ZoteroReference)
}

extension String {
    var nilIfBlank: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

public enum ZoteroError: LocalizedError, Equatable {
    case missingKey
    case invalidKey
    case forbidden
    case unavailableFile
    case unsupportedArchive
    case invalidResponse
    case unsafeRedirect
    case throttled
    case server(Int)
    case keychain(Int32)
    case fileAccess

    public var errorDescription: String? {
        switch self {
        case .missingKey: return "Enter a dedicated Zotero API key to connect."
        case .invalidKey: return "Zotero rejected this key. Create a new read-only API key and reconnect."
        case .forbidden: return "This key cannot read the selected library or file. Check its personal or group library permissions in Zotero."
        case .unavailableFile: return "Zotero has no downloadable copy. Sync the attachment in Zotero or export it and import it from Files."
        case .unsupportedArchive: return "Zotero returned an archived snapshot. Use the item link or extract the document and import it from Files."
        case .invalidResponse: return "Zotero returned an unexpected response. Try again or import from Files."
        case .unsafeRedirect: return "Zotero returned an unexpected download address. Import the file from Files instead."
        case .throttled: return "Zotero asked TextFold to wait. Try again shortly."
        case .server(let code): return "Zotero returned HTTP \(code). Try again or import from Files."
        case .keychain(let code): return "TextFold could not access the saved Zotero key (\(code)). Check Keychain access and try again."
        case .fileAccess: return "TextFold could not access the selected file. Make it available locally in Files and select it again."
        }
    }
}
