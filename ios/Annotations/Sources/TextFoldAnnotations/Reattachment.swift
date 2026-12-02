import Foundation

extension NotesDocument {
    /// Reattach passages after the host replaces the document's source text.
    public mutating func reattach(from old: AnchorDocument, to new: AnchorDocument, at date: Date = .now) {
        let change = AnchorChange(old: old, new: new)
        let since = noteTimestamp(date)
        for index in notes.indices {
            notes[index].anchor = change.reattach(notes[index].anchor, since: since)
            notes[index].mutateTurns(change.moveCitations)
        }
    }
}

private struct AnchorChange {
    private struct Hit {
        let unit: Int
        let range: NSRange
        let fit: Int
    }

    let old: AnchorDocument
    let new: AnchorDocument
    let before: [UnitText]
    let after: [UnitText]
    let oldIndex: [String: Int]
    let newIndex: [String: Int]
    let moved: [String: String]

    init(old: AnchorDocument, new: AnchorDocument) {
        self.old = old
        self.new = new
        before = old.units.map(UnitText.init)
        after = new.units.map(UnitText.init)
        oldIndex = Dictionary(old.units.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { first, _ in first })
        newIndex = Dictionary(new.units.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { first, _ in first })

        let oldText = Dictionary(grouping: before, by: { $0.text as String })
        let newText = Dictionary(grouping: after, by: { $0.text as String })
        var moved: [String: String] = [:]
        for unit in before {
            let text = unit.text as String
            if newIndex[unit.unit.id] != nil { continue }
            if oldText[text]?.count == 1, let candidates = newText[text], candidates.count == 1,
               oldIndex[candidates[0].unit.id] == nil {
                moved[unit.unit.id] = candidates[0].unit.id
            }
        }
        self.moved = moved
    }

    func reattach(_ anchor: NoteAnchor, since: String) -> NoteAnchor {
        if anchor.on == "paper" { return anchor }
        var result = anchor
        let origin = anchor.lost ?? anchor
        guard let sourceUnit = origin.unit else {
            result.fields["section"] = section(anchor.section, via: nil).map(NoteJSON.string) ?? .null
            return result
        }

        let near = index(of: sourceUnit)
        let oldUnit = oldIndex[sourceUnit].map { before[$0] }
        let translated = (anchor.language ?? old.sourceLanguage) != old.sourceLanguage
        let sourceQuote = anchor.lost?.fields["quote"]?.object.map(NoteQuote.init(fields:))
            ?? oldUnit?.quote(sentences: origin.sentences)

        if let equation = anchor.equation {
            let exact = new.equations.first { $0.id == equation }
            let byQuote = new.equations.filter { "$" + $0.latex + "$" == anchor.quote.exact }
            if let found = exact ?? (byQuote.count == 1 ? byQuote.first : nil),
               let destination = newIndex[found.unit] {
                install(&result, at: destination)
                result.fields["eq"] = .string(found.id)
                setQuote(&result, .init(exact: "$" + found.latex + "$"))
                return result
            }
        } else if let near {
            let current = after[near]
            if anchor.lost == nil, let oldUnit, oldUnit.unit.tokens == current.unit.tokens,
               oldUnit.unit.sentences == current.unit.sentences {
                install(&result, at: near)
                return result
            }
            if origin.tokens == nil, origin.sentences?.isEmpty != false,
               anchor.shown != nil || anchor.quote.exact.isEmpty || anchor.level <= 2 {
                install(&result, at: near)
                return result
            }
        }

        if anchor.equation == nil {
            let quote = translated ? sourceQuote : (
                anchor.quote.exact.isEmpty ? origin.tokens.flatMap { oldUnit?.quote(tokens: $0) } : anchor.quote
            )
            if let quote, let hit = find(quote, near: near, oldPosition: oldIndex[sourceUnit]),
               let tokens = after[hit.unit].tokens(overlapping: hit.range) {
                let unit = after[hit.unit]
                install(&result, at: hit.unit)
                result.fields["tokens"] = .indices(translated ? nil : tokens)
                result.fields["sents"] = .array(unit.unit.sentenceIndices(for: tokens).map(NoteJSON.int))
                if !translated, let quote = unit.quote(tokens: tokens) { setQuote(&result, quote) }
                return result
            }
        }

        if let destination = anchor.unit.flatMap(index(of:)) ?? near {
            install(&result, at: destination)
        } else {
            result.fields["unit"] = .null
            result.fields["section"] = section(anchor.section ?? origin.section, via: sourceUnit).map(NoteJSON.string) ?? .null
            result.fields["on"] = .string("title")
        }
        result.fields["tokens"] = .null
        result.fields["sents"] = .null
        var lost = anchor.lost?.fields ?? [
            "unit": .string(sourceUnit), "section": origin.fields["section"] ?? .null,
            "tokens": origin.fields["tokens"] ?? .null, "sents": origin.fields["sents"] ?? .null,
            "since": .string(since),
        ]
        if translated, lost["quote"]?.object == nil, let sourceQuote { lost["quote"] = .object(sourceQuote.fields) }
        result.fields["lost"] = .object(lost)
        return result
    }

