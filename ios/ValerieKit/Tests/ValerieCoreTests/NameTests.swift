import Foundation
import Testing
@testable import ValerieCore

/// Space names that are used again or change their case, and phones that come back from a backup while spaces come and go.
struct Names {
    typealias Edits = PhoneEdits

    static func space(_ name: String, _ tree: [String], kept: [String] = [], _ modified: Int) -> SyncedSpace { SyncedSpace(name: name, tree: tree.map(node), kept: kept.map(node), modified: modified) }
    static func mac(_ spaces: [SyncedSpace], updated: Int = 1) -> DeviceTabs {
        var d = Edits.mac([node("Mail")], modified: 1_000, spaces)
        d.updated = updated
        return d
    }
    static func phone(_ spaces: String..., with d: DeviceTabs) -> BrowserState {
        var p = BrowserState()
        p.reconcile(with: settings(spaces))
        p.applyRemote([d], from: "me/valerie-sync")
        return p
    }
    static func settings(_ spaces: [String]) -> AppConfig { AppConfig(yaml: "spaces: [" + (["Personal"] + spaces).map { "{name: \($0)}" }.joined(separator: ", ") + "]\nmobile: {space: {position: last}}") }
    static func save(_ title: String, _ p: inout BrowserState, in space: String) {
        let i = p.sharedSpace(named: space)!
        p.move(p.open("https://\(title.lowercased()).example.com/", title: title, in: i), to: .kept, in: i)
        p.trackChanges()
    }
    static func remove(_ title: String, _ p: inout BrowserState, in space: String) {
        p.remove(p.savedTabs(in: p.sharedSpace(named: space)!).first { p.tabs[$0]!.title == title }!)
        p.trackChanges()
    }
    /// What shows in a space; nil when there's none.
    func shown(_ p: BrowserState, _ space: String) -> [String]? { p.sharedSpace(named: space).map { p.savedTabs(in: $0).map { p.tabs[$0]!.title }.sorted() } }
    func has(_ d: DeviceTabs, _ space: String) -> [String]? { d.spaces.first { $0.name == space }.map { Edits.titles($0.tree + $0.kept).sorted() } }

    // MARK: a name that's used again

    /// The phone's owner does nothing. On the only Mac Work is deleted, and Yard, which was edited longer ago, gets its name.
    @Test(arguments: [[], ["Wiki"]], [1_200, 1_100]) func aMacCanUseANameAgain(old: [String], number: Int) {
        let first = Self.mac([Self.space("Work", [], kept: old, number), Self.space("Yard", [], kept: ["Rose", "Tulip"], 1_100)])
        var p = Self.phone("Work", "Yard", with: first)
        var file = Edits.sync(&p, [first])
        var m = Edits.Mac(Self.mac([Self.space("Work", [], kept: ["Rose", "Tulip"], 1_100)], updated: 2))
        m.apply([file])
        #expect(has(m.file, "Work") == ["Rose", "Tulip"], "the phone's old file")
        p.reconcile(with: Self.settings(["Work"]))
        for _ in 0..<2 {
            file = Edits.sync(&p, [m.file], own: file)
            m.apply([file])
        }
        #expect(has(m.file, "Work") == ["Rose", "Tulip"] && shown(p, "Work") == ["Rose", "Tulip"] && p.sharedSpace(named: "Yard") == nil, "and no Wiki")
        #expect(p.closed.map(\.tab.title) == old)
    }

    /// The same with tabs that were on their way from the phone, in the space that went and in the one that got its name.
    @Test func unsentTabsSurviveANameThatsUsedAgain() {
        let first = Self.mac([Self.space("Work", ["Wiki"], 1_200), Self.space("Yard", ["Rose", "Tulip"], 1_100)])
        var p = Self.phone("Work", "Yard", with: first)
        _ = Edits.sync(&p, [first])
        Self.save("Trip", &p, in: "Work")
        Self.save("Fern", &p, in: "Yard")
        p.reconcile(with: Self.settings(["Work"]))
        let file = Edits.sync(&p, [Self.mac([Self.space("Work", ["Rose", "Tulip"], 1_100)], updated: 2)])
        #expect(has(file, "Work") == ["Fern", "Rose", "Tulip"] && has(file, "Personal") == ["Mail", "Trip"])
    }

