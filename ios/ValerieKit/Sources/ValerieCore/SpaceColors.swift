import Foundation

/// What a space's `theme` says in the settings, as it's written there: a theme's name, colors of its own, or nothing.
public enum ThemeValue: Codable, Sendable, Equatable {
    public struct Own: Codable, Sendable, Equatable {
        public var mode: String?
        public var background: [String]
        public var accent: String
        public var foreground: String?
    }
    case none, named(String), own(Own)

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        self = if c.decodeNil() { .none } else if let n = try? c.decode(String.self) { .named(n) } else { .own(try c.decode(Own.self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .none: try c.encodeNil()
        case .named(let n): try c.encode(n)
        case .own(let o): try c.encode(o)
        }
    }

    init(_ y: YAMLValue) {
        self = if let n = y.string { .named(n) } else if let a = y["accent"].string {
            .own(Own(mode: y["mode"].string, background: y["background"].strings ?? [], accent: a, foreground: y["foreground"].string))
        } else { .none }
    }

    public init(_ t: Theme) { self = .own(Own(mode: t.light ? "light" : "dark", background: [t.bg1.hex, t.bg2.hex], accent: t.accent.hex)) }

    var ref: ThemeRef? {
        switch self {
        case .none: nil
        case .named(let n): .named(n)
        case .own(let o): Theme(mode: o.mode ?? "dark", background: o.background, accent: o.accent, foreground: o.foreground).map(ThemeRef.inline)
        }
    }
}

/// A color you picked, in this phone's file for computers (`PhoneColor` in src/phone_requests.rs).
public struct SpaceColor: Codable, Sendable, Equatable {
    public var set: [String]
    public var to: ThemeValue
    /// What the setting said before, and the picks since that a computer may have taken over already.
    public var from: [ThemeValue]
    public var at: Int
}

/// The colors you picked on this phone. Each one shows here at once, and stays until the settings that sync say the same or
/// somebody changed them on a computer. Without sync it stays for good.
public struct SpaceColors: Codable, Sendable, Equatable {
    struct Pick: Codable, Sendable, Equatable {
        var color: SpaceColor
        /// It was in this phone's file, so a computer may have seen it.
        var sent = false
    }
    var picks: [Pick] = []

    public init() {}

    public static let mobile = ["mobile", "space", "theme"]
    public static func setting(_ space: Space) -> [String]? {
        switch space.kind {
        case .mobile: mobile
        case .shared: ["spaces", space.name, "theme"]
        case .private: nil
        }
    }

    public subscript(_ set: [String]) -> ThemeValue? { picks.first { $0.color.set == set }?.color.to }

    public mutating func pick(_ to: ThemeValue, for set: [String], in config: AppConfig, now: Int) {
        if let i = picks.firstIndex(where: { $0.color.set == set }) {
            var c = picks[i].color
            guard c.to != to else { return }
            if picks[i].sent { c.from = (c.from + [c.to]).suffix(20) }
            (c.to, c.at) = (to, max(now, c.at + 1))
            picks[i] = Pick(color: c)
        } else {
            let was = config.themeValue(set) ?? .none
            if was != to { picks.append(Pick(color: SpaceColor(set: set, to: to, from: [was], at: now))) }
        }
    }

    /// New settings came from a computer: a pick that they have now is done, and one that somebody overruled there goes.
    public mutating func settle(with config: AppConfig) {
        picks.removeAll { p in config.themeValue(p.color.set).map { $0 == p.color.to || !p.color.from.contains($0) } ?? false }
    }

    /// What this phone's file says: only spaces that are in the settings can take a color there.
    public func outgoing(_ config: AppConfig) -> [SpaceColor] {
        config.mobile.spaceColors ? picks.map(\.color).filter { config.themeValue($0.set) != nil } : []
    }

    public mutating func sending(_ colors: [SpaceColor]) {
        for i in picks.indices where colors.contains(picks[i].color) { picks[i].sent = true }
    }
}

extension AppConfig {
    /// The setting as it's written; nil for a space that the settings don't have.
    func themeValue(_ set: [String]) -> ThemeValue? {
        if set == SpaceColors.mobile { return ThemeValue(raw["mobile"]["space"]["theme"]) }
        guard set.count == 3, set[0] == "spaces" else { return nil }
        if let s = raw["spaces"].list?.first(where: { $0["name"].string == set[1] }) { return ThemeValue(s["theme"]) }
        return nil
    }

    public func theme(_ v: ThemeValue) -> Theme { theme(v.ref) }

    /// Valerie's own themes, then yours.
    public var themeNames: [String] { Defaults.presets.map(\.name) + themes.keys.filter { n in !Defaults.presets.contains { $0.name == n } }.sorted() }

    /// The name of the theme that a space has, if it isn't one of its own.
    public func themeName(forSpace name: String, at index: Int) -> String? {
        switch spaces.first(where: { $0.name == name })?.theme {
        case .named(let n): n
        case .inline: nil
        case nil: (Defaults.presets.map(\.name) + themes.keys.sorted())[index % (Defaults.presets.count + themes.count)]
        }
    }
}

extension RGB {
    public var hex: String {
        func byte(_ v: Double) -> Int { Int((min(1, max(0, v)) * 255).rounded()) }
        return String(format: "#%02x%02x%02x", byte(r), byte(g), byte(b))
    }
}

extension Theme {
    /// A whole theme from one color. `themeFrom` in ui/welcome.html does the same on computers.
    public init(from c: RGB, light: Bool) {
        let paper = light ? RGB(r: 1, g: 1, b: 1) : RGB(hex: "#0c0b10")!, ink = light ? RGB(r: 0, g: 0, b: 0) : RGB(r: 1, g: 1, b: 1)
        let back = paper.mixed(with: c, light ? 0.26 : 0.28)
        var a = c
        for _ in 0..<24 where a.contrast(with: back) < (light ? 3 : 4.5) { a = a.mixed(with: ink, 0.1) }
        self.init(light: light, bg1: paper.mixed(with: c, light ? 0.12 : 0.14), bg2: back, accent: a)
    }
}
