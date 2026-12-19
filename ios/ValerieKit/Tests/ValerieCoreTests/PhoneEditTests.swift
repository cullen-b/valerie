import Foundation
import Testing
@testable import ValerieCore

/// What the phone's edits do to a Mac's saved tabs. Each case ends in the file the phone would send; `cargo test
/// ios_compat` gives that file to the Mac's own `apply_remote` and checks that the Mac ends up with `expected`.
struct PhoneEdits {
    struct Case: Codable, Equatable { var name: String; var mac, phone, expected: DeviceTabs }

    static func mac(_ tree: [SyncNode], kept: [SyncNode] = [], modified: Int, favorites: [SyncNode] = [], favoritesModified: Int = 0, _ more: [SyncedSpace] = []) -> DeviceTabs {
        DeviceTabs(device: "Mac", id: "mac", updated: 1, spaces: [SyncedSpace(name: "Personal", tree: tree, kept: kept, modified: modified)] + more,
                   favorites: favorites, favoritesModified: favoritesModified)
    }

    /// A phone that synced with `mac` and has nothing of its own.
    static func phone(after mac: DeviceTabs) -> BrowserState {
        var s = BrowserState()
        s.reconcile(with: .standard)
        s.applyRemote([mac], from: "me/valerie-sync")
        return s
    }

    /// `answered` is off when the phone never hears whether its file arrived; `own` is what it then finds there of its own.
    static func sync(_ s: inout BrowserState, _ devices: [DeviceTabs], own: DeviceTabs? = nil, repo: String = "me/valerie-sync", answered: Bool = true) -> DeviceTabs {
        s.applyRemote(devices, own: own, from: repo)
        let file = s.deviceTabs(name: "Phone", id: "phone", now: 1)
        s.sending(file)
        if answered { s.uploaded(file) }
        return file
    }

    static func id(_ title: String, _ s: BrowserState) -> TabID { s.tabs.values.first { $0.pinnedURL == "https://\(title.lowercased()).example.com/" }!.id }

    static func pin(_ title: String, _ s: inout BrowserState, to place: TabPlace = .pinned) {
        s.move(s.open("https://\(title.lowercased()).example.com/", title: title, in: 0), to: place, in: 0)
        s.trackChanges()
    }

    static func remove(_ title: String, _ s: inout BrowserState) {
        s.remove(id(title, s))
        s.trackChanges()
    }

