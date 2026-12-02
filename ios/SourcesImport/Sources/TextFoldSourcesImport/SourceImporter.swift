import Foundation

public struct SourceImporter: Sendable {
    private static let europePMC = "https://www.ebi.ac.uk/europepmc/webservices/rest"
    private static let userAgent = "TextFold/1.0 (source import; https://github.com/chenxiachan/textfold)"
    typealias Load = @Sendable (URLRequest) async throws -> SourceResponse

    private let load: Load
    private let timeout: TimeInterval

    /// The timeout and byte limit apply to each HTTP response. A PDF is returned as a URL.
    public init(timeout: TimeInterval = 25, byteLimit: Int = 16 * 1024 * 1024) {
        let seconds = timeout.isFinite && timeout > 0 ? timeout : 25
        let session = SourceTransport.session(timeout: seconds)
        let transport = SourceTransport()
        self.init(timeout: seconds) { request in
            try await transport.load(request, session: session, byteLimit: max(1, byteLimit))
        }
    }

    init(timeout: TimeInterval = 25, load: @escaping Load) {
        self.timeout = timeout
        self.load = load
    }

    public func fetch(_ input: String) async throws -> SourceDocument {
        try await fetch(SourceReference(input))
    }

    public func fetch(_ reference: SourceReference) async throws -> SourceDocument {
        try Task.checkCancellation()
        let fetched = try await resolve(reference)
        try Task.checkCancellation()
        return SourceDocument(
            inputURL: reference.url, inputKind: reference.kind,
            provenance: SourceProvenance(
                kind: fetched.reference.kind, identifier: fetched.reference.identifier,
                pageURL: fetched.pageURL, fetchedURL: fetched.responseURL, linkBaseURL: fetched.linkBase,
                imageBaseURL: fetched.imageBase, repositoryReadmePath: fetched.extraction.repositoryReadmePath,
                revision: fetched.extraction.revision,
                authors: fetched.extraction.authors, publicationDate: fetched.extraction.date,
                doi: fetched.extraction.doi ?? (reference.kind == .doi ? reference.identifier : nil),
                licenseURL: fetched.extraction.licenseURL, language: fetched.extraction.language
            ),
            title: fetched.extraction.title, content: fetched.extraction.content, format: fetched.extraction.format,
            coverage: fetched.extraction.coverage, pdfURL: fetched.extraction.pdfURL,
            bibliography: fetched.extraction.bibliography, figures: fetched.extraction.figures
        )
    }

    private func get(_ url: URL, accept: String? = nil) async throws -> SourceResponse {
        try Task.checkCancellation()
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        if let accept { request.setValue(accept, forHTTPHeaderField: "Accept") }
        let response = try await load(request)
        try Task.checkCancellation()
        return response
    }

    private func resolve(_ reference: SourceReference) async throws -> Fetched {
        switch reference.route {
        case .arxiv(let id):
            return try await arxiv(reference, id: id)
        case .pmc(let id):
            return try await pmc(reference, id: id)
        case .doi(let id):
            return try await doi(reference, id: id)
        case .wikipedia(let title, let revision):
            return try await wikipedia(reference, title: title, revision: revision)
        case .github(let owner, let repository):
            return try await github(reference, owner: owner, repository: repository)
        case .web:
            let response = try await get(reference.url)
            return try web(reference, response: response)
        }
    }

    private func arxiv(_ reference: SourceReference, id: String) async throws -> Fetched {
        let html = URL(string: "https://arxiv.org/html/\(id)")!
        do {
            let response = try await get(html)
            // Some legacy /html addresses redirect to the abstract or PDF.
            if response.url.path.hasPrefix("/html/"), !response.isPDF {
                var result = try MarkupExtraction.html(response, page: response.url, style: .arxiv)
                try Self.pinArxiv(&result, id: id, response: response.url)
                return Fetched(reference, response.url, result)
            }
            if response.url.path.hasPrefix("/abs/"), !response.isPDF {
                return try arxivAbstract(reference, id: id, response: response)
            }
        } catch {
            // arXiv can advertise a paper before its HTML is generated.
            try Self.allowFallback(error, statuses: [403, 404, 406, 410, 429, 500, 502, 503, 504])
        }
        return try await arxivAbstract(reference, id: id, response: get(reference.url))
    }

    private func arxivAbstract(_ reference: SourceReference, id: String, response: SourceResponse) throws -> Fetched {
        var result = try MarkupExtraction.html(response, page: reference.url, style: .arxivAbstract)
        try Self.pinArxiv(&result, id: id, response: response.url)
        return Fetched(reference, response.url, result)
    }

