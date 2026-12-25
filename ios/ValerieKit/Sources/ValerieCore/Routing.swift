import Foundation

/// Address rules, ported from src/routing.rs. `ios/fixtures/inputs.json` holds the cases both sides are tested with.
public enum Routing {
    /// `*` matches any run of characters; matching is case-insensitive.
    public static func glob(_ pattern: String, _ text: String) -> Bool {
        let p = Array(pattern.lowercased()), t = Array(text.lowercased())
        var pi = 0, ti = 0, star: Int?, mark = 0
        while ti < t.count {
            if pi < p.count, p[pi] == "*" {
                star = pi; mark = ti; pi += 1
            } else if pi < p.count, p[pi] == t[ti] {
                pi += 1; ti += 1
            } else if let s = star {
                pi = s + 1; mark += 1; ti = mark
            } else {
                return false
            }
        }
        return p[pi...].allSatisfy { $0 == "*" }
    }

    /// The space an address should open in, if any rule matches.
    public static func route(_ routes: [Route], url: String) -> String? {
        let host = URLComponents(string: url)?.host?.lowercased() ?? ""
        return routes.first { r in
            r.pattern.contains("://") ? glob(r.pattern, url) : glob(r.pattern, host) || glob("*." + r.pattern, host)
        }?.space
    }

    private static func isIPv4(_ s: some StringProtocol) -> Bool { var a = in_addr(); return inet_pton(AF_INET, String(s), &a) == 1 }
    private static func isIPv6(_ s: some StringProtocol) -> Bool { var a = in6_addr(); return inet_pton(AF_INET6, String(s), &a) == 1 }

    /// An IP address without a port or brackets.
    public static func isIPAddress(_ host: String) -> Bool { isIPv4(host) || isIPv6(host) }

    private static func isIP(_ host: String) -> Bool {
        if isIPv4(host) { return true }
        if host.hasPrefix("["), let end = host.lastIndex(of: "]") {
            let rest = host[host.index(after: end)...]
            return isIPv6(host[host.index(after: host.startIndex)..<end]) && (rest.isEmpty || rest.first == ":" && UInt16(rest.dropFirst()) != nil)
        }
        guard let colon = host.lastIndex(of: ":") else { return false }
        return isIPv4(host[..<colon]) && UInt16(host[host.index(after: colon)...]) != nil
    }

    /// A page that others can open too: on the web, at a public name or address, and without a password in it.
    public static func shareable(_ address: String) -> URL? {
        guard let url = URL(string: address), ["http", "https"].contains(url.scheme?.lowercased()), url.user == nil, url.password == nil,
              let host = url.host?.lowercased(), !isIPv6(host) else { return nil }
        if isIPv4(host) {
            let n = host.split(separator: ".").compactMap { Int($0) }
            let own = [0, 10, 127].contains(n[0]) || n[0] >= 224 || (n[0], n[1]) == (192, 168) || (n[0], n[1]) == (169, 254)
                || n[0] == 172 && 16...31 ~= n[1] || n[0] == 100 && 64...127 ~= n[1]
            return own ? nil : url
        }
        let end = host.split(separator: ".").last.map(String.init) ?? ""
        return host.contains(".") && !["local", "localhost", "internal", "lan", "test"].contains(end) && !host.hasSuffix(".home.arpa") ? url : nil
    }

    /// Whether typed text is an address rather than a search.
    public static func isAddress(_ input: String) -> Bool { address(input) != nil }

    private static func address(_ input: String) -> String? {
        let s = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = s.lowercased()
        if ["http://", "https://", "file://", "about:", "data:", "view-source:", "webkit-extension://"].contains(where: lower.hasPrefix) { return s }
        guard !s.contains(" ") else { return nil }
        let host = String(s.prefix { $0 != "/" })
        let ip = isIP(host)
        let name = host.prefix { $0 != ":" }
        let tld = name.split(separator: ".", omittingEmptySubsequences: false).last ?? ""
        let dotted = name.contains(".") && !name.hasPrefix(".") && !name.hasSuffix(".")
            && tld.count >= 2 && tld.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
        guard s.hasPrefix("localhost") || ip || dotted else { return nil }
        return (s.hasPrefix("localhost") || ip ? "http://" : "https://") + s
    }

