import Foundation

/// A change to Valerie that you ask your computer's AI for. It goes up in this phone's own file (src/phone_requests.rs).
public struct Ask: Codable, Sendable, Equatable {
    public var id = Crypt.hex(Crypt.random(8))
    public var at: Int
    public var text: String
    /// What you held for "Change This…", in words.
    public var about = ""
    /// The device and what's on its screen, in words.
    public var context = ""
    /// Take back what this one changed instead.
    public var undo = ""
    public var cancelled = false
}

/// What a computer says about it, in its own file.
public struct Answer: Codable, Sendable, Equatable {
    public var id: String
    public var at: Int
    public var state: String
    public var text: String
    public var undo: Bool

    public init(id: String, at: Int, state: String, text: String = "", undo: Bool = false) { (self.id, self.at, self.state, self.text, self.undo) = (id, at, state, text, undo) }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        at = try c.decodeIfPresent(Int.self, forKey: .at) ?? 0
        state = try c.decodeIfPresent(String.self, forKey: .state) ?? ""
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        undo = try c.decodeIfPresent(Bool.self, forKey: .undo) ?? false
    }

    var isLast: Bool { state != "claimed" }
    var rank: Int { state == "done" ? 2 : isLast ? 1 : 0 }
}

/// What you asked for on this phone and what came of it, and the code you let run on it. Never synced as a whole.
public struct Asks: Codable, Sendable, Equatable {
    public struct Entry: Codable, Sendable, Equatable, Identifiable {
        public var ask: Ask
        public var answer: Answer?
        /// It's in the sync repo.
        public var sent = false
        public var id: String { ask.id }
        public var isOpen: Bool { !ask.cancelled && answer?.isLast != true }
    }

    public enum State: Equatable, Sendable { case sending, waiting(long: Bool), working, done, failed, cancelled }

    public private(set) var entries: [Entry] = []
    /// Fingerprints of the scripts, buttons and widgets with code that you allowed here.
    public private(set) var allowed: Set<String> = []
    private static let week = 7 * 24 * 3600

    public init() {}

    @discardableResult
    public mutating func add(_ text: String, about: String = "", context: String = "", now: Int = BrowserState.now()) -> Ask {
        let ask = Ask(at: now, text: String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(2000)), about: about, context: context)
        entries.append(Entry(ask: ask))
        if entries.count > 40 { entries.removeFirst(entries.count - 40) }
        return ask
    }

    public mutating func undo(_ id: String, now: Int = BrowserState.now()) {
        guard undoing(id) == nil else { return }
        entries.append(Entry(ask: Ask(at: now, text: "", undo: id)))
    }

    public mutating func cancel(_ id: String) {
        guard let i = entries.firstIndex(where: { $0.id == id && $0.isOpen }) else { return }
        entries[i].ask.cancelled = true
    }

    /// What you asked for, the newest first, without the undos.
    public var shown: [Entry] { entries.filter { $0.ask.undo.isEmpty }.reversed() }

    /// The undo of that one that's still on its way.
    public func undoing(_ id: String) -> Entry? { entries.last { $0.ask.undo == id && $0.isOpen } }

    /// The computer that made the change isn't on, so taking it back waits.
    public func waitsLong(_ e: Entry, now: Int = BrowserState.now()) -> Bool { e.answer == nil && now - e.ask.at > 180 }

    public func state(_ e: Entry, now: Int = BrowserState.now()) -> State {
        // Called off too late: it's done, and Undo takes it back.
        if e.ask.cancelled, e.answer?.state != "done" { return .cancelled }
        return switch e.answer?.state {
        case "done": .done
        case "failed": .failed
        case "cancelled": .cancelled
        case "claimed": .working
        default: e.sent ? .waiting(long: now - e.ask.at > 180) : .sending
        }
    }

    /// What this phone's file says: what's still open, and for a day what you called off, so that a computer that's on it stops.
    public func outgoing(now: Int = BrowserState.now()) -> [Ask] {
        entries.filter { $0.answer?.isLast != true && now - $0.ask.at < ($0.ask.cancelled ? 24 * 3600 : Self.week) }.map(\.ask)
    }

    public mutating func uploaded(_ asks: [Ask]) {
        let ids = Set(asks.map(\.id))
        for i in entries.indices where ids.contains(entries[i].id) { entries[i].sent = true }
    }

    /// Takes in what computers say, and returns what they finished since the last time.
    public mutating func heard(_ devices: [DeviceTabs]) -> [Entry] {
        var said: [String: Answer] = [:]
        for a in devices.flatMap({ $0.answers ?? [] }) {
            // Two computers may claim one for a moment; what's done counts most, then any other end, then the newest.
            if let b = said[a.id], (b.rank, b.at) >= (a.rank, a.at) { continue }
            said[a.id] = a
        }
        var news: [Entry] = []
        for i in entries.indices {
            guard let a = said[entries[i].id], a != entries[i].answer else { continue }
            let was = entries[i]
            // A finished one doesn't open again.
            if let had = was.answer, had.isLast, a.rank < had.rank { continue }
            entries[i].answer = a
            if was.isOpen, a.isLast { news.append(entries[i]) }
        }
        return news
    }

    /// Seconds until the next look at the repo while something is open; nil when there's nothing to look for.
    public func lookAgain(now: Int = BrowserState.now()) -> Double? {
        guard let newest = entries.filter({ $0.isOpen && now - $0.ask.at < Self.week }).map(\.ask.at).max() else { return nil }
        let age = now - newest
        return age < 600 ? 5 : age < 3600 ? 30 : 300
    }

    public mutating func allow(_ print: String, _ on: Bool) { if on { allowed.insert(print) } else { allowed.remove(print) } }
}
