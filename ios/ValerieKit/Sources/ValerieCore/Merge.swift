import CryptoKit
import Foundation

/// Merging with other devices. The desktop (src/state.rs: `apply_remote`) takes a space's whole tree from the device with
/// the highest `modified`, so the phone must never send a tree that lacks something a newer one has. It remembers the last
/// tree it got for each space (`Elsewhere`), repeats its own edits on newer ones until they show there, and counts `modified`
/// up from there instead of using its clock: an edit made on a computer in the meantime always wins there.
extension BrowserState {
    /// Titles drift as pages load, so only structure, addresses and custom names count as edits.
    static func treeHash(_ nodes: [SyncNode]) -> String {
        func strip(_ n: SyncNode) -> Any {
            switch n {
            case .tab(_, let url, let custom): [url, (custom as Any?) ?? NSNull()] as [Any]
            case .folder(let name, let children): [name, children.map(strip)] as [Any]
            }
        }
        let data = (try? JSONSerialization.data(withJSONObject: nodes.map(strip))) ?? Data()
        return Crypt.hex(SHA256.hash(data: data).prefix(8))
    }

    private func syncTab(_ id: TabID) -> SyncNode? {
        tabs[id].map { .tab(title: $0.title, url: $0.pinnedURL ?? $0.url, customTitle: $0.customTitle) }
    }

    public func syncTree(_ nodes: [Node]) -> [SyncNode] {
        nodes.compactMap { n in
            switch n {
            case .tab(let id): syncTab(id)
            case .folder(_, let name, _, let children): .folder(name: name, children: syncTree(children))
            }
        }
    }

    private func saved(in i: Int) -> SavedCopy {
        SavedCopy(pinned: syncTree(spaces[i].pinned), kept: syncTree(spaces[i].kept), modified: spaces[i].pinnedModified)
    }

    private var savedFavorites: SavedCopy { SavedCopy(pinned: favorites.compactMap(syncTab), modified: favoritesModified) }

    /// Above everything this phone has seen or sent.
    private static func next(_ e: Elsewhere) -> Int { max(e.synced?.modified ?? 0, e.lastSent) + Elsewhere.step }

    /// Notes local edits to pinned and kept tabs. The first look only records a baseline.
    @discardableResult
    public mutating func trackChanges() -> Bool {
        var ids = favorites
        for s in spaces { ids += Self.ids(in: s.pinned) + Self.ids(in: s.kept) }
        for id in ids { pinAddress(id) }
        var changed = false
        for i in spaces.indices where spaces[i].kind != .private {
            let now = saved(in: i), h = now.hash
            guard spaces[i].pinnedHash != h else { continue }
            if spaces[i].pinnedHash != nil {
                spaces[i].pinnedModified = Self.next(spaces[i].elsewhere)
                changed = true
            }
            spaces[i].pinnedHash = h
            spaces[i].elsewhere.keepSeen(in: now)
        }
        let now = savedFavorites, h = now.hash
        if favoritesHash != h {
            if favoritesHash != nil {
                favoritesModified = Self.next(favoritesElsewhere)
                changed = true
            }
            favoritesHash = h
            favoritesElsewhere.keepSeen(in: now)
        }
        return changed
    }

    private typealias Pool = [(url: String, id: TabID)]

    private mutating func adopt(_ tree: [SyncNode], _ pool: inout Pool, _ open: Set<String>) -> [Node] {
        var out: [Node] = []
        for n in tree {
            let id: TabID
            switch n {
            case .tab(let title, let url, let custom):
                if let i = pool.firstIndex(where: { $0.url == url }) {
                    id = pool.remove(at: i).id
                } else {
                    id = newID()
                    tabs[id] = Tab(id: id, url: url, title: title, lastActive: Self.now())
                }
                tabs[id]?.pinnedURL = url
                tabs[id]?.customTitle = custom
                out.append(.tab(id))
            case .folder(let name, let children):
                id = newID()
                out.append(.folder(id: id, name: name, open: open.contains(name), children: adopt(children, &pool, open)))
            }
        }
        return out
    }

    private func pooled(_ ids: [TabID]) -> Pool {
        // One that shows here is found before one that's leaving.
        (ids.filter { tabs[$0]?.leaving == nil } + ids.filter { tabs[$0]?.leaving != nil }).compactMap { id in tabs[id].map { ($0.pinnedURL ?? $0.url, id) } }
    }

