import Foundation

/// Filter lists: hosts files and Adblock/uBlock syntax, read as `src/filters.rs` reads them on the desktop, but only what WebKit's
/// own rules can do with them. Hiding by text and scriptlets are left out. Works on bytes, because lists are long and phones are small.
public struct AdFilters: Sendable {
    typealias Bytes = ArraySlice<UInt8>

    /// What is being loaded, one bit each.
    struct Kinds: OptionSet, Hashable, Sendable {
        var rawValue: UInt16
        static let document = Kinds(rawValue: 1), frame = Kinds(rawValue: 2), script = Kinds(rawValue: 4), image = Kinds(rawValue: 8), style = Kinds(rawValue: 16),
                   font = Kinds(rawValue: 32), media = Kinds(rawValue: 64), xhr = Kinds(rawValue: 128), webSocket = Kinds(rawValue: 256), ping = Kinds(rawValue: 512),
                   object = Kinds(rawValue: 1024), other = Kinds(rawValue: 2048), popup = Kinds(rawValue: 4096)
        static let every = Kinds(rawValue: (1 << 13) - 1)
        /// What a filter that names no kinds applies to: everything but pages themselves.
        static let usual = every.subtracting([.document, .popup])
    }

    /// Which sites a filter is for: hosts ("example.com", with its subdomains) or any ending ("google.*").
    struct Sites: Hashable, Sendable {
        var yes: [String] = [], no: [String] = []
        init() {}

        /// nil when it named sites and none of them can be understood: the filter must not turn into one for every site.
        init?(_ list: Bytes, by separator: UInt8) {
            var lost = false
            for d in list.split(separator: separator) {
                var d = d.trimmed
                if d.isEmpty { continue }
                let not = d.first == UInt8(ascii: "~")
                if not { d.removeFirst() }
                let bare = d.ends(with: ".*") ? d.dropLast(2) : d
                guard !bare.isEmpty, bare.allSatisfy(\.isHost) else {
                    if !not { lost = true }
                    continue
                }
                if not { no.append(d.lowered) } else { yes.append(d.lowered) }
            }
            if lost, yes.isEmpty { return nil }
            yes.sort()
            no.sort()
        }

        var everywhere: Bool { yes.isEmpty && no.isEmpty }
    }

    enum Pattern: Hashable, Sendable {
        /// "||ads.example.com^": this host and everything below it.
        case host(String)
        /// Adblock's own wildcards.
        case text(String)
        case regex(AdRegex)
    }

    /// One filter for requests.
    struct Net: Hashable, Sendable {
        var pattern = Pattern.text("")
        var exception = false
        var important = false
        var matchCase = false
        /// true: only requests to another site; false: only to the page's own.
        var thirdParty: Bool?
        var kinds: Kinds = []
        var sites = Sites()
        /// Where the request goes ($to=, and $denyallow= as places left out).
        var to = Sites()
        var redirect: String?
        /// Doesn't block; says what to answer with when something else blocks ($redirect-rule=).
        var redirectOnly = false

        /// Blocks its host outright, with no conditions.
        var plain: Bool { !exception && !important && thirdParty == nil && kinds == .usual && redirect == nil && sites.everywhere && to.everywhere }

        /// Whether the address part alone fits everything.
        var anyAddress: Bool {
            guard case .text(let p) = pattern else { return false }
            if p.utf8.allSatisfy({ "*|^".utf8.contains($0) }) { return true }
            return ["http://", "https://", "://", "http*://"].contains(p.trimmingCharacters(in: ["|"]))
        }
    }

    /// A selector to hide, or to leave alone.
    struct Hide: Sendable {
        var sites: Sites
        var exception: Bool
        var selector: String
    }

    /// Pages where hiding is off: `$generichide`, `$specifichide`, `$elemhide`.
    struct NoHide: Sendable {
        var net: Net
        var generic: Bool
        var specific: Bool
    }

    /// Hosts blocked whatever they're asked for.
    var hosts: [String] = []
    var nets: [Net] = []
    var hides: [Hide] = []
    var noHides: [NoHide] = []
    private var bad: [Net] = []

    public init() {}

