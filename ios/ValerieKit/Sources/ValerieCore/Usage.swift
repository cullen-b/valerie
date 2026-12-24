import Foundation

/// Usage numbers, for people who opt in; off unless you do. This file is everything that a phone or iPad sends for them: at most one
/// small message on a day that you use Valerie. The counter that gets it is in usage/, and the Mac's side in src/usage.rs.
public struct Usage: Codable, Sendable, Equatable {
    public enum Share: String, Codable, Sendable, Identifiable {
        case nothing, withoutID = "without_id", withID = "with_id"
        public var id: Self { self }
    }

    public static let counter = URL(string: "https://valerie-usage.cullenbaker.com/")!
    /// "This long ago, or longer."
    static let most = 30

    public var share = Share.nothing
    /// Random, made only once you opt in to an ID.
    public var id: String?
    /// The day of the last message, in days since 1970 (UTC).
    public var last: Int?

    public init(share: Share = .nothing, id: String? = nil, last: Int? = nil) { (self.share, self.id, self.last) = (share, id, last) }

    public static func today(_ now: Date = .now) -> Int { Int((now.timeIntervalSince1970 / 86400).rounded(.down)) }

    static func message(days: Int, id: String?) -> String {
        id.map { #"{"app":"ios","days":\#(days),"id":"\#($0)"}"# } ?? #"{"app":"ios","days":\#(days)}"#
    }
    static func forget(_ id: String) -> String { #"{"forget":"\#(id)"}"# }

    /// The ID for the encrypted file that only your own devices can open.
    public var idToSync: String? { share == .withID ? id : nil }

    /// What to send now, if anything, and what to remember once it has arrived. `others`: IDs of your other devices.
    public func next(others: [String], day: Int) -> (text: String, id: String?, last: Int?)? {
        if let id, share != .withID { return (Self.forget(id), nil, last) }
        if share == .nothing || last == day { return nil }
        let id = share == .withID ? Self.shared(id, others) ?? Crypt.hex(Crypt.random(16)) : nil
        return (Self.message(days: last.map { min(Self.most, max(1, day - $0)) } ?? 0, id: id), id, day)
    }

    /// Your devices settle on one ID: the lowest that any of them has.
    static func shared(_ own: String?, _ others: [String]) -> String? {
        ([own].compactMap { $0 } + others).filter { $0.utf8.count == 32 && $0.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) } }.min()
    }

    /// The messages word for word, for the screen that explains them.
    public func examples() -> (withoutID: String, withID: String, forget: String) {
        let id = id ?? "8f14e45fceea167a5a36dedd4bea2543"
        return (Self.message(days: 3, id: nil), Self.message(days: 3, id: id), Self.forget(id))
    }

    /// Whether it arrived. No cookies, nothing cached, and no headers that say more about the device.
    public static func send(_ text: String, to counter: URL) async -> Bool {
        var r = URLRequest(url: counter, timeoutInterval: 20)
        r.httpMethod = "POST"
        r.httpBody = Data(text.utf8)
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.setValue("Valerie", forHTTPHeaderField: "User-Agent")
        r.setValue("*", forHTTPHeaderField: "Accept-Language")
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        do {
            let status = (try await session.data(for: r).1 as? HTTPURLResponse)?.statusCode ?? 0
            if !(200..<300).contains(status) { Log.line("usage", "the counter said \(status), trying again later") }
            return (200..<300).contains(status)
        } catch {
            Log.line("usage", "couldn't reach the counter, trying again later: \(error.localizedDescription)")
            return false
        }
    }
}