    private static func openFolders(_ nodes: [Node]) -> Set<String> {
        var names = Set<String>()
        for case .folder(_, let name, let open, let children) in nodes {
            if open { names.insert(name) }
            names.formUnion(openFolders(children))
        }
        return names
    }

    /// Two spaces of this phone that are one for a computer. A tab that both have is there once, as `DeviceTabs.list(named:)` has it.
    mutating func joined(_ a: Space, _ b: Space) -> Space {
        func copy(_ s: Space) -> SavedCopy { SavedCopy(pinned: syncTree(s.pinned), kept: syncTree(s.kept)) }
        let all = Outline.replay(copy(b), since: SavedCopy(), onto: copy(a)), nodes = a.pinned + a.kept + b.pinned + b.kept
        var out = a, met = Set<TabID>(), pool = pooled(Self.ids(in: nodes).filter { met.insert($0).inserted })
        let open = Self.openFolders(nodes)
        out.pinned = adopt(all.pinned, &pool, open)
        out.kept = adopt(all.kept, &pool, open)
        out.today += b.today.filter { !a.today.contains($0) }
        return out
    }

    private mutating func replace(_ i: Int, with best: SavedCopy) -> [TabID] {
        defer { (spaces[i].pinnedHash, spaces[i].pinnedModified) = (saved(in: i).hash, best.modified) }
        guard best.hash != saved(in: i).hash else { return [] }
        let old = spaces[i].pinned + spaces[i].kept
        var pool = pooled(Self.ids(in: old))
        let open = Self.openFolders(old)
        spaces[i].pinned = adopt(best.pinned, &pool, open)
        spaces[i].kept = adopt(best.kept, &pool, open)
        return forget(pool.map(\.id))
    }

    private mutating func forget(_ ids: [TabID]) -> [TabID] {
        for id in ids {
            for s in spaces.indices {
                if spaces[s].active == id { spaces[s].active = nil }
                spaces[s].splits.removeAll { $0.contains(id) }
            }
            tabs[id] = nil
        }
        return ids
    }

    /// The tree that counts among those of other devices: the newest edit (on equal times the later one, as Rust's
    /// `max_by_key` picks). Trees that were never edited since sync began all have 0, and then each one counts.
    private static func newest(_ list: [SavedCopy]) -> SavedCopy? {
        var best: SavedCopy?
        for x in list where best.map({ x.modified >= $0.modified }) ?? true { best = x }
        guard let best, best.modified == 0 else { return best }
        let full = list.filter { !$0.isEmpty }
        return full.dropFirst().reduce(full.first) { Outline.replay($1, since: SavedCopy(), onto: $0!) } ?? best
    }

    /// What a list becomes now that other devices have these `copies` of it; nil when there's nothing new in them. An edit
    /// made here stays pending until the newest copy shows it: what's missing there is added again, and what's
    /// still there is taken out again, however long the other devices sleep.
    /// Except a removal that was delivered: that's done, so it doesn't undo what someone saved since.
    private static func settle(_ mine: SavedCopy, own: Bool, _ known: inout Elsewhere, _ copies: [DeviceCopy]) -> SavedCopy? {
        guard let best = newest(copies.map(\.list)) else { return nil }
        let last = known.synced
        var out: SavedCopy?
        if known.isFromHere(best), best.modified > last?.modified ?? 0 {
            // Another device took what this phone sent. That's a receipt, not news: anything done here since is still on its way.
            known.take(best, from: best.modified)
            known.notice(copies, mine: mine, upTo: mine.modified)
            known.addedAgain(mine, to: best)
            return nil
        }
        if last.map({ best.modified == 0 && $0.modified == 0 ? best.hash != $0.hash : best.modified > $0.modified }) ?? true {
            let base = known.agreed(with: best, copies)
            var new = (last == nil ? own : base.hash != mine.hash) ? Outline.replay(mine, since: base, onto: best) : best
            // A device may have taken something else from here under a number above `best`, and it ignores lower ones.
            if new.hash != best.hash || best.modified < known.lastSent { new.modified = max(best.modified, known.lastSent) + Elsewhere.step }
            known.take(best, from: new.modified)
            out = new
        }
        known.notice(copies, mine: out ?? mine, upTo: max(best.modified, last == nil ? known.lastSent : mine.modified))
        if let out { known.addedAgain(out, to: best) }
        return out
    }

