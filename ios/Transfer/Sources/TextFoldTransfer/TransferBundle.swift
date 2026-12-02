import CryptoKit
import Foundation

public enum TransferError: LocalizedError {
    case invalidManifest
    case invalidFile(String)
    case unknownDocument(String)
    case invalidEdits

    public var errorDescription: String? {
        switch self {
        case .invalidManifest: return "Select an exported TextFold bundle folder with a supported manifest."
        case .invalidFile(let path): return "The TextFold bundle has a missing, unsafe, or changed file at \(path). Copy the original bundle again."
        case .unknownDocument(let id): return "The TextFold bundle does not contain \(id)."
        case .invalidEdits: return "The returned edits do not match this TextFold bundle and document."
        }
    }
}

public struct TransferBundle {
    public struct Document: Decodable, Identifiable {
        public let id: String
        public let title: String
        public let revision: String
        public let files: [File]

        public var originalPaths: [String] {
            let paths = files.map(\.path)
            let originals = paths.filter { $0 == "files/source.pdf" || $0.hasPrefix("files/original.") }
            return originals.isEmpty ? paths.filter { ["files/source.md", "files/source.html", "files/source.xml", "files/source.wiki.html"].contains($0) } : originals
        }
    }

    public struct File: Decodable {
        public let path: String
        public let size: Int64
        public let sha256: String
    }

    private struct Manifest: Decodable {
        let format: String
        let version: Int
        let bundle: String
        let documents: [Document]
    }

    private let root: URL
    private let manifest: Manifest
    public var id: String { manifest.bundle }
    public var documents: [Document] { manifest.documents }

    /// Open a bundle already accessible to the app. Validate every declared file.
    public static func open(at root: URL) throws -> TransferBundle {
        let manifestURL = try checkedFile("manifest.json", under: root)
        let stream = try FileHandle(forReadingFrom: manifestURL)
        defer { try? stream.close() }
        let limit = 16 * 1024 * 1024
        guard let data = try stream.read(upToCount: limit + 1), data.count <= limit,
              let manifest = try? JSONDecoder().decode(Manifest.self, from: data),
              manifest.format == "textfold/mobile-bundle", manifest.version == 1,
              validHex(manifest.bundle, length: 32), !manifest.documents.isEmpty else {
            throw TransferError.invalidManifest
        }
        var seen = Set<String>()
        for doc in manifest.documents {
            guard doc.id.range(of: #"\A[a-z0-9][a-z0-9._-]{0,79}\z"#, options: .regularExpression) != nil,
                  validHex(doc.revision, length: 64), seen.insert(doc.id).inserted else {
                throw TransferError.invalidManifest
            }
            let names = Set(doc.files.map { $0.path.precomposedStringWithCanonicalMapping.lowercased() })
            let required = Set(["document.json", "reader.html", "notes.json"])
            guard names.count == doc.files.count, required.isSubset(of: Set(doc.files.map(\.path))) else {
                throw TransferError.invalidManifest
            }
            for entry in doc.files {
                guard entry.size >= 0, validHex(entry.sha256, length: 64) else {
                    throw TransferError.invalidFile(entry.path)
                }
                let url = try checkedFile("documents/\(doc.id)/\(entry.path)", under: root)
                try verify(entry, at: url)
            }
        }
        return TransferBundle(root: root, manifest: manifest)
    }

    /// Copy a folder selected with Files into an app-owned directory.
    /// The destination must be a new directory with an existing parent.
    public static func copyFromFiles(_ source: URL, to destination: URL) throws -> TransferBundle {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let bundle = try open(at: source)
        let manager = FileManager.default
        let stage = destination.deletingLastPathComponent().appendingPathComponent(".transfer-\(UUID().uuidString)")
        try manager.createDirectory(at: stage, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: stage) }
        try manager.copyItem(at: checkedFile("manifest.json", under: source),
                             to: stage.appendingPathComponent("manifest.json"))
        for doc in bundle.documents {
            for file in doc.files {
                let relative = "documents/\(doc.id)/\(file.path)"
                let output = stage.appendingPathComponent(relative)
                try manager.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
                try manager.copyItem(at: checkedFile(relative, under: source), to: output)
            }
        }
        let staged = try open(at: stage)
        try manager.moveItem(at: stage, to: destination)
        return TransferBundle(root: destination, manifest: staged.manifest)
    }

    public func fileURL(_ path: String, for id: String) throws -> URL {
        guard let doc = documents.first(where: { $0.id == id }) else { throw TransferError.unknownDocument(id) }
        guard doc.files.contains(where: { $0.path == path }) else { throw TransferError.invalidFile(path) }
        return try Self.checkedFile("documents/\(id)/\(path)", under: root)
    }

    public func readerURL(for id: String) throws -> URL { try fileURL("reader.html", for: id) }

    static func validHex(_ token: String, length: Int) -> Bool {
        token.utf8.count == length && token.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    private static func checkedFile(_ path: String, under root: URL) throws -> URL {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]
        let rootValues = try root.resourceValues(forKeys: keys)
        guard root.isFileURL, rootValues.isDirectory == true, rootValues.isSymbolicLink != true else {
            throw TransferError.invalidFile(path)
        }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        var url = root
        for (index, part) in parts.enumerated() {
            guard !part.isEmpty, part != ".", part != "..",
                  part.rangeOfCharacter(from: CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "\\:"))) == nil else {
                throw TransferError.invalidFile(path)
            }
            url = url.appendingPathComponent(String(part))
            let values = try url.resourceValues(forKeys: keys)
            let correctType = index == parts.count - 1 ? values.isRegularFile : values.isDirectory
            guard values.isSymbolicLink != true, correctType == true else { throw TransferError.invalidFile(path) }
        }
        return url
    }

    private static func verify(_ entry: File, at url: URL) throws {
        let stream = try FileHandle(forReadingFrom: url)
        defer { try? stream.close() }
        var digest = SHA256()
        var size: Int64 = 0
        while let chunk = try stream.read(upToCount: 1024 * 1024), !chunk.isEmpty {
            size += Int64(chunk.count)
            guard size <= entry.size else { throw TransferError.invalidFile(entry.path) }
            digest.update(data: chunk)
        }
        let hash = digest.finalize().map { String(format: "%02x", $0) }.joined()
        guard size == entry.size, hash == entry.sha256 else { throw TransferError.invalidFile(entry.path) }
    }
}