    private static func pinArxiv(_ result: inout Extraction, id: String, response: URL) throws {
        func revision(_ value: String) -> String? {
            value.range(of: #"v[1-9][0-9]*(?=(?:\.pdf)?$)"#, options: .regularExpression).map { String(value[$0]) }
        }
        let requested = revision(id)
        let served = revision(response.path) ?? result.pdfURL.flatMap { revision($0.path) }
        if let requested, let served, requested != served {
            throw SourceImportError.invalidResponse(response)
        }
        result.revision = served ?? requested
        let pinnedID = requested == nil ? id + (served ?? "") : id
        result.pdfURL = URL(string: "https://arxiv.org/pdf/" + pinnedID)
    }

    private func pmc(_ reference: SourceReference, id: String) async throws -> Fetched {
        if id.hasPrefix("PMC") {
            let endpoint = URL(string:
                "https://eutils.ncbi.nlm.nih.gov/entrez/eutils/efetch.fcgi?db=pmc&id=\(id.dropFirst(3))&retmode=xml"
            )!
            do {
                return try await jats(reference, at: endpoint)
            } catch SourceImportError.noFullText {
                // Europe PMC may have a copy that NCBI does not serve through EFetch.
            } catch {
                try Self.allowFallback(error, statuses: [400, 403, 404, 429, 500, 502, 503, 504])
            }
        }
        let endpoint = URL(string: "\(Self.europePMC)/\(id)/fullTextXML")!
        do {
            return try await jats(reference, at: endpoint)
        } catch let SourceImportError.httpStatus(status, _) where status == 404 || status == 500 {
            // Europe PMC has used both codes for missing full text.
            throw SourceImportError.noFullText(reference.url)
        }
    }

    private func jats(_ reference: SourceReference, at endpoint: URL) async throws -> Fetched {
        let response = try await get(endpoint, accept: "application/xml")
        return Fetched(reference, response.url, try MarkupExtraction.jats(response, page: reference.url))
    }

    private func doi(_ reference: SourceReference, id: String) async throws -> Fetched {
        if id.hasPrefix("10.48550/arxiv."),
           let target = try? SourceReference("arxiv:" + id.dropFirst("10.48550/arxiv.".count)),
           target.kind == .arxiv {
            return try await resolve(target)
        }
        var query = URLComponents(string: Self.europePMC + "/search")!
        query.queryItems = [
            .init(name: "query", value: "DOI:\"\(id.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\""))\""),
            .init(name: "format", value: "json"), .init(name: "resultType", value: "core"),
            .init(name: "pageSize", value: "5"),
        ]
        query.percentEncodedQuery = query.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        do {
            let response = try await get(query.url!, accept: "application/json")
            let result = try Self.decode(EuropePMCHits.self, response: response)
            let ids = result.resultList.result.filter { $0.isOpenAccess == "Y" && $0.doi?.lowercased() == id }
                .flatMap { ($0.fullTextIdList?.fullTextId ?? []) + [$0.pmcid].compactMap { $0 } }
            if let fullTextID = ids.first(where: SourceReference.isPMC) {
                return try await resolve(SourceReference(fullTextID))
            }
        } catch SourceImportError.noFullText {
            // A reported open-access copy can disappear. Try the DOI resolver.
        } catch {
            try Self.allowFallback(error, statuses: [403, 404, 429, 500, 502, 503, 504])
        }