    /// The tiles that a new phone starts with aren't edits.
    private func hasOwn(_ i: Int) -> Bool { spaces[i].kind == .mobile ? spaces[i].pinnedModified > 0 : !saved(in: i).isEmpty }

    /// `offered` is what this phone's own file has. A computer with a lower number took that right after it wrote its file, so an old list
    /// from a backup is over. Over an edit made here, one that shares less than half of its tabs with this list may be another space's.
    private mutating func take(_ copies: [DeviceCopy], in i: Int, offered: SyncedSpace? = nil) -> [TabID] {
        // One that took this list back has it, whatever the number says.
        let known = spaces[i].elsewhere, copies = copies.map { known.tookBack($0.list) ? DeviceCopy(device: $0.device, list: known.synced!) : $0 }
        if let newest = Self.newest(copies.map(\.list)) {
            let there = newest.addresses.keys, mine = saved(in: i).addresses
            let over = newest.modified < offered?.modified ?? 0 && (offered?.theirs != nil || there.count { mine[$0] != nil } * 2 >= there.count)
            if !over { spaces[i].elsewhere.startAgain(with: copies, newest: newest) }
        }
        return Self.settle(saved(in: i), own: hasOwn(i), &spaces[i].elsewhere, copies).map { replace(i, with: $0) } ?? []
    }

    /// Takes what changed on other devices, and repeats on it what changed here. Meeting a repo for the first time is the
    /// same with nothing to compare to: this phone's tabs join the ones that are there. Saved tabs that went away can be
    /// reopened. `own` is this phone's own file as it was found there. Returns the tabs that are gone.
    @discardableResult
    public mutating func applyRemote(_ devices: [DeviceTabs], own: DeviceTabs? = nil, from repo: String = "") -> [TabID] {
        dropRemovedMoves()
        trackChanges()
        if syncedWith != repo {
            forgetSync()
            syncedWith = repo
        }
        var removed: [TabID] = [], recalled: [(tab: Tab, space: String?)] = []
        if let own {
            recalled = savedTabs
            removed = recall(own, devices)
            recalled.removeAll { tabs[$0.tab.id] != nil }
            uploaded(own)
        }
        let computers = Self.computers(devices).all
        hear(computers)
        var (gone, before, unheard) = followSpaces(devices, own), names: [String] = []
        removed += gone
        /// What other devices have in each list: newer copies that lost to one that's newer still, then the newest.
        var others: [(space: String?, list: SavedCopy)] = []
        func passed(_ copies: [DeviceCopy], _ e: Elsewhere, _ space: String?) {
            let top = copies.map(\.list.modified).max() ?? 0
            others += copies.filter { $0.list.modified > e.synced?.modified ?? 0 && $0.list.modified < top }.map { (space, $0.list) }
        }
        for s in devices.flatMap(\.spaces) where !names.contains(where: { Self.sameName($0, s.name) }) { names.append(s.name) }
        // New spaces first, so that the places of the others hold from here on.
        for name in names where sharedSpace(named: name) == nil {
            guard Self.computers(devices).latest.contains(where: { $0.list(named: name) != nil }),
                  Self.newest(devices.compactMap { $0.list(named: name) })?.pinned.isEmpty == false else { continue }
            let i = spaces.lastIndex { $0.kind == .shared }.map { $0 + 1 } ?? spaces.count
            spaces.insert(Space(name: name), at: i)
            if activeSpace >= i { activeSpace += 1 }
        }
        before = savedTabs + before + recalled
        for name in names {
            guard let i = sharedSpace(named: name) else { continue }
            let copies = devices.compactMap { d in d.list(named: name).map { DeviceCopy(device: d.id, list: $0) } }
            passed(copies, spaces[i].elsewhere, spaces[i].name)
            // A computer that has the name twice gets the list with 0, so it won't take it.
            let twice = computers.contains { $0.spaces.count { Self.sameName($0.name, name) } > 1 }
            removed += take(copies, in: i, offered: twice ? nil : own?.spaces.first { Self.sameName($0.name, name) })
        }
        let mobiles = devices.compactMap { d in d.mobile.flatMap { $0.modified > 0 ? DeviceCopy(device: d.id, list: SavedCopy($0)) : nil } }
        if let i = spaces.firstIndex(where: { $0.kind == .mobile }) { removed += take(mobiles, in: i) }
        let favs = devices.map { DeviceCopy(device: $0.id, list: Self.favoriteList(of: $0)) }
        passed(favs, favoritesElsewhere, nil)
        if let out = Self.settle(savedFavorites, own: !favorites.isEmpty, &favoritesElsewhere, favs) {
            removed += replaceFavorites(with: out)
        }
        for c in computers {
            for i in spaces.indices where spaces[i].kind == .shared {
                let name = spaces[i].name
                if let l = c.list(named: name) { spaces[i].elsewhere.shown[c.id] = Shown(l, twice: c.spaces.count { Self.sameName($0.name, name) } > 1) }
            }
        }

        let last = (devices + [own].compactMap { $0 }).map(\.updated).max() ?? 0
        if devices.contains(where: { $0.mobile != nil && $0.below != true && $0.updated >= last - Self.patience }) {
            for i in spaces.indices { spaces[i].elsewhere.closeUpTo = max(spaces[i].elsewhere.closeUpTo, spaces[i].elsewhere.synced?.modified ?? 0) }
        }
        finishMoves(computers)
        others += spaces.filter { $0.kind == .shared }.compactMap { s in s.elsewhere.synced.map { (s.name, $0) } } + [favoritesElsewhere.synced].compactMap { $0.map { (nil, $0) } }
        var still = Set(savedTabs.filter { $0.space.map { sharedSpace(named: $0) != nil } ?? true }.map { $0.tab.pinnedURL ?? $0.tab.url })
        for (tab, list) in before.reversed() where tabs[tab.id] == nil {
            let home = tab.pinnedURL ?? tab.url
            guard still.insert(home).inserted else { continue }
            // It's in another list there, which this phone was about to take it out of, or whose copy lost to a newer one.
            // Removed from one place and moved out of the other, it would be gone for good, so it stays in that list.
            if let at = (others + oldPlaces(outOf: list)).first(where: { x in
                !Self.sameList(x.space, list) && x.list.addresses[home] != nil && x.space.map { sharedSpace(named: $0) != nil } ?? true
            }) {
                tabs[tab.id] = tab
                removed.removeAll { $0 == tab.id }
                if let i = at.space.flatMap({ sharedSpace(named: $0) }) { spaces[i].kept.append(.tab(tab.id)) } else { favorites.append(tab.id) }
            } else if unheard.contains(tab.id), let i = spaces.firstIndex(where: { $0.kind == .shared && $0.inSettings != false }) {
                tabs[tab.id] = tab
                removed.removeAll { $0 == tab.id }
                spaces[i].kept.append(.tab(tab.id))
            } else {
                rememberSaved(tab, space: list ?? "")
            }
        }
        settleMoves(computers)
        trackChanges()
        numberMoves()
        return removed
    }

