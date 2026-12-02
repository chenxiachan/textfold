import Foundation
import Testing
@testable import TextFoldIntelligence

@Test(arguments: [
    "http://models.example.invalid/chat",
    "https://user:password@models.example.invalid/chat",
    "https://models.example.invalid/chat?key=secret",
    "https://models.example.invalid/chat#fragment",
    "https:///chat",
])
func rejectsInsecureOrCredentialBearingURL(endpoint: String) {
    #expect(throws: IntelligenceError.invalidEndpoint) {
        try HTTPSModelConfiguration(endpoint: endpoint, model: "test-model")
    }
}

@Test func postsAnOpenAIChatRequestToTheSelectedHTTPSProvider() async throws {
    let provider = try model(path: "chat")
    let data = try await provider.generate(fixtureRequest)
    #expect(String(decoding: data, as: UTF8.self) == #"{"answered":false,"answer":"The source does not say.","evidence":[]}"#)
}

@Test func rejectsThrottledIncompleteAndRedirectedHTTPSResponses() async throws {
    let rateLimited = try model(path: "rate-limited")
    await #expect(throws: IntelligenceError.providerHTTP(429)) {
        try await rateLimited.generate(fixtureRequest)
    }
    let truncated = try model(path: "truncated")
    await #expect(throws: IntelligenceError.invalidResponse) {
        try await truncated.generate(fixtureRequest)
    }
    let redirect = try model(path: "redirect")
    await #expect(throws: IntelligenceError.providerHTTP(307)) {
        try await redirect.generate(fixtureRequest)
    }
}

private let fixtureRequest = ModelRequest(operation: .ask, inputJSON: #"{"question":"Where were they?"}"#)

private func model(path: String) throws -> HTTPSModelProvider {
    let configuration = try HTTPSModelConfiguration(
        endpoint: "https://models.example.invalid/v1/\(path)", model: "test-model"
    )
    let policy = URLSessionConfiguration.ephemeral
    policy.protocolClasses = [FixtureHTTPSProtocol.self]
    policy.timeoutIntervalForRequest = 3
    let session = URLSession(configuration: policy, delegate: NoRedirects(), delegateQueue: nil)
    return HTTPSModelProvider(configuration: configuration, session: session) { "fixture-key" }
}

private final class FixtureHTTPSProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "models.example.invalid" || request.url?.host == "other.example.invalid"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, url.host == "models.example.invalid" else {
            Issue.record("The request followed a redirect to another host.")
            client?.urlProtocol(self, didFailWithError: URLError(.redirectToNonExistentLocation))
            return
        }
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-key")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")

        switch url.lastPathComponent {
        case "chat":
            let content = body()
            #expect(content.contains("test-model"))
            #expect(content.contains("system"))
            #expect(content.contains("Where were they?"))
            #expect(!content.contains("fixture-key"))
            reply(status: 200, body: #"{"choices":[{"message":{"content":"{\"answered\":false,\"answer\":\"The source does not say.\",\"evidence\":[]}"},"finish_reason":"stop"}]}"#)
        case "rate-limited":
            reply(status: 429, body: "Slow down")
        case "truncated":
            reply(status: 200, body: #"{"choices":[{"message":{"content":"{\"answer\":"},"finish_reason":"length"}]}"#)
        case "redirect":
            let destination = URL(string: "https://other.example.invalid/chat")!
            let response = HTTPURLResponse(
                url: url, statusCode: 307, httpVersion: "HTTP/1.1", headerFields: ["Location": destination.absoluteString]
            )!
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: destination), redirectResponse: response)
            reply(status: 307, body: "")
        default:
            Issue.record("Unexpected provider path.")
            reply(status: 500, body: "")
        }
    }

    override func stopLoading() {}

    private func body() -> String {
        if let data = request.httpBody { return String(decoding: data, as: UTF8.self) }
        guard let stream = request.httpBodyStream else { return "" }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 1024)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            data.append(contentsOf: buffer.prefix(count))
        }
        return String(decoding: data, as: UTF8.self)
    }

    private func reply(status: Int, body: String) {
        let response = HTTPURLResponse(
            url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
