import CryptoKit
import Foundation

public enum TextFoldImportError: LocalizedError, Equatable {
    case unsupportedFormat(String)
    case invalidArchive
    case unsupportedArchive
    case archiveTooLarge
    case invalidEncoding
    case invalidHTML
    case invalidTable
    case invalidPDF
    case lockedPDF
    case invalidImage
    case recognitionFailed(page: Int)
    case noReadableContent

    public var errorDescription: String? {
        switch self {
        case .unsupportedFormat(let format):
            return "TextFold cannot import \(format). Export the source as Markdown, HTML, CSV, or PDF and try again."
        case .invalidArchive: return "The document archive is incomplete, damaged, or has an unreadable entry. Export a fresh copy and try again."
        case .unsupportedArchive: return "This document archive uses encryption or an unsupported ZIP feature. Export an unprotected copy and try again."
        case .archiveTooLarge: return "This document is too large to import. Split the document or reduce its images and try again."
        case .invalidEncoding: return "The text encoding is unreadable. Save the file as UTF-8 and try again."
        case .invalidHTML: return "The HTML could not be read. Save the article as HTML again and retry."
        case .invalidTable: return "The table has an invalid quoted field. Export the CSV or TSV again and retry."
        case .invalidPDF: return "The PDF could not be opened. Open it in another app and export a fresh copy."
        case .lockedPDF: return "The PDF is password-protected. Unlock and export a copy before importing it."
        case .invalidImage: return "The image could not be opened. Export it as PNG or JPEG and try again."
        case .recognitionFailed(let page): return "Text recognition failed on page \(page). Try a clearer export."
        case .noReadableContent: return "No readable content was found. Try a source containing text or a clearer scan."
        }
    }
}

public struct TextFoldImportedDocument: Sendable {
    public let id: String
    public let title: String
    public let fileName: String
    public let original: Data
    public let assembledJSON: Data
    public let projectionJSON: Data

    public var assembled: [String: Any] {
        get throws { try Self.dictionary(assembledJSON) }
    }

    public var projection: [String: Any] {
        get throws { try Self.dictionary(projectionJSON) }
    }

    private static func dictionary(_ data: Data) throws -> [String: Any] {
        guard let value = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CocoaError(.coderInvalidValue)
        }
        return value
    }
}

public enum TextFoldImporter {
    private static let archiveFormats: Set<String> = ["docx", "xlsx", "pptx", "epub"]

    /// The caller owns security-scoped file access and decides where to store the result.
    public static func importFile(
        _ url: URL, sourceURL: URL? = nil, language: String? = nil
    ) throws -> TextFoldImportedDocument {
        if archiveFormats.contains(url.pathExtension.lowercased()),
           let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > ImportArchive.fileLimit {
            throw TextFoldImportError.archiveTooLarge
        }
        return try importData(Data(contentsOf: url), fileName: url.lastPathComponent, sourceURL: sourceURL, language: language)
    }

