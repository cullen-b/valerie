import Foundation
import Testing
@testable import ValerieCore

struct SpaceEditTests {
    private func settings(_ names: String...) -> AppConfig { AppConfig(yaml: "spaces: [" + names.map { "{name: \($0)}" }.joined(separator: ", ") + "]") }
    private func names(_ c: AppConfig) -> [String] { c.spaces.map(\.name) }

    /// A computer's new name for a locked space mustn't open it.
    @Test func aLockOutlivesANewName() throws {
        var s = BrowserState()
        s.reconcile(with: settings("Home", "Work"))
        s.spaces[s.sharedSpace(named: "Work")!].locked = true
        _ = s.open("https://work.example", in: s.sharedSpace(named: "Work")!)
        s.reconcile(with: settings("Home", "Work"))
        #expect(s.spaces.filter { $0.locked == true }.map(\.name) == ["Work"])
        // Nor may closing Valerie.
        s = try JSONDecoder().decode(BrowserState.self, from: JSONEncoder().encode(s))
        #expect(s.spaces.filter { $0.locked == true }.map(\.name) == ["Work"])
        s.reconcile(with: settings("Home", "Job"))
        #expect(Set(s.spaces.filter { $0.locked == true }.map(\.name)) == ["Work", "Job"])
        s.reconcile(with: settings("Home", "Job", "Trips"))
        #expect(s.spaces.first { $0.name == "Trips" }?.locked == nil)
    }

    @Test func whatNobodySawYetBecomesOneEdit() {
        let c = settings("Home", "Work")
        var e = SpaceEdits()
        e.add("Trip", profile: "Home", now: 5)
        e.rename("Trip", to: "Trips", in: c.with(e), now: 5)
        #expect(e.outgoing == [SpaceEdit(kind: .add, name: "Trips", profile: "Home", at: 5)] && names(c.with(e)) == ["Home", "Work", "Trips"])
        e.remove("Trips", now: 5)
        #expect(e.outgoing.isEmpty)
        e.rename("Work", to: "Job", in: c, now: 6)
        e.rename("Job", to: "Office", in: c.with(e), now: 7)
        #expect(e.outgoing.map(\.to) == ["Office"] && names(c.with(e)) == ["Home", "Office"])
        e.rename("Office", to: "Work", in: c.with(e), now: 8)
        #expect(e.outgoing.isEmpty)
        e.rename("Work", to: "Job", in: c, now: 9)
        e.remove("Job", now: 9)
        #expect(e.outgoing.map(\.kind) == [.remove] && names(c.with(e)) == ["Home"])
        // Once it was sent, a computer may have it: then the next edit is one of its own, with a later number.
        e = SpaceEdits()
        e.rename("Work", to: "Job", in: c, now: 9)
        e.sending(e.outgoing)
        e.rename("Job", to: "Office", in: c.with(e), now: 9)
        #expect(e.outgoing.map(\.at) == [9, 10] && names(c.with(e)) == ["Home", "Office"])
    }

    /// A space without a profile has one by its name, and another name would sign you out everywhere.
    @Test func aRenamedSpaceKeepsItsSignIns() {
        let c = settings("Home", "Work")
        func profile(_ c: AppConfig, _ name: String) -> String { c.profile(of: Space(name: name)) }
        var e = SpaceEdits()
        e.rename("Work", to: "Job", in: c, now: 1)
        e.rename("Job", to: "Office", in: c.with(e), now: 2)
        #expect(profile(c.with(e), "Office") == "Work")
        // Also when the settings say so themselves.
        e.sending(e.outgoing)
        e.hear([taker(9)], me: "p", now: 3)
        #expect(e.pending.isEmpty && profile(settings("Home", "Office").with(e), "Office") == "Work")
        e.remove("Office", now: 4)
        e.add("Office", profile: "Home", now: 5)
        #expect(profile(c.with(e), "Office") == "Home")
    }

    private func taker(_ at: Int, _ spaces: String...) -> DeviceTabs {
        var d = DeviceTabs(device: "Mac", id: "m", updated: 1, spaces: spaces.map { SyncedSpace(name: $0) })
        d.took_space_edits = ["p": at]
        return d
    }

    @Test func aComputerSaysWhatItTook() {
        let c = settings("Home", "Work")
        var e = SpaceEdits()
        e.remove("Work", now: 10)
        e.sending(e.outgoing)
        e.add("Trips", profile: nil, now: 11)
        e.hear([taker(10)], me: "p", now: 12)
        #expect(e.pending.map(\.name) == ["Trips"])
        // One that slept through it still shows the space, and it stays away.
        let old = DeviceTabs(device: "Old", id: "o", updated: 1, spaces: [SyncedSpace(name: "Home"), SyncedSpace(name: "Work")])
        #expect(e.follow([old], me: "p", base: settings("Home"))[0].spaces.map(\.name) == ["Home"])
        // Somebody made a new one with the name: the list from before isn't about that one.
        #expect(e.follow([old], me: "p", base: c)[0].spaces.count == 1 && e.follow([taker(10, "Work")], me: "p", base: settings("Home"))[0].spaces.count == 1)
        // The clock was set back: the next edit still counts as new.
        e.remove("Home", now: 1)
        #expect(e.outgoing.last!.at > 11)
        e.hear([], me: "p", now: 12 + SpaceEdits.patience)
        #expect(e.outgoing.map(\.name) == ["Trips", "Home"])
    }

