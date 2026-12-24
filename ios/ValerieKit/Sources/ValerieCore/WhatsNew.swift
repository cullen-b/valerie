import Foundation

/// What's New: the notes that come with each version, and when the page with them opens by itself: in the background, at most once a
/// day, and only when a note is there that this device hasn't had. The Mac has the same rules in src/whats_new.rs, and the same notes.
public struct WhatsNew: Codable, Sendable, Equatable {
    public struct Note: Decodable, Sendable, Equatable {
        public var id, date, title, text: String
        public var on: [String]
    }

    public static let page = "valerie://page/whats-new"
    static let day = 24 * 60 * 60

    /// Notes you had on screen.
    public private(set) var seen: [String] = []
    /// Notes that the page opened for, looked at or not: they never open it again.
    private(set) var told: [String] = []
    /// When the page last opened by itself.
    private(set) var opened = 0
    /// The card about usage numbers was answered, or the setup asked.
    public var asked = false

    enum CodingKeys: CodingKey { case seen, told, opened, asked }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        seen = try c.decodeIfPresent([String].self, forKey: .seen) ?? []
        told = try c.decodeIfPresent([String].self, forKey: .told) ?? []
        opened = try c.decodeIfPresent(Int.self, forKey: .opened) ?? 0
        asked = try c.decodeIfPresent(Bool.self, forKey: .asked) ?? false
    }

    /// The first run of a version that has this page. On a new install nothing is new; otherwise the newest day is.
    public init(_ notes: [Note], newInstall: Bool) {
        let newest = newInstall ? nil : notes.first?.date
        seen = notes.filter { $0.date != newest }.map(\.id)
        (told, asked) = (seen, newInstall)
    }

    /// The phone's notes, the newest first.
    public static func notes(_ json: Data) throws -> [Note] {
        try JSONDecoder().decode([Note].self, from: json).filter { $0.on.contains("ios") }
    }

    /// Whether to open the page now. It says so once for the same notes. A clock that was set back doesn't hold it up.
    public mutating func opensNow(_ notes: [Note], now: Int) -> Bool {
        guard notes.contains(where: { !told.contains($0.id) && !seen.contains($0.id) }), opened > now || now >= opened + Self.day else { return false }
        (told, opened) = (notes.map(\.id), now)
        return true
    }

    /// The page is on screen.
    public mutating func saw(_ notes: [Note]) {
        seen = notes.map(\.id)
        told = seen
    }
}
