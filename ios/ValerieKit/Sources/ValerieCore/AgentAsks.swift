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

    /// Hosts where everybody gets a name of their own: alice.github.io is a site by itself (`SHARED_HOSTS` in src/app.rs).
    static let sharedHosts = ["github.io", "gitlab.io", "pages.dev", "workers.dev", "vercel.app", "netlify.app", "web.app", "firebaseapp.com", "appspot.com", "herokuapp.com",
                              "fly.dev", "onrender.com", "azurewebsites.net", "cloudfront.net", "amazonaws.com", "blogspot.com", "myshopify.com", "ngrok.io", "ngrok-free.app", "ts.net"]

    /// accounts.google.com → google.com, www.bbc.co.uk → bbc.co.uk, as `cookie_base` in src/app.rs has it.
    public static func site(ofHost host: String) -> String {
        let host = host.lowercased(), parts = host.split(separator: ".")
        guard !Routing.isIPAddress(host), parts.count > 2, !sharedHosts.contains(where: { host.hasSuffix("." + $0) }) else { return host }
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

/// What agents work on at a computer now (`Work` in src/phone_asks.rs), for the start page.
public struct AgentWork: Codable, Sendable, Equatable, Identifiable {
    public struct Tab: Codable, Sendable, Equatable {
        public var tab: Int
        public var who, title, url: String
    }
    /// The computer's.
    public var id: String
    public var from: String
    public var at, until: Int
    public var tabs: [Tab]

    /// One tab that an agent is on.
    public struct Job: Sendable, Equatable, Identifiable {
        public var computer, from: String
        /// Nil until the computer has said which tab it is: you've only just answered.
        public var tab: Int?
        public var who, title, url: String
        public var id: String { "\(computer)/\(tab ?? -1)" }
        public var site: String { URL(string: url)?.host.map { AgentAsk.site(ofHost: $0) } ?? "" }

        public init(_ a: AgentAsk) { (computer, from, tab, who, title, url) = ("", a.from, nil, a.who, a.title, a.url) }
        init(_ w: AgentWork, _ t: Tab) { (computer, from, tab, who, title, url) = (w.id, w.from, t.tab, t.who, t.title, t.url) }
    }

    /// Every tab being worked on, leaving out computers that went quiet.
    public static func jobs(_ all: [AgentWork], now: Int = BrowserState.now()) -> [Job] {
        all.filter { $0.until >= now }.sorted { $0.id < $1.id }.flatMap { w in w.tabs.map { Job(w, $0) } }
    }

    /// The job that goes on after you've answered `a`: the same agent on that site, or on any, or another one on that site.
    public static func job(after a: AgentAsk, in jobs: [Job]) -> Job? {
        let here = jobs.filter { $0.from == a.from }
        return here.first { $0.who == a.who && $0.site == a.site } ?? here.first { $0.who == a.who } ?? here.first { $0.site == a.site }
    }
}

/// Asks a computer for pictures of a tab. It counts only until `until`, so a phone that's put away stops them by itself.
public struct AgentWatch: Codable, Sendable, Equatable {
    public var id: String
    public var tab, until: Int
    public init(id: String, tab: Int, until: Int) { (self.id, self.tab, self.until) = (id, tab, until) }
}

public struct AgentPicture: Codable, Sendable, Equatable {
    public var id: String
    public var tab, at: Int
    public var title, url: String
    public var jpeg: Data
}

/// What agents work on at a computer now (`Work` in src/phone_asks.rs), for the start page.
public struct AgentWork: Codable, Sendable, Equatable, Identifiable {
    public struct Tab: Codable, Sendable, Equatable {
        public var tab: Int
        public var who, title, url: String
    }
    /// The computer's.
    public var id: String
    public var from: String
    public var at, until: Int
    public var tabs: [Tab]

    /// One tab that an agent is on.
    public struct Job: Sendable, Equatable, Identifiable {
        public var computer, from: String
        /// Nil until the computer has said which tab it is: you've only just answered.
        public var tab: Int?
        public var who, title, url: String
        public var id: String { "\(computer)/\(tab ?? -1)" }
        public var site: String { URL(string: url)?.host.map { AgentAsk.site(ofHost: $0) } ?? "" }

        public init(_ a: AgentAsk) { (computer, from, tab, who, title, url) = ("", a.from, nil, a.who, a.title, a.url) }
        init(_ w: AgentWork, _ t: Tab) { (computer, from, tab, who, title, url) = (w.id, w.from, t.tab, t.who, t.title, t.url) }
    }

    /// Every tab being worked on, leaving out computers that went quiet.
    public static func jobs(_ all: [AgentWork], now: Int = BrowserState.now()) -> [Job] {
        all.filter { $0.until >= now }.sorted { $0.id < $1.id }.flatMap { w in w.tabs.map { Job(w, $0) } }
    }

    /// The job that goes on after you've answered `a`: the same agent on that site, or on any, or another one on that site.
    public static func job(after a: AgentAsk, in jobs: [Job]) -> Job? {
        let here = jobs.filter { $0.from == a.from }
        return here.first { $0.who == a.who && $0.site == a.site } ?? here.first { $0.who == a.who } ?? here.first { $0.site == a.site }
    }
}

/// Asks a computer for pictures of a tab. It counts only until `until`, so a phone that's put away stops them by itself.
public struct AgentWatch: Codable, Sendable, Equatable {
    public var id: String
    public var tab, until: Int
    public init(id: String, tab: Int, until: Int) { (self.id, self.tab, self.until) = (id, tab, until) }
}

public struct AgentPicture: Codable, Sendable, Equatable {
    public var id: String
    public var tab, at: Int
    public var title, url: String
    public var jpeg: Data
}
