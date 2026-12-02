import Foundation
import libxml2
import ZIPFoundation

final class ImportArchive {
    static let fileLimit = 48 * 1024 * 1024
    private static let expandedLimit = 128 * 1024 * 1024
    private static let partLimit = 24 * 1024 * 1024
    private static let entryLimit = 8_192

    private let archive: Archive
    private var entries: [String: Entry] = [:]
    private var bytesRead = 0
    private var imageBytes = 0

    init(_ data: Data) throws {
        guard data.count <= Self.fileLimit else { throw TextFoldImportError.archiveTooLarge }
        // Password-protected OOXML is wrapped in an OLE compound file.
        if data.starts(with: [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]) {
            throw TextFoldImportError.unsupportedArchive
        }
        let entryCount = try Self.validateDirectory(in: data)
        do { archive = try Archive(data: data, accessMode: .read) }
        catch { throw TextFoldImportError.invalidArchive }

        var expanded: UInt64 = 0
        var paths: Set<String> = []
        for entry in archive {
            let path = entry.type == .directory && entry.path.hasSuffix("/") ? String(entry.path.dropLast()) : entry.path
            guard Self.safeComponents(path), paths.insert(path).inserted else { throw TextFoldImportError.invalidArchive }
            guard entry.type != .symlink else { throw TextFoldImportError.unsupportedArchive }
            guard entry.uncompressedSize <= Self.partLimit else { throw TextFoldImportError.archiveTooLarge }
            expanded += entry.uncompressedSize
            guard expanded <= Self.expandedLimit else { throw TextFoldImportError.archiveTooLarge }
            if entry.type == .file { entries[path] = entry }
        }
        // ZIPFoundation's iterator stops when it encounters an unreadable entry.
        guard paths.count == entryCount else { throw TextFoldImportError.invalidArchive }
    }

