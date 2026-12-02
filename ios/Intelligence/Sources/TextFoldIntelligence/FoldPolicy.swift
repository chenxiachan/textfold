import Foundation
import NaturalLanguage

/// Unit-level adaptation of textfold/ladder.py's budgets and prompt_for.
struct FoldPolicy {
    let cjk: Bool

    init(cjk: Bool) {
        self.cjk = cjk
    }

    init(unit: SourceUnit) {
        let characters = unit.full.unicodeScalars.filter {
            CharacterSet.alphanumerics.contains($0) || Self.isCJK($0)
        }
        cjk = characters.filter(Self.isCJK).count > characters.count / 5
    }

    var takeawayLimit: Int { cjk ? 40 : 14 }
    var reasonLimit: Int { cjk ? 60 : 22 }
    var topicLimit: Int { cjk ? 8 : 3 }

    func length(_ text: String) -> Int {
        if cjk { return text.filter { !$0.isWhitespace }.count }
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = text
        return tokenizer.tokens(for: text.startIndex..<text.endIndex).count
    }

    var instructions: String {
        let count = cjk ? "characters" : "words"
        let punctuation = cjk
            ? "Use the punctuation of the source language."
            : "Use commas or colons in place of em or en dashes; keep hyphenated terms."
        var rules = """
        A reader zooms out from full text to evidence, brief, takeaway, and topic. Write in the source         language. Preserve the author's terminology and qualifications.
        - Takeaway: one sentence of at most \(takeawayLimit) \(count). State the claim, design choice,         number, or finding itself, conclusion first. Name the thing itself and avoid describing         what the passage or author discusses.
        - Topic: the subject as a bare noun phrase of at most \(topicLimit) \(count), copied verbatim         from inside the takeaway.
        - Reason: one more sentence of at most \(reasonLimit) \(count) giving the main reason, mechanism,         condition, or consequence without restating the takeaway. Use an empty string for a single         short sentence with no separate reason.
        - Evidence: choose the one or two verbatim source sentences that best back the takeaway         (three only when the unit has seven or more sentences). Return their distinct one-based         numbers in ascending order. Prefer results, definitions, or decisions over setup or lists.
        - A label, heading, author's note, address, date, or passage already as short as its takeaway         stays as written. Return empty topic, takeaway, and reason, with evidence numbers.
        \(punctuation) Copy essential $...$ math exactly; otherwise avoid math. Omit citations and         figure or table numbers except in a caption's own lines.
        """
        if cjk {
            rules += """

            Each line is read on its own, out of order:
            - Never introduce a fact, name, standard, system, number, or date absent from the unit.
            - Name the subject again. Avoid opening with 该, 此, 其, 上述, this, these, or it.
            - Gloss unfamiliar terms in eight characters or fewer at first use.
            - Keep every number the point depends on, anchored to what it counts, when, and for whom.
            - For a process, give who acts, through which channel, and to whom.
            - Give the mechanism or consequence in the reason. Name a source only when the source             itself is the finding.
            """
        }
        return rules
    }

    private static func isCJK(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3040...0x30FF, 0x31F0...0x31FF, 0x3400...0x4DBF, 0x4E00...0x9FFF,
             0xF900...0xFAFF, 0xFF66...0xFF9F: true
        default: false
        }
    }
}