    /// Sync was turned off, or starts with another repo: what was removed here in the meantime stays here, and the next sync
    /// joins this phone's tabs with the others' as the first one did.
    public mutating func forgetSync() {
        for i in spaces.indices { spaces[i].forgetSync() }
        hiddenMobile?.forgetSync()
        favoritesElsewhere.forget()
        (syncedWith, moved, heard) = (nil, [], [:])
        mail.forgetSync()
    }

    private static func favoriteList(of d: DeviceTabs) -> SavedCopy { SavedCopy(pinned: d.favorites, modified: d.favorites_modified) }

    private mutating func replaceFavorites(with new: SavedCopy) -> [TabID] {
        var pool = pooled(favorites)
        favorites = adopt(new.pinned, &pool, []).compactMap { if case .tab(let id) = $0 { id } else { nil } }
        (favoritesHash, favoritesModified) = (savedFavorites.hash, new.modified)
        return forget(pool.map(\.id))
    }

    /// This phone sent more than it remembers: it's back from an older backup, or lost what it had saved. What it sent is its own
    /// edit again, before anything else is looked at, or what it saved since would go away everywhere. A list that was a computer's
    /// own isn't an edit. With one other device it only counts while no file there has that one or a newer one; with several, a newer one
    /// may come from a device that never had it.
    private mutating func recall(_ own: DeviceTabs, _ devices: [DeviceTabs]) -> [TabID] {
        var gone: [TabID] = []
        let later = sentAt.map { own.updated > $0 } ?? false
        for s in own.spaces {
            let there = SavedCopy(s)
            let others = devices.compactMap { $0.list(named: s.name) }
            if let n = s.theirs {
                let newer = others.contains { $0.modified > n }, several = devices.count > 1 || heard.count > 1
                guard let i = sharedSpace(named: s.name), newer ? several : !others.contains(where: { $0.modified == n }) else { continue }
                if let new = spaces[i].elsewhere.recall(there, to: saved(in: i), own: hasOwn(i), there) {
                    gone += replace(i, with: new)
                    // The only computer had it, so a lower number there now is another space's, or an old one from a backup.
                    if !several, let d = Self.computers(devices).all.first { spaces[i].elsewhere.shown[d.id] = Shown(there) }
                }
                continue
            }
            if sharedSpace(named: s.name) == nil {
                guard later, !there.isEmpty else { continue }
                var new = Space(name: s.name)
                if others.isEmpty {
                    // Renamed or deleted since. Who did that knew at least what's in some list now.
                    let known = devices.flatMap { d in d.spaces.map { SavedCopy($0).addresses } }.reduce(into: [:]) { $0.merge($1, uniquingKeysWith: max) }
                    (new.inSettings, new.elsewhere.synced) = (false, there.keeping(known, folders: []))
                    new.elsewhere.synced?.modified = 0
                }
                spaces.insert(new, at: spaces.lastIndex { $0.kind == .shared }.map { $0 + 1 } ?? spaces.count)
            }
            let i = sharedSpace(named: s.name)!
            if let new = spaces[i].elsewhere.recall(there, to: saved(in: i), own: hasOwn(i), Self.newest(others), later: later) { gone += replace(i, with: new) }
        }
        if let m = own.mobile, let i = spaces.firstIndex(where: { $0.kind == .mobile }),
           let new = spaces[i].elsewhere.recall(SavedCopy(m), to: saved(in: i), own: hasOwn(i), Self.newest(devices.compactMap { $0.mobile.map { SavedCopy($0) } })) {
            gone += replace(i, with: new)
        }
        if let new = favoritesElsewhere.recall(Self.favoriteList(of: own), to: savedFavorites, own: !favorites.isEmpty, Self.newest(devices.map(Self.favoriteList(of:)))) {
            gone += replaceFavorites(with: new)
        }
        return gone
    }

