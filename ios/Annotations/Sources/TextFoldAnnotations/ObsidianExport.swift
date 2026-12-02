import Foundation

extension Annotation {
    public func readerLink(paperID: String, turn: Int? = nil) -> URL {
        var query = [("paper", paperID), ("n", id)]
        if let turn, (0...999).contains(turn) { query.append(("t", String(turn))) }
        if let language = anchor.language, !language.isEmpty { query.append(("lang", language)) }
        var url = URLComponents()
        url.scheme = "textfold"
        url.host = "open"
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        url.percentEncodedQueryItems = query.map { name, value in
            URLQueryItem(name: name, value: value.addingPercentEncoding(withAllowedCharacters: allowed))
        }
        // The fixed scheme, host and percent-encoded query always form a URL.
        return url.url!
    }
}

public struct ObsidianExport: Equatable, Sendable {
    public let filename: String
    public let markdown: String

    public static func notes(
        _ document: NotesDocument, sectionTitles: [String: String] = [:], at date: Date = .now
    ) -> Self {
        let paper = document.paper
        let title = displayTitle(paper)
        var lines = [
            "---", "title: " + jsonString(title), "format: textfold/notes@1",
            "exported: " + String(noteTimestamp(date).prefix(10)), "---", "", "# " + singleLine(title), "",
        ]
        var section: String?
        for note in document.notes {
            if let id = note.anchor.section, id != section, let title = sectionTitles[id] {
                lines += ["## " + singleLine(title), ""]
            }
            section = note.anchor.section
            let passage = note.anchor.shown?.exact ?? note.anchor.quote.exact
            if let first = note.turns.first {
                lines += quote("[!question] " + singleLine(first.question))
                if !passage.isEmpty { lines += [">"] + quote(passage) }
                if note.anchor.shown != nil { lines += quote(writtenLevel(note.anchor.level)) }
                for (index, turn) in note.turns.enumerated() {
                    if index > 0 { lines += [">"] + quote("**" + singleLine(turn.question) + "**") }
                    let detail = turnDetail(turn)
                    if !detail.isEmpty { lines += [">"] + quote(detail) }
                }
            } else if !passage.isEmpty {
                lines += quote(passage)
                if note.anchor.shown != nil { lines += [">"] + quote(writtenLevel(note.anchor.level)) }
            }
            lines += ["", "^" + note.id, ""]
            if note.kind != .ask, let shade = [1: "light", 3: "deep"][note.shade] {
                lines += ["#highlight/" + shade, ""]
            }
            if !note.text.isEmpty { lines += [note.text, ""] }
            lines += [readerLink(for: note, paper: paper), ""]
        }
        return result(filename: fileStem(paper), lines: lines)
    }

    /// Build an offline record from the exact notes selected by the caller.
    public static func readingRecord(
        _ sources: [(paper: NotePaper, notes: [Annotation])], title: String = "Reading record", at date: Date = .now
    ) -> Self {
        let included = sources.filter { !$0.notes.isEmpty }
        let texts = included.map { jsonString("[[" + fileStem($0.paper) + "]]") }
        let count = included.reduce(0) { $0 + $1.notes.count }
        var lines = [
            "---", "title: " + jsonString(title), "type: textfold/reading-record",
            "made: " + jsonString(noteTimestamp(date)), "texts: [" + texts.joined(separator: ", ") + "]",
            "notes: " + String(count), "tags: [textfold, reading-record]", "---", "", "# " + singleLine(title), "",
        ]
        for (paper, notes) in included {
            let stem = fileStem(paper)
            let label = singleLine(displayTitle(paper)).replacingOccurrences(of: "]", with: "").replacingOccurrences(of: "|", with: " ")
            lines += ["## [[" + stem + "|" + label + "]]", ""]
            for note in notes {
                let block = "[[" + stem + "#^" + note.id + "|Source note]]"
                lines += [block + " · " + readerLink(for: note, paper: paper), ""]
                let passage = note.anchor.shown?.exact ?? note.anchor.quote.exact
                if !passage.isEmpty {
                    lines += quote(passage)
                    if note.anchor.shown != nil { lines += [">"] + quote(writtenLevel(note.anchor.level)) }
                    lines.append("")
                }
                if !note.text.isEmpty { lines += [note.text, ""] }
                for turn in note.turns {
                    lines += quote("[!question] " + singleLine(turn.question))
                    let detail = turnDetail(turn)
                    if !detail.isEmpty { lines += [">"] + quote(detail) }
                    lines.append("")
                }
            }
        }
        return result(filename: sanitized(title), lines: lines)
    }

    private static func displayTitle(_ paper: NotePaper) -> String {
        paper.title.isEmpty ? paper.id : paper.title
    }

    private static func fileStem(_ paper: NotePaper) -> String {
        sanitized(paper.id + " " + paper.title)
    }

    private static func sanitized(_ title: String) -> String {
        let invalid = CharacterSet(charactersIn: "\\/:*?\"<>|[]#^").union(.controlCharacters)
        let joined = title.components(separatedBy: invalid).filter { !$0.isEmpty }.joined(separator: " ")
        let stem = String(joined.prefix(90)).trimmingCharacters(in: .whitespacesAndNewlines)
        return stem.isEmpty ? "TextFold" : stem
    }

    private static func turnDetail(_ turn: AskTurn) -> String {
        switch turn.status {
        case .answered:
            return [turn.answer, turn.takeaway.map { "→ " + $0 } ?? ""].filter { !$0.isEmpty }.joined(separator: "\n\n")
        case .pending: return "_Answer in progress_"
        case .failed(let error): return "Answer failed: " + error
        case .unanswered: return ""
        }
    }

    private static func writtenLevel(_ level: Int) -> String {
        level == 1 ? "_Model wording · Takeaway_" : "_Model wording · Key_"
    }

    private static func quote(_ text: String) -> [String] {
        text.components(separatedBy: "\n").map { $0.isEmpty ? ">" : "> " + $0 }
    }

    private static func readerLink(for note: Annotation, paper: NotePaper) -> String {
        "[Open in TextFold](" + note.readerLink(paperID: paper.id).absoluteString + ")"
    }

    private static func singleLine(_ text: String) -> String {
        text.components(separatedBy: .newlines).joined(separator: " ")
    }

    private static func jsonString(_ text: String) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        return String(decoding: try! encoder.encode(text), as: UTF8.self)
    }

    private static func result(filename: String, lines: [String]) -> Self {
        let footer = ["---", "", "*Made with [TextFold](https://github.com/chenxiachan/textfold)*", ""]
        return Self(filename: filename + ".md", markdown: (lines + footer).joined(separator: "\n"))
    }
}
