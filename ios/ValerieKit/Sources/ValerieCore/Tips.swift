import Foundation

/// What people can give, as App Store Connect knows it. The prices are there, not here: Apple translates them for each country.
public enum Tip {
    public static let small = "dev.valerie.browser.tip.small", medium = "dev.valerie.browser.tip.medium", large = "dev.valerie.browser.tip.large"
    public static let monthly = "dev.valerie.browser.supporter.monthly", yearly = "dev.valerie.browser.supporter.yearly"
    public static let once = [small, medium, large], again = [monthly, yearly]

    /// Apple sells at most this many of one thing at once.
    public static let most = 10

    /// An amount that one purchase can make: a tip, a few times.
    public struct Amount: Sendable, Equatable, Identifiable {
        public var tip: String
        public var times: Int
        public var total: Decimal
        public var id: Decimal { total }
    }

    /// Every amount from the smallest tip to ten of the largest, going up. Apple has no free-form prices, so a custom amount is one of these.
    public static func amounts(_ prices: [(tip: String, price: Decimal)]) -> [Amount] {
        var out: [Amount] = []
        for p in prices.filter({ $0.price > 0 }).sorted(by: { $0.price < $1.price }) {
            for times in 1...most {
                let total = p.price * Decimal(times)
                if total > out.last?.total ?? 0 { out.append(Amount(tip: p.tip, times: times, total: total)) }
            }
        }
        return out
    }
}
