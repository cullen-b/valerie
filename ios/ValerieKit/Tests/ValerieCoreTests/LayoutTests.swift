import CoreGraphics
import Foundation
import Testing
@testable import ValerieCore

private extension StageLayout.Window {
    func clock(_ r: CGRect) -> Self { var w = self; w.clock = r; return w }
}

struct LayoutTests {
    typealias W = StageLayout.Window

    static let phone = W(size: CGSize(width: 393, height: 852), safe: .init(top: 59, bottom: 34))
    static let pad = W(size: CGSize(width: 1210, height: 834), safe: .init(top: 24, bottom: 20), regular: true)
    /// Closed and open, as the system describes them: the clock and the camera at the side, and a strip for bars below them.
    static let duoClosed = W(size: CGSize(width: 466, height: 678), safe: .init(trailing: 84), barEdge: .trailing, covered: [CGRect(x: 400, y: 25, width: 37, height: 122)],
                             strip: CGRect(x: 398, y: 170, width: 52, height: 490))
    static let duoOpen = W(size: CGSize(width: 951, height: 669), safe: .init(bottom: 20, trailing: 84), regular: true, sidebar: 1, barEdge: .trailing, strip: CGRect(x: 883, y: 100, width: 52, height: 550))

    /// Open, with the clock in the top row: sideways, upright, upright with a live activity, and when the system doesn't say.
    static let clockWide = W(size: CGSize(width: 951, height: 669), safe: .init(top: 82, bottom: 34), regular: true, sidebar: 1).clock(CGRect(x: 807, y: 26, width: 144, height: 44))
    static let clockUpright = W(size: CGSize(width: 669, height: 951), safe: .init(top: 82, bottom: 34), regular: true, sidebar: 1).clock(CGRect(x: 525, y: 26, width: 144, height: 44))
    static let clockLive = clockUpright.clock(CGRect(x: 467, y: 26, width: 202, height: 44))
    static let clockUnknown = clockWide.clock(CGRect(x: 0, y: 0, width: 951, height: 82))

    static func with(_ w: W, _ change: (inout W) -> Void) -> W {
        var w = w
        change(&w)
        return w
    }

