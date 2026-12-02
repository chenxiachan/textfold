import Foundation

indirect enum MathExpression: Equatable, Sendable {
    case text(String, italic: Bool = false)
    case row([MathExpression])
    case fraction(MathExpression, MathExpression)
    case scripts(MathExpression, lower: MathExpression?, upper: MathExpression?)
    case root(MathExpression, index: MathExpression?)

    var spoken: String {
        switch self {
        case .text(let value, _): return value
        case .row(let children): return children.map(\.spoken).joined(separator: " ")
        case .fraction(let numerator, let denominator):
            return "fraction, \(numerator.spoken), over \(denominator.spoken), end fraction"
        case .scripts(let base, let lower, let upper):
            return base.spoken
                + (lower.map { ", subscript \($0.spoken)" } ?? "")
                + (upper.map { ", superscript \($0.spoken)" } ?? "")
        case .root(let body, let index):
            return (index.map { "root of order \($0.spoken)" } ?? "square root") + " of " + body.spoken
        }
    }
}

struct MathFormula: Equatable, Sendable {
    let source: String
    let expression: MathExpression?

    init(tex: String) {
        source = tex
        var parser = TeXParser(tex)
        expression = parser.parse()
    }

    init(_ element: Markup.Element, alternate: String? = nil) {
        let annotation = element.descendants("annotation").first {
            $0.attributes["encoding"]?.lowercased() == "application/x-tex"
        }?.text
        let tex = element.attributes["alttext"] ?? element.attributes["data-latex"] ?? annotation ?? alternate
        let texOnly = element.containsClass("pf-tex") && element.elements.allSatisfy { $0.tag == "mtext" }
        let writtenSource = tex.flatMap { $0.isEmpty ? nil : $0 }
        if !texOnly, let math = Self.mathML(element) {
            expression = math
            source = writtenSource ?? element.text
        } else if let writtenSource {
            var parser = TeXParser(writtenSource)
            expression = parser.parse()
            source = writtenSource
        } else {
            expression = nil
            source = Markup.element(element).source
        }
    }

    private static func mathML(_ element: Markup.Element) -> MathExpression? {
        let children = element.elements
        switch element.tag {
        case "mi", "mn", "mo", "ms", "mtext":
            return .text(element.text, italic: element.tag == "mi" && element.text.count == 1
                && element.attributes["mathvariant"] == nil)
        case "mspace":
            return .text(" ")
        case "math", "mrow", "mstyle", "mtd":
            guard element.children.allSatisfy({ $0.element != nil || $0.text.allSatisfy(\.isWhitespace) }) else { return nil }
            let expressions = children.compactMap(mathML)
            return expressions.count == children.count && !expressions.isEmpty ? .row(expressions) : nil
        case "semantics":
            return children.first.flatMap(mathML)
        case "mfrac", "msub", "msup", "msubsup", "msqrt", "mroot":
            let parts = children.compactMap(mathML)
            guard parts.count == children.count else { return nil }
            switch element.tag {
            case "mfrac" where parts.count == 2 && element.attributes["linethickness"] != "0":
                return .fraction(parts[0], parts[1])
            case "msub" where parts.count == 2: return .scripts(parts[0], lower: parts[1], upper: nil)
            case "msup" where parts.count == 2: return .scripts(parts[0], lower: nil, upper: parts[1])
            case "msubsup" where parts.count == 3: return .scripts(parts[0], lower: parts[1], upper: parts[2])
            case "msqrt" where !parts.isEmpty: return .root(.row(parts), index: nil)
            case "mroot" where parts.count == 2: return .root(parts[0], index: parts[1])
            default: return nil
            }
        default:
            return nil
        }
    }
}

private struct TeXParser {
    private let input: String
    private var offset: String.Index

    init(_ source: String) {
        input = source
        offset = input.startIndex
    }

    mutating func parse() -> MathExpression? {
        guard let result = row(until: nil, depth: 0), offset == input.endIndex else { return nil }
        return result
    }

    private var current: Character? { offset < input.endIndex ? input[offset] : nil }

    @discardableResult
    private mutating func pop() -> Character? {
        guard let character = current else { return nil }
        input.formIndex(after: &offset)
        return character
    }

    private mutating func skipSpace() {
        while current?.isWhitespace == true { pop() }
    }

