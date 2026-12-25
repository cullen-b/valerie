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
    static func settings(_ spaces: [String]) -> AppConfig { AppConfig(yaml: "spaces: [" + (["Personal"] + spaces).map { "{name: \($0)}" }.joined(separator: ", ") + "]\nmobile: {space: {position: last, \(sixTiles)}}") }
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

    /// The phone's owner does nothing. On the only Mac Work is deleted, and Yard, which was edited longer ago, gets its name. If Work's
    /// number was higher, the Mac takes it from the phone's old file. The phone then gives the Mac that space back, alone if it read the
    /// Mac's file from before that, or else together with what was in the old one.
    @Test(arguments: [[], ["Wiki"]], [(1_200, false), (1_200, true), (1_100, true)]) func aMacCanUseANameAgain(old: [String], then: (number: Int, late: Bool)) {
        let first = Self.mac([Self.space("Work", [], kept: old, then.number), Self.space("Yard", [], kept: ["Rose", "Tulip"], 1_100)])
        var p = Self.phone("Work", "Yard", with: first), file = Edits.sync(&p, [first])
        var m = Edits.Mac(Self.mac([Self.space("Work", [], kept: ["Rose", "Tulip"], 1_100)], updated: 2))
        let written = m.file, joins = then.number == 1_200 && then.late
        m.apply([file])
        #expect(has(m.file, "Work") == (then.number == 1_200 ? old : ["Rose", "Tulip"]))
        p.reconcile(with: Self.settings(["Work"]))
        if !then.late { file = Edits.sync(&p, [written], own: file) }
        for _ in 0..<3 {
            file = Edits.sync(&p, [m.file], own: file)
            m.apply([file])
        }
        let all = ["Rose", "Tulip"] + (joins ? old : [])
        #expect(has(m.file, "Work") == all && shown(p, "Work") == all && p.sharedSpace(named: "Yard") == nil)
        #expect(p.closed.map(\.tab.title) == (joins ? [] : old))
    }

    /// The same when the phone is back from a backup that has an older list of Work than it sent.
    @Test(arguments: [1_000, 1_150, 1_200]) func aRestoredPhoneGivesANameBackToo(before: Int) {
        func first(_ work: [String], _ number: Int) -> DeviceTabs { Self.mac([Self.space("Work", work, number), Self.space("Yard", [], kept: ["Rose", "Tulip"], 1_100)]) }
        var p = Self.phone("Work", "Yard", with: first(["Wiki"], before))
        _ = Edits.sync(&p, [first(["Wiki"], before)])
        let backup = p
        var file = Edits.sync(&p, [first(["Wiki", "Docs"], 1_300)]), m = Edits.Mac(Self.mac([Self.space("Work", [], kept: ["Rose", "Tulip"], 1_100)], updated: 3))
        m.apply([file])
        p = backup
        p.reconcile(with: Self.settings(["Work"]))
        for _ in 0..<3 {
            file = Edits.sync(&p, [m.file], own: file)
            m.apply([file])
        }
        #expect(has(m.file, "Work") == ["Docs", "Rose", "Tulip", "Wiki"] && shown(p, "Work") == has(m.file, "Work"))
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

    /// A list that a computer has goes up one below its number, so only one whose own list is older takes it. Then that one shows a number
    /// that no list had, and gets the real one.
    @Test func sendsAListBelowItsNumber() {
        func work(_ p: inout BrowserState, _ d: [DeviceTabs]) -> SyncedSpace { Edits.sync(&p, d).spaces.first { $0.name == "Work" }! }
        let first = Self.mac([Self.space("Work", ["Wiki"], 1_200)])
        var p = Self.phone("Work", with: first), behind = Self.mac([Self.space("Work", [], 0)])
        behind.id = "behind"
        for d in [[first], [first, behind], [behind], []] {
            let own = work(&p, d)
            #expect(own.modified == 1_199 && own.theirs == 1_200 && own.tree == [node("Wiki")])
        }
        let took = work(&p, [Self.mac([Self.space("Work", ["Wiki"], 1_199)], updated: 2)])
        #expect(took.modified == 1_200 && took.theirs == 1_200 && shown(p, "Work") == ["Wiki"])
        #expect(work(&p, [first]).modified == 1_199)
        Self.save("Trip", &p, in: "Work")
        let edited = work(&p, [first])
        #expect(edited.modified == 1_202 && edited.theirs == nil, "so that one below it isn't the number of the list before")
    }

    /// One Mac gave Work's name to Yard, and the other one still has both. What was removed from Work here isn't there again.
    @Test func aNameIsntFreeWhileAnotherMacHasTheOldSpace() {
        func mac(_ id: String, _ spaces: [SyncedSpace], _ updated: Int) -> DeviceTabs {
            var d = Self.mac(spaces, updated: updated)
            d.id = id
            return d
        }
        let old = [Self.space("Work", ["Wiki", "Docs"], 1_200), Self.space("Yard", ["Rose"], 1_100)]
        var p = Self.phone("Work", "Yard", with: mac("b", old, 1))
        _ = Edits.sync(&p, [mac("a", old, 1), mac("b", old, 1)])
        Self.remove("Docs", &p, in: "Work")
        p.reconcile(with: Self.settings(["Work"]))
        let file = Edits.sync(&p, [mac("a", [Self.space("Work", ["Rose"], 1_100)], 2), mac("b", old, 1)])
        #expect(shown(p, "Work")?.contains("Wiki") == true && has(file, "Work")?.contains("Docs") == false)
    }

    /// The phone edited Work and sent it before it read that Work is deleted and another space has its name. The Mac takes the phone's
    /// list over that space after it wrote its own file, and the phone gives it back: one it knew as Yard, with a tab more or
    /// not, or one that it never saw. It also reads the Mac's file from between the two.
    @Test(arguments: ["save", "remove", "move in"], [["Rose", "Tulip"], ["Rose", "Tulip", "Lily"], ["Lily"]]) func givesASpaceBackThatItSentAnOldListOver(edit: String, now: [String]) {
        let first = Self.mac([Self.space("Work", ["Wiki", "Docs"], 1_200), Self.space("Yard", ["Rose", "Tulip"], 1_100)])
        var p = Self.phone("Work", "Yard", with: first)
        _ = Edits.sync(&p, [first])
        switch edit {
        case "save": Self.save("Trip", &p, in: "Work")
        case "remove": Self.remove("Docs", &p, in: "Work")
        default:
            p.move(Edits.id("Mail", p), to: .kept, in: p.sharedSpace(named: "Work")!)
            p.trackChanges()
        }
        var file = Edits.sync(&p, [first]), m = Edits.Mac(Self.mac([Self.space("Work", now, now.count == 2 ? 1_100 : 1_190)], updated: 2))
        let written = m.file
        m.apply([file])
        #expect(has(m.file, "Work")?.contains("Lily") == false)
        p.reconcile(with: Self.settings(["Work"]))
        file = Edits.sync(&p, [written], own: file)
        for _ in 0..<3 { file = Edits.sync(&p, [m.file], own: file) }
        m.apply([file])
        _ = Edits.sync(&p, [m.file], own: file)
        #expect(Set(has(m.file, "Work")!).isSuperset(of: now) && shown(p, "Work") == has(m.file, "Work"))
        #expect(now == ["Lily"] || has(m.file, "Work") == now.sorted(), "and not the old space's tabs")
    }

    /// Wiki went from Work to Personal, or Mail the other way, and the Mac hasn't heard of it. Now Work is another space. Who takes the
    /// tab out of the list it's in can't think that it's still in the old one.
    @Test(arguments: [true, false]) func aMoveEndsWithItsSpace(out: Bool) {
        let first = Self.mac([Self.space("Work", ["Docs"], 1_200), Self.space("Yard", ["Rose", "Mail"], 1_100)])
        var p = Self.phone("Work", "Yard", with: first)
        _ = Edits.sync(&p, [first])
        p.moved = [Moved(url: "https://mail.example.com/", from: out ? "Work" : "Personal", to: out ? "Personal" : "Work", out: 9_000)]
        if !out {
            Self.remove("Mail", &p, in: "Personal")
            p.move(p.open("https://mail.example.com/", title: "Mail", in: 0), to: .kept, in: p.sharedSpace(named: "Work")!)
        }
        p.reconcile(with: Self.settings(["Work"]))
        var now = Self.mac([Self.space("Work", ["Rose", "Mail"], 1_100)], updated: 2)
        if !out { (now.spaces[0].tree, now.spaces[0].modified) = ([], 2_000) }
        _ = Edits.sync(&p, [now])
        #expect(p.moved.isEmpty && shown(p, "Work") == ["Mail", "Rose"])
    }

    // MARK: a Mac that went back

    static func lists(_ garden: [String], _ number: Int, _ rest: [SyncedSpace], personal: Int = 1_000, favorites: Int = 1_050, updated: Int = 2) -> DeviceTabs {
        var d = mac([space("Garden", garden, number)] + rest, updated: updated)
        if personal == 0 { (d.spaces[0].tree, d.spaces[0].modified) = ([], 0) }
        (d.favorites, d.favorites_modified) = (favorites == 1_050 ? [node("Star")] : [], favorites)
        return d
    }
    static let before = lists(["Fern", "Moss"], 1_300, [space("Work", ["Wiki"], 1_200), space("Yard", ["Rose"], 1_100)], updated: 1)
    static func garden(after now: DeviceTabs, and others: [DeviceTabs] = [], then: [DeviceTabs] = []) -> (phone: BrowserState, mac: DeviceTabs) {
        var p = phone("Garden", "Work", "Yard", with: before)
        _ = Edits.sync(&p, [before] + then)
        p.reconcile(with: settings(now.spaces.dropFirst().map(\.name)))
        var m = Edits.Mac(now)
        for _ in 0..<2 { m.apply([Edits.sync(&p, [m.file] + others)]) }
        return (p, m.file)
    }

    /// A Mac and its phones, and maybe another Mac. A Mac writes its file before it reads the others, as the desktop does.
    struct Home {
        var mac: Edits.Mac, other: Edits.Mac?, phones: [BrowserState], repo: [String: DeviceTabs] = [:], clock = 10_000
        let config: AppConfig
        init(_ d: DeviceTabs, phones: Int) {
            (mac, config) = (Edits.Mac(d), Names.settings(d.spaces.dropFirst().map(\.name)))
            self.phones = Array(repeating: BrowserState(), count: phones)
            for _ in 0..<2 { syncMac(); syncPhones() }
        }
        mutating func syncMac() {
            clock += 10
            mac.sync(&repo, clock)
            other?.sync(&repo, clock + 1)
        }
        mutating func syncPhones() {
            for n in phones.indices {
                let id = "phone\(n)"
                clock += 10
                phones[n].reconcile(with: config)
                phones[n].applyRemote(repo.values.filter { $0.id != id }.sorted { $0.id < $1.id }, own: repo[id], from: "me/valerie-sync")
                let file = phones[n].deviceTabs(name: id, id: id, now: clock)
                phones[n].sending(file)
                repo[id] = file
                phones[n].uploaded(file)
            }
        }
        /// What each device has in a space.
        func lists(_ space: String) -> [[String]] {
            [mac, other].compactMap { $0?.file.spaces.first { $0.name == space }.map { Edits.titles($0.tree + $0.kept).sorted() } }
                + phones.map { p in p.savedTabs(in: p.sharedSpace(named: space)!).map { p.tabs[$0]!.title }.sorted() }
        }
        mutating func pin(_ title: String, in space: Int = 0) {
            mac.file.spaces[space].tree.append(node(title))
            mac.edited.insert(mac.file.spaces[space].name)
        }
        /// What's saved on the Mac and on each phone, in all spaces and the favorites.
        var saved: [[String]] {
            [(mac.file.spaces.flatMap { Edits.titles($0.tree + $0.kept) } + Edits.titles(mac.file.favorites)).sorted()] + phones.map { p in
                (p.spaces.indices.filter { p.spaces[$0].kind == .shared }.flatMap { p.savedTabs(in: $0) } + p.shownFavorites).map { p.tabs[$0]!.title }.sorted()
            }
        }
    }

    /// The Mac can't read its state, or is back from a backup. It syncs, and someone pins a tab there before a phone does.
    @Test(arguments: ["no state", "a backup", "a backup from before the phone's last edit"], [1, 2]) func aMacThatWentBackKeepsAllTabs(what: String, phones: Int) {
        let start = Edits.mac([node("Mail"), node("Plan")], kept: [node("Low")], modified: 5_000, favorites: [node("Star")], favoritesModified: 5_000)
        var home = Home(start, phones: phones), all = ["Low", "Mail", "Plan", "Star"]
        switch what {
        case "no state": home.mac = Edits.Mac(Edits.mac([], modified: 0, favorites: [], favoritesModified: 0))
        case "a backup": home.mac = Edits.Mac(Edits.mac([node("Mail")], modified: 4_000, favorites: [], favoritesModified: 4_000))
        default:
            let backup = home.mac
            Self.save("Trip", &home.phones[0], in: "Personal")
            for _ in 0..<2 { home.syncPhones(); home.syncMac() }
            home.mac = backup
            all.append("Trip")
        }
        home.syncMac()
        home.pin("New")
        home.syncMac()
        for _ in 0..<3 { home.syncPhones(); home.syncMac() }
        #expect(home.saved == Array(repeating: (all + ["New"]).sorted(), count: phones + 1))
    }

    /// The phone's app was updated. The version before gave its edits a number that was only one higher, so one below that is the backup's.
    /// Setting up sync again doesn't change that.
    @Test(arguments: [false, true]) func anUpdatedPhoneGivesItsLastEditBack(setUpAgain: Bool) throws {
        func older(_ x: Any) -> Any {
            (x as? [String: Any])?.filter { $0.key != "closeUpTo" }.mapValues(older) ?? (x as? [Any])?.map(older) ?? x
        }
        var home = Home(Edits.mac([node("Mail"), node("Plan")], modified: 5_000), phones: 1)
        Self.save("Trip", &home.phones[0], in: "Personal")
        for _ in 0..<2 { home.syncPhones(); home.syncMac() }
        home.phones[0] = try JSONDecoder().decode(BrowserState.self, from: JSONSerialization.data(withJSONObject: older(JSONSerialization.jsonObject(with: JSONEncoder().encode(home.phones[0])))))
        if setUpAgain { home.phones[0].forgetSync() }
        for _ in 0..<2 { home.syncPhones(); home.syncMac() }
        home.mac = Edits.Mac(Edits.mac([node("Mail"), node("Plan")], modified: home.mac.file.spaces[0].modified - 1))
        home.syncMac()
        home.pin("New")
        home.syncMac()
        for _ in 0..<3 { home.syncPhones(); home.syncMac() }
        #expect(home.saved == [["Mail", "New", "Plan", "Trip"], ["Mail", "New", "Plan", "Trip"]])
    }

    /// With more spaces, and a tab pinned in each of them in turn.
    @Test(arguments: [true, false], 0..<3) func aMacThatWentBackKeepsAllSpaces(lost: Bool, pinsIn: Int) {
        func lists(_ old: Bool) -> DeviceTabs {
            let x = old && lost ? 0 : old ? 4_000 : 5_000, tabs = { (t: [String]) in old && lost ? [] : old ? Array(t.prefix(1)) : t }
            return Edits.mac(tabs(["Mail", "Plan"]).map(node), modified: x, favorites: [node("Star")], favoritesModified: x,
                             [Self.space("Work", tabs(["Wiki", "Docs"]), x + (x > 0 ? 100 : 0)), Self.space("Yard", [], kept: tabs(["Rose", "Fern"]), x + (x > 0 ? 200 : 0))])
        }
        var home = Home(lists(false), phones: 1)
        home.mac = Edits.Mac(lists(true))
        home.syncMac()
        home.pin("New", in: pinsIn)
        home.syncMac()
        for _ in 0..<3 { home.syncPhones(); home.syncMac() }
        #expect(home.saved == Array(repeating: ["Docs", "Fern", "Mail", "New", "Plan", "Rose", "Star", "Wiki"], count: 2))
    }

    /// The Macs are back from a backup and sync before anyone edits there: they take this phone's lists, so their old ones are over.
    @Test(arguments: ["remove", "remove most", "move", "move on the Mac", "edit", "never again"], [1, 2]) func aBackupUndoesNothing(what: String, macs: Int) {
        let start = Edits.mac([node("Mail"), node("Plan")], kept: [node("Low")], modified: 5_000, [Self.space("Work", ["Wiki", "Docs"], 5_100)])
        var home = Home(start, phones: 1)
        if macs == 2 { home.other = home.mac; home.other!.file.id = "mac2" }
        home.syncMac()
        let backup = (home.mac, home.other)
        if what == "move" {
            home.phones[0].move(Edits.id("Plan", home.phones[0]), to: .pinned, in: home.phones[0].sharedSpace(named: "Work")!)
            home.phones[0].trackChanges()
        } else if what == "move on the Mac" {
            home.mac.file.spaces[0].tree.removeLast()
            home.mac.edited.insert("Personal")
            home.pin("Plan", in: 1)
            home.syncMac()
        } else {
            Self.remove("Plan", &home.phones[0], in: "Personal")
            if what == "remove most" { Self.remove("Mail", &home.phones[0], in: "Personal") }
        }
        for _ in 0..<3 { home.syncPhones(); home.syncMac() }
        (home.mac, home.other) = backup
        if what == "edit" { Self.save("Trip", &home.phones[0], in: "Personal"); home.syncPhones() }
        home.syncMac()
        if what == "never again" {
            for _ in 0..<2 { home.syncPhones() }
            #expect(home.lists("Personal").last == ["Low", "Mail"])
            Self.save("Trip", &home.phones[0], in: "Personal")
            home.syncPhones()
            let sent = home.repo["phone0"]!.spaces[0]
            #expect(sent.theirs == nil && sent.modified > 5_000 && has(home.repo["phone0"]!, "Personal") == ["Low", "Mail", "Trip"])
            return
        }
        for _ in 0..<3 { home.syncPhones(); home.syncMac() }
        let personal = ["edit": ["Low", "Mail", "Trip"], "remove most": ["Low"]][what] ?? ["Low", "Mail"], work = what.hasPrefix("move") ? ["Docs", "Plan", "Wiki"] : ["Docs", "Wiki"]
        #expect(home.lists("Personal") == Array(repeating: personal, count: macs + 1))
        #expect(home.lists("Work") == Array(repeating: work, count: macs + 1))
    }

    /// A Mac lost its state, took this phone's lists back, and a tab moves there before this phone saw that. It's in one space then.
    @Test func aMacThatTookItsListsBackMovesATab() {
        var home = Home(Edits.mac([node("Mail")], modified: 5_000, [Self.space("Work", ["Wiki"], 5_100), Self.space("Yard", [], kept: ["Rose", "Tulip"], 5_200)]), phones: 1)
        home.mac = Edits.Mac(Edits.mac([], modified: 0, [Self.space("Work", [], 0), Self.space("Yard", [], 0)]))
        home.syncMac()
        home.syncPhones()
        home.syncMac()
        home.mac.file.spaces[2].kept.removeFirst()
        home.pin("Rose", in: 1)
        home.mac.edited.insert("Yard")
        for _ in 0..<3 { home.syncPhones(); home.syncMac() }
        #expect(home.lists("Yard") == [["Tulip"], ["Tulip"]])
        #expect(home.lists("Work") == [["Rose", "Wiki"], ["Rose", "Wiki"]])
    }

    /// A Mac lost its state, and has Work in two cases. The phone's list normally goes up with 0 then, but this Mac needs it.
    @Test func aMacThatLostASpaceWithTwoNamesGetsItBack() {
        let first = Self.mac([Self.space("Work", ["Wiki"], 1_200)])
        var p = Self.phone("Work", with: first), file = Edits.sync(&p, [first]), m = Edits.Mac(Self.mac([Self.space("Work", [], 0), Self.space("work", [], 0)], updated: 2))
        for _ in 0..<2 {
            file = Edits.sync(&p, [m.file], own: file)
            m.apply([file])
        }
        #expect(shown(p, "Work") == ["Wiki"] && has(m.file, "Work") == ["Wiki"])
    }

    /// A Mac lost its state, took Work back one below its number and renamed it before this phone looked. A tab that was saved here goes along.
    @Test func aSpaceThatWasTakenBackAndRenamedKeepsItsEdits() {
        let first = Self.mac([Self.space("Work", ["Wiki"], 1_200)])
        var p = Self.phone("Work", with: first), file = Edits.sync(&p, [first]), m = Edits.Mac(Self.mac([Self.space("Work", [], 0)], updated: 2))
        m.apply([file])
        #expect(m.file.spaces[1].modified == 1_199)
        m.file.spaces[1].name = "Garden"
        Self.save("Trip", &p, in: "Work")
        for _ in 0..<2 {
            p.reconcile(with: Self.settings(["Garden"]))
            file = Edits.sync(&p, [m.file], own: file)
            m.apply([file])
        }
        #expect(shown(p, "Garden") == ["Trip", "Wiki"] && has(m.file, "Garden") == ["Trip", "Wiki"] && shown(p, "Personal") == ["Mail"])
    }

    // MARK: another phone with an older version

    /// The file of a phone whose app doesn't know that a list can go up one below its number.
    static func older(_ spaces: [SyncedSpace], updated: Int) -> DeviceTabs {
        DeviceTabs(device: "Old phone", id: "old", updated: updated, spaces: spaces, mobile: space("Mobile", [], 0))
    }

    /// It would take a number one lower for an older list, and bring back what was removed from it. So it gets the real one, until its
    /// file is more than 30 days old: then it's off, or gone for good.
    @Test(arguments: [0, 30], [0, 1]) func anOlderPhoneGetsTheRealNumber(days: Int, seconds: Int) {
        let age = days * 86_400 + seconds, real = age <= 30 * 86_400, now = 100 * 86_400, first = Self.mac([Self.space("Work", ["Wiki", "Docs"], 1_200)], updated: now), old = Self.older(first.spaces, updated: now - age)
        var p = Self.phone("Work", with: first)
        _ = Edits.sync(&p, [first, old])
        let then = Self.mac([Self.space("Work", ["Wiki"], 1_300)], updated: now), file = Edits.sync(&p, [then, old])
        let numbers = real ? [1_000, 1_300] : [999, 1_299]
        #expect(file.spaces.prefix(2).map(\.modified) == numbers)
        #expect(file.spaces.prefix(2).map(\.theirs) == [1_000, 1_300])
        #expect(file.below == true && has(file, "Work") == ["Wiki"])
    }

    /// It was off for a long time, and then it gets the update. The lists keep their real number until someone edits them.
    @Test func anOlderPhoneComesBackAndGetsTheUpdate() {
        let now = 100 * 86_400
        func mac(_ tree: [String], _ number: Int) -> DeviceTabs { Self.mac([Self.space("Work", tree, number)], updated: now) }
        func work(_ p: inout BrowserState, _ d: [DeviceTabs]) -> Int { Edits.sync(&p, d).spaces[1].modified }
        let first = mac(["Wiki"], 1_200)
        var p = Self.phone("Work", with: first), old = Self.older(first.spaces, updated: now - 40 * 86_400)
        #expect(work(&p, [first, old]) == 1_199)
        old.updated = now
        #expect(work(&p, [first, old]) == 1_200)
        old.below = true
        #expect(work(&p, [first, old]) == 1_200)
        #expect(work(&p, [mac(["Wiki", "Docs"], 1_300), old]) == 1_299)
    }

    /// Computers' files never have that field, and that changes nothing.
    @Test func aMacIsNoOlderPhone() {
        let first = Self.mac([Self.space("Work", ["Wiki"], 1_200)])
        var p = Self.phone("Work", with: first)
        #expect(first.below == nil && Edits.sync(&p, [first]).spaces[1].modified == 1_199)
    }

    /// One that stays in the repo for ever doesn't keep a Mac that lost its state from getting its tabs back.
    @Test func aMacGetsItsTabsBackBesideAFileOfLongAgo() {
        let start = Edits.mac([node("Mail"), node("Plan")], modified: 5_000)
        var home = Home(start, phones: 1)
        home.repo["old"] = Self.older(start.spaces, updated: 0)
        home.clock = 31 * 86_400
        for _ in 0..<2 { home.syncMac(); home.syncPhones() }
        home.mac = Edits.Mac(Edits.mac([], modified: 0))
        home.syncMac()
        home.pin("New")
        home.syncMac()
        for _ in 0..<3 { home.syncPhones(); home.syncMac() }
        #expect(home.saved == [["Mail", "New", "Plan"], ["Mail", "New", "Plan"]])
    }

    /// Yard was deleted on the Mac and then Work renamed or deleted, and the Mac took this phone's Work back before it looked. Yard's tabs
    /// don't go to Work, because the Mac wouldn't know.
    @Test(arguments: [["Garden"], []]) func aDeletedSpaceDoesntJoinOneThatCameBack(left: [String]) {
        let first = Self.mac([Self.space("Work", ["Wiki"], 1_200), Self.space("Yard", [], kept: ["Rose"], 1_100)])
        var p = Self.phone("Work", "Yard", with: first), file = Edits.sync(&p, [first]), m = Edits.Mac(first)
        m.file.spaces = [first.spaces[0]] + left.map { Self.space($0, ["Wiki"], 1_200) }
        m.apply([file])
        for _ in 0..<3 {
            p.reconcile(with: Self.settings(left))
            file = Edits.sync(&p, [m.file], own: file)
            m.apply([file])
        }
        for s in ["Personal", "Garden", "Work", "Yard"] {
            let here = shown(p, s) ?? [], there = has(m.file, s) ?? []
            #expect(here == there, "\(s)")
            #expect(!here.contains("Rose"))
        }
    }

    /// The settings had dropped Yard before, the Mac gave it Work's name and took this phone's Work over it, and then the settings drop
    /// Work too. Yard's tabs are only here then, so they stay in sight.
    @Test func aDroppedSpaceJoinsTheOneWhoseNameItGot() {
        let first = Self.mac([Self.space("Work", ["Wiki"], 1_200), Self.space("Yard", ["Rose"], 1_100)])
        var p = Self.phone("Work", "Yard", with: first), file = Edits.sync(&p, [first]), m = Edits.Mac(first)
        p.reconcile(with: Self.settings(["Work"]))
        file = Edits.sync(&p, [first], own: file)
        m.file.spaces = [first.spaces[0], Self.space("Work", ["Rose"], 1_100)]
        m.apply([file])
        #expect(has(m.file, "Work") == ["Wiki"])
        p.reconcile(with: Self.settings([]))
        _ = Edits.sync(&p, [m.file], own: file)
        #expect(shown(p, "Work") == ["Rose", "Wiki"] && shown(p, "Yard") == nil)
    }

    /// The other phone's file has that tab in a list that went up one below its number, and it did have it.
    @Test func aTabRemovedOnOnePhoneGoesFromTheOther() {
        var home = Home(Edits.mac([node("Mail"), node("Plan")], modified: 5_000), phones: 2)
        Self.remove("Plan", &home.phones[1], in: "Personal")
        for _ in 0..<3 { home.syncPhones(); home.syncMac() }
        #expect(home.saved == [["Mail"], ["Mail"], ["Mail"]])
    }

    /// The last tab goes from a space that the settings don't name, so nothing here keeps the space but that the Mac hasn't heard.
    @Test func emptiesASpaceThatOnlyTheMacHas() {
        let first = Self.mac([Self.space("Shed", ["Lamp"], 1_200)])
        var p = Self.phone(with: first), m = Edits.Mac(first), file = Edits.sync(&p, [first])
        Self.remove("Lamp", &p, in: "Shed")
        p.reconcile(with: Self.settings([]))
        file = Edits.sync(&p, [first], own: file)
        m.apply([file])
        _ = Edits.sync(&p, [m.file], own: file)
        p.reconcile(with: Self.settings([]))
        #expect(has(m.file, "Shed") == [] && p.sharedSpace(named: "Shed") == nil && p.closed.map(\.tab.title) == ["Lamp"])
    }

    /// What happens to spaces otherwise: Fern was removed from Garden on the Mac, and it stays removed.
    @Test(arguments: [
        "nothing": [space("Work", ["Wiki"], 1_200), space("Yard", ["Rose"], 1_100)],
        "an edit": [space("Work", ["Wiki", "Docs"], 4_000), space("Yard", ["Rose"], 1_100)],
        "a new space": [space("Work", ["Wiki"], 1_200), space("Yard", ["Rose"], 1_100), space("Shed", [], 0)],
        "renamed": [space("Work", ["Wiki"], 1_200), space("Shed", ["Rose"], 1_100)],
        "deleted": [space("Yard", ["Rose"], 1_100)],
        "deleted and made again": [space("Work", [], 0), space("Yard", ["Rose"], 1_100)],
        "a name used again": [space("Work", ["Rose"], 1_100)],
        "a name used again after an edit": [space("Work", ["Rose", "Tulip"], 1_150)],
        "names changed places": [space("Work", ["Rose"], 1_100), space("Yard", ["Wiki"], 1_200)],
    ]) func anOrdinaryMacDidntGoBack(what: String, rest: [SyncedSpace]) {
        let (p, mac) = Self.garden(after: Self.lists(["Moss"], 5_000, rest))
        #expect(shown(p, "Garden") == ["Moss"] && has(mac, "Garden") == ["Moss"])
    }

    /// Work, made again, has a tab that was pinned before its first sync, so it has no number. The phone doesn't know that the name went to
    /// a new space, and keeps both lists.
    @Test func aSpaceThatWasMadeAgainJoinsTheOldOne() {
        let (p, mac) = Self.garden(after: Self.lists(["Moss"], 5_000, [Self.space("Work", ["Lily"], 0), Self.space("Yard", ["Rose"], 1_100)]))
        #expect(shown(p, "Work") == ["Lily", "Wiki"] && has(mac, "Work") == ["Lily", "Wiki"])
    }

    /// Nor did one that slept, which still has its old lists.
    @Test func aMacThatSleptDidntGoBack() {
        var asleep = Self.before
        asleep.id = "asleep"
        let rest = [Self.space("Work", ["Wiki"], 1_200), Self.space("Yard", ["Rose"], 1_100)]
        #expect(shown(Self.garden(after: Self.lists(["Moss"], 5_000, rest), and: [asleep], then: [asleep]).phone, "Garden") == ["Moss"])
    }

    // MARK: names that differ only in case

    /// Yard is deleted on a Mac that has both. `work`, which shares a tab with it, isn't Yard under a name that's free: an edit of the two stays.
    @Test func oneOfTwoSpacesWhoseNamesDifferInCaseIsntAnother() {
        let both = [Self.space("Work", ["Wiki", "Docs"], 5_550), Self.space("work", ["Rose", "Tulip"], 5_549)]
        let first = Self.mac(both + [Self.space("Yard", ["Rose"], 5_000)])
        var p = Self.phone("Work", "Yard", with: first)
        _ = Edits.sync(&p, [first])
        Self.save("Trip", &p, in: "Work")
        Self.remove("Docs", &p, in: "Work")
        p.reconcile(with: Self.settings(["Work"]))
        _ = Edits.sync(&p, [Self.mac(both, updated: 2)])
        #expect(shown(p, "Work") == ["Rose", "Trip", "Tulip", "Wiki"])
    }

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
        p.reconcile(with: AppConfig(yaml: "spaces: [{name: Personal}, {name: Work}, {name: Yard}]\nmobile: {space: {name: Work, position: last, \(sixTiles)}}"))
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

    /// Yard was deleted and made again after the backup, so what the phone sent for it since has a lower number than the backup knows.
    @Test func aRestoredPhoneKeepsATabInASpaceThatWasMadeAgain() {
        var p = Self.phone("Yard", with: Self.yard)
        _ = Edits.sync(&p, [Self.yard])
        let backup = p
        p.reconcile(with: Self.settings([]))
        _ = Edits.sync(&p, [Self.mac([], updated: 2)])
        var m = Edits.Mac(Self.mac([Self.space("Yard", [], 0)], updated: 3))
        p.reconcile(with: Self.settings(["Yard"]))
        _ = Edits.sync(&p, [m.file])
        Self.save("Trip", &p, in: "Yard")
        var file = Edits.sync(&p, [m.file])
        file.updated = 2
        #expect(file.spaces.first { $0.name == "Yard" }?.modified == 2)
        p = backup
        m.apply([Edits.sync(&p, [m.file], own: file)])
        #expect(shown(p, "Yard") == ["Trip"] && has(m.file, "Yard") == ["Trip"])
    }

    /// Work got a newer list after the backup, then Yard got its name. The phone's own file still has Work's, which isn't an edit.
    @Test func aRestoredPhoneDoesntSendAnOldListOverASpaceWithAUsedName() {
        func first(_ work: [String], _ number: Int) -> DeviceTabs { Self.mac([Self.space("Work", work, number), Self.space("Yard", ["Rose", "Tulip"], 1_100)]) }
        var p = Self.phone("Work", "Yard", with: first(["Wiki"], 1_000))
        _ = Edits.sync(&p, [first(["Wiki"], 1_000)])
        let backup = p
        var file = Edits.sync(&p, [first(["Wiki", "Docs"], 1_200)])
        file.updated = 2
        p = backup
        p.reconcile(with: Self.settings(["Work"]))
        var m = Edits.Mac(Self.mac([Self.space("Work", ["Rose", "Tulip"], 1_100)], updated: 3))
        for _ in 0..<2 {
            file = Edits.sync(&p, [m.file], own: file)
            m.apply([file])
        }
        #expect(has(m.file, "Work") == ["Rose", "Tulip"] && shown(p, "Work") == ["Rose", "Tulip"])
    }

    /// With two Macs the list in its own file may be either's. The one with the older list didn't go back, and what was removed there stays removed.
    @Test func aRestoredPhoneDoesntBlameTheMacThatIsBehind() {
        func mac(_ id: String, _ yard: [String], _ number: Int, work: [String], _ workNumber: Int) -> DeviceTabs {
            var d = Self.mac([Self.space("Yard", yard, number), Self.space("Work", work, workNumber)])
            d.id = id
            return d
        }
        let a = mac("a", ["Rose"], 1_100, work: ["Wiki", "Docs"], 1_150), b = mac("b", ["Rose"], 1_100, work: ["Wiki", "Docs"], 1_150)
        var p = Self.phone("Yard", "Work", with: a)
        _ = Edits.sync(&p, [a, b])
        let backup = p
        let file = Edits.sync(&p, [a, mac("b", ["Rose", "Fern"], 1_200, work: ["Wiki", "Docs"], 1_150)])
        p = backup
        _ = Edits.sync(&p, [mac("a", ["Rose"], 1_100, work: ["Wiki"], 2_000), mac("b", ["Rose", "Fern", "Moss"], 1_300, work: ["Wiki", "Docs"], 1_150)], own: file)
        #expect(shown(p, "Yard") == ["Fern", "Moss", "Rose"] && shown(p, "Work") == ["Wiki"])
    }

    /// An upload failed after Yard was deleted, so the phone's old file is still there. It isn't a later one, and Trip, which went to
    /// Personal and was removed there, stays gone.
    @Test func itsOwnOldFileIsntNews() {
        var (p, file) = Self.restored()
        p = Self.phone("Yard", with: Self.yard)
        Self.save("Trip", &p, in: "Yard")
        file = Edits.sync(&p, [Self.yard])
        p.reconcile(with: Self.settings([]))
        _ = Edits.sync(&p, [Self.mac([], updated: 2)], own: file)
        #expect(shown(p, "Personal") == ["Mail", "Trip"])
        Self.remove("Trip", &p, in: "Personal")
        _ = Edits.sync(&p, [Self.mac([], updated: 2)], own: file)
        #expect(shown(p, "Personal") == ["Mail"])
    }

    /// Nor is it when the Mac's newer list came in between, so that the phone doesn't remember sending that one.
    @Test func itsOwnOldFileHasALowerNumber() {
        func yard(_ kept: [String], _ number: Int) -> DeviceTabs { Self.mac([Self.space("Yard", [], kept: kept, number)]) }
        var p = Self.phone("Yard", with: Self.yard)
        Self.save("Trip", &p, in: "Yard")
        let file = Edits.sync(&p, [Self.yard])
        _ = Edits.sync(&p, [yard(["Rose", "Trip"], 1_200)], own: file, answered: false)
        _ = Edits.sync(&p, [yard(["Rose"], 1_300)], own: file)
        #expect(shown(p, "Yard") == ["Rose"])
    }

    /// The Mac removed Tulip after the backup, and the phone saved it again. A newer list from the Mac that never had that one
    /// doesn't say that it was removed once more.
    @Test func aRestoredPhoneDoesntKnowWhatTheMacHas() {
        func yard(_ kept: [String], _ number: Int) -> DeviceTabs { Self.mac([Self.space("Yard", [], kept: kept, number)]) }
        var p = Self.phone("Yard", with: yard(["Rose", "Tulip"], 1_100))
        _ = Edits.sync(&p, [yard(["Rose", "Tulip"], 1_100)])
        let backup = p
        _ = Edits.sync(&p, [yard(["Rose"], 1_200)])
        Self.save("Tulip", &p, in: "Yard")
        let file = Edits.sync(&p, [yard(["Rose"], 1_200)])
        p = backup
        _ = Edits.sync(&p, [yard(["Rose", "Fern"], 1_300)], own: file)
        #expect(shown(p, "Yard") == ["Fern", "Rose", "Tulip"])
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
        #expect(q.closed.map(\.tab.title) == ["Tulip"], "it can be reopened")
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
