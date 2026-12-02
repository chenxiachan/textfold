import Foundation

public enum SourceKind: String, Codable, Sendable {
    case arxiv, pmc, doi, wikipedia, github, web
}

/// The normalized identity of the supplied reference, before network resolution.
public struct SourceReference: Equatable, Sendable {
    public let url: URL
    public let kind: SourceKind
    public let identifier: String?
    let route: Route

    enum Route: Equatable, Sendable {
        case arxiv(String)
        case pmc(String)
        case doi(String)
        case wikipedia(title: String, revision: String?)
        case github(owner: String, repository: String)
        case web
    }

    private init(_ url: URL, kind: SourceKind, identifier: String? = nil, route: Route) {
        self.url = url
        self.kind = kind
        self.identifier = identifier
        self.route = route
    }

    /// Accepts HTTP(S) URLs, host/path without a scheme, and recognized identifier forms.
    public init(_ input: String) throws {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if let id = Self.arxivID(Self.withoutPrefix("arxiv:", in: value)) {
            self = Self.arxiv(id)
            return
        }
        let pmc = Self.withoutPrefix("pmc:", in: value).uppercased()
        if Self.isPMC(pmc) {
            self = Self.pmc(pmc)
            return
        }
        if let reference = Self.doi(Self.withoutPrefix("doi:", in: value)) {
            self = reference
            return
        }
        if value.lowercased().hasPrefix("github:") {
            let path = Self.withoutPrefix("github:", in: value).split(separator: "/")
            guard path.count == 2, let reference = Self.github(path) else {
                throw SourceImportError.invalidReference
            }
            self = reference
            return
        }

        let candidate: String
        if value.hasPrefix("//") {
            candidate = "https:" + value
        } else if !value.contains("://"), !value.contains(where: \.isWhitespace),
                  value.split(separator: "/").first?.contains(".") == true {
            candidate = "https://" + value
        } else {
            candidate = value
        }
        guard let url = webURL(candidate), var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw SourceImportError.invalidReference
        }
        let host = url.host!.lowercased()
        let path = components.path.split(separator: "/")
        switch host {
        case "arxiv.org", "www.arxiv.org", "export.arxiv.org", "ar5iv.labs.arxiv.org":
            if let first = path.first, ["abs", "pdf", "html", "format"].contains(first),
               let id = Self.arxivID(path.dropFirst().joined(separator: "/")) {
                self = Self.arxiv(id)
                return
            }
        case "pmc.ncbi.nlm.nih.gov", "www.ncbi.nlm.nih.gov", "europepmc.org", "www.europepmc.org":
            if let id = path.last?.uppercased(), Self.isPMC(id),
               path.contains("articles") || path.contains("article") {
                self = Self.pmc(id)
                return
            }
        case "www.ebi.ac.uk":
            if path.count == 5, path[0].lowercased() == "europepmc", path[1] == "webservices", path[2] == "rest",
               path[4] == "fullTextXML", Self.isPMC(path[3].uppercased()) {
                self = Self.pmc(path[3].uppercased())
                return
            }
        case "doi.org", "dx.doi.org":
            if let reference = Self.doi(String(components.path.dropFirst())) {
                self = reference
                return
            }
        case "github.com", "www.github.com":
            if let reference = Self.github(path) {
                self = reference
                return
            }
        default:
            if let reference = Self.wikipedia(host: host, components: components) {
                self = reference
                return
            }
        }
        components.fragment = nil
        components.host = host
        components.scheme = components.scheme?.lowercased()
        if (components.scheme == "https" && components.port == 443)
            || (components.scheme == "http" && components.port == 80) {
            components.port = nil
        }
        if components.path.isEmpty { components.path = "/" }
        guard let stableURL = components.url else { throw SourceImportError.invalidReference }
        self.init(stableURL, kind: .web, route: .web)
    }

    private static func withoutPrefix(_ prefix: String, in input: String) -> String {
        guard input.lowercased().hasPrefix(prefix) else { return input }
        return input.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
    }

    private static func arxivID(_ base: String) -> String? {
        let id = base.lowercased().hasSuffix(".pdf") ? String(base.dropLast(4)) : base
        guard id.matches(#"^(?:[0-9]{4}\.[0-9]{4,5}|[A-Za-z][A-Za-z0-9.-]*/[0-9]{7})(?:v[1-9][0-9]*)?$"#) else {
            return nil
        }
        return id
    }

    private static func arxiv(_ id: String) -> Self {
        Self(URL(string: "https://arxiv.org/abs/" + id)!, kind: .arxiv, identifier: id, route: .arxiv(id))
    }

    static func isPMC(_ id: String) -> Bool {
        id.matches(#"^(PMC|PPR)[0-9]{4,12}$"#)
    }

    private static func pmc(_ id: String) -> Self {
        let url = id.hasPrefix("PMC") ? "https://pmc.ncbi.nlm.nih.gov/articles/\(id)/"
            : "https://europepmc.org/article/PPR/\(id)"
        return Self(URL(string: url)!, kind: .pmc, identifier: id, route: .pmc(id))
    }

    private static func doi(_ value: String) -> Self? {
        guard value.matches(#"^10\.[0-9]{4,9}/[^\s\p{Cc}]+$"#) else { return nil }
        let id = value.lowercased()
        var components = URLComponents()
        components.scheme = "https"
        components.host = "doi.org"
        components.percentEncodedPath = "/" + pathSegment(id, allowingSlashes: true)
        guard let url = components.url else { return nil }
        return Self(url, kind: .doi, identifier: id, route: .doi(id))
    }

    private static func github(_ path: [Substring]) -> Self? {
        guard path.count >= 2 else { return nil }
        let owner = path[0].lowercased()
        var repo = path[1].lowercased()
        if repo.hasSuffix(".git") { repo.removeLast(4) }
        guard owner.matches(#"^[a-z0-9][a-z0-9-]{0,38}$"#),
              repo.matches(#"^[a-z0-9._-]{1,100}$"#), repo != ".", repo != "..",
              !["orgs", "users", "topics", "search", "marketplace", "settings", "apps", "sponsors"].contains(owner)
        else { return nil }
        let id = owner + "/" + repo
        return Self(URL(string: "https://github.com/" + id)!, kind: .github, identifier: id,
                    route: .github(owner: owner, repository: repo))
    }

    private static func wikipedia(host: String, components: URLComponents) -> Self? {
        guard host.matches(#"^[a-z][a-z0-9-]*\.(m\.)?wikipedia\.org$"#) else { return nil }
        let canonicalHost = host.replacingOccurrences(of: ".m.wikipedia.org", with: ".wikipedia.org")
        var query = components
        query.percentEncodedQuery = query.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%20")
        let items = query.queryItems ?? []
        let revision = items.first { $0.name == "oldid" }?.value.flatMap { $0.matches(#"^[0-9]+$"#) ? $0 : nil }
        let title: String?
        if components.path.hasPrefix("/wiki/") {
            title = String(components.path.dropFirst("/wiki/".count))
        } else if components.path == "/w/index.php" {
            title = items.first { $0.name == "title" }?.value
        } else {
            return nil
        }
        guard let title, !title.isEmpty else { return nil }
        let key = title.replacingOccurrences(of: " ", with: "_")
        let url = URL(string: "https://\(canonicalHost)/wiki/\(pathSegment(key))"
                      + (revision.map { "?oldid=\($0)" } ?? ""))!
        return Self(url, kind: .wikipedia, identifier: key, route: .wikipedia(title: key, revision: revision))
    }
}

func webURL(_ value: String, relativeTo base: URL? = nil) -> URL? {
    let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !value.isEmpty, let url = URL(string: value, relativeTo: base)?.absoluteURL,
          let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
          url.host?.isEmpty == false, url.user == nil, url.password == nil
    else { return nil }
    return url
}

func pathSegment(_ value: String, allowingSlashes: Bool = false) -> String {
    var allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
    if allowingSlashes { allowed.insert("/") }
    return value.addingPercentEncoding(withAllowedCharacters: allowed)!
}

extension String {
    func matches(_ expression: String) -> Bool {
        range(of: expression, options: .regularExpression) != nil
    }

    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }

    var prose: String { split(whereSeparator: \.isWhitespace).joined(separator: " ") }
}
