import Foundation
import Testing
@testable import ValerieCore

/// What the phone's edits do to a Mac's saved tabs. Each case ends in the file the phone would send; `cargo test
/// ios_compat` gives that file to the Mac's own `apply_remote` and checks that the Mac ends up with `expected`.
struct PhoneEdits {
    struct Case: Codable, Equatable { var name: String; var mac, phone, expected: DeviceTabs }

    static func mac(_ tree: [SyncNode], kept: [SyncNode] = [], modified: Int, favorites: [SyncNode] = [], favoritesModified: Int = 0) -> DeviceTabs {
        DeviceTabs(device: "Mac", id: "mac", updated: 1, spaces: [SyncedSpace(name: "Personal", tree: tree, kept: kept, modified: modified)],
                   favorites: favorites, favoritesModified: favoritesModified)
    }

    /// A phone that synced with `mac` and has nothing of its own.
    static func phone(after mac: DeviceTabs) -> BrowserState {
        var s = BrowserState()
        s.reconcile(with: .standard)
        s.applyRemote([mac], from: "me/valerie-sync")
        return s
    }

    static func sync(_ s: inout BrowserState, _ devices: [DeviceTabs], now: Int = 5_000, repo: String = "me/valerie-sync") -> DeviceTabs {
        s.applyRemote(devices, from: repo)
        let file = s.deviceTabs(name: "Phone", id: "phone", now: 1)
        s.published(file, now: now)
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
        out.append(Case(name: "connecting to the same repo again brings nothing back", mac: fewer, phone: sync(&p, [fewer], now: 9_000), expected: fewer))
        p = phone(after: start)
        pin("Trip", &p)
        out.append(Case(name: "connecting again keeps an edit that wasn't sent yet", mac: fewer, phone: sync(&p, [fewer], now: 9_000),
                        expected: mac([node("Mail"), node("Trip")], modified: 3_001, favoritesModified: 3_000)))
        p = phone(after: start)
        let elsewhere = mac([node("Work")], modified: 4_000)
        out.append(Case(name: "another repo is met for the first time: the phone's tabs join", mac: elsewhere, phone: sync(&p, [elsewhere], repo: "me/other"),
                        expected: mac([node("Work"), node("Mail"), reading], kept: [node("Docs")], modified: 4_001, favorites: [node("Music")], favoritesModified: 1)))
        return out
    }

    @Test func macGetsWhatItShould() throws {
        let cases = Self.cases()
        for c in cases {
            var m = Mac(c.mac)
            m.apply(c.phone)
            #expect(m.file.spaces == c.expected.spaces && m.file.favorites == c.expected.favorites && m.file.favorites_modified == c.expected.favorites_modified, "\(c.name): \(m.file)")
        }
        let file = fixture("phone-edits.json"), encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        if ProcessInfo.processInfo.environment["WRITE_FIXTURES"] != nil { try encoder.encode(cases).write(to: file) }
        #expect(try json([Case].self, "phone-edits.json") == cases, "run WRITE_FIXTURES=1 swift test, then cargo test ios_compat")
    }

    /// The desktop's rule, for the cases and the random runs here; ios_compat.rs uses the real one.
    struct Mac {
        var file: DeviceTabs
        init(_ f: DeviceTabs) { file = f }