    private static func validateDirectory(in data: Data) throws -> Int {
        // ZIPFoundation enumerates readable entries and stops at the first invalid one.
        // Check the directory first so unsupported features and corrupt bounds surface distinctly.
        try data.withUnsafeBytes { bytes in
            guard bytes.count >= 22 else { throw TextFoldImportError.invalidArchive }
            func short(_ offset: Int) -> Int {
                Int(UInt16(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt16.self)))
            }
            func word(_ offset: Int) -> Int {
                Int(UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self)))
            }
            let end = stride(from: bytes.count - 22, through: max(0, bytes.count - 65_557), by: -1).first {
                word($0) == 0x06054B50 && $0 + 22 + short($0 + 20) == bytes.count
            }
            guard let end else { throw TextFoldImportError.invalidArchive }
            let count = short(end + 10)
            let length = word(end + 12)
            let directory = word(end + 16)
            guard short(end + 4) == 0, short(end + 6) == 0, short(end + 8) == count,
                  count != 0xFFFF, length != 0xFFFFFFFF, directory != 0xFFFFFFFF
            else { throw TextFoldImportError.unsupportedArchive }
            guard count <= entryLimit else { throw TextFoldImportError.archiveTooLarge }
            guard directory + length == end else { throw TextFoldImportError.invalidArchive }
            var cursor = directory
            for _ in 0..<count {
                guard cursor + 46 <= end, word(cursor) == 0x02014B50 else { throw TextFoldImportError.invalidArchive }
                let flags = short(cursor + 8)
                let method = short(cursor + 10)
                let compressed = word(cursor + 20)
                let expanded = word(cursor + 24)
                let nameLength = short(cursor + 28)
                let local = word(cursor + 42)
                let next = cursor + 46 + nameLength + short(cursor + 30) + short(cursor + 32)
                guard flags & 0x2041 == 0, method == 0 || method == 8, short(cursor + 34) == 0,
                      compressed != 0xFFFFFFFF, expanded != 0xFFFFFFFF, local != 0xFFFFFFFF
                else { throw TextFoldImportError.unsupportedArchive }
                guard nameLength <= 4096 else { throw TextFoldImportError.archiveTooLarge }
                guard nameLength > 0, next <= end, local + 30 <= directory, word(local) == 0x04034B50,
                      short(local + 6) == flags, short(local + 8) == method, short(local + 26) == nameLength,
                      method == 0 ? compressed == expanded : compressed > 0
                else { throw TextFoldImportError.invalidArchive }
                let start = local + 30 + nameLength + short(local + 28)
                guard start + compressed <= directory,
                      bytes[(local + 30)..<(local + 30 + nameLength)]
                        .elementsEqual(bytes[(cursor + 46)..<(cursor + 46 + nameLength)])
                else { throw TextFoldImportError.invalidArchive }
                cursor = next
            }
            guard cursor == end else { throw TextFoldImportError.invalidArchive }
            return count
        }
    }

    func contains(_ path: String) -> Bool { entries[path] != nil }

    func data(_ path: String) throws -> Data {
        guard let entry = entries[path] else { throw TextFoldImportError.invalidArchive }
        let size = Int(entry.uncompressedSize)
        guard size <= Self.expandedLimit - bytesRead else { throw TextFoldImportError.archiveTooLarge }
        var result = Data()
        do {
            let buffer = 64 * 1024
            var callbacks = Int(entry.compressedSize) / buffer + size / buffer + 4
            let checksum = try archive.extract(entry, bufferSize: buffer) { chunk in
                guard callbacks > 0 else { throw TextFoldImportError.invalidArchive }
                callbacks -= 1
                guard chunk.count <= size - result.count else { throw TextFoldImportError.invalidArchive }
                result.append(chunk)
            }
            guard result.count == size, checksum == entry.checksum else { throw TextFoldImportError.invalidArchive }
        } catch let error as TextFoldImportError {
            throw error
        } catch Archive.ArchiveError.invalidCompressionMethod {
            throw TextFoldImportError.unsupportedArchive
        } catch {
            throw TextFoldImportError.invalidArchive
        }
        bytesRead += size
        return result
    }

    func xml(_ path: String) throws -> ArchiveXML { try ArchiveXML.read(data(path)) }

    func optionalXML(_ path: String) throws -> ArchiveXML? {
        try contains(path) ? xml(path) : nil
    }

    func image(_ path: String?, alt: String) throws -> Element {
        var attributes = ["alt": alt]
        if let path, let entry = entries[path] {
            let ext = (path as NSString).pathExtension.lowercased()
            let formats = ["png": "png", "jpg": "jpeg", "jpeg": "jpeg", "gif": "gif", "webp": "webp"]
            if let format = formats[ext] {
                guard entry.uncompressedSize <= 8 * 1024 * 1024 else { throw TextFoldImportError.archiveTooLarge }
                imageBytes += Int(entry.uncompressedSize)
                guard imageBytes <= 24 * 1024 * 1024 else { throw TextFoldImportError.archiveTooLarge }
                let data = try data(path)
                if !data.isEmpty { attributes["src"] = "data:image/\(format);base64,\(data.base64EncodedString())" }
            }
        }
        return Element("img", attributes: attributes)
    }

    static func resolve(_ reference: String, from part: String) -> String? {
        guard let url = URLComponents(string: reference), url.scheme == nil, url.host == nil,
              url.user == nil, url.password == nil, !reference.hasPrefix("//"),
              let path = url.percentEncodedPath.removingPercentEncoding,
              !path.contains("\\"), !path.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
        else { return nil }
        if path.isEmpty { return part.isEmpty ? nil : part }
        var result = path.hasPrefix("/") ? [] : part.split(separator: "/").dropLast().map(String.init)
        for component in path.split(separator: "/") {
            switch component {
            case ".": continue
            case "..":
                guard !result.isEmpty else { return nil }
                result.removeLast()
            default: result.append(String(component))
            }
        }
        let resolved = result.joined(separator: "/")
        return safeComponents(resolved) ? resolved : nil
    }

    private static func safeComponents(_ path: String) -> Bool {
        !path.isEmpty && !path.contains("\\")
            && !path.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
            && path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy {
                !$0.isEmpty && $0 != "." && $0 != ".."
            }
    }

    struct Relationship {
        let target: String
        let type: String
        let external: Bool
    }

    func relationships(_ part: String) throws -> [String: Relationship] {
        var pieces = part.split(separator: "/").map(String.init)
        let file = pieces.popLast() ?? ""
        let path = (pieces + ["_rels", file + ".rels"]).joined(separator: "/")
        guard let root = try optionalXML(path) else { return [:] }
        guard root.name == "Relationships" else { throw TextFoldImportError.invalidArchive }
        var result: [String: Relationship] = [:]
        for node in root.all("Relationship") {
            guard let id = node["Id"], let target = node["Target"], let type = node["Type"],
                  result[id] == nil else { throw TextFoldImportError.invalidArchive }
            let external = node["TargetMode"] == "External"
            guard let resolved = external ? target : Self.resolve(target, from: part) else {
                throw TextFoldImportError.invalidArchive
            }
            result[id] = Relationship(target: resolved, type: type, external: external)
        }
        return result
    }

    func officePart(_ standard: String) throws -> String {
        guard try xml("[Content_Types].xml").name == "Types" else { throw TextFoldImportError.invalidArchive }
        let roots = try relationships("").values.filter { $0.type.hasSuffix("/officeDocument") && !$0.external }
        if roots.count == 1, let root = roots.first { return root.target }
        guard roots.isEmpty else { throw TextFoldImportError.invalidArchive }
        return standard
    }

    func officeMetadata(title: String, elements: [Element]) throws -> ImportSource {
        let core = try optionalXML("docProps/core.xml")
        let creators = core?.first("creator")?.text.components(separatedBy: CharacterSet(charactersIn: ";\n")) ?? []
        return ImportSource(title: core?.first("title")?.text.trimmed.nonempty ?? title, elements: elements,
                            authors: creators.map(\.trimmed).filter { !$0.isEmpty },
                            date: core?.first("created")?.text.trimmed ?? "",
                            language: core?.first("language")?.text.trimmed.nonempty)
    }
}

