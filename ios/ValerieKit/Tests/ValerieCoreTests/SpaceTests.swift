import Foundation
import Testing
@testable import ValerieCore

/// Spaces that are made, renamed and deleted on up to three Macs while one or two phones save, move and remove tabs, files
/// that go missing, phones that come back from a backup, a Mac that loses its saved state, names that are used again or change
/// their case, and Macs that sync between a phone's reading and its writing. `PhoneEdits.noSavedTabIsEverLost` has what two Macs do to each other.
struct Spaces {
    typealias Mac = PhoneEdits.Mac
    static func number(_ name: String) -> Int? { ProcessInfo.processInfo.environment[name].flatMap { Int($0) } }

    /// The rules, after every step:
    /// 1. A tab that nobody removed shows in a saved list on a phone or is in one on a Mac. Being in a file or among the closed
    ///    tabs doesn't count.
    /// 2. A Mac's sync takes such a tab from it only while a phone still shows it and sends it again: one that a phone saved, or
    ///    that was in two places until someone took out one of them, or, where a name is used again, one that was in the list that the
    ///    Mac took an older one of the phone's over, or one that the Mac had when it lost its state.
    /// And once all have synced, every Mac has every such tab, except in a space that the settings dropped and some device still
    /// has: the phone doesn't send that one.
    /// What several Macs do to each other isn't counted: for rule 1, tabs that a Mac saved or moved, where Macs edit without
    /// syncing first or their files went missing; for rule 2, all that a Mac saved or moved; and for both, tabs that were only in
    /// a space that one Mac deleted or renamed and another Mac or phone kept.
    /// Nor is it, with several Macs, once a Mac's file went missing that a phone hadn't read: another Mac may have taken a list
    /// from it that never had the tab, and to the phone that looks like a removal. COUNT=1 prints what's lost that way.
    /// Nor are tabs that the only Mac loses because it takes an edit of the phone's over them: the list is another space's that has the
    /// name now, and the phone hadn't read of that (see the README). Names are used again with one Mac only, because several would do the same to each other.
    /// Nor, when the Mac lost its state, are tabs that only it had, and those in a list that's edited there, or whose space is deleted or
    /// renamed, before it has what the phone had there again, or the phone has looked (also in the README).
    /// No tab is twice in one space, and no space is twice in the row, also when the spaces are dragged and the app starts again. A
    /// tab that someone put a second time in a space is let off.
    /// 3. With one Mac and one phone that take turns, a tab whose last copy was removed doesn't come back. Where both edit before they
    ///    sync, a phone is restored, or a file goes missing, it may. So it may when it's removed after the Mac lost its state, before the
    ///    phone looks, and once when its space was deleted or renamed, because the Mac makes that again from the
    ///    phone's file, or takes its list for a new one with the name.
    @Test(arguments: Array(stride(from: number("FROM") ?? 0, to: number("RUNS") ?? 3_000, by: number("BY") ?? 1))) func noTabIsLostWhenSpacesComeAndGo(seed: Int) {
        var dice = PhoneEdits.Dice(state: UInt64(seed)), clock = 1_000_000, step = 0
        func roll(_ n: Int) -> Int { Int.random(in: 0..<n, using: &dice) }
        let macCount = 1 + seed % 3, phoneCount = seed % 8 == 7 ? 2 : 1
        /// Whether Macs edit lists that they haven't synced for a while.
        let stale = macCount == 1 || seed % 2 == 0
        /// Which of the rarer things happen in this history.
        let again = macCount == 1 && seed % 2 == 1, cases = again && seed % 4 == 1, backups = seed % 5 < 2
        /// Everyone syncs between one device's edits and the other's.
        let turns = macCount == 1 && phoneCount == 1 && seed % 4 > 1
        let losesState = macCount == 1 && seed % 7 == 3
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
        func settings() -> AppConfig { AppConfig(yaml: "spaces: [" + config.map { "{name: \($0)}" }.joined(separator: ", ") + "]\nmobile: {space: {position: last, \(sixTiles)}}") }
        var phones = (0..<phoneCount).map { _ in BrowserState() }

        var made = Set<String>(), removed = Set<String>(), lastOne = Set<String>(), copies: [String: Int] = [:], savedOnPhone = Set<String>(), doneOnMac = Set<String>(), said = Set<String>()
        func titles(_ s: SyncedSpace) -> [String] { PhoneEdits.titles(s.tree + s.kept) }
        func all(_ d: DeviceTabs) -> [String] { d.spaces.flatMap(titles) + PhoneEdits.titles(d.favorites) }
        func shown(_ p: BrowserState) -> [String] { (p.spaces.indices.filter { p.spaces[$0].kind == .shared }.flatMap { p.savedTabs(in: $0) } + p.shownFavorites).map { p.tabs[$0]!.title } }
        /// Tabs whose move a restored phone forgot. Who takes one out of its new list may think that it's still in the old one.
        var unremembered = Set<String>()
        /// Whether the only Mac lost its state and the phone hasn't looked since.
        var wentBack = false
        /// Someone took it out of one place where they saw it; the last one they saw, or the second, and it's removed.
        func took(_ t: String, _ left: [String], hidden: [String] = []) {
            copies[t, default: 0] += 1
            if !left.contains(t) || copies[t]! > 1 || unremembered.contains(t) { removed.insert(t) }
            if !left.contains(t), !wentBack, !hidden.contains(t) { lastOne.insert(t) }
        }
        /// Tabs that were only in a space when the settings dropped it, which other devices may still have.
        var adrift = Set<String>(), lostFiles = false
        /// Tabs of a space that was deleted or renamed on a Mac, which makes it again if the phone's file there still has pinned tabs in it, or puts
        /// them in another one that gets the name.
        var returning = Set<String>()
        /// The lists that a Mac lost with its state, until it has what the phones show there or they've all looked; nil for the favorites. When it
        /// edits one, or the space goes, before that, nothing tells the phone what it had there.
        var hollow = Set<String?>(), unaware = Set<Int>()
        /// What was in each of them. The phone may still have it under the name from before.
        var had: [String: [String]] = [:]
        func shown(_ p: BrowserState, in list: String?) -> [String] { (list.map { p.sharedSpace(named: $0).map { p.savedTabs(in: $0) } ?? [] } ?? p.shownFavorites).map { p.tabs[$0]!.title } }
        func excuse(_ list: String?) {
            hollow.remove(list)
            for p in phones { removed.formUnion(shown(p, in: list)) }
        }
        func goesUp(_ name: String) -> [SyncedSpace] { repo.values.filter { $0.mobile != nil }.flatMap(\.spaces).filter { BrowserState.sameName($0.name, name) } }
        func leaves(_ name: String) {
            for s in goesUp(name) where !s.tree.isEmpty { returning.formUnion(titles(s)) }
            guard hollow.contains(name) else { return }
            excuse(name)
            removed.formUnion(Set(had[name] ?? []).subtracting(all(macs[0].file)))
        }
        /// When the Mac gave each name to a space, when each phone first read of it, and what the Mac lost because it took the list of a
        /// phone that hadn't.
        var named: [String: Int] = [:], told: [String: [String: Int]] = [:], overwritten = Set<String>()
        func fresh(_ m: Int) -> String {
            let used = (macs[m].file.spaces.map(\.name) + config).map { cases ? $0 : $0.lowercased() }
            return again ? ["Work", "Yard", "Garden", "Attic", "work", "yard"].filter { !used.contains(cases ? $0 : $0.lowercased()) }.randomElement(using: &dice) ?? "R\(step)" : "R\(step)"
        }
        /// What the Mac lost because it took a list that a phone repeated as it was, or had when it lost its state: the phone gives that back when
        /// it sees it.
        var waits = Set<String>()
        /// What a restored phone can't know of any more. Its next edit takes such a tab from the Mac until it has read the Mac's file.
        var forgotten = Set<String>()
        /// When each phone last read the files, and whether one went missing that a phone hadn't read.
        var read = phones.map { _ in 0 }, unread = false
        func lose(_ id: String) {
            if macCount > 1, let d = repo[id], d.mobile == nil, read.contains(where: { $0 < d.updated }) { unread = true }
            (repo[id], lostFiles) = (nil, true)
        }
        func free(_ t: String) -> Bool { removed.contains(t) || overwritten.contains(t) || macCount + phoneCount > 2 && adrift.contains(t) || macCount > 1 && (stale || lostFiles) && doneOnMac.contains(t) }
        /// A Mac may lack it because of what another one did.
        func byMacs(_ t: String) -> Bool { removed.contains(t) || overwritten.contains(t) || macCount + phoneCount > 2 && adrift.contains(t) || macCount > 1 && doneOnMac.contains(t) }
        func check(_ what: String) {
            once()
            let there = Set(macs.flatMap { all($0.file) } + phones.flatMap(shown))
            made.formUnion(there)
            for t in made.subtracting(there) where !free(t) && said.insert(t).inserted {
                if !unread { Issue.record("seed \(seed), step \(step), \(what): \(t) is gone") } else if ProcessInfo.processInfo.environment["COUNT"] != nil { print("UNREAD \(macCount) Mac(s): \(t) is gone, seed \(seed)") }
            }
        }
        /// Tabs that someone put in a space that had them.
        var twice = Set<String>()
        func once() {
            func look(_ list: [String], _ at: String) {
                for t in Set(list).subtracting(twice) where list.count(where: { $0 == t }) > 1 && said.insert(at + t).inserted { Issue.record("seed \(seed), step \(step): \(t) is twice in \(at)") }
            }
            for m in macs { for s in m.file.spaces { look(titles(s), "\(s.name) on \(m.file.id)") } }
            for p in phones {
                for i in p.spaces.indices where p.spaces[i].kind == .shared { look(p.savedTabs(in: i).map { p.tabs[$0]!.title }, "\(p.spaces[i].name) on a phone") }
                look(p.spaces.filter { $0.kind != .private }.map { $0.name.lowercased() }, "the row")
                look(p.order.map { $0.lowercased() }, "the saved order")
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
            // A Mac doesn't delete its last space.
            for c in changes[m] {
                if let from = c.from {
                    for d in macs.map(\.file) + phones.map({ $0.deviceTabs(name: "", id: "") }) {
                        let inIt = d.spaces.filter { $0.name == from }.flatMap { titles($0) + $0.pinned.map(\.title) }
                        adrift.formUnion(Set(inIt).subtracting(d.spaces.filter { $0.name != from }.flatMap { titles($0) } + PhoneEdits.titles(d.favorites)))
                    }
                }
                if let from = c.from, let i = config.firstIndex(of: from) { if let to = c.to { config[i] = to } else if config.count > 1 { config.remove(at: i) } } else if c.from == nil, let to = c.to { config.append(to) }
            }
            changes[m] = []
            // Where it came from and where it went are both deleted.
            for x in phones.flatMap(\.moved) where ![x.from, x.to].contains(where: { $0 == nil || config.contains($0!) }) { removed.formUnion(made.filter { x.url == "https://\($0.lowercased()).example.com/" }) }
            for name in config where !macs[m].file.spaces.contains(where: { $0.name == name }) { macs[m].file.spaces.append(SyncedSpace(name: name)) }
            var taken = Set<String>()
            for s in macs[m].file.spaces where !macs[m].edited.contains(s.name) {
                for d in repo.values where d.mobile != nil && named[s.name].map({ at in (told[d.id]?[s.name]).map { $0 < at || $0 > d.updated } ?? true }) ?? false {
                    if let x = d.spaces.first(where: { $0.name.lowercased() == s.name.lowercased() }), x.modified > s.modified { if x.theirs == nil { taken.formUnion(titles(s)) } else { waits.formUnion(titles(s)) } }
                }
            }
            let before = Set(all(macs[m].file))
            for list in hollow.intersection(macs[m].edited) { excuse(list) }
            macs[m].sync(&repo, clock)
            hollow = hollow.filter { list in
                let has = list == nil ? PhoneEdits.titles(macs[m].file.favorites) : macs[m].file.spaces.first { $0.name == list }.map(titles) ?? []
                return unaware.contains { !Set(shown(phones[$0], in: list)).isSubset(of: has) }
            }
            overwritten.formUnion(taken.subtracting(all(macs[m].file)))
            // Another Mac still has it in a space that the settings dropped.
            let kept = Set(macs.flatMap { $0.file.spaces.filter { !config.contains($0.name) }.flatMap(titles) })
            for t in before.subtracting(all(macs[m].file)).subtracting(kept) where !unread && !byMacs(t) && !forgotten.contains(t) && !((savedOnPhone.contains(t) || copies[t] != nil || waits.contains(t)) && phones.contains { shown($0).contains(t) }) {
                Issue.record("seed \(seed), step \(step): \(t) left \(macs[m].file.id)")
            }
        }
        /// The app starts again.
        func relaunch(_ n: Int) {
            phones[n] = try! JSONDecoder().decode(BrowserState.self, from: JSONEncoder().encode(phones[n]))
            phones[n].reconcile(with: settings())
            phones[n].trackChanges()
        }
        /// One time in ten nothing goes up, and one in ten it does but the phone never hears so.
        func syncPhone(_ n: Int, _ luck: Int = 9) {
            let id = "phone\(n)", others = repo.values.filter { $0.id != id }.sorted { $0.id < $1.id }, own = repo[id]
            read[n] = clock
            for d in others where d.mobile == nil { for s in d.spaces { if let at = named[s.name], at < d.updated, told[id]?[s.name] ?? 0 < at { told[id, default: [:]][s.name] = clock } } }
            if roll(3) == 0 { relaunch(n) }
            phones[n].reconcile(with: settings())
            phones[n].applyRemote(others, own: own, from: "me/valerie-sync")
            if others.contains(where: { $0.mobile == nil }) {
                wentBack = false
                unaware.remove(n)
                if unaware.isEmpty { hollow = [] }
            }
            var file = phones[n].deviceTabs(name: id, id: id, now: clock)
            file.updated = clock
            phones[n].sending(file)
            if roll(5) == 0 { syncMac(roll(macCount)) }
            if luck > 0 { repo[id] = file }
            if luck > 1 { phones[n].uploaded(file) }
        }
        /// The phone is back as it was. What only it knew of is gone with it, and so is the memory of a move, and then one of the two that
        /// was removed may have been the last.
        func restore(_ n: Int) {
            let there = Set(repo.values.flatMap(all) + macs.flatMap { all($0.file) })
            removed.formUnion(Set(shown(phones[n])).subtracting(there))
            // One of two was removed, and the other never went up: it's in a space that the settings dropped.
            removed.formUnion(shown(phones[n]).filter { copies[$0] != nil && !(repo["phone\(n)"].map(all) ?? []).contains($0) })
            // Its own file went missing as well: nothing that the phone can read tells it of these.
            forgotten.formUnion(Set(shown(phones[n])).subtracting((repo["phone\(n)"].map(all) ?? []) + shown(backup[n])))
            if macCount > 1 { doneOnMac.formUnion(forgotten) }
            unremembered.formUnion(made.filter { t in phones[n].moved.contains { $0.url == "https://\(t.lowercased()).example.com/" } })
            removed.formUnion(unremembered.filter { copies[$0] != nil })
            phones[n] = backup[n]
            syncPhone(n)
        }
        /// Its spaces come from the settings, with nothing in them. Its next sync sends that before it reads.
        func loseState(_ m: Int) {
            removed.formUnion(Set(all(macs[m].file)).subtracting(phones.flatMap(shown)))
            if !wentBack { had = [:] }
            for x in macs[m].file.spaces { had[x.name, default: []] += titles(x) }
            waits.formUnion(had.values.joined())
            macs[m] = Mac(PhoneEdits.mac([], modified: 0, favorites: [], favoritesModified: 0, macs[m].file.spaces.dropFirst().map { SyncedSpace(name: $0.name) }))
            macs[m].file.id = "m\(m)"
            (wentBack, unaware) = (true, Set(phones.indices))
            hollow = Set(macs[m].file.spaces.map(\.name) + [nil])
            for s in phones.flatMap(\.spaces) where s.kind == .shared && !hollow.contains(s.name) { excuse(s.name) }
            syncMac(m)
        }
        func editMac(_ m: Int) {
            func take(_ t: String, _ i: Int) {
                let s = macs[m].file.spaces[i]
                (macs[m].file.spaces[i].tree, macs[m].file.spaces[i].kept) = (PhoneEdits.dropping(t, s.tree), PhoneEdits.dropping(t, s.kept))
                macs[m].edited.insert(s.name)
            }
            let count = macs[m].file.spaces.count, i = roll(count), name = macs[m].file.spaces[i].name
            switch roll(16) {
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
                if titles(macs[m].file.spaces[to]).contains(t) { twice.insert(t) }
                macs[m].file.spaces[to].kept.append(node(t))
                macs[m].edited.insert(macs[m].file.spaces[to].name)
            case 7, 8:
                guard name != "Personal" else { break }
                let there = titles(macs[m].file.spaces[i])
                leaves(name)
                macs[m].file.spaces.remove(at: i)
                macs[m].edited.remove(name)
                changes[m].append((name, nil))
                for t in there { took(t, all(macs[m].file)) }
            case 9:
                guard name != "Personal" else { break }
                let new = fresh(m)
                leaves(name)
                macs[m].file.spaces[i].name = new
                named[new] = clock
                returning.formUnion(goesUp(new).flatMap(titles))
                if macs[m].edited.remove(name) != nil { macs[m].edited.insert(new) }
                changes[m].append((name, new))
            case 10:
                macs[m].file.favorites.append(node("V\(step)"))
                doneOnMac.insert("V\(step)")
                macs[m].edited.insert(nil)
            case 11, 12:
                guard let t = PhoneEdits.titles(macs[m].file.favorites).randomElement(using: &dice) else { break }
                macs[m].file.favorites = PhoneEdits.dropping(t, macs[m].file.favorites)
                macs[m].edited.insert(nil)
                if roll(2) == 0 { took(t, all(macs[m].file)) } else {
                    doneOnMac.insert(t)
                    if titles(macs[m].file.spaces[i]).contains(t) { twice.insert(t) }
                    macs[m].file.spaces[i].kept.append(node(t))
                    macs[m].edited.insert(name)
                }
            case 13 where cases && config.contains(name) && changes[m].isEmpty:
                // By hand in the settings file: the Mac then has both.
                let new = name == name.lowercased() ? name.capitalized : name.lowercased()
                guard !macs[m].file.spaces.contains(where: { $0.name == new }) else { break }
                macs[m].file.spaces.insert(SyncedSpace(name: new), at: i + roll(2))
                named[new] = clock
                returning.formUnion(goesUp(new).flatMap(titles))
                config[config.firstIndex(of: name)!] = new
            default:
                guard count < 5 else { break }
                let new = again ? fresh(m) : "S\(step)"
                macs[m].file.spaces.append(SyncedSpace(name: new))
                named[new] = clock
                returning.formUnion(goesUp(new).flatMap(titles))
                changes[m].append((nil, new))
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
                // The phone doesn't make a space that has kept tabs only.
                took(t, shown(phones[n]), hidden: macs.flatMap { $0.file.spaces.filter { phones[n].sharedSpace(named: $0.name) == nil }.flatMap(titles) })
            case 3: if let x = saved.randomElement(using: &dice) { phones[n].close(x) }
            default:
                guard let x = saved.randomElement(using: &dice) else { break }
                let t = phones[n].tabs[x]!.title
                phones[n].move(x, to: place, in: to)
                // It shows in two places, and its other copy is in this space too, or waits there until every Mac has that one's move.
                let there = phones[n].spaces[to]
                if place != .favorites, shown(phones[n]).count(where: { $0 == t }) > 1, BrowserState.ids(in: there.pinned + there.kept).count(where: { phones[n].tabs[$0]!.title == t }) > 1 { twice.insert(t) }
            }
            if roll(4) == 0 {
                let row = phones[n].spaces.indices
                phones[n].moveSpace(from: roll(row.count), to: roll(row.count))
            }
            phones[n].trackChanges()
        }

        for m in macs.indices { syncMac(m) }
        for n in phones.indices { syncPhone(n) }
        var backup = phones
        for _ in 0..<60 {
            (clock, step) = (clock + 2 + roll(500), step + 1)
            let m = roll(macCount), n = roll(phoneCount), awake = clock >= sleeps[m]
            if turns {
                if losesState, roll(8) == 0 { loseState(0) }
                let onMac = roll(2) == 0
                for _ in 0...roll(3) {
                    step += 1
                    if onMac { editMac(0) } else { editPhone(0) }
                }
                for _ in 0..<6 {
                    clock += 2
                    syncMac(0)
                    syncPhone(0)
                }
                trace("")
                check("")
                lastOne.subtract(returning.intersection(all(macs[0].file) + shown(phones[0])))
                returning = []
                for t in lastOne.intersection(all(macs[0].file) + shown(phones[0])).sorted() where said.insert(t).inserted { Issue.record("seed \(seed), step \(step): \(t) was removed and is back") }
                continue
            }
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
            case 17 where backups && roll(2) == 0: backup[n] = phones[n]
            case 18 where backups && roll(2) == 0: restore(n)
            case 19 where losesState && roll(2) == 0: loseState(m)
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
