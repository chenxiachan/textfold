import Foundation

public struct AnchorToken: Equatable, Sendable {
    /// The desktop quote spelling, including dollar delimiters around inline math.
    public let text: String
    public let spaceAfter: Bool

    public init(_ text: String, spaceAfter: Bool = false) {
        self.text = text
        self.spaceAfter = spaceAfter
    }
}

public struct AnchorUnit: Equatable, Sendable {
    public let id: String
    public let section: String?
    public let tokens: [AnchorToken]
    /// Token ranges with an exclusive upper bound, as in the assembled document.
    public let sentences: [Range<Int>]

    public init(id: String, section: String?, tokens: [AnchorToken], sentences: [Range<Int>]) {
        self.id = id
        self.section = section
        self.tokens = tokens
        self.sentences = sentences
    }

    public func anchor(
        language: String, level: Int, tokens selection: ClosedRange<Int>? = nil, shown: NoteShown? = nil
    ) -> NoteAnchor? {
        if let selection {
            let text = UnitText(self)
            guard let quote = text.quote(tokens: selection) else { return nil }
            return NoteAnchor(
                unit: id, section: section, language: language, level: level, tokens: selection,
                sentences: sentenceIndices(for: selection), quote: quote, shown: shown
            )
        }
        return NoteAnchor(
            unit: id, section: section, language: language, level: level,
            quote: NoteQuote(exact: shown?.exact ?? ""), shown: shown
        )
    }

    func sentenceIndices(for tokens: ClosedRange<Int>) -> [Int] {
        sentences.indices.filter { !sentences[$0].isEmpty && sentences[$0].overlaps(tokens) }
    }
}

public struct AnchorEquation: Equatable, Sendable {
    public let id: String
    public let unit: String
    public let latex: String

    public init(id: String, unit: String, latex: String) {
        self.id = id
        self.unit = unit
        self.latex = latex
    }

    public func anchor(section: String?, language: String, level: Int) -> NoteAnchor {
        NoteAnchor(
            unit: unit, section: section, language: language, level: level,
            quote: NoteQuote(exact: "$" + latex + "$"), equation: id
        )
    }
}

public struct AnchorDocument: Sendable {
    public let sourceLanguage: String
    public let units: [AnchorUnit]
    public let sections: [String]
    public let equations: [AnchorEquation]

    public init(sourceLanguage: String, units: [AnchorUnit], sections: [String], equations: [AnchorEquation] = []) {
        self.sourceLanguage = sourceLanguage
        self.units = units
        self.sections = sections
        self.equations = equations
    }
}

public enum AnnotationTarget: Equatable, Sendable {
    public enum Mark: Equatable, Sendable {
        case tokens(ClosedRange<Int>), sentences([Int]), shown(ClosedRange<Int>)
    }

    case paper
    case section(id: String, on: String, tokens: ClosedRange<Int>?)
    case unit(id: String, mark: Mark?)
    case equation(id: String, unit: String)
    case unavailable
}

extension NoteAnchor {
    /// Supply the current unit's Key tokens to mark a saved written line.
    public func target(in document: AnchorDocument, language: String, shownTokens: [AnchorToken]? = nil) -> AnnotationTarget {
        if on == "paper" { return .paper }
        let sameLanguage = (self.language ?? document.sourceLanguage) == language
        guard let unit else {
            guard let section, document.sections.contains(section) else { return .unavailable }
            return .section(id: section, on: on ?? "title", tokens: sameLanguage && lost == nil ? tokens : nil)
        }
        guard let current = document.units.first(where: { $0.id == unit }) else { return .unavailable }
        guard lost == nil else { return .unit(id: unit, mark: nil) }
        if let equation {
            guard document.equations.contains(where: { $0.id == equation && $0.unit == unit }) else {
                return .unit(id: unit, mark: nil)
            }
            return .equation(id: equation, unit: unit)
        }
        if let shown {
            let matches = shownTokens.flatMap { quoted($0, in: shown.words) } == shown.exact
            return .unit(id: unit, mark: sameLanguage && matches ? .shown(shown.words) : nil)
        }
        if sameLanguage, let tokens,
           language != document.sourceLanguage || current.tokens.indices.contains(tokens.upperBound) {
            return .unit(id: unit, mark: .tokens(tokens))
        }
        let valid = sentences?.filter { current.sentences.indices.contains($0) } ?? []
        return .unit(id: unit, mark: valid.isEmpty ? nil : .sentences(valid))
    }
}

func quoted(_ tokens: [AnchorToken], in bounds: ClosedRange<Int>) -> String? {
    guard tokens.indices.contains(bounds.lowerBound), tokens.indices.contains(bounds.upperBound) else { return nil }
    return bounds.map { index in
        let token = tokens[index]
        return token.text + (token.spaceAfter && index < bounds.upperBound ? " " : "")
    }.joined()
}

struct UnitText {
    let unit: AnchorUnit
    let text: NSString
    let spans: [NSRange]

    init(_ unit: AnchorUnit) {
        var text = ""
        var offset = 0
        var spans: [NSRange] = []
        for (index, token) in unit.tokens.enumerated() {
            let length = token.text.utf16.count
            spans.append(NSRange(location: offset, length: length))
            text += token.text
            offset += length
            if token.spaceAfter, index < unit.tokens.count - 1 {
                text += " "
                offset += 1
            }
        }
        self.unit = unit
        self.text = text as NSString
        self.spans = spans
    }

    func quote(tokens: ClosedRange<Int>) -> NoteQuote? {
        guard let exact = quoted(unit.tokens, in: tokens) else { return nil }
        let start = spans[tokens.lowerBound].location
        let before = spans[max(0, tokens.lowerBound - 12)].location
        let end = NSMaxRange(spans[tokens.upperBound])
        let after = NSMaxRange(spans[min(spans.count - 1, tokens.upperBound + 12)])
        let prefix = text.substring(with: NSRange(location: before, length: start - before))
        let suffix = text.substring(with: NSRange(location: end, length: after - end))
        return NoteQuote(
            exact: exact, prefix: String(prefix.unicodeScalars.suffix(40)), suffix: String(suffix.unicodeScalars.prefix(40))
        )
    }

    func quote(sentences: [Int]?) -> NoteQuote? {
        guard let sentences, let first = sentences.min(), let last = sentences.max(),
              unit.sentences.indices.contains(first), unit.sentences.indices.contains(last) else { return nil }
        let lower = unit.sentences[first].lowerBound
        let upper = unit.sentences[last].upperBound
        return lower < upper ? quote(tokens: lower...(upper - 1)) : nil
    }

    func tokens(overlapping range: NSRange) -> ClosedRange<Int>? {
        let matches = spans.indices.filter { NSIntersectionRange(range, spans[$0]).length > 0 }
        guard let first = matches.first, let last = matches.last else { return nil }
        return first...last
    }
}
