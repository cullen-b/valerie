import Foundation
import Testing
@testable import ValerieCore

@Suite struct TopHitTests {
    private let search = CommandSearch([
        CommandItem(kind: .tab(1), title: "Reddit tips", url: "https://tips.example.com/"),
        CommandItem(kind: .saved(2), title: "r/all", url: "https://www.reddit.com/"),
        CommandItem(kind: .saved(3), title: "Inbox (3)", url: "https://mail.google.com/"),
        CommandItem(kind: .saved(4), title: "WebKit on GitHub", url: "https://github.com/WebKit/WebKit"),
        CommandItem(kind: .history, title: "", url: "https://news.example.com/", visits: 9),
        CommandItem(kind: .history, title: "", url: "https://www.nature.com/", visits: 2),
    ])

    @Test func completesWhatYouSaved() {
        let r = search.topHit(for: "red")!
        #expect(r.rest == "dit.com" && r.item.kind == .saved(2))
        #expect(search.topHit(for: "Red")?.rest == "dit.com", "what you typed keeps its own letters")
        #expect(search.topHit(for: "r")?.rest == "eddit.com")
        #expect(search.topHit(for: "mail")?.rest == ".google.com")
        #expect(search.topHit(for: "reddit.com")?.rest == "")
    }

    /// A search that only starts like a site's name stays a search, and so does anything else you type in full.
    @Test func leavesTheRestAlone() {
        for t in ["", " ", "reddit tips", "redx", "reddit.com/r/swift", "https://red", "git", "na", "nature"] { #expect(search.topHit(for: t) == nil, "\(t)") }
    }

    @Test func aPageDeepInASiteGoesByItsTitle() {
        #expect(search.topHit(for: "web")?.item.kind == .saved(4))
        #expect(search.topHit(for: "we") == nil)
    }

    @Test func oftenVisitedFrontPagesToo() {
        #expect(search.topHit(for: "ne")?.item.url == "https://news.example.com/" && search.topHit(for: "n") == nil)
    }

    @Test func savedComesFirst() {
        #expect(search.results(for: "reddit").dropFirst().first?.kind == .saved(2))
        let items = [CommandItem(kind: .tab(1), title: "Swift forums", url: "https://forums.example.com/"), CommandItem(kind: .saved(2), title: "Docs", url: "https://swift.example.com/")]
        #expect(CommandSearch(items).results(for: "swift")[1].kind == .saved(2))
        #expect(CommandSearch(items, savedFirst: false).results(for: "swift")[1].kind == .tab(1))
        #expect(CommandSearch(items).results(for: "", skipping: ["https://swift.example.com/"]).map(\.kind) == [.tab(1)])
    }

    @Test func tilesUnderAFinger() {
        let grid = CGRect(x: 20, y: 100, width: 300, height: 200)
        func slot(_ x: CGFloat, _ y: CGFloat, _ n: Int = 5, mirrored: Bool = false) -> Int? { BrowserState.tileSlot(at: CGPoint(x: x, y: y), in: grid, columns: 3, count: n, mirrored: mirrored) }
        #expect(slot(30, 110) == 0 && slot(310, 110) == 2 && slot(30, 290) == 3 && slot(310, 290) == 4, "past the last one counts as the last")
        #expect(slot(0, 110) == 0 && slot(30, 110, mirrored: true) == 2)
        #expect(slot(30, 400) == nil && slot(30, 10) == nil && slot(30, 110, 0) == nil)
    }

    @Test func savedTabsHaveNames() {
        var t = Tab(id: 1, url: "https://www.youtube.com/", title: "(2) YouTube")
        #expect(t.savedName == "YouTube")
        t.url = "https://swift.org/blog/"; t.title = "Blog"
        #expect(t.savedName == "Blog")
        t.pinnedURL = "https://swift.org/install/"
        #expect(t.savedName == "Swift", "the title belongs to another page now")
        t.customTitle = "Mine"
        #expect(t.savedName == "Mine")
    }

    @Test func savedSitesByTheFieldGiveWay() {
        func rows(_ room: Double, _ actions: Bool = false) -> Int { CommandSearch.tileRows(room: room, actions: actions) }
        // An upright iPhone, the closed and open Duo, and an iPhone on its side.
        #expect(rows(462) == 2 && rows(365) == 1 && rows(403) == 1 && rows(170) == 1)
        #expect(rows(462, true) == 1 && rows(170, true) == 0 && rows(0) == 0)
    }

    @Test func thereIsAlwaysRoomToTapOut() {
        for room in [300.0, 365, 403, 462, 503, 900] { #expect(CommandSearch.tapOut(room: room) >= max(52, room * 0.2)) }
        #expect(CommandSearch.tapOut(room: 170) == 12)
        #expect(AppConfig.standard.mobile.searchCloseButton)
        #expect(!AppConfig(yaml: "mobile: {search: {close_button: false}}").mobile.searchCloseButton)
    }

    @Test func theFieldIsByTheKeyboard() {
        #expect(AppConfig.standard.mobile.searchFieldLow)
        #expect(!AppConfig(yaml: "mobile: {search: {field: top}}").mobile.searchFieldLow)
    }

    @Test func startPageButtonsAreOneSettingAway() {
        #expect(!AppConfig.standard.mobile.spaceButtons)
        #expect(AppConfig(yaml: "mobile: {space: {buttons: true}}").mobile.spaceButtons)
    }

    /// What a phone with a long history does on every key.
    @Test func quickWithALongHistory() {
        let words = ["swift", "garden", "kyoto", "mail", "recipe", "train", "weather", "news", "bread", "river"]
        let items = (0..<2000).map { CommandItem(kind: .history, title: "\(words[$0 % 10].capitalized) \(words[$0 / 10 % 10]) number \($0)", url: "https://\(words[$0 % 7]).example\($0 % 90).com/\(words[$0 / 3 % 10])/\($0)", visits: $0 % 12) }
        let clock = ContinuousClock(), s = CommandSearch(items)
        let t = clock.measure { for q in ["g", "ga", "gar", "gard", "garde", "garden", "garden k", "garden ky", "garden kyo", "garden kyot"] { _ = (s.results(for: q, limit: 14), s.topHit(for: q)) } }
        print("SPEED ten keys against 2000 pages: \(t)")
        #expect(t < .seconds(5))
    }
}
