import Foundation
import Testing
@testable import ValerieCore

/// What the phone's edits do to a Mac's saved tabs. Each case ends in the file the phone would send; `cargo test
/// ios_compat` gives that file to the Mac's own `apply_remote` and checks that the Mac ends up with `expected`.
struct PhoneEdits {
    /// `others` are the files of other computers that the Mac finds beside the phone's.
    struct Case: Codable, Equatable { var name: String; var mac: DeviceTabs; var others: [DeviceTabs]?; var phone, expected: DeviceTabs }

    static func mac(_ tree: [SyncNode], kept: [SyncNode] = [], modified: Int, favorites: [SyncNode] = [], favoritesModified: Int = 0, _ more: [SyncedSpace] = []) -> DeviceTabs {
        DeviceTabs(device: "Mac", id: "mac", updated: 1, spaces: [SyncedSpace(name: "Personal", tree: tree, kept: kept, modified: modified)] + more,
                   favorites: favorites, favoritesModified: favoritesModified)
    }

    /// A phone that synced with `mac` and has nothing of its own.
    static func phone(after mac: DeviceTabs) -> BrowserState {
        var s = BrowserState()
        s.reconcile(with: mobileLast)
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
                        expected: mac([node("Mail"), .folder(name: "Reading", children: [node("Blog")])], kept: [node("Docs")], modified: 1_002, favoritesModified: 902)))

        // Five pins and a favorite made on the Mac while the phone had no signal.
        let five = mac([node("One"), node("Mail"), node("Two"), .folder(name: "Reading", children: [node("News"), node("Three"), node("Blog")]), node("Four")],
                       kept: [node("Docs"), node("Five")], modified: 2_000, favorites: [node("Music"), node("Radio")], favoritesModified: 2_100)
        p = phone(after: start)
        pin("Trip", &p)
        remove("Docs", &p)
        pin("Maps", &p, to: .favorites)
        out.append(Case(name: "an old phone's edits join the Mac's newer pins", mac: five, phone: sync(&p, [five]),
                        expected: mac([node("One"), node("Mail"), node("Two"), .folder(name: "Reading", children: [node("News"), node("Three"), node("Blog")]), node("Trip"), node("Four")],
                                      kept: [node("Five")], modified: 2_002, favorites: [node("Music"), node("Maps"), node("Radio")], favoritesModified: 2_102)))

        // Both were offline and the phone is back first: it can't know about the five pins yet.
        p = phone(after: start)
        pin("Trip", &p)
        out.append(Case(name: "the phone is back online before the Mac", mac: five, phone: sync(&p, [start]), expected: five))
        out.append(Case(name: "and adds its pin once the Mac is back too", mac: five, phone: sync(&p, [five]),
                        expected: mac([node("One"), node("Mail"), node("Two"), .folder(name: "Reading", children: [node("News"), node("Three"), node("Blog")]), node("Trip"), node("Four")],
                                      kept: [node("Docs"), node("Five")], modified: 2_002, favorites: five.favorites, favoritesModified: 2_100)))

        p = phone(after: start)
        let folder = p.spaces[0].pinned[1].id
        p.remove(folder)
        p.rename(id("Mail", p), to: "Post")
        p.move(id("Docs", p), to: .pinned, in: 0, at: 0)
        p.trackChanges()
        out.append(Case(name: "a folder removed on the phone stays for what the Mac put in it", mac: five, phone: sync(&p, [five]),
                        expected: mac([node("One"), node("Docs"), .tab(title: "Mail", url: "https://mail.example.com/", customTitle: "Post"), node("Two"), .folder(name: "Reading", children: [node("Three")]), node("Four")],
                                      kept: [node("Five")], modified: 2_002, favorites: five.favorites, favoritesModified: 2_100)))

        // Tabs from before sync kept times: nothing on the Mac has a time yet.
        let untimed = mac([node("Mail"), reading], kept: [node("Docs")], modified: 0, favorites: [node("Music")])
        var fresh = BrowserState()
        fresh.reconcile(with: mobileLast)
        fresh.trackChanges()
        pin("Trip", &fresh)
        let alone = sync(&fresh, [])
        out.append(Case(name: "a phone that has seen no other device never overrides one", mac: untimed, phone: alone, expected: untimed))
        out.append(Case(name: "a phone with pins joins a Mac whose pins have no time", mac: untimed, phone: sync(&fresh, [untimed]),
                        expected: mac([node("Mail"), reading, node("Trip")], kept: [node("Docs")], modified: 2, favorites: [node("Music")])))
        p = phone(after: untimed)
        out.append(Case(name: "an empty phone takes pins that have no time", mac: untimed, phone: sync(&p, [untimed]), expected: untimed))
        pin("Trip", &p)
        pin("Maps", &p, to: .favorites)
        out.append(Case(name: "its first edit adds to pins that have no time", mac: untimed, phone: sync(&p, [untimed]),
                        expected: mac([node("Mail"), reading, node("Trip")], kept: [node("Docs")], modified: 2, favorites: [node("Music"), node("Maps")], favoritesModified: 2)))
        // The space was empty everywhere when the phone joined; a second Mac brings its tabs later.
        p = phone(after: mac([], modified: 0))
        pin("Trip", &p)
        out.append(Case(name: "pins without a time that turn up later count too", mac: untimed, phone: sync(&p, [mac([], modified: 0), untimed]),
                        expected: mac([node("Mail"), reading, node("Trip")], kept: [node("Docs")], modified: 2, favorites: [node("Music")])))

        // Signed in again with another token, after the Mac dropped a pin, a folder and a favorite.
        p = phone(after: start)
        let fewer = mac([node("Mail")], modified: 3_000, favoritesModified: 3_000)
        out.append(Case(name: "connecting to the same repo again brings nothing back", mac: fewer, phone: sync(&p, [fewer]), expected: fewer))
        p = phone(after: start)
        pin("Trip", &p)
        out.append(Case(name: "connecting again keeps an edit that wasn't sent yet", mac: fewer, phone: sync(&p, [fewer]),
                        expected: mac([node("Mail"), node("Trip")], modified: 3_002, favoritesModified: 3_000)))
        p = phone(after: start)
        let elsewhere = mac([node("Work")], modified: 4_000)
        out.append(Case(name: "another repo is met for the first time: the phone's tabs join", mac: elsewhere, phone: sync(&p, [elsewhere], repo: "me/other"),
                        expected: mac([node("Work"), node("Mail"), reading], kept: [node("Docs")], modified: 4_002, favorites: [node("Music")], favoritesModified: 2)))

        // Two spaces: a tab that leaves one on the phone arrives in the other.
        func work(_ tree: [SyncNode], _ modified: Int) -> SyncedSpace { SyncedSpace(name: "Work", tree: tree, modified: modified) }
        let two = mac([node("Mail")], modified: 1_000, favorites: [node("Music")], favoritesModified: 900, [work([node("Plan"), node("Wiki")], 1_100)])
        p = phone(after: two)
        p.move(id("Plan", p), to: .pinned, in: 0)
        p.move(id("Music", p), to: .kept, in: workSpace(p))
        p.trackChanges()
        let both = mac([node("Mail"), node("Plan")], modified: 1_002, favorites: [node("Music")], favoritesModified: 900,
                       [SyncedSpace(name: "Work", tree: [node("Plan"), node("Wiki")], kept: [node("Music")], modified: 1_102)])
        out.append(Case(name: "tabs moved between spaces, and from the favorites, are in both places at first", mac: two, phone: sync(&p, [two]), expected: both))
        out.append(Case(name: "and leave the old ones once the Mac has them in the new ones", mac: both, phone: sync(&p, [both]),
                        expected: mac([node("Mail"), node("Plan")], modified: 1_002, favoritesModified: 902, [SyncedSpace(name: "Work", tree: [node("Wiki")], kept: [node("Music")], modified: 1_104)])))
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
                                      kept: [node("Docs"), node("Five")], modified: 2_002, favorites: five.favorites, favoritesModified: 2_100)))
        // The same address three times; the phone removes one, and the Mac has added another since.
        let same = mac([node("Mail"), .folder(name: "F", children: [node("Mail")])], kept: [node("Mail")], modified: 1_000)
        p = phone(after: same)
        p.remove(BrowserState.ids(in: p.spaces[0].pinned)[1])
        p.trackChanges()
        let more = mac([node("Mail"), .folder(name: "F", children: [node("Mail"), node("Mail")])], kept: [node("Mail")], modified: 2_000)
        // Which one can't be told apart, but three of the four stay.
        out.append(Case(name: "removing one of several copies takes away one", mac: more, phone: sync(&p, [more]),
                        expected: mac([node("Mail"), .folder(name: "F", children: [])], kept: [node("Mail"), node("Mail")], modified: 2_002)))

        // The phone removes a tab, a folder with its tabs and a favorite, sends that, and sleeps. The Mac takes it, and then
        // someone saves them there again: that's the newer decision.
        let again = mac([node("Mail"), reading, node("News")], kept: [node("Docs")], modified: 5_000, favorites: [node("Music")], favoritesModified: 5_000)
        p = phone(after: start)
        let backup = p
        p.remove(p.spaces[0].pinned[1].id)
        remove("Music", &p)
        var unanswered = p
        let without = sync(&p, [start])
        let took = mac([node("Mail")], kept: [node("Docs")], modified: 1_002, favoritesModified: 902)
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
                        expected: mac([node("Mail"), .folder(name: "Reading", children: [node("Blog")]), node("News")], kept: [node("Docs")], modified: 5_002, favorites: [node("Music")], favoritesModified: 5_000)))

        // Stop Syncing, remove and add things, and connect to the same repo again.
        p = phone(after: start)
        let unchanged = sync(&p, [start])
        p.forgetSync()
        remove("News", &p)
        remove("Music", &p)
        pin("Trip", &p)
        let unplugged = p
        out.append(Case(name: "what was removed while sync was off stays on the Mac after connecting again", mac: start, phone: sync(&p, [start], own: unchanged),
                        expected: mac([node("Mail"), .folder(name: "Reading", children: [node("News"), node("Blog")]), node("Trip")], kept: [node("Docs")], modified: 1_002, favorites: [node("Music")], favoritesModified: 900)))
        p = unplugged
        out.append(Case(name: "also when the Mac has changed since", mac: five, phone: sync(&p, [five]),
                        expected: mac([node("One"), node("Mail"), node("Two"), .folder(name: "Reading", children: [node("News"), node("Three"), node("Blog")]), node("Trip"), node("Four")],
                                      kept: [node("Docs"), node("Five")], modified: 2_002, favorites: five.favorites, favoritesModified: 2_100)))

        out += twoMacs() + olderThanItsFile() + Moves.deletedSpace()

        // A space that no computer shows yet: the tab stays where computers have it, and a copy waits in the new space.
        p = phone(after: start)
        p.move(id("News", p), to: .pinned, in: workSpace(p))
        p.trackChanges()
        out.append(Case(name: "a tab moved to a space that the Mac doesn't have yet stays in its list", mac: start, phone: sync(&p, [start]), expected: start))

        // Spaces renamed and deleted on the Mac. The phone had an edit in the renamed one that wasn't sent yet.
        let garden = [node("Rose"), node("Tulip")]
        let old = mac([node("Mail")], modified: 1_000, [SyncedSpace(name: "Yard", tree: garden, modified: 1_200)])
        func settings(_ names: String...) -> AppConfig { AppConfig(yaml: "spaces: [" + names.map { "{name: \($0)}" }.joined(separator: ", ") + "]\nmobile: {space: {position: last, \(sixTiles)}}") }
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
                        expected: mac([node("Mail")], modified: 1_000, [SyncedSpace(name: "Garden", tree: garden + [node("Fern")], modified: 1_202)])))
        p = phoneWithYard()
        p.reconcile(with: settings("Personal"))
        let deleted = mac([node("Mail")], modified: 1_000)
        out.append(Case(name: "a space deleted on the Mac isn't made again", mac: deleted, phone: sync(&p, [deleted]), expected: deleted))

        // The Mac deleted Work and gave its name to Yard, which was edited longer ago. The phone's file is from before that.
        let spaces = Names.mac([Names.space("Work", ["Wiki"], 1_200), Names.space("Yard", [], kept: ["Rose"], 1_100)])
        p = Names.phone("Work", "Yard", with: spaces)
        let reused = Names.mac([Names.space("Work", [], kept: ["Rose"], 1_100)])
        let taken = Names.mac([Names.space("Work", ["Wiki"], 1_199)])
        out.append(Case(name: "a name that went to another space: the Mac takes the old one's list, which is newer", mac: reused, phone: sync(&p, [spaces]), expected: taken))
        p.reconcile(with: Names.settings(["Work"]))
        out.append(Case(name: "and the phone adds that space's tabs again", mac: taken, phone: sync(&p, [taken]), expected: Names.mac([Names.space("Work", ["Wiki"], kept: ["Rose"], 1_202)])))

        // The Mac can't read its saved state, or is back from a backup.
        p = Names.phone("Work", "Yard", with: spaces)
        let file = sync(&p, [spaces]), back = Names.mac([Names.space("Work", ["Wiki"], 1_199), Names.space("Yard", [], kept: ["Rose"], 1_099)])
        var empty = Names.mac([Names.space("Work", [], 0), Names.space("Yard", [], 0)])
        (empty.spaces[0].tree, empty.spaces[0].modified) = ([], 0)
        var full = back
        full.spaces[0].modified = 999
        out.append(Case(name: "a Mac without its state takes the phone's lists", mac: empty, phone: file, expected: full))
        let older = Names.mac([Names.space("Work", [], 1_150), Names.space("Yard", [], kept: ["Rose"], 1_100)])
        out.append(Case(name: "a Mac from a backup takes the ones that are newer", mac: older, phone: file,
                        expected: Names.mac([Names.space("Work", ["Wiki"], 1_199), Names.space("Yard", [], kept: ["Rose"], 1_100)])))

        // Someone changed `work` to `Work` in the settings file, so the Mac has both, and takes what's sent for either into the first.
        p = Names.phone("work", with: Names.mac([Names.space("work", ["Wiki"], 1_100)]))
        let cased = Names.mac([Names.space("work", ["Wiki"], 1_100), Names.space("Work", ["New"], 3_000)])
        p.reconcile(with: Names.settings(["Work"]))
        out.append(Case(name: "two names that differ only in case", mac: cased, phone: sync(&p, [cased]), expected: cased))
        Names.save("Trip", &p, in: "Work")
        out.append(Case(name: "and an edit of the one that the phone makes of them", mac: cased, phone: sync(&p, [cased]),
                        expected: Names.mac([Names.space("work", ["Wiki", "New"], kept: ["Trip"], 3_002), Names.space("Work", ["New"], 3_000)])))
        return out
    }

    /// The phone moves a tab from Work to Personal while one of two Macs sleeps. That one wakes and saves something in Personal
    /// before its first sync, so its Personal, without the tab, counts everywhere until the phone syncs again. Each case is one
    /// sync of one Mac; none of them may leave a Mac without the tab.
    static func twoMacs() -> [Case] {
        func on(_ id: String, _ personal: [String], _ m: Int, _ work: [String], _ n: Int) -> DeviceTabs {
            var d = mac(personal.map(node), modified: m, [SyncedSpace(name: "Work", tree: work.map(node), modified: n)])
            (d.device, d.id) = ("Mac \(id)", id)
            return d
        }
        let a = on("a", ["Mail"], 1_000, ["Plan", "Wiki"], 1_100), b = on("b", ["Mail"], 1_000, ["Plan", "Wiki"], 1_100)
        var p = phone(after: a)
        p.applyRemote([a, b], from: "me/valerie-sync")
        p.move(id("Plan", p), to: .pinned, in: 0)
        p.trackChanges()
        let moves = sync(&p, [a, b])
        let a1 = on("a", ["Mail", "Plan"], 1_002, ["Plan", "Wiki"], 1_100)
        let woke = on("b", ["Mail", "Quick"], 2_000, ["Plan", "Wiki"], 1_100)
        let a2 = on("a", ["Mail", "Quick"], 2_000, ["Plan", "Wiki"], 1_100)
        let again = sync(&p, [a1, woke])
        let a3 = on("a", ["Mail", "Plan", "Quick"], 2_002, ["Plan", "Wiki"], 1_100), b3 = on("b", ["Mail", "Plan", "Quick"], 2_002, ["Plan", "Wiki"], 1_100)
        // Only one of the Macs has sent a file that shows it in Personal.
        let waits = sync(&p, [a3, woke]), settles = sync(&p, [a3, b3])
        let a4 = on("a", ["Mail", "Plan", "Quick"], 2_002, ["Wiki"], 1_102), b4 = on("b", ["Mail", "Plan", "Quick"], 2_002, ["Wiki"], 1_102)
        return [
            Case(name: "two Macs: the awake one gets the moved tab in both spaces", mac: a, others: [b], phone: moves, expected: a1),
            Case(name: "two Macs: the one that slept keeps its own Personal, and the tab in Work", mac: woke, others: [a1], phone: moves, expected: woke),
            Case(name: "two Macs: the awake one takes that Personal, and keeps the tab in Work", mac: a1, others: [woke], phone: moves, expected: a2),
            Case(name: "two Macs: the phone adds it to that Personal, for the awake one", mac: a2, others: [woke], phone: again, expected: a3),
            Case(name: "two Macs: and for the one that slept", mac: woke, others: [a2], phone: again, expected: b3),
            Case(name: "two Macs: it stays in Work until both have it in Personal", mac: b3, others: [a3], phone: waits, expected: b3),
            Case(name: "two Macs: then it leaves Work on the awake one", mac: a3, others: [b3], phone: settles, expected: a4),
            Case(name: "two Macs: and on the one that slept", mac: b3, others: [a3], phone: settles, expected: b4),
        ]
    }

    /// The phone saves a tab and sends it, and the Mac takes it and sleeps before it sends its own file again. Then the phone
    /// comes back from an older backup, or without anything it had saved, and finds more in its own file than it remembers.
    static func olderThanItsFile() -> [Case] {
        let start = mac([node("Mail"), node("News")], modified: 1_000), has = mac([node("Mail"), node("News"), node("Trip")], modified: 1_002)
        var p = phone(after: start)
        let backup = p
        pin("Trip", &p)
        let sent = sync(&p, [start])
        var restored = backup, edited = backup, lost = BrowserState(), late = backup
        lost.reconcile(with: mobileLast)
        pin("Maps", &edited)
        remove("News", &edited)
        // It was about to send another tab under the same number when the backup was made.
        var same = backup
        pin("Maps", &same)
        _ = sync(&same, [start], answered: false)
        let newer = mac([node("Mail"), node("News"), node("Quick")], modified: 2_000)
        var removed = phone(after: start)
        let before = removed
        remove("News", &removed)
        let without = sync(&removed, [start])
        var old = before
        return [
            Case(name: "a phone that sent a tab", mac: start, phone: sent, expected: has),
            Case(name: "and is restored from a backup without it doesn't take it off the Mac", mac: has, phone: sync(&restored, [start], own: sent), expected: has),
            // Whether the removal went up after the backup can't be told, so that tab stays.
            Case(name: "also with a tab saved and one removed that the backup hadn't sent", mac: has, phone: sync(&edited, [start], own: sent),
                 expected: mac([node("Mail"), node("Maps"), node("News"), node("Trip")], modified: 1_004)),
            Case(name: "also when the backup had used that number for something else", mac: has, phone: sync(&same, [start], own: sent),
                 expected: mac([node("Mail"), node("News"), node("Maps"), node("Trip")], modified: 1_004)),
            Case(name: "nor one that lost everything it had saved", mac: has, phone: sync(&lost, [start], own: sent), expected: has),
            Case(name: "and it adds the tab to a newer list that never had it", mac: newer, phone: sync(&late, [newer], own: sent),
                 expected: mac([node("Mail"), node("News"), node("Trip"), node("Quick")], modified: 2_002)),
            Case(name: "what it had removed and sent before that stays removed", mac: mac([node("Mail")], modified: 1_002), phone: sync(&old, [start], own: without),
                 expected: mac([node("Mail")], modified: 1_002)),
        ]
    }

    static func workSpace(_ s: BrowserState) -> Int { s.sharedSpace(named: "Work")! }

    /// A deleted space's tabs are only on the phone then, so it must not lose them; a renamed one is where it was.
    @Test func spacesFollowTheMac() {
        func settings(_ names: String) -> AppConfig { AppConfig(yaml: "spaces: [\(names)]\nmobile: {space: {position: last, \(sixTiles)}}") }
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
    struct Move: Codable, Equatable { var start, phoneMoves, macEdits, macAfter, phoneRepeats, macTakes, phoneSettles, end: DeviceTabs }

    static func move() -> Move {
        let hour = 3_600, t = 1_000_000
        func work(_ tree: [SyncNode], _ modified: Int) -> SyncedSpace { SyncedSpace(name: "Work", tree: tree, modified: modified) }
        let start = mac([node("Mail")], modified: t, [work([node("Plan"), node("Wiki")], t + 1)])
        var p = phone(after: start)
        p.move(id("Plan", p), to: .pinned, in: 0)
        p.trackChanges()
        let first = sync(&p, [start])
        let edited = mac([node("Mail"), node("Quick")], modified: t + hour, [work([node("Plan"), node("Wiki")], t + 1)])
        let again = sync(&p, [edited])
        let takes = mac([node("Mail"), node("Plan"), node("Quick")], modified: t + hour + 2, [work([node("Plan"), node("Wiki")], t + 1)])
        let settles = sync(&p, [takes])
        let end = mac([node("Mail"), node("Plan"), node("Quick")], modified: t + hour + 2, [work([node("Wiki")], t + 3)])
        return Move(start: start, phoneMoves: first, macEdits: edited, macAfter: edited, phoneRepeats: again, macTakes: takes, phoneSettles: settles, end: end)
    }

    @Test func aMoveSurvivesAMacThatSlept() throws {
        let m = Self.move()
        var mac = Mac(m.start)
        mac.file = m.macEdits
        mac.apply([m.phoneMoves])
        #expect(mac.file.spaces == m.macAfter.spaces)
        mac.apply([m.phoneRepeats])
        #expect(mac.file.spaces == m.macTakes.spaces)
        mac.apply([m.phoneSettles])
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
        _ = Self.sync(&q, [mac("a", ["Mail", "News", "Trip"], t + 2)])
        _ = Self.sync(&q, [mac("a", ["Mail", "News"], t + 3)])
        #expect(has(q) == ["Mail", "News"] && q.closed.first?.tab.url == "https://trip.example.com/", "removed on the Mac that had it, and it can be reopened")

        q = p
        _ = Self.sync(&q, [mac("a", ["Mail", "News", "Trip"], t + 2), mac("b", ["Mail", "News"], t)])
        _ = Self.sync(&q, [mac("a", ["Mail", "News", "Trip"], t + 2), mac("b", ["Mail", "News", "Bee"], t + 900)])
        #expect(has(q) == ["Mail", "News", "Trip", "Bee"] || has(q) == ["Mail", "News", "Bee", "Trip"], "a Mac that slept never had it")
        // The Mac that had it has taken the other's list over since.
        q = p
        _ = Self.sync(&q, [mac("a", ["Mail", "News", "Trip"], t + 2), mac("b", ["Mail", "News"], t)])
        _ = Self.sync(&q, [mac("a", ["Mail", "Bee"], t + 900), mac("b", ["Mail", "Bee"], t + 900)])
        // News was really removed, but it comes back once: when the phone last looked, b's file was older than a's, so b may have
        // had a list without it by then, from a third list that the phone never saw.
        #expect(has(q).contains("Trip") && has(q).contains("News"))
        // Once every Mac has shown the newest list, a removal on either counts.
        q = p
        let all = ["Mail", "News", "Trip"]
        _ = Self.sync(&q, [mac("a", all, t + 2), mac("b", all, t + 2)])
        _ = Self.sync(&q, [mac("a", all, t + 2), mac("b", ["Mail", "Trip"], t + 900)])
        #expect(has(q) == ["Mail", "Trip"])
        // Nobody removed News here: b saved a list without it, a took that and then saved one of its own, and b put News back in
        // between. The phone saw a's old file in the meantime.
        q = p
        _ = Self.sync(&q, [mac("a", all, t + 2), mac("b", all, t + 2)])
        _ = Self.sync(&q, [mac("a", all, t + 2), mac("b", all + ["Bee"], t + 20)])
        _ = Self.sync(&q, [mac("a", ["Mail", "Trip", "Cee"], t + 30), mac("b", ["Mail", "Trip", "Cee"], t + 30)])
        #expect(has(q).contains("News"))

        // Taken out and added again before the Mac's list with the first of the two arrives.
        q = p
        Self.remove("News", &q)
        let without = Self.sync(&q, [mac("a", ["Mail", "News", "Trip"], t + 2)])
        Self.pin("News", &q)
        _ = Self.sync(&q, [mac("a", ["Mail", "News", "Trip"], t + 2)])
        _ = Self.sync(&q, [mac("a", Self.titles(without.spaces[0].tree), without.spaces[0].modified)])
        #expect(Set(has(q)) == ["Mail", "Trip", "News"])
        // The Mac takes it, and a removal there then counts again.
        let took = Self.sync(&q, [])
        _ = Self.sync(&q, [mac("a", Self.titles(took.spaces[0].tree), took.spaces[0].modified)])
        _ = Self.sync(&q, [mac("a", ["Mail", "Trip"], t + 500)])
        #expect(has(q) == ["Mail", "Trip"])
    }

    /// One Mac that removes something before it took the phone's last edit has really removed it; only with another computer
    /// about can its list have come from elsewhere.
    @Test func aRemovalOnTheOnlyMacCounts() {
        let start = Self.mac(["Mail", "News"].map(node), modified: 1_000)
        var p = Self.phone(after: start)
        Self.pin("Trip", &p)
        _ = Self.sync(&p, [start])
        _ = Self.sync(&p, [start])
        _ = Self.sync(&p, [Self.mac([node("Mail")], modified: 2_000)])
        #expect(Self.titles(p.syncTree(p.spaces[0].pinned)) == ["Mail", "Trip"] && p.closed.map(\.tab.title) == ["News"])
    }

    /// The phone has met no computer, so its lists go up without a number.
    @Test func aRestoredPhoneJoinsItsFileWithoutNumbers() {
        func has(_ s: BrowserState) -> [String] { Self.titles(s.syncTree(s.spaces[0].pinned) + s.syncTree(s.favorites.map(Node.tab))).sorted() }
        let last = AppConfig(yaml: "mobile: {space: {position: last, \(sixTiles)}}")
        var p = BrowserState()
        p.reconcile(with: last)
        p.trackChanges()
        Self.pin("Mail", &p)
        let first = Self.sync(&p, []), backup = p
        Self.pin("Trip", &p)
        Self.pin("Music", &p, to: .favorites)
        let file = Self.sync(&p, [], own: first)
        var restored = backup, lost = BrowserState()
        lost.reconcile(with: last)
        #expect(Self.sync(&restored, [], own: file).spaces[0].modified == 0 && has(restored) == ["Mail", "Music", "Trip"])
        _ = Self.sync(&lost, [], own: file)
        #expect(has(lost) == ["Mail", "Music", "Trip"])
        // What you remove stays removed, also when its file didn't arrive, or nobody heard that it did.
        Self.remove("Trip", &p)
        let without = Self.sync(&p, [], own: file, answered: false)
        for own in [file, without] {
            var q = p
            _ = Self.sync(&q, [], own: own)
            #expect(has(q) == ["Mail", "Music"])
        }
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
            m.apply((c.others ?? []) + [c.phone])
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
                // Into the first of its spaces with that name in any case, as the desktop does (`space_index`).
                if !file.spaces.contains(where: { $0.name.lowercased() == name.lowercased() }) {
                    if best.tree.isEmpty { continue }
                    file.spaces.append(SyncedSpace(name: name))
                }
                let i = file.spaces.firstIndex { $0.name.lowercased() == name.lowercased() }!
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

    /// Who took a tab out of a list, for every version of every list, so that a loss can be told by its cause.
    struct Ledger {
        enum Why: String { case removedOnPhone = "removed on the phone", movedOnPhone = "moved on the phone", removedOnMac = "removed on a Mac", movedOnMac = "moved on a Mac",
                                dropped = "the phone left it out", mistaken = "the phone took it for removed", neverHad = "a Mac that never had it there saved its own list" }
        enum How { case savedOnPhone, movedOnPhone, onMac }
        struct Version { var why: [String: Why] = [:], how: [String: How] = [:] }
        /// By list and number.
        var versions: [String: [Int: Version]] = [:]
        /// What each device has now, by device and list.
        var at: [String: [String: Version]] = [:]
        /// How a tab last left each device, and the last of all.
        var last: [String: (who: String, whys: [Why], hows: [How])] = [:]

        mutating func edit(_ device: String, _ list: String, out: Set<String>, _ why: Why, in new: Set<String>, _ how: How) {
            for t in out { at[device, default: [:]][list, default: Version()].why[t] = why }
            for t in new {
                at[device, default: [:]][list, default: Version()].how[t] = how
                at[device]![list]!.why[t] = nil
            }
        }
        mutating func stamp(_ device: String, _ list: String, _ number: Int) { if versions[list]?[number] == nil { versions[list, default: [:]][number] = at[device]?[list] ?? Version() } }
        mutating func take(_ device: String, _ list: String, _ number: Int) { at[device, default: [:]][list] = versions[list]?[number] ?? Version() }
        mutating func left(_ t: String, _ device: String, from lists: [String], before: [String: Version]) {
            last[t] = (device, lists.map { at[device]?[$0]?.why[t] ?? .neverHad }, lists.map { before[$0]?.how[t] ?? .onMac })
        }
        func cause(_ t: String) -> String { last[t].map { "\($0.who == "phone" ? "phone" : "Mac") synced: " + Set($0.whys.map(\.rawValue)).sorted().joined(separator: " + ") } ?? "nobody's sync" }
    }

    /// One or two Macs, a phone, two spaces and the favorites, any order of edits, syncs, sleep, reconnecting and old backups.
    /// The rules: a tab leaves a Mac's lists only when someone removed it, or because of what two Macs do to each other; what
    /// the phone moved never does. A saved tab is never out of every list that shows on the phone or is on a Mac unless someone
    /// removed it, or two Macs did that to each other (`fair`): those are counted with COUNT=1, and aren't failures. That a tab
    /// can be reopened, or is still in a file in the repo, doesn't count. And once all have synced, the lists are the same.
    @Test(arguments: (Int(ProcessInfo.processInfo.environment["FROM"] ?? "") ?? 0)..<(Int(ProcessInfo.processInfo.environment["RUNS"] ?? "") ?? 3_000)) func noSavedTabIsEverLost(seed: Int) {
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
        p.reconcile(with: mobileLast)

        /// What you took out of each list on the phone and it hasn't sent yet.
        var unsent: [String: Set<String>] = [:], left: [String: Set<String>] = [:]
        var savedAt: [String: [String: (step: Int, clock: Int)]] = [:], sentAt = 0, joins = false
        /// Tabs that someone removed, knowing no other copy; that had several copies.
        var removed = Set<String>(), removedCopies: [String: Int] = [:], made = Set<String>(), counted = Set<String>()
        var ledger = Ledger(), backup = (p, unsent)
        func all(_ d: DeviceTabs) -> [String] { Self.titles(d.spaces.flatMap { $0.tree + $0.kept } + d.favorites) }
        /// The lists that computers get, by name.
        func lists(_ d: DeviceTabs) -> [String: [String]] { Dictionary(uniqueKeysWithValues: d.spaces.map { ($0.name, Self.titles($0.tree + $0.kept)) } + [("favorites", Self.titles(d.favorites))]) }
        func lists(_ s: BrowserState) -> [String: [String]] {
            Dictionary(uniqueKeysWithValues: s.spaces.filter { $0.kind == .shared }.map { ($0.name, Self.titles(s.syncTree($0.pinned) + s.syncTree($0.kept))) } + [("favorites", Self.titles(s.syncTree(s.favorites.map(Node.tab))))])
        }
        /// The same, without what's only still there for the other devices.
        func shown(_ s: BrowserState) -> [String: [String]] {
            Dictionary(uniqueKeysWithValues: s.spaces.indices.filter { s.spaces[$0].kind == .shared }.map { (s.spaces[$0].name, Self.titles(s.syncTree(s.savedTabs(in: $0).map(Node.tab)))) } + [("favorites", Self.titles(s.syncTree(s.shownFavorites.map(Node.tab))))])
        }
        func all(_ s: BrowserState) -> [String] { lists(s).sorted { $0.key < $1.key }.flatMap(\.value) }
        func number(_ d: DeviceTabs, _ list: String) -> Int { list == "favorites" ? d.favorites_modified : d.spaces.first { $0.name == list }?.modified ?? 0 }
        func has(_ lists: [String: [String]], _ t: String) -> [String] { lists.filter { $0.value.contains(t) }.map(\.key).sorted() }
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
            counted.remove(t)
        }
        /// Tabs whose move the phone forgot halfway, with everything else since its backup. Deleting one of the two on a Mac may take both.
        var forgotten = Set<String>()
        /// Whether the tab may have left this device the way it did.
        func fair(_ t: String) -> Bool {
            if removed.contains(t) { return true }
            guard let l = ledger.last[t], !l.whys.contains(.dropped), !l.whys.contains(.mistaken) else { return false }
            let whys = ["Personal", "Work", "favorites"].compactMap { ledger.at[l.who]?[$0]?.why[t] }
            if whys.contains(.removedOnPhone) || whys.contains(.removedOnMac) { return true }
            // From here on nobody removed it. Two Macs may overwrite each other's lists, but the phone has no part in it.
            // It took the phone's old list without the tab, and then it must have had it in the new one, unless that was taken out on a Mac.
            return macs.count > 1 && (!l.whys.contains(.movedOnPhone) || whys.contains(.movedOnMac))
        }
        func check(_ what: String) {
            let here = Set(shown(p).values.flatMap { $0 }), has = macs.reduce(here) { $0.union(all($1.file)) }
            made.formUnion(has)
            for t in made.subtracting(removed).subtracting(has) where counted.insert(t).inserted {
                // With one Mac there's nobody else who could have overwritten it, and removing one of two leaves the other.
                #expect(fair(t) && (macs.count > 1 || forgotten.contains(t)), "seed \(seed), after \(what): \(t) is gone (\(ledger.cause(t)))")
                if ProcessInfo.processInfo.environment["COUNT"] != nil { print("GONE \(macs.count) Mac(s), \(p.closed.contains { $0.tab.title == t } ? "reopenable on the phone" : "never on the phone"), \(ledger.cause(t))") }
            }
        }
        /// One time in ten nothing goes up, and one in ten it does but the phone never hears so.
        func syncPhone(_ luck: Int = 9) {
            let others = repo.filter { $0.key != "phone" }.values.sorted { $0.updated > $1.updated }, was = lists(p), own = repo["phone"], show = shown(p)
            /// What's only still in a list for the other devices, because you moved it to another one.
            for x in was { left[x.key, default: []].formUnion(x.value.filter { t in x.value.count { $0 == t } > show[x.key]!.count { $0 == t } }) }
            let moved = left
            let file = Self.sync(&p, others, own: own, answered: luck > 1), here = lists(p), before = ledger.at["phone"] ?? [:]
            for list in ["Personal", "Work", "favorites"] {
                var newest = others[0]
                for d in others where number(d, list) >= number(newest, list) { newest = d }
                let there = lists(newest)[list] ?? []
                // The phone never removes what a Mac saved after the phone last sent that list, or anything when it connects anew.
                // What you moved goes only when every Mac has it in another list.
                // Unless its own newer file says that it was removed before.
                let gone = own.map { number($0, list) > number(newest, list) ? Set(there).subtracting(lists($0)[list] ?? []) : [] } ?? []
                for t in there where !here[list]!.contains(t) && (joins && !gone.contains(t) || savedAt[list]?[t].map({ $0.step > sentAt && $0.clock <= number(newest, list) }) == true) {
                    #expect(unsent[list]?.contains(t) == true || moved[list]?.contains(t) == true, "seed \(seed), step \(count): the phone took \(t) out of \(list)")
                }
                let best = ledger.versions[list]?[number(newest, list)] ?? Ledger.Version(), mine = before[list] ?? Ledger.Version()
                var now = Ledger.Version()
                for t in Set(there + was[list]! + Array(best.why.keys) + Array(mine.why.keys) + (own.flatMap { lists($0)[list] } ?? [])) {
                    if here[list]!.contains(t) { now.how[t] = there.contains(t) ? best.how[t] ?? .onMac : mine.how[t] ?? .savedOnPhone; continue }
                    if moved[list]?.contains(t) == true, there.contains(t) || was[list]!.contains(t), unsent[list]?.contains(t) != true {
                        let everywhere = others.allSatisfy { d in lists(d).contains { $0.key != list && $0.value.contains(t) } }
                        now.why[t] = best.why[t] ?? .movedOnPhone
                        if there.contains(t), !gone.contains(t) { #expect(everywhere, "seed \(seed), step \(count): \(t) left \(list) before every Mac had it elsewhere") }
                    } else if unsent[list]?.contains(t) == true {
                        now.why[t] = .removedOnPhone
                    } else {
                        now.why[t] = there.contains(t) ? (own.map { ledger.versions[list]?[number($0, list)]?.why[t] } ?? nil) ?? .dropped : best.why[t] ?? mine.why[t] ?? (was[list]!.contains(t) ? .mistaken : nil)
                    }
                }
                ledger.at["phone", default: [:]][list] = now
                if here[list] != nil { ledger.versions[list, default: [:]][number(file, list)] = now }
            }
            for t in Set(was.values.flatMap { $0 }) where has(here, t).isEmpty { ledger.left(t, "phone", from: has(was, t), before: before) }
            joins = false
            guard luck > 0 else { return }
            (repo["phone"], sentAt, unsent, left) = (file, count, [:], [:])
        }
        func stamp(_ m: Int) {
            let edited = macs[m].edited
            macs[m].stamp(clock)
            for list in edited { ledger.stamp(macs[m].file.id, list ?? "favorites", clock) }
        }
        func syncMac(_ m: Int) {
            stamp(m)
            let id = macs[m].file.id, old = macs[m].file, was = lists(old), before = ledger.at[id] ?? [:]
            macs[m].sync(&repo, clock)
            let now = lists(macs[m].file)
            for list in now.keys where number(macs[m].file, list) != number(old, list) { ledger.take(id, list, number(macs[m].file, list)) }
            for t in Set(was.values.flatMap { $0 }) where has(now, t).isEmpty {
                ledger.left(t, id, from: has(was, t), before: before)
                let saves = ledger.last[t]!.hows.contains(.savedOnPhone) && (all(p).contains(t) || repo["phone"].map(all)?.contains(t) == true)
                #expect(fair(t) || saves, "seed \(seed), step \(count): \(t) left \(id) (\(ledger.cause(t)))")
                if ProcessInfo.processInfo.environment["COUNT"] != nil, !removed.contains(t) { print("LEFT \(macs.count) Mac(s), \(all(p).contains(t) ? "the phone still has it and sends it again" : "not on the phone"), \(ledger.cause(t))") }
            }
        }
        func editMac(_ m: Int) {
            let before = lists(macs[m].file), id = macs[m].file.id
            defer {
                let after = lists(macs[m].file)
                for (list, now) in after {
                    let new = Set(now).filter { t in now.filter { $0 == t }.count > before[list]!.filter { $0 == t }.count }, out = Set(before[list]!).subtracting(now)
                    ledger.edit(id, list, out: out.filter { t in after.contains { $0.key != list && $0.value.filter { $0 == t }.count > before[$0.key]!.filter { $0 == t }.count } }, .movedOnMac, in: new, .onMac)
                    ledger.edit(id, list, out: out.filter { t in !after.contains { $0.key != list && $0.value.filter { $0 == t }.count > before[$0.key]!.filter { $0 == t }.count } }, .removedOnMac, in: [], .onMac)
                    for t in new {
                        savedAt[list, default: [:]][t] = (count, clock)
                        saved(t, on: id, knownTo: before.values.contains { $0.contains(t) })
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
                macs[m].file.spaces[1 - i].tree.append(node(t))
                macs[m].edited.insert(macs[m].file.spaces[1 - i].name)
            }
        }
        func editPhone() {
            let before = lists(p), seen = shown(p)
            defer {
                let after = shown(p)
                for (list, now) in lists(p) {
                    for t in Set(before[list]!) where now.filter({ $0 == t }).count < before[list]!.filter({ $0 == t }).count { unsent[list, default: []].insert(t) }
                    let new = Set(now).subtracting(before[list]!), from = new.filter { t in seen.values.contains { $0.contains(t) } && before[list]?.contains(t) == false && !before.contains { $0.value.contains(t) && after[$0.key]!.filter { $0 == t }.count >= seen[$0.key]!.filter { $0 == t }.count && seen[$0.key]!.contains(t) } }
                    ledger.edit("phone", list, out: [], .removedOnPhone, in: from, .movedOnPhone)
                    ledger.edit("phone", list, out: [], .removedOnPhone, in: new.subtracting(from), .savedOnPhone)
                }
                // Taken out of the list it was moved to: the old one is about to lose it too.
                for (id, l) in p.tabs.compactMap({ id, t in t.leaving.map { (id, $0) } }) where !after[l.to ?? "favorites"]!.contains(p.tabs[id]!.title) {
                    let list = p.favorites.contains(id) ? "favorites" : p.spaces.first { BrowserState.ids(in: $0.pinned + $0.kept).contains(id) }!.name
                    unsent[list, default: []].insert(p.tabs[id]!.title)
                }
            }
            let i = p.sharedSpace(named: roll(2) == 0 ? "Personal" : "Work")!
            let folders = p.savedRows(in: i).filter { $0.folderOpen != nil && $0.section == .pinned && $0.depth == 0 }.map(\.id)
            let saved = p.savedTabs(in: i) + p.shownFavorites
            switch roll(10) {
            case 0, 1, 2:
                let t = [all(p), removed.sorted()][safe: roll(8)]?.randomElement(using: &dice) ?? "T\(count)"
                p.move(p.open("https://\(t.lowercased()).example.com/", title: t, in: i), to: [.pinned, .kept, .favorites][roll(3)], in: i)
            case 3: if let x = saved.randomElement(using: &dice) { p.close(x) }
            case 4:
                guard let x = saved.randomElement(using: &dice) else { break }
                let t = p.tabs[x]!.title
                p.remove(x)
                took(t, shown(p).values.flatMap { $0 })
            case 5, 6, 7:
                // Anywhere, also to Mobile, which makes a copy.
                let to = [p.sharedSpace(named: "Personal")!, p.sharedSpace(named: "Work")!, p.spaces.firstIndex { $0.kind == .mobile }!][roll(5) % 3]
                if let x = (saved + folders).randomElement(using: &dice) { p.move(x, to: [.pinned, .kept, .favorites][roll(3)], in: to, at: roll(3), folder: roll(3) == 0 ? folders.first { $0 != x } : nil) }
            case 8: if let f = folders.first { p.rename(f, to: "P\(count)") }
            default: if let f = folders.first, roll(3) == 0 { p.deleteFolder(f) }
            }
            p.trackChanges()
        }

        for m in macs.indices { syncMac(m) }
        for _ in 0..<80 {
            clock += 1 + roll(500)
            count += 1
            let m = roll(macs.count), awake = clock >= sleeps[m]
            switch roll(20) {
            case 0..<6: if awake || roll(4) == 0 { editMac(m) }
            case 6..<11: editPhone()
            case 11..<15: if awake { syncMac(m) }
            case 15: stamp(m)
            case 16: sleeps[m] = clock + 3_600
            case 17 where roll(4) == 0:
                // Stopped syncing for a while, with the app closed, and then connected to the same repo again; half the time
                // only with another token, which changes nothing.
                let stops = roll(2) == 0
                if stops { p.forgetSync() }
                for _ in 0..<3 { editPhone() }
                if stops { (unsent, joins) = ([:], true) }
                p = try! JSONDecoder().decode(BrowserState.self, from: JSONEncoder().encode(p))
                p.reconcile(with: mobileLast)
                syncPhone()
            case 17 where roll(3) == 0:
                // Back from a backup, or without anything it had saved. What was only here is lost with it.
                let there = Set(repo.values.flatMap { all($0) } + macs.flatMap { all($0.file) })
                removed.formUnion(Set(all(p)).subtracting(there))
                let moving = Set(p.moved.map(\.url))
                if roll(3) == 0 {
                    (p, unsent, left, joins) = (BrowserState(), [:], [:], true)
                    p.reconcile(with: mobileLast)
                } else {
                    (p, unsent, left) = (backup.0, backup.1, [:])
                    for list in unsent.keys {
                        let e = p.sharedSpace(named: list).map { p.spaces[$0].elsewhere } ?? p.favoritesElsewhere
                        if let own = repo["phone"], number(own, list) > e.lastSent { unsent[list] = [] }
                    }
                }
                forgotten.formUnion(made.filter { moving.subtracting(p.moved.map(\.url)).contains("https://\($0.lowercased()).example.com/") })
                syncPhone()
            case 18 where roll(3) == 0: backup = (p, unsent)
            default: syncPhone(roll(10))
            }
            check("step \(count)")
        }
        for _ in 0..<8 {
            for m in macs.indices {
                clock += 400
                syncMac(m)
                syncPhone()
                check("the last syncs")
            }
        }
        if ProcessInfo.processInfo.environment["COUNT"] != nil { print("COUNT \(macs.count) \(made.count) \(counted.count)") }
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