    /// Every saved tab with the space it's in; nil for the favorites.
    private var savedTabs: [(tab: Tab, space: String?)] {
        spaces.flatMap { s in Self.ids(in: s.pinned + s.kept).compactMap { id in tabs[id].map { ($0, s.name) } } }
            + favorites.compactMap { id in tabs[id].map { ($0, nil) } }
    }

    /// Computers among the devices (phones send a Mobile space), and the one that synced last.
    private static func computers(_ devices: [DeviceTabs]) -> (all: [DeviceTabs], latest: [DeviceTabs]) {
        let all = devices.filter { $0.mobile == nil }, last = all.map(\.updated).max()
        return (all, all.filter { $0.updated == last })
    }

    /// A space that the settings no longer name, and that the computer that synced last no longer has, was renamed or
    /// deleted there. A renamed one keeps its tabs and pending edits under its new name; `saved` is what was in the deleted ones,
    /// and `unheard` what this phone put there that no list from elsewhere has shown: whoever deleted the space didn't know of it.
    private mutating func followSpaces(_ devices: [DeviceTabs], _ own: DeviceTabs?) -> (gone: [TabID], saved: [(tab: Tab, space: String?)], unheard: Set<TabID>) {
        let (all, latest) = Self.computers(devices)
        var gone: [TabID] = [], saved: [(tab: Tab, space: String?)] = [], unheard = Set<TabID>()
        guard !latest.isEmpty else { return (gone, saved, unheard) }
        let alone = devices.count == 1 && heard.count == 1, only = all.count == 1 && heard.count == 1
        func has(_ d: DeviceTabs, _ s: Space) -> Bool { d.spaces.contains { Self.sameName($0.name, s.name) } }
        /// Whether the settings didn't name it at the last sync: then it went up without a number.
        func wasOut(_ s: Space) -> Bool { own?.spaces.contains { Self.sameName($0.name, s.name) && $0.modified == 0 && $0.theirs == nil && SavedCopy($0).isEmpty } ?? true }
        // One that was never in the settings was made on a computer, and others may not know it yet.
        let left = spaces.filter { s in
            s.kind == .shared && s.inSettings != true && s.elsewhere.synced != nil
                && (s.inSettings == false ? !latest.contains { has($0, s) } : all.contains { s.elsewhere.seen[$0.id] != nil } && !all.contains { has($0, s) })
        }
        /// Whether a space that left can have this name now: nothing is in the one here, or it's the only computer's that left too, and
        /// the name went to another space.
        func isFree(_ n: SyncedSpace) -> Bool {
            guard let x = sharedSpace(named: n.name).map({ spaces[$0] }) else { return true }
            return x.isEmpty && x.elsewhere.synced == nil || only && all[0].list(named: n.name).map { x.elsewhere.isOther($0, on: all[0].id) } == true
        }
        func drop(_ s: Space, knowing then: Set<String>) {
            for id in s.today.reversed() { if let t = tabs[id] { remember(t, space: s.name) } }
            let ids = Self.ids(in: s.pinned + s.kept)
            let mine = ids.compactMap { tabs[$0] }.filter { $0.leaving == nil }
            saved += mine.map { ($0, s.name) }
            unheard.formUnion(mine.filter { !then.contains($0.pinnedURL ?? $0.url) }.map(\.id))
            gone += forget(ids + s.today)
        }
        for s in left {
            guard let was = s.elsewhere.synced, let i = spaces.firstIndex(where: { $0.kind == .shared && $0.name == s.name }) else { continue }
            let tabsThen = Set(was.addresses.keys)
            /// How sure it is that this is `s` under a new name; 0 = it isn't. A renamed list keeps its number. One with a lower number is
            /// another space that has the same tabs, or was renamed on a computer that was behind another device; then the two join.
            func likeness(_ n: SyncedSpace) -> Int {
                let now = SavedCopy(n), same = tabsThen.intersection(now.addresses.keys).count
                guard isFree(n) else { return 0 }
                if n.modified == was.modified && n.modified > 0 && now.hash == was.hash || s.elsewhere.tookBack(now) { return 3 }
                // The whole list of another one that left.
                if left.contains(where: { $0.name != s.name && $0.elsewhere.synced?.modified == n.modified && $0.elsewhere.synced?.hash == now.hash }) { return 0 }
                return (!alone || n.modified >= was.modified) && same > 0 && same * 2 >= tabsThen.count ? n.modified >= was.modified ? 2 : 1 : 0
            }
            let found = latest.flatMap(\.spaces).map { (space: $0, likeness: likeness($0)) }
            if let top = found.map(\.likeness).max(), top > 0, let new = found.first(where: { $0.likeness == top })?.space {
                if new.modified < was.modified { spaces[i].elsewhere.forget(above: was.modified) }
                let onScreen = activeSpace == i, at = sharedSpace(named: new.name)
                if let old = at.map({ spaces[$0] }), old.elsewhere.synced != nil {
                    drop(old, knowing: Set(old.elsewhere.synced!.addresses.keys))
                    // What moved between the old one and another list has nothing to wait for any more.
                    moved.removeAll { Self.sameList($0.from, old.name) || Self.sameList($0.to, old.name) }
                    // The computer may have taken what this phone sent of the old one over this list by now, so this one goes up above it.
                    if old.elsewhere.lastSent > new.modified {
                        spaces[i].elsewhere.sent.merge(old.elsewhere.sent) { $1 }
                        spaces[i].pinnedModified = Self.next(spaces[i].elsewhere)
                    }
                }
                // The place is that of the space, not of another one that had the name before.
                order = Self.once(order.filter { !Self.sameName($0, new.name) || Self.sameName($0, s.name) }.map { Self.sameName($0, s.name) ? new.name : $0 })
                for id in tabs.keys where tabs[id]?.leaving.map({ Self.sameList($0.to, s.name) }) == true { tabs[id]?.leaving?.to = new.name }
                for m in moved.indices {
                    if Self.sameList(moved[m].from, s.name) { moved[m].from = new.name }
                    if Self.sameList(moved[m].to, s.name) { moved[m].to = new.name }
                }
                (spaces[i].name, spaces[i].inSettings) = (at.map { spaces[$0].name } ?? new.name, at.flatMap { spaces[$0].inSettings })
                if let at {
                    let other = spaces[activeSpace].name
                    spaces[at] = spaces[i]
                    spaces.remove(at: i)
                    activeSpace = onScreen ? at - (at > i ? 1 : 0) : spaces.firstIndex { $0.name == other } ?? 0
                }
            } else if only, let x = spaces.firstIndex(where: { x in x.kind == .shared && (x.inSettings != false || wasOut(s)) && all[0].list(named: x.name).map { x.elsewhere.tookBack($0) } == true }) {
                // The computer may have given the name of `x` to this space, and then taken this phone's old list over it. Both stay. The
                // settings name `x` then, or didn't name this one before either. If not, the computer deleted `x` too, and made it again.
                spaces[x] = joined(spaces[x], spaces[i])
                spaces.remove(at: i)
                if activeSpace >= i, activeSpace > 0 { activeSpace -= 1 }
            } else {
                drop(spaces[i], knowing: tabsThen)
                spaces.remove(at: i)
                if activeSpace >= i, activeSpace > 0 { activeSpace -= 1 }
            }
        }
        return (gone, saved, unheard)
    }