    /// The first sync with a computer never renames or removes anything there.
    @Test func whatYouDidBeforeSyncStaysHere() {
        let base = AppConfig.standard, next = settings("Personal", "Work", "Club")
        var e = SpaceEdits()
        e.remove("Work", now: 1)
        e.rename("Personal", to: "Me", in: base, now: 2)
        e.add("Club", profile: "School", now: 3)
        e.add("Trips", profile: "School", now: 4)
        e.meet("me/valerie-sync", was: base.with(e), base: base, next: next, now: 5)
        #expect(e.outgoing.map(\.kind) == [.add, .add] && names(next.with(e)) == ["Personal", "Work", "Club", "Me", "Trips"])
        #expect(next.with(e).profile(of: Space(name: "Me")) == "Personal")
        // The same place again changes nothing.
        let same = e
        e.meet("me/valerie-sync", was: next.with(e), base: next, next: next, now: 6)
        #expect(e == same)
        // Somebody who synced already when this came.
        e = SpaceEdits()
        e.rename("Work", to: "Job", in: next, now: 1)
        e.syncs(with: "me/valerie-sync")
        e.meet("me/valerie-sync", was: next.with(e), base: next, next: next, now: 2)
        #expect(e.outgoing.map(\.kind) == [.rename])
    }

    /// A name that's free again goes to a new space while computers still know the old one by it.
    @Test func aNameIsUsedAgain() {
        let c = settings("Home", "Work")
        var e = SpaceEdits(), d = DeviceTabs(device: "p", id: "p", updated: 1, spaces: [SyncedSpace(name: "Job", modified: 5), SyncedSpace(name: "Work", modified: 9)])
        e.rename("Work", to: "Job", in: c, now: 6)
        e.add("Work", profile: "Home", now: 8)
        #expect(names(c.with(e)) == ["Home", "Job", "Work"])
        #expect(e.asComputersKnow(d).spaces == [SyncedSpace(name: "Work", modified: 5)])
        d.took_space_edits = nil
        e.hear([taker(8)], me: "p", now: 9)
        #expect(e.asComputersKnow(d).spaces == d.spaces)
        // A Valerie from before this has the list from then next to the new name.
        let old = DeviceTabs(device: "o", id: "o", updated: 1, spaces: [SyncedSpace(name: "Work", modified: 5), SyncedSpace(name: "Job", modified: 5)])
        #expect(e.follow([old], me: "p", base: settings("Home", "Job", "Work"))[0].spaces.map(\.name) == ["Job"])
    }

    @Test func theSettingsNeverRunOutOfSpaces() {
        var e = SpaceEdits()
        e.remove("Home", now: 1)
        #expect(names(settings("Home").with(e)) == ["Home"])
        var s = BrowserState()
        s.reconcile(with: settings("Home"))
        #expect(!s.canRemoveSpace(s.sharedSpace(named: "Home")!) && !s.canRemoveSpace(s.spaces.firstIndex { $0.kind == .mobile }!))
    }

    @Test func removingPutsItsTabsWithTheClosedOnes() {
        var s = BrowserState()
        s.reconcile(with: settings("Home", "Work", "Yard"))
        let work = s.sharedSpace(named: "Work")!
        let a = s.open("https://a.example.com/", in: work), b = s.open("https://b.example.com/", in: work)
        s.move(a, to: .pinned, in: work)
        s.tabs[a]?.url = "https://elsewhere.example.com/"
        s.moveSpace(from: work, to: work + 1)
        s.removeSpace(s.sharedSpace(named: "Work")!)
        #expect(s.sharedSpace(named: "Work") == nil && s.tabs[a] == nil && s.tabs[b] == nil && !s.order.contains("Work"))
        #expect(s.spaces[s.activeSpace].name == "Yard" && Set(s.closed.map(\.tab.url)) == ["https://a.example.com/", "https://b.example.com/"])
    }

