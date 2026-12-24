import Foundation

/// A tab that one device sends to another (src/sent_tabs.rs). It's in the sender's own encrypted file, and the device it's for
/// opens it once. `ios/fixtures/sent-tabs.json` holds the cases both sides are tested with.
public struct SentTab: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    /// The id of the device it's for.
    public var to: String
    public var url: String
    /// Empty when the page has none.
    public var title: String
    /// When it was sent, by the sender's clock. Nobody compares it with their own.
    public var at: Int

    public init(id: String = Crypt.hex(Crypt.random(8)), to: String, url: String, title: String, at: Int) {
        (self.id, self.to, self.url, self.title, self.at) = (id, to, url, String(title.prefix(300)), at)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        to = try c.decodeIfPresent(String.self, forKey: .to) ?? ""
        url = try c.decodeIfPresent(String.self, forKey: .url) ?? ""
        title = (try? c.decodeIfPresent(String.self, forKey: .title)) ?? ""
        at = (try? c.decodeIfPresent(Int.self, forKey: .at)) ?? 0
    }

    /// Only web pages travel.
    public static func opens(_ url: String) -> Bool {
        let l = url.lowercased()
        return (l.hasPrefix("http://") || l.hasPrefix("https://")) && URLComponents(string: url)?.host?.isEmpty == false
    }
}

/// Reads a list entry by entry: one that can't be read costs only itself.
struct Each<T: Decodable>: Decodable {
    let all: [T]
    private struct One: Decodable {
        let value: T?
        init(from decoder: Decoder) throws { value = try? T(from: decoder) }
    }

    init(from decoder: Decoder) throws { all = try [One](from: decoder).compactMap(\.value) }
}

/// What this phone sent and what it got. It's saved with the tabs, so a tab that came and the note that it did are on disk
/// together, or neither is and it comes again.
public struct Mail: Codable, Sendable, Equatable {
    struct Outgoing: Codable, Sendable, Equatable {
        var tab: SentTab
        /// When it first was in the sync repo. The week counts from then, so nothing expires before it went up.
        var up: Int?
    }

    struct Arrived: Codable, Sendable, Equatable {
        var tab: TabID
        /// The sender's name.
        var from: String
    }

    private(set) var out: [Outgoing] = []
    private(set) var got: [String] = []
    /// Tabs that came and that you haven't been told about: those are never archived.
    fileprivate(set) var unseen: [Arrived] = []
    static let week = 7 * 24 * 3600, most = 300
    /// How many ids of tabs that came are remembered: more than ten devices can have in their files. Those that are still in
    /// somebody's file never go.
    static let remembered = 10 * most

    enum CodingKeys: CodingKey { case out, got, unseen }
    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        out = (try? c.decode(Each<Outgoing>.self, forKey: .out))?.all ?? []
        got = (try? c.decode(Each<String>.self, forKey: .got))?.all ?? []
        unseen = (try? c.decode(Each<Arrived>.self, forKey: .unseen))?.all ?? []
    }

    public enum Sending: Sendable, Equatable { case goes, full, never }

    /// Puts a page in the next file. The same page to the same device within ten seconds is a second tap, not a second tab.
    /// When it's full it takes no more: nobody knows whether the oldest has come yet.
    public mutating func send(_ url: String, title: String, to: String, now: Int = BrowserState.now()) -> Sending {
        guard SentTab.opens(url), !to.isEmpty else { return .never }
        if out.contains(where: { $0.tab.to == to && $0.tab.url == url && abs(now - $0.tab.at) < 10 }) { return .goes }
        out.removeAll { !Self.isIn($0, now) }
        guard out.count < Self.most else { return .full }
        out.append(Outgoing(tab: SentTab(to: to, url: url, title: title, at: now)))
        return .goes
    }

    private static func isIn(_ o: Outgoing, _ now: Int) -> Bool { o.up.map { now - $0 < week } ?? true }

    /// What this phone's file says.
    public func outgoing(now: Int = BrowserState.now()) -> [SentTab] { out.filter { Self.isIn($0, now) }.map(\.tab) }

    /// Whether something still has to go up.
    public var waits: Bool { out.contains { $0.up == nil } }

    /// Whether something came that you haven't been told about.
    public var hasNews: Bool { !unseen.isEmpty }

    /// These are in the repo now. What has been there for a week goes.
    public mutating func uploaded(_ sent: [SentTab], now: Int = BrowserState.now()) {
        let ids = Set(sent.map(\.id))
        for i in out.indices where out[i].up == nil && ids.contains(out[i].tab.id) { out[i].up = now }
        out.removeAll { !Self.isIn($0, now) }
    }

    /// What's for this phone and hasn't come before, with the sender's name.
    mutating func take(_ devices: [DeviceTabs], me: String) -> [(from: String, tab: SentTab)] {
        let here = devices.filter { $0.id != me }.flatMap { d in (d.sent ?? []).map { (from: d.device, tab: $0) } }
            .filter { $0.tab.to == me && !$0.tab.id.isEmpty && SentTab.opens($0.tab.url) }
        var new: [(from: String, tab: SentTab)] = []
        var known = Set(got)
        for t in here where known.insert(t.tab.id).inserted {
            got.append(t.tab.id)
            new.append(t)
        }
        var extra = got.count - Self.remembered
        if extra > 0 {
            let there = Set(here.map(\.tab.id))
            got.removeAll { id in
                guard extra > 0, !there.contains(id) else { return false }
                extra -= 1
                return true
            }
        }
        return new
    }

    /// Sync was turned off, or goes on with another repo: what hadn't gone up has nowhere to go. What came stays known.
    mutating func forgetSync() { out = [] }

    /// The other devices, each once, the one heard from last first: a phone that was installed again leaves a twin with its name,
    /// and only that tells them apart. Those without `takes_tabs` don't open what you send them.
    public static func places(_ devices: [DeviceTabs], me: String) -> [DeviceTabs] {
        devices.filter { !$0.id.isEmpty && $0.id != me }.sorted { $0.updated > $1.updated }
            .reduce(into: []) { out, d in if !out.contains(where: { $0.id == d.id }) { out.append(d) } }
    }
}

