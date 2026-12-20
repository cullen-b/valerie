import Foundation
import Testing
@testable import ValerieCore

/// Spaces that are made, renamed and deleted on up to three Macs while one or two phones save, move and remove tabs, files
/// that go missing, and Macs that sync between a phone's reading and its writing. `PhoneEdits.noSavedTabIsEverLost` has what
/// two Macs do to each other and phones that come back from a backup.
struct Spaces {
    typealias Mac = PhoneEdits.Mac

    /// The rules, after every step:
    /// 1. A tab that nobody removed shows in a saved list on a phone or is in one on a Mac. Being in a file or among the closed
    ///    tabs doesn't count.
    /// 2. A Mac's sync takes such a tab from it only while a phone still shows it and sends it again: one that a phone saved, or
    ///    that was in two places until someone took out one of them.
    /// And once all have synced, every Mac has every such tab, except in a space that the settings dropped and some device still
    /// has: the phone doesn't send that one.
    /// What several Macs do to each other isn't counted: for rule 1, tabs that a Mac saved or moved, where Macs edit without
    /// syncing first or their files went missing; for rule 2, all that a Mac saved or moved; and for both, tabs that were only in
    /// a space that one Mac deleted or renamed and another Mac or phone kept.
    /// Nor is it, with several Macs, once a Mac's file went missing that a phone hadn't read: another Mac may have taken a list
    /// from it that never had the tab, and to the phone that looks like a removal. COUNT=1 prints what's lost that way.
    @Test(arguments: (Int(ProcessInfo.processInfo.environment["FROM"] ?? "") ?? 0)..<(Int(ProcessInfo.processInfo.environment["RUNS"] ?? "") ?? 3_000)) func noTabIsLostWhenSpacesComeAndGo(seed: Int) {
        var dice = PhoneEdits.Dice(state: UInt64(seed)), clock = 1_000_000, step = 0
        func roll(_ n: Int) -> Int { Int.random(in: 0..<n, using: &dice) }
        let macCount = 1 + seed % 3, phoneCount = seed % 8 == 7 ? 2 : 1
        /// Whether Macs edit lists that they haven't synced for a while.
        let stale = macCount == 1 || seed % 2 == 0
        let start = PhoneEdits.mac([node("Mail"), node("Plan")], kept: [node("Low")], modified: 999_000, favorites: [node("Star")], favoritesModified: 999_000,
                                   [SyncedSpace(name: "Work", tree: [node("Wiki"), .folder(name: "F", children: [node("Docs")])], modified: 999_100),
                                    SyncedSpace(name: "Yard", tree: [], kept: [node("Rose")], modified: 999_200)])
        var macs = (0..<macCount).map { n in
            var d = start
            d.id = "m\(n)"
            return Mac(d)
        }
        var repo: [String: DeviceTabs] = [:], config = ["Personal", "Work", "Yard"]
        /// What each Mac did to the settings and hasn't sent.
        var changes = macs.map { _ in [(from: String?, to: String?)]() }, sleeps = macs.map { _ in 0 }
        func settings() -> AppConfig { AppConfig(yaml: "spaces: [" + config.map { "{name: \($0)}" }.joined(separator: ", ") + "]\nmobile: {space: {position: last}}") }
        var phones = (0..<phoneCount).map { _ in BrowserState() }

        var made = Set<String>(), removed = Set<String>(), lastOne = Set<String>(), copies: [String: Int] = [:], savedOnPhone = Set<String>(), doneOnMac = Set<String>(), said = Set<String>()
        func titles(_ s: SyncedSpace) -> [String] { PhoneEdits.titles(s.tree + s.kept) }
        func all(_ d: DeviceTabs) -> [String] { d.spaces.flatMap(titles) + PhoneEdits.titles(d.favorites) }
        func shown(_ p: BrowserState) -> [String] { (p.spaces.indices.filter { p.spaces[$0].kind == .shared }.flatMap { p.savedTabs(in: $0) } + p.shownFavorites).map { p.tabs[$0]!.title } }
        /// Someone took it out of one place where they saw it; the last one they saw, or the second, and it's removed.
        func took(_ t: String, _ left: [String]) {
            copies[t, default: 0] += 1
            if !left.contains(t) || copies[t]! > 1 { removed.insert(t) }
            if !left.contains(t) { lastOne.insert(t) }
        }
        /// Tabs that were only in a space when the settings dropped it, which other devices may still have.
        var adrift = Set<String>(), lostFiles = false
        /// When each phone last read the files, and whether one went missing that a phone hadn't read.
        var read = phones.map { _ in 0 }, unread = false
        func lose(_ id: String) {
            if macCount > 1, let d = repo[id], d.mobile == nil, read.contains(where: { $0 < d.updated }) { unread = true }
            (repo[id], lostFiles) = (nil, true)
        }
        func free(_ t: String) -> Bool { removed.contains(t) || macCount + phoneCount > 2 && adrift.contains(t) || macCount > 1 && (stale || lostFiles) && doneOnMac.contains(t) }
        /// A Mac may lack it because of what another one did.
        func byMacs(_ t: String) -> Bool { removed.contains(t) || macCount + phoneCount > 2 && adrift.contains(t) || macCount > 1 && doneOnMac.contains(t) }
        func check(_ what: String) {
            let there = Set(macs.flatMap { all($0.file) } + phones.flatMap(shown))
            made.formUnion(there)
            for t in made.subtracting(there) where !free(t) && said.insert(t).inserted {
                if !unread { Issue.record("seed \(seed), step \(step), \(what): \(t) is gone") } else if ProcessInfo.processInfo.environment["COUNT"] != nil { print("UNREAD \(macCount) Mac(s): \(t) is gone, seed \(seed)") }
            }
        }
        func trace(_ what: String) {
            guard ProcessInfo.processInfo.environment["TRACE"] == "\(seed)" else { return }
            func l(_ d: DeviceTabs) -> String { (d.spaces.map { "\($0.name)@\($0.modified % 100_000)[\(PhoneEdits.titles($0.tree).joined(separator: " "))|\(PhoneEdits.titles($0.kept).joined(separator: " "))]" } + ["fav@\(d.favorites_modified % 100_000)[\(PhoneEdits.titles(d.favorites).joined(separator: " "))]"]).joined(separator: " ") }
            func name(_ p: BrowserState, _ id: TabID) -> String { p.tabs[id]!.title + (p.tabs[id]!.leaving == nil ? "" : "~") }
            print("--- \(step) \(what) config \(config)")
            for m in macs { print("   \(m.file.id): \(l(m.file))") }
            for p in phones {
                let spaces = p.spaces.filter { $0.kind == .shared }.map { s in "\(s.name)\(s.inSettings == false ? "(dropped)" : "")@\(s.pinnedModified % 100_000)[\(BrowserState.ids(in: s.pinned + s.kept).map { name(p, $0) }.joined(separator: " "))]" }
                print("   phone: \(spaces.joined(separator: " ")) fav@\(p.favoritesModified % 100_000)[\(p.favorites.map { name(p, $0) }.joined(separator: " "))] moved", p.moved.map { "\($0.url.dropFirst(8).prefix(5)):\($0.from ?? "fav")>\($0.to ?? "fav")" })
            }
            for (id, d) in repo.sorted(by: { $0.key < $1.key }) { print("   repo \(id)@\(d.updated % 100_000): \(l(d))") }
        }
        func syncMac(_ m: Int) {
            clock += 1
            for c in changes[m] {
                if let from = c.from {
                    for d in macs.map(\.file) + phones.map({ $0.deviceTabs(name: "", id: "") }) {
                        let inIt = d.spaces.filter { $0.name == from }.flatMap { titles($0) + $0.pinned.map(\.title) }
                        adrift.formUnion(Set(inIt).subtracting(d.spaces.filter { $0.name != from }.flatMap { titles($0) } + PhoneEdits.titles(d.favorites)))
                    }
                }
                if let from = c.from, let i = config.firstIndex(of: from) { if let to = c.to { config[i] = to } else { config.remove(at: i) } } else if c.from == nil, let to = c.to { config.append(to) }
            }
            changes[m] = []
            // Where it came from and where it went are both deleted.
            for x in phones.flatMap(\.moved) where ![x.from, x.to].contains(where: { $0 == nil || config.contains($0!) }) { removed.formUnion(made.filter { x.url == "https://\($0.lowercased()).example.com/" }) }
            for name in config where !macs[m].file.spaces.contains(where: { $0.name == name }) { macs[m].file.spaces.append(SyncedSpace(name: name)) }
            let before = Set(all(macs[m].file))
            macs[m].sync(&repo, clock)
            // Another Mac still has it in a space that the settings dropped.
            let kept = Set(macs.flatMap { $0.file.spaces.filter { !config.contains($0.name) }.flatMap(titles) })
            for t in before.subtracting(all(macs[m].file)).subtracting(kept) where !unread && !byMacs(t) && !((savedOnPhone.contains(t) || copies[t] != nil) && phones.contains { shown($0).contains(t) }) {
                Issue.record("seed \(seed), step \(step): \(t) left \(macs[m].file.id)")
            }
        }
        /// One time in ten nothing goes up, and one in ten it does but the phone never hears so.
        func syncPhone(_ n: Int, _ luck: Int = 9) {
            let id = "phone\(n)", others = repo.values.filter { $0.id != id }.sorted { $0.id < $1.id }, own = repo[id]
            read[n] = clock
            phones[n].reconcile(with: settings())
            phones[n].applyRemote(others, own: own, from: "me/valerie-sync")
            var file = phones[n].deviceTabs(name: id, id: id, now: clock)
            file.updated = clock
            phones[n].sending(file)
            if roll(5) == 0 { syncMac(roll(macCount)) }
            if luck > 0 { repo[id] = file }
            if luck > 1 { phones[n].uploaded(file) }
        }
        func editMac(_ m: Int) {
            func take(_ t: String, _ i: Int) {
                let s = macs[m].file.spaces[i]
                (macs[m].file.spaces[i].tree, macs[m].file.spaces[i].kept) = (PhoneEdits.dropping(t, s.tree), PhoneEdits.dropping(t, s.kept))
                macs[m].edited.insert(s.name)
            }
            let count = macs[m].file.spaces.count, i = roll(count), name = macs[m].file.spaces[i].name
            switch roll(12) {
            case 0, 1, 2:
                let t = "T\(step)"
                doneOnMac.insert(t)
                if roll(2) == 0 { macs[m].file.spaces[i].tree.append(node(t)) } else { macs[m].file.spaces[i].kept.append(node(t)) }
                macs[m].edited.insert(name)
            case 3, 4:
                guard let t = titles(macs[m].file.spaces[i]).randomElement(using: &dice) else { break }
                take(t, i)
                took(t, all(macs[m].file))
            case 5, 6:
                let to = roll(count)
                guard to != i, let t = titles(macs[m].file.spaces[i]).randomElement(using: &dice) else { break }
                doneOnMac.insert(t)
                take(t, i)
                macs[m].file.spaces[to].kept.append(node(t))
                macs[m].edited.insert(macs[m].file.spaces[to].name)
            case 7, 8:
                guard name != "Personal" else { break }
                let there = titles(macs[m].file.spaces[i])
                macs[m].file.spaces.remove(at: i)
                macs[m].edited.remove(name)
                changes[m].append((name, nil))
                for t in there { took(t, all(macs[m].file)) }
            case 9:
                guard name != "Personal" else { break }
                macs[m].file.spaces[i].name = "R\(step)"
                if macs[m].edited.remove(name) != nil { macs[m].edited.insert("R\(step)") }
                changes[m].append((name, "R\(step)"))
            default:
                guard count < 5 else { break }
                macs[m].file.spaces.append(SyncedSpace(name: "S\(step)"))
                changes[m].append((nil, "S\(step)"))
            }
        }
        func editPhone(_ n: Int) {
            let shared = phones[n].spaces.indices.filter { phones[n].spaces[$0].kind == .shared }, to = shared[roll(shared.count)], place = [TabPlace.pinned, .kept, .kept, .favorites][roll(4)]
            let saved = shared.flatMap { phones[n].savedTabs(in: $0) } + phones[n].shownFavorites
            switch roll(8) {
            case 0, 1:
                let t = "P\(step)"
                savedOnPhone.insert(t)
                phones[n].move(phones[n].open("https://\(t.lowercased()).example.com/", title: t, in: to), to: place, in: to)
            case 2:
                guard let x = saved.randomElement(using: &dice) else { break }
                let t = phones[n].tabs[x]!.title
                phones[n].remove(x)
                took(t, shown(phones[n]))
            case 3: if let x = saved.randomElement(using: &dice) { phones[n].close(x) }
            default: if let x = saved.randomElement(using: &dice) { phones[n].move(x, to: place, in: to) }
            }
            phones[n].trackChanges()
        }

        for m in macs.indices { syncMac(m) }
        for n in phones.indices { syncPhone(n) }
        for _ in 0..<60 {
            (clock, step) = (clock + 2 + roll(500), step + 1)
            let m = roll(macCount), n = roll(phoneCount), awake = clock >= sleeps[m]
            switch roll(20) {
            case 0..<5 where stale: if awake || roll(4) == 0 { editMac(m) }
            case 0..<5 where awake:
                syncMac(m)
                clock += 2
                editMac(m)
                clock += 2
                syncMac(m)
            case 5..<10: editPhone(n)
            case 10..<14: if awake { syncMac(m) }
            case 14: sleeps[m] = clock + 3_000
            case 15:
                lose(roll(3) == 0 ? "phone\(n)" : "m\(m)")
            case 16 where roll(4) == 0: for id in repo.keys { lose(id) }
            default: syncPhone(n, roll(10))
            }
            trace("")
            check("")
        }
        for _ in 0..<8 {
            for m in macs.indices {
                clock += 400
                syncMac(m)
                for n in phones.indices { syncPhone(n) }
                check("the last syncs")
            }
        }
        trace("end")
        let dropped = Set(macs.flatMap { $0.file.spaces.filter { !config.contains($0.name) }.flatMap(titles) } + phones.flatMap { p in p.spaces.filter { $0.inSettings == false }.flatMap { BrowserState.ids(in: $0.pinned + $0.kept) }.map { p.tabs[$0]!.title } })
        if ProcessInfo.processInfo.environment["COUNT"] != nil {
            let back = lastOne.intersection(macs.flatMap { all($0.file) } + phones.flatMap(shown))
            print("SPACES \(macCount) Mac(s), \(phoneCount) phone(s)\(lostFiles ? ", files went missing" : ""): \(made.count) \(lastOne.count) \(back.count) \(seed)")
        }
        // Two phones that chose the same number for different lists, or have none yet: the Macs get the tab with the next edit.
        func lists(_ d: DeviceTabs) -> [(name: String, modified: Int, has: [String])] { d.spaces.map { ($0.name, $0.modified, titles($0)) } + [("favorites", d.favorites_modified, PhoneEdits.titles(d.favorites))] }
        func tied(_ m: DeviceTabs) -> Set<String> {
            let mine = lists(m), theirs = phoneCount < 2 ? [] : repo.values.filter { $0.mobile != nil }.flatMap(lists)
            return Set(theirs.filter { x in mine.first { $0.name == x.name }.map { $0.modified == x.modified } ?? (x.modified == 0) }.flatMap(\.has))
        }
        for m in macs { for t in made.subtracting(all(m.file)).subtracting(dropped).subtracting(tied(m.file)) where !unread && !byMacs(t) && said.insert(t).inserted { Issue.record("seed \(seed): \(m.file.id) never got \(t)") } }
    }
}