    @Test func names() {
        #expect(BrowserState.cleanName("  A\nB  ") == "A B" && BrowserState.cleanName(String(repeating: "x", count: 99)).count == 40)
        #expect(BrowserState.cleanName("A\u{7}B\tC") == "ABC" && BrowserState.cleanName(String(repeating: "👨‍👩‍👧‍👦", count: 20)).unicodeScalars.count == 56)
        var s = BrowserState()
        s.reconcile(with: settings("Home", "Work"))
        let i = s.sharedSpace(named: "Work")!
        #expect(s.hasSpace("home", besides: i) && !s.hasSpace("work", besides: i) && s.hasSpace("Mobile"))
        s.renameSpace(i, to: "HOME")
        #expect(s.sharedSpace(named: "Work") == i)
        s.renameSpace(i, to: "work")
        #expect(s.spaces[i].name == "work")
    }

    @Test func iconsGoTheWayOfColors() {
        var c = SpaceColors()
        let s = AppConfig(yaml: "spaces: [{name: Home, icon: '✦'}, {name: Bare}]"), icon = ["spaces", "Home", "icon"]
        c.pick(.named("🏡"), for: icon, in: s, now: 1)
        c.pick(.named("Phone"), for: SpaceColors.mobileName, in: s, now: 1)
        #expect(c.outgoing(s).map(\.from) == [[.named("✦")], [.named("Mobile")]])
        #expect(c.outgoing(AppConfig(yaml: "spaces: [{name: Home}]\nmobile: {space_editing: false}")).isEmpty)
        c.rename("Home", to: "House")
        #expect(c[["spaces", "House", "icon"]] == .named("🏡") && c.outgoing(s).count == 1)
        c.settle(with: AppConfig(yaml: "spaces: [{name: House, icon: '🏡'}]"))
        #expect(c[["spaces", "House", "icon"]] == nil && c[SpaceColors.mobileName] != nil)
    }

    // MARK: random histories

    /// A Mac with what src/space_edits.rs and `take_phone_spaces` do.
    struct Mac {
        var mac: PhoneEdits.Mac
        var took: [String: Int] = [:]
        /// What it did to the settings and hasn't sent.
        var changes: [SpaceEdit] = []
        /// It just started to sync.
        var fresh = false, locked = false
        /// It changed the lines with the spaces itself, and they win from what the others did to them.
        var line: [String]?
        /// The same for what it does to them for a phone.
        var wins = false

        static func change(_ config: inout [String], _ e: SpaceEdit) {
            let i = config.firstIndex(of: e.name)
            switch e.kind {
            case .add: if i == nil { config.append(e.name) }
            case .rename: if let i { if config.contains(e.to!) { config.remove(at: i) } else { config[i] = e.to! } }
            case .remove: if let i, config.count > 1 { config.remove(at: i) }
            }
        }

        func with(_ s: SyncedSpace) -> DeviceTabs {
            var d = DeviceTabs(device: "", id: "", updated: 0, spaces: [s])
            d.took_space_edits = took
            return d
        }

        func at(_ name: String?) -> Int? { mac.file.spaces.firstIndex { $0.name == name } }

        mutating func sync(_ repo: inout [String: DeviceTabs], _ config: inout [String], _ clock: Int) {
            let before = config
            if let line { config = line }
            line = nil
            if !wins { for e in changes { Self.change(&config, e) } }
            changes = []
            mac.file.took_space_edits = took
            mac.stamp(clock)
            mac.file.updated = clock
            // Without the passphrase it sends nothing, and before it has read what the others did, neither.
            if !locked, !fresh { repo[mac.file.id] = mac.file }
            var others = repo.values.filter { $0.id != mac.file.id }.sorted { $0.id < $1.id }
            var mine = config
            func reconcile(_ m: inout PhoneEdits.Mac) { for n in mine where !m.file.spaces.contains(where: { $0.name == n }) { m.file.spaces.append(SyncedSpace(name: n)) } }
            reconcile(&mac)
            let edits = others.flatMap { d in (d.space_edits ?? []).map { (d.id, $0) } }
            let known = edits.map { p, e in e.done == true || others.contains { $0.mobile == nil && $0.took_space_edits?[p] ?? 0 >= e.at } }
            // Without the passphrase it can't read anything yet, and is as new as before afterwards.
            if locked { return }
            if fresh { for (x, k) in zip(edits, known) where k { took[x.0] = max(took[x.0] ?? 0, x.1.at) } }
            fresh = false
            for ((phone, e), known) in zip(edits, known) {
                let since = edits.map(\.1).first { $0.at > e.at && ($0.kind == .add ? $0.name == e.name : $0.to == e.name) }?.at ?? e.at
                if e.at > took[phone] ?? 0 {
                    take(phone, e, known, since, &mine, before, others)
                    reconcile(&mac)
                    took[phone] = e.at
                }
                let there = (Self.shared(others, phone, e) + mac.file.spaces.filter { $0.name == e.to }).reduce(into: Set<String>()) { $0.formUnion($1.pages) }
                for i in others.indices {
                    let own = others[i].id == phone
                    guard own ? e.done != true && e.kind == .rename : others[i].took_space_edits?[phone] ?? 0 < e.at, let old = others[i].space(e.name) else { continue }
                    let another = mine.contains(e.name) && old.modified > since
                    if e.kind == .remove, !another { others[i].drop(e.name) }
                    guard e.kind == .rename, let to = e.to else { continue }
                    if let new = others[i].space(to) { if new.modified == 0 || !another && new.isOther(than: old, there) { others[i].drop(to) } else if !another { others[i].drop(e.name) } }
                    others[i].rename(e.name, to: to)
                }
            }
            if wins, !changes.isEmpty { line = mine }
            mac.apply(others)
        }

