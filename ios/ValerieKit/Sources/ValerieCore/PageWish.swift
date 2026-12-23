import Foundation

/// What you want left of a page's list, in your words: "only with a washer", "hide AI news", "no studios under $2,000".
public struct PageWish: Sendable, Equatable {
    public struct Price: Sendable, Equatable {
        public var limit: Double
        public var over: Bool
        /// "Up to" and "at least" include the price itself.
        public var including: Bool
        public func fits(_ p: Double) -> Bool { p == limit ? including : (p > limit) == over }
    }

    /// The items that fit go, instead of the others.
    public private(set) var hides = false
    /// What the model has to judge; empty when the price says it all.
    public private(set) var topic: String
    public private(set) var price: Price?

    /// `priced`: the page's items have prices, so "under 50" means one.
    public init(_ typed: String, priced: Bool) {
        var t = typed.trimmingCharacters(in: .whitespacesAndNewlines.union(.init(charactersIn: ".!?\"“”")))
        func take(_ words: [String]) -> Bool {
            guard let w = words.first(where: { t.lowercased().hasPrefix($0 + " ") }) else { return false }
            t = String(t.dropFirst(w.count)).trimmingCharacters(in: .whitespaces)
            return true
        }
        if !take(["filter this page to", "filter this page", "filter to", "filter for"]), !t.lowercased().hasPrefix("filter out ") { _ = take(["filter"]) }
        if take(["filter out", "hide", "remove", "nothing about", "nothing with", "no", "without", "not"]) {
            hides = true
            _ = take(["everything", "anything", "all", "any"])
        } else {
            _ = take(["show me only", "show only", "only show", "show me", "show", "only", "just", "keep"])
        }
        topic = t
        guard priced, let m = try? Self.pattern.firstMatch(in: t), let n = Double(m.3.filter { $0 != "," }) else { return }
        let word = m.1.lowercased()
        price = Price(limit: n * (m.4 == nil ? 1 : 1000), over: ["over", "above", "more than", "at least"].contains(word), including: ["up to", "at most", "at least", "max"].contains(word))
        t.removeSubrange(m.range)
        let joins: Set = ["and", "but", "for", "with", ""]
        var left = t.split(separator: " ").map(String.init)
        while let l = left.last, joins.contains(l.trimmingCharacters(in: .punctuationCharacters).lowercased()) { left.removeLast() }
        while let f = left.first, ["and", "but", ""].contains(f.trimmingCharacters(in: .punctuationCharacters).lowercased()) { left.removeFirst() }
        topic = left.joined(separator: " ").trimmingCharacters(in: .init(charactersIn: " ,"))
        // "Things under $50" is about the price alone.
        if ["things", "items", "stuff", "ones", "anything", "everything", "listings", "results"].contains(topic.lowercased()) { topic = "" }
    }

    /// An amount of money, not a distance or a size: it has a sign or a currency's name, or nothing more follows.
    private static var pattern: Regex<(Substring, Substring, Substring?, Substring, Substring?, Substring?)> {
        /(?i)\b(under|below|less than|cheaper than|up to|at most|max|over|above|more than|at least)\s+(?:([$€£])\s?(?=\d)|(?=[\d,.]+k?\s*(?:$|,|and\b|dollars|bucks|euros?\b|pounds)))(\d[\d,]*(?:\.\d+)?)(k)?\b(?:\s*(dollars|bucks|euros?|pounds))?/
    }

    /// Whether the price leaves the item to the model to judge.
    public func needsModel(_ words: String) -> Bool { !topic.isEmpty && price.flatMap { p in Self.price(in: words).map(p.fits) } != false }

    /// The first price in an item's words.
    public static func price(in words: String) -> Double? {
        guard let m = try? /[$€£]\s?(\d[\d,]*(?:\.\d+)?)/.firstMatch(in: words) else { return nil }
        return Double(m.1.filter { $0 != "," })
    }

    /// Whether an item stays. `fits` is the model's answer about the topic, nil when it has none: what's uncertain stays.
    public func keeps(_ words: String, fits: Bool?) -> Bool {
        var all: [Bool?] = topic.isEmpty ? [] : [fits]
        if let price { all.append(Self.price(in: words).map(price.fits)) }
        if all.contains(false) { return hides }
        return all.contains(nil) || !hides
    }
}
