import Foundation

public struct ZoteroItemPage: Sendable {
    public let items: [ZoteroItem]
    public let next: URL?
}

public actor ZoteroClient {
    private static let host = "api.zotero.org"
    private let key: String
    private let transport: any ZoteroTransport
    private var backoffUntil = Date.distantPast

    public init(apiKey: String) throws {
        try self.init(apiKey: apiKey, transport: ZoteroURLSessionTransport())
    }

    init(apiKey: String, transport: any ZoteroTransport) throws {
        guard let key = apiKey.nilIfBlank else { throw ZoteroError.missingKey }
        guard key.utf8.allSatisfy({ (33...126).contains($0) }) else { throw ZoteroError.invalidKey }
        self.key = key
        self.transport = transport
    }

    public func libraries() async throws -> [ZoteroLibrary] {
        struct KeyInfo: Decodable {
            struct Access: Decodable {
                struct User: Decodable { let library: Bool? }
                let user: User?
            }
            let userID: Int
            let access: Access
        }
        struct Group: Decodable {
            struct Fields: Decodable { let name: String }
            let id: Int
            let data: Fields
        }

        let (data, response) = try await get(apiURL("/keys/current"))
        if response.statusCode == 403 || response.statusCode == 404 { throw ZoteroError.invalidKey }
        try check(response)
        let info = try decode(KeyInfo.self, from: data)
        guard info.userID > 0 else { throw ZoteroError.invalidResponse }

        let groups: [Group] = try await all("/users/\(info.userID)/groups")
        var libraries = groups.map { ZoteroLibrary(kind: .group, number: $0.id, name: $0.data.name) }
        if info.access.user?.library == true {
            libraries.insert(ZoteroLibrary(kind: .personal, number: info.userID, name: "Personal Library"), at: 0)
        }
        return libraries
    }

    public func collections(in library: ZoteroLibrary, parent: ZoteroCollection? = nil) async throws -> [ZoteroCollection] {
        let path = try parent.map { "/collections/\(try itemKey($0.key))/collections" } ?? "/collections/top"
        return try await all("/\(library.id)\(path)")
    }

    public func items(
        in library: ZoteroLibrary, collection: ZoteroCollection? = nil, continuingAt cursor: URL? = nil
    ) async throws -> ZoteroItemPage {
        let scope = try collection.map { "/collections/\(try itemKey($0.key))" } ?? ""
        let path = "/\(library.id)\(scope)/items/top"
        let (items, next): ([ZoteroItem], URL?) = try await page(path, cursor: cursor)
        return ZoteroItemPage(items: items, next: next)
    }

    public func attachments(for item: ZoteroItem, in library: ZoteroLibrary) async throws -> [ZoteroItem] {
        let children: [ZoteroItem] = try await all("/\(library.id)/items/\(try itemKey(item.key))/children")
        return children.filter { $0.itemType == "attachment" && $0.parentKey == item.key }
    }

    public func importAttachment(
        _ attachment: ZoteroItem, of item: ZoteroItem, in library: ZoteroLibrary,
        onImport: @Sendable (ZoteroImportSource) async throws -> Void
    ) async throws {
        guard attachment.itemType == "attachment", attachment.hasStoredFile,
              attachment.key == item.key || attachment.parentKey == item.key else {
            throw ZoteroError.unavailableFile
        }
        try checkBackoff()
        let url = apiURL("/\(library.id)/items/\(try itemKey(attachment.key))/file")
        var request = authorized(url)
        for _ in 0..<6 {
            try Task.checkCancellation()
            let (file, response) = try await transport.download(for: request)
            defer { try? FileManager.default.removeItem(at: file) }
            if isAPI(request.url) { recordBackoff(response) }
            if response.value(forHTTPHeaderField: "Zotero-File-Compressed")?.lowercased() == "yes" {
                throw ZoteroError.unsupportedArchive
            }
            if [301, 302, 303, 307, 308].contains(response.statusCode) {
                guard let location = response.value(forHTTPHeaderField: "Location"),
                      let target = URL(string: location, relativeTo: request.url)?.absoluteURL,
                      target.scheme?.lowercased() == "https", target.host != nil,
                      target.user == nil, target.password == nil else { throw ZoteroError.unsafeRedirect }
                request = URLRequest(url: target)
                continue
            }
            if response.statusCode == 404 || response.statusCode == 410 { throw ZoteroError.unavailableFile }
            try check(response)
            let mimeType = response.mimeType?.lowercased()
            if mimeType == "application/zip" || mimeType == "application/x-zip-compressed" {
                throw ZoteroError.unsupportedArchive
            }
            guard let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 0 else {
                throw ZoteroError.unavailableFile
            }
            let fileName = attachment.fileName ?? response.suggestedFilename ?? attachment.key
            let basename = fileName.replacingOccurrences(of: "\\", with: "/").components(separatedBy: "/").last
            guard let basename, !basename.isEmpty, basename != ".", basename != ".." else {
                throw ZoteroError.invalidResponse
            }
            try Task.checkCancellation()
            try await onImport(.file(
                url: file, fileName: basename, reference: ZoteroReference(library: library, item: item, attachment: attachment)
            ))
            return
        }
        throw ZoteroError.unsafeRedirect
    }

    private func all<T: Decodable>(_ path: String) async throws -> [T] {
        var result: [T] = []
        var cursor: URL?
        var seen: Set<URL> = []
        repeat {
            let (values, next): ([T], URL?) = try await page(path, cursor: cursor)
            result.append(contentsOf: values)
            if let next, !seen.insert(next).inserted { throw ZoteroError.invalidResponse }
            cursor = next
        } while cursor != nil
        return result
    }

    private func page<T: Decodable>(_ path: String, cursor: URL?) async throws -> ([T], URL?) {
        let url = cursor ?? apiURL(path, query: "limit=50")
        guard isAPI(url), url.path == path else { throw ZoteroError.invalidResponse }
        let (data, response) = try await get(url)
        try check(response)
        let next = try nextURL(in: response, relativeTo: url)
        guard next.map({ isAPI($0) && $0.path == path && $0 != url }) ?? true else {
            throw ZoteroError.invalidResponse
        }
        return (try decode([T].self, from: data), next)
    }

    private func nextURL(in response: HTTPURLResponse, relativeTo url: URL) throws -> URL? {
        let header = response.value(forHTTPHeaderField: "Link") ?? ""
        let expression = #"<([^>]+)>[^<]*?;\s*rel\s*=\s*(?:"next"|next)(?=\s*(?:[,;]|$))"#
        let regex = try NSRegularExpression(pattern: expression)
        guard let match = regex.firstMatch(in: header, range: NSRange(header.startIndex..., in: header)),
              let range = Range(match.range(at: 1), in: header) else { return nil }
        guard let next = URL(string: String(header[range]), relativeTo: url)?.absoluteURL else {
            throw ZoteroError.invalidResponse
        }
        return next
    }

    private func get(_ url: URL) async throws -> (Data, HTTPURLResponse) {
        try Task.checkCancellation()
        try checkBackoff()
        let (data, response) = try await transport.data(for: authorized(url))
        recordBackoff(response)
        return (data, response)
    }

    private func authorized(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue(key, forHTTPHeaderField: "Zotero-API-Key")
        request.setValue("3", forHTTPHeaderField: "Zotero-API-Version")
        return request
    }

    private func checkBackoff() throws {
        if Date() < backoffUntil { throw ZoteroError.throttled }
    }

    private func recordBackoff(_ response: HTTPURLResponse) {
        for header in ["Backoff", "Retry-After"] {
            if let value = response.value(forHTTPHeaderField: header), let seconds = Int(value), seconds > 0 {
                backoffUntil = max(backoffUntil, Date().addingTimeInterval(TimeInterval(seconds)))
            }
        }
    }

    private func check(_ response: HTTPURLResponse) throws {
        switch response.statusCode {
        case 200: return
        case 401: throw ZoteroError.invalidKey
        case 403: throw ZoteroError.forbidden
        case 429: throw ZoteroError.throttled
        default: throw ZoteroError.server(response.statusCode)
        }
    }

    private func apiURL(_ path: String, query: String? = nil) -> URL {
        var components = URLComponents()
        components.scheme = "https"
        components.host = Self.host
        components.path = path
        components.query = query
        return components.url!
    }

    private func isAPI(_ url: URL?) -> Bool {
        url?.scheme?.lowercased() == "https" && url?.host?.lowercased() == Self.host
            && (url?.port == nil || url?.port == 443) && url?.user == nil && url?.password == nil && url?.fragment == nil
    }

    private func itemKey(_ key: String) throws -> String {
        guard key.utf8.count == 8, key.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) }) else {
            throw ZoteroError.invalidResponse
        }
        return key
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do { return try JSONDecoder().decode(type, from: data) }
        catch { throw ZoteroError.invalidResponse }
    }
}