    /// Notes what's about to go up, so that an edit made after this gets a number of its own.
    public mutating func sending(_ file: DeviceTabs) {
        sentAt = file.updated
        forEachList(in: file) { e, copy, _ in e.sending(copy) }
    }

    /// Notes what did go up.
    public mutating func uploaded(_ file: DeviceTabs, now: Int = now()) {
        forEachList(in: file) { e, copy, mine in e.uploaded(copy, mine: mine) }
        mail.uploaded(file.sent ?? [], now: now)
    }

    private mutating func forEachList(in file: DeviceTabs, _ f: (inout Elsewhere, _ copy: SavedCopy, _ mine: SavedCopy) -> Void) {
        for s in file.spaces { if let i = sharedSpace(named: s.name) { f(&spaces[i].elsewhere, SavedCopy(s), saved(in: i)) } }
        if let m = file.mobile, let i = spaces.firstIndex(where: { $0.kind == .mobile }) { f(&spaces[i].elsewhere, SavedCopy(m), saved(in: i)) }
        f(&favoritesElsewhere, Self.favoriteList(of: file), savedFavorites)
    }

    /// This phone's own device file. The Mobile space's saved sites go in `mobile`; its open tabs are listed under
    /// `spaces` with no tree and `modified: 0`, so the Mac can find them but never makes a space of them. A list that no
    /// other device has shown this phone yet also says 0: there may be one with saved tabs that this phone can't see. A space
    /// that the settings no longer name goes up without its saved tabs, so a computer that renamed it doesn't get it back. A list
    /// that a computer already has goes up one below its number: no computer takes it but one whose own list is older, and that shows. It says 0 where a computer has
    /// the name in two cases, or the list of both would go into the first.
    public func deviceTabs(name: String, id: String, now: Int = now()) -> DeviceTabs {
        func tab(_ id: TabID) -> SyncedTab? { tabs[id].map { SyncedTab(title: $0.displayTitle, url: $0.url) } }
        let listed = spaces.filter { $0.kind != .private }.map { s in
            var out = SyncedSpace(name: s.name, tabs: s.today.compactMap(tab))
            guard s.kind != .mobile else { return out }
            out.pinned = (Self.ids(in: s.pinned) + Self.ids(in: s.kept)).compactMap(tab)
            guard s.inSettings != false else { return out }
            (out.tree, out.kept) = (syncTree(s.pinned), syncTree(s.kept))
            guard let synced = s.elsewhere.synced else { return out }
            out.modified = s.pinnedModified
            guard s.pinnedModified > 0, s.pinnedModified == synced.modified else { return out }
            out.theirs = synced.modified
            let shown = s.elsewhere.shown.values
            if shown.contains(where: { $0.twice == true }) { out.modified = 0 } else if shown.contains(Shown(synced)), synced.modified > s.elsewhere.closeUpTo { out.modified -= 1 }
            return out
        }
        let mobile = (spaces.first { $0.kind == .mobile } ?? hiddenMobile).map {
            SyncedSpace(name: $0.name, tree: syncTree($0.pinned), kept: syncTree($0.kept), modified: $0.pinnedModified)
        }
        var file = DeviceTabs(device: name, id: id, updated: now, spaces: listed, favorites: favorites.compactMap(syncTab),
                          favoritesModified: favoritesElsewhere.synced == nil ? 0 : favoritesModified, mobile: mobile)
        file.below = true
        return file
    }
}
