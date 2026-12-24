import CryptoKit
import Foundation

/// One of your `rules:` that the phone can keep: requests to stop, or parts of a page to hide.
public struct SiteRule: Sendable, Equatable {
    public var block, hide, site: String

    init?(_ y: YAMLValue) {
        func word(_ key: String) -> String { (y[key].string ?? "").trimmingCharacters(in: .whitespaces) }
        (block, hide, site) = (word("block"), word("hide"), word("site"))
        if block.isEmpty, hide.isEmpty { return nil }
    }

    /// Yours that block requests, as Adblock filters (Adblock syntax, or an address with * wildcards).
    static func filters(_ rules: [SiteRule]) -> String {
        "[Adblock Plus 2.0]\n" + rules.filter { !$0.block.isEmpty }.map { r in
            let line = r.block.contains("://") && !r.block.hasPrefix("|") && !r.block.hasPrefix("/") && !r.block.hasPrefix("@@") ? "|" + r.block : r.block
            return line + (r.site.isEmpty ? "" : (line.contains("$") ? "," : "$") + "domain=" + r.site) + "\n"
        }.joined()
    }

    /// The script that hides what yours name, in every page; nil without any. They hold where ad blocking is off too, as on a computer.
    public static func script(_ rules: [SiteRule]) -> String? {
        // The settings aren't encrypted in the sync repo: nothing in a selector may become a rule of its own.
        let all = rules.filter { r in !r.hide.isEmpty && !["{", "}", "/*"].contains { r.hide.contains($0) } }.map { [$0.hide, $0.site] }
        guard !all.isEmpty, let json = try? JSONEncoder().encode(all) else { return nil }
        return """
        \(CustomScript.mark)(() => {
          const h = location.hostname.toLowerCase(), sheet = new CSSStyleSheet();
          const glob = (p, s) => new RegExp('^' + p.split('*').map(x => x.replace(/[.+?^${}()|[\\]\\\\\\/]/g, '\\\\$&')).join('.*') + '$', 'i').test(s);
          for (const [selector, site] of \(String(decoding: json, as: UTF8.self))) {
            if (site && !(site.includes('://') ? glob(site, location.href) : glob(site, h) || glob('*.' + site, h))) continue;
            try { sheet.insertRule(selector + ' { display: none !important }', sheet.cssRules.length); } catch {}
          }
          if (sheet.cssRules.length) document.adoptedStyleSheets = [...document.adoptedStyleSheets, sheet];
        })();
        """
    }
}

/// What the settings and this phone say about blocking, as far as the lists depend on it.
public struct AdSettings: Sendable, Equatable {
    public var lists: [String]
    public var days: Double
    public var fraudChecks: Bool
    /// Your own `rules:`, in Adblock syntax.
    public var mine: String
    /// Yours block or let through something.
    public var hasOwn: Bool { mine.split(separator: "\n").count > 1 }
    /// Blocking is on for some site at least.
    public var on: Bool
    public var downloads: MobileConfig.ListDownloads
    /// The lists are Valerie's standard ones.
    public var standard: Bool

    public init(_ c: AppConfig, _ d: DeviceSettings) {
        var seen = Set<String>()
        let off = Set(d.adListsOff)
        lists = (c.filterLists.compactMap(AdLists.address).filter { !off.contains($0) } + d.adLists).filter { seen.insert($0).inserted }
        (days, fraudChecks, downloads) = (c.filterDays, c.allowsFraudChecks, c.mobile.adListDownloads)
        mine = SiteRule.filters(c.rules)
        on = c.blockAds || c.web.sites.values.contains { $0.adBlocking == true } || d.sites.values.contains { $0.adBlocking == true }
        standard = lists == AppConfig.standard.filterLists
    }

    /// Changes with everything here that makes other rules, and with Valerie's way of making them.
    public func key(_ state: AdState) -> String {
        let when = lists.map { "\($0) \(state.lists[$0]?.at ?? 0)" }
        return AdLists.hash(Data(([AdLists.build, String(fraudChecks), Defaults.fraudChecks, mine] + when).joined(separator: "\n").utf8))
    }
}

/// What came of the lists so far, in blocking.json. Anything lost here is only downloaded or compiled again.
public struct AdState: Codable, Sendable, Equatable {
    /// Rules that WebKit has compiled: what they were made from, and the names it keeps them under.
    public struct Made: Codable, Sendable, Equatable {
        public var from: String
        public var ids: [String]
        public init(from: String, ids: [String]) { (self.from, self.ids) = (from, ids) }
    }

