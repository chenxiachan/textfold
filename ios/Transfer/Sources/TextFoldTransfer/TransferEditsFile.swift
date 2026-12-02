import SwiftUI
import UniformTypeIdentifiers

/// Wraps the JSON returned by `window.textfoldTransferEdits()` for File Exporter.
public struct TransferEditsFile: FileDocument {
    public static var readableContentTypes: [UTType] { [.json] }
    public let data: Data

    public init(readerJSON: String, bundle: TransferBundle, documentID: String) throws {
        let data = Data(readerJSON.utf8)
        guard let doc = bundle.documents.first(where: { $0.id == documentID }) else {
            throw TransferError.unknownDocument(documentID)
        }
        let envelope = try Self.envelope(data)
        guard envelope["bundle"] as? String == bundle.id, envelope["document"] as? String == doc.id,
              envelope["revision"] as? String == doc.revision else { throw TransferError.invalidEdits }
        self.data = data
    }

    public init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw TransferError.invalidEdits }
        _ = try Self.envelope(data)
        self.data = data
    }

    public func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }

    private static func envelope(_ data: Data) throws -> [String: Any] {
        struct Header: Decodable {
            let format: String
            let version: Int
        }
        guard data.count <= 16 * 1024 * 1024,
              let header = try? JSONDecoder().decode(Header.self, from: data),
              header.format == "textfold/mobile-edits", header.version == 1,
              let value = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let bundle = value["bundle"] as? String, TransferBundle.validHex(bundle, length: 32),
              value["document"] is String, let revision = value["revision"] as? String,
              TransferBundle.validHex(revision, length: 64), value["changes"] is [[String: Any]] else {
            throw TransferError.invalidEdits
        }
        return value
    }
}
