import Testing
@testable import ValerieCore

struct PageWishTests {
    @Test(arguments: [
        ("only with a washer in the unit", false, "with a washer in the unit"), ("hide AI news", true, "AI news"), ("No studios", true, "studios"),
        ("filter out sponsored posts.", true, "sponsored posts"), ("filter this page to two bedrooms", false, "two bedrooms"), ("filter hide politics", true, "politics"),
        ("show me only free shipping", false, "free shipping"), ("nothing about crypto", true, "crypto"), ("notebooks", false, "notebooks"), ("hide everything about sports", true, "about sports"),
    ]) func words(typed: String, hides: Bool, topic: String) {
        let w = PageWish(typed, priced: false)
        #expect(w.hides == hides && w.topic == topic && w.price == nil, "\(w)")
    }

    @Test(arguments: [
        ("under $50", "", 50.0, false, false), ("only things under 50", "", 50, false, false), ("2 bedrooms under $3,000", "2 bedrooms", 3000, false, false),
        ("tents up to 400 dollars", "tents", 400, false, true), ("under $2k with parking", "with parking", 2000, false, false), ("at least $100", "", 100, true, true),
        ("hide over $1,000", "", 1000, true, false),
    ]) func prices(typed: String, topic: String, limit: Double, over: Bool, including: Bool) {
        let w = PageWish(typed, priced: true)
        #expect(w.topic == topic && w.price == .init(limit: limit, over: over, including: including), "\(w)")
    }

    /// A number that isn't money is the model's to judge.
    @Test(arguments: ["under 5 miles away", "over 100 reviews", "less than 2 hours"]) func otherNumbers(typed: String) {
        #expect(PageWish(typed, priced: true).price == nil)
        #expect(PageWish(typed, priced: true).topic == typed)
    }

    @Test func whatStays() {
        let only = PageWish("studios under $2,000", priced: true), hide = PageWish("hide studios under $2,000", priced: true)
        #expect(only.keeps("Studio $1,900", fits: true) && !only.keeps("Studio $2,000", fits: true) && !only.keeps("House $1,900", fits: false))
        #expect(!hide.keeps("Studio $1,900", fits: true) && hide.keeps("Studio $2,100", fits: true) && hide.keeps("House $1,900", fits: false))
        // Without an answer or a price, an item stays either way.
        #expect(only.keeps("Studio $1,900", fits: nil) && hide.keeps("Studio $1,900", fits: nil) && only.keeps("Studio, ask for the price", fits: true))
        #expect(!only.keeps("Studio $2,500", fits: nil))
    }

    /// The model only sees what the price doesn't settle.
    @Test func whatTheModelJudges() {
        let w = PageWish("studios under $2,000", priced: true)
        #expect(w.needsModel("Studio $1,900") && w.needsModel("Studio") && !w.needsModel("Studio $2,500") && !PageWish("under $50", priced: true).needsModel("Socks $5"))
    }

    @Test func kindsAndSettings() {
        func kind(_ s: String) -> String { PageFacts.kinds[PageFacts.kind(named: s)].name }
        #expect(PageFacts.kinds.allSatisfy { kind($0.name) == $0.name } && kind("Product") == PageFacts.kinds[0].name && kind("3. home to rent or buy") == "home to rent or buy")
        #expect(kind("a poem") == "something else")
        #expect(AppConfig.standard.mobile.onDeviceAI && AppConfig.standard.mobile.suggestsOnDeviceAI)
        let off = AppConfig(yaml: "mobile: {on_device_ai: {enabled: false, suggestions: false}}").mobile
        #expect(!off.onDeviceAI && !off.suggestsOnDeviceAI)
        #expect(Shortcut.Command(named: "filter_page") == .filterPage && Shortcut.Command(named: "compare_tabs") == .compareTabs)
        #expect(CommandSearch.tileRows(room: 462, actions: true, offers: true) == 1)
    }

    @Test func factsHaveToBeOnThePage() {
        let page = "X-Mid 2\n31.3 oz / 890 g\nSale price $1,319.00 USD\nTwo doors"
        #expect(PageFacts.checked("31.3 oz", on: page) == "31.3 oz" && PageFacts.checked("$1319.00", on: page) == "$1319.00")
        #expect(PageFacts.checked("30 oz", on: page) == nil && PageFacts.checked("Not stated", on: page) == nil && PageFacts.checked("", on: page) == nil)
        #expect(PageFacts.checked("Two doors", on: page) == "Two doors" && PageFacts.checked("Freestanding aluminium", on: page) == nil)
        #expect(PageFacts.names("weight, price and doors,, Price") == ["Weight", "Price", "Doors"])
        let long = "Title\n" + String(repeating: "Nothing here\n", count: 3000) + "Trail weight\n2 lb\n"
        #expect(PageFacts.relevant(long, names: ["Weight"]).hasSuffix("Trail weight\n2 lb\n"))
        #expect(PageFacts.relevant(String(repeating: "$5 " + String(repeating: "x", count: 90) + "\n", count: 900), names: []).count <= 11_000)
    }
}