    var isEmpty: Bool { hosts.isEmpty && nets.isEmpty && hides.isEmpty }

    /// Whether a list is in Adblock filter syntax (EasyList and the like) rather than a hosts file.
    static func isAdblock(_ text: Bytes) -> Bool {
        var first = true, seen = 0, found = false
        text.eachLine { l in
            let t = l.trimmed
            if first, !t.isEmpty {
                first = false
                if t.begins(with: "[Adblock") { found = true }
            }
            seen += 1
            if seen <= 400, l.begins(with: "||") || l.holds("##") { found = true }
            return !found && (first || seen < 400)
        }
        return found
    }

    /// Adds a list, either a hosts file or Adblock syntax. Call `finish` after the last one.
    public mutating func add(_ text: ArraySlice<UInt8>) {
        guard Self.isAdblock(text) else {
            text.eachLine { l in
                if let h = Self.host(l) { hosts.append(h) }
                return true
            }
            return
        }
        // "!#if" blocks: whether each one we're in applies.
        var ifs: [Bool] = []
        text.eachLine { l in
            let l = l.trimmed
            if l.begins(with: "!#") {
                let d = l.dropFirst(2)
                if d.begins(with: "if ") {
                    ifs.append(Self.condition(String(decoding: d.dropFirst(3), as: UTF8.self)))
                } else if d.begins(with: "else") {
                    if let last = ifs.last { ifs[ifs.count - 1] = !last }
                } else if d.begins(with: "endif") {
                    _ = ifs.popLast()
                }
                return true
            }
            guard let c = l.first, c != UInt8(ascii: "!"), c != UInt8(ascii: "["), !l.begins(with: "# "), !ifs.contains(false) else { return true }
            line(l)
            return true
        }
    }

    public mutating func add(_ text: String) { add(Array(text.utf8)[...]) }

    /// Takes out duplicates and what a `$badfilter` cancels.
    public mutating func finish() {
        let cancelled = Set(bad)
        bad = []
        let gone = Set(cancelled.compactMap { n in if n.plain, case .host(let h) = n.pattern { h } else { nil } })
        hosts.sort()
        var last: String?
        hosts.removeAll { h in
            defer { last = h }
            return h == last || gone.contains(h)
        }
        if !cancelled.isEmpty { nets.removeAll(where: cancelled.contains) }
    }

    /// The domain in a line of a hosts file ("0.0.0.0 ads.example.com") or of a plain list of domains.
    private static func host(_ line: Bytes) -> String? {
        let words = line.prefix { $0 != UInt8(ascii: "#") }.split(whereSeparator: \.isBlank)
        guard var d = words.first else { return nil }
        if words.count > 1 {
            guard ["0.0.0.0", "127.0.0.1", "::", "::1"].contains(where: d.elementsEqual) else { return nil }
            d = words[1]
        }
        while d.last == UInt8(ascii: ".") { d.removeLast() }
        guard d.contains(UInt8(ascii: ".")), d.allSatisfy(\.isHost) else { return nil }
        let h = d.lowered
        return ["localhost.localdomain", "0.0.0.0"].contains(h) ? nil : h
    }

    private mutating func line(_ l: Bytes) {
        if let (sites, mark, body) = Self.splitHiding(l) {
            if let h = Self.hide(sites, mark, body) { hides.append(h) }
            return
        }
        switch Self.net(l) {
        case .net(let n): if n.plain, case .host(let h) = n.pattern { hosts.append(h) } else { nets.append(n) }
        case .bad(let n): bad.append(n)
        case .noHide(let n): noHides.append(n)
        case nil: break
        }
    }