    /// Accepts local bytes, including an HTML snapshot acquired by Safari or the caller.
    /// File parsing and OCR are synchronous. Run large imports off the main actor.
    public static func importData(
        _ data: Data, fileName: String, sourceURL: URL? = nil, language: String? = nil
    ) throws -> TextFoldImportedDocument {
        let file = (fileName as NSString).lastPathComponent
        let ext = (file as NSString).pathExtension.lowercased()
        let stem = (file as NSString).deletingPathExtension
        let fallback = stem.replacingOccurrences(of: #"[_-]+"#, with: " ", options: .regularExpression).trimmed
        let title = fallback.isEmpty ? "Untitled" : fallback
        let safeSource = sourceURL.flatMap { webURL($0.absoluteString) }
        let source: ImportSource
        let kind: String
        switch ext {
        case "md", "markdown", "mdown":
            let markdown = Markdown(try decodeText(data))
            source = try HTMLSource.read(markdown.html, title: title, base: safeSource, markdown: true, metadata: markdown.metadata)
            kind = "markdown"
        case "txt", "text", "":
            let paragraphs = try decodeText(data).normalLines
                .components(separatedBy: .newlines)
                .split(whereSeparator: { $0.trimmed.isEmpty })
                .map { Element("p", children: [.text($0.joined(separator: " "))]) }
            source = ImportSource(title: title, elements: paragraphs)
            kind = "markdown"
        case "html", "htm", "shtml", "xhtml":
            source = try HTMLSource.read(decodeText(data), title: title, base: safeSource)
            kind = "web"
        case "csv", "tsv":
            let rows = try DelimitedTable.rows(decodeText(data), separator: ext == "csv" ? "," : "\t")
            source = ImportSource(title: title, elements: rows.isEmpty ? [] : [tableElement(rows)])
            kind = ext
        case "docx":
            source = try WordSource.read(ImportArchive(data), title: title)
            kind = ext
        case "xlsx":
            source = try WorkbookSource.read(ImportArchive(data), title: title)
            kind = ext
        case "pptx":
            source = try PresentationSource.read(ImportArchive(data), title: title)
            kind = ext
        case "epub":
            source = try EbookSource.read(ImportArchive(data), title: title)
            kind = ext
        case "pdf":
            source = try PageSource.pdf(data, title: title)
            kind = "pdf"
        case "png", "jpg", "jpeg", "heic", "heif", "tif", "tiff", "gif", "bmp", "webp", "jp2":
            source = try PageSource.image(data, title: title)
            kind = "image"
        default:
            throw TextFoldImportError.unsupportedFormat(ext.isEmpty ? file : ".\(ext)")
        }
        let id = documentID(kind: kind, title: source.title, data: data, origin: safeSource)
        let builder = DocumentBuilder(base: safeSource)
        let lang = language ?? source.language
        builder.read(source.elements)
        return try builder.finish(
            id: id, kind: kind, file: file, original: data, source: source, language: lang, origin: safeSource
        )
    }

    private static func documentID(kind: String, title: String, data: Data, origin: URL?) -> String {
        if kind == "web", let origin {
            let host = (origin.host ?? "").lowercased().replacingOccurrences(of: #"^www\."#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #"[^a-z0-9]+"#, with: "-", options: .regularExpression)
                .trimmingCharacters(in: CharacterSet(charactersIn: "-")).prefix(40)
            let hash = hex(SHA256.hash(data: Data(origin.absoluteString.utf8)).prefix(6))
            return "web-\(host.isEmpty ? "page" : String(host))-\(hash)"
        }
        if kind != "markdown" {
            return "\(kind == "pdf" ? "pdf" : "doc")-\(hex(SHA256.hash(data: data).prefix(8)))"
        }
        var words: [String] = []
        var length = 0
        for word in matches("[a-z0-9]+", in: title.lowercased()).map({ $0[0] }) {
            guard length + word.count <= 40 else { break }
            words.append(word)
            length += word.count + 1
        }
        return (["md"] + words + [shortDigest(data)]).joined(separator: "-")
    }
}

struct ImportSource {
    var title: String
    var elements: [Element]
    var authors: [String] = []
    var date = ""
    var license = ""
    var language: String?
}

func shortDigest(_ data: Data) -> String {
    hex(Insecure.SHA1.hash(data: data).prefix(4))
}

private func hex(_ bytes: some Sequence<UInt8>) -> String {
    bytes.map { String(format: "%02x", $0) }.joined()
}

func decodeText(_ data: Data) throws -> String {
    let encoding: String.Encoding
    switch Array(data.prefix(4)) {
    case let bytes where bytes.starts(with: [0xFF, 0xFE, 0x00, 0x00]): encoding = .utf32LittleEndian
    case let bytes where bytes.starts(with: [0x00, 0x00, 0xFE, 0xFF]): encoding = .utf32BigEndian
    case let bytes where bytes.starts(with: [0xFF, 0xFE]): encoding = .utf16LittleEndian
    case let bytes where bytes.starts(with: [0xFE, 0xFF]): encoding = .utf16BigEndian
    default: encoding = .utf8
    }
    guard let text = String(data: data, encoding: encoding), !text.contains("\0") else {
        throw TextFoldImportError.invalidEncoding
    }
    return text.first == "\u{FEFF}" ? String(text.dropFirst()) : text
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    var normalLines: String { replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n") }
    var htmlEscaped: String {
        replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }
}

func matches(_ pattern: String, in text: String) -> [[String]] {
    guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
    return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { match in
        (0..<match.numberOfRanges).map { group in
            Range(match.range(at: group), in: text).map { String(text[$0]) } ?? ""
        }
    }
}

func webURL(_ value: String, relativeTo base: URL? = nil) -> URL? {
    guard let url = URL(string: value.trimmed, relativeTo: base)?.absoluteURL,
          let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme),
          url.host != nil, url.user == nil, url.password == nil else { return nil }
    return url
}