    public struct List: Codable, Sendable, Equatable {
        /// When the copy that's here was downloaded.
        public var at: Int?
        /// When it was last asked for, and why that failed, in words.
        public var asked: Int?
        public var problem: String?
        public var title: String?
        public init() {}
    }

    /// From the lists, and from the one that came with the app.
    public var made: Made?
    public var bundle: Made?
    /// By address.
    public var lists: [String: List] = [:]
    /// What was being compiled, and how often that was begun without an end.
    public var trying = ""
    public var tries = 0

    enum CodingKeys: CodingKey { case made, bundle, lists, trying, tries }
    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        made = try? c.decodeIfPresent(Made.self, forKey: .made)
        bundle = try? c.decodeIfPresent(Made.self, forKey: .bundle)
        lists = (try? c.decodeIfPresent([String: List].self, forKey: .lists)) ?? [:]
        trying = (try? c.decodeIfPresent(String.self, forKey: .trying)) ?? ""
        tries = (try? c.decodeIfPresent(Int.self, forKey: .tries)) ?? 0
    }

    /// Whether it's time for a new copy. One that couldn't be had is asked for again after an hour.
    public func isDue(_ list: String, days: Double, now: Int) -> Bool {
        guard let l = lists[list] else { return true }
        if l.problem != nil || l.at == nil, let asked = l.asked, abs(now - asked) < 3600 { return false }
        guard let at = l.at else { return true }
        return Double(now - at) >= days * 86400 || at > now
    }

    /// When the oldest copy in use was downloaded; nil: one isn't here yet.
    public func refreshed(_ used: [String]) -> Int? {
        let all = used.map { lists[$0]?.at }
        return all.contains(nil) ? nil : all.compactMap(\.self).min()
    }

    /// An app that the system stops while it compiles would do so at every start.
    public mutating func begins(_ from: String) -> Bool {
        (trying, tries) = trying == from ? (from, tries + 1) : (from, 1)
        return tries <= 3
    }

    public mutating func ended(_ m: Made) { (made, trying, tries) = (m, "", 0) }
}

/// The filter lists as files on the phone.
public enum AdLists {
    /// One list may be this big, and all of them together. The standard ones have 6 MB.
    public static let most = 15_000_000, mostTogether = 40_000_000
    /// Goes up when filters become other rules than before.
    static let build = "1"

    /// A web address for a list, from what somebody typed; nil: it isn't one. Only https, but for this device itself.
    public static func address(_ typed: String) -> String? {
        var t = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.contains("://") { t = "https://" + t }
        guard var c = URLComponents(string: t), let host = c.host, !host.isEmpty, c.user == nil, let scheme = c.scheme?.lowercased(), ["http", "https"].contains(scheme) else { return nil }
        if isHere(host) { return c.string }
        guard host.contains(".") else { return nil }
        c.scheme = "https"
        return c.string
    }

    public static func isHere(_ host: String) -> Bool { ["127.0.0.1", "localhost"].contains(host) }

    static func hash(_ d: Data) -> String { SHA256.hash(data: d).prefix(12).map { String(format: "%02x", $0) }.joined() }

    public static func file(_ address: String) -> String { hash(Data(address.utf8)) + ".txt" }

    /// What a list calls itself.
    public static func title(_ start: Data) -> String? {
        for l in String(decoding: start.prefix(4000), as: UTF8.self).split(whereSeparator: \.isNewline) where l.hasPrefix("!") || l.hasPrefix("#") {
            let words = l.dropFirst().trimmingCharacters(in: .whitespaces)
            if words.lowercased().hasPrefix("title:") {
                let t = words.dropFirst(6).trimmingCharacters(in: .whitespaces)
                return t.isEmpty ? nil : String(t.prefix(80))
            }
        }
        return nil
    }

    /// Whether a download holds filters, not a web page that says there are none.
    public static func looksRight(_ d: Data) -> Bool {
        let start = d.prefix(4000).drop { [32, 9, 10, 13, 0xEF, 0xBB, 0xBF].contains($0) }
        return !start.isEmpty && start.first != UInt8(ascii: "<") && !start.contains(0)
    }