    /// The phone never saw the space that has the name now, or the Mac is back from a backup. That can't be told, so both lists stay.
    @Test func aLowerNumberOnTheSameMacJoins() {
        let first = Self.mac([Self.space("Work", ["Wiki"], 1_200)])
        var p = Self.phone("Work", with: first)
        _ = Edits.sync(&p, [first])
        var m = Edits.Mac(Self.mac([Self.space("Work", ["Rose"], 1_100)], updated: 2))
        m.apply([Edits.sync(&p, [m.file])])
        #expect(has(m.file, "Work") == ["Rose", "Wiki"] && shown(p, "Work") == ["Rose", "Wiki"])
        // From here on they're one list: what the Mac removes is removed.
        _ = Edits.sync(&p, [m.file])
        var fewer = m.file
        fewer.spaces[1] = Self.space("Work", ["Rose"], 5_000)
        _ = Edits.sync(&p, [fewer])
        #expect(shown(p, "Work") == ["Rose"])
    }

    /// Only the computer that has a list as it is sends it under its number. Another one that's behind, or new, still gets it.
    @Test func sendsAListOnlyToAComputerThatNeedsIt() {
        func work(_ p: inout BrowserState, _ d: [DeviceTabs]) -> SyncedSpace { Edits.sync(&p, d).spaces.first { $0.name == "Work" }! }
        let first = Self.mac([Self.space("Work", ["Wiki"], 1_200)])
        var p = Self.phone("Work", with: first), behind = Self.mac([Self.space("Work", [], 0)]), bare = Self.mac([])
        (behind.id, bare.id) = ("behind", "bare")
        let own = work(&p, [first])
        #expect(own.modified == 0 && own.theirs == 1_200 && own.tree == [node("Wiki")])
        #expect(work(&p, [first, behind]).modified == 0, "it's in the first one's file")
        #expect(work(&p, [behind]).modified == 1_200 && work(&p, [bare]).modified == 1_200)
        #expect(work(&p, []).modified == 0)
        Self.save("Trip", &p, in: "Work")
        let edited = work(&p, [first])
        #expect(edited.modified == 1_201 && edited.theirs == nil)
    }

    // MARK: names that differ only in case

    /// `work` became `Work` in the settings file by hand, so the Mac has both, and takes what the phone sends for either into the first.
    @Test(arguments: [false, true]) func twoSpacesWhoseNamesDifferInCaseAreOne(newFirst: Bool) {
        let first = Self.mac([Self.space("work", ["Wiki", "Docs"], 1_100)])
        var p = Self.phone("work", with: first)
        _ = Edits.sync(&p, [first])
        let both = [Self.space("work", ["Wiki", "Docs"], 1_100), Self.space("Work", ["New"], 3_000)]
        var m = Edits.Mac(Self.mac(newFirst ? both.reversed() : both, updated: 2))
        p.reconcile(with: Self.settings(["Work"]))
        var file = Edits.sync(&p, [m.file])
        m.apply([file])
        #expect(m.file.spaces.flatMap { Edits.titles($0.tree) }.sorted() == ["Docs", "Mail", "New", "Wiki"])
        #expect(shown(p, "Work") == ["Docs", "New", "Wiki"] && p.spaces.count { $0.kind == .shared } == 2)
        Self.save("Trip", &p, in: "Work")
        for _ in 0..<2 {
            file = Edits.sync(&p, [m.file], own: file)
            m.apply([file])
        }
        #expect(Set(m.file.spaces.flatMap { Edits.titles($0.tree + $0.kept) }) == ["Docs", "Mail", "New", "Trip", "Wiki"] && shown(p, "Work") == ["Docs", "New", "Trip", "Wiki"])
    }

    // MARK: a tab shows once

    /// The app starts again, or the settings change.
    static func launch(_ p: inout BrowserState, _ spaces: [String]) throws {
        p = try JSONDecoder().decode(BrowserState.self, from: JSONEncoder().encode(p))
        p.reconcile(with: settings(spaces))
        p.trackChanges()
    }

