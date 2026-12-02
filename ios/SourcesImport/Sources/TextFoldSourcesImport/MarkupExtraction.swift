import Foundation

enum MarkupExtraction {
    enum Style { case arxiv, arxivAbstract, wikipedia, web }

    static func html(_ response: SourceResponse, page: URL, style: Style) throws -> Extraction {
        let root = try Markup.parse(response, xml: false)
        guard let body = root.first("body") else { throw SourceImportError.noReadableContent(response.url) }
        let head = root.elements.first { $0.name == "head" }
        let meta = head?.elements.filter { $0.name == "meta" } ?? []
        func values(_ keys: String...) -> [String] {
            for key in keys {
                let values = meta.filter { ($0["name"] ?? $0["property"])?.lowercased() == key }
                    .compactMap { $0["content"]?.prose }.filter { !$0.isEmpty }
                if !values.isEmpty { return values }
            }
            return []
        }

        let canonical = style == .wikipedia
            ? head?.first { $0.name == "link" && $0["rel"] == "dc:isVersionOf" }?["href"]
                .flatMap { webURL($0, relativeTo: page) }
            : nil
        let revision = root["about"].flatMap { about in
            let value = about.components(separatedBy: "/revision/").last
            return value?.matches(#"^[0-9]+$"#) == true ? value : nil
        } ?? URLComponents(url: page, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "oldid" }?.value
        let origin = canonical ?? page
        let base = head?.first("base")?["href"].flatMap { webURL($0, relativeTo: origin) } ?? origin
        var snapshot = URLComponents(url: origin, resolvingAgainstBaseURL: false)
        if style == .wikipedia, let revision {
            snapshot?.queryItems = [.init(name: "oldid", value: revision)]
        }
        let renderer = MarkupMarkdown(base: base, page: snapshot?.url ?? origin)
        let article: Markup
        switch style {
        case .arxiv:
            guard let paper = body.first({ $0.classes.contains("ltx_document") })
                ?? body.first("article") else { throw SourceImportError.noReadableContent(response.url) }
            article = paper
        case .arxivAbstract:
            guard let abstract = body.first(whereAbstract) else {
                if let description = values("citation_abstract", "dc.description").first {
                    return Extraction(
                        title: values("citation_title").first ?? head?.first("title")?.snippet ?? page.lastPathComponent,
                        content: description, format: .text, coverage: .abstract,
                        pdfURL: values("citation_pdf_url").first.flatMap { webURL($0, relativeTo: page) },
                        authors: values("citation_author"), date: values("citation_date").first,
                        doi: values("citation_doi").first
                    )
                }
                throw SourceImportError.noReadableContent(response.url)
            }
            article = abstract
        case .wikipedia:
            article = body
        case .web:
            article = body.first { $0.name == "main" || $0["role"] == "main" }
                ?? body.first("article") ?? body
        }

        let heading = article.first("h1")?.snippet
        let title = values("citation_title", "og:title").first
            ?? (style == .wikipedia ? head?.first("title")?.snippet : heading)
            ?? head?.first("title")?.snippet ?? page.host ?? page.absoluteString
        let content = renderer.render(article).trimmed
        guard !content.isEmpty else { throw SourceImportError.noReadableContent(response.url) }
        var result = Extraction(title: title, content: content)
        result.authors = values("citation_author", "author")
        if style == .arxiv, result.authors.isEmpty {
            result.authors = article.find { $0.classes.contains("ltx_role_author") }
                .compactMap { $0.first { $0.classes.contains("ltx_personname") }?.snippet }
        }
        result.date = values("citation_publication_date", "citation_date", "dc:modified").first
        result.doi = values("citation_doi", "dc.identifier.doi").first
        result.pdfURL = values("citation_pdf_url").first.flatMap { webURL($0, relativeTo: origin) }
        if style == .arxiv || style == .arxivAbstract {
            let paper = arxivUnversioned(page.path)
            let matchingPDF = body.first { node in
                guard let href = node["href"], let target = webURL(href, relativeTo: origin),
                      target.host == "arxiv.org", target.path.hasPrefix("/pdf/")
                else { return false }
                return arxivUnversioned(target.path) == paper
            }?["href"].flatMap { webURL($0, relativeTo: origin) }
            result.pdfURL = matchingPDF ?? result.pdfURL
        }
        result.language = body["lang"] ?? root["lang"]
        result.licenseURL = (head?.first { $0.name == "link" && $0["rel"] == "license" }?["href"]
            ?? body.first { $0.name == "a" && $0["rel"] == "license" }?["href"])
            .flatMap { webURL($0, relativeTo: origin) }
        result.bibliography = article.find { node in
            node.classes.contains("ltx_bibitem")
                || (node.name == "li" && node["id"]?.hasPrefix("cite_note") == true)
        }.compactMap { citation($0, renderer: renderer) }
        result.figures = article.find { $0.name == "figure" || $0.classes.contains("ltx_figure") }
            .compactMap { renderer.figure($0) }
        if style == .arxivAbstract { result.coverage = .abstract }
        if style == .wikipedia {
            result.authors = ["Wikipedia contributors"]
            result.canonicalPage = canonical
            result.revision = revision
            result.licenseURL = URL(string: "https://creativecommons.org/licenses/by-sa/4.0/")
        }
        return result
    }

    private static func arxivUnversioned(_ path: String) -> String {
        path.split(separator: "/").dropFirst().joined(separator: "/")
            .replacingOccurrences(of: #"(v[1-9][0-9]*)?(\.pdf)?$"#, with: "", options: .regularExpression)
    }

    private static func whereAbstract(_ node: Markup) -> Bool {
        node.classes.contains("abstract") || node.classes.contains("ltx_abstract")
    }

    static func jats(_ response: SourceResponse, page: URL) throws -> Extraction {
        let root = try Markup.parse(response, xml: true)
        guard root.name == "article" || root.name == "pmc-articleset",
              let article = root.name == "article" ? root : root.first("article"),
              let meta = article.first("article-meta")
        else { throw SourceImportError.invalidResponse(response.url) }

        let renderer = MarkupMarkdown(base: page, page: page, jats: true)
        let abstract = meta.elements.first { $0.name == "abstract" && $0["abstract-type"] == nil }
            ?? meta.elements.first { $0.name == "abstract" }
        let body = article.elements.first { $0.name == "body" }
        let remainder = article.elements.filter { ["back", "floats-group"].contains($0.name) }
        let abstractMarkdown = abstract.map { renderer.render($0).trimmed } ?? ""
        let bodyMarkdown = body.map { renderer.render($0).trimmed } ?? ""
        guard !bodyMarkdown.isEmpty || !abstractMarkdown.isEmpty else {
            throw SourceImportError.noFullText(page)
        }
        let title = meta.first("article-title")?.snippet ?? page.lastPathComponent
        let blocks = [abstractMarkdown.isEmpty ? "" : "## Abstract\n\n" + abstractMarkdown, bodyMarkdown]
            + remainder.map { renderer.render($0).trimmed }
        var result = Extraction(title: title, content: blocks.filter { !$0.isEmpty }.joined(separator: "\n\n"))
        result.coverage = bodyMarkdown.isEmpty ? .abstract : .fullText
        result.authors = meta.find { $0.name == "contrib" && ($0["contrib-type"] ?? "author") == "author" }
            .compactMap { author in
                if let name = author.first("name") {
                    return [name.first("given-names")?.snippet, name.first("surname")?.snippet]
                        .compactMap { $0 }.joined(separator: " ").nilIfEmpty
                }
                return author.first("collab")?.snippet ?? author.first("string-name")?.snippet
            }
        result.doi = meta.first { $0.name == "article-id" && $0["pub-id-type"] == "doi" }?.snippet
        if let date = meta.first("pub-date"), let year = date.first("year")?.snippet {
            let month = date.first("month")?.snippet
            let day = month == nil ? nil : date.first("day")?.snippet
            result.date = ([year] + [month, day].compactMap { $0 }.map { $0.count == 1 ? "0" + $0 : $0 })
                .joined(separator: "-")
        }
        result.licenseURL = meta.first("license")?["href"].flatMap { webURL($0, relativeTo: page) }
            ?? meta.first("license")?.first { $0["href"]?.hasPrefix("https://creativecommons.org/") == true }?["href"]
                .flatMap { webURL($0, relativeTo: page) }
        result.language = article["lang"]
        result.pdfURL = meta.first { $0.name == "self-uri" && ($0["content-type"] == "pdf"
            || $0["href"]?.lowercased().hasSuffix(".pdf") == true) }?["href"]
            .flatMap { webURL($0, relativeTo: page) }
        let content = [body].compactMap { $0 } + remainder
        result.bibliography = content.flatMap { $0.find { $0.name == "ref" } }
            .compactMap { citation($0, renderer: renderer) }
        result.figures = content.flatMap { $0.find { $0.name == "fig" } }
            .compactMap { renderer.figure($0) }
        return result
    }

    static func markdownTitle(_ content: String) -> String? {
        // Read the opening heading while leaving the original README bytes untouched.
        var previous: String?
        for line in content.components(separatedBy: .newlines).prefix(100) {
            let value = line.trimmed
            if value.hasPrefix("```") || value.hasPrefix("~~~") { return nil }
            if value.hasPrefix("# ") {
                return String(value.dropFirst(2))
                    .replacingOccurrences(of: #"\s+#+$"#, with: "", options: .regularExpression).trimmed.nilIfEmpty
            }
            if value.matches(#"^=+$"#), let previous, !previous.isEmpty { return previous }
            previous = value
        }
        return nil
    }

    private static func citation(_ node: Markup, renderer: MarkupMarkdown) -> SourceCitation? {
        let content = node.first("mixed-citation") ?? node.first("element-citation")
            ?? node.first { $0.classes.contains("mw-reference-text") || $0.classes.contains("reference-text") }
            ?? node
        let text = content.name == "element-citation" ? citationFields(content) : content.text
        guard !text.isEmpty else { return nil }
        let links = content.find { $0["href"] != nil }.compactMap { renderer.url($0["href"]) }
        let doi = content.first { $0.name == "pub-id" && $0["pub-id-type"] == "doi" }?.snippet
            ?? links.first { $0.host?.lowercased() == "doi.org" }.map { String($0.path.dropFirst()) }
        return SourceCitation(id: node["id"], label: node.first("label")?.snippet, text: text, doi: doi, links: links)
    }

    private static func citationFields(_ node: Markup) -> String {
        if node.elements.isEmpty { return node.text }
        return node.elements.map { citationFields($0) }.filter { !$0.isEmpty }.joined(separator: " ")
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