        mutating func apply(_ phone: DeviceTabs) {
            if let theirs = phone.spaces.first(where: { $0.name == "Personal" }), theirs.modified > file.spaces[0].modified {
                (file.spaces[0].tree, file.spaces[0].kept, file.spaces[0].modified) = (theirs.tree, theirs.kept, theirs.modified)
            }
            if phone.favorites_modified > file.favorites_modified { (file.favorites, file.favorites_modified) = (phone.favorites, phone.favorites_modified) }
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

    /// Any order of edits, syncs and time offline: a pin made on the Mac is only ever gone after someone removed it, and
    /// once both have synced they have the same lists.
    @Test(arguments: 0..<400) func nothingPinnedOnTheMacIsLost(seed: Int) {
        var dice = Dice(state: UInt64(seed)), clock = 1_000_000, count = 0, removed = Set<String>(), pinnedOnMac = Set<String>()
        var m = Mac(Self.mac([node("Start"), .folder(name: "F", children: [node("Inside")])], kept: [node("Low")], modified: seed.isMultiple(of: 3) ? 0 : 999_000, favorites: [node("Star")]))
        pinnedOnMac = ["Start", "Inside", "Low", "Star"]
        var inRepo = m.file, fromPhone: DeviceTabs?
        var p = BrowserState()
        p.reconcile(with: .standard)
        func syncMac() {
            inRepo = m.file
            if let f = fromPhone { m.apply(f) }
        }
        func syncPhone() { fromPhone = Self.sync(&p, [inRepo], now: clock) }
        func check(_ what: String) {
            let has = Set(Self.titles(m.file.spaces[0].tree + m.file.spaces[0].kept + m.file.favorites))
            #expect(pinnedOnMac.subtracting(removed).subtracting(has).isEmpty, "seed \(seed), after \(what)")
        }
        for _ in 0..<60 {
            clock += Int.random(in: 1...500, using: &dice)
            count += 1
            let new = "T\(count)"
            switch Int.random(in: 0..<10, using: &dice) {
            case 0, 1:
                pinnedOnMac.insert(new)
                if count.isMultiple(of: 4) {
                    m.file.favorites.insert(node(new), at: 0)
                    m.file.favorites_modified = clock
                } else if count.isMultiple(of: 3), let f = m.file.spaces[0].tree.firstIndex(where: { if case .folder = $0 { true } else { false } }), case .folder(let name, let c) = m.file.spaces[0].tree[f] {
                    m.file.spaces[0].tree[f] = .folder(name: name, children: c + [node(new)])
                    m.file.spaces[0].modified = clock
                } else {
                    m.file.spaces[0].tree.insert(node(new), at: Int.random(in: 0...m.file.spaces[0].tree.count, using: &dice))
                    m.file.spaces[0].modified = clock
                }
            case 2:
                guard let t = Self.titles(m.file.spaces[0].tree + m.file.spaces[0].kept).randomElement(using: &dice) else { break }
                removed.insert(t)
                (m.file.spaces[0].tree, m.file.spaces[0].kept) = (Self.dropping(t, m.file.spaces[0].tree), Self.dropping(t, m.file.spaces[0].kept))
                m.file.spaces[0].modified = clock
            case 3: Self.pin(new, &p, to: [.pinned, .kept, .favorites][count % 3])
            case 4:
                let saved = p.favorites + BrowserState.ids(in: p.spaces[0].pinned + p.spaces[0].kept)
                guard let i = saved.randomElement(using: &dice) else { break }
                if count.isMultiple(of: 2) { p.close(i) } else {
                    removed.insert(p.tabs[i]!.title)
                    p.remove(i)
                }
                p.trackChanges()
            case 5:
                let rows = BrowserState.ids(in: p.spaces[0].pinned + p.spaces[0].kept) + p.spaces[0].pinned.map(\.id)
                guard let i = rows.randomElement(using: &dice) else { break }
                let folder = p.spaces[0].pinned.first { if case .folder = $0 { true } else { false } }?.id
                p.move(i, to: count.isMultiple(of: 2) ? .pinned : .kept, in: 0, at: 0, folder: count.isMultiple(of: 4) && folder != i ? folder : nil)
                p.trackChanges()
            case 6 where count.isMultiple(of: 5):
                if let f = p.spaces[0].pinned.first(where: { if case .folder = $0 { true } else { false } }) { p.deleteFolder(f.id) }
                p.trackChanges()
            case 6, 7: syncMac()
            default: syncPhone()
            }
            check("step \(count)")
        }
        for _ in 0..<3 {
            clock += 1_000
            syncMac()
            syncPhone()
            syncMac()
            check("the last syncs")
        }
        #expect(p.syncTree(p.spaces[0].pinned) == m.file.spaces[0].tree && p.syncTree(p.spaces[0].kept) == m.file.spaces[0].kept && p.syncTree(p.favorites.map(Node.tab)) == m.file.favorites, "seed \(seed): the same lists")
    }
}
