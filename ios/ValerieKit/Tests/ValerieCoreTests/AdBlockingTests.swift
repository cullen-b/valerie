import Foundation
import Testing
@testable import ValerieCore

private struct Filters: Decodable {
    struct Rule: Codable { var block, hide, site: String }
    var filters, hosts: [String], rules: [Rule], mine, boxes: String, lists, host_lists: [String]
}

private func lists(_ texts: String...) -> [String] {
    var f = AdFilters(), out: [String] = []
    texts.forEach { f.add($0) }
    f.finish()
    f.rules { out.append($0) }
    return out
}

private func settings(_ yaml: String, _ change: (inout DeviceSettings) -> Void = { _ in }) -> AdSettings {
    var d = DeviceSettings()
    change(&d)
    return AdSettings(AppConfig(yaml: yaml), d)
}

private func place() -> URL { FileManager.default.temporaryDirectory.appending(path: "ads-" + UUID().uuidString) }

/// The phone makes its rules itself, letter for letter the desktop's (`src/ios_compat.rs` holds the desktop to the same file).
@Test func blocksLikeTheDesktop() throws {
    let f = try json(Filters.self, "filters.json")
    #expect(AdFilters.boxes == f.boxes)
    #expect(lists(f.hosts.joined(separator: "\n")) == f.host_lists)
    let e = JSONEncoder()
    e.outputFormatting = .withoutEscapingSlashes
    let c = try AppConfig(yaml: "rules: " + String(decoding: e.encode(f.rules), as: UTF8.self))
    #expect(c.rules.count == f.rules.count)
    #expect(SiteRule.filters(c.rules) == f.mine)
    let made = lists(f.filters.joined(separator: "\n"), f.mine)
    #expect(made.count == f.lists.count)
    for (a, b) in zip(made, f.lists) where a != b {
        for (x, y) in zip(a.components(separatedBy: "},{"), b.components(separatedBy: "},{")) where x != y { Issue.record("phone: \(x)\ndesktop: \(y)"); break }
    }
}

@Test func takesListsFromTheSettingsAndThePhone() {
    let usual = settings("")
    #expect(usual.standard && usual.on && usual.lists.count == 8 && usual.days == 3 && !usual.hasOwn && usual.downloads == .any)
    let own = settings("content_blocking: {lists: [\"http://a.com/l.txt\", \"https://b.com/l.txt\", \"file:///etc/hosts\"]}\nmobile: {ad_list_downloads: wifi}") {
        $0.adListsOff = ["https://b.com/l.txt"]
        $0.adLists = ["https://c.com/l.txt", "https://a.com/l.txt"]
    }
    #expect(own.lists == ["https://a.com/l.txt", "https://c.com/l.txt"] && !own.standard && own.downloads == .wifi)
    #expect(!settings("content_blocking: {enabled: false}").on)
    let oneSite = settings("content_blocking: {enabled: false}") { d in d.choose("x.com") { $0.adBlocking = true } }
    #expect(oneSite.on)
    #expect(settings("rules: [{block: \"||x.com^\"}]").hasOwn && !settings("rules: [{hide: \".x\"}]").hasOwn)
    #expect(settings("mobile: {ad_list_downloads: sometimes}").downloads == .any)
}

