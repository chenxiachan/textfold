import Foundation

enum PortableTextFoldDocument {
    static func convert(_ data: Data) throws -> Data? {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              root["format"] as? String == "textfold/doc" else { return nil }
        guard root["version"] as? Int == 0,
              let id = root["id"] as? String, !id.isEmpty,
              let title = root["title"] as? String, !title.isEmpty,
              let lang = root["lang"] as? String, !lang.isEmpty,
              let sections = root["sections"] as? [[String: Any]], !sections.isEmpty else {
            throw NativeError.invalidDocument
        }
        let levels = root["levels"] as? [String] ?? []
        guard levels == ["topic", "takeaway", "key", "brief", "full"] else { throw NativeError.invalidDocument }

        var units: [String: [String: Any]] = [:]
        var chunks: [[String: Any]] = []
        var blocks: [[String: Any]] = []
        var sectionIDs: Set<String> = []
        for section in sections {
            guard let sectionID = section["id"] as? String, !sectionID.isEmpty, sectionIDs.insert(sectionID).inserted,
                  let sectionTitle = section["title"] as? String,
                  let rawUnits = section["units"] as? [[String: Any]] else {
                throw NativeError.invalidDocument
            }
            var ids: [String] = []
            if !sectionTitle.isEmpty { blocks.append(["k": "h", "chunk": sectionID]) }
            for raw in rawUnits {
                guard let unitID = raw["id"] as? String, !unitID.isEmpty, units[unitID] == nil,
                      let full = raw["full"] as? String, !full.isEmpty,
                      let sentences = raw["sentences"] as? [String], !sentences.isEmpty,
                      let evidence = raw["evidence"] as? [Int],
                      evidence == Array(Set(evidence)).sorted(),
                      evidence.allSatisfy({ $0 >= 0 && $0 < sentences.count }) else {
                    throw NativeError.invalidDocument
                }
                let brief = raw["brief"] as? [String] ?? evidence.map { sentences[$0] }
                guard brief == evidence.map({ sentences[$0] }),
                      let takeaway = raw["takeaway"] as? String,
                      let key = raw["key"] as? String,
                      let topic = raw["topic"] as? String else { throw NativeError.invalidDocument }
                guard key.hasPrefix(takeaway),
                      normalized(full) == normalized(sentences.joined(separator: " ")) ||
                      full == sentences.joined() else { throw NativeError.invalidDocument }
                let fullTokens = NativeTokens.tokenize(full)
                let sentenceRanges = sentenceRanges(sentences, in: fullTokens)
                guard sentenceRanges.count == sentences.count else { throw NativeError.invalidDocument }
                let ladder: [String: Any] = ["ev": evidence, "brief": NativeTokens.tokenize(key), "tn": NativeTokens.tokenize(takeaway).count,
                                              "topic": NativeTokens.tokenize(topic), "role": raw["role"] as? String ?? "context",
                                              "model": (root["provenance"] as? [String: Any])?["model"] as? String ?? ""]
                units[unitID] = ["id": unitID, "chunk": sectionID, "role": raw["kind"] ?? "paragraph", "toks": fullTokens, "sents": sentenceRanges, "lad": ladder]
                ids.append(unitID)
                blocks.append(["k": "u", "u": unitID])
            }
            var chunk: [String: Any] = ["id": sectionID, "title": sectionTitle, "level": section["depth"] ?? 1,
                                        "units": ids]
            for field in ["num", "takeaway", "topic"] {
                if let text = section[field] as? String { chunk[field] = text }
            }
            chunks.append(chunk)
        }
        guard !units.isEmpty else { throw NativeError.invalidDocument }
        var meta: [String: Any] = ["id": id, "title": title, "lang": lang]
        for key in ["authors", "date", "provenance", "source", "levels", "written"] where root[key] != nil { meta[key] = root[key] }
        if let source = root["source"] as? [String: Any], let url = source["url"] as? String, !url.isEmpty { meta["html_url"] = url }
        let edges = try (root["links"] as? [[String: Any]] ?? []).map { link -> [String: Any] in
            guard let from = link["from"] as? String, let to = link["to"] as? String,
                  let relation = link["rel"] as? String else { throw NativeError.invalidDocument }
            return ["f": from, "t": to, "tk": "unit", "rel": relation]
        }
        let rich: [String: Any] = ["meta": meta, "units": units, "chunks": chunks, "blocks": blocks, "atoms": [:], "edges": edges]
        return try JSONSerialization.data(withJSONObject: rich, options: [.sortedKeys])
    }

    private static func normalized(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func sentenceRanges(_ sentences: [String], in tokens: [[String: Any]]) -> [[Int]] {
        var result: [[Int]] = [], cursor = 0
        for sentence in sentences {
            let count = NativeTokens.tokenize(sentence).count
            result.append([cursor, cursor + count]); cursor += count
        }
        return cursor == tokens.count ? result : []
    }
}