    /// The row was dragged, and later a space gets a name that was in it: of one that's deleted in the same moment, or was long ago.
    @Test(arguments: [false, true]) func aDraggedSpaceThatGetsAUsedNameStaysOne(deletedBefore: Bool) throws {
        let first = Self.mac([Self.space("Work", ["Wiki"], 1_200), Self.space("Yard", ["Rose", "Tulip"], 1_100), Self.space("Attic", ["Lamp"], 1_050)])
        var p = Self.phone("Work", "Yard", "Attic", with: first), file = Edits.sync(&p, [first])
        p.moveSpace(from: 2, to: 0)
        #expect(p.order == ["Yard", "Personal", "Work", "Attic", "Mobile"])
        if deletedBefore {
            p.reconcile(with: Self.settings(["Yard", "Attic"]))
            file = Edits.sync(&p, [Self.mac([first.spaces[2], first.spaces[3]], updated: 2)], own: file)
        }
        var m = Edits.Mac(Self.mac([Self.space("Work", ["Rose", "Tulip"], 1_100), first.spaces[3]], updated: 3))
        p.reconcile(with: Self.settings(["Work", "Attic"]))
        for _ in 0..<4 {
            file = Edits.sync(&p, [m.file], own: file)
            m.apply([file])
            try Self.launch(&p, ["Work", "Attic"])
            #expect(shown(p, "Work") == ["Rose", "Tulip"] && has(m.file, "Work") == ["Rose", "Tulip"])
            #expect(p.spaces.map(\.name) == ["Work", "Personal", "Attic", "Mobile"] && p.order == p.spaces.map(\.name), "where Yard was dragged to")
        }
    }

    /// Whatever the saved order has, every space shows once and none is missing.
    @Test func everySpaceIsInTheRowOnce() {
        var p = Self.phone("Work", "Yard", with: Self.mac([Self.space("Work", ["Wiki"], 1_200), Self.space("Yard", ["Rose"], 1_100)]))
        for order in [["Yard", "Work", "work", "Yard"], ["Gone", "Gone", "Yard"], ["Mobile", "Mobile"]] {
            p.order = order
            p.reconcile(with: Self.settings(["Work", "Yard"]))
            #expect(p.spaces.map(\.name).sorted() == ["Mobile", "Personal", "Work", "Yard"] && p.order.count == Set(p.order).count)
        }
        // The Mobile space can have the name of another one.
        p.order = ["Work", "Yard"]
        p.reconcile(with: AppConfig(yaml: "spaces: [{name: Personal}, {name: Work}, {name: Yard}]\nmobile: {space: {name: Work, position: last}}"))
        #expect(p.spaces.map(\.name).sorted() == ["Personal", "Work", "Work", "Yard"] && p.spaces.contains { $0.kind == .mobile })
    }

    /// Two that are one: the same tabs under two numbers, the same space twice, and one that has more than the other.
    @Test func joiningSpacesRepeatsNothing() {
        let d = Self.mac([SyncedSpace(name: "work", tree: [node("Wiki"), .folder(name: "F", children: [node("Docs")])], kept: [node("Low")], modified: 1_200)])
        var p = Self.phone("work", with: d), q = p
        let i = p.sharedSpace(named: "work")!
        p.spaces.append(p.spaces[i])
        p.reconcile(with: Self.settings(["Work"]))
        #expect(shown(p, "Work") == ["Docs", "Low", "Wiki"] && p.trackChanges() == false)

        let copy = p.deviceTabs(name: "", id: "").spaces.first { $0.name == "Work" }!
        func again(_ t: String) -> TabID {
            let id = q.newID()
            q.tabs[id] = Tab(id: id, url: "https://\(t.lowercased()).example.com/", title: t)
            return id
        }
        var twin = Space(name: "Work")
        twin.pinned = [.folder(id: q.newID(), name: "F", open: false, children: [.tab(again("Docs")), .tab(again("More"))])]
        twin.kept = [.tab(again("Wiki")), .tab(again("Low"))]
        q.spaces.append(twin)
        for _ in 0..<2 { q.reconcile(with: Self.settings(["Work"])) }
        let now = q.deviceTabs(name: "", id: "").spaces.first { $0.name == "Work" }!
        #expect(copy.kept == [node("Low")] && now.kept == copy.kept)
        #expect(now.tree == [node("Wiki"), .folder(name: "F", children: [node("Docs"), node("More")])])
        #expect(Set(q.tabs.keys) == Set(q.favorites + q.spaces.flatMap { BrowserState.ids(in: $0.pinned + $0.kept) + $0.today }))
    }