    /// What `!#if` conditions say here: names uBlock Origin documents, answered for this browser.
    private static func condition(_ test: String) -> Bool {
        test.components(separatedBy: "||").contains { any in
            any.components(separatedBy: "&&").allSatisfy { t in
                var t = t.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: ["(", ")"]).trimmingCharacters(in: .whitespaces)
                let not = t.hasPrefix("!")
                if not { t = t.dropFirst().trimmingCharacters(in: .whitespaces) }
                return ["ext_ublock", "env_safari", "true"].contains(t) != not
            }
        }
    }

    // MARK: hiding

    /// "sites##selector" → its parts, with what's between the two "#" as the mark. nil for request filters.
    private static func splitHiding(_ l: Bytes) -> (Bytes, Bytes, Bytes)? {
        var from = l.startIndex
        while let i = l[from...].firstIndex(of: UInt8(ascii: "#")) {
            var j = i + 1
            if j < l.endIndex, l[j] == UInt8(ascii: "@") { j += 1 }
            if j < l.endIndex, l[j] == UInt8(ascii: "%") { j += 1 } else {
                if j < l.endIndex, l[j] == UInt8(ascii: "$") { j += 1 }
                if j < l.endIndex, l[j] == UInt8(ascii: "?") { j += 1 }
            }
            if j < l.endIndex, l[j] == UInt8(ascii: "#") {
                let sites = l[..<i]
                // A "#" further along an address isn't a separator.
                guard sites.first == UInt8(ascii: "/") || !sites.contains(where: "/|$=^ ".utf8.contains) else { return nil }
                return (sites, l[(i + 1)..<j], l[(j + 1)...].trimmed)
            }
            from = i + 1
        }
        return nil
    }

    private static func hide(_ sites: Bytes, _ mark: Bytes, _ body: Bytes) -> Hide? {
        // The other marks are AdGuard's and Adblock Plus's own languages.
        guard mark.allSatisfy({ "@?".utf8.contains($0) }), let c = body.first, c != UInt8(ascii: "^"), !sites.holds(">>"), sites.first != UInt8(ascii: "/"),
              !(body.begins(with: "+js(") && body.last == UInt8(ascii: ")")), let sites = Sites(sites, by: UInt8(ascii: ",")) else { return nil }
        var body = body
        if body.holds(":-abp-") {
            let s = String(decoding: body, as: UTF8.self).replacing(":-abp-has(", with: ":has(").replacing(":-abp-contains(", with: ":has-text(")
            body = Array(s.utf8)[...]
        }
        guard plainCSS(body) else { return nil }
        return Hide(sites: sites, exception: mark.contains(UInt8(ascii: "@")), selector: String(decoding: body, as: UTF8.self))
    }

    private static let pseudo: Set<String> = ["not", "is", "where", "has", "nth-child", "nth-last-child", "nth-of-type", "nth-last-of-type", "first-child", "last-child",
        "only-child", "first-of-type", "last-of-type", "only-of-type", "empty", "root", "checked", "disabled", "enabled", "hover", "link", "any-link",
        "visited", "target", "lang", "dir", "host", "scope", "before", "after"]

    /// Whether a selector is CSS that WebKit reads. One it can't read would take a whole batch with it.
    static func plainCSS(_ s: Bytes) -> Bool {
        let b = Array(s), n = b.count
        func at(_ i: Int) -> Unicode.Scalar? { i < n ? Unicode.Scalar(b[i]) : nil }
        func starts(_ i: Int, _ extra: String) -> Bool { i < n && (b[i].isLetter || extra.utf8.contains(b[i])) }
        guard let last = b.last(where: { !$0.isBlank }), !b.contains(where: { $0 > 127 }), !",>+~".utf8.contains(last), !s.holds("/*"),
              !b.contains(where: "{};".utf8.contains) || b.contains(UInt8(ascii: "[")) else { return false }
        var stack: [Unicode.Scalar] = [], quote: Unicode.Scalar?, i = 0
        while i < n {
            let c = Unicode.Scalar(b[i])
            if let q = quote {
                if c == "\\" { i += 1 } else if c == q { quote = nil }
                i += 1
                continue
            }
            let inAttribute = stack.last == "["
            switch c {
            case "\\": i += 1
            case "\"", "'":
                guard let t = stack.last, t != "(" || b[..<i].ends(with: "lang(") else { return false }
                quote = c
            case "[":
                if !starts(i + 1, "_-*\\") || b[i...].begins(with: "[-ext") { return false }
                stack.append(c)
            case "(": stack.append(c)
            case ")": if stack.popLast() != "(" { return false }
            case "]": if stack.popLast() != "[" { return false }
            case ":" where !inAttribute:
                let start = at(i + 1) == ":" ? i + 2 : i + 1
                var end = start
                while end < n, b[end].isLetterOrDigit || b[end] == UInt8(ascii: "-") { end += 1 }
                guard start <= n, pseudo.contains(String(decoding: b[start..<end], as: UTF8.self)), !(at(end) == "(" && at(end + 1) == ")") else { return false }
                i = end
                continue
            case "." where !inAttribute, "#" where !inAttribute: if !starts(i + 1, "_-\\") { return false }
            case "%", "$", "@", "&", "!", "?", "/", "<", "^": if !inAttribute { return false }
            default: break
            }
            i += 1
        }
        return stack.isEmpty && quote == nil
    }

    // MARK: requests

    private enum Parsed { case net(Net), bad(Net), noHide(NoHide) }

    /// Options of request filters, to tell where they start.
    private static let options: Set<String> = ["third-party", "3p", "first-party", "1p", "strict3p", "strict1p", "match-case", "important", "all", "script", "image", "stylesheet", "css",
        "font", "media", "xmlhttprequest", "xhr", "subdocument", "frame", "document", "doc", "websocket", "ping", "beacon", "popup", "popunder", "other", "object",
        "object-subrequest", "domain", "from", "to", "denyallow", "badfilter", "redirect", "redirect-rule", "rewrite", "empty", "mp4", "generichide", "ghide", "elemhide",
        "ehide", "specifichide", "shide", "genericblock", "csp", "removeparam", "queryprune", "replace", "urlskip", "uritransform", "permissions", "header", "method",
        "ipaddress", "top", "cname", "reason", "inline-script", "inline-font", "webrtc", "sitekey", "app", "extension", "jsonprune", "hls", "cookie", "network", "content",
        "jsinject", "urlblock", "stealth", "removeheader", "referrerpolicy"]

    private static let kinds: [String: Kinds] = ["script": .script, "image": .image, "stylesheet": .style, "css": .style, "font": .font, "media": .media,
        "xmlhttprequest": .xhr, "xhr": .xhr, "subdocument": .frame, "frame": .frame, "document": .document, "doc": .document, "websocket": .webSocket,
        "ping": .ping, "beacon": .ping, "popup": .popup, "popunder": .popup, "other": .other, "object": .object, "object-subrequest": .object, "all": .every]

    /// The filter's address part and its options.
    private static func splitOptions(_ body: Bytes) -> (Bytes, Bytes) {
        var from = body.startIndex
        while let i = body[from...].firstIndex(of: UInt8(ascii: "$")) {
            let name = body[(i + 1)...].drop { $0 == UInt8(ascii: "~") }.prefix { $0 != UInt8(ascii: ",") && $0 != UInt8(ascii: "=") }
            if !name.isEmpty, name.allSatisfy({ $0 == UInt8(ascii: "_") }) || options.contains(String(decoding: name, as: UTF8.self)) { return (body[..<i], body[(i + 1)...]) }
            from = i + 1
        }
        return (body, [])
    }

    private static func net(_ line: Bytes) -> Parsed? {
        var n = Net()
        n.exception = line.begins(with: "@@")
        let (text, options) = splitOptions(n.exception ? line.dropFirst(2) : line)
        // Addresses are ASCII by the time they're asked for.
        guard !text.contains(where: { $0 > 127 || $0 == 32 }) else { return nil }
        var notKinds: Kinds = [], bad = false, hide: (generic: Bool, specific: Bool)?
        for o in options.split(separator: UInt8(ascii: ",")) {
            var o = o.trimmed
            if o.isEmpty { continue }
            let not = o.first == UInt8(ascii: "~")
            if not { o.removeFirst() }
            let name = String(decoding: o.prefix { $0 != UInt8(ascii: "=") }, as: UTF8.self), value = o.dropFirst(name.utf8.count + 1)
            if let k = kinds[name] {
                if not { notKinds.formUnion(k) } else { n.kinds.formUnion(k) }
                continue
            }
            switch name {
            case "third-party", "3p": n.thirdParty = !not
            case "first-party", "1p": n.thirdParty = not
            case "strict3p": n.thirdParty = true
            case "match-case": n.matchCase = true
            case "important": n.important = true
            case "badfilter": bad = true
            case "reason": break
            case "domain" where !not, "from" where !not:
                guard let s = Sites(value, by: UInt8(ascii: "|")) else { return nil }
                n.sites = s
            case "to" where !not:
                guard let s = Sites(value, by: UInt8(ascii: "|")) else { return nil }
                n.to = s
            case "denyallow" where !not:
                guard let s = Sites(value, by: UInt8(ascii: "|")) else { return nil }
                n.to.no += s.yes
            case "redirect", "rewrite", "empty", "mp4": n.redirect = value.isEmpty ? name : String(decoding: value, as: UTF8.self)
            case "redirect-rule": (n.redirect, n.redirectOnly) = (String(decoding: value, as: UTF8.self), true)
            case "generichide", "ghide": hide = (true, hide?.specific ?? false)
            case "specifichide", "shide": hide = (hide?.generic ?? false, true)
            case "elemhide", "ehide": hide = (true, true)
            // Anything else changes what the filter means (rewriting, headers, methods…): leave the filter out.
            default: if !name.utf8.allSatisfy({ $0 == UInt8(ascii: "_") }) { return nil }
            }
        }
        n.kinds = (n.kinds.isEmpty ? .usual : n.kinds).subtracting(notKinds)
        let slash = UInt8(ascii: "/")
        if text.count > 2, text.first == slash, text.last == slash {
            guard let r = AdRegex(text.dropFirst().dropLast(), matchCase: n.matchCase) else { return nil }
            n.pattern = .regex(r)
        } else {
            let h = text.dropFirst(2).dropLast()
            if text.begins(with: "||"), text.last == UInt8(ascii: "^"), h.contains(UInt8(ascii: ".")), h.allSatisfy(\.isHost) { n.pattern = .host(h.lowered) } else {
                n.pattern = .text(n.matchCase ? String(decoding: text, as: UTF8.self) : text.lowered)
            }
        }
        if bad { return .bad(n) }
        if let hide { return n.exception ? .noHide(NoHide(net: n, generic: hide.generic, specific: hide.specific)) : nil }
        // An exception for a stand-in only means "block it plainly".
        if n.exception, n.redirect != nil { return nil }
        // A filter that fits every address is only all right when it's limited some other way.
        if !n.exception, n.sites.yes.isEmpty, n.to.yes.isEmpty, n.anyAddress { return nil }
        return .net(n)
    }
}

