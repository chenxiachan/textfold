import CryptoKit
import Foundation
import XCTest
@testable import TextFoldTransfer

final class TransferTests: XCTestCase {
    private let revision = String(repeating: "a", count: 64)
    private let bundleID = String(repeating: "1", count: 32)
    private let first = "md-graphs"
    private let second = "md-paths"

    private func directory() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        return root
    }

    private func fixture(at folder: URL, extra: String? = nil) throws {
        var documents: [[String: Any]] = []
        for id in [first, second] {
            let root = folder.appendingPathComponent("documents/\(id)")
            let paths = ["reader.html", "document.json", "notes.json", "files/original.docx", "files/img/attachment.bin"]
            var files: [[String: Any]] = []
            for name in paths {
                let content = Data("\(id):\(name)".utf8)
                let path = root.appendingPathComponent(name)
                try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
                try content.write(to: path)
                files.append(["path": name, "size": content.count,
                              "sha256": SHA256.hash(data: content).map { String(format: "%02x", $0) }.joined()])
            }
            if let extra, id == first {
                files.append(["path": extra, "size": 0, "sha256": revision])
            }
            documents.append(["id": id, "title": id, "revision": revision, "files": files])
        }
        let manifest: [String: Any] = ["format": "textfold/mobile-bundle", "version": 1,
                                       "bundle": bundleID, "documents": documents]
        try JSONSerialization.data(withJSONObject: manifest).write(to: folder.appendingPathComponent("manifest.json"))
    }

    func testCopyMultipleDocumentsFromFilesAndCreateReturnFile() throws {
        let folder = try directory()
        let source = folder.appendingPathComponent("from-desktop")
        let destination = folder.appendingPathComponent("local-copy")
        try fixture(at: source)
        let bundle = try TransferBundle.copyFromFiles(source, to: destination)
        XCTAssertEqual(bundle.documents.map(\.id), [first, second])
        let reader = try bundle.readerURL(for: second)
        XCTAssertTrue(reader.path.hasPrefix(destination.path))
        XCTAssertEqual(try String(contentsOf: reader, encoding: .utf8), "\(second):reader.html")
        let original = try XCTUnwrap(bundle.documents.first?.originalPaths.first)
        XCTAssertEqual(try Data(contentsOf: bundle.fileURL(original, for: first)), Data("\(first):files/original.docx".utf8))
        let json = """
        {"format":"textfold/mobile-edits","version":1,"bundle":"\(bundleID)","document":"\(first)","revision":"\(revision)","changes":[]}
        """
        let edits = try TransferEditsFile(readerJSON: json, bundle: bundle, documentID: first)
        XCTAssertEqual(edits.data, Data(json.utf8))
        XCTAssertThrowsError(try TransferEditsFile(readerJSON: json, bundle: bundle, documentID: second))
        XCTAssertThrowsError(try TransferBundle.copyFromFiles(source, to: destination))
        XCTAssertEqual(try String(contentsOf: reader, encoding: .utf8), "\(second):reader.html")
    }

    func testTraversalAndSymlinkDoNotPublishDestination() throws {
        let folder = try directory()
        let source = folder.appendingPathComponent("from-desktop")
        let destination = folder.appendingPathComponent("local-copy")
        try fixture(at: source, extra: "../other-document")
        XCTAssertThrowsError(try TransferBundle.copyFromFiles(source, to: destination))
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))

        try fixture(at: source)
        let reader = source.appendingPathComponent("documents/\(first)/reader.html")
        let outside = folder.appendingPathComponent("outside.html")
        try FileManager.default.moveItem(at: reader, to: outside)
        try FileManager.default.createSymbolicLink(at: reader, withDestinationURL: outside)
        XCTAssertThrowsError(try TransferBundle.copyFromFiles(source, to: destination))
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }

    func testAlteredAndMissingFilesDoNotPublishDestination() throws {
        let folder = try directory()
        let source = folder.appendingPathComponent("from-desktop")
        let destination = folder.appendingPathComponent("local-copy")
        try fixture(at: source)
        let reader = source.appendingPathComponent("documents/\(first)/reader.html")
        let size = try Data(contentsOf: reader).count
        try Data(repeating: 0, count: size).write(to: reader)
        XCTAssertThrowsError(try TransferBundle.copyFromFiles(source, to: destination))
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        try FileManager.default.removeItem(at: reader)
        XCTAssertThrowsError(try TransferBundle.copyFromFiles(source, to: destination))
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }

    func testRealDesktopExport() throws {
        guard let path = ProcessInfo.processInfo.environment["TEXTFOLD_TRANSFER_FIXTURE"] else {
            throw XCTSkip("Set TEXTFOLD_TRANSFER_FIXTURE to check a desktop CLI export.")
        }
        let folder = try directory()
        let bundle = try TransferBundle.copyFromFiles(URL(fileURLWithPath: path), to: folder.appendingPathComponent("imported"))
        XCTAssertGreaterThanOrEqual(bundle.documents.count, 2)
        for document in bundle.documents {
            let html = try String(contentsOf: bundle.readerURL(for: document.id), encoding: .utf8)
            XCTAssertTrue(html.contains("window.textfoldTransferEdits"))
            let data = try Data(contentsOf: bundle.fileURL("document.json", for: document.id))
            let root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let meta = try XCTUnwrap(root["meta"] as? [String: Any])
            XCTAssertEqual(meta["id"] as? String, document.id)
            XCTAssertFalse(document.originalPaths.isEmpty)
        }
    }
}
