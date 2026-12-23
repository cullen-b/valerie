/// The regular expressions that filter lists use, written as the simpler ones that WebKit's content rules take (no choices, no
/// counts, no \d). The same as `src/filter_regex.rs` on the desktop, which also matches with them. Look-arounds aren't read at all.
struct AdRegex: Hashable, Sendable {
    /// Characters an item takes, one bit each (ASCII only: addresses are).
    struct Chars: Hashable, Sendable {
        var low: UInt64 = 0, high: UInt64 = 0
        static let any = ~Chars()
        static let digit = Chars("0"..."9"), word = digit | Chars("a"..."z") | Chars("A"..."Z") | Chars("_"), space = Chars(" ") | Chars("\t") | Chars("\n") | Chars("\r")

        init() {}
        init(_ c: UInt8) { if c < 64 { low = 1 << UInt64(c) } else { high = 1 << UInt64(c & 63) } }
        init(_ c: Unicode.Scalar) { self.init(UInt8(ascii: c)) }
        init(_ r: ClosedRange<Unicode.Scalar>) { for c in UInt8(ascii: r.lowerBound)...UInt8(ascii: r.upperBound) { self = self | Chars(c) } }
        static func | (a: Chars, b: Chars) -> Chars { var o = Chars(); (o.low, o.high) = (a.low | b.low, a.high | b.high); return o }
        static prefix func ~ (a: Chars) -> Chars { var o = Chars(); (o.low, o.high) = (~a.low, ~a.high); return o }
        func has(_ c: UInt8) -> Bool { (c < 64 ? low >> UInt64(c) : high >> UInt64(c & 63)) & 1 == 1 }
        var count: Int { low.nonzeroBitCount + high.nonzeroBitCount }
    }

    indirect enum Item: Hashable, Sendable { case one(Chars), group([[Node]]), start, end }
    struct Node: Hashable, Sendable {
        var item: Item
        var min: Int
        var max: Int?
    }

    var choices: [[Node]]

    /// nil for anything beyond plain characters, sets, groups, choices, counts and anchors.
    init?(_ source: ArraySlice<UInt8>, matchCase: Bool) {
        var p = Parser(s: Array(source), fold: !matchCase)
        guard let c = p.choices(), p.i == p.s.count else { return nil }
        choices = c
    }

    /// The same expression in WebKit's words, as several when it holds choices. nil if WebKit can't say it.
    var forWebKit: [String]? {
        var out: [String] = []
        for c in choices {
            guard let ways = Self.write(c, most: 24) else { return nil }
            for (whole, fixed) in ways {
                // WebKit takes "^" only first and "$" only last, and nothing that fits an empty address.
                var inner = Array(whole.utf8)[...]
                if inner.first == UInt8(ascii: "^") { inner.removeFirst() }
                if inner.last == UInt8(ascii: "$"), inner.dropLast().last != UInt8(ascii: "\\") { inner.removeLast() }
                let bare = String(decoding: inner, as: UTF8.self).replacing("\\^", with: "").replacing("\\$", with: "").replacing("[^", with: "[")
                guard fixed, !bare.contains("^"), !bare.contains("$"), whole.utf8.count <= 600 else { return nil }
                out.append(whole)
            }
        }
        return out.count <= 24 ? out : nil
    }

    private struct Parser {
        let s: [UInt8]
        let fold: Bool
        var i = 0
        var depth = 0
        init(s: [UInt8], fold: Bool) { (self.s, self.fold) = (s, fold) }

        func at(_ n: Int) -> UInt8? { n < s.count ? s[n] : nil }
        func next(is c: Unicode.Scalar) -> Bool { at(i) == UInt8(ascii: c) }

        mutating func choices() -> [[Node]]? {
            depth += 1
            if depth > 12 { return nil }
            var all: [[Node]] = [[]]
            while let c = at(i), c != UInt8(ascii: ")") {
                if c == UInt8(ascii: "|") {
                    i += 1
                    all.append([])
                    continue
                }
                guard let item = item(), let (min, max) = count() else { return nil }
                if item == .start || item == .end, min != 1 || max != 1 { return nil }
                all[all.count - 1].append(Node(item: item, min: min, max: max))
            }
            depth -= 1
            return all
        }

        mutating func item() -> Item? {
            let c = s[i]
            i += 1
            switch Unicode.Scalar(c) {
            case "^": return .start
            case "$": return .end
            case ".": return .one(.any)
            case "(":
                if next(is: "?") {
                    guard at(i + 1) == UInt8(ascii: ":") else { return nil }
                    i += 2
                }
                guard let inner = choices(), next(is: ")") else { return nil }
                i += 1
                return .group(inner)
            case "[": return set().map(Item.one)
            case "\\": return escape().map(Item.one)
            case "*", "+", "?", "{": return nil
            default: return c < 128 ? .one(letter(c)) : nil
            }
        }

        func letter(_ c: UInt8) -> Chars { fold ? Chars(c.lower) | Chars(c.upper) : Chars(c) }

        mutating func escape() -> Chars? {
            guard let c = at(i) else { return nil }
            i += 1
            switch Unicode.Scalar(c) {
            case "d": return .digit
            case "D": return ~.digit
            case "w": return .word
            case "W": return ~.word
            case "s": return .space
            case "S": return ~.space
            case "x":
                guard i + 2 <= s.count, let n = UInt8(String(decoding: s[i..<i + 2], as: UTF8.self), radix: 16), n < 128 else { return nil }
                i += 2
                return letter(n)
            // \b, \1, \u… and the rest say something else.
            default: return c.isLetterOrDigit || c > 127 ? nil : Chars(c)
            }
        }

