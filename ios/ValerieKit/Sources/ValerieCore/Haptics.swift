import Foundation

/// What a tap in the hand means. Each has one feel, the same everywhere in the app.
public enum Feel: String, CaseIterable, Sendable {
    /// Something snapped into place.
    case snap
    /// Feels like `snap`: from here on, letting go does it.
    case threshold
    /// You're at an end: no more spaces, nowhere to go back to, nothing found.
    case edge
    /// You picked something up, or put it down.
    case lift, drop
    /// Something you asked for was saved or finished, or it failed.
    case done, failed
    /// It did something to many things at once.
    case heavy
}

/// `mobile.haptics`. Older settings say true for `full` and false for `off`.
public enum HapticLevel: String, Sendable {
    case full, light, off

    public init(_ on: Bool) { self = on ? .full : .off }

    init?(_ y: YAMLValue) {
        guard let level = y.bool.map({ HapticLevel($0) }) ?? y.string.flatMap({ HapticLevel(rawValue: $0) }) else { return nil }
        self = level
    }

    /// `light` keeps how things ended and the point where letting go acts.
    public func plays(_ f: Feel) -> Bool {
        switch self {
        case .full: true
        case .light: [.threshold, .done, .failed].contains(f)
        case .off: false
        }
    }
}

/// One thing that happens is one tap, also when two parts of the app have something to say about it: what comes right
/// behind another feel is dropped. How something ended always gets through.
public struct OneAtATime: Sendable {
    private var last = -Double.infinity
    public static let gap = 0.05
    public init() {}

    public mutating func lets(_ f: Feel, at now: TimeInterval) -> Bool {
        guard now - last >= Self.gap || f == .done || f == .failed else { return false }
        last = now
        return true
    }
}

/// One swipe and its point of no return: one tick per crossing, and a flick that acts without crossing gets its tick at the end.
public struct Crossing: Sendable, Equatable {
    private var past = false
    public init() {}

    /// The finger moved. True when it just went past the point.
    public mutating func moved(past now: Bool) -> Bool {
        defer { past = now }
        return now && !past
    }

    /// The finger let go. True when it acts and there was no tick for that yet.
    public mutating func ended(acts: Bool) -> Bool {
        defer { past = false }
        return acts && !past
    }
}

/// Find on page, seen from outside: a tick for each step to another match, a bump when it starts over or finds nothing.
/// The first match of new words is silent, because it comes by itself while you type, and so is every further letter after
/// the one that found nothing.
public struct FindFeel: Sendable, Equatable {
    private var words = "", count = 0, at: Int?, quiet = 0, bumped = false
    /// How many looks in a row have to agree that there's nothing: the count is also 0 while the page is being searched.
    public static let settles = 8
    public init() {}

    public mutating func saw(words now: String, count n: Int, at i: Int?) -> Feel? {
        guard now == words, n == count else {
            (words, count, at, quiet) = (now, n, i, 0)
            if n > 0 || now.isEmpty { bumped = false }
            return nil
        }
        guard !now.isEmpty else { return nil }
        guard n > 0 else {
            quiet += 1
            guard quiet == Self.settles, !bumped else { return nil }
            bumped = true
            return .edge
        }
        defer { at = i }
        guard let was = at, let i, i != was else { return nil }
        // With two matches every step could be a start over; it only counts as one when it's back at the first.
        let wraps = n > 2 ? abs(i - was) == n - 1 : i < was
        return wraps ? .edge : .snap
    }
}
