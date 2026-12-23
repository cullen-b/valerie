import Foundation

/// WebKit's content rules made from filters, letter for letter what `webkit_rules` in `src/blocking.rs` makes on the desktop
/// (`ios/fixtures/filters.json` holds both to it).
extension AdFilters {
    /// WebKit rejects lists above 150,000 rules, and compiling gets slower faster than lists get longer.
    private static let mostRules = 145_000, perList = 60_000
    private static let block = #"{"type":"block"}"#, ignore = #"{"type":"ignore-previous-rules"}"#
    /// A page that you open yourself is never blocked by a filter for ads, only by one that means pages ($document).
    private static let ownPages = #"{"trigger":{"url-filter":".*","resource-type":["document"],"load-context":["top-frame"]},"action":{"type":"ignore-previous-rules"}}"#

    /// The most common ad containers, which blocking requests alone leaves as empty boxes.
    public static let boxes = ".adsbygoogle, ins.adsbygoogle, [id^='google_ads_iframe'], [id^='div-gpt-ad'], .ad-slot, .ad-banner, "
        + "[data-ad-slot], [data-google-query-id], amp-ad, .taboola, [id^='taboola-'], .OUTBRAIN, [data-widget-id^='outbrain']"

    /// One WebKit rule's trigger, put together from a filter's parts.
    private struct Trigger {
        var address: String
        var matchCase = false
        var thirdParty: Bool?
        var kinds: [String]?
        /// The page's sites, and whether the rule is for them or for all others.
        var sites: (names: [String], only: Bool)?
        /// Instead of `sites`: the page's address fits this.
        var page: String?

