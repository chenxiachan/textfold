import Foundation
import XCTest
@testable import TextFoldSourcesImport

final class SourceImporterTests: XCTestCase {
    func testReferenceNormalization() throws {
        let cases: [(String, String, SourceKind)] = [
            (" arXiv: 2501.01234v2 ", "https://arxiv.org/abs/2501.01234v2", .arxiv),
            ("https://www.arxiv.org/pdf/2501.01234v2.pdf#page=2", "https://arxiv.org/abs/2501.01234v2", .arxiv),
            ("hep-th/9901001", "https://arxiv.org/abs/hep-th/9901001", .arxiv),
            ("https://europepmc.org/article/PMC/PMC7778976", "https://pmc.ncbi.nlm.nih.gov/articles/PMC7778976/", .pmc),
            ("pmc7778976", "https://pmc.ncbi.nlm.nih.gov/articles/PMC7778976/", .pmc),
            ("https://www.ebi.ac.uk/europepmc/webservices/rest/PMC7778976/fullTextXML",
             "https://pmc.ncbi.nlm.nih.gov/articles/PMC7778976/", .pmc),
            ("PPR1212834", "https://europepmc.org/article/PPR/PPR1212834", .pmc),
            ("https://dx.doi.org/10.1234/A%2FB%23C?utm_source=x", "https://doi.org/10.1234/a/b%23c", .doi),
            ("DOI: 10.1234/XYZ", "https://doi.org/10.1234/xyz", .doi),
            ("https://fr.m.wikipedia.org/w/index.php?title=Caf%C3%A9+au+lait&oldid=42#Sources",
             "https://fr.wikipedia.org/wiki/Caf%C3%A9_au_lait?oldid=42", .wikipedia),
            ("https://github.com/Apple/Swift.git/blob/main/README.md#start", "https://github.com/apple/swift", .github),
            ("github:Apple/Swift", "https://github.com/apple/swift", .github),
            ("HTTPS://Example.COM:443/a%2Fb?q=one%20two#part", "https://example.com/a%2Fb?q=one%20two", .web),
            ("example.com", "https://example.com/", .web),
        ]
        for (input, url, kind) in cases {
            let reference = try SourceReference(input)
            XCTAssertEqual(reference.url.absoluteString, url, input)
            XCTAssertEqual(reference.kind, kind, input)
            XCTAssertEqual(try SourceReference(url), reference, input)
        }
        for invalid in ["", "arXiv:no", "not a URL", "file:///etc/hosts", "https://a:b@example.com", "github:apple/.."] {
            XCTAssertThrowsError(try SourceReference(invalid), invalid)
        }
    }