@Test func readsAddressesOfLists() {
    for (typed, want) in [(" example.com/list.txt ", "https://example.com/list.txt"), ("http://example.com/a", "https://example.com/a"), ("http://127.0.0.1:80/a", "http://127.0.0.1:80/a"),
                          ("javascript:alert(1)", nil), ("file:///etc/hosts", nil), ("https://me:pw@example.com/a", nil), ("words", nil), ("", nil)] as [(String, String?)] {
        #expect(AdLists.address(typed) == want, "\(typed)")
    }
    #expect(AdLists.title(Data("[Adblock Plus 2.0]\n! Title: My list\n||a.com^".utf8)) == "My list")
    #expect(AdLists.title(Data("# title:   Hosts\r\n0.0.0.0 a.com".utf8)) == "Hosts")
    #expect(AdLists.title(Data("||a.com^".utf8)) == nil)
    #expect(AdLists.looksRight(Data("||a.com^".utf8)))
    for bad in ["", " \n", "<!doctype html>", "\u{FEFF}\n <html>", "a\0b"] { #expect(!AdLists.looksRight(Data(bad.utf8)), "\(bad)") }
}

@Test func knowsWhenListsAreDue() throws {
    var s = AdState(), l = AdState.List()
    #expect(s.isDue("a", days: 3, now: 1_000_000) && s.refreshed(["a"]) == nil)
    (l.at, l.asked) = (1_000_000, 1_000_000)
    s.lists["a"] = l
    #expect(!s.isDue("a", days: 3, now: 1_000_000 + 86400) && s.isDue("a", days: 3, now: 1_000_000 + 3 * 86400) && s.isDue("a", days: 3, now: 900_000))
    #expect(s.refreshed(["a"]) == 1_000_000 && s.refreshed(["a", "b"]) == nil)
    // One that failed waits an hour, and the copy from before stays.
    (l.asked, l.problem) = (2_000_000, "No")
    s.lists["a"] = l
    #expect(!s.isDue("a", days: 3, now: 2_000_100) && s.isDue("a", days: 3, now: 2_003_600) && s.refreshed(["a"]) == 1_000_000)
    // A compile that the system keeps stopping isn't begun for ever, until something changes.
    let begun = ["x", "x", "x", "x", "y"].map { s.begins($0) }
    #expect(begun == [true, true, true, false, true])
    s.ended(.init(from: "y", ids: ["1"]))
    #expect(s.tries == 0 && s.made?.from == "y")
    #expect(try JSONDecoder().decode(AdState.self, from: JSONEncoder().encode(s)) == s)
    #expect(try JSONDecoder().decode(AdState.self, from: Data(#"{"made": 3, "lists": {"a": {"at": 5}}, "new": 1}"#.utf8)).lists["a"]?.at == 5)
}

@Test func writesListsForWebKit() throws {
    let folder = place(), list = place()
    defer { [folder, list].forEach { try? FileManager.default.removeItem(at: $0) } }
    try Data("||ads.example.com^\n/regex[0-9]{2}/\n##.ad\n".utf8).write(to: list)
    let s = settings("rules: [{block: \"||mine.com^\"}, {block: \"@@||ads.example.com^\"}]")
    let ids = try AdLists.write([list], s, to: folder)
    let texts = try ids.map { try String(contentsOf: folder.appending(path: $0), encoding: .utf8) }
    #expect(ids.count == Set(ids).count && texts.first?.contains("mine") == true && texts.dropFirst().joined().contains("regex"))
    for t in texts { #expect((try JSONSerialization.jsonObject(with: Data(t.utf8)) as? [Any])?.isEmpty == false) }
    // The same lists get the same names, so that WebKit needn't compile them again.
    #expect(try AdLists.write([list], s, to: folder) == ids)
    let plain = try AdLists.write([list], s, careful: true, to: folder).map { try String(contentsOf: folder.appending(path: $0), encoding: .utf8) }.joined()
    #expect(plain.contains("ads") && !plain.contains("regex") && !plain.contains("mine"))
    var state = AdState()
    let key = s.key(state)
    state.lists[s.lists[0]] = .init()
    state.lists[s.lists[0]]?.at = 5
    #expect(s.key(state) != key && settings("").key(AdState()) != key)
}

@Test func unpacksWhatCameWithTheApp() throws {
    let folder = place()
    defer { try? FileManager.default.removeItem(at: folder) }
    let packed = try Data(contentsOf: repo.appending(path: "ios/ValerieKit/Sources/ValerieUI/Resources/blocklist.json.zlib"))
    let files = try AdLists.unpack(packed, to: folder)
    let rules = try files.map { try #require(JSONSerialization.jsonObject(with: Data(contentsOf: $0)) as? [[String: Any]]) }
    #expect(rules.map(\.count).reduce(0, +) > 50_000 && rules.allSatisfy { $0.count < 150_000 })
}

/// The settings aren't encrypted in the sync repo, so a selector may not bring styles or a script of its own.
@Test func hidesOnlyWithSelectors() throws {
    func script(_ yaml: String) -> String? { SiteRule.script(AppConfig(yaml: yaml).rules) }
    #expect(script("") == nil && script("rules: [{block: \"||x.com^\"}]") == nil)
    #expect(script("rules: [{hide: \"a { color: red } b\"}, {hide: \"a /* b\"}]") == nil)
    let s = try #require(script("rules: [{hide: \".x[title='\\\"];alert(1)//']\", site: a.com}]"))
    #expect(s.contains(#"[".x[title='\"];alert(1)\/\/']","a.com"]"#) && s.contains("insertRule"))
}

@Test func keepsListsOfThePhone() throws {
    var d = DeviceSettings()
    (d.adLists, d.adListsOff) = (["https://a.com/l"], ["https://b.com/l"])
    let back = try JSONDecoder().decode(DeviceSettings.self, from: JSONEncoder().encode(d))
    #expect(back.adLists == d.adLists && back.adListsOff == d.adListsOff)
}
import Foundation
import Testing
@testable import ValerieCore

private struct Filters: Decodable {
    struct Rule: Codable { var block, hide, site: String }
    var filters, hosts: [String], rules: [Rule], mine, boxes: String, lists, host_lists: [String]
}

private func lists(_ texts: String...) -> [String] {
    var f = AdFilters(), out: [String] = []
    texts.forEach { f.add($0) }
    f.finish()
    f.rules { out.append($0) }
    return out
}

private func settings(_ yaml: String, _ change: (inout DeviceSettings) -> Void = { _ in }) -> AdSettings {
    var d = DeviceSettings()
    change(&d)
    return AdSettings(AppConfig(yaml: yaml), d)
}

private func place() -> URL { FileManager.default.temporaryDirectory.appending(path: "ads-" + UUID().uuidString) }

/// The phone makes its rules itself, letter for letter the desktop's (`src/ios_compat.rs` holds the desktop to the same file).
@Test func blocksLikeTheDesktop() throws {
    let f = try json(Filters.self, "filters.json")
    #expect(AdFilters.boxes == f.boxes)
    #expect(lists(f.hosts.joined(separator: "\n")) == f.host_lists)
    let e = JSONEncoder()
    e.outputFormatting = .withoutEscapingSlashes
    let c = try AppConfig(yaml: "rules: " + String(decoding: e.encode(f.rules), as: UTF8.self))
    #expect(c.rules.count == f.rules.count)
    #expect(SiteRule.filters(c.rules) == f.mine)
    let made = lists(f.filters.joined(separator: "\n"), f.mine)
    #expect(made.count == f.lists.count)
    for (a, b) in zip(made, f.lists) where a != b {
        for (x, y) in zip(a.components(separatedBy: "},{"), b.components(separatedBy: "},{")) where x != y { Issue.record("phone: \(x)\ndesktop: \(y)"); break }
    }
}

@Test func takesListsFromTheSettingsAndThePhone() {
    let usual = settings("")
    #expect(usual.standard && usual.on && usual.lists.count == 8 && usual.days == 3 && !usual.hasOwn && usual.downloads == .any)
    let own = settings("content_blocking: {lists: [\"http://a.com/l.txt\", \"https://b.com/l.txt\", \"file:///etc/hosts\"]}\nmobile: {ad_list_downloads: wifi}") {
        $0.adListsOff = ["https://b.com/l.txt"]
        $0.adLists = ["https://c.com/l.txt", "https://a.com/l.txt"]
    }
    #expect(own.lists == ["https://a.com/l.txt", "https://c.com/l.txt"] && !own.standard && own.downloads == .wifi)
    #expect(!settings("content_blocking: {enabled: false}").on)
    let oneSite = settings("content_blocking: {enabled: false}") { d in d.choose("x.com") { $0.adBlocking = true } }
    #expect(oneSite.on)
    #expect(settings("rules: [{block: \"||x.com^\"}]").hasOwn && !settings("rules: [{hide: \".x\"}]").hasOwn)
    #expect(settings("mobile: {ad_list_downloads: sometimes}").downloads == .any)
}

@Test func readsAddressesOfLists() {
    for (typed, want) in [(" example.com/list.txt ", "https://example.com/list.txt"), ("http://example.com/a", "https://example.com/a"), ("http://127.0.0.1:80/a", "http://127.0.0.1:80/a"),
                          ("javascript:alert(1)", nil), ("file:///etc/hosts", nil), ("https://me:pw@example.com/a", nil), ("words", nil), ("", nil)] as [(String, String?)] {
        #expect(AdLists.address(typed) == want, "\(typed)")
    }
    #expect(AdLists.title(Data("[Adblock Plus 2.0]\n! Title: My list\n||a.com^".utf8)) == "My list")
    #expect(AdLists.title(Data("# title:   Hosts\r\n0.0.0.0 a.com".utf8)) == "Hosts")
    #expect(AdLists.title(Data("||a.com^".utf8)) == nil)
    #expect(AdLists.looksRight(Data("||a.com^".utf8)))
    for bad in ["", " \n", "<!doctype html>", "\u{FEFF}\n <html>", "a\0b"] { #expect(!AdLists.looksRight(Data(bad.utf8)), "\(bad)") }
}

@Test func knowsWhenListsAreDue() throws {
    var s = AdState(), l = AdState.List()
    #expect(s.isDue("a", days: 3, now: 1_000_000) && s.refreshed(["a"]) == nil)
    (l.at, l.asked) = (1_000_000, 1_000_000)
    s.lists["a"] = l
    #expect(!s.isDue("a", days: 3, now: 1_000_000 + 86400) && s.isDue("a", days: 3, now: 1_000_000 + 3 * 86400) && s.isDue("a", days: 3, now: 900_000))
    #expect(s.refreshed(["a"]) == 1_000_000 && s.refreshed(["a", "b"]) == nil)
    // One that failed waits an hour, and the copy from before stays.
    (l.asked, l.problem) = (2_000_000, "No")
    s.lists["a"] = l
    #expect(!s.isDue("a", days: 3, now: 2_000_100) && s.isDue("a", days: 3, now: 2_003_600) && s.refreshed(["a"]) == 1_000_000)
    // A compile that the system keeps stopping isn't begun for ever, until something changes.
    let begun = ["x", "x", "x", "x", "y"].map { s.begins($0) }
    #expect(begun == [true, true, true, false, true])
    s.ended(.init(from: "y", ids: ["1"]))
    #expect(s.tries == 0 && s.made?.from == "y")
    #expect(try JSONDecoder().decode(AdState.self, from: JSONEncoder().encode(s)) == s)
    #expect(try JSONDecoder().decode(AdState.self, from: Data(#"{"made": 3, "lists": {"a": {"at": 5}}, "new": 1}"#.utf8)).lists["a"]?.at == 5)
}

@Test func writesListsForWebKit() throws {
    let folder = place(), list = place()
    defer { [folder, list].forEach { try? FileManager.default.removeItem(at: $0) } }
    try Data("||ads.example.com^\n/regex[0-9]{2}/\n##.ad\n".utf8).write(to: list)
    let s = settings("rules: [{block: \"||mine.com^\"}, {block: \"@@||ads.example.com^\"}]")
    let ids = try AdLists.write([list], s, to: folder)
    let texts = try ids.map { try String(contentsOf: folder.appending(path: $0), encoding: .utf8) }
    #expect(ids.count == Set(ids).count && texts.first?.contains("mine") == true && texts.dropFirst().joined().contains("regex"))
    for t in texts { #expect((try JSONSerialization.jsonObject(with: Data(t.utf8)) as? [Any])?.isEmpty == false) }
    // The same lists get the same names, so that WebKit needn't compile them again.
    #expect(try AdLists.write([list], s, to: folder) == ids)
    let plain = try AdLists.write([list], s, careful: true, to: folder).map { try String(contentsOf: folder.appending(path: $0), encoding: .utf8) }.joined()
    #expect(plain.contains("ads") && !plain.contains("regex") && !plain.contains("mine"))
    var state = AdState()
    let key = s.key(state)
    state.lists[s.lists[0]] = .init()
    state.lists[s.lists[0]]?.at = 5
    #expect(s.key(state) != key && settings("").key(AdState()) != key)
}

@Test func unpacksWhatCameWithTheApp() throws {
    let folder = place()
    defer { try? FileManager.default.removeItem(at: folder) }
    let packed = try Data(contentsOf: repo.appending(path: "ios/ValerieKit/Sources/ValerieUI/Resources/blocklist.json.zlib"))
    let files = try AdLists.unpack(packed, to: folder)
    let rules = try files.map { try #require(JSONSerialization.jsonObject(with: Data(contentsOf: $0)) as? [[String: Any]]) }
    #expect(rules.map(\.count).reduce(0, +) > 50_000 && rules.allSatisfy { $0.count < 150_000 })
}

/// The settings aren't encrypted in the sync repo, so a selector may not bring styles or a script of its own.
@Test func hidesOnlyWithSelectors() throws {
    func script(_ yaml: String) -> String? { SiteRule.script(AppConfig(yaml: yaml).rules) }
    #expect(script("") == nil && script("rules: [{block: \"||x.com^\"}]") == nil)
    #expect(script("rules: [{hide: \"a { color: red } b\"}, {hide: \"a /* b\"}]") == nil)
    let s = try #require(script("rules: [{hide: \".x[title='\\\"];alert(1)//']\", site: a.com}]"))
    #expect(s.contains(#"[".x[title='\"];alert(1)\/\/']","a.com"]"#) && s.contains("insertRule"))
}

@Test func keepsListsOfThePhone() throws {
    var d = DeviceSettings()
    (d.adLists, d.adListsOff) = (["https://a.com/l"], ["https://b.com/l"])
    let back = try JSONDecoder().decode(DeviceSettings.self, from: JSONEncoder().encode(d))
    #expect(back.adLists == d.adLists && back.adListsOff == d.adListsOff)
}