    /// What build 2272539 saved and sent, written by that build's own code: a row with a name twice, and `work` and `Work` side by side.
    @Test func takesWhatTheOldBuildSaved() throws {
        struct Case: Decodable { var name: String, settings: [String], state: BrowserState, own: DeviceTabs, mac: DeviceTabs, expected: [String: [String]] }
        let cases = try JSONDecoder().decode([Case].self, from: Data(contentsOf: fixture("old-build.json")))
        #expect(cases.count == 3 && cases[0].state.order == ["Personal", "Work", "Work", "Mobile"])
        for c in cases {
            var p = c.state, file = c.own, m = Edits.Mac(c.mac)
            for _ in 0..<4 {
                try Self.launch(&p, c.settings)
                file = Edits.sync(&p, [m.file], own: file)
                m.apply([file])
                for (space, tabs) in c.expected {
                    #expect(shown(p, space) == tabs, "\(c.name)")
                    #expect(m.file.list(named: space).map { Edits.titles($0.pinned + $0.kept).sorted() } == tabs, "\(c.name)")
                }
                #expect(p.spaces.count { $0.kind == .shared } == 2 && p.order.count == Set(p.order).count, "\(c.name)")
            }
        }
    }

    /// The desktop ignores the case of A to Z only.
    @Test func comparesNamesAsTheMacDoes() {
        #expect(BrowserState.sameName("Work", "wORK") && !BrowserState.sameName("Été", "été") && !BrowserState.sameName("e\u{301}", "\u{e9}"))
    }

    /// What an older version of the app made of it: two spaces here.
    @Test func joinsItsOwnTwoSpacesWhoseNamesDifferInCase() {
        var p = BrowserState()
        p.spaces = [Space(name: "work"), Space(name: "Work")]
        Self.save("Wiki", &p, in: "work")
        let id = p.open("https://new.example.com/", title: "New", in: 1)
        p.spaces[1].today = []
        p.spaces[1].kept = [.tab(id)]
        p.reconcile(with: Self.settings(["Work"]))
        #expect(shown(p, "Work") == ["New", "Wiki"] && p.spaces.count { $0.kind == .shared } == 2)
    }

    // MARK: back from a backup

    static let yard = mac([space("Yard", [], kept: ["Rose"], 1_100)])

    /// Trip was saved in Yard and sent, the Mac hasn't heard of it, and the phone is restored from before that.
    static func restored() -> (phone: BrowserState, file: DeviceTabs) {
        var p = phone("Yard", with: yard)
        _ = Edits.sync(&p, [yard])
        let backup = p
        save("Trip", &p, in: "Yard")
        return (backup, Edits.sync(&p, [yard]))
    }

    @Test(arguments: [false, true]) func aRestoredPhoneKeepsATabWhoseSpaceWasDeleted(syncedBefore: Bool) {
        var (p, file) = Self.restored()
        if syncedBefore { file = Edits.sync(&p, [Self.yard], own: file) }
        p.reconcile(with: Self.settings([]))
        var m = Edits.Mac(Self.mac([], updated: 2))
        m.apply([Edits.sync(&p, [m.file], own: file)])
        #expect(shown(p, "Personal") == ["Mail", "Trip"] && has(m.file, "Personal") == ["Mail", "Trip"])
        #expect(p.closed.map(\.tab.title) == ["Rose"], "that one the Mac knew")
    }

    @Test func aRestoredPhoneKeepsATabWhoseSpaceWasRenamed() {
        var (p, file) = Self.restored()
        p.reconcile(with: Self.settings(["Garden"]))
        let renamed = Self.mac([Self.space("Garden", [], kept: ["Rose"], 1_100)], updated: 2)
        var m = Edits.Mac(renamed)
        m.apply([Edits.sync(&p, [renamed], own: file)])
        #expect(shown(p, "Garden") == ["Rose", "Trip"] && has(m.file, "Garden") == ["Rose", "Trip"])
    }