    /// Windows of many shapes, each with every choice there is: nothing may leave the screen, and nothing you tap may overlap.
    @Test(arguments: [
        W(size: CGSize(width: 375, height: 667), safe: .init(top: 20)), phone,
        W(size: CGSize(width: 440, height: 956), safe: .init(top: 62, bottom: 34)),
        W(size: CGSize(width: 874, height: 402), safe: .init(leading: 62, bottom: 20, trailing: 62)),
        duoClosed, duoOpen, with(duoOpen) { $0.sidebar = 0 }, with(duoOpen) { $0.strip = nil }, with(duoClosed) { $0.strip = nil },
        W(size: CGSize(width: 951, height: 669), safe: .init(top: 24, bottom: 20), regular: true, barEdge: .leading),
        W(size: CGSize(width: 951, height: 669), safe: .init(top: 24, bottom: 20), regular: true, barEdge: .trailing),
        W(size: CGSize(width: 1032, height: 1376), safe: .init(top: 24, bottom: 20), regular: true),
        W(size: CGSize(width: 669, height: 951), safe: .init(top: 24, bottom: 20), regular: true, sidebar: 1),
        W(size: CGSize(width: 951, height: 669), safe: .init(top: 24, bottom: 20), regular: true, sidebar: 1, fold: CGRect(x: 470, y: 0, width: 11, height: 669)),
        W(size: CGSize(width: 669, height: 951), safe: .init(top: 24, bottom: 20), regular: true, fold: CGRect(x: 0, y: 470, width: 669, height: 11)),
        clockWide, clockUpright, clockLive, clockUnknown, with(clockWide) { $0.sidebar = 0 }, with(clockUpright) { $0.sidebar = 0 },
        clockWide.clock(CGRect(x: 0, y: 26, width: 144, height: 44)),
        pad, with(pad) { $0.sidebar = 1 }, W(size: CGSize(width: 320, height: 500), regular: false),
    ])
    func everythingFits(_ shape: W) {
        for own in [true, false] { for (full, side, beside) in [(true, StageLayout.Edge.trailing, false), (true, .leading, false), (false, .trailing, true), (false, .leading, false), (true, .trailing, true)] {
            let w = Self.with(shape) { ($0.edgeToEdge, $0.sidebarEdge, $0.beside, $0.hasSidebar) = (full, side, beside, own) }
            let l = StageLayout(w), screen = CGRect(origin: .zero, size: w.size)
            let clear = CGRect(x: l.page.minX + l.inset.leading, y: l.page.minY + l.inset.top, width: l.page.width - l.inset.leading - l.inset.trailing, height: l.page.height - l.inset.top - l.inset.bottom)
            #expect(screen.contains(l.page) && clear.width > 200 && clear.height > 200)
            #expect((clear.minY >= w.safe.top || w.clock.map { !$0.intersects(l.page) } == true) && clear.minX >= w.safe.leading && clear.maxX <= w.size.width - w.safe.trailing, "what you read stays clear of the clock and the camera")
            if let s = l.sidebar {
                #expect(s.width >= (l.rows == .init(leading: 12, trailing: 12) ? 236 : 218) && !s.intersects(l.page))
                #expect(l.sidebarShows ? screen.contains(s) : s.maxX <= 0 || s.minX >= w.size.width, "hidden means all the way out")
                if l.sidebarShows, w.fold == nil { #expect((s.midX > l.page.midX) == (side == .trailing)) }
            }
            if let t = l.toggle {
                #expect(screen.contains(t) && l.bar.map { !$0.intersects(t) } ?? true)
                #expect(!t.intersects(l.page) || l.covered >= l.page.maxY - t.minY)
            }
            #expect(l.bar != nil || l.sidebarShows, "there is always a way to your tabs")
            if let b = l.bar {
                #expect(screen.contains(b) && !w.covered.contains { $0.intersects(b) })
                if l.barEdge == .bottom { #expect(l.covered >= l.page.maxY - b.minY) } else { #expect(!b.intersects(clear) && l.covered == 0 && l.toggle == nil) }
                if let s = l.sidebar { #expect(!b.intersects(s)) }
            }
            #expect(own || l.sidebar == nil && l.toggle == nil && l.handle == nil && l.bar != nil)
            if let f = w.fold { #expect(own ? !f.intersects(l.page) && !f.intersects(l.sidebar!) : f.height < f.width || !f.intersects(l.bar!)) }
        } }
    }

    /// The owner's words: pages go all the way to the edge, above all when the sidebar is away.
    @Test func pagesReachTheEdges() {
        for w in [Self.phone, Self.duoClosed, Self.pad, Self.with(Self.duoOpen) { $0.sidebar = 0 }] {
            #expect(StageLayout(w).page == CGRect(origin: .zero, size: w.size))
            #expect(StageLayout(Self.with(w) { $0.edgeToEdge = false }).page != CGRect(origin: .zero, size: w.size), "the cards are one setting away")
        }
        let open = StageLayout(Self.duoOpen)
        #expect(open.page.minX == 0 && open.page.minY == 0 && open.page.height == 669 && open.page.maxX == open.shade!.minX && open.shade!.maxX == 951)
    }

    /// Without a sidebar every device has the same: a bar at the bottom, and a sheet over it that stays clear of the clock and the camera.
    /// What the system puts next to the clock, such as a live activity, moves nothing.
    @Test func oneLayoutEverywhere() {
        func plain(_ w: W) -> StageLayout { StageLayout(Self.with(w) { ($0.hasSidebar, $0.barEdge, $0.sidebar) = (false, .bottom, 1) }) }
        for w in [Self.phone, Self.duoClosed, Self.duoOpen, Self.clockWide, Self.clockUpright, Self.clockLive, Self.clockUnknown, Self.pad] {
            let l = plain(w), b = l.bar!, free = w.size.width - l.sides.leading - l.sides.trailing
            #expect(l.page == CGRect(origin: .zero, size: w.size) && !l.sidebarShows && l.toggle == nil && l.besideClock == nil)
            #expect(b.midX == l.sides.leading + free / 2 && b.maxY > w.size.height - 34 && l.sides.trailing == w.safe.trailing && l.inset.top == w.safe.top)
        }
        #expect(plain(Self.clockLive) == plain(Self.clockUpright) && plain(Self.clockUnknown) == plain(Self.clockWide))
        // Half open like a book, the controls stand on the side where the sidebar would be.
        let book = Self.with(Self.clockWide) { $0.fold = CGRect(x: 470, y: 0, width: 11, height: 669) }
        #expect(plain(book).bar!.minX > 481 && plain(book).sides.leading == 481 && plain(Self.with(book) { $0.sidebarEdge = .leading }).bar!.maxX < 470)
    }

    /// Upright, the bar stays clear of the system's swipe that leaves the app; sideways it stays low, where height is scarce.
    @Test func barClearsTheHomeSwipe() {
        func gap(_ w: W, _ yaml: String = "") -> CGFloat {
            let l = StageLayout(Self.with(w) { ($0.hasSidebar, $0.barEdge, $0.barGap) = (false, .bottom, AppConfig(yaml: yaml).mobile.barGap) })
            #expect(l.covered == l.page.maxY - l.bar!.minY + StageLayout.gap, "pages know how much of them the bar covers")
            return w.size.height - l.bar!.maxY
        }
        let sideways = W(size: CGSize(width: 874, height: 402), safe: .init(leading: 62, bottom: 20, trailing: 62))
        #expect(gap(Self.phone) == 36 && gap(Self.duoClosed) == 36 && gap(Self.clockUpright) == 36 && gap(sideways) == 10)
        #expect(gap(Self.phone, "mobile: {bar: {bottom_gap: 0}}") == 22 && gap(Self.phone, "mobile: {bar: {bottom_gap: 900}}") == 120)
    }

    /// Folded, a page has the whole screen: the clock floats on a plate over it, and the sheet ends below that, or beside it in a low window.
    @Test func foldedPagesHaveTheWholeScreen() {
        let folded = Self.with(Self.duoClosed) { ($0.barEdge, $0.hasSidebar, $0.underClock) = (.bottom, false, true) }, l = StageLayout(folded), plate = l.clockPlate!
        #expect(l.page == CGRect(origin: .zero, size: folded.size) && l.inset == .init() && l.underClock && l.sides == .init())
        #expect(plate == CGRect(x: 392, y: 17, width: 53, height: 138) && l.sheet == .init(top: 163) && l.bar!.midX == 233 && l.bar!.minY > plate.maxY)
        // Turned, the strip is at the other side.
        let turned = StageLayout(Self.with(folded) { ($0.size, $0.safe, $0.covered) = (CGSize(width: 678, height: 466), .init(leading: 84), [CGRect(x: 29, y: 25, width: 37, height: 122)]) })
        #expect(turned.sheet == .init(leading: 84) && turned.clockPlate!.minX == 21 && turned.inset == .init() && turned.bar!.midX == 339)
        // The clock moves with a Focus on, and before the system says where it is there's no plate.
        #expect(StageLayout(Self.with(folded) { $0.covered.append(CGRect(x: 396, y: 70, width: 46, height: 94)) }).clockPlate!.maxY == 172)
        #expect(StageLayout(Self.with(folded) { ($0.covered, $0.strip) = ([], nil) }).clockPlate == nil)
        #expect(StageLayout(Self.with(folded) { $0.covered = [] }).clockPlate == CGRect(x: 397.5, y: 17, width: 53, height: 138), "from where bars may start")
        for w in [Self.with(folded) { $0.underClock = false }, Self.with(folded) { $0.edgeToEdge = false }, Self.with(folded) { $0.barEdge = .trailing }] {
            let old = StageLayout(w)
            #expect(!old.underClock && old.clockPlate == nil && old.sides.trailing >= 84 && old.sheet == old.sides)
        }
        for w in [Self.phone, Self.pad] { #expect(StageLayout(Self.with(w) { $0.underClock = true }) == StageLayout(w), "other devices don’t change") }
    }

    /// Unfolded and held sideways: the controls stay in the strip, the sidebar comes in next to them, and the page has the full height.
    @Test func unfoldedSideways() throws {
        let away = StageLayout(Self.with(Self.duoOpen) { $0.sidebar = 0 }), out = StageLayout(Self.duoOpen)
        #expect(away.page == CGRect(x: 0, y: 0, width: 951, height: 669) && away.inset.top == 0 && away.covered == 0 && !away.sidebarShows)
        #expect(out.page.height == 669 && out.inset.top == 0 && out.sidebar!.maxX == out.bar!.minX && out.bar == away.bar)
        #expect(out.page.width == out.bar!.minX - 218 && out.sidebar!.width - out.rows.leading - out.rows.trailing == 204, "on a Duo, 26 points less than before")
        let m = MobileConfig(), sideways = AppConfig(yaml: "mobile: {strip_space_swipe: sideways, unfolded_sideways: as_upright, folded_full_screen: false, clock_hides_for_buttons: false}").mobile
        let hand = AppConfig(yaml: "mobile: {left_handed: true, unfolded_desktop_sites: false, reader_book: false}").mobile
        #expect(!m.leftHanded && m.unfoldedDesktop && m.readerBook && hand.leftHanded && !hand.unfoldedDesktop && !hand.readerBook)
        // The switches for them on the phone, and a tab you switched back, are still there after a restart.
        var d = DeviceSettings(), tab = Tab(id: 1, url: "https://a.example")
        (d.leftHanded, d.readerBook, tab.mobileSite) = (true, false, true)
        #expect(try JSONDecoder().decode(DeviceSettings.self, from: JSONEncoder().encode(d)) == d && JSONDecoder().decode(Tab.self, from: JSONEncoder().encode(tab)) == tab)
        #expect(m.unfoldedAtTheSide && m.foldedFullScreen && m.clockHidesForButtons && !m.iconsSwipeSideways(besideSidebar: true) && m.iconsSwipeSideways(besideSidebar: false))
        #expect(!sideways.unfoldedAtTheSide && !sideways.foldedFullScreen && !sideways.clockHidesForButtons && sideways.iconsSwipeSideways(besideSidebar: true))
    }

    /// Open and upright: the page has the clock's row too, and the clock stands on a plate of its own.
    @Test func unfoldedPagesHaveTheWholeScreen() {
        func over(_ w: W) -> StageLayout { StageLayout(Self.with(w) { ($0.hasSidebar, $0.underTopClock) = (false, true) }) }
        for w in [Self.clockUpright, Self.clockLive, Self.clockWide, Self.clockUnknown] {
            let l = over(w), plate = l.clockPlate!
            #expect(l.page == CGRect(origin: .zero, size: w.size) && l.inset.top == 0 && l.clockRoom == 82 && l.underTopClock && plate.minY == 22 && plate.maxY == 74)
            #expect(CGRect(origin: .zero, size: w.size).contains(plate) && !plate.intersects(l.bar!))
        }
        #expect(over(Self.clockUpright).clockPlate == CGRect(x: 539, y: 22, width: 111, height: 52))
        #expect(over(Self.with(Self.clockUpright) { $0.clock = nil }).clockPlate == nil, "a hidden clock has no place, and the page stays")
        // With a sidebar: under the clock while it's away or moving, and as before once the clock is over it.
        for f in [0, 0.5] { #expect(StageLayout(Self.with(Self.clockUpright) { ($0.sidebar, $0.sliding, $0.underTopClock) = (f, f > 0, true) }).inset.top == 0) }
        #expect(StageLayout(Self.with(Self.clockUpright) { $0.underTopClock = true }) == StageLayout(Self.clockUpright))
        #expect(AppConfig(yaml: "mobile: {unfolded_full_screen: false, unfolded_blank_swipe: space}").mobile.unfoldedFullScreen == false)
        #expect(MobileConfig().unfoldedFullScreen)
        #expect(MobileConfig().clockGlass == .page)
        #expect(AppConfig(yaml: "mobile: {clock_glass: theme}").mobile.clockGlass == .theme)
        #expect(AppConfig(yaml: "mobile: {clock_glass: nonsense}").mobile.clockGlass == .page)
    }

    /// On blank space in that sidebar: to the other spaces, and off the first one the sidebar goes. It never slides against the finger.
    @Test func blankSpaceChangesSpaceFirst() {
        func moves(_ how: String, _ edge: StageLayout.Edge = .trailing, count: Int = 3) -> [String] {
            let m = AppConfig(yaml: "mobile: {\(how)}").mobile
            return (0..<count).flatMap { i in [false, true].filter { m.blankMovesSidebar(next: $0, edge: edge, here: i, count: count) }.map { "\(i)\($0 ? ">" : "<")" } }
        }
        #expect(moves("") == ["0<"] && moves("", .leading) == ["2>"] && moves("", count: 1) == ["0<"])
        #expect(moves("end_swipe_closes: false") == [] && moves("unfolded_blank_swipe: space") == [])
        #expect(moves("unfolded_blank_swipe: sidebar").count == 6)
    }

    /// Next to the controls a clear pull or a short flick is enough, as for changing space.
    @Test func theSidebarTakesAShortSwipe() {
        func out(_ from: CGFloat, _ by: CGFloat, _ speed: CGFloat = 0, edge: Bool = false) -> Bool { StageLayout.sidebarOpens(from: from, by: by, speed: speed, width: 218, room: edge ? 100 : 220) }
        #expect(!out(0, 90) && out(0, 94) && out(1, -90) && !out(1, -94), "a slow pull")
        #expect(out(0, 32, 500) && !out(0, 25, 500) && !out(1, -32, -500), "a flick")
        #expect(!out(1, -45, 0, edge: true) && out(1, -40, 0, edge: true) && !out(1, -16, -300, edge: true), "there are only some 50 points to the edge of the screen")
        #expect(!out(0, 150, -500) && out(1, -150, 500), "thrown back")
        #expect(out(0.6, 0) && !out(0.6, -30) && out(0.4, 30) && !out(0.4, 0), "caught halfway")
    }

    @Test func theControlsStandInTheStrip() {
        for w in [Self.duoClosed, Self.duoOpen, Self.with(Self.duoOpen) { $0.sidebar = 0 }] {
            let l = StageLayout(w), b = l.bar!
            #expect(b == w.strip, "the same place, with the sidebar shown or hidden")
            #expect(b.minX - l.reach.leading == (l.sidebarShows ? b.minX : w.size.width - 84) && b.maxX + l.reach.trailing == w.size.width, "swipes count from the page to the very edge")
            #expect(StageLayout(Self.with(w) { $0.beside = true }).bar!.maxX <= w.size.width - 84)
        }
        let b = StageLayout(Self.phone).bar!
        #expect(b.midX == 393 / 2 && b.maxY < 852 - 18)
    }

    /// An open iPhone Duo: the buttons stand next to the clock where there's room and never under it.
    @Test func theClockSharesTheSidebarsTopRow() {
        let wide = StageLayout(Self.clockWide), upright = StageLayout(Self.clockUpright), live = StageLayout(Self.clockLive), unknown = StageLayout(Self.clockUnknown)
        #expect(wide.besideClock == 3 && upright.besideClock == 2 && live.besideClock == 0 && unknown.besideClock == 0)
        #expect(wide.clockButton == 39 && upright.clockButton == 44 && unknown.clockButton == 44, "a little narrower when that gets reload into the row")
        for (w, l) in [(Self.clockWide, wide), (Self.clockUpright, upright), (Self.clockLive, live), (Self.clockUnknown, unknown)] {
            let s = l.sidebar!, row = CGRect(x: s.minX + StageLayout.margin, y: s.minY, width: CGFloat(l.besideClock!) * l.clockButton, height: 44)
            #expect(l.besideClock == 0 ? s.minY >= w.safe.top : !row.intersects(w.clock!) && row.midY == w.clock!.midY)
        }
        #expect(951 - wide.page.width == 266 && unknown.sidebar!.width == 266, "28% of the window, as the owner drew it")
        #expect(669 - upright.page.width == StageLayout.narrowest)
        for edge in [StageLayout.Edge.trailing, .leading] {
            let l = StageLayout(Self.with(Self.duoOpen) { $0.sidebarEdge = edge })
            #expect(l.sidebar!.width == (edge == .trailing ? StageLayout.slim : StageLayout.narrowest) && l.sidebar!.width + l.strip < 951 * 0.34, "with the strip, as little as rows can do with")
        }
        #expect(wide.page.minY == 0 && wide.inset.top == 0 && upright.inset.top == 0 && live.inset.top == 0, "the clock is over the sidebar")
        #expect(unknown.inset.top == 82, "it may be over the page")
        let hidden = StageLayout(Self.with(Self.clockWide) { $0.sidebar = 0 })
        #expect(hidden.page == CGRect(x: 0, y: 0, width: 951, height: 669) && hidden.inset.top == 82 && hidden.barEdge == .bottom && hidden.bar != nil)
        let other = StageLayout(Self.with(Self.clockWide) { $0.sidebarEdge = .leading })
        #expect(other.inset.top == 82 && other.besideClock == 3 && other.clockButton == 44 && other.clockTakes == (0, 0))
        // With the page under the clock, a sidebar at the left leaves the clock floating over the page, and its buttons stand in the clock's row.
        for w in [Self.clockUpright, Self.clockLive, Self.clockWide] {
            let l = StageLayout(Self.with(w) { ($0.sidebarEdge, $0.underTopClock) = (.leading, true) }), s = l.sidebar!, plate = l.clockPlate!
            #expect(l.underTopClock && l.page.minY == 0 && l.inset.top == 0 && l.clockRoom == 82 && l.page.minX == s.maxX && l.page.maxX == w.size.width)
            #expect(l.page.contains(plate) && !plate.intersects(s) && l.besideClock == 3 && s.minY == w.clock!.midY - StageLayout.button / 2)
        }
        #expect(!StageLayout(Self.with(Self.clockUnknown) { ($0.sidebarEdge, $0.underTopClock) = (.leading, true) }).underTopClock, "a clock across the whole row is over the sidebar too")
        // A finger that brings the sidebar from the bar keeps the bar until it lets go.
        let pulled = StageLayout(Self.with(Self.clockWide) { ($0.sidebar, $0.sliding, $0.pulledByBar) = (0.4, true, true) })
        #expect(pulled.bar == hidden.bar && pulled.sidebarShows && StageLayout(Self.with(Self.clockWide) { ($0.sidebar, $0.sliding) = (0.4, true) }).bar == nil)
    }

    @Test func theStripDropsWhatMattersLeast() {
        let all = StripPlan(height: 900, spaces: 4), closed = StripPlan(height: 490, spaces: 4), low = StripPlan(height: 260, spaces: 4)
        #expect(all.forward && all.newTab && all.allSpaces && all.reload)
        #expect(closed.height <= 490 && !closed.forward && closed.reload)
        #expect(low.height <= 260 && !low.allSpaces && !low.reload)
        #expect(StripPlan(height: 490, spaces: 12).height <= 490)
    }

    /// However many spaces there are, the strip's controls end before the clock and its marks begin, and before the screen does.
    @Test(arguments: [1, 3, 5, 9], [0, 3]) func theStripStaysClearOfTheClock(_ spaces: Int, _ most: Int) {
        // The second as on a phone with a Focus on: its mark makes the clock's place taller.
        for clock in [CGRect(x: 400, y: 25, width: 37, height: 122), CGRect(x: 396, y: 70, width: 46, height: 94)] {
            for strip in [Self.duoClosed.strip, nil] {
                let l = StageLayout(Self.with(Self.duoClosed) { ($0.covered, $0.strip) = ([clock], strip) }), bar = l.bar!
                let plan = StripPlan(height: bar.height, spaces: spaces, most: most)
                #expect(bar.minY >= clock.maxY + StageLayout.gap && bar.maxY <= 678 - StageLayout.gap)
                #expect(plan.height <= bar.height, "\(spaces) spaces take \(plan.height) of \(bar.height) points")
                #expect(plan.allSpaces && plan.icons == min(spaces, most == 0 ? plan.icons : most) && plan.icons >= min(3, spaces) && plan.reload)
            }
        }
    }

    @Test func onlySomeRowsChangeSpace() {
        func parts(_ change: (inout MobileConfig) -> Void) -> Set<MobileConfig.ListPart> {
            var m = MobileConfig()
            change(&m)
            return Set(MobileConfig.ListPart.allCases.filter(m.changesSpace))
        }
        #expect(parts { _ in } == [.blank, .folder])
        #expect(parts { $0.swipesOnFolders = false } == [.blank])
        #expect(parts { $0.spaceSwipe = .anywhere } == [.blank, .folder, .newTab])
        #expect(parts { $0.spaceSwipe = .controls } == [])
    }

    @Test func aFlickDecidesByItself() {
        #expect(!StageLayout.opens(at: 380, speed: -500, of: 422) && StageLayout.opens(at: 30, speed: 500, of: 422))
        #expect(StageLayout.opens(at: 250, speed: -100, of: 422) && !StageLayout.opens(at: 150, speed: 100, of: 422) && StageLayout.opens(at: 150, speed: 400, of: 422))
    }

    @Test func theMarkOnASpaceFitsTheRoundEnd() {
        // A circle inside the group's half circle: both have one middle, so the edge between them is as wide everywhere.
        let round = StageLayout.barThickness / 2
        #expect(StripPlan.space / 2 + StripPlan.inset == round)
        // A closed iPhone Duo has room for five spaces with back, reload, save, search and the tabs.
        let five = StripPlan(height: 480, spaces: 5)
        #expect(five.allSpaces && five.reload && five.height <= 480)
    }

    @Test(arguments: [StageLayout.Edge.trailing, .leading]) func theSidebarButtonNeverMovesAndThePageResizesOnce(_ side: StageLayout.Edge) {
        for size in [CGSize(width: 1210, height: 834), CGSize(width: 951, height: 669), CGSize(width: 669, height: 951)] {
            func at(_ f: CGFloat, sliding: Bool = false) -> StageLayout {
                StageLayout(W(size: size, safe: .init(top: 24, bottom: 20), regular: true, sidebar: f, sliding: sliding, sidebarEdge: side))
            }
            #expect(at(0).toggle == at(1).toggle && at(1).toggle == at(0.4, sliding: true).toggle)
            let widths = Set(stride(from: 0, through: 1, by: 0.1).map { at($0, sliding: true).page.width })
            #expect(widths == [at(0).page.width], "the page keeps its full width under your finger")
            let inner = { (l: StageLayout) in side == .trailing ? size.width - l.sidebar!.minX : l.sidebar!.maxX }
            // Moved by `travel`, it's off the screen, and the page is back where it stands without it.
            let out = at(1, sliding: true)
            #expect(side == .leading ? out.sidebar!.maxX <= out.travel : out.sidebar!.minX + out.travel >= size.width)
            #expect(out.page.minX - out.pageTravel == at(0).page.minX && out.page.width == at(0).page.width)
            #expect(at(1).page.width < at(0).page.width && inner(at(0.3, sliding: true)) < inner(at(0.6, sliding: true)))
            #expect(abs(at(0.5, sliding: true).handle!.midX - at(0).handle!.midX) > 40 && at(0).handle!.width >= 44)
        }
    }

    @Test func swipingARow() {
        let r = RowSwipe(width: 345, close: .full, keep: .full), far = r.far(.close)
        #expect(r.end(-20, speed: 0) == .back && r.end(-60, speed: 0) == .shows(.close) && r.end(60, speed: 0) == .shows(.keep))
        #expect(r.end(-far - 1, speed: 0) == .does(.close) && r.end(far + 1, speed: 0) == .does(.keep))
        #expect(r.armed(-far) == .close && r.armed(-far + 1) == nil && r.offset(-200) == -200)
        #expect(r.end(-40, speed: -1500) == .does(.close) && r.end(40, speed: 1500) == .does(.keep), "a flick does it too")
        #expect(r.end(-40, speed: -500) == .shows(.close) && r.end(-8, speed: -1500) != .does(.close))
        #expect(r.end(-60, speed: 900) == .back && r.end(far + 10, speed: -900) == .back, "thrown back")
        let only = RowSwipe(width: 345, close: .button, keep: .none)
        #expect(only.end(-300, speed: -2000) == .shows(.close) && only.armed(-300) == nil && only.offset(-300) > -130)
        #expect(only.end(300, speed: 900) == .back && only.offset(300) == 18, "nothing there, so it holds back")
        #expect(RowSwipe(width: 239, close: .full, keep: .none).far(.close) == 120)
        #expect(RowSwipe(width: 536, close: .full, keep: .none).far(.close) == 160, "a wide list asks for no longer a swipe than a phone’s")
    }

    /// Wherever the finger lands on the row, it gets to the point before the screen ends, and a short move isn't enough.
    @Test(arguments: [320.0, 375, 390, 430, 466]) func swipesReachFromAnywhere(_ screen: Double) {
        for x in stride(from: 14.0, through: screen - 14, by: 4) {
            let r = RowSwipe(width: screen - 24, close: .full, keep: .full, closeRoom: x - 6, keepRoom: screen - x - 6)
            #expect(r.far(.close) < x && r.far(.keep) < screen - x, "out of reach from \(x)")
            #expect(r.far(.close) <= max(120, (screen - 24) * 0.42))
            if x > 60 { #expect(r.far(.close) >= 48 && r.end(-40, speed: 0) == .shows(.close)) }
        }
        // With its button showing, a row takes a further swipe, and goes back to its place but not past it.
        let aside = RowSwipe(width: 366, close: .full, keep: .full, closeRoom: 200, keepRoom: 150, start: -76)
        #expect(aside.armed(aside.distance(0)) == nil && aside.armed(aside.distance(-60)) == .close && aside.distance(200) == 0)
        #expect(aside.end(aside.distance(200), speed: 2000) == .back)
    }

    @Test func movingWithoutDragging() {
        var s = samplePhone()
        let a = s.open("https://a.com", in: 0), b = s.open("https://b.com", in: 0, onTop: false)
        let before = s.spaces[0].today
        #expect(before.first == a && before.last == b)
        let stuck = s.nudge(a, by: -1), moved = s.nudge(a, by: 1)
        #expect(!stuck && moved && s.spaces[0].today.firstIndex(of: a) == 1)
        let folder = s.newFolder("F", in: 0)
        s.move(a, to: .kept, in: 0, folder: folder)
        s.move(b, to: .kept, in: 0, folder: folder)
        let inside = s.nudge(b, by: -1)
        #expect(inside && BrowserState.ids(in: s.spaces[0].kept) == [b, a])
    }

    @Test func droppingATabBesideThePage() {
        var s = samplePhone()
        let a = s.open("https://a.com", in: 0), b = s.open("https://b.com", in: 0), c = s.open("https://c.com", in: 1)
        s.activate(a)
        s.place(a, leading: true)
        #expect(s.split(containing: a) == nil, "a page can't sit beside itself")
        s.place(b, leading: false)
        #expect(s.split(containing: a) == [a, b] && s.spaces[0].active == b)
        s.place(b, leading: true)
        #expect(s.split(containing: a) == [b, a], "dropping it on the other side swaps them")
        s.place(c, leading: false)
        #expect(s.split(containing: b) == [b, c] && s.split(containing: a) == nil && s.place(of: c)?.space == 0)
        s.move(c, to: .today, in: 1)
        #expect(s.split(containing: b) == nil, "moving one away ends the pair")
        for section in [TabPlace.pinned, .kept] {
            let saved = s.open("https://saved.com", title: "Saved", in: 1)
            s.move(saved, to: section, in: 1)
            s.activate(b)
            s.place(saved, leading: false)
            let copy = s.split(containing: b)![1]
            #expect(s.place(of: saved)! == (1, section) && copy != saved && s.place(of: copy)! == (0, .today) && s.tabs[copy]?.url == "https://saved.com", "a saved tab stays saved")
        }
    }

    @Test func yourOwnOrderOfSpaces() {
        var s = samplePhone()
        s.activeSpace = 3
        s.moveSpace(from: 3, to: 0)
        #expect(s.spaces.map(\.name) == ["Mobile", "Personal", "School", "Work"] && s.activeSpace == 0)
        s.reconcile(with: AppConfig(yaml: "spaces: [{name: Work}, {name: Garden}, {name: Personal}, {name: School}]"))
        #expect(s.spaces.map(\.name) == ["Mobile", "Personal", "School", "Work", "Garden"], "a new space goes next to its neighbour")
        s.spaces.append(Space(name: "Private", kind: .private))
        s.moveSpace(from: 5, to: 0)
        #expect(s.spaces.last?.kind == .private)
    }

    @Test func shortcutsComeFromTheSettings() {
        let c = AppConfig(yaml: #"keybindings: { "CmdOrCtrl+S": null, "CmdOrCtrl+B": toggle_sidebar, "CmdOrCtrl+K CmdOrCtrl+S": sync, "Ctrl+9": {cmd: switch_space, index: 8} }"#)
        func find(_ r: Shortcut.Command) -> [String] { c.shortcuts.filter { $0.runs == r }.map(\.id) }
        #expect(find(.sidebar) == ["truefalsefalsefalseb"] && find(.space(8)).count == 1 && find(.sync).count == 1)
        #expect(find(.newTab) == ["truefalsefalsefalset"] && find(.address) == ["truefalsefalsefalsel"] && find(.lastTab).count == 1)
        #expect(find(.nextSpace).contains("truetruefalsefalseright"))
    }

    @Test func rowsAndDrops() {
        var s = samplePhone()
        let folder = s.newFolder("Trips", in: 0)
        let a = s.open("https://a.com", in: 0), b = s.open("https://b.com", in: 0), c = s.open("https://c.com", in: 0)
        s.move(a, before: nil, in: .kept, space: 0)
        s.move(b, to: .kept, in: 0, folder: folder)
        #expect(s.savedRows(in: 0).map(\.id) == [folder, b, a] && s.savedRows(in: 0).map(\.depth) == [0, 1, 0])
        s.move(c, before: b, in: .kept, space: 0)
        #expect(s.savedRows(in: 0).map(\.id) == [folder, c, b, a], "dropped beside a tab in a folder, it joins the folder")
        s.move(a, before: folder, in: .kept, space: 0)
        s.move(c, before: folder, in: .kept, space: 0)
        #expect(s.savedRows(in: 0).map(\.id) == [a, c, folder, b])
        s.move(a, before: folder, in: .kept, space: 0)
        #expect(s.savedRows(in: 0).map(\.id) == [c, a, folder, b], "moving down within a list")
        let tile = s.tiles(in: 0)[0]
        s.move(b, before: tile, in: .pinned, space: 0)
        #expect(s.tiles(in: 0) == [b, tile])
        s.move(b, before: nil, in: .favorites, space: 0)
        #expect(s.favorites == [b] && s.folderName(folder) == "Trips")
    }
}
