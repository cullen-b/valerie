import Foundation
import Testing
@testable import ValerieCore

/// The cases of src/bangs.rs, so the phone goes where the Mac goes.
@Suite struct BangTests {
    private static let list = try? BangList(zip: Data(contentsOf: repo.appending(path: "ios/ValerieKit/Sources/ValerieUI/Resources/bangs.zip")))
    private static let repo = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../..").standardized

    private func to(_ text: String, _ yaml: String = "search_engine: 'https://duckduckgo.com/?q=%s'") -> String? {
        AppConfig(yaml: yaml).siteSearch.bang(in: text) { Self.list }?.url
    }

    /// That it's the Mac's list is checked in src/bangs.rs: these tests run without the Mac's files.
    @Test func theListIsThere() { #expect((Self.list?.count ?? 0) > 10_000) }

    @Test func aBangGoesStraightToItsSite() {
        #expect(to("!npm left pad") == "https://www.npmjs.com/search?q=left+pad")
        #expect(to("left pad !NPM") == to("!npm left pad"))
        #expect(to("!t3 why is the sky blue?") == "https://www.t3.chat/new?q=why+is+the+sky+blue%3F")
        #expect(to("!ghr t3dotgg/unduck") == "https://github.com/t3dotgg/unduck")
        #expect(to("!cws dark mode") == "https://chromewebstore.google.com/search/dark%20mode")
        #expect(to("!gh") == "https://github.com/")
        #expect(to("!4chan cats") == "https://duckduckgo.com/?q=cats+site%3A4chan.org")
    }

    @Test func otherExclamationMarksAreWords() {
        for t in ["hello world!", "css !important", "what does !g mean", "!", "! make the text bigger", "wow !!", "!= in rust", "next.js", ""] { #expect(to(t, "") == nil, "\(t)") }
    }

    @Test func yoursComeFirstAndCanBeTurnedOff() {
        let own = "bangs: { gh: 'https://git.example.com/find?q=%s', mail: 'https://mail.example.com/', yt: null }\nsite_search: { Notes: { keywords: [notes], url: 'https://notes.example.com/%s' } }"
        #expect(to("!gh a", own) == "https://git.example.com/find?q=a")
        #expect(to("!mail", own) == "https://mail.example.com/")
        #expect(to("!notes a b", own) == "https://notes.example.com/a%20b")
        #expect(to("!yt a", own) == nil)
        #expect(to("!gh a", "command_bar: { bangs: false }") == nil)
    }

    @Test func aSitesNameInFrontSearchesThere() {
        let s = AppConfig.standard.siteSearch
        #expect(s.site(in: "youtube cat videos") == .init(name: "YouTube", words: "cat videos", url: "https://www.youtube.com/results?search_query=cat+videos"))
        for t in ["youtube", "youtube ", "cats youtube", "nothing here"] { #expect(s.site(in: t) == nil, "\(t)") }
        #expect(AppConfig(yaml: "command_bar: { site_search: false }").siteSearch.site(in: "youtube cats") == nil)
        #expect(AppConfig(yaml: "site_search: { YouTube: null }").siteSearch.site(in: "youtube cats") == nil)
    }

    @Test func rowsKeepWhatYouTypedFirst() {
        let s = AppConfig.standard.siteSearch, go = CommandItem(kind: .go(isAddress: false), title: "x", url: ""), tab = CommandItem(kind: .history, title: "y", url: "https://y.example.com/")
        func rows(_ t: String) -> [CommandItem.Kind] { CommandSearch.adding(site: s.site(in: t), ask: s.hit(on: "ChatGPT", t), to: [go, tab], typed: t).map(\.kind) }
        #expect(rows("youtube cats") == [go.kind, .site, .history, .ask])
        #expect(rows("why is the sky blue") == [go.kind, .ask, .history])
        #expect(rows("cats") == [go.kind, .history], "one word is a search")
        #expect(rows("chatgpt write a poem") == [go.kind, .site, .history], "not the same twice")
    }

    @Test func aForgottenSiteLeavesNoVisits() {
        var h = History()
        for u in ["https://www.example.com/a", "https://mail.example.com/", "https://notexample.com/", "https://other.org/?q=example.com"] { h.visit(u, title: "t") }
        h.forget(site: "example.com")
        #expect(Set(h.entries.map(\.url)) == ["https://notexample.com/", "https://other.org/?q=example.com"])
    }

    @Test func aWishStaysAWish() {
        let s = AppConfig.standard.siteSearch, wish = CommandItem(kind: .customize, title: "w", url: ""), go = CommandItem(kind: .go(isAddress: false), title: "x", url: "")
        func rows(_ t: String) -> [CommandItem.Kind] { s.bang(in: t) { Self.list }.map { CommandSearch.rows(for: $0, typed: t, wish: wish, go: go).map(\.kind) } ?? [] }
        #expect(rows("!make the bar smaller") == [.customize, .site, go.kind])
        #expect(rows("!yt cats") == [.site, .customize, go.kind])
    }
}
