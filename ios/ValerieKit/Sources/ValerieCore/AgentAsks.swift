import Foundation

/// What an agent on your computer needs you for (src/phone_asks.rs). It lies in your iCloud, sealed with the sync key.
public struct AgentAsk: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var at = 0
    public var until = 0
    /// The computer it's from.
    public var from = ""
    public var who = ""
    public var note = ""
    public var choices: [String] = []
    /// Empty when there's no page to it.
    public var url = ""
    public var title = ""
    public var profile = ""

    public init(id: String) { self.id = id }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func text(_ k: CodingKeys) throws -> String { try c.decodeIfPresent(String.self, forKey: k) ?? "" }
        id = try c.decode(String.self, forKey: .id)
        at = try c.decodeIfPresent(Int.self, forKey: .at) ?? 0
        until = try c.decodeIfPresent(Int.self, forKey: .until) ?? 0
        choices = try c.decodeIfPresent([String].self, forKey: .choices) ?? []
        (from, who, note, url, title, profile) = try (text(.from), text(.who), text(.note), text(.url), text(.title), text(.profile))
    }

    public var isOver: Bool { until < BrowserState.now() }
    /// What sign-ins are shared across there; nil when there's no page.
    public var site: String? { URL(string: url)?.host.map { Self.site(ofHost: $0) } }

    /// accounts.google.com → google.com, www.bbc.co.uk → bbc.co.uk, as `cookie_base` in src/app.rs has it.
    public static func site(ofHost host: String) -> String {
        let host = host.lowercased(), parts = host.split(separator: ".")
        guard !Routing.isIPAddress(host), parts.count > 2 else { return host }
        let two = parts.last!.count == 2 && ["co", "com", "org", "net", "ac", "gov", "edu", "ne", "or"].contains(parts[parts.count - 2])
        return parts.suffix(two ? 3 : 2).joined(separator: ".")
    }
}

/// What goes back.
public struct AgentAnswer: Codable, Sendable, Equatable {
    public struct Cookie: Codable, Sendable, Equatable {
        public var domain, name, path, value: String
        /// Seconds since 1970; 0 for one that lasts until the browser quits.
        public var expires: Double
        public var secure, http_only: Bool

        public init(_ c: HTTPCookie) {
            (domain, name, path, value) = (c.domain, c.name, c.path, c.value)
            (expires, secure, http_only) = (c.expiresDate?.timeIntervalSince1970 ?? 0, c.isSecure, c.isHTTPOnly)
        }

        public func belongs(to site: String) -> Bool {
            let d = domain.hasPrefix(".") ? String(domain.dropFirst()) : domain
            return d == site || d.hasSuffix("." + site)
        }
    }

    public var id: String
    public var done: Bool
    public var choice: String?
    public var note = ""
    public var from: String
    public var url = ""
    public var cookies: [Cookie] = []

    public init(to ask: AgentAsk, done: Bool, choice: String? = nil, from: String) { (id, self.done, self.choice, self.from) = (ask.id, done, choice, from) }
}
