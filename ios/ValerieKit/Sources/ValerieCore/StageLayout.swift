import CoreGraphics

/// Where the page, the sidebar and the bar go in a window of any shape. It only ever looks at sizes, safe areas and what
/// the system reports about itself, never at which device this is. x runs from the leading edge.
public struct StageLayout: Equatable, Sendable {
    public enum Edge: Sendable { case bottom, leading, trailing }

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
        /// How much of the sidebar shows, from 0 (hidden) to 1.
        public var sidebar: CGFloat
        /// A finger is moving the sidebar right now: the page slides with it and only takes its new width at the end.
        public var sliding = false
        /// Where the system docks its own bars right now.
        public var barEdge: Edge
        /// The fold, while the device is half open.
        public var fold: CGRect?
        /// Parts of the screen that the hardware covers.
        public var covered: [CGRect]

        public init(size: CGSize, safe: Insets = Insets(), regular: Bool = false, sidebar: CGFloat = 0, sliding: Bool = false, barEdge: Edge = .bottom, fold: CGRect? = nil, covered: [CGRect] = []) {
            (self.size, self.safe, self.regular, self.sidebar, self.sliding, self.barEdge, self.fold, self.covered) = (size, safe, regular, sidebar, sliding, barEdge, fold, covered)
        }
    }

    public static let barThickness: CGFloat = 52
    public static let gap: CGFloat = 8

    public private(set) var page: CGRect
    /// In a regular window the sidebar always has a place; hidden, that place is past the leading edge.
    public private(set) var sidebar: CGRect?
    public private(set) var sidebarShows = false
    /// The button that hides and shows the sidebar: the same spot in the lower leading corner either way.
    public private(set) var toggle: CGRect?
    /// The grip on the sidebar's edge, to push it away or pull it back.
    public private(set) var handle: CGRect?
    public private(set) var bar: CGRect?
    public private(set) var barEdge = Edge.bottom
    /// Whether the page is a card with four round corners, or only its top ones show.
    public private(set) var card: Bool
    /// How much of the page's bottom the floating bar covers.
    public private(set) var covered: CGFloat = 0

    public static func sidebarWidth(_ window: CGFloat) -> CGFloat { min(300, max(236, (window * 0.3).rounded())) }

    public init(_ w: Window) {
        let gap = Self.gap, thick = Self.barThickness
        let left = w.safe.leading, right = w.size.width - w.safe.trailing
        let top = max(w.safe.top, w.regular ? gap : 0)
        let below = max(10, w.safe.bottom - 12), barY = w.size.height - below - thick

        if w.regular, let fold = w.fold {
            card = true
            sidebarShows = true
            if fold.height >= fold.width {
                let h = w.size.height - top - gap
                sidebar = CGRect(x: left, y: top, width: max(0, fold.minX - gap - left), height: h)
                page = CGRect(x: fold.maxX + gap, y: top, width: max(0, right - gap - fold.maxX - gap), height: h)
            } else {
                page = CGRect(x: left + gap, y: top, width: right - left - 2 * gap, height: max(0, fold.minY - gap - top))
                sidebar = CGRect(x: left, y: fold.maxY + gap, width: right - left, height: max(0, w.size.height - fold.maxY - gap))
            }
            return
        }

        if w.regular {
            let width = Self.sidebarWidth(w.size.width), f = min(1, max(0, w.sidebar))
            let resting = f == 1 && !w.sliding
            card = true
            sidebarShows = f > 0
            sidebar = CGRect(x: left - (width + left) * (1 - f), y: top, width: width, height: w.size.height - top)
            let x = left + gap + (width - gap) * f
            page = CGRect(x: x, y: top, width: resting ? right - x - gap : right - left - 2 * gap, height: w.size.height - top - gap)
            toggle = CGRect(x: left + gap, y: barY, width: thick, height: thick)
            handle = CGRect(x: f > 0 ? x - gap / 2 - 22 : left, y: page.minY + page.height * 0.6 - 48, width: 44, height: 96)
            if f > 0 || w.sliding { return }
        } else {
            card = false
            page = CGRect(x: left, y: top, width: right - left, height: w.size.height - top)
        }

        if w.barEdge != .bottom {
            // The bar gets its own strip beside the page, so it never covers what you read.
            let strip = thick + 2 * gap, leading = w.barEdge == .leading
            let y = max(top, gap), bottom = w.size.height - max(gap, w.safe.bottom * 0.6)
            card = true
            barEdge = w.barEdge
            page = CGRect(x: leading ? left + strip : left + gap, y: y, width: right - left - strip - gap, height: bottom - y)
            var b = CGRect(x: leading ? left + gap : right - strip + gap, y: y, width: thick, height: bottom - y)
            if let t = toggle {
                if leading { b.size.height = t.minY - gap - y } else { covered = page.maxY - t.minY + gap }
                handle?.origin.x = leading ? page.minX - gap / 2 - 22 : left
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
            return
        }

        // Centred, and clear of the sidebar button in its corner.
        let side = toggle == nil ? 12 : thick + 2 * gap
        let width = min(right - left - 2 * side, 460)
        let b = CGRect(x: left + (right - left - width) / 2, y: barY, width: width, height: thick)
        bar = b
        covered = page.maxY - b.minY + gap
    }
}