    private mutating func row(until end: Character?, depth: Int) -> MathExpression? {
        guard depth < 48 else { return nil }
        var expressions: [MathExpression] = []
        while let next = current {
            if next == end { pop(); return .row(expressions) }
            if next.isWhitespace { skipSpace(); expressions.append(.text(" ")); continue }
            guard let base = atom(depth: depth) else { return nil }
            let afterBase = offset
            var upper: MathExpression?
            var lower: MathExpression?
            skipSpace()
            while current == "^" || current == "_" {
                let marker = pop()
                skipSpace()
                guard let script = atom(depth: depth + 1) else { return nil }
                if marker == "^", upper == nil { upper = script }
                else if marker == "_", lower == nil { lower = script }
                else { return nil }
                let afterScript = offset
                skipSpace()
                if current != "^" && current != "_" { offset = afterScript }
            }
            if upper == nil && lower == nil {
                offset = afterBase
                expressions.append(base)
            } else {
                expressions.append(.scripts(base, lower: lower, upper: upper))
            }
        }
        return end == nil ? .row(expressions) : nil
    }

    private mutating func atom(depth: Int) -> MathExpression? {
        guard depth < 48, let next = pop() else { return nil }
        switch next {
        case "{":
            return row(until: "}", depth: depth + 1)
        case "}", "^", "_", "&", "$", "%", "#":
            return nil
        case "\\":
            let start = offset
            while let character = current, character.isASCII && character.isLetter { pop() }
            if offset == start {
                guard let symbol = pop() else { return nil }
                if ["{", "}", "%", "#", "&", "$", "_", "|"].contains(symbol) { return .text(String(symbol)) }
                if [",", ":", ";", " "].contains(symbol) { return .text(" ") }
                if symbol == "!" { return .text("") }
                return nil
            }
            let name = String(input[start..<offset])
            skipSpace()
            switch name {
            case "frac", "dfrac", "tfrac":
                guard let numerator = atom(depth: depth + 1) else { return nil }
                skipSpace()
                guard let denominator = atom(depth: depth + 1) else { return nil }
                return .fraction(numerator, denominator)
            case "sqrt":
                var index: MathExpression?
                if current == "[" {
                    pop()
                    guard let parsed = row(until: "]", depth: depth + 1) else { return nil }
                    index = parsed
                }
                skipSpace()
                guard let body = atom(depth: depth + 1) else { return nil }
                return .root(body, index: index)
            case "text", "mathrm", "operatorname":
                guard pop() == "{" else { return nil }
                let start = offset
                while let character = current, character != "}" {
                    guard character != "{" && character != "\\" else { return nil }
                    pop()
                }
                let value = String(input[start..<offset])
                guard pop() == "}" else { return nil }
                return .text(value)
            case "left", "right":
                guard let delimiter = current else { return nil }
                if delimiter == "." { pop(); return .text("") }
                if ["(", ")", "[", "]", "|", "\\"].contains(delimiter) { return atom(depth: depth + 1) }
                return nil
            default:
                return Self.symbols[name].map { .text($0) }
            }
        default:
            return .text(next == "-" ? "−" : String(next), italic: next.isLetter)
        }
    }

    private static let symbols = [
        "alpha": "α", "beta": "β", "gamma": "γ", "delta": "δ", "epsilon": "ε", "varepsilon": "ϵ",
        "zeta": "ζ", "eta": "η", "theta": "θ", "vartheta": "ϑ", "iota": "ι", "kappa": "κ",
        "lambda": "λ", "mu": "μ", "nu": "ν", "xi": "ξ", "pi": "π", "rho": "ρ", "sigma": "σ",
        "tau": "τ", "upsilon": "υ", "phi": "ϕ", "varphi": "φ", "chi": "χ", "psi": "ψ", "omega": "ω",
        "Gamma": "Γ", "Delta": "Δ", "Theta": "Θ", "Lambda": "Λ", "Xi": "Ξ", "Pi": "Π",
        "Sigma": "Σ", "Upsilon": "Υ", "Phi": "Φ", "Psi": "Ψ", "Omega": "Ω",
        "infty": "∞", "times": "×", "cdot": "·", "pm": "±", "mp": "∓", "div": "÷",
        "ge": "≥", "geq": "≥", "le": "≤", "leq": "≤", "ne": "≠", "neq": "≠", "approx": "≈",
        "sim": "∼", "equiv": "≡", "to": "→", "rightarrow": "→", "leftarrow": "←",
        "sum": "∑", "prod": "∏", "int": "∫", "partial": "∂", "nabla": "∇", "in": "∈",
        "notin": "∉", "cup": "∪", "cap": "∩", "forall": "∀", "exists": "∃", "ldots": "…",
        "dots": "…", "cdots": "⋯", "langle": "⟨", "rangle": "⟩", "vert": "|",
        "sin": "sin", "cos": "cos", "tan": "tan", "log": "log", "ln": "ln", "exp": "exp",
        "min": "min", "max": "max", "lim": "lim", "quad": "  ", "qquad": "    ",
    ]
}