    static func cases() -> [Case] {
        var out: [Case] = []
        let reading = SyncNode.folder(name: "Reading", children: [node("News"), node("Blog")])
        let start = mac([node("Mail"), reading], kept: [node("Docs")], modified: 1_000, favorites: [node("Music")], favoritesModified: 900)

        var p = phone(after: start)
        for t in ["Mail", "News", "Docs", "Music"] {
            let i = id(t, p)
            p.activate(i)
            p.tabs[i]?.url = "https://elsewhere.example.com/"
            p.close(i, homeTitle: t)
            p.trackChanges()
        }
        out.append(Case(name: "closing pinned, kept and favorite tabs keeps them on the Mac", mac: start, phone: sync(&p, [start]), expected: start))

        remove("News", &p)
        remove("Music", &p)
        out.append(Case(name: "removing a saved tab takes away that one only", mac: start, phone: sync(&p, [start]),
                        expected: mac([node("Mail"), .folder(name: "Reading", children: [node("Blog")])], kept: [node("Docs")], modified: 1_001, favoritesModified: 901)))

        // Five pins and a favorite made on the Mac while the phone had no signal.
        let five = mac([node("One"), node("Mail"), node("Two"), .folder(name: "Reading", children: [node("News"), node("Three"), node("Blog")]), node("Four")],
                       kept: [node("Docs"), node("Five")], modified: 2_000, favorites: [node("Music"), node("Radio")], favoritesModified: 2_100)
        p = phone(after: start)
        pin("Trip", &p)
        remove("Docs", &p)
        pin("Maps", &p, to: .favorites)
        out.append(Case(name: "an old phone's edits join the Mac's newer pins", mac: five, phone: sync(&p, [five]),
                        expected: mac([node("One"), node("Mail"), node("Two"), .folder(name: "Reading", children: [node("News"), node("Three"), node("Blog")]), node("Trip"), node("Four")],
                                      kept: [node("Five")], modified: 2_001, favorites: [node("Music"), node("Maps"), node("Radio")], favoritesModified: 2_101)))

        // Both were offline and the phone is back first: it can't know about the five pins yet.
        p = phone(after: start)
        pin("Trip", &p)
        out.append(Case(name: "the phone is back online before the Mac", mac: five, phone: sync(&p, [start]), expected: five))
        out.append(Case(name: "and adds its pin once the Mac is back too", mac: five, phone: sync(&p, [five]),
                        expected: mac([node("One"), node("Mail"), node("Two"), .folder(name: "Reading", children: [node("News"), node("Three"), node("Blog")]), node("Trip"), node("Four")],
                                      kept: [node("Docs"), node("Five")], modified: 2_001, favorites: five.favorites, favoritesModified: 2_100)))

        p = phone(after: start)
        let folder = p.spaces[0].pinned[1].id
        p.remove(folder)
        p.rename(id("Mail", p), to: "Post")
        p.move(id("Docs", p), to: .pinned, in: 0, at: 0)
        p.trackChanges()
        out.append(Case(name: "a folder removed on the phone stays for what the Mac put in it", mac: five, phone: sync(&p, [five]),
                        expected: mac([node("One"), node("Docs"), .tab(title: "Mail", url: "https://mail.example.com/", customTitle: "Post"), node("Two"), .folder(name: "Reading", children: [node("Three")]), node("Four")],
                                      kept: [node("Five")], modified: 2_001, favorites: five.favorites, favoritesModified: 2_100)))

        // Tabs from before sync kept times: nothing on the Mac has a time yet.
        let untimed = mac([node("Mail"), reading], kept: [node("Docs")], modified: 0, favorites: [node("Music")])
        var fresh = BrowserState()
        fresh.reconcile(with: .standard)
        fresh.trackChanges()
        pin("Trip", &fresh)
        let alone = sync(&fresh, [])
        out.append(Case(name: "a phone that has seen no other device never overrides one", mac: untimed, phone: alone, expected: untimed))
        out.append(Case(name: "a phone with pins joins a Mac whose pins have no time", mac: untimed, phone: sync(&fresh, [untimed]),
                        expected: mac([node("Mail"), reading, node("Trip")], kept: [node("Docs")], modified: 1, favorites: [node("Music")])))
        p = phone(after: untimed)
        out.append(Case(name: "an empty phone takes pins that have no time", mac: untimed, phone: sync(&p, [untimed]), expected: untimed))
        pin("Trip", &p)
        pin("Maps", &p, to: .favorites)
        out.append(Case(name: "its first edit adds to pins that have no time", mac: untimed, phone: sync(&p, [untimed]),
                        expected: mac([node("Mail"), reading, node("Trip")], kept: [node("Docs")], modified: 1, favorites: [node("Music"), node("Maps")], favoritesModified: 1)))
        // The space was empty everywhere when the phone joined; a second Mac brings its tabs later.
        p = phone(after: mac([], modified: 0))
        pin("Trip", &p)
        out.append(Case(name: "pins without a time that turn up later count too", mac: untimed, phone: sync(&p, [mac([], modified: 0), untimed]),
                        expected: mac([node("Mail"), reading, node("Trip")], kept: [node("Docs")], modified: 1, favorites: [node("Music")])))

        // Signed in again with another token, after the Mac dropped a pin, a folder and a favorite.
        p = phone(after: start)
        let fewer = mac([node("Mail")], modified: 3_000, favoritesModified: 3_000)
        out.append(Case(name: "connecting to the same repo again brings nothing back", mac: fewer, phone: sync(&p, [fewer]), expected: fewer))
        p = phone(after: start)
        pin("Trip", &p)
        out.append(Case(name: "connecting again keeps an edit that wasn't sent yet", mac: fewer, phone: sync(&p, [fewer]),
                        expected: mac([node("Mail"), node("Trip")], modified: 3_001, favoritesModified: 3_000)))
        p = phone(after: start)
        let elsewhere = mac([node("Work")], modified: 4_000)
        out.append(Case(name: "another repo is met for the first time: the phone's tabs join", mac: elsewhere, phone: sync(&p, [elsewhere], repo: "me/other"),
                        expected: mac([node("Work"), node("Mail"), reading], kept: [node("Docs")], modified: 4_001, favorites: [node("Music")], favoritesModified: 1)))

        // Two spaces: a tab that leaves one on the phone arrives in the other.
        func work(_ tree: [SyncNode], _ modified: Int) -> SyncedSpace { SyncedSpace(name: "Work", tree: tree, modified: modified) }
        let two = mac([node("Mail")], modified: 1_000, favorites: [node("Music")], favoritesModified: 900, [work([node("Plan"), node("Wiki")], 1_100)])
        p = phone(after: two)
        p.move(id("Plan", p), to: .pinned, in: 0)
        p.move(id("Music", p), to: .kept, in: workSpace(p))
        p.trackChanges()
        out.append(Case(name: "tabs moved between spaces, and from the favorites", mac: two, phone: sync(&p, [two]),
                        expected: mac([node("Mail"), node("Plan")], modified: 1_001, favoritesModified: 901, [SyncedSpace(name: "Work", tree: [node("Wiki")], kept: [node("Music")], modified: 1_101)])))
        p = phone(after: two)
        p.move(id("Plan", p), to: .pinned, in: p.spaces.firstIndex { $0.kind == .mobile }!)
        p.move(id("Music", p), to: .today, in: p.spaces.firstIndex { $0.kind == .mobile }!)
        let split = id("Wiki", p)
        p.activate(p.open("https://today.example.com/", in: 0))
        p.place(split, leading: true)
        p.trackChanges()
        out.append(Case(name: "a saved tab put in Mobile, or beside a page in another space, stays saved", mac: two, phone: sync(&p, [two]), expected: two))

        // The Mac put a tab in a folder that the phone renamed meanwhile.
        p = phone(after: start)
        p.rename(p.spaces[0].pinned[1].id, to: "Papers")
        p.trackChanges()
        out.append(Case(name: "a folder renamed on the phone keeps what the Mac put in it", mac: five, phone: sync(&p, [five]),
                        expected: mac([node("One"), node("Mail"), node("Two"), .folder(name: "Papers", children: [node("News"), node("Three"), node("Blog")]), node("Four")],
                                      kept: [node("Docs"), node("Five")], modified: 2_001, favorites: five.favorites, favoritesModified: 2_100)))
        // The same address three times; the phone removes one, and the Mac has added another since.
        let same = mac([node("Mail"), .folder(name: "F", children: [node("Mail")])], kept: [node("Mail")], modified: 1_000)
        p = phone(after: same)
        p.remove(BrowserState.ids(in: p.spaces[0].pinned)[1])
        p.trackChanges()
        let more = mac([node("Mail"), .folder(name: "F", children: [node("Mail"), node("Mail")])], kept: [node("Mail")], modified: 2_000)
        // Which one can't be told apart, but three of the four stay.
        out.append(Case(name: "removing one of several copies takes away one", mac: more, phone: sync(&p, [more]),
                        expected: mac([node("Mail"), .folder(name: "F", children: [])], kept: [node("Mail"), node("Mail")], modified: 2_001)))

        // The phone removes a tab, a folder with its tabs and a favorite, sends that, and sleeps. The Mac takes it, and then
        // someone saves them there again: that's the newer decision.
        let again = mac([node("Mail"), reading, node("News")], kept: [node("Docs")], modified: 5_000, favorites: [node("Music")], favoritesModified: 5_000)
        p = phone(after: start)
        let backup = p
        p.remove(p.spaces[0].pinned[1].id)
        remove("Music", &p)
        var unanswered = p
        let without = sync(&p, [start])
        let took = mac([node("Mail")], kept: [node("Docs")], modified: 1_001, favoritesModified: 901)
        out.append(Case(name: "a folder and a favorite are removed on the phone", mac: start, phone: without, expected: took))
        out.append(Case(name: "a removal that went up isn't repeated when the Mac saves the tabs again", mac: again, phone: sync(&p, [again]), expected: again))
        _ = sync(&unanswered, [start], answered: false)
        out.append(Case(name: "nor when the phone never heard that it went up", mac: again, phone: sync(&unanswered, [again], own: without), expected: again))
        // Back from a backup in which the removal was only just made, long after it went up and the tabs were saved again.
        var restored = backup
        remove("News", &restored)
        out.append(Case(name: "nor after the phone is restored from an old backup", mac: again, phone: sync(&restored, [again], own: sync(&p, [again])), expected: again))
        // One that never went up still counts, and so does a second one after the first came back.
        p = phone(after: start)
        remove("News", &p)
        out.append(Case(name: "a removal that never went up is made on the Mac's newer list", mac: again, phone: sync(&p, [again]),
                        expected: mac([node("Mail"), .folder(name: "Reading", children: [node("Blog")]), node("News")], kept: [node("Docs")], modified: 5_001, favorites: [node("Music")], favoritesModified: 5_000)))

        // Stop Syncing, remove and add things, and connect to the same repo again.
        p = phone(after: start)
        p.forgetSync()
        remove("News", &p)
        remove("Music", &p)
        pin("Trip", &p)
        let unplugged = p
        out.append(Case(name: "what was removed while sync was off stays on the Mac after connecting again", mac: start, phone: sync(&p, [start], own: without),
                        expected: mac([node("Mail"), .folder(name: "Reading", children: [node("News"), node("Blog")]), node("Trip")], kept: [node("Docs")], modified: 1_002, favorites: [node("Music")], favoritesModified: 902)))
        p = unplugged
        out.append(Case(name: "also when the Mac has changed since", mac: five, phone: sync(&p, [five]),
                        expected: mac([node("One"), node("Mail"), node("Two"), .folder(name: "Reading", children: [node("News"), node("Three"), node("Blog")]), node("Trip"), node("Four")],
                                      kept: [node("Docs"), node("Five")], modified: 2_001, favorites: five.favorites, favoritesModified: 2_100)))

        // A space that no computer shows yet: the tab stays where computers have it, and a copy waits in the new space.
        p = phone(after: start)
        p.move(id("News", p), to: .pinned, in: workSpace(p))
        p.trackChanges()
        out.append(Case(name: "a tab moved to a space that the Mac doesn't have yet stays in its list", mac: start, phone: sync(&p, [start]), expected: start))

        // Spaces renamed and deleted on the Mac. The phone had an edit in the renamed one that wasn't sent yet.
        let garden = [node("Rose"), node("Tulip")]
        let old = mac([node("Mail")], modified: 1_000, [SyncedSpace(name: "Yard", tree: garden, modified: 1_200)])
        func settings(_ names: String...) -> AppConfig { AppConfig(yaml: "spaces: [" + names.map { "{name: \($0)}" }.joined(separator: ", ") + "]") }
        func phoneWithYard() -> BrowserState {
            var s = BrowserState()
            s.reconcile(with: settings("Personal", "Yard"))
            s.applyRemote([old], from: "me/valerie-sync")
            return s
        }
        p = phoneWithYard()
        p.move(p.open("https://fern.example.com/", title: "Fern", in: 1), to: .pinned, in: 1)
        p.trackChanges()
        p.reconcile(with: settings("Personal", "Garden"))
        let renamed = mac([node("Mail")], modified: 1_000, [SyncedSpace(name: "Garden", tree: garden, modified: 1_200)])
        out.append(Case(name: "a space renamed on the Mac isn't made again", mac: renamed, phone: sync(&p, [renamed]),
                        expected: mac([node("Mail")], modified: 1_000, [SyncedSpace(name: "Garden", tree: garden + [node("Fern")], modified: 1_201)])))
        p = phoneWithYard()
        p.reconcile(with: settings("Personal"))
        let deleted = mac([node("Mail")], modified: 1_000)
        out.append(Case(name: "a space deleted on the Mac isn't made again", mac: deleted, phone: sync(&p, [deleted]), expected: deleted))
        return out
    }