    func testArxivFullTextUsesFetchedURLForLinksAndFigures() async throws {
        let final = URL(string: "https://arxiv.org/html/2501.01234v3")!
        let importer = SourceImporter { request in
            XCTAssertEqual(request.url?.absoluteString, "https://arxiv.org/html/2501.01234")
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            return try Self.fixture("arxiv.html", url: final)
        }
        let doc = try await importer.fetch("2501.01234")
        XCTAssertEqual(doc.inputURL.absoluteString, "https://arxiv.org/abs/2501.01234")
        XCTAssertEqual(doc.provenance.fetchedURL, final)
        XCTAssertEqual(doc.provenance.revision, "v3")
        XCTAssertEqual(doc.provenance.authors, ["M. Rivera"])
        XCTAssertEqual(doc.title, "Measurements & meaning")
        XCTAssertEqual(doc.coverage, .fullText)
        XCTAssertEqual(doc.pdfURL?.absoluteString, "https://arxiv.org/pdf/2501.01234v3")
        XCTAssertTrue(doc.content.contains("$x_1+x_2$"))
        XCTAssertTrue(doc.content.contains(#"cost of \$5"#))
        XCTAssertTrue(doc.content.contains("[earlier observation](<https://arxiv.org/html/2501.01234v3#bib1>)"))
        XCTAssertFalse(doc.content.contains("Browse arXiv"))
        XCTAssertEqual(doc.figures.first?.imageURLs.first?.absoluteString, "https://arxiv.org/html/assets/plot.png")
        XCTAssertEqual(doc.bibliography.first?.doi, "10.1234/earlier")
    }

    func testArxivAbstractFallbackHasExplicitCoverage() async throws {
        let importer = SourceImporter { request in
            let url = try XCTUnwrap(request.url)
            if url.path.hasPrefix("/html/") { throw SourceImportError.httpStatus(404, url) }
            return SourceResponse(url: url, mimeType: "text/html", data: Data("""
            <html><head><meta name="citation_title" content="A useful abstract">
            <meta name="citation_author" content="M. Rivera"></head><body>
            <main>Site text <blockquote class="abstract"><p>The authors' measurements.</p></blockquote></main>
            </body></html>
            """.utf8))
        }
        let doc = try await importer.fetch("arXiv:1301.12345v1")
        XCTAssertEqual(doc.title, "A useful abstract")
        XCTAssertEqual(doc.coverage, .abstract)
        XCTAssertEqual(doc.provenance.revision, "v1")
        XCTAssertEqual(doc.pdfURL?.absoluteString, "https://arxiv.org/pdf/1301.12345v1")
        XCTAssertEqual(doc.content, "> The authors' measurements.")
    }

    func testPMCProvidesJATSMetadataAndScholarlyStructure() async throws {
        let importer = SourceImporter { request in
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(url.host, "eutils.ncbi.nlm.nih.gov")
            XCTAssertTrue(url.absoluteString.contains("db=pmc&id=7778976&retmode=xml"))
            return try Self.fixture("pmc.xml", url: url)
        }
        let doc = try await importer.fetch("PMC7778976")
        XCTAssertEqual(doc.title, "Mesures exactes & repères")
        XCTAssertEqual(doc.provenance.authors, ["Lucía Díaz"])
        XCTAssertEqual(doc.provenance.language, "fr")
        XCTAssertEqual(doc.provenance.publicationDate, "2025-04-02")
        XCTAssertEqual(doc.provenance.doi, "10.1234/mesures")
        XCTAssertEqual(doc.provenance.licenseURL?.absoluteString, "https://creativecommons.org/licenses/by/4.0/")
        XCTAssertEqual(doc.pdfURL?.absoluteString, "https://papers.example/paper.pdf")
        XCTAssertTrue(doc.content.contains("## Résultats"))
        XCTAssertTrue(doc.content.contains("Résumé *littéral*."))
        XCTAssertTrue(doc.content.contains("[data](<https://papers.example/data?a=1&b=2>)"))
        XCTAssertTrue(doc.content.contains("PMC7778976/#r1"))
        XCTAssertTrue(doc.content.contains("$x_i^2$"))
        XCTAssertTrue(doc.content.contains("| Key | Value |"))
        XCTAssertEqual(doc.bibliography.first?.id, "r1")
        XCTAssertEqual(doc.bibliography.first?.label, "1.")
        XCTAssertEqual(doc.bibliography.first?.doi, "10.1234/source")
        XCTAssertEqual(doc.figures.first?.caption, "Figure 1. Valeurs comparées.")
        XCTAssertEqual(doc.figures.first?.assetReferences, ["chart.jpg"])
        XCTAssertEqual(doc.figures.first?.imageURLs, [])
        XCTAssertEqual(try JSONDecoder().decode(SourceDocument.self, from: JSONEncoder().encode(doc)), doc)
    }

    func testDOIUsesOnlyMatchingOpenFullTextAndMaintainsInputIdentity() async throws {
        let importer = SourceImporter { request in
            let url = try XCTUnwrap(request.url)
            if url.path.hasSuffix("/search") {
                let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
                XCTAssertEqual(query?.first { $0.name == "query" }?.value, #"DOI:"10.1234/mesures""#)
                return SourceResponse(url: url, data: Data("""
                {"resultList":{"result":[
                  {"doi":"10.1234/unrelated","isOpenAccess":"Y","pmcid":"PMC9999999"},
                  {"doi":"10.1234/mesures","isOpenAccess":"N","pmcid":"PMC8888888"},
                  {"doi":"10.1234/MESURES","isOpenAccess":"Y","fullTextIdList":{"fullTextId":["PMC7778976"]}}
                ]}}
                """.utf8))
            }
            XCTAssertTrue(url.absoluteString.contains("id=7778976"))
            return try Self.fixture("pmc.xml", url: url)
        }
        let doc = try await importer.fetch("https://doi.org/10.1234/MESURES")
        XCTAssertEqual(doc.inputKind, .doi)
        XCTAssertEqual(doc.inputURL.absoluteString, "https://doi.org/10.1234/mesures")
        XCTAssertEqual(doc.provenance.kind, .pmc)
        XCTAssertEqual(doc.provenance.identifier, "PMC7778976")
        XCTAssertEqual(doc.coverage, .fullText)
    }

    func testDOIFallsBackToPublisherAndPreservesDirectPDF() async throws {
        let importer = SourceImporter { request in
            let url = try XCTUnwrap(request.url)
            if url.path.hasSuffix("/search") {
                throw SourceImportError.timedOut(url)
            }
            XCTAssertEqual(url.host, "doi.org")
            let final = URL(string: "https://publisher.example/open/paper.pdf")!
            return SourceResponse(url: final, mimeType: "application/pdf", data: Data(), isPDF: true)
        }
        let doc = try await importer.fetch("10.1234/example")
        XCTAssertEqual(doc.inputKind, .doi)
        XCTAssertEqual(doc.provenance.kind, .web)
        XCTAssertEqual(doc.provenance.doi, "10.1234/example")
        XCTAssertEqual(doc.coverage, .pdfOnly)
        XCTAssertEqual(doc.pdfURL, doc.provenance.fetchedURL)
        XCTAssertTrue(doc.content.isEmpty)
    }

    func testWikipediaPinsResolvedRevisionAndRebasesParsoidLinks() async throws {
        let importer = SourceImporter { request in
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(url.absoluteString, "https://fr.wikipedia.org/w/rest.php/v1/revision/42/html")
            return try Self.fixture("wiki.html", url: url)
        }
        let doc = try await importer.fetch("fr.m.wikipedia.org/wiki/Alias?oldid=42")
        XCTAssertEqual(doc.inputURL.absoluteString, "https://fr.wikipedia.org/wiki/Alias?oldid=42")
        XCTAssertEqual(doc.provenance.pageURL.absoluteString, "https://fr.wikipedia.org/wiki/Caf%C3%A9_et_th%C3%A9?oldid=42")
        XCTAssertEqual(doc.provenance.revision, "42")
        XCTAssertEqual(doc.provenance.language, "fr")
        XCTAssertEqual(doc.title, "Café et thé")
        XCTAssertTrue(doc.content.contains("[et thé](<https://fr.wikipedia.org/wiki/Th%C3%A9>)"))
        XCTAssertTrue(doc.content.contains("?oldid=42#cite_note-1"))
        XCTAssertEqual(doc.bibliography.first?.text, "Une source.")
        XCTAssertEqual(doc.figures.first?.imageURLs.first?.host, "upload.wikimedia.org")
    }

    func testGitHubPreservesMarkdownAndReadmeLinkBases() async throws {
        let readme = #"""
        # Public project

        `literal _symbols_` [Docs](../docs/guide.md)
        ![A figure](figures/map.png)
        """# + "\n"
        let importer = SourceImporter { request in
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(url.absoluteString, "https://api.github.com/repos/owner/repo/readme")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/vnd.github+json")
            let body = try JSONSerialization.data(withJSONObject: [
                "content": Data(readme.utf8).base64EncodedString(options: .lineLength64Characters),
                "encoding": "base64", "sha": "fixture-revision", "path": ".github/README.md",
                "html_url": "https://github.com/Owner/Repo/blob/trunk/.github/README.md",
                "download_url": "https://raw.githubusercontent.com/Owner/Repo/trunk/.github/README.md",
            ])
            return SourceResponse(url: url, mimeType: "application/json", data: body)
        }
        let doc = try await importer.fetch("https://github.com/Owner/Repo/issues/1")
        XCTAssertEqual(doc.title, "Public project")
        XCTAssertEqual(doc.content, readme)
        XCTAssertEqual(doc.provenance.revision, "fixture-revision")
        XCTAssertEqual(doc.provenance.linkBaseURL.path, "/Owner/Repo/blob/trunk/.github/README.md")
        XCTAssertEqual(doc.provenance.imageBaseURL.host, "raw.githubusercontent.com")
        XCTAssertEqual(doc.provenance.resolveURL("../docs/guide.md")?.absoluteString,
                       "https://github.com/Owner/Repo/blob/trunk/docs/guide.md")
        XCTAssertEqual(doc.provenance.resolveURL("/figures/map.png", image: true)?.absoluteString,
                       "https://raw.githubusercontent.com/Owner/Repo/trunk/figures/map.png")
    }

    func testWebRetainsCodeTableLiteralTextAndSafeLinks() async throws {
        let final = URL(string: "https://fixture.invalid/pages/index.html")!
        let importer = SourceImporter { _ in try Self.fixture("web.html", url: final) }
        let doc = try await importer.fetch("https://fixture.invalid/start#offset")
        XCTAssertEqual(doc.inputURL.absoluteString, "https://fixture.invalid/start")
        XCTAssertEqual(doc.title, "文字とリンク")
        XCTAssertEqual(doc.provenance.pageURL, final)
        XCTAssertEqual(doc.provenance.language, "ja")
        XCTAssertEqual(doc.pdfURL?.absoluteString, "https://fixture.invalid/manual.pdf")
        XCTAssertTrue(doc.content.contains(#"\[literal\] \_underscores\_ &amp; &lt;tags&gt;"#))
        XCTAssertTrue(doc.content.contains("[a link](<https://fixture.invalid/assets/doc(1).html?q=a&b=c>)"))
        XCTAssertTrue(doc.content.contains("[a fragment](<https://fixture.invalid/pages/index.html#section>)"))
        XCTAssertTrue(doc.content.contains("````swift\nlet fence = \"```\"\n    let indent = 2\n````"))
        XCTAssertTrue(doc.content.contains(#"| A\|B | 3 |"#))
        XCTAssertTrue(doc.content.contains(##"\# Plain text"##))
        XCTAssertTrue(doc.content.contains(#"1\. Plain text"#))
        for excluded in ["javascript:", "Site navigation", "Site footer", "Hidden content", "Injected content"] {
            XCTAssertFalse(doc.content.contains(excluded), excluded)
        }
    }

    func testCancellationDoesNotTriggerFallback() async throws {
        let started = AsyncStream<Void>.makeStream()
        let suspended = AsyncStream<Void>.makeStream()
        let importer = SourceImporter { request in
            XCTAssertEqual(request.url?.path, "/html/2501.01234")
            started.continuation.yield(())
            for await _ in suspended.stream {}
            try Task.checkCancellation()
            throw SourceImportError.invalidReference
        }
        let task = Task { try await importer.fetch("2501.01234") }
        for await _ in started.stream { break }
        task.cancel()
        defer {
            started.continuation.finish()
            suspended.continuation.finish()
        }
        do {
            _ = try await task.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {}
    }

    func testNetworkAndUnsupportedContentFailuresStayTyped() async throws {
        let failure = SourceImporter { request in
            throw SourceImportError.timedOut(try XCTUnwrap(request.url))
        }
        let url = URL(string: "https://fixture.invalid/")!
        do {
            _ = try await failure.fetch(url.absoluteString)
            XCTFail("Expected timeout")
        } catch let error as SourceImportError {
            XCTAssertEqual(error, .timedOut(url))
        }
        let unsupported = SourceImporter { _ in
            SourceResponse(url: url, mimeType: "image/png", data: Data([0x89]))
        }
        do {
            _ = try await unsupported.fetch(url.absoluteString)
            XCTFail("Expected unsupported content error")
        } catch let error as SourceImportError {
            XCTAssertEqual(error, .unsupportedContent(url))
        }
    }

    func testTransportLimitsAndTimeoutMapping() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [TransportFixtureProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let transport = SourceTransport()
        let base = URL(string: "https://transport.invalid/")!
        let text = base.appendingPathComponent("text")
        do {
            _ = try await transport.load(URLRequest(url: text), session: session, byteLimit: 4)
            XCTFail("Expected response limit")
        } catch let error as SourceImportError {
            XCTAssertEqual(error, .responseTooLarge(text, limit: 4))
        }
        let timeout = base.appendingPathComponent("timeout")
        do {
            _ = try await transport.load(URLRequest(url: timeout), session: session, byteLimit: 4)
            XCTFail("Expected timeout")
        } catch let error as SourceImportError {
            XCTAssertEqual(error, .timedOut(timeout))
        }
        let pdf = base.appendingPathComponent("pdf")
        let response = try await transport.load(URLRequest(url: pdf), session: session, byteLimit: 5)
        XCTAssertTrue(response.isPDF)
        XCTAssertTrue(response.data.isEmpty)
    }

    func testLivePublicSources() async throws {
        guard ProcessInfo.processInfo.environment["TEXTFOLD_SOURCES_LIVE"] == "1" else {
            throw XCTSkip("Set TEXTFOLD_SOURCES_LIVE=1 to use public endpoints.")
        }
        let importer = SourceImporter(timeout: 20)
        let sources: [(String, SourceKind, String)] = [
            ("1706.03762", .arxiv, "Attention Is All You Need"),
            ("PMC7778976", .pmc, "Europe PMC in 2020"),
            ("10.1093/nar/gkaa994", .pmc, "Europe PMC in 2020"),
            ("https://en.wikipedia.org/wiki/Swift_(programming_language)", .wikipedia, "Swift"),
            ("https://github.com/octocat/Hello-World", .github, "hello-world"),
            ("https://example.com/", .web, "Example Domain"),
        ]
        await withTaskGroup(of: Void.self) { group in
            for (input, kind, title) in sources {
                group.addTask {
                    do {
                        let doc = try await importer.fetch(input)
                        XCTAssertEqual(doc.provenance.kind, kind, input)
                        XCTAssertEqual(doc.coverage, .fullText, input)
                        XCTAssertTrue(doc.title.localizedCaseInsensitiveContains(title), doc.title)
                        XCTAssertFalse(doc.content.isEmpty, input)
                        if kind == .arxiv || kind == .pmc || kind == .wikipedia {
                            XCTAssertFalse(doc.bibliography.isEmpty, input)
                        }
                        if kind == .arxiv {
                            XCTAssertFalse(doc.figures.isEmpty, input)
                            let revision = try XCTUnwrap(doc.provenance.revision)
                            XCTAssertTrue(doc.pdfURL?.absoluteString.hasSuffix(revision) == true, input)
                        }
                        print("Public fetch \(kind.rawValue): \(doc.title) [\(doc.provenance.fetchedURL)]")
                    } catch {
                        XCTFail("\(input): \(error)")
                    }
                }
            }
        }
    }

    private static func fixture(_ name: String, url: URL) throws -> SourceResponse {
        let file = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures"))
        return SourceResponse(url: url, data: try Data(contentsOf: file))
    }
}

private final class TransportFixtureProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "transport.invalid"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        if url.path == "/timeout" {
            client?.urlProtocol(self, didFailWithError: URLError(.timedOut))
            return
        }
        let body = url.path == "/pdf" ? "%PDF-1.7" : "Plain text"
        let response = HTTPURLResponse(
            url: url, statusCode: 200, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "text/plain; charset=utf-8"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
