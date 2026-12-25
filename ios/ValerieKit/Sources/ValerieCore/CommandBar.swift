import Foundation

public struct HistoryEntry: Codable, Sendable, Equatable {
    public var url: String
    public var title: String
    public var visits: Int
    public var last: Int
    enum CodingKeys: CodingKey { case url, title, visits, last }
    public init(url: String, title: String, visits: Int = 1, last: Int) { (self.url, self.title, self.visits, self.last) = (url, title, visits, last) }
}

/// Pages visited on this phone, newest first. The desktop doesn't sync history, so neither does the phone.
public struct History: Codable, Sendable, Equatable {
    public private(set) var entries: [HistoryEntry] = []
    public init() {}

    public mutating func visit(_ url: String, title: String, now: Int = BrowserState.now()) {
        guard url.hasPrefix("http") else { return }
        var e = HistoryEntry(url: url, title: title, last: now)
        if let i = entries.prefix(3000).firstIndex(where: { $0.url == url }) {
            let old = entries.remove(at: i)
            // A reload or a title that arrives late is the same visit.
            e.visits = old.visits + (now - old.last > 30 ? 1 : 0)
            if title.isEmpty { e.title = old.title }
        }
        entries.insert(e, at: 0)
        if entries.count > 5000 { entries.removeLast(entries.count - 5000) }
    }

    /// Takes in pages that you visited in another browser, by when you last did.
    public mutating func add(_ more: [HistoryEntry]) {
        var all: [String: HistoryEntry] = [:]
        for e in entries + more.filter({ $0.url.hasPrefix("http") }) {
            guard let old = all[e.url] else { all[e.url] = e; continue }
            let last = old.last >= e.last ? old : e
            all[e.url] = HistoryEntry(url: e.url, title: last.title.isEmpty ? (old.title.isEmpty ? e.title : old.title) : last.title, visits: old.visits + e.visits, last: last.last)
        }
        entries = Array(all.values.sorted { ($0.last, $1.url) > ($1.last, $0.url) }.prefix(5000))
    }

    /// All of it, or what you last visited since then.
    public mutating func clear(since: Int = 0) { entries.removeAll { $0.last >= since } }
    public mutating func remove(_ url: String) { entries.removeAll { $0.url == url } }
    /// Every visit to a website, its subdomains included.
    public mutating func forget(site: String) { entries.removeAll { Routing.site($0.url, isOf: site) } }

    /// The pages whose name or address has all the words, a group for each day, newest first.
    public func days(matching words: String = "", calendar: Calendar = .current) -> [(day: Date, entries: [HistoryEntry])] {
        let words = words.lowercased().split(separator: " ")
        var out: [(day: Date, entries: [HistoryEntry])] = []
        for e in entries where words.allSatisfy({ e.title.lowercased().contains($0) || e.url.lowercased().contains($0) }) {
            let day = calendar.startOfDay(for: Date(timeIntervalSince1970: Double(e.last)))
            if out.last?.day == day { out[out.count - 1].entries.append(e) } else { out.append((day, [e])) }
        }
        return out
    }
}

/// One row of the command bar.
public struct CommandItem: Sendable, Identifiable, Equatable {
    public enum Kind: Sendable, Equatable { case go(isAddress: Bool), tab(TabID), saved(TabID), history, synced(device: String), suggestion, closed(TabID), button, customize, filter, compare, report, site, ask }
    public var kind: Kind
    public var title: String
    public var url: String
    public var detail: String
    var visits = 0

    public var id: String {
        switch kind {
        case .go: "go"
        case .tab(let t), .saved(let t): "tab\(t)"
        case .suggestion: "suggest:" + title
        case .synced(let d): "synced:\(d):\(url)"
        case .history: "history:" + url
        case .closed(let t): "closed\(t)"
        case .button: "button:" + title
        case .customize: "customize"
        case .filter: "filter"
        case .compare: "compare"
        case .report: "report"
        case .site: "site:" + detail
        case .ask: "ask"
        }
    }

