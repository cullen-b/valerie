import Foundation
import Testing
@testable import ValerieCore

struct WhatsNewTests {
    private func some(_ list: [(String, String)]) -> [WhatsNew.Note] { list.map { .init(id: $0.0, date: $0.1, title: "T", text: "t", on: ["ios"]) } }

    @Test func theNotesThatShipCanBeRead() throws {
        let file = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Sources/ValerieUI/Resources/whats-new.json")
        let notes = try WhatsNew.notes(Data(contentsOf: file))
        #expect(!notes.isEmpty && Set(notes.map(\.id)).count == notes.count)
        #expect(zip(notes, notes.dropFirst()).allSatisfy { $0.date >= $1.date })
    }

    @Test func aNewInstallHasNoNews() {
        let notes = some([("b", "2026-12-24"), ("a", "2026-12-23")])
        var w = WhatsNew(notes, newInstall: true)
        let opens = w.opensNow(notes, now: 1_000_000)
        #expect(w.asked && w.seen.count == 2 && !opens)
    }

    @Test func anOlderInstallHearsOfTheNewestDayOnce() {
        let notes = some([("c", "2026-12-24"), ("b", "2026-12-24"), ("a", "2026-12-23")])
        var w = WhatsNew(notes, newInstall: false)
        #expect(!w.asked && w.seen == ["a"])
        let first = w.opensNow(notes, now: 1_000_000)
        #expect(first)
        // Never looked at: still new on the page, and it doesn't open again for the same notes.
        let again = w.opensNow(notes, now: 9_000_000)
        #expect(w.seen == ["a"] && !again)
        w.saw(notes)
        #expect(w.seen == ["c", "b", "a"])
    }

    @Test func atMostOnceADay() {
        let old = some([("a", "2026-12-23")]), new = some([("b", "2026-12-24"), ("a", "2026-12-23")])
        var w = WhatsNew(old, newInstall: false)
        let first = w.opensNow(old, now: 1_000_000), tooSoon = w.opensNow(new, now: 1_000_000 + 60)
        #expect(first && !tooSoon)
        var back = w
        let clockSetBack = back.opensNow(new, now: 500_000), nextDay = w.opensNow(new, now: 1_000_000 + WhatsNew.day)
        #expect(clockSetBack && nextDay)
        let noteTakenOut = w.opensNow(old, now: 9_000_000)
        #expect(!noteTakenOut)
    }

    @Test func partOfASavedFileIsEnough() throws {
        let w = try JSONDecoder().decode(WhatsNew.self, from: Data(#"{"seen":["a"]}"#.utf8))
        #expect(w.seen == ["a"] && !w.asked)
        #expect(Routing.site(WhatsNew.page).isEmpty && Routing.place(WhatsNew.page).isEmpty)
    }

    @Test func theSettingsTurnItOff() {
        #expect(AppConfig.standard.whatsNewOpens && AppConfig.standard.whatsNewUsageCard)
        let off = AppConfig(yaml: "whats_new: { open_after_update: false, usage_card: false }")
        #expect(!off.whatsNewOpens && !off.whatsNewUsageCard)
    }
}
