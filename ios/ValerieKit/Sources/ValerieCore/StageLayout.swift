import CoreGraphics

/// Where the page, the sidebar and the bar go in a window of any shape. It only ever looks at sizes, safe areas and what
/// the system reports about itself, never at which device this is. x runs from the leading edge.
public struct StageLayout: Equatable, Sendable {
    public enum Edge: Sendable { case bottom, leading, trailing }
    public enum Corners: Sendable { case none, top, all }

    public struct Insets: Equatable, Sendable {
        public var top, leading, bottom, trailing: CGFloat
        public init(top: CGFloat = 0, leading: CGFloat = 0, bottom: CGFloat = 0, trailing: CGFloat = 0) {
            (self.top, self.leading, self.bottom, self.trailing) = (top, leading, bottom, trailing)
        }
    }

    public struct Window: Equatable, Sendable {
        public var size: CGSize
        public var safe: Insets
        public var regular: Bool
        /// The tabs have a sidebar where there's room; without one they come up from the bar on every screen.
        public var hasSidebar = true
        /// How much of the sidebar shows, from 0 (hidden) to 1.
        public var sidebar: CGFloat
        /// A finger is moving the sidebar right now: the page only takes its new width at the end.
        public var sliding = false
        /// How far the curve of the sidebar's background goes on into the page.
        public var curve: CGFloat = 0
        /// That finger is on the bar at the bottom, so the bar has to stay until it lets go.
        public var pulledByBar = false
        /// Where the system docks its own bars right now.
        public var barEdge: Edge
        /// The fold, while the device is half open.
        public var fold: CGRect?
        /// Parts of the screen that the hardware covers.
        public var covered: [CGRect]
        /// Where the system lets bars stand at a side edge: under the clock and the camera.
        public var strip: CGRect?
        /// The controls stand next to that strip, not in it.
        public var beside = false
        /// Pages reach the edges of the screen; otherwise they're cards with a margin.
        public var edgeToEdge = true
        public var sidebarEdge = Edge.trailing
        /// Where the system keeps the clock and its marks in the top row of an open iPhone Duo, across the whole row when it
        /// doesn't say. Nil: they're somewhere else, or it's another device.
        public var clock: CGRect?
        /// Folded: the page goes on under the clock and the camera at the side, which float over it.
        public var underClock = false
        /// Open, with the clock in the top row: the page goes on under it, and the clock floats.
        public var underTopClock = false
        /// The least between the bar and the bottom edge while the window is upright.
        public var barGap: CGFloat = 0

        public init(size: CGSize, safe: Insets = Insets(), regular: Bool = false, sidebar: CGFloat = 0, sliding: Bool = false, barEdge: Edge = .bottom, fold: CGRect? = nil,
                    covered: [CGRect] = [], strip: CGRect? = nil, beside: Bool = false, edgeToEdge: Bool = true, sidebarEdge: Edge = .trailing) {
            (self.size, self.safe, self.regular, self.sidebar, self.sliding, self.barEdge, self.fold, self.covered) = (size, safe, regular, sidebar, sliding, barEdge, fold, covered)
            (self.strip, self.beside, self.edgeToEdge, self.sidebarEdge) = (strip, beside, edgeToEdge, sidebarEdge)
        }
    }

    public static let barThickness: CGFloat = 52
    public static let gap: CGFloat = 8