extension Tab {
    /// The title the page has of its own (or you gave it), or nothing.
    var ownTitle: String {
        let t = customTitle.flatMap { $0.isEmpty ? nil : $0 } ?? title
        return t == url ? "" : t
    }
}

extension BrowserState {
    /// Sends the page of a tab, never a private one.
    public mutating func send(_ id: TabID, to device: String, now: Int = now()) -> Mail.Sending {
        guard let tab = tabs[id], let p = place(of: id), spaces[p.space].kind != .private else { return .never }
        return mail.send(tab.url, title: tab.ownTitle, to: device, now: now)
    }

    /// Opens what other devices sent here, behind the page: in the space that `routes` name for it, or the one you're in, never a
    /// private one. Nothing loads until you go to it. `tellArrived` says which came.
    public mutating func receive(_ devices: [DeviceTabs], me: String, config: AppConfig) {
        guard spaces.indices.contains(activeSpace),
              let here = spaces[activeSpace].kind != .private ? activeSpace : spaces.firstIndex(where: { $0.kind != .private }) else { return }
        for (from, t) in mail.take(devices, me: me) {
            let space = Routing.route(config.routes, url: t.url).flatMap { sharedSpace(named: $0) } ?? here
            mail.unseen.append(Mail.Arrived(tab: open(t.url, title: String(t.title.prefix(300)), in: space, onTop: config.newTabsOnTop, activate: false), from: from))
        }
    }

    /// The tabs that came and that you're being told about now. From here on they age like any other.
    public mutating func tellArrived(now: Int = now()) -> [(from: String, id: TabID)] {
        let came = mail.unseen.filter { tabs[$0.tab] != nil }.map { (from: $0.from, id: $0.tab) }
        mail.unseen = []
        for t in came { tabs[t.id]?.lastActive = now }
        return came
    }

    /// An older version drops `mail` when it saves, and then a week of tabs would open again. So there's a copy beside the
    /// state, written after it, for a state without that field.
    public mutating func recoverMail(from copy: @autoclosure () -> Mail?) {
        guard mailMissing else { return }
        (mail, mailMissing) = (copy() ?? Mail(), false)
    }

    /// What to say about tabs that came: "From MacBook: The Mill", or "Tab from MacBook" for one without a title.
    public func news(_ came: [(from: String, id: TabID)]) -> String? {
        guard let last = came.last, let tab = tabs[last.id] else { return nil }
        let name = last.from.isEmpty ? "another device" : last.from
        if came.count == 1 { return tab.ownTitle.isEmpty ? "Tab from \(name)" : "From \(name): \(tab.ownTitle)" }
        return "\(came.count) tabs from \(came.allSatisfy { $0.from == last.from } ? name : "your other devices")"
    }
}
import Foundation