        func rule(_ action: String) -> String {
            func list(_ l: [String]) -> String { "[" + l.map(quoted).joined(separator: ",") + "]" }
            var t = #"{"trigger":{"url-filter":"# + quoted(address)
            if matchCase { t += #","url-filter-is-case-sensitive":true"# }
            if let thirdParty { t += thirdParty ? #","load-type":["third-party"]"# : #","load-type":["first-party"]"# }
            if let kinds { t += #","resource-type":"# + list(kinds) }
            if let sites {
                // Names with any ending ("google.*") have to be written as page addresses, and then all of them do.
                if sites.names.contains(where: { $0.hasSuffix(".*") }) {
                    t += (sites.only ? #","if-top-url":"# : #","unless-top-url":"#) + list(sites.names.map(siteAddress))
                } else {
                    t += (sites.only ? #","if-domain":"# : #","unless-domain":"#) + list(sites.names.map { "*" + $0 })
                }
            } else if let page { t += #","if-top-url":"# + list([page]) }
            return t + #"},"action":"# + action + "}"
        }
    }

    private static func quoted(_ s: String) -> String {
        var out = "\""
        for c in s.unicodeScalars {
            switch c {
            case "\"", "\\": out += "\\"; out.unicodeScalars.append(c)
            case "\t": out += "\\t"
            case "\u{0}"..<" ": out += "\\u" + String(repeating: "0", count: c.value < 16 ? 3 : 2) + String(c.value, radix: 16)
            default: out.unicodeScalars.append(c)
            }
        }
        return out + "\""
    }

    private static func hide(_ selector: String) -> String { #"{"type":"css-display-none","selector":"# + quoted(selector) + "}" }

    private static let anyHost = #"^[^:]+://+([^:/]+\.)?"#
    private static func hostAddress(_ host: String) -> String { anyHost + host.replacing(".", with: "\\.") + "[:/]" }

    /// A site as an address its pages fit: "google.*" takes one or two short labels after the name.
    private static func siteAddress(_ site: String) -> String {
        site.hasSuffix(".*") ? anyHost + site.dropLast(2).replacing(".", with: "\\.") + #"\.[a-z]+(\.[a-z][a-z])?[:/]"# : hostAddress(site)
    }

    /// An Adblock address pattern as a WebKit url-filter: ||host anchors to a domain, | to the start or end, * is anything, ^ is a separator.
    private static func address(_ pattern: String) -> String {
        var p = Array(pattern.utf8)[...], out = ""
        let atHost = p.begins(with: "||")
        if atHost {
            p = p.dropFirst(2)
            out = anyHost
        } else if p.first == UInt8(ascii: "|") {
            p = p.dropFirst()
            out = "^"
        }
        let atEnd = p.last == UInt8(ascii: "|") && !p.ends(with: "\\|")
        if atEnd { p = p.dropLast() }
        // Stars at either end say nothing.
        if out.isEmpty { p = p.drop { $0 == UInt8(ascii: "*") } }
        if !atEnd { while p.last == UInt8(ascii: "*") { p.removeLast() } }
        if p.isEmpty, !atHost { return ".*" }
        var inHost = atHost
        for i in p.indices {
            let c = Unicode.Scalar(p[i])
            switch c {
            case "*": out += ".*"
            // A trailing separator after a host is the port or the path; elsewhere it may also be the end.
            case "^": if i + 1 < p.endIndex { out += "[^a-zA-Z0-9_.%-]" } else if inHost { out += "[:/]" }
            case ".", "+", "?", "(", ")", "{", "}", "[", "]", "\\", "$", "|": out += "\\"; out.unicodeScalars.append(c)
            default: out.unicodeScalars.append(c)
            }
            if ["/", "^", ":", "?", "*"].contains(c) { inHost = false }
        }
        return atEnd ? out + "$" : out
    }

    /// WebKit's names for kinds of requests; nil when the filter names none (it then takes all, pages included).
    private static func names(_ k: Kinds) -> [String]? {
        if k.isSuperset(of: .usual) { return nil }
        let all: [(Kinds, String)] = [(.script, "script"), (.image, "image"), (.style, "style-sheet"), (.font, "font"), (.media, "media"), (.xhr, "fetch"),
                                      (.frame, "document"), (.webSocket, "websocket"), (.ping, "ping"), ([.object, .other], "other")]
        var out = all.filter { !k.isDisjoint(with: $0.0) }.map(\.1)
        if k.contains(.document), !out.contains("document") { out.append("document") }
        return out
    }

    /// The addresses that a filter for requests is about; nil when WebKit can't say it.
    private static func addresses(_ n: Net) -> [String]? {
        // Both an address and places it may go to: WebKit has no "and".
        if !n.to.yes.isEmpty { return n.anyAddress ? n.to.yes.map(siteAddress) : nil }
        return switch n.pattern {
        case .host(let h): [hostAddress(h)]
        case .text(let t): [address(t)]
        case .regex(let r): r.forWebKit
        }
    }

    /// Whether the filter needs exceptions of its own right after it.
    private static func apart(_ n: Net) -> Bool { !n.exception && (!n.sites.yes.isEmpty && !n.sites.no.isEmpty || !n.to.no.isEmpty) }

    private static func rules(_ n: Net, _ add: (String) -> Void) {
        guard let addresses = addresses(n) else { return }
        let kinds = names(n.kinds)
        // Pop-ups only, which Valerie's own rules for new windows deal with.
        if kinds?.isEmpty == true { return }
        let sites: ([String], Bool)? = n.sites.everywhere ? nil : n.sites.yes.isEmpty ? (n.sites.no, false) : (n.sites.yes, true)
        for a in addresses {
            var t = Trigger(address: a, matchCase: n.matchCase, thirdParty: n.thirdParty, kinds: kinds, sites: sites)
            add(t.rule(n.exception ? ignore : block))
            if !n.exception, !n.sites.yes.isEmpty, !n.sites.no.isEmpty {
                t.sites = (n.sites.no, true)
                add(t.rule(ignore))
            }
        }
        // "~com" leaves out a whole ending.
        if !n.exception { for d in n.to.no { add(Trigger(address: siteAddress(d), kinds: kinds, sites: sites).rule(ignore)) } }
    }

    /// Everything the filters say, as JSON for WebKit, one list at a time so that only one is in memory. Each has its own exceptions,
    /// because WebKit applies them only within one list.
    public func rules(_ list: (String) throws -> Void) rethrows {
        var apart: [String] = [], exceptions: [String] = [], important: [String] = [], pages: [String] = []
        // Exceptions that nothing outweighs: single requests and whole pages.
        var last: [String] = [], wholePages: [String] = []
        var blocks: [Int] = []
        for (i, n) in nets.enumerated() where !n.redirectOnly {
            let page = n.kinds.contains(.document)
            if n.exception, page {
                // "@@||site^$document": nothing on the site's pages is blocked or hidden.
                switch n.pattern {
                case .host(let h): wholePages.append(Trigger(address: ".*", page: Self.hostAddress(h)).rule(Self.ignore))
                case .text(let t): wholePages.append(Trigger(address: ".*", page: Self.address(t)).rule(Self.ignore))
                case .regex: break
                }
            } else if Self.apart(n) { Self.rules(n) { apart.append($0) }
            } else if n.exception { Self.rules(n) { if n.important { last.append($0) } else { exceptions.append($0) } }
            } else if page { Self.rules(n) { pages.append($0) }
            } else if n.important { Self.rules(n) { important.append($0) }
            } else { blocks.append(i) }
        }
        let after = exceptions.count + important.count + last.count + pages.count + wholePages.count + 1
        let most = max(1, min(Self.perList, Self.mostRules - after))

        var json = "[", count = 0, first = true
        json.reserveCapacity(9_000_000)
        func add(_ rule: String) {
            if json.utf8.count > 1 { json += "," }
            json += rule
        }
        func close() throws {
            exceptions.forEach(add)
            if first { important.forEach(add) }
            last.forEach(add)
            add(Self.ownPages)
            if first { pages.forEach(add) }
            wholePages.forEach(add)
            try list(json + "]")
            (json, count, first) = ("[", 0, false)
        }
        func take(_ rule: String) throws {
            if count == most { try close() }
            add(rule)
            count += 1
        }
        for r in apart { try take(r) }
        for h in hosts { try take(Trigger(address: Self.hostAddress(h)).rule(Self.block)) }
        for i in blocks {
            var made: [String] = []
            Self.rules(nets[i]) { made.append($0) }
            for r in made { try take(r) }
        }
        if count == 0 { try take(Self.ownPages) }
        try close()
        json = ""
        if !hides.isEmpty { try list(hidingRules(wholePages)) }
    }

    /// The element and attribute of a selector like `a[href^="https://ads.example/"]`, and whether it's the start of a web address.
    private struct Attribute: Hashable, Comparable {
        var tag: String, name: String, web: Bool

        init?(_ s: String) {
            let b = Array(s.utf8)
            guard b.last == UInt8(ascii: "]"), let open = b.firstIndex(of: UInt8(ascii: "[")) else { return nil }
            let tag = b[..<open], rest = b[(open + 1)...].dropLast()
            let name = rest.prefix { $0.isLetterOrDigit || $0 == UInt8(ascii: "-") || $0 == UInt8(ascii: "_") }, test = rest.dropFirst(name.count)
            guard !name.isEmpty, tag.allSatisfy({ $0.isLetterOrDigit || $0 == UInt8(ascii: "-") }) else { return nil }
            if !test.isEmpty {
                let value = test.drop { "^$*~|".utf8.contains($0) }
                let v = value.dropFirst()
                guard value.first == UInt8(ascii: "="), v.count > 1, let q = v.first, q == UInt8(ascii: "\"") || q == UInt8(ascii: "'"),
                      v.dropFirst().firstIndex(of: q) == v.endIndex - 1, !v.contains(UInt8(ascii: "\\")) else { return nil }
            }
            (self.tag, self.name) = (String(decoding: tag, as: UTF8.self), String(decoding: name, as: UTF8.self))
            web = self.name == "href" && test.begins(with: "^=") && test.dropFirst(3).begins(with: "http")
        }

        static func < (a: Attribute, b: Attribute) -> Bool { (a.tag, a.name, a.web ? 1 : 0) < (b.tag, b.name, b.web ? 1 : 0) }
    }

    /// Selectors that look at one attribute, put together per attribute: WebKit tries each selector without a class or id on every
    /// element, and lists have hundreds of them for links to ad sites.
    private static func grouped(_ selectors: [String]) -> [String] {
        var out: [String] = [], groups: [Attribute: [String]] = [:]
        for s in selectors { if let k = Attribute(s) { groups[k, default: []].append(String(s.dropFirst(k.tag.count))) } else { out.append(s) } }
        for (k, tests) in groups.sorted(by: { $0.key < $1.key }) {
            out.append(tests.count == 1 ? k.tag + tests[0] : "\(k.tag)[\(k.name)\(k.web ? #"^="http""# : "")]:is(\(tests.joined(separator: ",")))")
        }
        return out
    }

    /// Plain hiding rules, in one list of their own.
    private func hidingRules(_ wholePages: [String]) -> String {
        // Sites where a hiding rule is switched off by "site#@#rule"; no sites: everywhere.
        var exceptions: [String: [String]] = [:], nowhere: Set<String> = []
        for h in hides where h.exception {
            exceptions[h.selector, default: []] += h.sites.yes
            if h.sites.everywhere { nowhere.insert(h.selector) }
        }
        var out: [String] = []
        // Only pages have something to hide: asking about their scripts and pictures too would slow each page down.
        func add(_ sites: ([String], Bool)?, _ selectors: some Collection<String>) {
            out.append(Trigger(address: ".*", kinds: ["document"], sites: sites).rule(Self.hide(selectors.joined(separator: ","))))
        }
        // Generic selectors go in batches; those that some sites are spared from go with those sites' names.
        var generic: [String] = [], spared: [[String]: [String]] = [:], bySite: [Sites: [String]] = [:], seen: Set<String> = []
        for h in hides where !h.exception && !nowhere.contains(h.selector) {
            if h.sites.yes.isEmpty {
                if !seen.insert(h.selector).inserted, h.sites.no.isEmpty { continue }
                let not = Set(h.sites.no + (exceptions[h.selector] ?? [])).sorted()
                if not.isEmpty { generic.append(h.selector) } else { spared[not, default: []].append(h.selector) }
            } else if h.sites.no.isEmpty, exceptions[h.selector] == nil, !h.sites.yes.contains(where: { $0.hasSuffix(".*") }) {
                bySite[h.sites, default: []].append(h.selector)
            }
        }
        for part in Self.grouped(generic).inParts(of: 500) { add(nil, part) }
        for (not, selectors) in spared.sorted(by: { $0.key.lexicographicallyPrecedes($1.key) }) { add((not, false), selectors) }
        func off(_ specificToo: Bool) {
            for n in noHides where n.generic && n.specific == specificToo {
                // These look at the page's own address, so "$domain=" says the same thing another way.
                let addresses: [String] = if n.net.anyAddress { n.net.sites.yes.map(Self.siteAddress) } else {
                    switch n.net.pattern {
                    case .host(let h): [Self.hostAddress(h)]
                    case .text(let t): [Self.address(t)]
                    case .regex(let r): r.forWebKit ?? []
                    }
                }
                out += addresses.map { Trigger(address: $0, kinds: ["document"]).rule(Self.ignore) }
            }
        }
        off(false)
        for (sites, selectors) in bySite.sorted(by: { $0.key.yes.lexicographicallyPrecedes($1.key.yes) }) {
            for part in selectors.inParts(of: 100) { add((sites.yes, true), part) }
        }
        off(true)
        out += wholePages
        return "[" + out.prefix(Self.mostRules).joined(separator: ",") + "]"
    }
}

extension Array {
    func inParts(of n: Int) -> [ArraySlice<Element>] { stride(from: 0, to: count, by: n).map { self[$0..<Swift.min($0 + n, count)] } }
}