    /// Command-bar input as an address: real addresses pass through, bare domains get https, the rest is a search.
    public static func resolve(_ input: String, searchEngine: String) -> String {
        address(input) ?? search(input, searchEngine: searchEngine)
    }

    /// The search for these words, also when they look like an address.
    public static func search(_ words: String, searchEngine: String) -> String {
        searchEngine.replacingOccurrences(of: "%s", with: formEncode(words.trimmingCharacters(in: .whitespacesAndNewlines)))
    }

    static func formEncode(_ s: String) -> String {
        s.utf8.map { b in
            switch b {
            case 0x20: "+"
            case 0x30...0x39, 0x41...0x5A, 0x61...0x7A, 0x2A, 0x2D, 0x2E, 0x5F: String(UnicodeScalar(b))
            default: String(format: "%%%02X", b)
            }
        }.joined()
    }

    static func formDecode(_ s: some StringProtocol) -> String {
        let plus = s.replacingOccurrences(of: "+", with: " ")
        return plus.removingPercentEncoding ?? plus
    }

    /// The address without tracking parameters (`utm_*`, `fbclid`, …); unchanged when it has none.
    public static func stripTracking(_ url: String, params: [String]) -> String {
        let parts = url.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
        guard let q = parts[0].firstIndex(of: "?"), !params.isEmpty else { return url }
        let pairs = parts[0][parts[0].index(after: q)...].split(separator: "&", omittingEmptySubsequences: false)
        func tracks(_ key: String) -> Bool {
            let k = key.lowercased()
            return params.contains { $0.hasSuffix("*") ? k.hasPrefix($0.dropLast().lowercased()) : $0.lowercased() == k }
        }
        // What stays is left exactly as it was: some sites sign their addresses.
        let keep = pairs.filter { !tracks(formDecode($0.prefix { $0 != "=" })) }
        guard keep.count < pairs.count else { return url }
        let query = keep.joined(separator: "&")
        return parts[0][..<q] + (query.isEmpty ? "" : "?" + query) + (parts.count > 1 ? "#" + parts[1] : "")
    }

    /// The front page of the site, without anything else that was in the address.
    public static func frontPage(_ url: String) -> URL? {
        guard let c = URLComponents(string: url), let scheme = c.scheme?.lowercased(), ["http", "https"].contains(scheme), c.host?.isEmpty == false else { return nil }
        var front = URLComponents()
        (front.scheme, front.host, front.port, front.path) = (scheme, c.host, c.port, "/")
        return front.url
    }

    /// The site as people know it: the host without "www.".
    public static func site(_ url: String) -> String {
        // Valerie's own page isn't a site.
        guard !url.lowercased().hasPrefix("valerie:") else { return "" }
        let host = URLComponents(string: url)?.host ?? ""
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// Whether an address is on this site, or on a subdomain of it.
    public static func site(_ url: String, isOf site: String) -> Bool {
        let s = Routing.site(url)
        return !site.isEmpty && (s == site || s.hasSuffix("." + site))
    }

    /// The site with its port, unless that's the usual one: two apps on one computer are two sites, each with its own icon.
    public static func place(_ url: String) -> String {
        let c = URLComponents(string: url), name = site(url)
        guard !name.isEmpty, let port = c?.port, port != (c?.scheme == "http" ? 80 : 443) else { return name }
        return "\(name):\(port)"
    }

    /// The site's name in a word: "mail.google.com" reads better as "Mail", and "youtube.com" as "YouTube".
    public static func name(_ url: String) -> String {
        let parts = site(url).split(separator: ".").filter { !["en", "m", "mobile"].contains($0) }
        guard let first = parts.first, !isIP(site(url)) else { return site(url).isEmpty ? url : site(url) }
        return ["youtube": "YouTube", "github": "GitHub", "linkedin": "LinkedIn"][first] ?? first.prefix(1).uppercased() + first.dropFirst()
    }
}
