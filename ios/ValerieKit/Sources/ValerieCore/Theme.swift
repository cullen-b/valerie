import Foundation

public struct RGB: Sendable, Equatable, Hashable, Codable {
    public var r, g, b: Double

    public init(r: Double, g: Double, b: Double) { (self.r, self.g, self.b) = (r, g, b) }

    public init?(hex: String) {
        var h = hex.trimmingCharacters(in: .whitespaces)
        guard h.hasPrefix("#") else { return nil }
        h.removeFirst()
        if h.count == 3 || h.count == 4 { h = h.map { "\($0)\($0)" }.joined() }
        guard h.count == 6 || h.count == 8, let v = UInt64(h.prefix(6), radix: 16) else { return nil }
        self.init(r: Double(v >> 16 & 255) / 255, g: Double(v >> 8 & 255) / 255, b: Double(v & 255) / 255)
    }

    public func mixed(with o: RGB, _ t: Double) -> RGB {
        RGB(r: r + (o.r - r) * t, g: g + (o.g - g) * t, b: b + (o.b - b) * t)
    }

    /// WCAG relative luminance.
    public var luminance: Double {
        func lin(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
    }

    public func contrast(with o: RGB) -> Double {
        let (a, b) = (luminance, o.luminance)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }
}

public struct Theme: Sendable, Equatable, Hashable, Codable {
    public var light: Bool
    public var bg1, bg2, accent, fg: RGB

    public init(light: Bool, bg1: RGB, bg2: RGB, accent: RGB, fg: RGB? = nil) {
        (self.light, self.bg1, self.bg2, self.accent) = (light, bg1, bg2, accent)
        self.fg = fg ?? (light ? Theme.darkText : Theme.lightText)
    }

    static let lightText = RGB(hex: "#ecebf5")!
    static let darkText = RGB(hex: "#23201c")!

    public static let midnight = Theme(light: false, bg1: RGB(hex: "#171a2b")!, bg2: RGB(hex: "#2a1f3d")!, accent: RGB(hex: "#9d8cff")!)

    public static func preset(_ name: String) -> Theme? {
        Defaults.presets.first { $0.name == name }.flatMap { Theme(mode: $0.mode, background: $0.background, accent: $0.accent, foreground: nil) }
    }

    init?(mode: String, background: [String], accent: String, foreground: String?) {
        guard let a = RGB(hex: accent), let b1 = background.first.flatMap(RGB.init(hex:)) else { return nil }
        let b2 = background.dropFirst().first.flatMap(RGB.init(hex:)) ?? b1
        self.init(light: mode == "light", bg1: b1, bg2: b2, accent: a, fg: foreground.flatMap(RGB.init(hex:)))
    }

    init?(_ y: YAMLValue) {
        self.init(mode: y["mode"].string ?? "dark", background: y["background"].strings ?? [], accent: y["accent"].string ?? "",
                  foreground: y["foreground"].string)
    }

    /// Part-way between two spaces' looks, for the interactive swipe.
    public func mixed(with o: Theme, _ t: Double) -> Theme {
        Theme(light: t < 0.5 ? light : o.light, bg1: bg1.mixed(with: o.bg1, t), bg2: bg2.mixed(with: o.bg2, t),
              accent: accent.mixed(with: o.accent, t), fg: fg.mixed(with: o.fg, t))
    }
}
