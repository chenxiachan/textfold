import CryptoKit
import Foundation

struct ResultStore {
    let directory: URL

    func makeKey<Input: Encodable>(
        documentID: String, providerID: String, operation: ModelRequest.Operation, input: Input
    ) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(CacheKey(
            version: 1, documentID: documentID, providerID: providerID, operation: operation, input: input
        ))
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    func read<Result: Decodable>(_ type: Result.Type, key: String) throws -> Result? {
        let data: Data
        do {
            data = try Data(contentsOf: file(key))
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        } catch {
            throw IntelligenceError.storageFailed
        }
        // An unreadable record is a cache miss and can be replaced atomically.
        return try? JSONDecoder().decode(type, from: data)
    }

    func write<Result: Encodable>(_ result: Result, key: String) throws {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(result)
#if os(iOS)
            try data.write(to: file(key), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
#else
            try data.write(to: file(key), options: .atomic)
#endif
        } catch {
            throw IntelligenceError.storageFailed
        }
    }

    private func file(_ key: String) -> URL {
        directory.appending(path: key + ".json", directoryHint: .notDirectory)
    }
}

private struct CacheKey<Input: Encodable>: Encodable {
    let version: Int
    let documentID: String
    let providerID: String
    let operation: ModelRequest.Operation
    let input: Input
}