    static func workSpace(_ s: BrowserState) -> Int { s.sharedSpace(named: "Work")! }

    /// A deleted space's tabs are only on the phone then, so it must not lose them; a renamed one is where it was.
    @Test func spacesFollowTheMac() {
        func settings(_ names: String) -> AppConfig { AppConfig(yaml: "spaces: [\(names)]") }
        let yard = SyncedSpace(name: "Yard", tree: [node("Rose"), .folder(name: "Beds", children: [node("Tulip")])], kept: [node("Fern")], modified: 1_200)
        let was = Self.mac([node("Mail")], modified: 1_000, [yard])
        var p = BrowserState()
        p.reconcile(with: settings("{name: Personal}, {name: Yard}"))
        p.applyRemote([was])
        p.open("https://today.example.com/", in: 1)
        var renamed = p
        p.reconcile(with: settings("{name: Personal}"))
        var still = p
        // Settings that can't be read name no space, and one Mac keeps a space that another took out of them by hand.
        #expect(still.applyRemote([was]).isEmpty && still.sharedSpace(named: "Yard") != nil)
        let sent = still.deviceTabs(name: "Phone", id: "phone").spaces.first { $0.name == "Yard" }!
        #expect(sent.modified == 0 && sent.tree.isEmpty && sent.kept.isEmpty && sent.tabs.count == 1)
        var now = Self.mac([node("Mail")], modified: 1_000), asleep = was
        (now.updated, asleep.id) = (2, "asleep")
        let gone = p.applyRemote([now, asleep])
        #expect(gone.count == 4 && p.sharedSpace(named: "Yard") == nil && p.spaces[p.activeSpace].name == "Personal", "the Mac that's asleep still lists it")
        #expect(p.closed.map(\.tab.url) == ["rose", "tulip", "fern", "today"].map { "https://\($0).example.com/" })
        #expect(p.applyRemote([now, asleep]).isEmpty && p.sharedSpace(named: "Yard") == nil)

        renamed.reconcile(with: settings("{name: Garden}, {name: Personal}"))
        now.spaces.append(SyncedSpace(name: "Garden", tree: yard.tree, kept: yard.kept, modified: 1_200))
        #expect(renamed.applyRemote([now, asleep]).isEmpty && renamed.closed.isEmpty)
        #expect(renamed.spaces.filter { $0.kind == .shared }.map(\.name) == ["Garden", "Personal"] && renamed.spaces[renamed.activeSpace].name == "Garden")
        #expect(renamed.spaces[0].today.count == 1 && BrowserState.ids(in: renamed.spaces[0].pinned + renamed.spaces[0].kept).count == 3)
    }