        let response = try await get(reference.url)
        if let target = try? SourceReference(response.url.absoluteString), target.kind != .doi,
           target.kind != .web, !response.isPDF {
            if case .arxiv(let arxivID) = target.route, response.url.path.hasPrefix("/html/") {
                var extraction = try MarkupExtraction.html(response, page: response.url, style: .arxiv)
                try Self.pinArxiv(&extraction, id: arxivID, response: response.url)
                return Fetched(target, response.url, extraction)
            }
            return try await resolve(target)
        }
        let target = (try? SourceReference(response.url.absoluteString)).flatMap { $0.kind == .doi ? nil : $0 }
        return try web(target ?? reference, response: response)
    }

    private func wikipedia(_ reference: SourceReference, title: String, revision: String?) async throws -> Fetched {
        let host = reference.url.host!
        let endpoint = revision.map { "https://\(host)/w/rest.php/v1/revision/\($0)/html" }
            ?? "https://\(host)/w/rest.php/v1/page/\(pathSegment(title))/html"
        let response = try await get(URL(string: endpoint)!, accept: "text/html")
        var result = try MarkupExtraction.html(response, page: reference.url, style: .wikipedia)
        result.revision = result.revision ?? revision
        if let revision, result.revision != revision {
            throw SourceImportError.invalidResponse(response.url)
        }
        let page = result.canonicalPage.flatMap { $0.host == host ? $0 : nil } ?? reference.url
        var components = URLComponents(url: page, resolvingAgainstBaseURL: false)!
        if let revision = result.revision {
            components.queryItems = [.init(name: "oldid", value: revision)]
        }
        let snapshot = components.url ?? page
        let resolved = (try? SourceReference(snapshot.absoluteString)).flatMap { $0.kind == .wikipedia ? $0 : nil }
        return Fetched(resolved ?? reference, response.url, result, pageURL: snapshot)
    }

    private func github(_ reference: SourceReference, owner: String, repository: String) async throws -> Fetched {
        let endpoint = URL(string: "https://api.github.com/repos/\(owner)/\(repository)/readme")!
        let response = try await get(endpoint, accept: "application/vnd.github+json")
        let readme = try Self.decode(GitHubReadme.self, response: response)
        guard readme.encoding == "base64",
              let bytes = Data(base64Encoded: readme.content.filter { !$0.isWhitespace }),
              let content = String(data: bytes, encoding: .utf8), !content.trimmed.isEmpty,
              let page = webURL(readme.htmlURL), page.host == "github.com",
              let raw = webURL(readme.downloadURL), raw.host == "raw.githubusercontent.com"
        else { throw SourceImportError.invalidResponse(response.url) }
        let isMarkdown = ["md", "markdown", "mdown", "mkd"].contains((readme.path as NSString).pathExtension.lowercased())
        let title = (isMarkdown ? MarkupExtraction.markdownTitle(content) : nil) ?? repository
        var extraction = Extraction(title: title, content: content, format: isMarkdown ? .markdown : .text)
        extraction.revision = readme.sha
        extraction.repositoryReadmePath = readme.path
        return Fetched(reference, response.url, extraction, pageURL: page, linkBase: page, imageBase: raw)
    }

    private func web(_ reference: SourceReference, response: SourceResponse) throws -> Fetched {
        let url = response.url
        let fallbackTitle = url.lastPathComponent.isEmpty ? url.host ?? url.absoluteString : url.lastPathComponent
        if response.isPDF {
            let result = Extraction(title: fallbackTitle, content: "", format: .text, coverage: .pdfOnly, pdfURL: url)
            return Fetched(reference, url, result, pageURL: url)
        }
        if let type = response.mimeType, ["text/plain", "text/markdown", "text/x-markdown"].contains(type) {
            guard let content = response.text, !content.trimmed.isEmpty else {
                throw SourceImportError.noReadableContent(url)
            }
            let markdown = type != "text/plain"
            let title = (markdown ? MarkupExtraction.markdownTitle(content) : nil) ?? fallbackTitle
            let result = Extraction(title: title, content: content, format: markdown ? .markdown : .text)
            return Fetched(reference, url, result, pageURL: url)
        }
        if let type = response.mimeType, !["text/html", "application/xhtml+xml"].contains(type) {
            throw SourceImportError.unsupportedContent(url)
        }
        let result = try MarkupExtraction.html(response, page: url, style: .web)
        return Fetched(reference, url, result, pageURL: url)
    }

    private static func decode<T: Decodable>(_ type: T.Type, response: SourceResponse) throws -> T {
        do { return try JSONDecoder().decode(type, from: response.data) }
        catch { throw SourceImportError.invalidResponse(response.url) }
    }

    private static func allowFallback(_ error: Error, statuses: Set<Int>) throws {
        switch error {
        case SourceImportError.httpStatus(let status, _) where statuses.contains(status): return
        case SourceImportError.timedOut, SourceImportError.networkFailure,
             SourceImportError.noReadableContent, SourceImportError.invalidResponse: return
        default: throw error
        }
    }
}

private struct Fetched {
    let reference: SourceReference
    let responseURL: URL
    let extraction: Extraction
    let pageURL: URL
    let linkBase: URL
    let imageBase: URL

    init(
        _ reference: SourceReference, _ responseURL: URL, _ extraction: Extraction, pageURL: URL? = nil,
        linkBase: URL? = nil, imageBase: URL? = nil
    ) {
        self.reference = reference
        self.responseURL = responseURL
        self.extraction = extraction
        self.pageURL = pageURL ?? reference.url
        self.linkBase = linkBase ?? pageURL ?? reference.url
        self.imageBase = imageBase ?? linkBase ?? pageURL ?? reference.url
    }
}

private struct EuropePMCHits: Decodable {
    let resultList: Results

    struct Results: Decodable { let result: [Hit] }
    struct Hit: Decodable {
        let doi: String?
        let isOpenAccess: String?
        let pmcid: String?
        let fullTextIdList: Identifiers?
    }
    struct Identifiers: Decodable { let fullTextId: [String] }
}

private struct GitHubReadme: Decodable {
    let content: String
    let encoding: String
    let path: String
    let htmlURL: String
    let downloadURL: String
    let sha: String?

    enum CodingKeys: String, CodingKey {
        case content, encoding, path, sha
        case htmlURL = "html_url"
        case downloadURL = "download_url"
    }
}
