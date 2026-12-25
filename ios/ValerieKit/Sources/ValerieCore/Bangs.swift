import Foundation

/// A site that the search field can search: an entry of `site_search`, a bang of yours or a built-in one.
public struct SearchSite: Sendable, Equatable {
    public var name: String
    /// The search address, with %s where the words go. "=site:x.org %s" is a search with your own engine.
    public var url: String
    public var keywords: [String] = []
    /// The page without a search, if it isn't the site's start page.
    var home: String?
}

/// The built-in bangs of assets/bangs.zip, looked up by name.
public struct BangList: Sendable {
    private let lines: [Substring: Substring]

    public init(text: String) {
        var lines: [Substring: Substring] = [:]
        for line in text.split(separator: "\n") {
            for name in line.prefix(while: { $0 != "\t" }).split(separator: " ") { lines[name] = line }
        }
        self.lines = lines
    }

    public init(zip: Data) throws {
        let archive = try ZipArchive(zip)
        guard let item = archive.items.first(where: { $0.path == "bangs.txt" }) else { throw ExtensionProblem.damaged }
        self.init(text: String(decoding: try archive.contents(of: item), as: UTF8.self))
    }

    var count: Int { lines.count }

    func find(_ name: String) -> SearchSite? {
        guard let parts = lines[Substring(name)]?.split(separator: "\t"), parts.count > 2 else { return nil }
        return SearchSite(name: String(parts[1]), url: String(parts[2]), home: parts.count > 3 ? String(parts[3]) : nil)
    }
}

/// Sites in what you type: "!gh next.js", "next.js !gh" and "youtube cats", as src/bangs.rs and the desktop's command bar have them.
public struct SiteSearch: Sendable, Equatable {
    public struct Hit: Sendable, Equatable {
        public var name: String
        /// What it searches for; empty when it only opens the site.
        public var words: String
        public var url: String
    }

    public let sites: [SearchSite]
    let bangs: Bool, keywords: Bool
    private let own: [String: String?]
    private let engine: String

    init(_ y: YAMLValue, engine: String) {
        sites = (y["site_search"].map ?? [:]).compactMap { name, s in
            guard let url = s["url"].string, url.hasPrefix("http") else { return nil }
            return SearchSite(name: name, url: url, keywords: (s["keywords"].strings ?? []).map { $0.lowercased() })
        }.sorted { $0.name < $1.name }
        bangs = y["command_bar"]["bangs"].bool ?? true
        keywords = y["command_bar"]["site_search"].bool ?? true
        var own: [String: String?] = [:]
        for (name, url) in y["bangs"].map ?? [:] { own[name.lowercased().trimmingPrefix("!").description] = .some(url.string.flatMap { $0.hasPrefix("http") ? $0 : nil }) }
        (self.own, self.engine) = (own, engine)
    }

    /// Yours, then a site by its keyword, then a built-in one.
    func find(_ word: String, in list: () -> BangList?) -> SearchSite? {
        let word = word.lowercased()
        if let mine = own[word] { return mine.map { SearchSite(name: Routing.site($0), url: $0) } }
        return sites.first { $0.keywords.contains(word) } ?? list()?.find(word)
    }

    /// The bang at the start or the end of what you typed. The list is only opened for one.
    public func bang(in text: String, _ list: () -> BangList?) -> Hit? {
        guard bangs, text.contains("!") else { return nil }
        let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        for i in Set([0, words.count - 1]).sorted() where words.indices.contains(i) && words[i].count > 1 && words[i].hasPrefix("!") {
            guard let site = find(String(words[i].dropFirst()), in: list) else { continue }
            var rest = words
            rest.remove(at: i)
            return hit(site, rest.joined(separator: " "))
        }
        return nil
    }

    /// "youtube cats": a site's keyword in front of the words to look for there.
    public func site(in text: String) -> Hit? {
        let parts = text.split(maxSplits: 1, whereSeparator: \.isWhitespace)
        guard keywords, parts.count == 2, let site = sites.first(where: { $0.keywords.contains(parts[0].lowercased()) }) else { return nil }
        let words = parts[1].trimmingCharacters(in: .whitespaces)
        return words.isEmpty ? nil : hit(site, words)
    }

