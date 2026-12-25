import Foundation
import Testing
@testable import ValerieCore

@Suite struct WebToolTests {
    @Test func sharedSettingsForWebsites() {
        let c = AppConfig(yaml: """
        pages: { dark_mode: always, dark_fallback: invert }
        privacy: { cookie_banners: off }
        reader_view: { theme: sepia, font_size: 99 }
        sites:
          example.com: { dark_mode: off, ad_blocking: false }
          news.example.com: { dark_mode: always, cookie_banners: hide }
        """).web
        #expect(c.dark == .always && c.flipsLight && c.cookies == .off)
        #expect(c.reader.theme == .sepia && c.reader.size == 40 && c.reader.font == .serif)
        #expect(c.site("www.example.com").dark == false && c.site("example.com").adBlocking == false)
        #expect(c.site("m.news.example.com") == .init(dark: true, adBlocking: false, cookies: .hide))
        #expect(c.site("notexample.com") == .init())
        #expect(AppConfig.standard.web.cookies == .reject && AppConfig.standard.web.dark == .off)
        #expect(AppConfig.standard.web.translated("https://a.com/x?y=1") == "https://translate.google.com/translate?sl=auto&tl=en&u=https%3A%2F%2Fa.com%2Fx%3Fy%3D1")
        #expect(AppConfig.standard.web.translated("about:blank") == nil)
    }

    @Test func pageToolsKeepYourOrder() {
        #expect(AppConfig.standard.mobile.pageTools == MobileConfig.PageTool.allCases)
        #expect(AppConfig(yaml: "mobile: { page_tools: [print, nonsense, reader], text_size: 900 }").mobile.pageTools == [.print, .reader])
        #expect(AppConfig(yaml: "mobile: { page_tools: [] }").mobile.pageTools.isEmpty)
        #expect(AppConfig(yaml: "mobile: { text_size: 900 }").mobile.textSize == 300)
    }

    @Test func choicesForASite() throws {
        var d = DeviceSettings()
        d.choose("a.com") { $0.textSize = 120 }
        d.choose("a.com") { $0.dark = true }
        #expect(try JSONDecoder().decode(DeviceSettings.self, from: JSONEncoder().encode(d)).sites == ["a.com": SiteChoice(textSize: 120, dark: true)])
        d.choose("a.com") { $0 = SiteChoice() }
        #expect(d.sites.isEmpty)
    }

    @Test func articlesCantBringCode() {
        let a = Article(url: "https://a.com/x", title: "<script>1</script>", blocks: [
            .init(kind: "p", text: "One & <b>two</b>"), .init(kind: "li", text: "a"), .init(kind: "li", text: "b"), .init(kind: "h2", text: "Next"),
            .init(kind: "img", text: "https://a.com/\"onerror=\"x.png", alt: "\"><script>"), .init(kind: "img", text: "javascript:1"), .init(kind: "script", text: "x"),
        ])
        let h = a.html(ReaderStyle(), dark: false)
        #expect(!h.contains("columns: 2") && a.html(ReaderStyle(), dark: false, book: true).contains("columns: 2"))
        #expect(!h.contains("<script") && !h.contains("\"onerror") && !h.contains("javascript:") && h.contains("One &amp; &lt;b&gt;two"))
        #expect(h.contains("<ul><li>a</li><li>b</li></ul><h2>Next</h2>") && h.contains("default-src 'none'"))
        #expect(a.minutes == 1)
    }

    @Test func readingListKeepsOneOfEach() {
        var r = ReadingList()
        #expect(r.add(.init(id: "1", url: "https://a.com", title: "A", added: 1)).isEmpty)
        r.mark("1", read: true)
        #expect(r.add(.init(id: "2", url: "https://b.com", title: "B", added: 2)).isEmpty)
        #expect(r.add(.init(id: "3", url: "https://a.com", title: "A", added: 3)) == ["reading-1.json"])
        #expect(r.items.map(\.id) == ["3", "2"] && !r.items[0].read)
        #expect(r.remove("2") == ["reading-2.json"] && r.items.count == 1)
    }

    @Test func historyByDay() {
        var h = History()
        let day = 86400, cal = { var c = Calendar(identifier: .gregorian); c.timeZone = .gmt; return c }()
        h.visit("https://a.com/one", title: "One", now: 10 * day + 100)
        h.visit("https://b.com", title: "Two", now: 11 * day + 100)
        h.visit("https://a.com/three", title: "Three", now: 11 * day + 200)
        #expect(h.days(calendar: cal).map { $0.entries.map(\.title) } == [["Three", "Two"], ["One"]])
        #expect(h.days(matching: "A.COM one", calendar: cal).map { $0.entries.map(\.title) } == [["One"]])
        h.remove("https://b.com")
        h.clear(since: 11 * day + 150)
        #expect(h.entries.map(\.title) == ["One"])
    }

    @Test func trackingAndSharedHosts() {
        let p = ["utm_*"]
        #expect(Routing.stripTracking("https://a.com/x?a&utm_source=t&b=c%20d&sig=a%2Bb#z", params: p) == "https://a.com/x?a&b=c%20d&sig=a%2Bb#z")
        #expect(AgentAsk.site(ofHost: "alice.github.io") == "alice.github.io" && AgentAsk.site(ofHost: "accounts.google.com") == "google.com")
    }
}
