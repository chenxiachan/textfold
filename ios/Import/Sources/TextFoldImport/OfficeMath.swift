import Foundation

enum OfficeMath {
    static func element(_ node: ArchiveXML) -> Element {
        Element("math", attributes: ["alttext": latex(node).trimmed,
                                     "display": node.name == "oMathPara" ? "block" : "inline"])
    }

    private static func latex(_ node: ArchiveXML) -> String {
        func arg(_ key: String) -> String { node.first(key).map(latex) ?? "" }
        func group(_ key: String) -> String { "{" + arg(key) + "}" }
        func base() -> String {
            let text = arg("e")
            return text.count == 1 ? text : "{" + text + "}"
        }
        switch node.name {
        case "t":
            let escapes: [Character: String] = [
                "#": #"\#"#, "$": #"\$"#, "%": #"\%"#, "&": #"\&"#, "_": #"\_"#,
                "{": #"\{"#, "}": #"\}"#, "\\": #"\backslash "#, "~": #"\sim "#, "^": #"\hat{}"#,
            ]
            return node.text.map { escapes[$0] ?? String($0) }.joined()
        case "f": return #"\frac"# + group("num") + group("den")
        case "sSup": return base() + "^" + group("sup")
        case "sSub": return base() + "_" + group("sub")
        case "sSubSup": return base() + "_" + group("sub") + "^" + group("sup")
        case "rad":
            let degree = arg("deg")
            return #"\sqrt"# + (degree.isEmpty ? "" : "[\(degree)]") + group("e")
        case "d":
            let properties = node.first("dPr")
            let open = properties?.first("begChr")?["val"] ?? "("
            let close = properties?.first("endChr")?["val"] ?? ")"
            let separator = properties?.first("sepChr")?["val"] ?? "|"
            return open + node.all("e").map(latex).joined(separator: separator) + close
        default: return node.children.filter { !$0.name.hasSuffix("Pr") }.map(latex).joined()
        }
    }
}

func styledOfficeRun(_ children: [Content], bold: Bool, italic: Bool, script: String? = nil) -> [Content] {
    var result = children
    for tag in [bold ? "strong" : nil, italic ? "em" : nil, script].compactMap({ $0 }) where !result.isEmpty {
        result = [.element(Element(tag, children: result))]
    }
    return result
}

func officeFlag(_ value: String?) -> Bool { ["1", "true", "on"].contains(value ?? "") }