    @Test func aRestoredPhoneKeepsATabWhileNoComputersFileIsThere() {
        var (p, file) = Self.restored()
        file = Edits.sync(&p, [], own: file)
        #expect(has(file, "Yard") == ["Rose", "Trip"])
        file = Edits.sync(&p, [Self.yard], own: file)
        #expect(has(file, "Yard") == ["Rose", "Trip"] && shown(p, "Yard") == ["Rose", "Trip"])
    }

    /// The backup is from before the space was there at all.
    @Test(arguments: [nil, "Garden"]) func aRestoredPhoneKeepsATabInASpaceThatItDoesntKnow(renamed: String?) {
        let before = Self.mac([])
        var p = Self.phone(with: before)
        p.sentAt = 1
        let backup = p
        p.reconcile(with: Self.settings(["Yard"]))
        _ = Edits.sync(&p, [Self.yard])
        Self.save("Trip", &p, in: "Yard")
        var file = Edits.sync(&p, [Self.yard])
        file.updated = 2
        p = backup
        let names = renamed.map { [$0] } ?? []
        p.reconcile(with: Self.settings(names))
        _ = Edits.sync(&p, [Self.mac(names.map { Self.space($0, [], kept: ["Rose"], 1_100) }, updated: 3)], own: file)
        #expect(shown(p, renamed ?? "Personal")!.contains("Trip") && p.sharedSpace(named: "Yard") == nil)
        if renamed != nil { #expect(shown(p, "Garden") == ["Rose", "Trip"]) }
    }

    /// The newest list was the Mac's own, and the Mac's file is missing when the phone is back. An edit made then is one of that list.
    @Test func aRestoredPhoneTakesTheMacsListFromItsOwnFile() {
        var p = Self.phone("Yard", with: Self.yard)
        _ = Edits.sync(&p, [Self.yard])
        let backup = p, more = Self.mac([Self.space("Yard", [], kept: ["Rose", "Tulip"], 1_200)])
        var file = Edits.sync(&p, [more])
        p = backup
        file = Edits.sync(&p, [], own: file)
        Self.save("Trip", &p, in: "Yard")
        file = Edits.sync(&p, [], own: file)
        var m = Edits.Mac(more)
        m.apply([file])
        #expect(has(m.file, "Yard") == ["Rose", "Trip", "Tulip"])
    }

    /// One Mac still has the list with Trip. Another one that was asleep, and never had Trip, sends a newer list.
    @Test func aRestoredPhoneKeepsATabThatAnotherMacNeverHad() {
        func mac(_ id: String, _ kept: [String], _ number: Int) -> DeviceTabs {
            var d = Self.mac([Self.space("Yard", [], kept: kept, number)])
            d.id = id
            return d
        }
        let old = [mac("a", ["Rose"], 1_100), mac("b", ["Rose"], 1_100)]
        var p = Self.phone("Yard", with: old[0])
        _ = Edits.sync(&p, old)
        let backup = p
        let file = Edits.sync(&p, [mac("a", ["Rose", "Trip"], 1_200), old[1]])
        let now = [mac("a", ["Rose", "Trip"], 1_200), mac("b", ["Rose", "Fern"], 1_300)]
        var q = backup
        let sent = [Edits.sync(&p, now, own: file), Edits.sync(&q, now, own: file)]
        #expect(shown(p, "Yard") == ["Fern", "Rose", "Trip"] && shown(q, "Yard") == shown(p, "Yard"))
        #expect(sent.map { has($0, "Yard") } == [["Fern", "Rose", "Trip"], ["Fern", "Rose", "Trip"]])
    }

    /// What it removed or moved after the backup stays that way, and what the Mac removed since doesn't come back with a list that was
    /// only the Mac's own.
    @Test func aRestoredPhoneDoesntUndoRemovals() {
        let first = Self.mac([Self.space("Yard", [], kept: ["Rose", "Tulip"], 1_100)])
        var p = Self.phone("Yard", with: first)
        _ = Edits.sync(&p, [first])
        let backup = p
        let more = Self.mac([Self.space("Yard", [], kept: ["Rose", "Tulip", "Fern"], 1_200)])
        var file = Edits.sync(&p, [more])
        var q = backup
        _ = Edits.sync(&q, [Self.mac([Self.space("Yard", [], kept: ["Rose", "Tulip"], 1_300)])], own: file)
        #expect(shown(q, "Yard") == ["Rose", "Tulip"], "the Mac removed Fern")
        Self.remove("Tulip", &p, in: "Yard")
        Self.remove("Fern", &p, in: "Yard")
        file = Edits.sync(&p, [more])
        q = backup
        #expect(has(Edits.sync(&q, [more], own: file), "Yard") == ["Rose"])
    }

    // MARK: renamed spaces

    /// A renamed list keeps its number, so the space that has the number is the one, not the first that has the same tabs.
    @Test func takesTheSpaceWithTheSameNumberForTheRenamedOne() {
        let first = Self.mac([Self.space("Work", ["Wiki", "Docs"], 1_200), Self.space("Yard", ["Wiki", "Docs", "Rose"], 1_300)])
        var p = Self.phone("Work", "Yard", with: first)
        _ = Edits.sync(&p, [first])
        Self.remove("Wiki", &p, in: "Work")
        Self.save("Fern", &p, in: "Yard")
        p.reconcile(with: Self.settings(["Garden"]))
        _ = Edits.sync(&p, [Self.mac([Self.space("Garden", ["Wiki", "Docs", "Rose"], 1_300)], updated: 2)])
        #expect(shown(p, "Garden") == ["Docs", "Fern", "Rose", "Wiki"] && shown(p, "Personal") == ["Mail"])
    }

    /// Also when another new space has the same tabs, or when the renamed one has none.
    @Test(arguments: [["Rose"], []]) func theSameListUnderAnotherNameIsTheRenamedSpace(tabs: [String]) {
        let first = Self.mac([Self.space("Yard", [], kept: tabs, 1_100)])
        var p = Self.phone("Yard", with: first)
        _ = Edits.sync(&p, [first])
        Self.save("Trip", &p, in: "Yard")
        p.reconcile(with: Self.settings(["Attic", "Garden"]))
        _ = Edits.sync(&p, [Self.mac([Self.space("Attic", tabs + ["Wiki"], 1_500), Self.space("Garden", [], kept: tabs, 1_100)], updated: 2)])
        #expect(shown(p, "Garden") == tabs + ["Trip"])
    }

    /// Two computers; the one that synced last shows two spaces with the same tabs. The one whose number isn't lower is the renamed one.
    @Test func prefersASpaceWhoseNumberIsntLower() {
        var other = Self.mac([Self.space("Yard", ["Rose"], 1_100)]), now = Self.mac([Self.space("Attic", ["Rose", "Tulip"], 900), Self.space("Garden", ["Rose", "Wiki"], 1_500)], updated: 2)
        (other.id, now.id) = ("other", "now")
        var p = Self.phone("Yard", with: other)
        _ = Edits.sync(&p, [other])
        Self.save("Trip", &p, in: "Yard")
        p.reconcile(with: Self.settings(["Attic", "Garden"]))
        _ = Edits.sync(&p, [other, now])
        #expect(shown(p, "Garden") == ["Rose", "Trip", "Wiki"] && shown(p, "Attic") == ["Rose", "Tulip"])
    }

    /// It went from Yard to Personal, and a Mac that didn't know that it had left Yard took it out of Personal. Then Yard is
    /// deleted as well, so there's no old place to put it back in.
    @Test func doesntPutATabBackInASpaceThatsGone() {
        var p = Self.phone("Yard", with: Self.yard)
        p.moved = [Moved(url: "https://mail.example.com/", from: "Yard", to: "Personal", out: 1_101)]
        p.reconcile(with: Self.settings([]))
        var now = Self.mac([], updated: 2)
        (now.spaces[0].tree, now.spaces[0].modified) = ([], 2_000)
        _ = Edits.sync(&p, [now])
        #expect(shown(p, "Personal") == [] && p.shownFavorites.isEmpty)
        #expect(p.closed.map(\.tab.title).sorted() == ["Mail", "Rose"])
    }

    /// The computers of the old repo aren't the new one's.
    @Test func anotherRepoHasOtherComputers() {
        var p = Self.phone("Yard", with: Self.yard)
        var other = Self.yard
        other.id = "other"
        _ = Edits.sync(&p, [other], repo: "me/other")
        #expect(p.heard.keys.sorted() == ["other"])
    }
}