    public private(set) var page: CGRect
    public private(set) var corners: Corners
    /// What the clock, the camera and the controls at the side take from the page's edges. Web pages get the same from the system.
    public private(set) var inset: Insets
    /// In a regular window the sidebar always has a place; hidden, that place is past its edge of the screen.
    public private(set) var sidebar: CGRect?
    public private(set) var sidebarShows = false
    public private(set) var sidebarEdge: Edge
    /// How far the sidebar goes between its place and past the edge of the screen, and a page that makes room at its leading side.
    public private(set) var travel: CGFloat = 0, pageTravel: CGFloat = 0
    /// The sidebar's background, which runs on to the edge of the screen under the controls there.
    public private(set) var shade: CGRect?
    /// The button that hides and shows the sidebar: the same spot in the lower corner either way. Nil when it's in the strip.
    public private(set) var toggle: CGRect?
    /// The grip on the sidebar's edge, to push it away or pull it back.
    public private(set) var handle: CGRect?
    public private(set) var bar: CGRect?
    public private(set) var barEdge: Edge
    /// How much of the side of the window the controls and the clock there take.
    public private(set) var strip: CGFloat = 0
    /// What the sheet and the messages at the bottom leave free at the sides: the clock, the camera, controls that stand there, and
    /// the far half of a device that's half open like a book.
    public private(set) var sides = Insets()
    /// The same for the sheet: with the clock over the page, it ends below the clock, or beside it in a low window.
    public private(set) var sheet = Insets()
    /// The page has the whole screen, and the clock and the camera float over this part of it, on glass that the system draws.
    public private(set) var underClock = false
    public private(set) var clockPlate: CGRect?
    /// The same with the clock in the top row of an open iPhone Duo. There Valerie draws the glass.
    public private(set) var underTopClock = false
    /// What Valerie's own pages leave free at their top for that clock.
    public private(set) var clockRoom: CGFloat = 0
    /// What the tab list in the sidebar leaves free at its sides.
    public private(set) var rows = Insets(leading: 12, trailing: 12)
    /// How far past the controls at the side a swipe still counts: to the page on one side, to the edge of the screen on the other.
    public private(set) var reach = Insets()
    /// How many of back, forward and reload stand in the clock's row: all three, the first two, or none. Nil: they share no row with it.
    public private(set) var besideClock: Int?
    /// How wide each of them is.
    public private(set) var clockButton: CGFloat = button
    /// What the clock takes from the two ends of that row.
    public private(set) var clockTakes: (leading: CGFloat, trailing: CGFloat) = (0, 0)
    /// How much of the page's bottom the floating bar covers.
    public private(set) var covered: CGFloat = 0

    public static func sidebarWidth(_ window: CGFloat) -> CGFloat { min(300, max(236, (window * 0.3).rounded())) }
    public static let button: CGFloat = 44, margin: CGFloat = 4
    /// The least that a button next to the clock may have: they touch each other, so a finger still finds the right one.
    public static let narrowButton: CGFloat = 36

    /// Where a finger that lets go of the list at the side or the sidebar sends it: a flick decides by itself, anything slower by where it's heading.
    public static func opens(at: CGFloat, speed: CGFloat, of extent: CGFloat) -> Bool {
        abs(speed) > 450 ? speed > 0 : at + speed * 0.18 > extent * 0.5
    }
    /// Whether the sidebar is out after a finger that found it at `from` moved it `by` points inwards and let go at `speed`. The same moves do it
    /// as for changing space, measured against `room`: a clear pull or a short flick. Caught halfway, it goes where it's heading.
    public static func sidebarOpens(from: CGFloat, by: CGFloat, speed: CGFloat, width: CGFloat, room: CGFloat) -> Bool {
        guard from == 0 || from == 1 else { return opens(at: from * width + by, speed: speed, of: width) }
        let shown = from == 1, moved = shown ? -by : by, speed = shown ? -speed : speed
        let goes = speed > -450 && (moved > 0.42 * room || moved > 0.14 * room && (speed > 450 || moved + speed * 0.2 > 0.6 * room))
        return shown != goes
    }
    /// A finger's room for that. Towards the edge of the screen there's hardly any beside the controls there.
    public static let swipeRoom: CGFloat = 220, edgeRoom: CGFloat = 100
    /// The width of a sidebar right next to the controls, and what its rows leave free: towards the page, and towards the controls.
    public static let slim: CGFloat = 218, slimRows: (page: CGFloat, controls: CGFloat) = (8, 6)
    /// What an open iPhone Duo gives to everything beside the page, as long as the sidebar's rows stay readable.
    public static let beside: CGFloat = 0.28, narrowest: CGFloat = 236