    /// The review's timeline: the phone moves a tab while the Mac sleeps, and the Mac changes the space it went to before it
    /// hears of that. `cargo test ios_compat` plays it against the Mac's real code.
    struct Move: Codable, Equatable { var start, phoneMoves, macEdits, macAfter, phoneRepeats, end: DeviceTabs }

    static func move() -> Move {
        let hour = 3_600, t = 1_000_000
        func work(_ tree: [SyncNode], _ modified: Int) -> SyncedSpace { SyncedSpace(name: "Work", tree: tree, modified: modified) }
        let start = mac([node("Mail")], modified: t, [work([node("Plan"), node("Wiki")], t + 1)])
        var p = phone(after: start)
        p.move(id("Plan", p), to: .pinned, in: 0)
        p.trackChanges()
        let first = sync(&p, [start])
        let edited = mac([node("Mail"), node("Quick")], modified: t + hour, [work([node("Plan"), node("Wiki")], t + 1)])
        let after = mac([node("Mail"), node("Quick")], modified: t + hour, [work([node("Wiki")], t + 2)])
        let again = sync(&p, [after])
        let end = mac([node("Mail"), node("Plan"), node("Quick")], modified: t + hour + 1, [work([node("Wiki")], t + 2)])
        return Move(start: start, phoneMoves: first, macEdits: edited, macAfter: after, phoneRepeats: again, end: end)
    }

