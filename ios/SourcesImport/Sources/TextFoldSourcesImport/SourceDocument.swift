import Foundation

public struct SourceDocument: Codable, Equatable, Sendable {
    /// Canonical URL for the original input. A DOI stays a DOI after resolution.
    public let inputURL: URL
    public let inputKind: SourceKind
    public let provenance: SourceProvenance
    public let title: String
    public let content: String
    public let format: Format
    public let coverage: Coverage
    public let pdfURL: URL?
    public let bibliography: [SourceCitation]
    public let figures: [SourceFigure]

    public enum Format: String, Codable, Sendable { case markdown, text }
    public enum Coverage: String, Codable, Sendable { case fullText, abstract, pdfOnly }
}

public struct SourceProvenance: Codable, Equatable, Sendable {
    public let kind: SourceKind
    public let identifier: String?
    /// Human-facing source URL after source-specific resolution.
    public let pageURL: URL
    /// URL of the response that supplied the content, after redirects.
    public let fetchedURL: URL
    /// Base URLs for any relative links or images in the original content.
    public let linkBaseURL: URL
    public let imageBaseURL: URL
    public let repositoryReadmePath: String?
    public let revision: String?
    public let authors: [String]
    public let publicationDate: String?
    public let doi: String?
    public let licenseURL: URL?
    public let language: String?

    /// Resolves an HTTP(S) destination as it appears in the imported content.
    public func resolveURL(_ destination: String, image: Bool = false) -> URL? {
        let value = destination.trimmed
        let base = image ? imageBaseURL : linkBaseURL
        guard let path = repositoryReadmePath, value.hasPrefix("/"), !value.hasPrefix("//") else {
            return webURL(value, relativeTo: base)
        }

        // A leading slash in a README means the repository root at this ref.
        let root = path.split(separator: "/").reduce(base) { url, _ in url.deletingLastPathComponent() }
        guard let directory = URL(string: root.absoluteString.hasSuffix("/") ? root.absoluteString : root.absoluteString + "/")
        else { return nil }
        return webURL("." + value, relativeTo: directory)
    }
}

public struct SourceCitation: Codable, Equatable, Sendable {
    public let id: String?
    public let label: String?
    public let text: String
    public let doi: String?
    public let links: [URL]
}

public struct SourceFigure: Codable, Equatable, Sendable {
    public let id: String?
    public let caption: String
    public let imageURLs: [URL]
    /// Source-relative asset names without a verified public URL.
    public let assetReferences: [String]
}

public enum SourceImportError: LocalizedError, Equatable, Sendable {
    case invalidReference
    case httpStatus(Int, URL)
    case timedOut(URL)
    case networkFailure(URL, Int)
    case responseTooLarge(URL, limit: Int)
    case unsupportedContent(URL)
    case invalidResponse(URL)
    case noReadableContent(URL)
    case noFullText(URL)

    public var errorDescription: String? {
        switch self {
        case .invalidReference:
            return "Enter an HTTP or HTTPS address, arXiv or PMC identifier, DOI, or GitHub repository link."
        case .httpStatus(let status, let url):
            return "The request to \(url.host ?? "the source") returned HTTP \(status). Check that the source is public."
        case .timedOut(let url):
            return "The request to \(url.host ?? "the source") timed out. Try importing again."
        case .networkFailure(let url, _):
            return "The request to \(url.host ?? "the source") failed. Check your network and try again."
        case .responseTooLarge(_, let limit):
            return "The source exceeds the \(limit)-byte download limit. Open the original or increase the import limit."
        case .unsupportedContent:
            return "The source does not provide supported text, HTML, or a PDF."
        case .invalidResponse:
            return "The source returned an unreadable response. Try opening its public page."
        case .noReadableContent:
            return "The page did not contain readable text. Try importing a file or sharing a captured page."
        case .noFullText:
            return "No public full text is available from this source. Try the publisher link or import a file."
        }
    }
}

struct Extraction {
    var title: String
    var content: String
    var format: SourceDocument.Format = .markdown
    var coverage: SourceDocument.Coverage = .fullText
    var pdfURL: URL? = nil
    var authors: [String] = []
    var date: String? = nil
    var doi: String? = nil
    var licenseURL: URL? = nil
    var language: String? = nil
    var revision: String? = nil
    var canonicalPage: URL? = nil
    var repositoryReadmePath: String? = nil
    var bibliography: [SourceCitation] = []
    var figures: [SourceFigure] = []
}