extension UInt8 {
    var isHost: Bool { isLetterOrDigit || self == UInt8(ascii: ".") || self == UInt8(ascii: "-") || self == UInt8(ascii: "_") }
}

extension ArraySlice<UInt8> {
    var trimmed: Self {
        var s = drop(while: \.isBlank)
        while let c = s.last, c.isBlank { s.removeLast() }
        return s
    }

    var lowered: String { String(decoding: map(\.lower), as: UTF8.self) }
    func begins(with s: StaticString) -> Bool {
        count >= s.utf8CodeUnitCount && s.withUTF8Buffer { u in
            for i in 0..<u.count where self[startIndex + i] != u[i] { return false }
            return true
        }
    }
    func ends(with s: StaticString) -> Bool { count >= s.utf8CodeUnitCount && suffix(s.utf8CodeUnitCount).begins(with: s) }
    func holds(_ s: StaticString) -> Bool {
        let first = s.withUTF8Buffer { $0[0] }
        var from = startIndex
        while let i = self[from...].firstIndex(of: first) {
            if self[i...].begins(with: s) { return true }
            from = i + 1
        }
        return false
    }
    func elementsEqual(_ s: String) -> Bool { elementsEqual(s.utf8) }

    /// Each line without its ending, until `each` says false.
    func eachLine(_ each: (Self) -> Bool) {
        var from = startIndex
        while from < endIndex {
            let end = self[from...].firstIndex(of: 10) ?? endIndex
            let line = self[from..<end]
            guard each(line.last == 13 ? line.dropLast() : line) else { return }
            from = end + 1
        }
    }
}
