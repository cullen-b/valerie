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
        public var sidebar: Bool
        /// Where the system docks its own bars right now.
        public var barEdge: Edge
        /// The fold, while the device is half open.
        public var fold: CGRect?
        /// Parts of the screen that the hardware covers.
        public var covered: [CGRect]

        public init(size: CGSize, safe: Insets = Insets(), regular: Bool = false, sidebar: Bool = false, barEdge: Edge = .bottom, fold: CGRect? = nil, covered: [CGRect] = []) {
            (self.size, self.safe, self.regular, self.sidebar, self.barEdge, self.fold, self.covered) = (size, safe, regular, sidebar, barEdge, fold, covered)
        }
    }

    public static let barThickness: CGFloat = 52
    public static let gap: CGFloat = 8

    public private(set) var page: CGRect
    public private(set) var sidebar: CGRect?
    public private(set) var bar: CGRect?
    public private(set) var barEdge = Edge.bottom
    /// Whether the page is a card with four round corners, or only its top ones show.
    public private(set) var card: Bool
    /// How much of the page's bottom the floating bar covers.
    public private(set) var covered: CGFloat = 0

    public init(_ w: Window) {
        let gap = Self.gap, thick = Self.barThickness
        let left = w.safe.leading, right = w.size.width - w.safe.trailing
        let top = max(w.safe.top, w.regular ? gap : 0)

        if w.regular, let fold = w.fold {
            card = true
            if fold.height >= fold.width {
                let y = top, h = w.size.height - top - gap
                sidebar = CGRect(x: left, y: y, width: max(0, fold.minX - gap - left), height: h)
                page = CGRect(x: fold.maxX + gap, y: y, width: max(0, right - gap - fold.maxX - gap), height: h)
            } else {
                page = CGRect(x: left + gap, y: top, width: right - left - 2 * gap, height: max(0, fold.minY - gap - top))
                sidebar = CGRect(x: left, y: fold.maxY + gap, width: right - left, height: max(0, w.size.height - fold.maxY - gap))
            }
            return
        }

        if w.regular, w.sidebar {
            let width = min(300, max(236, (w.size.width * 0.3).rounded()))
            card = true
            sidebar = CGRect(x: left, y: top, width: width, height: w.size.height - top)
            page = CGRect(x: left + width, y: top, width: right - left - width - gap, height: w.size.height - top - gap)
            return
        }

        if w.barEdge != .bottom {
            // The bar gets its own strip beside the page, so it never covers what you read.
            let strip = thick + 2 * gap, leading = w.barEdge == .leading
            let bottom = w.size.height - max(gap, w.safe.bottom * 0.6)
            card = true
            barEdge = w.barEdge
            page = CGRect(x: leading ? left + strip : left + gap, y: max(top, gap), width: right - left - strip - gap, height: bottom - max(top, gap))
            var b = CGRect(x: leading ? left + gap : right - strip + gap, y: max(top, gap), width: thick, height: bottom - max(top, gap))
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

        card = w.regular
        page = w.regular
            ? CGRect(x: left + gap, y: top, width: right - left - 2 * gap, height: w.size.height - top - gap)
            : CGRect(x: left, y: top, width: right - left, height: w.size.height - top)
        let width = min(right - left - 24, 460), below = max(10, w.safe.bottom - 12)
        let b = CGRect(x: left + (right - left - width) / 2, y: w.size.height - below - thick, width: width, height: thick)
        bar = b
        covered = page.maxY - b.minY + gap
    }
}