    @Test func aMoveSurvivesAMacThatSlept() throws {
        let m = Self.move()
        var mac = Mac(m.start)
        mac.file = m.macEdits
        mac.apply([m.phoneMoves])
        #expect(mac.file.spaces == m.macAfter.spaces)
        mac.apply([m.phoneRepeats])
        #expect(mac.file.spaces == m.end.spaces)
        try Self.check(m, "phone-move.json")
    }

    /// What the phone does with a removal, seen from both sides of every question.
    @Test func whoRemovedIt() {
        let t = 1_000_000
        func mac(_ id: String, _ titles: [String], _ modified: Int) -> DeviceTabs {
            var d = Self.mac(titles.map(node), modified: modified)
            (d.id, d.updated) = (id, modified)
            return d
        }
        func has(_ s: BrowserState) -> [String] { Self.titles(s.syncTree(s.spaces[0].pinned)) }
        var p = Self.phone(after: mac("a", ["Mail", "News"], t))
        p.applyRemote([mac("a", ["Mail", "News"], t), mac("b", ["Mail", "News"], t)], from: "me/valerie-sync")
        Self.pin("Trip", &p)
        _ = Self.sync(&p, [mac("a", ["Mail", "News"], t)])

        var q = p
        _ = Self.sync(&q, [mac("a", ["Mail", "News", "Trip"], t + 1)])
        _ = Self.sync(&q, [mac("a", ["Mail", "News"], t + 2)])
        #expect(has(q) == ["Mail", "News"] && q.closed.first?.tab.url == "https://trip.example.com/", "removed on the Mac that had it, and it can be reopened")

        q = p
        _ = Self.sync(&q, [mac("a", ["Mail", "News", "Trip"], t + 1), mac("b", ["Mail", "News"], t)])
        _ = Self.sync(&q, [mac("a", ["Mail", "News", "Trip"], t + 1), mac("b", ["Mail", "News", "Bee"], t + 900)])
        #expect(has(q) == ["Mail", "News", "Trip", "Bee"] || has(q) == ["Mail", "News", "Bee", "Trip"], "a Mac that slept never had it")
        // The Mac that had it has taken the other's list over since.
        q = p
        _ = Self.sync(&q, [mac("a", ["Mail", "News", "Trip"], t + 1), mac("b", ["Mail", "News"], t)])
        _ = Self.sync(&q, [mac("a", ["Mail", "Bee"], t + 900), mac("b", ["Mail", "Bee"], t + 900)])
        #expect(has(q).contains("Trip") && !has(q).contains("News"))

        // Taken out and added again before the Mac's list with the first of the two arrives.
        q = p
        Self.remove("News", &q)
        let without = Self.sync(&q, [mac("a", ["Mail", "News", "Trip"], t + 1)])
        Self.pin("News", &q)
        _ = Self.sync(&q, [mac("a", ["Mail", "News", "Trip"], t + 1)])
        _ = Self.sync(&q, [mac("a", Self.titles(without.spaces[0].tree), without.spaces[0].modified)])
        #expect(Set(has(q)) == ["Mail", "Trip", "News"])
        // The Mac takes it, and a removal there then counts again.
        let took = Self.sync(&q, [])
        _ = Self.sync(&q, [mac("a", Self.titles(took.spaces[0].tree), took.spaces[0].modified)])
        _ = Self.sync(&q, [mac("a", ["Mail", "Trip"], t + 500)])
        #expect(has(q) == ["Mail", "Trip"])
    }