    func moveCitations(_ turn: inout AskTurn) {
        guard !moved.isEmpty else { return }
        if let citations = turn.fields["cites"]?.array {
            var seen: Set<String> = []
            turn.fields["cites"] = .array(citations.compactMap { item in
                guard let id = item.string else { return item }
                let current = moved[id] ?? id
                return seen.insert(current).inserted ? .string(current) : nil
            })
        }

        let answer = turn.answer
        let text = NSMutableString(string: answer)
        for match in Self.citation.matches(in: answer, range: NSRange(location: 0, length: text.length)).reversed() {
            let id = text.substring(with: match.range(at: 1))
            if let current = moved[id] { text.replaceCharacters(in: match.range(at: 1), with: current) }
        }
        if text as String != answer { turn.fields["a"] = .string(text as String) }
    }

    private static let citation = try! NSRegularExpression(pattern: #"\[\[([A-Za-z0-9_.~-]+)\]\]"#)

    private func index(of id: String) -> Int? {
        newIndex[moved[id] ?? id]
    }

    private func install(_ anchor: inout NoteAnchor, at index: Int) {
        let unit = after[index].unit
        anchor.fields["unit"] = .string(unit.id)
        anchor.fields["section"] = unit.section.map(NoteJSON.string) ?? .null
        anchor.fields["on"] = nil
        anchor.fields["lost"] = nil
    }

    private func setQuote(_ anchor: inout NoteAnchor, _ quote: NoteQuote) {
        anchor.fields["quote"] = .object(anchor.quote.fields.merging(quote.fields) { _, updated in updated })
    }

    private func section(_ id: String?, via unit: String?) -> String? {
        if let id, new.sections.contains(id) { return id }
        if let id {
            let destinations = old.units.filter { $0.section == id }.compactMap { unit in
                index(of: unit.id).flatMap { after[$0].unit.section }
            }
            let groups = Dictionary(grouping: destinations, by: { $0 })
            if let most = new.sections.max(by: { (groups[$0]?.count ?? 0) < (groups[$1]?.count ?? 0) }),
               groups[most] != nil { return most }
        }
        if let unit, let place = oldIndex[unit], !after.isEmpty {
            return after[max(0, min(place, after.count) - 1)].unit.section ?? new.sections.first
        }
        return new.sections.first
    }

    private func find(_ quote: NoteQuote, near: Int?, oldPosition: Int?) -> Hit? {
        let exact = quote.exact
        guard !exact.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        var hits: [Hit] = []
        for (index, unit) in after.enumerated() {
            for range in ranges(of: exact, in: unit.text) {
                let before = unit.text.substring(to: range.location)
                let after = unit.text.substring(from: NSMaxRange(range))
                let left = quote.prefix.isEmpty ? (before.isEmpty ? 20 : 0) : common(before.reversed(), quote.prefix.reversed())
                let right = quote.suffix.isEmpty ? (after.isEmpty ? 20 : 0) : common(after, quote.suffix)
                hits.append(Hit(unit: index, range: range, fit: left + right))
            }
        }
        if hits.count == 1 { return hits.first }
        if !hits.isEmpty {
            func rank(_ hit: Hit) -> (Int, Int, Int) {
                (hit.fit, hit.unit == near ? 1 : 0, oldPosition.map { -abs($0 - hit.unit) } ?? 0)
            }
            guard let best = hits.max(by: { rank($0) < rank($1) }),
                  best.fit >= 8 || best.unit == near,
                  hits.filter({ rank($0) == rank(best) }).count == 1 else { return nil }
            return best
        }

        guard quote.prefix.count + quote.suffix.count >= 12 else { return nil }
        let gapLimit = 2 * exact.utf16.count + 40
        for (index, unit) in after.enumerated() {
            let starts = quote.prefix.isEmpty ? [0] : ranges(of: quote.prefix, in: unit.text).map(NSMaxRange)
            let ends = quote.suffix.isEmpty ? [unit.text.length] : ranges(of: quote.suffix, in: unit.text).map(\.location)
            for start in starts {
                guard let end = ends.first(where: { $0 >= start }), end - start <= gapLimit else { continue }
                let range = NSRange(location: start, length: end - start)
                if !unit.text.substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    hits.append(Hit(unit: index, range: range, fit: 0))
                }
            }
        }
        let local = hits.filter { $0.unit == near }
        if local.count == 1 { return local.first }
        return hits.count == 1 ? hits.first : nil
    }

    private func ranges(of needle: String, in text: NSString) -> [NSRange] {
        var matches: [NSRange] = []
        var position = 0
        while position < text.length {
            let remaining = NSRange(location: position, length: text.length - position)
            let match = text.range(of: needle, options: [], range: remaining)
            guard match.location != NSNotFound, match.length > 0 else { break }
            matches.append(match)
            position = match.location + 1
        }
        return matches
    }

    private func common<A: Sequence, B: Sequence>(_ a: A, _ b: B) -> Int where A.Element == Character, B.Element == Character {
        zip(a, b).prefix { $0 == $1 }.count
    }
}
