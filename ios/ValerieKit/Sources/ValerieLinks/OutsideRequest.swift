import Foundation

/// What may be asked of Valerie from outside the app: by a `valerie://` link (widgets, other apps), a Shortcuts action or the share sheet.
public enum OutsideRequest: Sendable, Equatable {
    /// A web address, in the space of that name; without one, where a link from another app goes.
    case open(URL, space: String? = nil)
    /// Without words: the search field.
    case search(String? = nil)
    /// A space's start page.
    case newTab
    case privateTab, readingList
    /// Only to the front.
    case show
    case space(String)

    /// The links that do something: valerie://open?url=<a web address, percent-encoded>, search, new-tab, private-tab, reading-list and show.
    /// Any app or website can use them, so anything that isn't exactly one of these is nil.
    public init?(link: URL) {
        guard let c = URLComponents(url: link, resolvingAgainstBaseURL: false), c.scheme?.lowercased() == "valerie", c.user == nil, c.password == nil,
              c.port == nil, c.fragment == nil, ["", "/"].contains(c.path) else { return nil }
        let name = c.host?.lowercased() ?? ""
        if name == "open" {
            guard let q = c.queryItems, q.count == 1, q[0].name == "url", let url = q[0].value.flatMap(Self.webAddress) else { return nil }
            self = .open(url)
            return
        }
        guard c.query == nil, let r = [Self.search(), .newTab, .privateTab, .readingList, .show].first(where: { $0.name == name }) else { return nil }
        self = r
    }

    private var name: String? {
        switch self {
        case .search(nil): "search"
        case .newTab: "new-tab"
        case .privateTab: "private-tab"
        case .readingList: "reading-list"
        case .show: "show"
        default: nil
        }
    }

    /// The link that asks for it; nil for what only Valerie's own actions can ask.
    public var link: URL? { name.flatMap { URL(string: "valerie://\($0)") } }

    /// An http or https address with a host, and nothing else.
    public static func webAddress(_ text: String) -> URL? {
        guard !text.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0) }),
              let url = URL(string: text), ["http", "https"].contains(url.scheme?.lowercased()), url.host()?.isEmpty == false else { return nil }
        return url
    }

    /// The first web address in a text that an app shares instead of a link.
    public static func firstAddress(in text: String) -> URL? {
        let find = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        return find?.matches(in: text, range: NSRange(text.startIndex..., in: text)).lazy.compactMap { $0.url.flatMap { webAddress($0.absoluteString) } }.first
    }
}

/// Where a request goes inside the app. The widgets have the actions of Control Center's buttons too, but the system runs those in the app.
@MainActor public enum Outside {
    private static var waiting: OutsideRequest?
    public static var take: ((OutsideRequest) throws -> Void)? {
        didSet {
            guard let r = waiting, let take else { return }
            waiting = nil
            try? take(r)
        }
    }

    public static func ask(_ r: OutsideRequest) throws {
        if let take { try take(r) } else { waiting = r }
    }
}
import Foundation

/// What may be asked of Valerie from outside the app: by a `valerie://` link (widgets, other apps), a Shortcuts action or the share sheet.
public enum OutsideRequest: Sendable, Equatable {
    /// A web address, in the space of that name; without one, where a link from another app goes.
    case open(URL, space: String? = nil)
    /// Without words: the search field.
    case search(String? = nil)
    /// A space's start page.
    case newTab
    case privateTab, readingList
    /// Only to the front.
    case show
    case space(String)

    /// The links that do something: valerie://open?url=<a web address, percent-encoded>, search, new-tab, private-tab, reading-list and show.
    /// Any app or website can use them, so anything that isn't exactly one of these is nil.
    public init?(link: URL) {
        guard let c = URLComponents(url: link, resolvingAgainstBaseURL: false), c.scheme?.lowercased() == "valerie", c.user == nil, c.password == nil,
              c.port == nil, c.fragment == nil, ["", "/"].contains(c.path) else { return nil }
        let name = c.host?.lowercased() ?? ""
        if name == "open" {
            guard let q = c.queryItems, q.count == 1, q[0].name == "url", let url = q[0].value.flatMap(Self.webAddress) else { return nil }
            self = .open(url)
            return
        }
        guard c.query == nil, let r = [Self.search(), .newTab, .privateTab, .readingList, .show].first(where: { $0.name == name }) else { return nil }
        self = r
    }

    private var name: String? {
        switch self {
        case .search(nil): "search"
        case .newTab: "new-tab"
        case .privateTab: "private-tab"
        case .readingList: "reading-list"
        case .show: "show"
        default: nil
        }
    }

    /// The link that asks for it; nil for what only Valerie's own actions can ask.
    public var link: URL? { name.flatMap { URL(string: "valerie://\($0)") } }

    /// An http or https address with a host, and nothing else.
    public static func webAddress(_ text: String) -> URL? {
        guard !text.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0) }),
              let url = URL(string: text), ["http", "https"].contains(url.scheme?.lowercased()), url.host()?.isEmpty == false else { return nil }
        return url
    }

    /// The first web address in a text that an app shares instead of a link.
    public static func firstAddress(in text: String) -> URL? {
        let find = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        return find?.matches(in: text, range: NSRange(text.startIndex..., in: text)).lazy.compactMap { $0.url.flatMap { webAddress($0.absoluteString) } }.first
    }
}

/// Where a request goes inside the app. The widgets have the actions of Control Center's buttons too, but the system runs those in the app.
@MainActor public enum Outside {
    private static var waiting: OutsideRequest?
    public static var take: ((OutsideRequest) throws -> Void)? {
        didSet {
            guard let r = waiting, let take else { return }
            waiting = nil
            try? take(r)
        }
    }

    public static func ask(_ r: OutsideRequest) throws {
        if let take { try take(r) } else { waiting = r }
    }
}
