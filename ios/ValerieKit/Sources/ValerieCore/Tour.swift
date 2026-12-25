import CoreGraphics
import Foundation

/// The tour after the first setup. Everything it says, and in which order, is in `steps(in:)`; the interface only points
/// at the spot that each step names.
public struct TourStep: Identifiable, Sendable, Equatable {
    public enum ID: String, Sendable, CaseIterable { case search, spaces, save, tabs, devices, split, sidebar, customize }
    /// Parts of the interface that a step can point at.
    public enum Spot: Sendable, Hashable { case bar, search, save, spaces, list, page, sidebarButton }
    /// The move that a step shows with a moving dot, as your finger would make it.
    public enum Move: Sendable { case tap, sideways, along, up, left, right }

    public var id: ID
    public var title: String
    public var text: String
    public var spot: Spot
    public var move: Move?
    /// The picture on the button it's about, for a button that isn't always there.
    public var symbol: String?
}

/// What the tour has to know about where it runs.
public struct TourPlace: Sendable, Equatable {
    public enum Controls: Sendable { case bottom, left, right, inSidebar }
    /// Where the controls are.
    public var controls: Controls
    /// Whether there's room for the sidebar beside the page.
    public var sidebar: Bool
    /// Another device whose tabs are here; nil without sync.
    public var device: String?
    public var saveButton: Bool
    public var spaces: Int
    /// What the phone's own space is called; nil when it's off.
    public var mobile: String?
    /// Whether swiping a tab closes or keeps it.
    public var swipes: Bool
    /// Whether two quick taps on a page open the search field.
    public var doubleTap = true
    /// In the controls at the side, whether the spaces' icons are swiped sideways.
    public var iconsSideways = true
    /// Whether a swipe from the controls at the side brings the sidebar.
    public var sidebarSwipes = false
    /// Whether you can ask a computer's AI to change the app, and whether there's sync to do it with.
    public var customizes = false
    public var synced = false
    /// Right after the first setup: only what you do yourself.
    public var short = false

    public init(controls: Controls = .bottom, sidebar: Bool = false, device: String? = nil, saveButton: Bool = true, spaces: Int = 2, mobile: String? = "Mobile", swipes: Bool = true) {
        (self.controls, self.sidebar, self.device, self.saveButton, self.spaces, self.mobile, self.swipes) = (controls, sidebar, device, saveButton, spaces, mobile, swipes)
    }
}