    /// What came with the app, packed as one JSON list per line, as files in `folder` that are named after what's in them.
    public static func unpack(_ packed: Data, to folder: URL) throws -> [URL] {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try ((packed as NSData).decompressed(using: .zlib) as Data).split(separator: 10).map { l in
            let f = folder.appending(path: "ads-" + hash(l))
            try l.write(to: f)
            return f
        }
    }

    /// Rules for WebKit, as files in `folder` named after what's in them. Reads one list at a time, and writes one at a time.
    /// `careful`: leaves out what WebKit might refuse, after it refused the rest.
    public static func write(_ lists: [URL], _ s: AdSettings, careful: Bool = false, to folder: URL) throws -> [String] {
        var all = AdFilters(), mine = AdFilters(), size = 0
        for l in lists {
            autoreleasepool {
                guard let d = try? Data(contentsOf: l), size + d.count <= mostTogether else { return Log.line("blocking", "left out a list: it can't be read, or all of them are too much for a phone") }
                size += d.count
                all.add([UInt8](d)[...])
            }
        }
        if !lists.isEmpty { all.add("[Adblock]\n##\(AdFilters.boxes)\n") }
        if s.fraudChecks { all.add(Defaults.fraudChecks) }
        mine.add(s.mine)
        // Nothing in a list outweighs what you let through.
        all.take(allowedBy: &mine)
        all.finish()
        mine.finish()
        if careful {
            all.keepSimple()
            mine = AdFilters()
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var ids: [String] = []
        func write(_ json: String) throws {
            let data = Data(json.utf8), id = "ads-" + hash(data)
            try data.write(to: folder.appending(path: id))
            ids.append(id)
        }
        // Yours hold even where a list makes an exception, so they're apart.
        if !mine.requestsAreEmpty { try mine.rules { if ids.isEmpty { try write($0) } } }
        try all.rules(write)
        return ids
    }
}

extension AdFilters {
    var requestsAreEmpty: Bool { hosts.isEmpty && nets.isEmpty }

    mutating func take(allowedBy mine: inout AdFilters) {
        for var n in mine.nets where n.exception {
            n.important = true
            nets.append(n)
        }
        hides += mine.hides
        mine.hides = []
    }

    mutating func keepSimple() {
        nets.removeAll { n in if case .host = n.pattern { !n.sites.everywhere } else { true } }
    }
}
import CryptoKit
import Foundation

/// One of your `rules:` that the phone can keep: requests to stop, or parts of a page to hide.
public struct SiteRule: Sendable, Equatable {
    public var block, hide, site: String

    init?(_ y: YAMLValue) {
        func word(_ key: String) -> String { (y[key].string ?? "").trimmingCharacters(in: .whitespaces) }
        (block, hide, site) = (word("block"), word("hide"), word("site"))
        if block.isEmpty, hide.isEmpty { return nil }
    }

    /// Yours that block requests, as Adblock filters (Adblock syntax, or an address with * wildcards).
    static func filters(_ rules: [SiteRule]) -> String {
        "[Adblock Plus 2.0]\n" + rules.filter { !$0.block.isEmpty }.map { r in
            let line = r.block.contains("://") && !r.block.hasPrefix("|") && !r.block.hasPrefix("/") && !r.block.hasPrefix("@@") ? "|" + r.block : r.block
            return line + (r.site.isEmpty ? "" : (line.contains("$") ? "," : "$") + "domain=" + r.site) + "\n"
        }.joined()
    }

    /// The script that hides what yours name, in every page; nil without any. They hold where ad blocking is off too, as on a computer.
    public static func script(_ rules: [SiteRule]) -> String? {
        // The settings aren't encrypted in the sync repo: nothing in a selector may become a rule of its own.
        let all = rules.filter { r in !r.hide.isEmpty && !["{", "}", "/*"].contains { r.hide.contains($0) } }.map { [$0.hide, $0.site] }
        guard !all.isEmpty, let json = try? JSONEncoder().encode(all) else { return nil }
        return """
        \(CustomScript.mark)(() => {
          const h = location.hostname.toLowerCase(), sheet = new CSSStyleSheet();
          const glob = (p, s) => new RegExp('^' + p.split('*').map(x => x.replace(/[.+?^${}()|[\\]\\\\\\/]/g, '\\\\$&')).join('.*') + '$', 'i').test(s);
          for (const [selector, site] of \(String(decoding: json, as: UTF8.self))) {
            if (site && !(site.includes('://') ? glob(site, location.href) : glob(site, h) || glob('*.' + site, h))) continue;
            try { sheet.insertRule(selector + ' { display: none !important }', sheet.cssRules.length); } catch {}
          }
          if (sheet.cssRules.length) document.adoptedStyleSheets = [...document.adoptedStyleSheets, sheet];
        })();
        """
    }
}

/// What the settings and this phone say about blocking, as far as the lists depend on it.
public struct AdSettings: Sendable, Equatable {
    public var lists: [String]
    public var days: Double
    public var fraudChecks: Bool
    /// Your own `rules:`, in Adblock syntax.
    public var mine: String
    /// Yours block or let through something.
    public var hasOwn: Bool { mine.split(separator: "\n").count > 1 }
    /// Blocking is on for some site at least.
    public var on: Bool
    public var downloads: MobileConfig.ListDownloads
    /// The lists are Valerie's standard ones.
    public var standard: Bool