    var isSaved: Bool { if case .saved = kind { true } else { false } }

    public init(kind: Kind, title: String, url: String, detail: String = "", visits: Int = 0) {
        (self.kind, self.title, self.url, self.detail, self.visits) = (kind, title, url, detail, visits)
    }
}

/// Matching and ranking, ported from ui/palette.html so the phone's bar feels like the desktop's.
public struct CommandSearch: Sendable {
    private struct Entry: Sendable { var item: CommandItem; var title: [UInt8]; var url: [UInt8]; var weight: Int; var saved: Bool }
    private let entries: [Entry]
    private let savedFirst: Bool

    public init(_ items: [CommandItem], savedFirst: Bool = true) {
        self.savedFirst = savedFirst
        entries = items.map { i in
            let boost = i.visits > 0 ? min(Int(log2(Double(i.visits + 1)) * 3), 15) : 0
            return Entry(item: i, title: Array(i.title.lowercased().utf8), url: Array(i.url.lowercased().utf8), weight: Self.weight(i.kind) + boost, saved: i.isSaved)
        }
    }

    static func weight(_ k: CommandItem.Kind) -> Int {
        switch k {
        case .go: 0
        case .tab: 30
        case .saved: 26
        case .history: 8
        case .synced: 6
        case .closed: 4
        case .button: 28
        case .customize, .filter, .compare, .report, .site, .ask: 0
        case .suggestion: 0
        }
    }

    private static func separator(_ c: UInt8) -> Bool { !(48...57 ~= c || 97...122 ~= c || c >= 128) }

    /// Rewards whole matches and word starts; a looser in-order match scores low; nil when it doesn't match.
    static func score(_ needle: [UInt8], _ hay: [UInt8]) -> Int? {
        if needle.isEmpty { return 0 }
        if hay.count >= needle.count {
            for i in 0...(hay.count - needle.count) where hay[i] == needle[0] && hay[i..<i + needle.count].elementsEqual(needle) {
                return 100 - min(i, 40) + (i == 0 || separator(hay[i - 1]) ? 30 : 0)
            }
        }
        // Loose matches of one or two letters are noise on a phone-sized list.
        guard needle.count > 2 else { return nil }
        var s = 0, at = 0, run = 0
        for c in needle {
            guard let i = hay[at...].firstIndex(of: c) else { return nil }
            run = i == at ? run + 1 : 0
            s += 1 + run * 2 + (i == 0 || separator(hay[i - 1]) ? 3 : 0)
            at = i + 1
        }
        return s
    }

    /// A page that what you typed most likely means, and the rest of its name to put behind the caret.
    public struct TopHit: Sendable, Equatable {
        public let item: CommandItem
        public let rest: String
    }

    /// A saved site, or a front page that you visit often, whose address or name begins with what you typed.
    public func topHit(for typed: String) -> TopHit? {
        let t = typed.lowercased()
        guard !t.isEmpty, t.first != " " else { return nil }
        func hit(_ name: String, _ i: CommandItem) -> TopHit? {
            name.lowercased().hasPrefix(t) && name.count >= typed.count ? TopHit(item: i, rest: String(name.dropFirst(typed.count))) : nil
        }
        var often: (TopHit, visits: Int)?
        for e in entries {
            let i = e.item, front = Routing.isFrontPage(i.url)
            switch i.kind {
            case .saved:
                // A page deep in a site goes by its title, so that "git" doesn't open one repo of many.
                if front, let h = hit(Routing.site(i.url), i) ?? hit(Routing.name(i.url), i) { return h }
                if front || t.count > 2, i.title != i.url, let h = hit(i.title, i) { return h }
            case .history where front && i.visits > 4 && t.count > 1 && i.visits > often?.visits ?? 0:
                if let h = hit(Routing.site(i.url), i) { often = (h, i.visits) }
            default: break
            }
        }
        return often?.0
    }

