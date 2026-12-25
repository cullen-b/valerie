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
        func number(_ n: String) -> Int { list(n).theirs ?? list(n).modified }
        return Self.mac(list("Personal").tree + list("Personal").kept, number("Personal"), list("Work").tree + list("Work").kept, number("Work"),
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

    /// Back and forth before it was sent: every list that it's leaving waits for the last one.
    @Test func movesOnFromEveryListItWasIn() {
        var p = Edits.phone(after: Self.start)
        let work = p.sharedSpace(named: "Work")!
        p.move(id("Music", p), to: .kept, in: work)
        p.trackChanges()
        _ = Edits.sync(&p, [Self.start])
        p.move(id("Music", p), to: .kept, in: 0)
        p.trackChanges()
        _ = Edits.sync(&p, [Self.start])
        p.move(id("Music", p), to: .kept, in: work)
        p.trackChanges()
        _ = Edits.sync(&p, [Self.start])
        #expect(shown(p, "Work").contains("Music") && p.shownFavorites.isEmpty && shown(p, "Personal") == ["Mail"])
        #expect(favorites(p) == ["Music"], "the Mac has it nowhere else yet")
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

    /// The phone moved it and back, and the Mac has heard of the first move only, which its file doesn't show yet. Then someone
    /// deletes one of the two there, and the phone's list without the other one arrives.
    @Test func remembersAMoveUntilTheMacHasHeardOfIt() {
        var p = Edits.phone(after: Self.start)
        let work = p.sharedSpace(named: "Work")!
        p.move(id("Mail", p), to: .kept, in: work)
        p.trackChanges()
        var mac = took(Edits.sync(&p, [Self.start]))
        p.move(id("Mail", p), to: .kept, in: 0)
        p.trackChanges()
        let without = Edits.sync(&p, [Self.start])
        #expect(!sent(p, "Work").contains("Mail") && p.moved.count == 1)
        (mac.spaces[0].tree, mac.spaces[0].modified) = ([], 5_000)
        var m = Edits.Mac(mac)
        m.apply([without])
        #expect(!Edits.titles(m.file.spaces.flatMap { $0.tree + $0.kept }).contains("Mail"))
        _ = Edits.sync(&p, [m.file])
        #expect(sent(p, "Work").contains("Mail"))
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

    /// Three spaces in the settings, or without Yard. Yard has only kept tabs, so a Mac that deleted it doesn't make it again.
    static func settings(_ names: String...) -> AppConfig { AppConfig(yaml: "spaces: [" + names.map { "{name: \($0)}" }.joined(separator: ", ") + "]\nmobile: {space: {position: last, \(sixTiles)}}") }

    static func mac(_ id: String, _ personal: [String], _ m: Int, yard: [String]?, _ n: Int = 0, updated: Int) -> DeviceTabs {
        var d = Edits.mac(personal.map(node), modified: m, yard.map { [SyncedSpace(name: "Yard", tree: [], kept: $0.map(node), modified: n)] } ?? [])
        (d.id, d.updated) = (id, updated)
        return d
    }

    static func phoneWithYard(_ macs: [DeviceTabs]) -> BrowserState {
        var p = BrowserState()
        p.reconcile(with: settings("Personal", "Yard"))
        p.applyRemote(macs, from: "me/valerie-sync")
        p.move(p.tabs.values.first { $0.title == "Plan" }!.id, to: .kept, in: p.sharedSpace(named: "Yard")!)
        p.trackChanges()
        return p
    }

    /// Someone sees the moved tab in both spaces on the Mac and deletes the new one, while the phone takes it out of the old one.
    /// These are also among the cases that `cargo test ios_compat` gives to the Mac's own code.
    static func deletedSpace() -> [Edits.Case] {
        let start = mac("a", ["Mail", "Plan"], 1_000, yard: ["Rose"], 1_100, updated: 1)
        var p = phoneWithYard([start])
        let moves = Edits.sync(&p, [start])
        let both = mac("a", ["Mail", "Plan"], 1_000, yard: ["Rose", "Plan"], 1_102, updated: 2)
        let settles = Edits.sync(&p, [both])
        let deleted = mac("a", ["Mail", "Plan"], 1_000, yard: nil, updated: 3), without = mac("a", ["Mail"], 1_002, yard: nil, updated: 4)
        p.reconcile(with: settings("Personal"))
        let back = Edits.sync(&p, [deleted])
        var again = mac("a", [], 1_004, yard: nil, updated: 5)
        (again.spaces[0].tree, again.spaces[0].kept) = ([node("Mail")], [node("Plan")])
        return [
            Edits.Case(name: "a deleted space: the moved tab is in both at first", mac: start, phone: moves, expected: both),
            Edits.Case(name: "a deleted space: a Mac that deleted it takes the old one without the tab, and doesn't make it again", mac: deleted, phone: settles, expected: without),
            Edits.Case(name: "a deleted space: the phone puts the tab back in the old one", mac: without, phone: back, expected: again),
        ]
    }

    @Test func deletingTheNewSpaceKeepsTheTabInTheOldOne() {
        #expect(Edits.titles(Self.deletedSpace().last!.phone.spaces.flatMap { $0.tree + $0.kept }).sorted() == ["Mail", "Plan"])
    }

    /// The Mac deletes or renames an empty space before it hears that the phone saved something there.
    @Test func whatTheMacNeverHeardOfOutlivesTheSpace() {
        let start = Self.mac("a", ["Mail"], 1_000, yard: [], 1_100, updated: 1)
        var p = BrowserState()
        p.reconcile(with: Self.settings("Personal", "Yard"))
        p.applyRemote([start], from: "me/valerie-sync")
        p.move(p.open("https://trip.example.com/", title: "Trip", in: p.sharedSpace(named: "Yard")!), to: .pinned, in: p.sharedSpace(named: "Yard")!)
        p.trackChanges()
        _ = Edits.sync(&p, [start])
        p.reconcile(with: Self.settings("Personal", "Garden"))
        _ = Edits.sync(&p, [Self.mac("a", ["Mail"], 1_000, yard: nil, updated: 2)])
        #expect(sent(p, "Personal") == ["Mail", "Trip"] && p.sharedSpace(named: "Yard") == nil && p.closed.isEmpty)
    }

    /// Between two syncs the only Mac deletes Work and renames Yard, which has some of the same tabs but was edited longer ago.
    @Test func aDeletedSpaceIsntTakenForARenamedOne() {
        var start = Self.mac("a", ["Mail"], 1_000, yard: ["Wiki", "Docs", "Rose"], 1_100, updated: 1)
        start.spaces.insert(SyncedSpace(name: "Work", tree: [node("Wiki"), node("Docs")], modified: 5_000), at: 1)
        var p = BrowserState()
        p.reconcile(with: Self.settings("Personal", "Work", "Yard"))
        p.applyRemote([start], from: "me/valerie-sync")
        var now = Self.mac("a", ["Mail"], 1_000, yard: ["Wiki", "Docs", "Rose"], 1_100, updated: 2)
        now.spaces[1].name = "Garden"
        p.reconcile(with: Self.settings("Personal", "Garden"))
        let file = Edits.sync(&p, [now])
        #expect(shown(p, "Garden") == ["Docs", "Rose", "Wiki"] && p.sharedSpace(named: "Work") == nil && p.sharedSpace(named: "Yard") == nil)
        #expect(file.spaces.first { $0.name == "Garden" }?.theirs == 1_100)
    }

    /// The Mac that renamed it hadn't heard of the newest edit on the other one.
    @Test func aSpaceRenamedOnAMacThatWasBehindKeepsBoth() {
        let a = Self.mac("a", ["Mail"], 1_000, yard: ["Rose", "Plan"], 2_000, updated: 2), b = Self.mac("b", ["Mail"], 1_000, yard: ["Rose"], 1_100, updated: 1)
        var p = BrowserState()
        p.reconcile(with: Self.settings("Personal", "Yard"))
        p.applyRemote([a, b], from: "me/valerie-sync")
        var renamed = Self.mac("b", ["Mail"], 1_000, yard: ["Rose", "Wiki"], 1_100, updated: 3)
        renamed.spaces[1].name = "Garden"
        p.reconcile(with: Self.settings("Personal", "Garden"))
        let file = Edits.sync(&p, [a, renamed])
        #expect(shown(p, "Garden") == ["Plan", "Rose", "Wiki"])
        #expect(file.spaces.first { $0.name == "Garden" }!.modified > 2_000, "the other one may still rename its own")
    }

    /// One Mac had it in the new space and deleted that; the other one still has the space.
    @Test func aMacThatDeletedTheSpaceDoesntHaveTheTabThere() {
        let a = Self.mac("a", ["Mail", "Plan"], 1_000, yard: ["Rose"], 1_100, updated: 1), b = Self.mac("b", ["Mail", "Plan"], 1_000, yard: ["Rose"], 1_100, updated: 1)
        var p = Self.phoneWithYard([a, b])
        _ = Edits.sync(&p, [a, b])
        _ = Edits.sync(&p, [Self.mac("a", ["Mail", "Plan"], 1_000, yard: ["Rose", "Plan"], 1_102, updated: 2), b])
        let gone = Self.mac("a", ["Mail", "Plan"], 1_000, yard: nil, updated: 3)
        let last = Edits.sync(&p, [gone, Self.mac("b", ["Mail", "Plan"], 1_000, yard: ["Rose", "Plan"], 1_102, updated: 4)])
        #expect(sent(p, "Personal") == ["Mail", "Plan"])
        var m = Edits.Mac(gone)
        m.apply([last])
        #expect(Edits.titles(m.file.spaces.flatMap { $0.tree + $0.kept }).contains("Plan"))
    }

    /// The settings lost the space before the Mac wrote its file again.
    @Test func aSpaceOnItsWayOutDoesntFinishAMove() {
        let start = Self.mac("a", ["Mail", "Plan"], 1_000, yard: ["Rose"], 1_100, updated: 1)
        var p = Self.phoneWithYard([start])
        _ = Edits.sync(&p, [start])
        p.reconcile(with: Self.settings("Personal"))
        _ = Edits.sync(&p, [Self.mac("a", ["Mail", "Plan"], 1_000, yard: ["Rose", "Plan"], 1_102, updated: 2)])
        #expect(sent(p, "Personal") == ["Mail", "Plan"])
    }

    /// Its file went away, or can't be opened, but it's still there and may have a list of its own.
    @Test func waitsForAMacWhoseFileIsMissing() {
        var b = Self.start
        b.id = "b"
        var p = Edits.phone(after: Self.start)
        p.applyRemote([Self.start, b], from: "me/valerie-sync")
        p.move(id("Plan", p), to: .pinned, in: 0)
        let both = took(Edits.sync(&p, [Self.start, b]))
        _ = Edits.sync(&p, [])
        #expect(sent(p, "Work").contains("Plan"))
        _ = Edits.sync(&p, [both])
        #expect(sent(p, "Work").contains("Plan") && shown(p, "Work") == ["Docs", "Wiki"])
        _ = Edits.sync(&p, [both, took(Edits.sync(&p, [both]), id: "b")])
        #expect(!sent(p, "Work").contains("Plan"))
    }
}