    public init(_ c: AppConfig, _ d: DeviceSettings) {
        var seen = Set<String>()
        let off = Set(d.adListsOff)
        lists = (c.filterLists.compactMap(AdLists.address).filter { !off.contains($0) } + d.adLists).filter { seen.insert($0).inserted }
        (days, fraudChecks, downloads) = (c.filterDays, c.allowsFraudChecks, c.mobile.adListDownloads)
        mine = SiteRule.filters(c.rules)
        on = c.blockAds || c.web.sites.values.contains { $0.adBlocking == true } || d.sites.values.contains { $0.adBlocking == true }
        standard = lists == AppConfig.standard.filterLists
    }

    /// Changes with everything here that makes other rules, and with Valerie's way of making them.
    public func key(_ state: AdState) -> String {
        let when = lists.map { "\($0) \(state.lists[$0]?.at ?? 0)" }
        return AdLists.hash(Data(([AdLists.build, String(fraudChecks), Defaults.fraudChecks, mine] + when).joined(separator: "\n").utf8))
    }
}

/// What came of the lists so far, in blocking.json. Anything lost here is only downloaded or compiled again.
public struct AdState: Codable, Sendable, Equatable {
    /// Rules that WebKit has compiled: what they were made from, and the names it keeps them under.
    public struct Made: Codable, Sendable, Equatable {
        public var from: String
        public var ids: [String]
        public init(from: String, ids: [String]) { (self.from, self.ids) = (from, ids) }
    }

    public struct List: Codable, Sendable, Equatable {
        /// When the copy that's here was downloaded.
        public var at: Int?
        /// When it was last asked for, and why that failed, in words.
        public var asked: Int?
        public var problem: String?
        public var title: String?
        public init() {}
    }

    /// From the lists, and from the one that came with the app.
    public var made: Made?
    public var bundle: Made?
    /// By address.
    public var lists: [String: List] = [:]
    /// What was being compiled, and how often that was begun without an end.
    public var trying = ""
    public var tries = 0

    enum CodingKeys: CodingKey { case made, bundle, lists, trying, tries }
    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        made = try? c.decodeIfPresent(Made.self, forKey: .made)
        bundle = try? c.decodeIfPresent(Made.self, forKey: .bundle)
        lists = (try? c.decodeIfPresent([String: List].self, forKey: .lists)) ?? [:]
        trying = (try? c.decodeIfPresent(String.self, forKey: .trying)) ?? ""
        tries = (try? c.decodeIfPresent(Int.self, forKey: .tries)) ?? 0
    }

    /// Whether it's time for a new copy. One that couldn't be had is asked for again after an hour.
    public func isDue(_ list: String, days: Double, now: Int) -> Bool {
        guard let l = lists[list] else { return true }
        if l.problem != nil || l.at == nil, let asked = l.asked, abs(now - asked) < 3600 { return false }
        guard let at = l.at else { return true }
        return Double(now - at) >= days * 86400 || at > now
    }

    /// When the oldest copy in use was downloaded; nil: one isn't here yet.
    public func refreshed(_ used: [String]) -> Int? {
        let all = used.map { lists[$0]?.at }
        return all.contains(nil) ? nil : all.compactMap(\.self).min()
    }

    /// An app that the system stops while it compiles would do so at every start.
    public mutating func begins(_ from: String) -> Bool {
        (trying, tries) = trying == from ? (from, tries + 1) : (from, 1)
        return tries <= 3
    }

    public mutating func ended(_ m: Made) { (made, trying, tries) = (m, "", 0) }
}