        mutating func set() -> Chars? {
            let not = next(is: "^")
            if not { i += 1 }
            var out = Chars()
            while true {
                guard var one = at(i) else { return nil }
                i += 1
                if one == UInt8(ascii: "]") { break }
                if one == UInt8(ascii: "\\") {
                    guard let e = escape() else { return nil }
                    out = out | e
                    if e.count > 2 { continue }
                    one = s[i - 1]
                }
                guard one < 128 else { return nil }
                if next(is: "-"), let n = at(i + 1), n != UInt8(ascii: "]") {
                    var end = n
                    i += 2
                    if end == UInt8(ascii: "\\") {
                        guard let e = at(i) else { return nil }
                        end = e
                        i += 1
                    }
                    guard end >= one, end < 128 else { return nil }
                    for x in one...end { out = out | letter(x) }
                } else {
                    out = out | letter(one)
                }
            }
            return not ? ~out : out
        }

        mutating func count() -> (Int, Int?)? {
            let c: (Int, Int?)
            switch at(i).map(Unicode.Scalar.init) {
            case "*": c = (0, nil)
            case "+": c = (1, nil)
            case "?": c = (0, 1)
            case "{":
                guard let end = s[i...].firstIndex(of: UInt8(ascii: "}")) else { return nil }
                let parts = s[(i + 1)..<end].split(separator: UInt8(ascii: ","), maxSplits: 1, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
                i = end
                guard let a = UInt32(parts[0]) else { return nil }
                if parts.count == 1 { c = (Int(a), Int(a)) } else if parts[1].isEmpty { c = (Int(a), nil) } else {
                    guard let b = UInt32(parts[1]) else { return nil }
                    c = (Int(a), Int(b))
                }
            default: return (1, 1)
            }
            i += 1
            // Lazy counts fit the same addresses.
            if next(is: "?") { i += 1 }
            return c
        }
    }

    /// Every way of writing a sequence without choices, each with whether it always takes at least one character.
    private static func write(_ nodes: [Node], most: Int) -> [(String, Bool)]? {
        var all = [("", false)]
        for node in nodes {
            // How it can be written once, and whether that takes a character.
            var once: [(String, Bool)] = []
            switch node.item {
            case .start: once = [("^", false)]
            case .end: once = [("$", false)]
            case .one(let c):
                guard let s = write(c) else { return nil }
                once = [(s, true)]
            case .group(let choices):
                for c in choices {
                    guard let ways = write(c, most: most) else { return nil }
                    once += ways.map { ($0.0.isEmpty ? "" : "(\($0.0))", $0.1) }
                }
            }
            let ways: [(String, Bool)]
            switch (node.min, node.max) {
            case (1, 1): ways = once
            case (0, 1): ways = once + [("", false)]
            case (let min, let max):
                // A choice that repeats can't be written out.
                guard once.count == 1, !once[0].0.isEmpty, max ?? 0 <= 40, min <= 40 else { return nil }
                let one = once[0].0
                var s = String(repeating: one, count: min)
                if let max {
                    guard max >= min else { return nil }
                    s += String(repeating: one + "?", count: max - min)
                } else {
                    s = min > 0 ? String(repeating: one, count: min - 1) + one + "+" : one + "*"
                }
                ways = [(s, once[0].1 && min > 0)]
            }
            if all.count * ways.count > most { return nil }
            all = all.flatMap { a in ways.map { (a.0 + $0.0, a.1 || $0.1) } }
        }
        return all
    }

    private static func write(_ set: Chars) -> String? {
        if set == .any { return "." }
        func shown(_ c: UInt8, _ special: String) -> String { (special.utf8.contains(c) ? "\\" : "") + String(Unicode.Scalar(c)) }
        func prints(_ c: UInt8) -> Bool { (33...126).contains(c) }
        var list = (0..<128).filter(set.has)
        if list.isEmpty { return nil }
        if list.count == 1, prints(list[0]) { return shown(list[0], "\\^$.*+?()[]{}|") }
        // A letter in both cases is written once: WebKit folds the case itself unless told not to.
        if list.count == 2, list[0].lower != list[0], list[0].lower == list[1] { return shown(list[1], "") }
        let not = list.count > 64
        if not { list = (1..<128).filter { !set.has($0) } }
        var out = not ? "[^" : "[", i = 0
        while i < list.count {
            var j = i
            while j + 1 < list.count, list[j + 1] == list[j] + 1 { j += 1 }
            guard prints(list[i]), prints(list[j]) else { return nil }
            out += shown(list[i], "\\]^-[")
            if j > i + 1 { out += "-" }
            if j > i { out += shown(list[j], "\\]^-[") }
            i = j + 1
        }
        return out + "]"
    }
}

extension UInt8 {
    var lower: UInt8 { (65...90).contains(self) ? self + 32 : self }
    var upper: UInt8 { (97...122).contains(self) ? self - 32 : self }
    var isLetter: Bool { (97...122).contains(self) || (65...90).contains(self) }
    var isLetterOrDigit: Bool { isLetter || (48...57).contains(self) }
    var isBlank: Bool { self == 32 || (9...13).contains(self) }
}