        /// What a device that has heard of a rename calls the space by now.
        static func called(_ d: DeviceTabs, _ others: [DeviceTabs], _ phone: String, _ e: SpaceEdit) -> String? {
            func heard(_ l: SpaceEdit) -> Bool { d.id == phone ? l.done == true || l.kind != .rename : d.took_space_edits?[phone] ?? 0 >= l.at }
            return SpaceEdit.name(after: e, then: (others.first { $0.id == phone }?.space_edits ?? []).filter(heard), heard: heard(e))
        }

        static func shared(_ others: [DeviceTabs], _ phone: String, _ e: SpaceEdit) -> [SyncedSpace] {
            others.compactMap { d in called(d, others, phone, e).flatMap(d.space) }
        }

        private mutating func take(_ phone: String, _ e: SpaceEdit, _ known: Bool, _ since: Int, _ mine: inout [String], _ before: [String], _ others: [DeviceTabs]) {
            let now = mine.contains(e.name), undone = before.contains(e.name) != now
            func another(_ changed: Int) -> Bool { known && now && !undone && changed > since }
            let last = e.kind == .remove && now && (!known || undone) && mine.count < 2
            if e.kind == .rename, !now, known, before.contains(e.to!), !mine.contains(e.to!) {
                mine.append(e.to!)
                changes.append(SpaceEdit(kind: .add, name: e.to!, at: e.at))
            } else if e.kind == .add ? !now && (!known || undone) : now && (!known || undone) && !last {
                Self.change(&mine, e)
                changes.append(e)
            }
            guard let i = at(e.name), e.kind != .add else { return }
            let old = mac.file.spaces[i].modified
            if e.kind == .remove {
                if !last, !another(old), mac.file.spaces.count > 1 { drop(e.name) }
                return
            }
            if let k = at(e.to) {
                let there = mac.file.spaces[k], shared = Self.shared(others, phone, e), work = mac.file.spaces[i]
                let own = known && there.isOther(than: work, shared.reduce(into: []) { $0.formUnion($1.pages) })
                if there.modified == 0, there.tree.isEmpty, there.kept.isEmpty {
                    drop(e.to!)
                } else if known, another(old) {
                    return
                } else if known, !own, old <= max(there.modified, shared.map(\.modified).max() ?? 0) {
                    return drop(e.name)
                } else {
                    mac.apply(others.map { d in
                        var d = d
                        let name = Self.called(d, others, phone, e)
                        d.spaces.removeAll { s in name.map { s.name != $0 } ?? (s.name != e.name && (own || s.name != e.to)) }
                        if name != nil { for s in d.spaces.indices { d.spaces[s].name = own ? e.name : e.to! } }
                        d.favorites_modified = 0
                        return d
                    })
                    let from = mac.file.spaces[at(e.name)!], to = at(e.to)!, has = Set(PhoneEdits.titles(mac.file.spaces[to].tree + mac.file.spaces[to].kept))
                    mac.file.spaces[to].tree += from.tree.filter { has.isDisjoint(with: PhoneEdits.titles([$0])) }
                    mac.file.spaces[to].kept += from.kept.filter { has.isDisjoint(with: PhoneEdits.titles([$0])) }
                    mac.file.spaces[to].modified = max(mac.file.updated, from.modified + 1, mac.file.spaces[to].modified + 1)
                    return drop(e.name)
                }
            }
            mac.file.spaces[at(e.name)!].name = e.to!
        }

        private mutating func drop(_ name: String) { mac.file.spaces.removeAll { $0.name == name } }
    }

    static func number(_ name: String) -> Int? { ProcessInfo.processInfo.environment[name].flatMap { Int($0) } }

    /// Two Macs and a phone that know the same spaces.
    final class World {
        var repo: [String: DeviceTabs] = [:], config = ["Personal", "Work"], clock = 1_000_000
        var macs: [Mac] = [], phone = BrowserState(), edits = SpaceEdits(), base = AppConfig(yaml: "spaces: [{name: Personal}]")

        static func node(_ t: String) -> SyncNode { .tab(title: t, url: "https://\(t.lowercased()).example.com/", customTitle: nil) }
        static func mac(_ id: String, _ spaces: [(String, [String], Int)]) -> Mac {
            Mac(mac: PhoneEdits.Mac(DeviceTabs(device: id, id: id, updated: 1, spaces: spaces.map { SyncedSpace(name: $0.0, tree: $0.1.map(node), modified: $0.2) })))
        }

