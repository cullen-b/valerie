import Foundation

/// Facts that a model read off a page: what it gets to read, and which of its answers count.
public enum PageFacts {
    /// What pages can be about, and the facts to compare then. The model picks the kind; left to name facts itself, it makes some up.
    public static let kinds: [(name: String, facts: [String])] = [
        ("product in a shop, such as clothes or gear", ["Price", "Size", "Weight", "Material", "Rating"]),
        ("electronic device", ["Price", "Screen", "Storage", "Battery", "Weight"]),
        ("home to rent or buy", ["Price", "Bedrooms", "Bathrooms", "Square feet", "Pets", "Laundry"]),
        ("hotel or place to stay", ["Price per night", "Rating", "Location", "Breakfast", "Cancellation"]),
        ("flight or trip", ["Price", "Departure", "Arrival", "Stops", "Bags"]),
        ("car", ["Price", "Year", "Mileage", "Fuel", "Transmission"]),
        ("job", ["Pay", "Location", "Remote", "Experience", "Hours"]),
        ("recipe", ["Total time", "Servings", "Calories", "Main ingredient", "Rating"]),
        ("restaurant", ["Price range", "Rating", "Kind of food", "Hours", "Location"]),
        ("event", ["Date", "Time", "Location", "Price"]),
        ("subscription or service", ["Price", "Free trial", "Limits", "Cancellation"]),
        ("something else", ["Name", "Date", "Price", "Location"]),
    ]

    /// The kind that the model named, whatever it wrote around it; "something else" when it's none of them.
    public static func kind(named answer: String) -> Int {
        let words = answer.lowercased().split { !$0.isLetter }
        return kinds.firstIndex { k in words.contains { k.name.hasPrefix($0 + " ") || k.name == $0 } } ?? kinds.count - 1
    }

    /// The first lines of a page and those that could hold a fact, so that a long page fits.
    public static func relevant(_ text: String, names: [String], limit: Int = 11_000) -> String {
        let lines = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let stems = Set(names.flatMap { $0.lowercased().split { !$0.isLetter }.filter { $0.count > 2 }.map { String($0.prefix(5)) } })
        var keep = Set(lines.indices.prefix(12))
        for (i, l) in lines.enumerated() {
            let low = l.lowercased()
            guard low.contains(where: { "$€£".contains($0) }) || stems.contains(where: low.contains) else { continue }
            keep.formUnion(i...min(i + 2, lines.count - 1))
        }
        var out = ""
        for i in keep.sorted() {
            let l = lines[i].prefix(260)
            if out.count + l.count > limit { break }
            out += l + "\n"
        }
        return out
    }

    /// The answer, if the page really says so: its numbers have to be there, and most of its words when it has none.
    public static func checked(_ answer: String, on page: String) -> String? {
        let a = answer.trimmingCharacters(in: .whitespacesAndNewlines), low = a.lowercased()
        guard !a.isEmpty, a.count <= 90, !["not stated", "not specified", "none", "nil", "null", "n/a", "unknown", "-"].contains(low) else { return nil }
        func numbers(_ s: String) -> Set<Substring> { Set(s.replacing(/(\d),(?=\d{3})/) { "\($0.1)" }.matches(of: /\d+(?:\.\d+)?/).map { $0.0 }.map { Substring(String($0)) }) }
        let mine = numbers(a)
        if !mine.isEmpty { return mine.isSubset(of: numbers(page)) ? a : nil }
        let text = page.lowercased(), words = low.split { !$0.isLetter }.filter { $0.count > 2 }
        return words.count(where: { text.contains($0) }) * 2 > words.count ? a : nil
    }

    /// Names that you typed yourself, "weight, price and doors", or none.
    public static func names(_ typed: String) -> [String] {
        var seen = Set<String>()
        return typed.replacing(/(?i)\s+and\s+/, with: ",").split { ",;\n".contains($0) }.map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }.prefix(8).map { $0.prefix(1).uppercased() + $0.dropFirst().prefix(40) }
    }
}
