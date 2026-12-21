import CoreGraphics

/// Swiping a tab in the list, as in the system's own lists: one way closes it, the other way keeps it. A short swipe shows
/// the button. A long one or a flick does it when the finger lets go; going back calls it off. Distances run in the reading
/// direction, so closing is negative.
public struct RowSwipe: Equatable, Sendable {
    public enum Side: Sendable { case close, keep }
    /// What a side does: nothing, only show its button, or also act on a long swipe.
    public enum Reach: Sendable { case none, button, full }
    public enum End: Equatable, Sendable { case back, shows(Side), does(Side) }

    public static let button: CGFloat = 76
    /// Points a second: faster than this is a flick, and half of it the other way takes the swipe back.
    public static let flick: CGFloat = 900
    public var width: CGFloat
    public var close, keep: Reach
    /// How far the finger can still go each way, from where it landed to the edge of the screen.
    public var closeRoom, keepRoom: CGFloat
    /// Where the row already stood when the finger landed: aside with its button showing, or 0.
    public var start: CGFloat

    public init(width: CGFloat, close: Reach, keep: Reach, closeRoom: CGFloat = .infinity, keepRoom: CGFloat = .infinity, start: CGFloat = 0) {
        (self.width, self.close, self.keep, self.closeRoom, self.keepRoom, self.start) = (width, close, keep, closeRoom, keepRoom, start)
    }

    /// From here on, letting go does it: part of the way that's there for the finger, so you get there from anywhere on the row.
    public func far(_ side: Side) -> CGFloat {
        let room = side == .close ? closeRoom : keepRoom
        let aside = (side == .close) == (start < 0) ? abs(start) : 0
        let most = aside > 0 ? 60 : min(max(Self.button + 44, width * 0.42), 160), least = min(aside > 0 ? 30 : 48, room * 0.9)
        return aside + min(most, max(least, room * 0.6))
    }

    private func side(_ d: CGFloat) -> Side { d < 0 ? .close : .keep }
    private func reach(_ d: CGFloat) -> Reach { d < 0 ? close : keep }

    /// How far the row has gone with a finger that moved `by`. One that stood aside goes back to its place and no further.
    public func distance(_ by: CGFloat) -> CGFloat { start < 0 ? min(0, start + by) : start > 0 ? max(0, start + by) : by }

    /// Where the row is when it has gone this far: with the finger, or held back where there's nothing to do.
    public func offset(_ d: CGFloat) -> CGFloat {
        let size = abs(d), held = switch reach(d) {
        case .none: min(18, size * 0.15)
        case .button: size <= Self.button ? size : Self.button + (size - Self.button) * 0.2
        case .full: size
        }
        return d < 0 ? -held : held
    }

    public func armed(_ d: CGFloat) -> Side? { d != 0 && reach(d) == .full && abs(d) >= far(side(d)) ? side(d) : nil }

    /// What happens when the finger lets go at `d`, moving at `speed` points a second.
    public func end(_ d: CGFloat, speed: CGFloat) -> End {
        guard reach(d) != .none, d != 0 else { return .back }
        let onwards = d < 0 ? -speed : speed
        if onwards < -Self.flick / 2 { return .back }
        if armed(d) != nil || (reach(d) == .full && onwards >= Self.flick && abs(d) >= 16) { return .does(side(d)) }
        return abs(d) + onwards * 0.12 > Self.button * 0.5 ? .shows(side(d)) : .back
    }
}

extension BrowserState {
    /// Keeps a Today tab, so that it doesn't close by itself any more: a tile in the Mobile space, a kept tab in the others.
    public mutating func keep(_ id: TabID) -> JustSaved? {
        guard canKeep(id), let p = place(of: id) else { return nil }
        if spaces[p.space].kind == .mobile { return save(id) }
        let at = spaces[p.space].today.firstIndex(of: id)
        move(id, to: .kept, in: p.space)
        return JustSaved(id: id, wasAt: at)
    }

    public func canKeep(_ id: TabID) -> Bool { place(of: id).map { $0.section == .today && spaces[$0.space].kind != .private } ?? false }
}