        init() {
            macs = ["m0", "m1"].map { Self.mac($0, [("Personal", ["Mail"], 999_000), ("Work", ["Wiki", "Docs"], 999_100)]) }
            both()
        }

        func log(_ s: String) { if number("SEED") != nil { print("TRACE \(clock) \(s)") } }
        static func text(_ l: [SyncedSpace]) -> String { l.map { "\($0.name)@\($0.modified):\(PhoneEdits.titles($0.tree + $0.kept))" }.joined(separator: " ") }

        func mac(_ n: Int) {
            for _ in 0..<2 {
                clock += 1
                macs[n].sync(&repo, &config, clock)
                log("mac\(n): \(config) \(Self.text(macs[n].mac.file.spaces)) took \(macs[n].took)")
            }
        }

        /// One from before phones could change spaces.
        func oldMac(_ n: Int) {
            clock += 1
            macs[n].mac.stamp(clock)
            macs[n].mac.file.updated = clock
            repo[macs[n].mac.file.id] = macs[n].mac.file
            for c in config where macs[n].at(c) == nil { macs[n].mac.file.spaces.append(SyncedSpace(name: c)) }
            macs[n].mac.apply(repo.values.filter { $0.id != macs[n].mac.file.id }.sorted { $0.id < $1.id })
        }

        func sync() {
            clock += 1
            let next = AppConfig(yaml: "spaces: [" + config.map { "{name: \($0)}" }.joined(separator: ", ") + "]"), others = repo.values.filter { $0.id != "p" }.sorted { $0.id < $1.id }
            edits.meet("r", was: base.with(edits), base: base, next: next, now: clock)
            edits.hear(others, me: "p", now: clock)
            base = next
            phone.reconcile(with: base.with(edits))
            phone.applyRemote(edits.follow(others, me: "p", base: base), own: repo["p"].map { edits.follow(own: $0, in: phone) }, from: "r")
            var me = phone.deviceTabs(name: "p", id: "p", now: clock)
            me.updated = clock
            edits.sending(edits.outgoing)
            phone.sending(me)
            repo["p"] = edits.asComputersKnow(me)
            phone.uploaded(me)
            log("phone: \(all[0]) sent \(Self.text(repo["p"]!.spaces))")
        }

        func both() { for _ in 0..<4 { for n in macs.indices { mac(n) }; sync() } }

        private func settled() { phone.reconcile(with: base.with(edits)); phone.trackChanges() }
        func add(_ name: String) { edits.add(name, profile: "Personal", now: clock); settled() }
        func rename(_ a: String, _ b: String) { edits.rename(a, to: b, in: base.with(edits), now: clock); phone.renameSpace(phone.sharedSpace(named: a)!, to: b); settled() }
        func remove(_ a: String) { edits.remove(a, now: clock); phone.removeSpace(phone.sharedSpace(named: a)!); settled() }
        func save(_ t: String, _ space: String) {
            let i = phone.sharedSpace(named: space)!, id = phone.open("https://\(t.lowercased()).example.com/", title: t, in: i)
            phone.move(id, to: .pinned, in: i)
            phone.trackChanges()
        }

        /// What each of them has, spaces that nobody has in the settings only when there's something in them.
        var all: [[String: Set<String>]] {
            [Dictionary(uniqueKeysWithValues: phone.spaces.indices.filter { phone.spaces[$0].kind == .shared }.map { i in (phone.spaces[i].name, Set(phone.savedTabs(in: i).map { phone.tabs[$0]!.title })) })]
                + macs.map { m in Dictionary(uniqueKeysWithValues: m.mac.file.spaces.map { ($0.name, Set(PhoneEdits.titles($0.tree + $0.kept))) }).filter { !$0.value.isEmpty || config.contains($0.key) } }
        }
        func has(_ want: [String: Set<String>]) -> Bool { Set(config) == Set(want.keys) && all.allSatisfy { $0 == want } }
    }

    @Test(arguments: [false, true], [false, true]) func aReusedNameIsAnotherSpace(removed: Bool, atOnce: Bool) {
        let w = World()
        if removed { w.remove("Work") } else { w.rename("Work", "Job") }
        if !atOnce { for _ in 0..<2 { w.sync(); w.mac(0) }; w.sync() }
        w.add("Work")
        w.save("New", "Work")
        for _ in 0..<2 { w.sync(); w.mac(0) }
        w.sync()
        w.both()
        #expect(w.has(["Personal": ["Mail"], "Work": ["New"]].merging(removed ? [:] : ["Job": ["Wiki", "Docs"]]) { a, _ in a }), "\(w.config) \(w.all)")
    }

