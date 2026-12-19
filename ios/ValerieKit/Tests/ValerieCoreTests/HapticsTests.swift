import Testing
@testable import ValerieCore

struct HapticsTests {
    @Test func levels() {
        #expect(Feel.allCases.filter { HapticLevel.full.plays($0) } == Feel.allCases)
        #expect(Set(Feel.allCases.filter { HapticLevel.light.plays($0) }) == [.threshold, .done, .failed])
        #expect(!Feel.allCases.contains { HapticLevel.off.plays($0) })
        #expect(HapticLevel(true) == .full && HapticLevel(false) == .off)
    }

    /// Files from before the levels say true or false; what nobody knows is the default.
    @Test func setting() {
        func level(_ s: String) -> HapticLevel { AppConfig(yaml: "mobile: {haptics: \(s)}").mobile.haptics }
        #expect(["full", "light", "off", "true", "false", "loud"].map { level($0) } == [.full, .light, .off, .full, .off, .full])
        #expect(AppConfig.standard.mobile.haptics == .full)
    }

    /// Two parts of the app that answer the same touch make one tap, but a result is never swallowed.
    @Test func oneAtATime() {
        var o = OneAtATime()
        let plays: [(Feel, Double)] = [(.snap, 0), (.snap, 0.01), (.drop, 0.04), (.snap, 0.06), (.done, 0.07), (.snap, 0.08), (.failed, 0.09), (.heavy, 0.2)]
        #expect(plays.filter { o.lets($0.0, at: $0.1) }.map(\.0) == [.snap, .snap, .done, .failed, .heavy])
    }

    /// One swipe, one tick: at the point itself, and again only after going back over it.
    @Test func crossing() {
        var c = Crossing()
        #expect([0.1, 0.3, 0.6, 0.8].map { c.moved(past: $0 > 0.5) } == [false, false, true, false])
        var slow = c
        let again = slow.ended(acts: true)
        #expect(!again, "it ticked already")
        #expect([0.4, 0.7].map { c.moved(past: $0 > 0.5) } == [false, true])
        #expect([c.moved(past: false), c.ended(acts: false)] == [false, false])
        var flick = Crossing()
        #expect([flick.moved(past: false), flick.ended(acts: true)] == [false, true], "a flick acts without getting there")
        #expect([flick.moved(past: false), flick.moved(past: true)] == [false, true], "the next swipe starts over")
    }

    @Test func find() {
        var f = FindFeel()
        func look(_ words: String, _ n: Int, _ i: Int?) -> Feel? { f.saw(words: words, count: n, at: i) }
        // Typing: the count and the first match come by themselves.
        let typing = [look("", 0, nil), look("s", 0, nil), look("s", 9, 0), look("sw", 4, 0), look("sw", 4, 0)]
        #expect(typing == [nil, nil, nil, nil, nil])
        // Next, next, next, around to the first, and back around.
        #expect([1, 2, 3, 0, 3, 2].map { look("sw", 4, $0) } == [.snap, .snap, .snap, .edge, .edge, .snap])
        // Two matches: only the way back to the first is a start over.
        _ = look("swi", 2, 0)
        #expect([1, 0, 1].map { look("swi", 2, $0) } == [.snap, .edge, .snap])
        // Nothing found: one bump once it's sure, and only one.
        _ = look("swix", 0, nil)
        let looks = (0..<20).map { _ in look("swix", 0, nil) }
        #expect(looks.compactMap { $0 } == [.edge] && looks[FindFeel.settles - 1] == .edge)
        // More letters don't find it either, and don't bump again until something was found in between.
        func wait(_ words: String, _ n: Int) -> [Feel] { (0..<20).compactMap { _ in look(words, n, n > 0 ? 0 : nil) } }
        #expect(wait("swixy", 0) == [] && wait("sw", 4) == [] && wait("swz", 0) == [.edge])
        // An empty field isn't a search, and words that are found in the end never bump.
        let empty = (0..<20).compactMap { _ in look("", 0, nil) }
        let late = [look("a", 0, nil), look("a", 0, nil), look("a", 3, 0)]
        #expect(empty.isEmpty && late == [nil, nil, nil])
    }
}
