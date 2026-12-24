import Foundation
import Testing
@testable import ValerieCore

struct SpaceColorTests {
    private let home = ["spaces", "Home", "theme"]
    private func settings(_ theme: String, _ rest: String = "") -> AppConfig { AppConfig(yaml: "spaces: [{name: Home, theme: \(theme)}, {name: Bare}]\n" + rest) }

    @Test func aPickStaysUntilAComputerHasIt() {
        var c = SpaceColors()
        c.pick(.named("forest"), for: home, in: settings("midnight"), now: 10)
        #expect(c[home] == .named("forest") && c.outgoing(settings("midnight")).map(\.from) == [[.named("midnight")]])
        // Something else changed in the settings.
        c.settle(with: settings("midnight", "liquid_glass: true"))
        #expect(c[home] == .named("forest"))
        c.settle(with: settings("forest"))
        #expect(c == SpaceColors())
    }

    @Test func aComputersOwnChangeWins() {
        var c = SpaceColors()
        c.pick(.named("forest"), for: home, in: settings("midnight"), now: 10)
        c.settle(with: settings("grape"))
        #expect(c[home] == nil)
        // The color it has already isn't a pick.
        c.pick(.named("grape"), for: home, in: settings("grape"), now: 11)
        #expect(c == SpaceColors())
    }

    /// A computer took the first pick while you were already on the next one.
    @Test func theLastOfTwoPicksWins() {
        var c = SpaceColors()
        let was = settings("midnight")
        c.pick(.named("forest"), for: home, in: was, now: 10)
        c.sending(c.outgoing(was))
        c.pick(.named("ocean"), for: home, in: was, now: 10)
        #expect(c.outgoing(was).first?.from == [.named("midnight"), .named("forest")] && c.outgoing(was).first?.at == 11)
        c.settle(with: settings("forest"))
        #expect(c[home] == .named("ocean"))
        // Dragging over the color wheel makes hundreds that nobody saw.
        for i in 0..<300 { c.pick(ValerieCore.ThemeValue(Theme(from: RGB(r: Double(i) / 300, g: 0.5, b: 0.5), light: false)), for: home, in: was, now: 12) }
        #expect(c.outgoing(was).first?.from == [.named("midnight"), .named("forest")])
    }

    @Test func everySpaceAndOnlyThoseInTheSettings() throws {
        var c = SpaceColors()
        let s = settings("{mode: light, background: ['#ffeedd'], accent: '#aa5500'}")
        c.pick(.named("rose"), for: home, in: s, now: 1)
        c.pick(.named("rose"), for: ["spaces", "Bare", "theme"], in: s, now: 1)
        c.pick(.named("rose"), for: ["spaces", "Elsewhere", "theme"], in: s, now: 1)
        c.pick(.named("ocean"), for: SpaceColors.mobile, in: s, now: 1)
        let out = c.outgoing(s)
        #expect(out.map(\.set) == [home, ["spaces", "Bare", "theme"], SpaceColors.mobile])
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        // As the computer's settings have it, so that it can tell whether it's still the same.
        #expect(try String(decoding: e.encode(out.map(\.from)), as: UTF8.self) == ##"[[{"accent":"#aa5500","background":["#ffeedd"],"mode":"light"}],[null],["rose"]]"##)
        #expect(try JSONDecoder().decode(SpaceColors.self, from: e.encode(c)) == c)
        #expect(c.outgoing(settings("midnight", "mobile: {space_colors: false}")).isEmpty)
    }

    @Test func anyColorMakesAThemeYouCanRead() {
        for light in [true, false] {
            for hex in ["#000000", "#ffffff", "#ff0000", "#ffff00", "#0000ff", "#808080", "#9d8cff"] {
                let t = Theme(from: RGB(hex: hex)!, light: light)
                #expect(t.fg.contrast(with: t.bg1) >= 4.5 && t.fg.contrast(with: t.bg2) >= 4.5, "\(hex) \(light)")
                #expect(t.accent.contrast(with: t.bg2) >= (light ? 3 : 4.5), "\(hex) \(light)")
                #expect(AppConfig.standard.theme(ThemeValue(t)).accent.hex == t.accent.hex)
            }
        }
    }
}