    /// The same words for one site by its name, such as an AI.
    public func hit(on name: String, _ words: String) -> Hit? { sites.first { $0.name.lowercased() == name.lowercased() }.map { hit($0, words) } }

    /// The AIs that can be asked with an address, and the one that you set.
    public func assistants(with chosen: String) -> [String] {
        sites.map(\.name).filter { ["ChatGPT", "Claude", "Perplexity"].contains($0) || $0.lowercased() == chosen.lowercased() }
    }

    private func hit(_ site: SearchSite, _ words: String) -> Hit {
        if words.isEmpty, site.url.contains("%s") {
            let start = Routing.frontPage(site.url.replacingOccurrences(of: "%s", with: ""))?.absoluteString
            return Hit(name: site.name, words: "", url: site.home ?? start ?? Routing.search("", searchEngine: engine))
        }
        if site.url.hasPrefix("=") {
            return Hit(name: site.name, words: words, url: Routing.search(site.url.dropFirst().replacingOccurrences(of: "%s", with: words), searchEngine: engine))
        }
        // A plus is a space only after the question mark; names like t3dotgg/unduck keep their slash.
        let asks = site.url.components(separatedBy: "%s")[0].contains("?"), form = Routing.formEncode(words)
        let encoded = asks ? form : form.replacingOccurrences(of: "+", with: "%20").replacingOccurrences(of: "%2F", with: "/")
        return Hit(name: site.name, words: words, url: site.url.replacingOccurrences(of: "%s", with: encoded))
    }

    /// A few bangs are also words that a wish for a change begins with: "!make the bar smaller". Those come second then.
    static func soundsLikeAWish(_ text: String) -> Bool {
        let words = text.lowercased().split(whereSeparator: \.isWhitespace)
        return words.count > 2 && ["!make", "!change", "!use", "!start", "!open", "!let", "!give", "!can", "!i", "!swap"].contains(words[0])
    }
}

extension CommandSearch {
    /// Whether "Ask AI" is likelier than a search: a question, or a request in a sentence.
    static func asks(_ text: String) -> Bool {
        let words = text.lowercased().split(whereSeparator: \.isWhitespace)
        let starts: Set<Substring> = ["how", "why", "what", "whats", "what's", "should", "can", "could", "is", "are", "does", "do", "explain", "write", "compare", "summarize", "translate"]
        return words.count > 1 && text.hasSuffix("?") || words.count > 6 || words.count > 3 && starts.contains(words[0])
    }

    /// The rows for a bang: its site, and the wish for a change that a "!" may also be.
    public static func rows(for bang: SiteSearch.Hit, typed: String, wish: CommandItem?, go: CommandItem) -> [CommandItem] {
        let there = CommandItem(kind: .site, title: bang.words.isEmpty ? bang.name : bang.words, url: bang.url, detail: bang.name)
        return (SiteSearch.soundsLikeAWish(typed) ? [wish, there, go] : [there, wish, go]).compactMap { $0 }
    }

    /// Puts "Search YouTube" and "Ask ChatGPT" among the rows. The first row stays what it was.
    public static func adding(site: SiteSearch.Hit?, ask: SiteSearch.Hit?, to rows: [CommandItem], typed: String) -> [CommandItem] {
        var rows = rows
        if let ask, ask.name != site?.name, typed.split(whereSeparator: \.isWhitespace).count > 1, !Routing.isAddress(typed) {
            let row = CommandItem(kind: .ask, title: ask.words, url: ask.url, detail: ask.name)
            asks(typed) && !rows.isEmpty ? rows.insert(row, at: 1) : rows.append(row)
        }
        if let site, !rows.isEmpty { rows.insert(CommandItem(kind: .site, title: site.words, url: site.url, detail: site.name), at: 1) }
        return rows
    }
}