    public static func == (a: Self, b: Self) -> Bool {
        a.page == b.page && a.corners == b.corners && a.inset == b.inset && a.sidebar == b.sidebar && a.sidebarShows == b.sidebarShows && a.sidebarEdge == b.sidebarEdge
            && a.shade == b.shade && a.toggle == b.toggle && a.handle == b.handle && a.bar == b.bar && a.barEdge == b.barEdge && a.strip == b.strip && a.sides == b.sides && a.covered == b.covered
            && a.besideClock == b.besideClock && a.clockTakes == b.clockTakes && a.sheet == b.sheet && a.underClock == b.underClock && a.clockPlate == b.clockPlate
            && a.underTopClock == b.underTopClock && a.clockRoom == b.clockRoom && a.rows == b.rows && a.reach == b.reach
            && a.travel == b.travel && a.pageTravel == b.pageTravel
    }

    public init(_ w: Window) {
        let gap = Self.gap, thick = Self.barThickness, full = w.edgeToEdge, size = w.size
        let top = max(w.safe.top, w.regular ? gap : 0)
        let below = max(10, w.safe.bottom - 12, size.height > size.width ? w.barGap : 0), barY = size.height - below - thick
        var left = w.safe.leading, right = size.width - w.safe.trailing
        var lo = full ? 0 : left, hi = full ? size.width : right
        barEdge = w.barEdge
        sidebarEdge = w.sidebarEdge == .leading ? .leading : .trailing

        if w.barEdge != .bottom {
            let leading = w.barEdge == .leading, room = leading ? w.safe.leading : w.safe.trailing
            let y = max(top, gap), bottom = size.height - max(gap, w.safe.bottom * 0.6)
            var b: CGRect
            if w.beside || room < thick {
                // The controls get a strip of their own beside the page, so they never cover what you read.
                let own = thick + 2 * gap
                b = CGRect(x: leading ? left + gap : right - own + gap, y: y, width: thick, height: bottom - y)
                if leading { left += own; lo = left } else { right -= own; hi = right }
                strip = room + own
            } else {
                b = w.strip ?? CGRect(x: leading ? (left - thick) / 2 : (right + size.width - thick) / 2, y: y, width: thick, height: bottom - y)
                strip = room
            }
            for c in w.covered where c.insetBy(dx: -gap, dy: -gap).intersects(b) {
                if c.midY < b.midY {
                    let y = min(b.maxY, c.maxY + gap)
                    b = CGRect(x: b.minX, y: y, width: b.width, height: b.maxY - y)
                } else {
                    b.size.height = max(0, c.minY - gap - b.minY)
                }
            }
            bar = b
            reach = Insets(leading: leading ? b.minX : max(0, b.minX - (size.width - strip)), trailing: leading ? max(0, strip - b.maxX) : size.width - b.maxX)
        }

        sheet = Insets(leading: left, trailing: size.width - right)
        if w.underClock, full, !w.regular, w.barEdge == .bottom, left > 0 || right < size.width {
            underClock = true
            var around = w.covered.filter { $0.midX < left || $0.midX > right }.reduce(CGRect.null) { $0.union($1) }
            // The system doesn't always say what it covers, but it always says that bars start below that.
            if around.isNull, let s = w.strip, s.minY > 80 { around = CGRect(x: s.midX - 18.5, y: 25, width: 37, height: s.minY - 48) }
            if !around.isNull {
                let plate = around.insetBy(dx: -gap, dy: -gap).intersection(CGRect(origin: .zero, size: size).insetBy(dx: 4, dy: 4))
                clockPlate = plate
                if size.height > size.width { sheet = Insets(top: plate.maxY + gap) }
            }
            (left, right) = (0, size.width)
        }
        sides = Insets(leading: left, trailing: size.width - right)

        corners = full ? .none : w.regular || w.barEdge != .bottom ? .all : .top
        if corners == .all { lo += gap; hi -= gap }
        let y = full ? 0 : w.barEdge == .bottom ? top : max(top, gap), end = corners == .all ? size.height - gap : size.height
        inset = Insets(top: max(0, w.safe.top - y), leading: max(0, left - lo), bottom: full ? w.safe.bottom : 0, trailing: max(0, hi - right))
        page = CGRect(x: lo, y: y, width: hi - lo, height: end - y)
        // A sidebar at rest has the clock over it. Across from it, with the clock on the page's side, the clock floats over the page.
        let across = w.clock.map { c in c.width < size.width - 1 && (sidebarEdge == .leading ? c.minX > size.width / 2 : c.maxX < size.width / 2) } ?? false
        if w.underTopClock, full, w.regular, w.barEdge == .bottom, !(w.hasSidebar && (w.fold != nil || w.sidebar >= 1 && !w.sliding && !across)) {
            underTopClock = true
            (clockRoom, inset.top) = (inset.top, 0)
            if let c = w.clock {
                // The marks stand in the middle of what the system keeps for them. Without a place of their own, all of the row is theirs.
                let known = c.width < size.width - 1, middle = known ? c.midY : c.maxY - 34
                let x = !known ? gap : c.midX > size.width / 2 ? c.minX + 14 : c.minX + 19, end = !known ? size.width - gap : c.midX > size.width / 2 ? c.maxX - 19 : c.maxX - 14
                clockPlate = CGRect(x: x, y: middle - thick / 2, width: end - x, height: thick)
            }
        }

        if w.regular, w.hasSidebar, let fold = w.fold {
            sidebarShows = true
            let margin = full ? 0 : gap
            if fold.height >= fold.width {
                if sidebarEdge == .leading {
                    sidebar = CGRect(x: left, y: top, width: max(0, fold.minX - gap - left), height: size.height - top)
                    page.origin.x = fold.maxX + margin
                    page.size.width = max(0, hi - page.minX)
                    inset.leading = 0
                } else {
                    sidebar = CGRect(x: fold.maxX + gap, y: top, width: max(0, right - fold.maxX - gap), height: size.height - top)
                    page.size.width = max(0, fold.minX - margin - lo)
                    inset.trailing = 0
                }
            } else {
                page.size.height = max(0, fold.minY - margin - y)
                inset.bottom = 0
                sidebar = CGRect(x: left, y: fold.maxY + gap, width: right - left, height: max(0, size.height - fold.maxY - gap))
            }
            return
        }

        if w.regular, w.hasSidebar {
            let duo = w.clock != nil || w.barEdge != .bottom, close = w.barEdge != .bottom && sidebarEdge == w.barEdge
            // Next to the controls the sidebar comes right up to them, and not only to their strip.
            if close, let b = bar { if sidebarEdge == .leading { left = b.maxX } else { right = b.minX } }
            let width = close ? max(Self.slim, (size.width * Self.beside).rounded() - (sidebarEdge == .leading ? left : size.width - right))
                : duo ? max(Self.narrowest, (size.width * Self.beside).rounded() - strip) : Self.sidebarWidth(size.width)
            if close { rows = sidebarEdge == .leading ? Insets(leading: Self.slimRows.controls, trailing: Self.slimRows.page) : Insets(leading: Self.slimRows.page, trailing: Self.slimRows.controls) }
            let f = min(1, max(0, w.sidebar)), rests = f == 1 && !w.sliding
            sidebarShows = f > 0
            travel = width + (sidebarEdge == .leading ? left : size.width - right) + w.curve
            pageTravel = sidebarEdge == .leading ? left + width - lo : 0
            // The strip's side of the gap is the list's now.
            if close, rests { if sidebarEdge == .leading { reach.trailing = 0 } else { reach.leading = 0 } }
            var top = top, clears = false
            if let c = w.clock {
                let s = sidebarEdge == .leading ? 0...width : size.width - width...size.width
                clears = s.contains(c.minX) && s.contains(c.maxX)
                let before = c.minX - s.lowerBound, after = s.upperBound - c.maxX, free = clears ? max(before, after) - Self.margin : c.maxX < s.lowerBound || c.minX > s.upperBound ? width : 0
                besideClock = free >= 3 * Self.narrowButton ? 3 : free >= 2 * Self.button ? 2 : 0
                if besideClock == 3 { clockButton = min(Self.button, (free / 3).rounded(.down)) }
                if clears, besideClock != 0 { clockTakes = before > after ? (0, width - before) : (width - after, 0) }
                if besideClock != 0 { top = c.midY - Self.button / 2 }
            }
            if sidebarEdge == .leading {
                let s = CGRect(x: (width + left) * f - width, y: top, width: width, height: size.height - top)
                sidebar = s
                shade = CGRect(x: 0, y: 0, width: max(0, s.maxX), height: size.height)
                // The page moves along and keeps its width until the end, so it lays out once.
                let x = lo + (left + width - lo) * f
                page = CGRect(x: x, y: y, width: rests ? hi - x : hi - lo, height: end - y)
                if rests { inset.leading = 0 }
            } else {
                let x = size.width - (width + size.width - right) * f
                sidebar = CGRect(x: x, y: top, width: width, height: size.height - top)
                shade = CGRect(x: x, y: 0, width: size.width - x, height: size.height)
                // The sidebar comes in over the page, which starts at the other side and so has nowhere to move.
                if rests { page.size.width = x - lo; inset.trailing = 0 }
            }
            // The clock is over the sidebar, so the page has its own top to itself.
            if rests, clears {
                page = CGRect(x: page.minX, y: full ? 0 : gap, width: page.width, height: end - (full ? 0 : gap))
                inset.top = 0
            }
            if w.barEdge == .bottom { toggle = CGRect(x: sidebarEdge == .leading ? left + gap : right - gap - thick, y: barY, width: thick, height: thick) }
            let inner = sidebarEdge == .leading ? sidebar!.maxX : sidebar!.minX
            handle = CGRect(x: f > 0 ? inner - 22 : sidebarEdge == .leading ? left : right - 44, y: y + (end - y) * 0.6 - 48, width: 44, height: 96)
            if (f > 0 || w.sliding) && !w.pulledByBar { return }
        }
        guard w.barEdge == .bottom else { return }

        // Half open like a book, the controls stand on one half and not across the hinge.
        if w.regular, let fold = w.fold, fold.height >= fold.width {
            if sidebarEdge == .leading { right = min(right, fold.minX) } else { left = max(left, fold.maxX) }
            sides = Insets(leading: left, trailing: size.width - right)
            sheet = sides
        }
        // Centred, and clear of the sidebar button in its corner.
        let side = toggle == nil ? 20 : thick + 2 * gap
        let width = min(right - left - 2 * side, w.regular ? 420 : 380)
        let b = CGRect(x: left + (right - left - width) / 2, y: barY, width: width, height: thick)
        bar = b
        covered = page.maxY - b.minY + gap
    }
}