    /// Whether what you typed is the beginning of a name for "Report a Bug".
    public static func meansReport(_ typed: String) -> Bool {
        let t = typed.trimmingCharacters(in: .whitespaces).lowercased()
        return t.count > 2 && ["report a bug", "report a problem", "bug report", "submit a ticket", "submit an issue", "ticket", "issue", "send feedback", "feedback"].contains { $0.hasPrefix(t) }
    }

    /// How many rows of saved sites fit by the empty field, with the list still showing some pages. `room` is what's free above
    /// the keyboard.
    public static func tileRows(room: Double, actions: Bool, offers: Bool = false) -> Int {
        // The field and the margins around the panel, then the page's actions.
        let left = room - 86 - (actions ? 68 : 0) - (offers ? 46 : 0)
        return left < 76 ? 0 : left < 340 ? 1 : 2
    }

    /// The height that stays free beside the panel, so you can always tap out of it. A phone on its side has that room at the
    /// panel's left and right instead.
    public static func tapOut(room: Double) -> Double { room < 260 ? 12 : max(52, room * 0.2) }

    /// What you typed first, then the best matches, one row per page. With nothing typed, the latest; `skipping` leaves out
    /// pages that are on screen already.
    public func results(for text: String, limit: Int = 24, skipping: Set<String> = []) -> [CommandItem] {
        let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else {
            var seen = skipping, out: [CommandItem] = []
            for e in entries where seen.insert(e.item.url).inserted {
                out.append(e.item)
                if out.count == 8 { break }
            }
            return out
        }
        let needle = Array(raw.lowercased().utf8)
        var hits: [(Int, Entry)] = []
        for e in entries {
            let best = max(Self.score(needle, e.title) ?? -1, (Self.score(needle, e.url) ?? -100) - 5)
            // Where a word begins with it, what you saved comes before what's only open.
            if best >= 0 { hits.append((best + e.weight + (savedFirst && best > 85 && e.saved ? 30 : 0), e)) }
        }
        hits.sort { $0.0 > $1.0 }
        var seen = Set<String>(), out = [CommandItem(kind: .go(isAddress: Routing.isAddress(raw)), title: raw, url: "")]
        for (_, e) in hits where seen.insert(e.item.url).inserted {
            out.append(e.item)
            if out.count == limit { break }
        }
        return out
    }
}

/// Search suggestions from the search engine you use. Nothing is asked in private tabs or while typing an address.
public enum Suggestions {
    static func endpoint(for searchEngine: String, query: String) -> URL? {
        let q = Routing.formEncode(query), host = Routing.site(searchEngine.replacingOccurrences(of: "%s", with: ""))
        let url: String? = if host.hasPrefix("google.") { "https://suggestqueries.google.com/complete/search?client=firefox&q=\(q)" }
            else if host == "duckduckgo.com" { "https://duckduckgo.com/ac/?type=list&q=\(q)" }
            else if host == "bing.com" { "https://api.bing.com/osjson.aspx?query=\(q)" }
            else if host == "kagi.com" { "https://kagi.com/api/autosuggest?q=\(q)" }
            else if host == "search.brave.com" { "https://search.brave.com/api/suggest?q=\(q)" }
            else { nil }
        return url.flatMap(URL.init(string:))
    }

    static func parse(_ data: Data) -> [String] {
        let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
        let json = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [Any]
        return (json?.dropFirst().first as? [Any])?.compactMap { $0 as? String } ?? []
    }

    public static func fetch(_ query: String, searchEngine: String, session: URLSession = GitHubAPI.defaultSession) async -> [String] {
        guard query.count > 1, !Routing.isAddress(query), let url = endpoint(for: searchEngine, query: query) else { return [] }
        guard let (data, _) = try? await session.data(from: url) else { return [] }
        return Array(parse(data).filter { $0.lowercased() != query.lowercased() }.prefix(4))
    }
}