/// A tab that one device sends to another (src/sent_tabs.rs). It's in the sender's own encrypted file, and the device it's for
/// opens it once. `ios/fixtures/sent-tabs.json` holds the cases both sides are tested with.
public struct SentTab: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    /// The id of the device it's for.
    public var to: String
    public var url: String
    public var title: String
    /// When it was sent, by the sender's clock. Nobody compares it with their own.
    public var at: Int

    public init(id: String = Crypt.hex(Crypt.random(8)), to: String, url: String, title: String, at: Int) {
        (self.id, self.to, self.url, self.title, self.at) = (id, to, url, String(title.prefix(300)), at)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        to = try c.decodeIfPresent(String.self, forKey: .to) ?? ""
        url = try c.decodeIfPresent(String.self, forKey: .url) ?? ""
        title = (try? c.decodeIfPresent(String.self, forKey: .title)) ?? ""
        at = (try? c.decodeIfPresent(Int.self, forKey: .at)) ?? 0
    }

    /// Only web pages travel.
    public static func opens(_ url: String) -> Bool {
        let l = url.lowercased()
        return (l.hasPrefix("http://") || l.hasPrefix("https://")) && URLComponents(string: url)?.host?.isEmpty == false
    }
}

/// Reads a list entry by entry: one that can't be read costs only itself.
struct Each<T: Decodable>: Decodable {
    let all: [T]
    private struct One: Decodable {
        let value: T?
        init(from decoder: Decoder) throws { value = try? T(from: decoder) }
    }

    init(from decoder: Decoder) throws { all = try [One](from: decoder).compactMap(\.value) }
}

/// What this phone sent and what it got. It's saved with the tabs, so a tab that came and the note that it did are on disk
/// together, or neither is and it comes again.
public struct Mail: Codable, Sendable, Equatable {
    struct Outgoing: Codable, Sendable, Equatable {
        var tab: SentTab
        /// When it first was in the sync repo. The week counts from then, so nothing expires before it went up.
        var up: Int?
    }

    struct Arrived: Codable, Sendable, Equatable {
        var tab: TabID
        /// The sender's name.
        var from: String
    }

    private(set) var out: [Outgoing] = []
    private(set) var got: [String] = []
    /// Tabs that came and that you haven't been told about: those are never archived.
    fileprivate(set) var unseen: [Arrived] = []
    static let week = 7 * 24 * 3600, most = 300
    /// How many ids of tabs that came are remembered: more than ten devices can have in their files. Those that are still in
    /// somebody's file never go.
    static let remembered = 10 * most

    enum CodingKeys: CodingKey { case out, got, unseen }
    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        out = (try? c.decode(Each<Outgoing>.self, forKey: .out))?.all ?? []
        got = (try? c.decode(Each<String>.self, forKey: .got))?.all ?? []
        unseen = (try? c.decode(Each<Arrived>.self, forKey: .unseen))?.all ?? []
    }

    public enum Sending: Sendable, Equatable { case goes, full, never }

    /// Puts a page in the next file. The same page to the same device within ten seconds is a second tap, not a second tab.
    /// When it's full it takes no more: nobody knows whether the oldest has come yet.
    public mutating func send(_ url: String, title: String, to: String, now: Int = BrowserState.now()) -> Sending {
        guard SentTab.opens(url), !to.isEmpty else { return .never }
        if out.contains(where: { $0.tab.to == to && $0.tab.url == url && abs(now - $0.tab.at) < 10 }) { return .goes }
        out.removeAll { !Self.isIn($0, now) }
        guard out.count < Self.most else { return .full }
        out.append(Outgoing(tab: SentTab(to: to, url: url, title: title, at: now)))
        return .goes
    }

    private static func isIn(_ o: Outgoing, _ now: Int) -> Bool { o.up.map { now - $0 < week } ?? true }

    /// What this phone's file says.
    public func outgoing(now: Int = BrowserState.now()) -> [SentTab] { out.filter { Self.isIn($0, now) }.map(\.tab) }

    /// Whether something still has to go up.
    public var waits: Bool { out.contains { $0.up == nil } }

    /// These are in the repo now. What has been there for a week goes.
    public mutating func uploaded(_ sent: [SentTab], now: Int = BrowserState.now()) {
        let ids = Set(sent.map(\.id))
        for i in out.indices where out[i].up == nil && ids.contains(out[i].tab.id) { out[i].up = now }
        out.removeAll { !Self.isIn($0, now) }
    }

    /// What's for this phone and hasn't come before, with the sender's name.
    mutating func take(_ devices: [DeviceTabs], me: String) -> [(from: String, tab: SentTab)] {
        let here = devices.filter { $0.id != me }.flatMap { d in (d.sent ?? []).map { (from: d.device, tab: $0) } }
            .filter { $0.tab.to == me && !$0.tab.id.isEmpty && SentTab.opens($0.tab.url) }
        var new: [(from: String, tab: SentTab)] = []
        var known = Set(got)
        for t in here where known.insert(t.tab.id).inserted {
            got.append(t.tab.id)
            new.append(t)
        }
        var extra = got.count - Self.remembered
        if extra > 0 {
            let there = Set(here.map(\.tab.id))
            got.removeAll { id in
                guard extra > 0, !there.contains(id) else { return false }
                extra -= 1
                return true
            }
        }
        return new
    }

    /// Sync was turned off, or goes on with another repo: what hadn't gone up has nowhere to go. What came stays known.
    mutating func forgetSync() { out = [] }

    /// The other devices, each once, the one heard from last first: a phone that was installed again leaves a twin with its name,
    /// and only that tells them apart. Those without `takes_tabs` don't open what you send them.
    public static func places(_ devices: [DeviceTabs], me: String) -> [DeviceTabs] {
        devices.filter { !$0.id.isEmpty && $0.id != me }.sorted { $0.updated > $1.updated }
            .reduce(into: []) { out, d in if !out.contains(where: { $0.id == d.id }) { out.append(d) } }
    }
}

