import Foundation
import Security

public struct ModelSettings: Codable, Equatable, Sendable {
    public enum Mode: String, CaseIterable, Codable, Sendable {
        case off, apple, https
    }

    public var mode: Mode
    public var endpoint: String
    public var model: String

    public init(mode: Mode = .off, endpoint: String = "", model: String = "") {
        self.mode = mode
        self.endpoint = endpoint
        self.model = model
    }

    public func makeProvider(keychain: ProviderKeychain) throws -> (any ModelProvider)? {
        switch mode {
        case .off: nil
        case .apple: AppleModelProvider()
        case .https: try HTTPSModelProvider(configuration: httpsConfiguration(), keychain: keychain)
        }
    }

    public func httpsConfiguration() throws -> HTTPSModelConfiguration {
        try HTTPSModelConfiguration(endpoint: endpoint, model: model)
    }
}

public struct HTTPSModelConfiguration: Equatable, Sendable {
    public let endpoint: URL
    public let model: String

    public init(endpoint: String, model: String) throws {
        guard var parts = URLComponents(string: endpoint.trimmed),
              parts.scheme?.lowercased() == "https", let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil else {
            throw IntelligenceError.invalidEndpoint
        }
        parts.scheme = "https"
        parts.host = host.lowercased()
        guard let url = parts.url else { throw IntelligenceError.invalidEndpoint }
        guard !model.trimmed.isEmpty else { throw IntelligenceError.missingModelName }

        self.endpoint = url
        self.model = model.trimmed
    }
}

public struct ProviderKeychain: Sendable {
    private let service: String

    public init(service: String) {
        self.service = service
    }

    public func hasKey(for configuration: HTTPSModelConfiguration) throws -> Bool {
        try key(for: configuration) != nil
    }

    public func saveKey(_ key: String, for configuration: HTTPSModelConfiguration) throws {
        try validateKey(key)
        let item = query(for: configuration)
        let data = Data(key.utf8)
        let status = SecItemUpdate(item as CFDictionary, [kSecValueData: data] as CFDictionary)
        if status == errSecItemNotFound {
            var newItem = item
            newItem[kSecValueData as String] = data
            newItem[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            let added = SecItemAdd(newItem as CFDictionary, nil)
            if added == errSecDuplicateItem {
                try check(SecItemUpdate(item as CFDictionary, [kSecValueData: data] as CFDictionary))
            } else {
                try check(added)
            }
        } else {
            try check(status)
        }
    }

    public func removeKey(for configuration: HTTPSModelConfiguration) throws {
        let status = SecItemDelete(query(for: configuration) as CFDictionary)
        if status != errSecItemNotFound { try check(status) }
    }

    fileprivate func key(for configuration: HTTPSModelConfiguration) throws -> String? {
        var item = query(for: configuration)
        item[kSecReturnData as String] = true
        item[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(item as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        try check(status)
        guard let data = result as? Data, let key = String(data: data, encoding: .utf8) else {
            throw IntelligenceError.invalidKey
        }
        return key
    }

    private func query(for configuration: HTTPSModelConfiguration) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: configuration.endpoint.absoluteString,
        ]
    }

    private func check(_ status: OSStatus) throws {
        guard status == errSecSuccess else { throw IntelligenceError.keychain(status) }
    }
}

private func validateKey(_ key: String) throws {
    guard !key.isEmpty, key.utf8.allSatisfy({ (33...126).contains($0) }) else {
        throw IntelligenceError.invalidKey
    }
}

public struct HTTPSModelProvider: ModelProvider {
    public var id: String { "https \(configuration.endpoint.absoluteString) \(configuration.model)" }
    public var name: String { configuration.model }

    private let configuration: HTTPSModelConfiguration
    private let credential: @Sendable () throws -> String?
    private let session: URLSession

    public init(configuration: HTTPSModelConfiguration, keychain: ProviderKeychain) {
        let policy = URLSessionConfiguration.ephemeral
        policy.httpCookieStorage = nil
        policy.urlCredentialStorage = nil
        policy.urlCache = nil
        policy.timeoutIntervalForRequest = 60
        policy.timeoutIntervalForResource = 120
        let session = URLSession(configuration: policy, delegate: NoRedirects(), delegateQueue: nil)
        self.init(configuration: configuration, session: session) {
            try keychain.key(for: configuration)
        }
    }

    init(
        configuration: HTTPSModelConfiguration, session: URLSession,
        credential: @escaping @Sendable () throws -> String?
    ) {
        self.configuration = configuration
        self.credential = credential
        self.session = session
    }

    public func generate(_ request: ModelRequest) async throws -> Data {
        var http = URLRequest(url: configuration.endpoint)
        http.httpMethod = "POST"
        http.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let key = try credential() {
            try validateKey(key)
            http.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        }
        http.httpBody = try JSONEncoder().encode(ChatRequest(
            model: configuration.model,
            messages: [
                .init(role: "system", content: request.responseInstructions),
                .init(role: "user", content: request.inputJSON),
            ]
        ))

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: http)
        } catch {
            try Task.checkCancellation()
            throw IntelligenceError.connectionFailed
        }
        guard let httpResponse = response as? HTTPURLResponse else {
            throw IntelligenceError.invalidHTTPResponse
        }
        guard (200..<300).contains(httpResponse.statusCode) else {
            throw IntelligenceError.providerHTTP(httpResponse.statusCode)
        }
        guard let choice = try? JSONDecoder().decode(ChatResponse.self, from: data).choices.first,
              let content = choice.message.content else {
            throw IntelligenceError.invalidHTTPResponse
        }
        guard choice.finishReason == nil || choice.finishReason == "stop" else {
            throw IntelligenceError.invalidResponse
        }
        return Data(content.utf8)
    }
}

final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

private struct ChatRequest: Encodable {
    struct Message: Encodable {
        let role: String
        let content: String
    }
    let model: String
    let messages: [Message]
}

private struct ChatResponse: Decodable {
    struct Choice: Decodable {
        struct Message: Decodable {
            let content: String?
        }
        let message: Message
        let finishReason: String?

        enum CodingKeys: String, CodingKey {
            case message
            case finishReason = "finish_reason"
        }
    }

    let choices: [Choice]
}