    static func check<T: Codable & Equatable>(_ made: T, _ name: String) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        if ProcessInfo.processInfo.environment["WRITE_FIXTURES"] != nil { try encoder.encode(made).write(to: fixture(name)) }
        #expect(try json(T.self, name) == made, "run WRITE_FIXTURES=1 swift test, then cargo test ios_compat")
    }

    @Test func macGetsWhatItShould() throws {
        let cases = Self.cases()
        for c in cases {
            var m = Mac(c.mac)
            m.apply([c.phone])
            #expect(m.file.spaces == c.expected.spaces && m.file.favorites == c.expected.favorites && m.file.favorites_modified == c.expected.favorites_modified, "\(c.name): \(m.file)")
        }
        try Self.check(cases, "phone-edits.json")
    }

    /// The desktop's rule (`track_changes`, `apply_remote`, and a sync that sends its own lists before it takes others), for
    /// the cases and the random runs here; ios_compat.rs uses the real one.
    struct Mac {
        var file: DeviceTabs
        /// Lists with an edit that has no time yet; nil for the favorites.
        var edited: Set<String?> = []
        init(_ f: DeviceTabs) { file = f }

        mutating func stamp(_ clock: Int) {
            for i in file.spaces.indices where edited.contains(file.spaces[i].name) { file.spaces[i].modified = clock }
            if edited.contains(nil) { file.favorites_modified = clock }
            edited = []
        }

        mutating func sync(_ repo: inout [String: DeviceTabs], _ clock: Int) {
            stamp(clock)
            file.updated = clock
            repo[file.id] = file
            apply(repo.values.filter { $0.id != file.id }.sorted { $0.id < $1.id })
        }

        mutating func apply(_ others: [DeviceTabs]) {
            var names: [String] = []
            for s in others.flatMap(\.spaces) where !names.contains(s.name) { names.append(s.name) }
            for name in names {
                var best: SyncedSpace?
                for s in others.flatMap(\.spaces) where s.name == name && s.modified >= best?.modified ?? 0 { best = s }
                guard let best, best.modified > 0 else { continue }
                if !file.spaces.contains(where: { $0.name == name }) {
                    if best.tree.isEmpty { continue }
                    file.spaces.append(SyncedSpace(name: name))
                }
                let i = file.spaces.firstIndex { $0.name == name }!
                if best.modified > file.spaces[i].modified { (file.spaces[i].tree, file.spaces[i].kept, file.spaces[i].modified) = (best.tree, best.kept, best.modified) }
            }
            for d in others where d.favorites_modified > file.favorites_modified { (file.favorites, file.favorites_modified) = (d.favorites, d.favorites_modified) }
        }
    }

    struct Dice: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    static func titles(_ nodes: [SyncNode]) -> [String] {
        nodes.flatMap { n -> [String] in switch n { case .tab(let t, _, _): [t]; case .folder(_, let c): titles(c) } }
    }

    static func dropping(_ title: String, _ nodes: [SyncNode]) -> [SyncNode] {
        nodes.compactMap { n in
            switch n {
            case .tab(let t, _, _): t == title ? nil : n
            case .folder(let name, let c): .folder(name: name, children: dropping(title, c))
            }
        }
    }

    /// One or two Macs, a phone, two spaces and the favorites, any order of edits, syncs, sleep and reconnecting. The one
    /// rule: a saved tab is never gone everywhere unless someone removed it. And once all have synced, the lists are the same.
    @Test(arguments: 0..<(Int(ProcessInfo.processInfo.environment["RUNS"] ?? "") ?? 3_000)) func noSavedTabIsEverLost(seed: Int) {
        var dice = Dice(state: UInt64(seed)), clock = 1_000_000, count = 0
        func roll(_ n: Int) -> Int { Int.random(in: 0..<n, using: &dice) }
        var first = Self.mac([node("Start"), .folder(name: "F", children: [node("Inside")])], kept: [node("Low")], modified: seed.isMultiple(of: 3) ? 0 : 999_000, favorites: [node("Star")],
                             [SyncedSpace(name: "Work", tree: [node("Plan"), .folder(name: "G", children: [node("Wiki")])], kept: [node("Later")], modified: seed.isMultiple(of: 5) ? 0 : 998_000)])
        first.id = "m0"
        var macs = [Mac(first)], repo: [String: DeviceTabs] = [:]
        if !seed.isMultiple(of: 3) {
            first.id = "m1"
            macs.append(Mac(first))
        }
        var sleeps = macs.map { _ in 0 }
        var p = BrowserState()
        p.reconcile(with: .standard)

        /// Tabs that someone removed, knowing no other copy; that had several copies; that a Mac moved between lists.
        var unsent: [String: Set<String>] = [:], savedAt: [String: [String: (step: Int, clock: Int)]] = [:], sentAt = 0, joins = false
        var removed = Set<String>(), removedCopies: [String: Int] = [:], carried = Set<String>(), made = Set<String>(), onPhone = Set<String>(), reopenable = Set<String>()
        func all(_ d: DeviceTabs) -> [String] { Self.titles(d.spaces.flatMap { $0.tree + $0.kept } + d.favorites) }
        /// The lists that computers get, by name.
        func lists(_ d: DeviceTabs) -> [String: [String]] { Dictionary(uniqueKeysWithValues: d.spaces.map { ($0.name, Self.titles($0.tree + $0.kept)) } + [("favorites", Self.titles(d.favorites))]) }
        func lists(_ s: BrowserState) -> [String: [String]] {
            Dictionary(uniqueKeysWithValues: s.spaces.filter { $0.kind == .shared }.map { ($0.name, Self.titles(s.syncTree($0.pinned) + s.syncTree($0.kept))) } + [("favorites", Self.titles(s.syncTree(s.favorites.map(Node.tab))))])
        }
        func all(_ s: BrowserState) -> [String] { Self.titles(s.spaces.filter { $0.kind == .shared }.flatMap { s.syncTree($0.pinned) + s.syncTree($0.kept) } + s.syncTree(s.favorites.map(Node.tab))) }
        func took(_ t: String, _ left: [String]) {
            removedCopies[t, default: 0] += 1
            if !left.contains(t) || removedCopies[t]! > 1 { removed.insert(t) }
        }
        /// Saved anew: from here on it counts again, unless there's still an older copy anywhere that its removal has yet to
        /// reach, or the phone is about to send that it removed it.
        func saved(_ t: String, on mac: String, knownTo: Bool) {
            guard !knownTo, !all(p).contains(t), !repo.values.contains(where: { all($0).contains(t) }), !macs.contains(where: { $0.file.id != mac && all($0.file).contains(t) }), !unsent.values.contains(where: { $0.contains(t) }) else { return }
            removed.remove(t)
            removedCopies[t] = nil
            onPhone.remove(t)
        }
        func check(_ what: String) {
            let here = Set(all(p)), has = macs.reduce(here) { $0.union(all($1.file)) }
            onPhone.formUnion(here)
            made.formUnion(has)
            // Two Macs can overwrite each other's lists without this phone (their own rule), so there only what it had counts.
            for t in (macs.count == 1 ? made : onPhone).subtracting(removed).subtracting(has) {
                // Gone from every list without anyone removing the last one they saw: one of two copies was removed here and the
                // other there, or one Mac overwrote the list that another had moved it to. It can still be reopened.
                let expected = removedCopies[t] != nil || (macs.count > 1 && carried.contains(t))
                #expect(expected && p.closed.contains { $0.tab.title == t }, "seed \(seed), after \(what): \(t) is gone")
                reopenable.insert(t)
            }
        }
        /// One time in ten nothing goes up, and one in ten it does but the phone never hears so.
        func syncPhone(_ luck: Int = 9) {
            let others = repo.filter { $0.key != "phone" }.values.sorted { $0.updated > $1.updated }
            let file = Self.sync(&p, others, own: repo["phone"], answered: luck > 1), here = lists(p)
            for list in ["Personal", "Work", "favorites"] {
                func number(_ d: DeviceTabs) -> Int { list == "favorites" ? d.favorites_modified : d.spaces.first { $0.name == list }?.modified ?? 0 }
                var newest = others[0]
                for d in others where number(d) >= number(newest) { newest = d }
                // The phone never removes what a Mac saved after the phone last sent that list, or anything when it connects anew.
                for t in lists(newest)[list] ?? [] where joins || savedAt[list]?[t].map({ $0.step > sentAt && $0.clock <= number(newest) }) == true {
                    #expect(unsent[list]?.contains(t) == true || here[list]!.contains(t), "seed \(seed), step \(count): the phone took \(t) out of \(list)")
                }
            }
            joins = false
            guard luck > 0 else { return }
            (repo["phone"], sentAt, unsent) = (file, count, [:])
        }
        func editMac(_ m: Int) {
            let before = lists(macs[m].file)
            defer {
                for (list, now) in lists(macs[m].file) {
                    for t in Set(now) where now.filter({ $0 == t }).count > before[list]!.filter({ $0 == t }).count {
                        savedAt[list, default: [:]][t] = (count, clock)
                        saved(t, on: macs[m].file.id, knownTo: before.values.contains { $0.contains(t) })
                    }
                }
            }
            let i = roll(2), name = macs[m].file.spaces[i].name
            func tabs(_ i: Int) -> [String] { Self.titles(macs[m].file.spaces[i].tree + macs[m].file.spaces[i].kept) }
            func take(_ t: String, _ i: Int) {
                (macs[m].file.spaces[i].tree, macs[m].file.spaces[i].kept) = (Self.dropping(t, macs[m].file.spaces[i].tree), Self.dropping(t, macs[m].file.spaces[i].kept))
                macs[m].edited.insert(macs[m].file.spaces[i].name)
            }
            let new = [all(macs[m].file), removed.sorted()][safe: roll(8)]?.randomElement(using: &dice) ?? "T\(count)"
            switch roll(9) {
            case 0, 1, 2:
                macs[m].file.spaces[i].tree.insert(node(new), at: roll(macs[m].file.spaces[i].tree.count + 1))
                macs[m].edited.insert(name)
            case 3:
                macs[m].file.favorites.insert(node(new), at: 0)
                macs[m].edited.insert(nil)
            case 4:
                guard let f = macs[m].file.spaces[i].tree.firstIndex(where: { if case .folder = $0 { true } else { false } }), case .folder(let n, let c) = macs[m].file.spaces[i].tree[f] else { break }
                macs[m].file.spaces[i].tree[f] = roll(3) == 0 ? .folder(name: "\(n)\(m)", children: c) : .folder(name: n, children: c + [node(new)])
                macs[m].edited.insert(name)
            case 5, 6:
                guard let t = tabs(i).randomElement(using: &dice) else { break }
                take(t, i)
                took(t, all(macs[m].file))
            case 7:
                guard let t = macs[m].file.favorites.compactMap({ if case .tab(let t, _, _) = $0 { t } else { nil } }).randomElement(using: &dice) else { break }
                macs[m].file.favorites = Self.dropping(t, macs[m].file.favorites)
                macs[m].edited.insert(nil)
                took(t, all(macs[m].file))
            default:
                guard let t = tabs(i).randomElement(using: &dice) else { break }
                take(t, i)
                carried.insert(t)
                macs[m].file.spaces[1 - i].tree.append(node(t))
                macs[m].edited.insert(macs[m].file.spaces[1 - i].name)
            }
        }
        func editPhone() {
            let before = lists(p)
            defer {
                for (list, now) in lists(p) { for t in Set(before[list]!) where now.filter({ $0 == t }).count < before[list]!.filter({ $0 == t }).count {
                    unsent[list, default: []].insert(t)
                } }
            }
            let i = p.sharedSpace(named: roll(2) == 0 ? "Personal" : "Work")!
            let rows = BrowserState.ids(in: p.spaces[i].pinned + p.spaces[i].kept), folders = p.spaces[i].pinned.filter { if case .folder = $0 { true } else { false } }.map(\.id)
            let saved = rows + p.favorites
            switch roll(10) {
            case 0, 1, 2:
                let t = [all(p), removed.sorted()][safe: roll(8)]?.randomElement(using: &dice) ?? "T\(count)"
                p.move(p.open("https://\(t.lowercased()).example.com/", title: t, in: i), to: [.pinned, .kept, .favorites][roll(3)], in: i)
            case 3: if let x = saved.randomElement(using: &dice) { p.close(x) }
            case 4:
                guard let x = saved.randomElement(using: &dice) else { break }
                let t = p.tabs[x]!.title
                p.remove(x)
                took(t, all(p))
            case 5, 6, 7:
                // Anywhere, also to Mobile, which makes a copy.
                let to = [p.sharedSpace(named: "Personal")!, p.sharedSpace(named: "Work")!, p.spaces.firstIndex { $0.kind == .mobile }!][roll(5) % 3]
                if let x = (saved + folders).randomElement(using: &dice) { p.move(x, to: [.pinned, .kept, .favorites][roll(3)], in: to, at: roll(3), folder: roll(3) == 0 ? folders.first { $0 != x } : nil) }
            case 8: if let f = folders.first { p.rename(f, to: "P\(count)") }
            default: if let f = folders.first, roll(3) == 0 { p.deleteFolder(f) }
            }
            p.trackChanges()
        }

        for m in macs.indices { macs[m].sync(&repo, clock) }
        for _ in 0..<80 {
            clock += 1 + roll(500)
            count += 1
            let m = roll(macs.count), awake = clock >= sleeps[m]
            switch roll(20) {
            case 0..<6: if awake || roll(4) == 0 { editMac(m) }
            case 6..<11: editPhone()
            case 11..<15: if awake { macs[m].sync(&repo, clock) }
            case 15: macs[m].stamp(clock)
            case 16: sleeps[m] = clock + 3_600
            case 17 where roll(4) == 0:
                // Stopped syncing for a while, with the app closed, and then connected to the same repo again; half the time
                // only with another token, which changes nothing.
                let stops = roll(2) == 0
                if stops { p.forgetSync() }
                for _ in 0..<3 { editPhone() }
                if stops { (unsent, joins) = ([:], true) }
                p = try! JSONDecoder().decode(BrowserState.self, from: JSONEncoder().encode(p))
                p.reconcile(with: .standard)
                syncPhone()
            default: syncPhone(roll(10))
            }
            check("step \(count)")
        }
        for _ in 0..<5 {
            for m in macs.indices {
                clock += 400
                macs[m].sync(&repo, clock)
                syncPhone()
                check("the last syncs")
            }
        }
        if ProcessInfo.processInfo.environment["COUNT"] != nil { print("COUNT \(macs.count) \(made.count) \(reopenable.count)") }
        for m in macs {
            for s in m.file.spaces {
                let i = p.sharedSpace(named: s.name)!
                #expect(p.syncTree(p.spaces[i].pinned) == s.tree && p.syncTree(p.spaces[i].kept) == s.kept, "seed \(seed): the same lists")
            }
            #expect(p.syncTree(p.favorites.map(Node.tab)) == m.file.favorites, "seed \(seed): the same favorites")
        }
    }
}

private extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