extension TourStep {
    /// Searching, swiping and saving first: that's what a phone is for.
    public static func steps(in p: TourPlace) -> [TourStep] {
        let bottom = p.controls == .bottom, row = p.controls == .inSidebar, icons = !bottom && !row && p.iconsSideways
        func both(_ a: String, _ b: String) -> String { String(localized: "\(a) \(b)", comment: "Two sentences, one after the other") }
        let search = String(localized: "Tap to search or type an address. It finds your tabs and the pages you’ve been to as well.")
        var out = [TourStep(id: .search, title: String(localized: "Search from here"),
                            text: p.doubleTap ? both(search, String(localized: "Two quick taps on a page, not on a link or button, do it too.")) : search, spot: .search, move: .tap)]
        if p.spaces > 1 {
            let how = row ? String(localized: "Swipe this row left or right to go to the next one.")
                : bottom ? String(localized: "Swipe the bar left or right to go to the next one.")
                : icons ? String(localized: "Swipe these icons left or right to go to the next one.")
                : String(localized: "Swipe along these controls, up or down, to go to the next one.")
            out.append(TourStep(id: .spaces, title: String(localized: "Swipe to change space"), text: both(String(localized: "Each space has its own tabs and colors."), how),
                                spot: row || icons ? .spaces : .bar, move: row || bottom || icons ? .sideways : .along))
        }
        if p.saveButton {
            let text = p.mobile.map { String(localized: "With a page open, tap the bookmark: the page becomes a tile in \($0). In other spaces, the pin there keeps it in your tabs.") }
                ?? String(localized: "With a page open, tap the pin to keep it in your tabs.")
            out.append(TourStep(id: .save, title: String(localized: "Save a page in one tap"), text: text, spot: .save, symbol: p.mobile == nil ? "pin" : "bookmark"))
        }
        let tidy = p.swipes ? String(localized: "Swipe a tab left to close it or right to keep it, or hold it to drag it.")
            : String(localized: "Hold a tab to drag it: up to keep it, onto the tiles to pin it.")
        if p.sidebar {
            out.append(TourStep(id: .tabs, title: String(localized: "Your tabs"), text: tidy, spot: .list))
        } else {
            let how = bottom ? String(localized: "Swipe the bar up.")
                : icons ? String(localized: "Swipe from the search button toward the page.") : String(localized: "Swipe from these controls toward the page.")
            out.append(TourStep(id: .tabs, title: String(localized: "See all your tabs"), text: both(how, tidy),
                                spot: icons ? .search : .bar, move: bottom ? .up : p.controls == .right ? .left : .right))
        }
        if let d = p.device {
            let text = p.mobile.map { String(localized: "Pages you have open there show up in \($0) and when you search, so you can carry on here.") }
                ?? String(localized: "Pages you have open there show up when you search, so you can carry on here.")
            out.append(TourStep(id: .devices, title: String(localized: "Open on \(d)"), text: text, spot: .page))
        }
        if p.sidebar {
            out.append(TourStep(id: .split, title: String(localized: "Two pages at once"), text: String(localized: "Drag a tab onto one side of the page to see both side by side."), spot: .page))
            out.append(TourStep(id: .sidebar, title: String(localized: "More room for the page"),
                                text: p.sidebarSwipes ? String(localized: "Swipe from the page toward these controls to put the sidebar away, and back to bring it. This button does it too.")
                                    : String(localized: "This button hides the sidebar and brings it back."),
                                spot: .sidebarButton, move: .tap))
        }
        if p.customizes {
            let how = p.synced ? String(localized: "Type ! and your wish here, and the AI in Valerie on your computer changes this app. Not a fan? Tap Undo.")
                : String(localized: "Sync with Valerie on your computer, type ! and your wish here, and the AI there changes this app.")
            out.append(TourStep(id: .customize, title: String(localized: "Make a wish"), text: both(String(localized: "A Translate button? YouTube without Shorts?"), how), spot: .search, move: .tap, symbol: "wand.and.stars"))
        }
        guard p.short else { return out }
        // Without a computer to sync with, there's nobody yet who could grant a wish.
        return out.filter { $0.id == .spaces || $0.id == .tabs || $0.id == .customize && p.synced }
    }

    /// Where the card goes: beside the spot and never over it when there's room, toward the middle of the screen.
    public static func card(_ size: CGSize, beside spot: CGRect?, in area: CGRect, gap: CGFloat = 16) -> CGPoint {
        func clamp(_ v: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat { min(max(v, low), max(low, high)) }
        let low = area.maxY - size.height
        guard let spot else { return CGPoint(x: area.midX - size.width / 2, y: low) }
        let x = clamp(spot.midX - size.width / 2, area.minX, area.maxX - size.width), y = clamp(spot.midY - size.height / 2, area.minY, low)
        let above = CGPoint(x: x, y: spot.minY - gap - size.height), below = CGPoint(x: x, y: spot.maxY + gap)
        let before = CGPoint(x: spot.minX - gap - size.width, y: y), after = CGPoint(x: spot.maxX + gap, y: y)
        let tall = spot.height > spot.width
        let upright = spot.midY > area.midY ? [above, below] : [below, above], flat = spot.midX > area.midX ? [before, after] : [after, before]
        let fits = (tall ? flat + upright : upright + flat).first { area.insetBy(dx: -0.5, dy: -0.5).contains(CGRect(origin: $0, size: size)) }
        // Over the spot then, at the end that's furthest from where the finger goes.
        return fits ?? CGPoint(x: x, y: spot.midY > area.midY ? area.minY : low)
    }
}
