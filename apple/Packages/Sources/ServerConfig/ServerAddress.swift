import Foundation

/// Turns what people type ("192.168.1.50", "macbook.local:8096/", "media.example.com") into base URLs.
public enum ServerAddress {
    public enum Failure: LocalizedError, Equatable {
        case empty, invalid, unsupportedScheme(String), credentials
        public var errorDescription: String? {
            switch self {
            case .empty: "Enter the address of your server."
            case .invalid: "That doesn't look like a valid address."
            case .unsupportedScheme(let s): "“\(s)” addresses aren't supported. Use http or https."
            case .credentials: "Leave the user name and password out of the address."
            }
        }
    }

    /// Port of the media server, tried when a local address comes without one.
    public static let defaultPort = 8096

    /// Canonical base URL: lowercase scheme and host, no trailing slash, query or fragment.
    /// Without a scheme, local hosts use http and public ones https.
    public static func normalize(_ input: String) throws -> URL {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw Failure.empty }
        guard !text.contains(where: \.isWhitespace) else { throw Failure.invalid }

        var scheme: String?
        if let r = text.range(of: "://") {
            let s = text[..<r.lowerBound].lowercased()
            guard s == "http" || s == "https" else { throw Failure.unsupportedScheme(s) }
            scheme = s
            text = String(text[r.upperBound...])
        }
        let split = text.firstIndex { "/?#".contains($0) } ?? text.endIndex
        var authority = String(text[..<split])
        guard !authority.contains("@") else { throw Failure.credentials }
        // A bare IPv6 address needs brackets; with a port it must already have them.
        if !authority.hasPrefix("["), authority.filter({ $0 == ":" }).count > 1 { authority = "[\(authority)]" }

        guard var parts = URLComponents(string: "http://\(authority)"),
              let host = parts.host?.lowercased(), !host.isEmpty, host != "[]" else { throw Failure.invalid }
        if authority.last == ":" || parts.port.map({ !(1...65535).contains($0) }) == true { throw Failure.invalid }
        if host.hasPrefix("[") {
            let inner = host.dropFirst().dropLast()
            guard inner.contains(":"), inner.allSatisfy({ $0.isHexDigit || ":.%".contains($0) || $0.isLetter }) else {
                throw Failure.invalid
            }
        } else if looksLikeIPv4(host), octets(host) == nil {
            throw Failure.invalid
        }
        parts.host = host
        parts.scheme = scheme ?? (isLocal(host: host) ? "http" : "https")
        if parts.port == (parts.scheme == "http" ? 80 : 443) { parts.port = nil }

        var path = String(text[split...].prefix { !"?#".contains($0) })
        while path.hasSuffix("/") { path.removeLast() }
        // People paste the address of the API or of a page of the web app.
        if path == "/api" || path == "/login" { path = "" }
        parts.path = path
        guard let url = parts.url else { throw Failure.invalid }
        return url
    }

    /// Addresses to try, best first: a local host without port may use the server's default one.
    public static func candidates(_ input: String) throws -> [URL] {
        let url = try normalize(input)
        guard url.port == nil, let host = url.host(percentEncoded: false), isLocal(host: host), url.scheme == "http",
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return [url] }
        parts.port = defaultPort
        let own = parts.url
        // Tailscale can give its names a certificate.
        parts.port = nil
        parts.scheme = "https"
        return [own, url, host.hasSuffix(".ts.net") ? parts.url : nil].compactMap(\.self)
    }

    public static func isLocal(host raw: String) -> Bool {
        let host = raw.trimmingCharacters(in: CharacterSet(charactersIn: "[]")).lowercased()
        if host.contains(":") {
            return host == "::1" || host.hasPrefix("fe80:") || host.hasPrefix("fc") || host.hasPrefix("fd")
        }
        if let o = octets(host) {
            return o[0] == 10 || o[0] == 127 || (o[0] == 192 && o[1] == 168) || (o[0] == 172 && (16...31).contains(o[1]))
                || (o[0] == 169 && o[1] == 254) || (o[0] == 100 && (64...127).contains(o[1]))
        }
        return !host.contains(".") || [".local", ".lan", ".home", ".internal", ".home.arpa", ".ts.net"].contains { host.hasSuffix($0) }
    }

    private static func looksLikeIPv4(_ host: String) -> Bool { host.allSatisfy { $0.isNumber || $0 == "." } }
    private static func octets(_ host: String) -> [Int]? {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false).compactMap { Int($0) }
        return parts.count == 4 && looksLikeIPv4(host) && parts.allSatisfy { (0...255).contains($0) } ? parts : nil
    }
}
