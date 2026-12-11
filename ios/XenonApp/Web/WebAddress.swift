import Foundation

enum WebAddress {
    static let hostScheme = "xenon-host"

    enum Target: Equatable {
        case remote(URL)
        case hostFile(URL)

        var url: URL {
            switch self {
            case .remote(let url), .hostFile(let url): url
            }
        }
    }

    static func isHTMLPath(_ path: String) -> Bool {
        let stripped = stripQueryAndFragment(path).lowercased()
        return stripped.hasSuffix(".html") || stripped.hasSuffix(".htm")
    }

    static func resolve(_ rawInput: String) -> Target? {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("\0") else { return nil }

        let lower = trimmed.lowercased()
        if lower.hasPrefix("file://") {
            let (rawPath, query, fragment) = splitPathQueryFragment(String(trimmed.dropFirst("file://".count)))
            let decoded = rawPath.removingPercentEncoding ?? rawPath
            if decoded.hasPrefix("~/") || decoded == "~" {
                return buildHostURL(authority: "home", path: String(decoded.dropFirst(1)), query: query, fragment: fragment)
                    .map(Target.hostFile)
            }
            let normalized = decoded.hasPrefix("/") ? decoded : "/\(decoded)"
            return buildHostURL(authority: "abs", path: normalized, query: query, fragment: fragment)
                .map(Target.hostFile)
        }

        if let schemeRange = trimmed.range(of: "://") {
            let scheme = trimmed[..<schemeRange.lowerBound].lowercased()
            guard scheme == "http" || scheme == "https",
                  let url = URL(string: trimmed),
                  let host = url.host, !host.isEmpty
            else {
                return nil
            }
            return .remote(url)
        }

        if trimmed.hasPrefix("/") {
            let (path, query, fragment) = splitPathQueryFragment(trimmed)
            return buildHostURL(authority: "abs", path: path, query: query, fragment: fragment)
                .map(Target.hostFile)
        }

        if trimmed.hasPrefix("~/") || trimmed == "~" {
            let (path, query, fragment) = splitPathQueryFragment(trimmed)
            let rel = path == "~" ? "/" : String(path.dropFirst(1))
            return buildHostURL(authority: "home", path: rel, query: query, fragment: fragment)
                .map(Target.hostFile)
        }

        if trimmed.hasPrefix("./") || trimmed.hasPrefix("../") || isLikelyLocalHTML(trimmed) {
            let (path, query, fragment) = splitPathQueryFragment(trimmed)
            guard let clean = normalizeRelative(path) else { return nil }
            return buildHostURL(authority: "ws", path: "/\(clean)", query: query, fragment: fragment)
                .map(Target.hostFile)
        }

        guard let url = URL(string: "https://\(trimmed)"),
              let host = url.host, !host.isEmpty
        else {
            return nil
        }
        return .remote(url)
    }

    static func hostFilePath(from url: URL) -> String? {
        guard url.scheme?.lowercased() == hostScheme,
              let authority = url.host?.lowercased()
        else {
            return nil
        }
        let path = url.path
        switch authority {
        case "abs":
            return path.isEmpty ? "/" : path
        case "home":
            let trimmed = path.hasPrefix("/") ? String(path.dropFirst()) : path
            return trimmed.isEmpty ? "~" : "~/\(trimmed)"
        case "ws":
            let trimmed = path.hasPrefix("/") ? String(path.dropFirst()) : path
            return trimmed.isEmpty ? nil : trimmed
        default:
            return nil
        }
    }

    static func display(_ url: URL?) -> String {
        guard let url else { return "" }
        if let hostPath = hostFilePath(from: url) {
            var out = hostPath
            if let q = url.query, !q.isEmpty { out += "?\(q)" }
            if let f = url.fragment, !f.isEmpty { out += "#\(f)" }
            return out
        }
        return url.absoluteString
    }

    static func shortLabel(for url: URL?) -> String {
        guard let url else { return "New Tab" }
        if let hostPath = hostFilePath(from: url) {
            let name = (hostPath as NSString).lastPathComponent
            return name.isEmpty ? hostPath : name
        }
        if let host = url.host, !host.isEmpty {
            if let port = url.port {
                return "\(host):\(port)"
            }
            return host
        }
        return url.absoluteString
    }

    private static func isLikelyLocalHTML(_ input: String) -> Bool {
        guard isHTMLPath(input) else { return false }
        let pathOnly = stripQueryAndFragment(input)
        guard let slash = pathOnly.firstIndex(of: "/") else { return true }
        let first = pathOnly[..<slash]
        return !first.contains(".") && !first.contains(":")
    }

    private static func stripQueryAndFragment(_ s: String) -> String {
        let noFrag = s.split(separator: "#", maxSplits: 1).first.map(String.init) ?? s
        return noFrag.split(separator: "?", maxSplits: 1).first.map(String.init) ?? noFrag
    }

    private static func splitPathQueryFragment(_ raw: String) -> (String, String?, String?) {
        var rest = raw
        var fragment: String?
        if let hash = rest.firstIndex(of: "#") {
            fragment = String(rest[rest.index(after: hash)...])
            rest = String(rest[..<hash])
        }
        var query: String?
        if let q = rest.firstIndex(of: "?") {
            query = String(rest[rest.index(after: q)...])
            rest = String(rest[..<q])
        }
        return (rest, query, fragment)
    }

    private static func normalizeRelative(_ raw: String) -> String? {
        var stack: [String] = []
        for seg in raw.split(separator: "/") {
            switch seg {
            case "", ".": continue
            case "..":
                guard !stack.isEmpty else { return nil }
                stack.removeLast()
            default:
                stack.append(String(seg))
            }
        }
        return stack.isEmpty ? nil : stack.joined(separator: "/")
    }

    private static func buildHostURL(
        authority: String,
        path: String,
        query: String?,
        fragment: String?
    ) -> URL? {
        var comps = URLComponents()
        comps.scheme = hostScheme
        comps.host = authority
        comps.path = path.hasPrefix("/") ? path : "/\(path)"
        comps.query = query
        comps.fragment = fragment
        return comps.url
    }
}
