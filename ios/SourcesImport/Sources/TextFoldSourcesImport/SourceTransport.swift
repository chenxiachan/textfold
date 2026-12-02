import CoreFoundation
import Foundation

struct SourceResponse: Sendable {
    let url: URL
    let mimeType: String?
    let encoding: String?
    let data: Data
    let isPDF: Bool

    init(url: URL, mimeType: String? = nil, encoding: String? = nil, data: Data, isPDF: Bool = false) {
        self.url = url
        self.mimeType = mimeType
        self.encoding = encoding
        self.data = data
        self.isPDF = isPDF
    }

    var text: String? {
        if let encoding {
            let cfEncoding = CFStringConvertIANACharSetNameToEncoding(encoding as CFString)
            if cfEncoding != kCFStringEncodingInvalidId {
                let raw = CFStringConvertEncodingToNSStringEncoding(cfEncoding)
                if let decoded = String(data: data, encoding: .init(rawValue: raw)) { return decoded }
            }
        }
        return String(data: data, encoding: .utf8)
    }
}

final class SourceTransport: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    static func session(timeout: TimeInterval) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        return URLSession(configuration: config)
    }

    func load(
        _ request: URLRequest, session: URLSession, byteLimit: Int
    ) async throws -> SourceResponse {
        let url = request.url!
        do {
            let (bytes, response) = try await session.bytes(for: request, delegate: self)
            defer { bytes.task.cancel() }
            guard let response = response as? HTTPURLResponse, let final = response.url else {
                throw SourceImportError.invalidResponse(url)
            }
            guard (200...299).contains(response.statusCode) else {
                throw SourceImportError.httpStatus(response.statusCode, final)
            }
            let mimeType = response.mimeType?.lowercased()
            if mimeType == "application/pdf" {
                return SourceResponse(url: final, mimeType: mimeType, data: Data(), isPDF: true)
            }
            let magic = Array("%PDF-".utf8)
            var body = Data()
            for try await byte in bytes {
                if body.count == byteLimit {
                    throw SourceImportError.responseTooLarge(final, limit: byteLimit)
                }
                body.append(byte)
                if body.count == magic.count, body.elementsEqual(magic) {
                    return SourceResponse(url: final, mimeType: mimeType, data: Data(), isPDF: true)
                }
                if body.count.isMultiple(of: 4096) { try Task.checkCancellation() }
            }
            try Task.checkCancellation()
            return SourceResponse(url: final, mimeType: mimeType, encoding: response.textEncodingName, data: body)
        } catch let error as URLError {
            if Task.isCancelled || error.code == .cancelled { throw CancellationError() }
            if error.code == .timedOut { throw SourceImportError.timedOut(url) }
            throw SourceImportError.networkFailure(url, error.code.rawValue)
        }
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        guard let url = request.url, webURL(url.absoluteString) != nil else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust {
            completionHandler(.performDefaultHandling, nil)
        } else {
            completionHandler(.rejectProtectionSpace, nil)
        }
    }
}