/// What fits in the strip at the side of an iPhone Duo. The rest is one tap further away: in the page's menu, the space's
/// menu and the tab list.
public struct StripPlan: Equatable, Sendable {
    public static let item: CGFloat = 46, gap: CGFloat = 10
    /// The mark on the space you're in fits the round end of its group: the same distance from it all around.
    public static let inset: CGFloat = 5, space: CGFloat = StageLayout.barThickness - 2 * inset
    public private(set) var forward = true, newTab = true, allSpaces = true, reload = true
    /// How many spaces' icons show at once; the rest scroll.
    public private(set) var icons: Int
    public private(set) var height: CGFloat = 0

    /// `most` is how many icons you want at once, 0 for as many as fit.
    public init(height room: CGFloat, spaces: Int, most: Int = 0, save: Bool = true) {
        icons = most > 0 ? min(most, spaces) : spaces
        func need() -> CGFloat {
            let page = 1 + (forward ? 1 : 0) + (reload ? 1 : 0) + (save ? 1 : 0), tabs = 2 + (newTab ? 1 : 0)
            return CGFloat(page + tabs) * Self.item + (allSpaces ? CGFloat(icons) * Self.space + 2 * Self.inset : Self.item) + 2 * Self.gap
        }
        height = need()
        func drop(_ parts: [WritableKeyPath<StripPlan, Bool>]) {
            for p in parts where height > room {
                self[keyPath: p] = false
                height = need()
            }
        }
        drop([\.forward, \.newTab])
        while height > room, icons > 3 {
            icons -= 1
            height = need()
        }
        drop([\.allSpaces, \.reload])
    }
}