    @Test func anOlderValerieDoesntBringItBack() {
        let w = World()
        w.oldMac(1)
        w.rename("Work", "Job")
        for _ in 0..<4 { w.sync(); w.mac(0); w.oldMac(1) }
        w.save("New", "Job")
        for _ in 0..<2 { w.sync(); w.mac(0); w.oldMac(1) }
        w.sync()
        #expect(w.all[0] == w.all[1] && w.all[0] == ["Personal": ["Mail"], "Job": ["Wiki", "Docs", "New"]])
        // Then it's updated.
        w.both()
        #expect(w.has(["Personal": ["Mail"], "Job": ["Wiki", "Docs", "New"]]), "\(w.config) \(w.all)")
    }

    /// A Mac made a space of its own by the name that you gave another one meanwhile: both keep their tabs.
    @Test(arguments: [100, 1_000_050], [false, true]) func twoSpacesWithOneName(modified: Int, late: Bool) {
        let w = World()
        w.macs[0].mac.file.spaces.append(SyncedSpace(name: "Job", tree: [World.node("Own")], modified: modified))
        w.config.append("Job")
        w.rename("Work", "Job")
        w.save("New", "Job")
        if late { w.macs[0].mac.apply([]); w.repo["m0"] = w.macs[0].mac.file }
        w.sync()
        #expect(w.all[0]["Job"] == ["Wiki", "Docs", "New"])
        w.save("More", "Job")
        w.sync()
        w.both()
        #expect(w.has(["Personal": ["Mail"], "Job": ["Wiki", "Docs", "New", "More", "Own"]]), "\(w.config) \(w.all)")
    }

    /// The same on a Mac that slept while another one took the new name.
    @Test(arguments: [100, 1_000_050], [false, true]) func aSleepingMacHasOneWithThatName(modified: Int, seen: Bool) {
        let w = World()
        w.macs[1].mac.file.spaces.append(SyncedSpace(name: "Job", tree: [World.node("Own")], modified: modified))
        if seen { w.clock += 1; w.macs[1].sync(&w.repo, &w.config, w.clock) }
        w.rename("Work", "Job")
        w.save("New", "Job")
        for _ in 0..<3 { w.sync(); w.mac(0) }
        w.sync()
        #expect(w.all[0]["Job"] == ["Wiki", "Docs", "New"] && w.all[1]["Job"] == ["Wiki", "Docs", "New"], "\(w.all)")
        w.both()
        #expect(w.has(["Personal": ["Mail"], "Job": ["Wiki", "Docs", "New", "Own"]]), "\(w.config) \(w.all)")
    }

    /// The names went on to other spaces while it slept.
    @Test(arguments: [100, 1_000_050], [false, true]) func theNamesMovedOnMeanwhile(modified: Int, again: Bool) {
        let w = World()
        w.macs[1].mac.file.spaces.append(SyncedSpace(name: "Job", tree: [World.node("Own")], modified: modified))
        w.rename("Work", "Job")
        for _ in 0..<2 { w.sync(); w.mac(0) }
        if again { w.rename("Job", "Client") } else { w.add("Work"); w.save("Trip", "Work") }
        for _ in 0..<2 { w.sync(); w.mac(0) }
        w.save("New", again ? "Client" : "Job")
        for _ in 0..<2 { w.sync(); w.mac(0) }
        w.sync()
        w.both()
        #expect(w.has(["Personal": ["Mail"]].merging(again ? ["Client": ["Wiki", "Docs", "New", "Own"]] : ["Job": ["Wiki", "Docs", "New", "Own"], "Work": ["Trip"]]) { a, _ in a }), "\(w.config) \(w.all)")
    }

    /// What was still changed in the old space on a Valerie from before this isn't lost once that one is updated.
    @Test func aLateChangeComesAlong() {
        let w = World()
        w.oldMac(1)
        w.rename("Work", "Job")
        for _ in 0..<3 { w.sync(); w.mac(0); w.oldMac(1) }
        w.clock += 10
        w.macs[1].mac.file.spaces[w.macs[1].at("Work")!].tree.append(World.node("Late"))
        w.macs[1].mac.edited = ["Work"]
        w.oldMac(1)
        w.both()
        #expect(w.has(["Personal": ["Mail"], "Job": ["Wiki", "Docs", "Late"]]), "\(w.config) \(w.all)")
    }

    @Test(arguments: [false, true]) func theOldLineOfSpacesComesBack(removed: Bool) {
        let w = World()
        if removed { w.remove("Work") } else { w.rename("Work", "Job") }
        w.add("Trips")
        w.save("Bus", "Trips")
        for _ in 0..<2 { w.sync(); w.mac(0) }
        w.sync()
        w.macs[1].line = ["Personal", "Work"]
        w.both()
        #expect(w.has(["Personal": ["Mail"], "Trips": ["Bus"]].merging(removed ? [:] : ["Job": ["Wiki", "Docs"]]) { a, _ in a }), "\(w.config) \(w.all)")
    }

