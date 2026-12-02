import Foundation

struct FoldToken {
    var text: String?
    var atom: String?
    var space = false
    var font: String?

    var isWord: Bool {
        atom != nil || text?.unicodeScalars.contains(where: { CharacterSet.alphanumerics.contains($0) || $0 == "_" }) == true
    }

    func json(source: Int? = nil, takeaway: Int? = nil) -> [String: Any] {
        var result: [String: Any] = [:]
        result["t"] = text
        result["a"] = atom
        if space { result["s"] = 1 }
        result["f"] = font
        result["m"] = source
        result["k"] = takeaway
        return result
    }

    private static let cjk = #"[\u3040-\u30ff\u31f0-\u31ff\u3400-\u4dbf\u4e00-\u9fff\uf900-\ufaff\uff66-\uff9f]"#
    private static let thai = #"[\u0e00-\u0e7f]"#
    private static let word = #"(?:(?!"# + cjk + "|" + thai + #")[\p{L}\p{N}][\p{M}]*)+"#
    private static let tokenizer = try! NSRegularExpression(pattern:
        #"\s+|"# + cjk + #"|[เแโใไ]*[ก-ฮ][\u0e30-\u0e3a\u0e45\u0e47-\u0e4e]*|\d+(?:[.,]\d+)+%?|[๐-๙]+|"#
            + word + #"(?:['’\-]"# + word + #")*|\X"#
    )

    static func append(text: String, font: String? = nil, to tokens: inout [FoldToken]) {
        tokenizer.enumerateMatches(in: text, range: NSRange(text.startIndex..., in: text)) { match, _, _ in
            guard let match, let range = Range(match.range, in: text) else { return }
            let piece = text[range]
            if piece.allSatisfy(\.isWhitespace) {
                if !tokens.isEmpty { tokens[tokens.count - 1].space = true }
            } else {
                tokens.append(FoldToken(text: String(piece), font: font))
            }
        }
    }

    static func isCJK(_ text: String) -> Bool {
        text.range(of: cjk, options: .regularExpression) != nil
    }
}

struct FoldAtom {
    let kind: String
    let html: String
    let text: String
    var latex: String? = nil
    var fragment: String? = nil

    var source: String { latex.map { "$" + $0 + "$" } ?? text }

    var json: [String: String] {
        var result = ["kind": kind, "html": html, "text": text]
        result["alt"] = latex
        return result
    }
}

func visibleText(_ tokens: some Collection<FoldToken>, atoms: [String: FoldAtom]) -> String {
    tokens.map { token in
        (token.text ?? token.atom.flatMap { atoms[$0]?.source } ?? "") + (token.space ? " " : "")
    }.joined().trimmed
}

enum Sentences {
    private static let abbreviations: Set<String> = [
        "e", "g", "i", "al", "etc", "vs", "cf", "fig", "figs", "eq", "eqs", "sec", "secs", "tab", "ref", "refs",
        "no", "approx", "resp", "ca", "viz", "dr", "mr", "ms", "prof", "st", "jr", "inc", "ltd", "co", "appx",
        "app", "thm", "def", "lem", "prop", "cor", "ch",
    ]
    private static let independentStops: Set<String> = ["。", "！", "？", "।", "॥", "؟", "۔"]
    private static let stops = independentStops.union([".", "?", "!"])
    private static let tails = stops.union([")", "]", "}", "）", "］", "｝", "】", "〕", "〉", "》",
                                            "」", "』", "”", "\"", "’", "'", "»"])
    private static let openers: Set<Character> = ["(", "[", "“", "\"", "‘", "«"]

    static func ranges(_ tokens: [FoldToken]) -> [Range<Int>] {
        var start = 0
        var result: [Range<Int>] = []
        for index in tokens.indices where index >= start {
            guard let stop = tokens[index].text else { continue }
            let prior = index > 0 ? tokens[index - 1].text ?? "" : ""
            let greekQuestion = [";", "\u{037E}"].contains(stop)
                && prior.range(of: #"[\u0370-\u03ff\u1f00-\u1fff]"#, options: .regularExpression) != nil
            guard stops.contains(stop) || greekQuestion else { continue }
            if stop == "." && (abbreviations.contains(prior.lowercased())
                               || (prior.count == 1 && prior.first?.isUppercase == true)) { continue }
            var end = index + 1
            while end < tokens.count, !tokens[end - 1].space, tails.contains(tokens[end].text ?? "") { end += 1 }
            guard end < tokens.count else { break }
            let next = tokens[end]
            let head = next.text ?? ""
            let cjk = FoldToken.isCJK(prior) || FoldToken.isCJK(head)
            let ordinal = stop == "." && index == start + 1 && prior.allSatisfy(\.isNumber)
            let newStart = head.first.map { $0.isUppercase || $0.isNumber || openers.contains($0) } ?? (next.atom != nil)
            if independentStops.contains(stop) || (cjk && !ordinal) || (tokens[end - 1].space && newStart) {
                result.append(start..<end)
                start = end
            }
        }
        if start < tokens.count { result.append(start..<tokens.count) }
        return result
    }
}

struct LocalLadder {
    let evidence: Int
    let key: [FoldToken]
    let sourceOffset: Int
    let takeawayCount: Int
    let topicCount: Int

    init(tokens: [FoldToken], sentences: [Range<Int>]) {
        let start = sentences[0]
        evidence = 0
        sourceOffset = start.lowerBound
        key = Array(tokens[start])
        let cjkCount = key.filter { FoldToken.isCJK($0.text ?? "") }.count
        let cjk = cjkCount * 5 > key.count
        takeawayCount = Self.prefixLength(key, words: cjk ? 40 : 14)
        topicCount = Self.prefixLength(key.prefix(takeawayCount), words: cjk ? 8 : 3)
    }

    private static func prefixLength(_ tokens: some Collection<FoldToken>, words limit: Int) -> Int {
        var words = 0
        var end = 0
        for (index, token) in tokens.enumerated() where token.isWord {
            guard words < limit else { break }
            words += 1
            end = index + 1
        }
        return end == 0 ? tokens.count : end
    }

    var json: [String: Any] {
        ["role": "context", "ev": [evidence],
         "brief": key.enumerated().map { index, token in token.json(source: sourceOffset + index) },
         "tn": takeawayCount, "topic": key.prefix(topicCount).enumerated().map { index, token in token.json(takeaway: index) },
         "model": "local"]
    }
}