extension Tab {
    /// The title the page has of its own (or you gave it), or nothing.
    var ownTitle: String {
        let t = customTitle.flatMap { $0.isEmpty ? nil : $0 } ?? title
        return t == url ? "" : t
    }
}

extension BrowserState {
    /// Sends the page of a tab, never a private one.
    public mutating func send(_ id: TabID, to device: String, now: Int = now()) -> Mail.Sending {
        guard let tab = tabs[id], let p = place(of: id), spaces[p.space].kind != .private else { return .never }
        return mail.send(tab.url, title: tab.ownTitle, to: device, now: now)
    }

    /// Opens what other devices sent here, behind the page: in the space that `routes` name for it, or the one you're in, never a
    /// private one. Nothing loads until you go to it. `tellArrived` says which came.
    public mutating func receive(_ devices: [DeviceTabs], me: String, config: AppConfig) {
        guard spaces.indices.contains(activeSpace),
              let here = spaces[activeSpace].kind != .private ? activeSpace : spaces.firstIndex(where: { $0.kind != .private }) else { return }
        for (from, t) in mail.take(devices, me: me) {
            let space = Routing.route(config.routes, url: t.url).flatMap { sharedSpace(named: $0) } ?? here
            mail.unseen.append(Mail.Arrived(tab: open(t.url, title: String(t.title.prefix(300)), in: space, onTop: config.newTabsOnTop, activate: false), from: from))
        }
    }

    /// The tabs that came and that you're being told about now. From here on they age like any other.
    public mutating func tellArrived(now: Int = now()) -> [(from: String, id: TabID)] {
        let came = mail.unseen.filter { tabs[$0.tab] != nil }.map { (from: $0.from, id: $0.tab) }
        mail.unseen = []
        for t in came { tabs[t.id]?.lastActive = now }
        return came
    }

    /// An older version drops `mail` when it saves, and then a week of tabs would open again. So there's a copy beside the
    /// state, written after it, for a state without that field.
    public mutating func recoverMail(from copy: @autoclosure () -> Mail?) {
        guard mailMissing else { return }
        (mail, mailMissing) = (copy() ?? Mail(), false)
    }

    /// What to say about tabs that came: "From MacBook: The Mill", or "Tab from MacBook" for one without a title.
    public func news(_ came: [(from: String, id: TabID)]) -> String? {
        guard let last = came.last, let tab = tabs[last.id] else { return nil }
        let name = last.from.isEmpty ? "another device" : last.from
        if came.count == 1 { return tab.ownTitle.isEmpty ? "Tab from \(name)" : "From \(name): \(tab.ownTitle)" }
        return "\(came.count) tabs from \(came.allSatisfy { $0.from == last.from } ? name : "your other devices")"
    }
}
