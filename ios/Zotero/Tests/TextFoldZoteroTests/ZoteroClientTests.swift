import Foundation
import XCTest
@testable import TextFoldZotero

final class ZoteroClientTests: XCTestCase {
    private let personal = ZoteroLibrary(kind: .personal, number: 42, name: "Personal Library")
    private let syntheticKey = "fixture-key"

    func testAuthorizationLibrariesAndNestedCollections() async throws {
        let transport = StubTransport([
            .init("/keys/current", body: #"{"userID":42,"access":{"user":{"library":true}}}"#),
            .init("/users/42/groups?limit=50", body: #"[{"id":11,"data":{"name":"Research"}}]"#,
                  headers: ["Link": #"</users/42/groups?limit=50&start=50>; rel="next""#]),
            .init("/users/42/groups?limit=50&start=50", body: #"[{"id":12,"data":{"name":"Archive"}}]"#),
            .init("/users/42/collections/top?limit=50", body: #"[{"key":"PERSONAL","data":{"name":"Reading"}}]"#),
            .init("/groups/11/collections/top?limit=50", body: #"[{"key":"GROUPTOP","data":{"name":"Projects"}}]"#),
            .init("/groups/11/collections/GROUPTOP/collections?limit=50",
                  body: #"[{"key":"SUBFOLDR","data":{"name":"Notes"}}]"#),
            .init("/groups/11/collections/SUBFOLDR/items/top?limit=50",
                  body: #"[{"key":"PAPER012","data":{"itemType":"journalArticle","title":"Paper"}}]"#),
        ])
        let client = try ZoteroClient(apiKey: " \(syntheticKey)\n", transport: transport)
        let libraries = try await client.libraries()
        XCTAssertEqual(libraries.map(\.id), ["users/42", "groups/11", "groups/12"])
        XCTAssertEqual(libraries.map(\.name), ["Personal Library", "Research", "Archive"])
        let collections = try await client.collections(in: libraries[0])
        XCTAssertEqual(collections.map(\.name), ["Reading"])
        let group = try await client.collections(in: libraries[1])
        let child = try await client.collections(in: libraries[1], parent: XCTUnwrap(group.first))
        XCTAssertEqual(child.map(\.name), ["Notes"])
        let items = try await client.items(in: libraries[1], collection: XCTUnwrap(child.first))
        XCTAssertEqual(items.items.map(\.key), ["PAPER012"])
        await transport.assertFinished()
    }

    func testRejectedAndGroupOnlyKeys() async throws {
        let rejected = StubTransport([.init("/keys/current", status: 403)])
        let invalid = try ZoteroClient(apiKey: syntheticKey, transport: rejected)
        do {
            _ = try await invalid.libraries()
            XCTFail("A rejected key must not load libraries")
        } catch { XCTAssertEqual(error as? ZoteroError, .invalidKey) }
        await rejected.assertFinished()
        XCTAssertThrowsError(try ZoteroClient(apiKey: " \n", transport: rejected)) {
            XCTAssertEqual($0 as? ZoteroError, .missingKey)
        }

        let transport = StubTransport([
            .init("/keys/current", body: #"{"userID":42,"access":{"groups":{"11":{"library":true}}}}"#),
            .init("/users/42/groups?limit=50", body: #"[{"id":11,"data":{"name":"Research"}}]"#),
            .init("/groups/11/collections/top?limit=50", status: 403),
        ])
        let client = try ZoteroClient(apiKey: syntheticKey, transport: transport)
        let libraries = try await client.libraries()
        XCTAssertEqual(libraries.map(\.id), ["groups/11"])
        do {
            _ = try await client.collections(in: XCTUnwrap(libraries.first))
            XCTFail("Missing group permission should be reported")
        } catch { XCTAssertEqual(error as? ZoteroError, .forbidden) }
        await transport.assertFinished()
    }

    func testItemPaginationPreservesScopeAndRejectsOffOriginLinks() async throws {
        let prefix = "/users/42/items/top"
        let transport = StubTransport([
            .init(prefix + "?limit=50", body: #"[{"key":"PAPER001","data":{"itemType":"book"}}]"#,
                  headers: ["Link": #"<https://api.zotero.org/users/42/items/top?limit=50&start=50>; rel="next", <https://www.zotero.org/>; rel="alternate""#]),
            .init(prefix + "?limit=50&start=50", body: #"[{"key":"PAPER002","data":{"itemType":"book"}}]"#),
            .init(prefix + "?limit=50", body: #"[]"#,
                  headers: ["Link": #"<https://example.test/users/42/items/top?start=50>; rel="next""#]),
        ])
        let client = try ZoteroClient(apiKey: syntheticKey, transport: transport)
        let first = try await client.items(in: personal)
        XCTAssertEqual(first.items.map(\.key), ["PAPER001"])
        let second = try await client.items(in: personal, continuingAt: XCTUnwrap(first.next))
        XCTAssertEqual(second.items.map(\.key), ["PAPER002"])
        XCTAssertNil(second.next)
        do {
            _ = try await client.items(in: personal)
            XCTFail("An off-origin pagination URL must fail")
        } catch { XCTAssertEqual(error as? ZoteroError, .invalidResponse) }
        await transport.assertFinished()
    }

    func testAttachmentHandoffUsesKeyOnlyForInitialRequestAndCleansUp() async throws {
        let transport = StubTransport([
            .init("/users/42/items/PAPER001/children?limit=50", body: """
                [
                  {"key":"ATTACH01","data":{"itemType":"attachment","parentItem":"PAPER001","linkMode":"imported_file","filename":"review.pdf"}},
                  {"key":"ATTACH02","data":{"itemType":"attachment","parentItem":"OTHER001","linkMode":"imported_file"}},
                  {"key":"NOTE0001","data":{"itemType":"note","parentItem":"PAPER001"}}
                ]
                """),
            .init("/users/42/items/ATTACH01/file", status: 302,
                  headers: ["Location": "https://storage.example.test/document?signature=fixture",
                            "Zotero-File-Compressed": "No"], file: true),
            .init("/document?signature=fixture", status: 307, host: "storage.example.test",
                  headers: ["Location": "https://cdn.example.test/document"], file: true),
            .init("/document", host: "cdn.example.test", body: "%PDF-fixture",
                  headers: ["Content-Type": "application/pdf"], file: true),
        ])
        let client = try ZoteroClient(apiKey: syntheticKey, transport: transport)
        let item = try paper()
        let children = try await client.attachments(for: item, in: personal)
        XCTAssertEqual(children.map(\.key), ["ATTACH01"])
        let attachment = try XCTUnwrap(children.first)
        let reference = ZoteroReference(library: personal, item: item, attachment: attachment)
        XCTAssertEqual(reference.libraryID, "users/42")
        XCTAssertEqual(reference.itemKey, "PAPER001")
        XCTAssertEqual(reference.attachmentKey, "ATTACH01")
        XCTAssertEqual(reference.citekey, "paper2026")
        XCTAssertEqual(reference.title, "Paper")
        XCTAssertEqual(reference.sourceURL?.absoluteString, "https://journal.example.test/article")
        let handoff = Handoff()
        try await client.importAttachment(attachment, of: item, in: personal) { source in
            guard case .file(let url, let name, let importedReference) = source else {
                return XCTFail("Expected a local file")
            }
            XCTAssertEqual(name, "review.pdf")
            XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "%PDF-fixture")
            XCTAssertEqual(importedReference, reference)
            await handoff.record(url)
        }
        let importedURL = await handoff.url
        XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(importedURL).path))
        await transport.assertFinished()
    }

    func testUnavailableArchiveAndInsecureRedirectGiveActionableErrors() async throws {
        let path = "/users/42/items/ATTACH01/file"
        let transport = StubTransport([
            .init(path, status: 404, file: true),
            .init(path, status: 302, headers: ["Zotero-File-Compressed": "Yes",
                                               "Location": "https://storage.example.test/snapshot"], file: true),
            .init(path, status: 302, headers: ["Location": "http://storage.example.test/document"], file: true),
        ])
        let client = try ZoteroClient(apiKey: syntheticKey, transport: transport)
        let attachment = try JSONDecoder().decode(ZoteroItem.self, from: Data(
            #"{"key":"ATTACH01","data":{"itemType":"attachment","parentItem":"PAPER001","linkMode":"imported_file"}}"#.utf8
        ))
        for expected in [ZoteroError.unavailableFile, .unsupportedArchive, .unsafeRedirect] {
            do {
                try await client.importAttachment(attachment, of: paper(), in: personal) { _ in
                    XCTFail("Unusable files must never reach the importer")
                }
                XCTFail("Expected \(expected)")
            } catch { XCTAssertEqual(error as? ZoteroError, expected) }
        }
        await transport.assertFinished()
    }

    func testBackoffStopsFurtherRequests() async throws {
        let transport = StubTransport([.init("/users/42/items/top?limit=50", status: 429,
                                             headers: ["Retry-After": "600"])])
        let client = try ZoteroClient(apiKey: syntheticKey, transport: transport)
        for _ in 0..<2 {
            do {
                _ = try await client.items(in: personal)
                XCTFail("Expected backoff")
            } catch { XCTAssertEqual(error as? ZoteroError, .throttled) }
        }
        await transport.assertFinished()
    }

    private func paper() throws -> ZoteroItem {
        try JSONDecoder().decode(ZoteroItem.self, from: Data(
            #"{"key":"PAPER001","data":{"itemType":"journalArticle","title":"Paper","url":"https://journal.example.test/article","extra":"Other field: X\nCitation Key: paper2026"}}"#.utf8
        ))
    }
}

private actor Handoff {
    private(set) var url: URL?
    func record(_ value: URL) { url = value }
}

private actor StubTransport: ZoteroTransport {
    struct Step {
        let path: String
        let status: Int
        let host: String
        let body: String
        let headers: [String: String]
        let file: Bool

        init(
            _ path: String, status: Int = 200, host: String = "api.zotero.org",
            body: String = "", headers: [String: String] = [:], file: Bool = false
        ) {
            self.path = path
            self.status = status
            self.host = host
            self.body = body
            self.headers = headers
            self.file = file
        }
    }

    private var steps: [Step]
    private var files: [URL] = []
    init(_ steps: [Step]) { self.steps = steps }

    func data(for request: URLRequest) throws -> (Data, HTTPURLResponse) {
        try respond(to: request, file: false)
    }

    func download(for request: URLRequest) throws -> (URL, HTTPURLResponse) {
        let (data, response) = try respond(to: request, file: true)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try data.write(to: file)
        files.append(file)
        return (file, response)
    }

    func assertFinished() {
        XCTAssertTrue(steps.isEmpty, "Unused steps: \(steps.map(\.path))")
        for file in files { XCTAssertFalse(FileManager.default.fileExists(atPath: file.path)) }
    }

    private func respond(to request: URLRequest, file: Bool) throws -> (Data, HTTPURLResponse) {
        let step = try XCTUnwrap(steps.first, "Unexpected request")
        steps.removeFirst()
        let url = try XCTUnwrap(request.url)
        let origin = "https://\(step.host)"
        XCTAssertEqual(url.absoluteString, origin + step.path)
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(file, step.file)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Zotero-API-Key"), step.host == "api.zotero.org" ? "fixture-key" : nil)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Zotero-API-Version"), step.host == "api.zotero.org" ? "3" : nil)
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
        return (Data(step.body.utf8), try XCTUnwrap(HTTPURLResponse(
            url: url, statusCode: step.status, httpVersion: "HTTP/1.1", headerFields: step.headers
        )))
    }
}