struct ArchiveXML {
    let name: String
    let attributes: [String: String]
    let children: [ArchiveXML]
    let text: String

    subscript(key: String) -> String? { attributes[key] }
    func first(_ name: String) -> Self? { children.first { $0.name == name } }
    func all(_ name: String) -> [Self] { children.filter { $0.name == name } }
    func descendant(_ name: String) -> Self? {
        for child in children {
            if child.name == name { return child }
            if let nested = child.descendant(name) { return nested }
        }
        return nil
    }
    func descendants(_ name: String) -> [Self] {
        var result: [Self] = []
        func collect(_ node: Self) {
            for child in node.children {
                if child.name == name { result.append(child) }
                collect(child)
            }
        }
        collect(self)
        return result
    }

    static func read(_ data: Data) throws -> Self {
        let options = XML_PARSE_NONET.rawValue | XML_PARSE_NOERROR.rawValue | XML_PARSE_NOWARNING.rawValue
        guard !data.isEmpty, let doc = data.withUnsafeBytes({
            xmlReadMemory($0.baseAddress?.assumingMemoryBound(to: CChar.self), Int32(data.count), nil, nil, Int32(options))
        }) else { throw TextFoldImportError.invalidArchive }
        defer { xmlFreeDoc(doc) }
        guard doc.pointee.intSubset == nil, doc.pointee.extSubset == nil,
              let root = xmlDocGetRootElement(doc) else { throw TextFoldImportError.invalidArchive }
        var remaining = 300_000
        return try read(root, depth: 0, remaining: &remaining)
    }

    private static func read(_ node: xmlNodePtr, depth: Int, remaining: inout Int) throws -> Self {
        guard depth < 128, remaining > 0 else { throw TextFoldImportError.archiveTooLarge }
        remaining -= 1
        var attributes: [String: String] = [:]
        var property = node.pointee.properties
        while let attribute = property {
            defer { property = attribute.pointee.next }
            let local = String(cString: attribute.pointee.name)
            let namespace = attribute.pointee.ns?.pointee.href.map { String(cString: $0) } ?? ""
            let key = namespace.hasSuffix("/relationships") ? "r:" + local : local
            if let value = xmlNodeListGetString(node.pointee.doc, attribute.pointee.children, 1) {
                attributes[key] = String(cString: value)
                xmlFree(value)
            }
        }
        var children: [Self] = []
        var text = ""
        var child = node.pointee.children
        while let current = child {
            defer { child = current.pointee.next }
            switch current.pointee.type {
            case XML_ELEMENT_NODE: children.append(try read(current, depth: depth + 1, remaining: &remaining))
            case XML_TEXT_NODE, XML_CDATA_SECTION_NODE:
                if let value = current.pointee.content { text += String(cString: value) }
            default: break
            }
        }
        return Self(name: String(cString: node.pointee.name), attributes: attributes, children: children, text: text)
    }
}

extension String {
    var nonempty: String? { isEmpty ? nil : self }
}

func importText(_ tag: String, _ value: String, attributes: [String: String] = [:]) -> Element {
    Element(tag, attributes: attributes, children: [.text(value)])
}
