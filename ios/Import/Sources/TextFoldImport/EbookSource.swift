import Foundation

enum EbookSource {
    static func read(_ archive: ImportArchive, title: String) throws -> ImportSource {
        guard try archive.data("mimetype") == Data("application/epub+zip".utf8) else {
            throw TextFoldImportError.invalidArchive
        }
        if let encryption = try archive.optionalXML("META-INF/encryption.xml") {
            let fontObfuscation = ["http://www.idpf.org/2008/embedding", "http://ns.adobe.com/pdf/enc#RC"]
            guard encryption.descendants("EncryptedData").allSatisfy({
                $0.first("EncryptionMethod")?["Algorithm"].map(fontObfuscation.contains) == true
            }) else { throw TextFoldImportError.unsupportedArchive }
        }
        let container = try archive.xml("META-INF/container.xml")
        guard let rootfile = container.first("rootfiles")?.all("rootfile").first(where: {
            $0["media-type"] == "application/oebps-package+xml" || $0["media-type"] == nil
        }), let reference = rootfile["full-path"], let path = ImportArchive.resolve(reference, from: "") else {
            throw TextFoldImportError.invalidArchive
        }
        let package = try archive.xml(path)
        guard package.name == "package", let manifest = package.first("manifest"), let spine = package.first("spine") else {
            throw TextFoldImportError.invalidArchive
        }
        var items: [String: ArchiveXML] = [:]
        for item in manifest.all("item") {
            guard let id = item["id"], items[id] == nil else { throw TextFoldImportError.invalidArchive }
            items[id] = item
        }
        var chapters: [String] = []
        for ref in spine.all("itemref") where ref["linear"] != "no" {
            guard let id = ref["idref"], var item = items[id] else { throw TextFoldImportError.invalidArchive }
            if item["properties"]?.split(whereSeparator: \.isWhitespace).contains("nav") == true { continue }
            var visited: Set<String> = [id]
            while !["application/xhtml+xml", "text/html"].contains(item["media-type"] ?? "") {
                guard let fallback = item["fallback"], visited.insert(fallback).inserted, let node = items[fallback] else {
                    throw TextFoldImportError.unsupportedArchive
                }
                item = node
            }
            guard let href = item["href"], let chapter = ImportArchive.resolve(href, from: path) else {
                throw TextFoldImportError.unsupportedArchive
            }
            chapters.append(chapter)
        }

        let included = Set(chapters)
        var elements: [Element] = []
        for chapter in chapters {
            let data = try archive.data(chapter)
            let html = try decodeText(data)
            guard !html.trimmed.isEmpty else { continue }
            let document = try HTMLSource.parse(html)
            let body = document.elements.first { $0.tag == "body" } ?? document
            var converted = try body.children.map { try rewrite($0, chapter: chapter, included: included, archive: archive) }
            let entry = anchor(chapter)
            if let index = converted.firstIndex(where: {
                if case .element = $0 { return true }
                return false
            }), case .element(var first) = converted[index], first.attributes["id"] == nil {
                first.attributes["id"] = entry
                converted[index] = .element(first)
            } else {
                // The builder maps the wrapper to the first readable block when an opening element already has an ID.
                converted = [.element(Element("section", attributes: ["id": entry], children: converted))]
            }
            elements += HTMLSource.grouped(converted)
        }
        let metadata = package.first("metadata")
        return ImportSource(title: metadata?.first("title")?.text.trimmed.nonempty ?? title,
                            elements: try SourceFootnotes.attach(to: elements),
                            authors: (metadata?.all("creator") ?? []).map { $0.text.trimmed }.filter { !$0.isEmpty },
                            date: metadata?.first("date")?.text.trimmed ?? "",
                            language: metadata?.first("language")?.text.trimmed.nonempty)
    }

    private static func anchor(_ chapter: String, fragment: String = "") -> String {
        "epub-" + Data(chapter.utf8).base64EncodedString() + "-" + Data(fragment.utf8).base64EncodedString()
    }

    private static func rewrite(_ content: Content, chapter: String, included: Set<String>, archive: ImportArchive) throws -> Content {
        guard case .element(var element) = content else { return content }
        if let id = element.attributes["id"] {
            element.attributes["id"] = anchor(chapter, fragment: id)
        }
        let types = (element.attributes["epub:type"] ?? "").split(whereSeparator: \.isWhitespace)
        if types.contains("noteref") { element.attributes["role"] = "doc-noteref" }
        if types.contains("footnote") { element.attributes["role"] = "doc-footnote" }
        if types.contains("endnote") || types.contains("rearnote") { element.attributes["role"] = "doc-endnote" }
        if types.contains("backlink") { element.attributes["role"] = "doc-backlink" }
        if element.tag == "a", let href = element.attributes["href"], let path = ImportArchive.resolve(href, from: chapter) {
            if included.contains(path), let url = URLComponents(string: href) {
                element.attributes["href"] = "#" + anchor(path, fragment: url.fragment ?? "")
            } else {
                element.attributes["href"] = nil
            }
        }
        if element.tag == "img" {
            let src = element.attributes["src"] ?? ""
            if !safeImage(src) {
                let path = ImportArchive.resolve(src, from: chapter)
                let image = try archive.image(path, alt: element.attributes["alt"] ?? "")
                element.attributes["src"] = image.attributes["src"]
            }
        }
        element.children = try element.children.map { try rewrite($0, chapter: chapter, included: included, archive: archive) }
        return .element(element)
    }
}