    /// What was done before a computer joined isn't about the spaces that it brings.
    @Test(arguments: [false, true], [false, true]) func aComputerThatJoinsKeepsItsSpaces(removed: Bool, locked: Bool) {
        let w = World()
        if removed { w.remove("Work") } else { w.rename("Work", "Job") }
        w.sync()
        w.both()
        w.macs.append(World.mac("new", [("Personal", ["Mine"], 5), ("Work", ["OwnWork"], w.clock + 1)]))
        (w.macs[2].fresh, w.macs[2].locked) = (true, locked)
        w.mac(2)
        w.sync()
        w.macs[2].locked = false
        w.both()
        #expect(w.all.allSatisfy { $0["Work"] == ["OwnWork"] && $0["Job"] == (removed ? nil : ["Wiki", "Docs"]) }, "\(w.config) \(w.all)")
    }

    /// Spaces that are made, renamed and removed on a phone while it and one or two Macs save and remove tabs. Some uploads fail, some succeed without
    /// the phone hearing of it, and Macs sleep. In the end all have the same spaces with the same tabs, no removed tab or space is back, and nothing else is gone.
    @Test(arguments: number("SEED").map { [$0] } ?? Array(0..<(number("RUNS") ?? 3_000))) func everybodyEndsUpWithTheSameSpaces(seed: Int) {
        var dice = PhoneEdits.Dice(state: UInt64(seed)), clock = 1_000_000
        func roll(_ n: Int) -> Int { Int.random(in: 0..<n, using: &dice) }
        func node(_ t: String) -> SyncNode { .tab(title: t, url: "https://\(t.lowercased()).example.com/", customTitle: nil) }
        func titles(_ s: SyncedSpace) -> [String] { PhoneEdits.titles(s.tree + s.kept) }
        var macs = (0..<(1 + seed % 2)).map { n in
            var d = DeviceTabs(device: "m\(n)", id: "m\(n)", updated: 1, spaces: [SyncedSpace(name: "Personal", tree: [node("Mail")], modified: 999_000),
                                                                                 SyncedSpace(name: "Work", tree: [node("Wiki")], kept: [node("Docs")], modified: 999_100),
                                                                                 SyncedSpace(name: "Yard", kept: [node("Rose")], modified: 999_200)])
            d.updated = 999_300
            var m = Mac(mac: PhoneEdits.Mac(d))
            m.wins = seed % 4 < 2
            return m
        }
        var repo: [String: DeviceTabs] = [:], config = ["Personal", "Work", "Yard"]
        var phone = BrowserState(), edits = SpaceEdits(), base = AppConfig(yaml: "spaces: [{name: Personal}]"), there: Set<String> = ["Mail", "Wiki", "Docs", "Rose"], gone = Set<String>()
        /// What went with a space. A tab that's taken out by itself can come back with a newer list (PhoneEditTests).
        var swept = Set<String>()
        /// Used names go to other spaces as well. Then a Mac's own change to such a line can't be told by the name, so its lines win.
        let reuse = seed % 4 < 2
        func settings() -> AppConfig { AppConfig(yaml: "spaces: [" + config.map { "{name: \($0)}" }.joined(separator: ", ") + "]") }
        func log(_ s: String) { if Self.number("SEED") != nil { print("TRACE \(clock) \(s)") } }
        func shown(_ i: Int) -> [String] { phone.savedTabs(in: i).map { phone.tabs[$0]!.title } }
        func syncMac(_ n: Int) {
            clock += 1
            macs[n].sync(&repo, &config, clock)
            log("mac\(n) synced: config \(config), has \(macs[n].mac.file.spaces.map { "\($0.name)@\($0.modified):\(titles($0))" }) took \(macs[n].took)")
        }
        func syncPhone(_ luck: Int) {
            clock += 1
            let next = settings(), others = repo.values.filter { $0.id != "p" }.sorted { $0.id < $1.id }
            edits.meet("r", was: base.with(edits), base: base, next: next, now: clock)
            edits.hear(others, me: "p", now: clock)
            base = next
            phone.reconcile(with: base.with(edits))
            phone.applyRemote(edits.follow(others, me: "p", base: base), own: repo["p"].map { edits.follow(own: $0, in: phone) }, from: "r")
            var me = phone.deviceTabs(name: "p", id: "p", now: clock)
            me.updated = clock
            edits.sending(edits.outgoing)
            phone.sending(me)
            let up = edits.asComputersKnow(me)
            if luck > 0 { repo["p"] = up }
            if luck > 1 { phone.uploaded(me) }
            log("phone synced (\(luck)): \(phone.spaces.indices.map { "\(phone.spaces[$0].name):\(shown($0))" }) sent \(up.spaces.map { "\($0.name)@\($0.modified):\(titles($0))" })")
        }
        for n in macs.indices { syncMac(n) }
        syncPhone(9)
        var free = ["A", "B", "C", "D", "E"]
        for step in 0..<(6 + roll(20)) {
            let shared = phone.spaces.indices.filter { phone.spaces[$0].kind == .shared }, i = shared[roll(shared.count)], name = phone.spaces[i].name
            switch roll(12) {
            case 0, 1:
                let t = "P\(step)", id = phone.open("https://\(t.lowercased()).example.com/", title: t, in: i)
                phone.move(id, to: roll(2) == 0 ? .pinned : .kept, in: i)
                there.insert(t)
            case 2:
                guard let id = phone.savedTabs(in: i).randomElement(using: &dice) else { break }
                gone.insert(phone.tabs[id]!.title)
                phone.remove(id)
            case 3:
                guard !free.isEmpty else { break }
                let new = free.removeFirst()
                edits.add(new, profile: "Personal", now: clock)
                phone.reconcile(with: base.with(edits))
            case 4, 5:
                guard !free.isEmpty, name != "Personal" else { break }
                let new = free.removeFirst()
                edits.rename(name, to: new, in: base.with(edits), now: clock)
                phone.renameSpace(i, to: new)
                phone.reconcile(with: base.with(edits))
                if reuse { free.append(name) }
            case 6:
                guard name != "Personal", phone.canRemoveSpace(i) else { break }
                (gone, swept) = (gone.union(shown(i)), swept.union(shown(i)))
                // Also what a Mac put there that the phone hadn't heard of: it goes with the space.
                for m in macs { for s in m.mac.file.spaces where edits.follow([m.with(s)], me: "p", base: base)[0].spaces.first?.name == name { (gone, swept) = (gone.union(titles(s)), swept.union(titles(s))) } }
                edits.remove(name, now: clock)
                phone.removeSpace(i)
                phone.reconcile(with: base.with(edits))
                if reuse { free.append(name) }
            case 7, 8:
                // A Mac that edits a list it hasn't synced sends all of it over what others did there, whoever renames the space.
                let n = roll(macs.count)
                syncMac(n)
                let t = "T\(step)", k = roll(macs[n].mac.file.spaces.count)
                macs[n].mac.file.spaces[k].tree.append(node(t))
                macs[n].mac.edited.insert(macs[n].mac.file.spaces[k].name)
                there.insert(t)
                // Changed after the phone gave its name to another space, a list counts as that one's: better too many tabs than too few.
                let old = macs[n].mac.file.spaces[k], took = macs[n].took["p"] ?? 0
                if edits.outgoing.contains(where: { $0.at > took && $0.kind != .add && $0.name == old.name }), edits.outgoing.contains(where: { $0.at > took && ($0.kind == .add ? $0.name : $0.to) == old.name }) { swept.subtract(titles(old)) }
                syncMac(n)
            case 9: syncPhone(roll(10))
            default: syncMac(roll(macs.count))
            }
            phone.trackChanges()
            log("step \(step): \(phone.spaces.indices.map { "\(phone.spaces[$0].name):\(shown($0))" }) edits \(edits.pending.map { "\($0.kind) \($0.name)>\($0.to ?? "")" })")
        }
        // What was in a space that a Mac hadn't heard was removed.
        let last = Set(phone.spaces.map(\.name))
        for _ in 0..<4 {
            syncPhone(9)
            for n in macs.indices {
                syncMac(n)
                syncMac(n)
            }
        }
        syncPhone(9)
        let mine = Dictionary(uniqueKeysWithValues: phone.spaces.indices.filter { phone.spaces[$0].kind == .shared }.map { (phone.spaces[$0].name, Set(shown($0))) })
        #expect(edits.pending.isEmpty && Set(config) == Set(mine.keys) && Set(mine.keys) == last.subtracting(["Mobile"]), "seed \(seed): settings \(config), phone \(mine.keys)")
        for m in macs {
            let theirs = Dictionary(uniqueKeysWithValues: m.mac.file.spaces.map { ($0.name, Set(titles($0))) })
            // Two Macs that take the same change at the same moment can leave an empty space on one of them.
            #expect(theirs.filter { !$0.value.isEmpty || config.contains($0.key) } == mine, "seed \(seed) \(m.mac.file.id)")
        }
        let all = mine.values.reduce(into: Set<String>()) { $0.formUnion($1) }
        // A tab that a Mac put in a space after it was removed on the phone went with it, to that Mac's archive.
        let lost = there.subtracting(gone).subtracting(all).filter { !$0.hasPrefix("T") }
        #expect(lost.isEmpty && all.isDisjoint(with: swept.filter { macs.count == 1 || !$0.hasPrefix("T") }), "seed \(seed): lost \(lost), back \(all.intersection(swept))")
    }
}