/// The filter lists as files on the phone.
public enum AdLists {
    /// One list may be this big, and all of them together. The standard ones have 6 MB.
    public static let most = 15_000_000, mostTogether = 40_000_000
    /// Goes up when filters become other rules than before.
    static let build = "1"

    /// A web address for a list, from what somebody typed; nil: it isn't one. Only https, but for this device itself.
    public static func address(_ typed: String) -> String? {
        var t = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.contains("://") { t = "https://" + t }
        guard var c = URLComponents(string: t), let host = c.host, !host.isEmpty, c.user == nil, let scheme = c.scheme?.lowercased(), ["http", "https"].contains(scheme) else { return nil }
        if isHere(host) { return c.string }
        guard host.contains(".") else { return nil }
        c.scheme = "https"
        return c.string
    }

    public static func isHere(_ host: String) -> Bool { ["127.0.0.1", "localhost"].contains(host) }

    static func hash(_ d: Data) -> String { SHA256.hash(data: d).prefix(12).map { String(format: "%02x", $0) }.joined() }

    public static func file(_ address: String) -> String { hash(Data(address.utf8)) + ".txt" }

    /// What a list calls itself.
    public static func title(_ start: Data) -> String? {
        for l in String(decoding: start.prefix(4000), as: UTF8.self).split(whereSeparator: \.isNewline) where l.hasPrefix("!") || l.hasPrefix("#") {
            let words = l.dropFirst().trimmingCharacters(in: .whitespaces)
            if words.lowercased().hasPrefix("title:") {
                let t = words.dropFirst(6).trimmingCharacters(in: .whitespaces)
                return t.isEmpty ? nil : String(t.prefix(80))
            }
        }
        return nil
    }

    /// Whether a download holds filters, not a web page that says there are none.
    public static func looksRight(_ d: Data) -> Bool {
        let start = d.prefix(4000).drop { [32, 9, 10, 13, 0xEF, 0xBB, 0xBF].contains($0) }
        return !start.isEmpty && start.first != UInt8(ascii: "<") && !start.contains(0)
    }

    /// What came with the app, packed as one JSON list per line, as files in `folder` that are named after what's in them.
    public static func unpack(_ packed: Data, to folder: URL) throws -> [URL] {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try ((packed as NSData).decompressed(using: .zlib) as Data).split(separator: 10).map { l in
            let f = folder.appending(path: "ads-" + hash(l))
            try l.write(to: f)
            return f
        }
    }

    /// Rules for WebKit, as files in `folder` named after what's in them. Reads one list at a time, and writes one at a time.
    /// `careful`: leaves out what WebKit might refuse, after it refused the rest.
    public static func write(_ lists: [URL], _ s: AdSettings, careful: Bool = false, to folder: URL) throws -> [String] {
        var all = AdFilters(), mine = AdFilters(), size = 0
        for l in lists {
            autoreleasepool {
                guard let d = try? Data(contentsOf: l), size + d.count <= mostTogether else { return Log.line("blocking", "left out a list: it can't be read, or all of them are too much for a phone") }
                size += d.count
                all.add([UInt8](d)[...])
            }
        }
        if !lists.isEmpty { all.add("[Adblock]\n##\(AdFilters.boxes)\n") }
        if s.fraudChecks { all.add(Defaults.fraudChecks) }
        mine.add(s.mine)
        // Nothing in a list outweighs what you let through.
        all.take(allowedBy: &mine)
        all.finish()
        mine.finish()
        if careful {
            all.keepSimple()
            mine = AdFilters()
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var ids: [String] = []
        func write(_ json: String) throws {
            let data = Data(json.utf8), id = "ads-" + hash(data)
            try data.write(to: folder.appending(path: id))
            ids.append(id)
        }
        // Yours hold even where a list makes an exception, so they're apart.
        if !mine.requestsAreEmpty { try mine.rules { if ids.isEmpty { try write($0) } } }
        try all.rules(write)
        return ids
    }
}

extension AdFilters {
    var requestsAreEmpty: Bool { hosts.isEmpty && nets.isEmpty }

    mutating func take(allowedBy mine: inout AdFilters) {
        for var n in mine.nets where n.exception {
            n.important = true
            nets.append(n)
        }
        hides += mine.hides
        mine.hides = []
    }

    mutating func keepSimple() {
        nets.removeAll { n in if case .host = n.pattern { !n.sites.everywhere } else { true } }
    }
}
