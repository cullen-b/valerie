import Foundation

/// The settings for websites that the phone shares with the desktop: `pages`, `privacy`, `reader_view`, `translate` and `sites`.
public struct WebConfig: Sendable, Equatable {
    /// System: as the phone. Always: every site that has a dark look of its own uses it.
    public enum Dark: String, Sendable { case off, system, always }
    public enum Cookies: String, Sendable { case reject, hide, off }

    /// What the settings say about one site; nil: nothing.
    public struct Site: Sendable, Equatable {
        public var dark: Bool?
        public var adBlocking: Bool?
        public var cookies: Cookies?
    }

    public var dark = Dark.off
    /// Sites with no dark look of their own get their colours flipped.
    public var flipsLight = false
    public var cookies = Cookies.reject
    public var reader = ReaderStyle()
    public var translateTo = "en"
    /// An address with %l for the language and %u for the page.
    public var translateService = ""
    public var sites: [String: Site] = [:]

    init(_ raw: YAMLValue) {
        // YAML reads a bare `off` as false.
        func word(_ y: YAMLValue) -> String? { y.bool == false ? "off" : y.string }
        dark = word(raw["pages"]["dark_mode"]).flatMap(Dark.init) ?? dark
        flipsLight = raw["pages"]["dark_fallback"].string == "invert"
        cookies = word(raw["privacy"]["cookie_banners"]).flatMap(Cookies.init) ?? cookies
        reader = ReaderStyle(raw["reader_view"])
        translateTo = raw["translate"]["language"].string.flatMap { $0.isEmpty ? nil : $0 } ?? translateTo
        translateService = raw["translate"]["service"].string ?? ""
        for (host, s) in raw["sites"].map ?? [:] {
            sites[host.lowercased()] = Site(dark: word(s["dark_mode"]).map { $0 == "always" }, adBlocking: s["ad_blocking"].bool, cookies: word(s["cookie_banners"]).flatMap(Cookies.init))
        }
    }

    /// Every entry that covers the host, the longest name last and so on top, as `site_settings_for` has it on the desktop.
    public func site(_ host: String) -> Site {
        let host = host.lowercased()
        return sites.filter { host == $0.key || host.hasSuffix("." + $0.key) }.sorted { $0.key.count < $1.key.count }.reduce(into: Site()) { out, s in
            out.dark = s.value.dark ?? out.dark
            out.adBlocking = s.value.adBlocking ?? out.adBlocking
            out.cookies = s.value.cookies ?? out.cookies
        }
    }

    /// The translating service's address for a page.
    public func translated(_ url: String) -> String? {
        guard translateService.contains("%u"), url.hasPrefix("http") else { return nil }
        return translateService.replacingOccurrences(of: "%l", with: translateTo).replacingOccurrences(of: "%u", with: Routing.formEncode(url))
    }
}

/// How the reader looks: `reader_view` in the settings, or what you chose on this phone.
public struct ReaderStyle: Codable, Sendable, Equatable {
    public enum Theme: String, Codable, Sendable, CaseIterable { case auto, light, sepia, gray, dark, black }
    public enum Font: String, Codable, Sendable, CaseIterable { case serif, sans, mono }
    public var theme = Theme.auto
    public var font = Font.serif
    public var size = 19.0
    public var lineHeight = 1.65

    public init() {}

    init(_ y: YAMLValue) {
        theme = y["theme"].string.flatMap(Theme.init) ?? theme
        font = y["font"].string.flatMap(Font.init) ?? font
        size = min(40, max(12, y["font_size"].double ?? size))
        lineHeight = min(3, max(1, y["line_height"].double ?? lineHeight))
    }
}

/// What you chose for one site in Page Tools, on this phone; nil: as the settings have it.
public struct SiteChoice: Codable, Sendable, Equatable {
    public var textSize: Double?
    public var dark: Bool?
    public var adBlocking: Bool?
    /// What you hid on it, as CSS selectors.
    public var hidden: [String]?
    public init(textSize: Double? = nil, dark: Bool? = nil, adBlocking: Bool? = nil) { (self.textSize, self.dark, self.adBlocking) = (textSize, dark, adBlocking) }
}

extension DeviceSettings {
    /// The steps of the text size buttons, in percent.
    public static let textSizes: [Double] = [50, 75, 85, 90, 100, 110, 120, 135, 150, 175, 200, 250, 300]

    /// Changes what you chose for the site; one without choices isn't kept.
    public mutating func choose(_ host: String, _ change: (inout SiteChoice) -> Void) {
        var c = sites[host] ?? SiteChoice()
        change(&c)
        sites[host] = c == SiteChoice() ? nil : c
    }
}
