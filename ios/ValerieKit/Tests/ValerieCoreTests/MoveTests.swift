import Foundation
import Testing
@testable import ValerieCore

/// A saved tab that moves to another list on the phone: here it's in the new one only, and the other devices keep it in the
/// old one too until every computer has it in the new one.
struct Moves {
    typealias Edits = PhoneEdits

    static func mac(_ personal: [SyncNode], _ m: Int, _ work: [SyncNode], _ n: Int, favorites: [SyncNode] = [], _ f: Int = 900, id: String = "mac", updated: Int = 1) -> DeviceTabs {
        var d = Edits.mac(personal, modified: m, favorites: favorites, favoritesModified: f, [SyncedSpace(name: "Work", tree: work, modified: n)])
        (d.id, d.updated) = (id, updated)
        return d
    }

    static let start = mac([node("Mail")], 1_000, [node("Plan"), .folder(name: "G", children: [node("Wiki"), node("Docs")])], 1_100, favorites: [node("Music")])

    func shown(_ s: BrowserState, _ space: String) -> [String] { s.savedTabs(in: s.sharedSpace(named: space)!).map { s.tabs[$0]!.title }.sorted() }
    func sent(_ s: BrowserState, _ space: String) -> [String] {
        let i = s.sharedSpace(named: space)!
        return Edits.titles(s.syncTree(s.spaces[i].pinned + s.spaces[i].kept)).sorted()
    }
    func favorites(_ s: BrowserState) -> [String] { Edits.titles(s.syncTree(s.favorites.map(Node.tab))) }
    /// The one that shows, not the one that's leaving.
    func id(_ title: String, _ s: BrowserState) -> TabID { s.tabs.values.first { $0.title == title && $0.leaving == nil }!.id }
    /// What a Mac has after it took everything that the phone sent.
    func took(_ file: DeviceTabs, id: String = "mac", updated: Int = 1) -> DeviceTabs {
        func list(_ n: String) -> SyncedSpace { file.spaces.first { $0.name == n }! }
        return Self.mac(list("Personal").tree + list("Personal").kept, list("Personal").modified, list("Work").tree + list("Work").kept, list("Work").modified,
                        favorites: file.favorites, file.favorites_modified, id: id, updated: updated)
    }

    @Test func showsOnlyInItsNewPlace() {
        var p = Edits.phone(after: Self.start)
        let work = p.sharedSpace(named: "Work")!, folder = p.spaces[work].pinned[1].id
        p.move(id("Plan", p), to: .pinned, in: 0)
        p.move(folder, to: .kept, in: 0)
        p.move(id("Music", p), to: .pinned, in: 0)
        p.trackChanges()
        #expect(shown(p, "Personal") == ["Docs", "Mail", "Music", "Plan", "Wiki"] && shown(p, "Work").isEmpty && p.shownFavorites.isEmpty)
        #expect(p.tiles(in: work).isEmpty && p.savedRows(in: work).isEmpty)
        #expect(sent(p, "Work") == ["Docs", "Plan", "Wiki"] && favorites(p) == ["Music"])
        let both = took(Edits.sync(&p, [Self.start]))
        let after = Edits.sync(&p, [both])
        #expect(p.spaces[work].pinned.isEmpty && p.favorites.isEmpty && after.favorites.isEmpty, "the folder went along")
        #expect(after.spaces.first { $0.name == "Work" }!.tree.isEmpty && shown(p, "Personal").count == 5 && p.closed.isEmpty)
        _ = Edits.sync(&p, [took(after)])
        #expect(p.moved.isEmpty && !p.tabs.values.contains { $0.leaving != nil })
    }

    @Test func movesBackAndOn() {
        var p = Edits.phone(after: Self.start)
        p.move(id("Plan", p), to: .pinned, in: 0)
        p.move(id("Plan", p), to: .pinned, in: p.sharedSpace(named: "Work")!, at: 0)
        #expect(!p.trackChanges() && sent(p, "Work") == ["Docs", "Plan", "Wiki"] && sent(p, "Personal") == ["Mail"], "it's where it was")
        p.move(id("Plan", p), to: .pinned, in: 0)
        _ = Edits.sync(&p, [Self.start])
        p.move(id("Plan", p), to: .favorites, in: 0)
        let file = Edits.sync(&p, [Self.start])
        #expect(shown(p, "Work") == ["Docs", "Wiki"] && shown(p, "Personal") == ["Mail"] && p.shownFavorites.count == 2)
        #expect(sent(p, "Work").contains("Plan") && sent(p, "Personal").contains("Plan") && favorites(p).contains("Plan"), "either list may have reached a Mac")
        _ = Edits.sync(&p, [took(file)])
        #expect(!sent(p, "Work").contains("Plan") && !sent(p, "Personal").contains("Plan") && favorites(p).contains("Plan"))
    }

    @Test func removingItRemovesItFromBoth() {
        var p = Edits.phone(after: Self.start)
        p.move(id("Plan", p), to: .pinned, in: 0)
        _ = Edits.sync(&p, [Self.start])
        let was = p.saved(id("Plan", p))!
        p.remove(id("Plan", p))
        var undone = p
        undone.putBack(was)
        _ = Edits.sync(&undone, [Self.start])
        #expect(shown(undone, "Personal") == ["Mail", "Plan"] && sent(undone, "Work").contains("Plan") && undone.closed.isEmpty)
        let file = Edits.sync(&p, [Self.start])
        #expect(!sent(p, "Personal").contains("Plan") && !sent(p, "Work").contains("Plan") && p.closed.map(\.tab.title) == ["Plan"])
        #expect(!Edits.titles(file.spaces.flatMap { $0.tree + $0.kept }).contains("Plan"))
    }

    /// It's in two places on the Macs for a while, so someone may delete the new one there to clean up.
    @Test func deletingOneOfTheTwoOnAMacKeepsTheOther() {
        var p = Edits.phone(after: Self.start)
        p.move(id("Plan", p), to: .pinned, in: 0)
        let both = took(Edits.sync(&p, [Self.start]))
        var early = p, asleep = Self.start
        var cleaned = both
        (cleaned.spaces[0].tree, cleaned.spaces[0].modified, asleep.id) = ([node("Mail")], 5_000, "asleep")
        _ = Edits.sync(&early, [both, asleep])
        _ = Edits.sync(&early, [cleaned, asleep])
        #expect(shown(early, "Personal") == ["Mail"] && shown(early, "Work") == ["Docs", "Plan", "Wiki"])
        // At the same time the phone took out the old one, and the Mac has heard of that too before the phone looks again.
        let settled = took(Edits.sync(&p, [both]))
        var late = p
        cleaned.spaces[1] = settled.spaces[1]
        _ = Edits.sync(&late, [cleaned])
        #expect(shown(late, "Personal") == ["Mail"] && shown(late, "Work") == ["Docs", "Plan", "Wiki"])
        // Once the Mac is known to have had only the new one, deleting that is meant.
        _ = Edits.sync(&p, [settled])
        _ = Edits.sync(&p, [cleaned])
        #expect(shown(p, "Personal") == ["Mail"] && shown(p, "Work") == ["Docs", "Wiki"] && p.closed.map(\.tab.title) == ["Plan"])
    }

    /// A computer that hasn't synced for a month isn't waited for; one that slept for a week is.
    @Test func doesntWaitForAComputerThatIsGone() {
        for (days, waits) in [(7, true), (31, false)] {
            let now = 100 * 86_400
            var here = Self.start, old = Self.start
            (here.updated, old.id, old.updated) = (now, "old", now - days * 86_400)
            var p = Edits.phone(after: here)
            p.applyRemote([here, old], from: "me/valerie-sync")
            p.move(id("Plan", p), to: .pinned, in: 0)
            let both = took(Edits.sync(&p, [here, old]), updated: now)
            _ = Edits.sync(&p, [both, old])
            #expect(sent(p, "Work").contains("Plan") == waits && shown(p, "Work") == ["Docs", "Wiki"], "\(days) days")
        }
    }

    @Test func isStillMovingAfterTheAppWasClosed() throws {
        var p = Edits.phone(after: Self.start)
        p.move(id("Plan", p), to: .pinned, in: 0)
        let both = took(Edits.sync(&p, [Self.start]))
        p = try JSONDecoder().decode(BrowserState.self, from: JSONEncoder().encode(p))
        #expect(shown(p, "Work") == ["Docs", "Wiki"] && sent(p, "Work").contains("Plan"))
        // An unreadable note only makes the old one show again.
        let odd = String(decoding: try JSONEncoder().encode(p), as: UTF8.self).replacingOccurrences(of: "\"folders\":0", with: "\"folders\":\"?\"")
        #expect(shown(try JSONDecoder().decode(BrowserState.self, from: Data(odd.utf8)), "Work") == ["Docs", "Plan", "Wiki"])
        _ = Edits.sync(&p, [both])
        #expect(!sent(p, "Work").contains("Plan") && p.moved.count == 1)
        #expect(try JSONDecoder().decode(BrowserState.self, from: JSONEncoder().encode(p)) == p)
    }
}
