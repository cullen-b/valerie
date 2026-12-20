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
    private static func next(_ e: Elsewhere) -> Int { max(e.synced?.modified ?? 0, e.lastSent) + 1 }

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
        // What this phone remembers of the others is from before it sent its own file: they may have taken other lists since.
        let sentBefore = copies.first { $0.own }?.list
        if sentBefore != nil { known.seen = [:] }
        if known.sent[best.modified] == best.hash, best.modified > last?.modified ?? 0 {
            // Another device took what this phone sent. That's a receipt, not news: anything done here since is still on its way.
            known.take(best, from: best.modified)
            known.notice(copies.filter { !$0.own }, mine: mine, upTo: mine.modified)
            known.addedAgain(mine, to: best)
            return nil
        }
        if last.map({ best.modified == 0 && $0.modified == 0 ? best.hash != $0.hash : best.modified > $0.modified }) ?? true {
            let base = known.agreed(with: best, copies)
            var new = (last == nil ? own : base.hash != mine.hash) ? Outline.replay(mine, since: base, onto: best) : best
            // What it had saved and sent since then may be nowhere else.
            if let sentBefore {
                let knew = last.map { sentBefore.keeping($0.addresses, folders: Outline($0).folderNames) } ?? SavedCopy()
                new = Outline.replay(sentBefore, since: knew, onto: new)
            }
            // A device may have taken something else from here under a number above `best`, and it ignores lower ones.
            if new.hash != best.hash || best.modified < known.lastSent { new.modified = max(best.modified, known.lastSent) + 1 }
            known.take(best, from: new.modified)
            out = new
        }
        known.notice(copies.filter { !$0.own }, mine: out ?? mine, upTo: max(best.modified, last == nil ? known.lastSent : mine.modified))
        if let out { known.addedAgain(out, to: best) }
        return out
    }

    private mutating func take(_ copies: [DeviceCopy], in i: Int) -> [TabID] {
        let mine = saved(in: i)
        // The tiles that a new phone starts with aren't edits.
        let own = spaces[i].kind == .mobile ? spaces[i].pinnedModified > 0 : !mine.isEmpty
        return Self.settle(mine, own: own, &spaces[i].elsewhere, copies).map { replace(i, with: $0) } ?? []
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
        // This phone sent more than it remembers: it's back from an older backup, or lost what it had saved. Then its own file
        // counts like another device's, or what it saved since would go away everywhere.
        func copy(_ s: SyncedSpace) -> SavedCopy { SavedCopy(pinned: s.tree, kept: s.kept, modified: s.modified) }
        func favoriteList(of d: DeviceTabs) -> SavedCopy { SavedCopy(pinned: d.favorites, modified: d.favorites_modified) }
        let mineThere = (own?.spaces ?? []).filter { s in (sharedSpace(named: s.name).map { spaces[$0].elsewhere } ?? Elsewhere()).isUnknown(copy(s)) }
        let favoritesThere = own.map(favoriteList(of:)).flatMap { favoritesElsewhere.isUnknown($0) ? $0 : nil }
        let mobileThere = own?.mobile.map(copy).flatMap { m in spaces.first { $0.kind == .mobile }?.elsewhere.isUnknown(m) == true ? m : nil }
        if let own {
            addUnknown(from: own)
            uploaded(own)
        }
        let computers = Self.computers(devices).all
        hear(computers)
        var (removed, before, unheard) = followSpaces(devices), names: [String] = []
        let all = devices.flatMap { d in d.spaces.map { (device: d.id, space: $0) } }
        /// What other devices have in each list: newer copies that lost to one that's newer still, then the newest.
        var others: [(space: String?, list: SavedCopy)] = []
        func passed(_ copies: [DeviceCopy], _ e: Elsewhere, _ space: String?) {
            let top = copies.map(\.list.modified).max() ?? 0
            others += copies.filter { $0.list.modified > e.synced?.modified ?? 0 && $0.list.modified < top }.map { (space, $0.list) }
        }
        for s in all where !names.contains(where: { $0.lowercased() == s.space.name.lowercased() }) { names.append(s.space.name) }
        // New spaces first, so that the places of the others hold from here on.
        for name in names where sharedSpace(named: name) == nil {
            let copies = all.filter { $0.space.name.lowercased() == name.lowercased() }
            guard Self.computers(devices).latest.contains(where: { d in copies.contains { $0.device == d.id } }),
                  Self.newest(copies.map { copy($0.space) })?.pinned.isEmpty == false else { continue }
            let i = spaces.lastIndex { $0.kind == .shared }.map { $0 + 1 } ?? spaces.count
            spaces.insert(Space(name: name), at: i)
            if activeSpace >= i { activeSpace += 1 }
        }
        before = savedTabs + before
        for name in names {
            guard let i = sharedSpace(named: name) else { continue }
            let copies = all.filter { $0.space.name.lowercased() == name.lowercased() }.map { DeviceCopy(device: $0.device, list: copy($0.space)) }
                + mineThere.filter { $0.name.lowercased() == name.lowercased() }.map { DeviceCopy(device: "", list: copy($0), own: true) }
            passed(copies, spaces[i].elsewhere, spaces[i].name)
            removed += take(copies, in: i)
        }
        let mobiles = devices.compactMap { d in d.mobile.flatMap { $0.modified > 0 ? DeviceCopy(device: d.id, list: copy($0)) : nil } }
            + [mobileThere].compactMap { $0.map { DeviceCopy(device: "", list: $0, own: true) } }
        if let i = spaces.firstIndex(where: { $0.kind == .mobile }) { removed += take(mobiles, in: i) }
        let favs = devices.map { DeviceCopy(device: $0.id, list: favoriteList(of: $0)) }
            + [favoritesThere].compactMap { $0.map { DeviceCopy(device: "", list: $0, own: true) } }
        passed(favs, favoritesElsewhere, nil)
        if let out = Self.settle(savedFavorites, own: !favorites.isEmpty, &favoritesElsewhere, favs) {
            var pool = pooled(favorites)
            favorites = adopt(out.pinned, &pool, []).compactMap { if case .tab(let id) = $0 { id } else { nil } }
            (favoritesHash, favoritesModified) = (savedFavorites.hash, out.modified)
            removed += forget(pool.map(\.id))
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
                x.space != list && x.list.addresses[home] != nil && x.space.map { sharedSpace(named: $0) != nil } ?? true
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
        (syncedWith, moved) = (nil, [])
    }

    /// Before this phone has met a computer its lists go up without a number, so what it saved before it was restored can only
    /// be told by its content. (The Mobile space has a number from its first edit on.)
    private mutating func addUnknown(from own: DeviceTabs) {
        for s in own.spaces {
            guard let i = sharedSpace(named: s.name), var new = spaces[i].elsewhere.joining(SavedCopy(pinned: s.tree, kept: s.kept, modified: s.modified), to: saved(in: i)) else { continue }
            new.modified = Self.next(spaces[i].elsewhere)
            _ = replace(i, with: new)
        }
        guard let new = favoritesElsewhere.joining(SavedCopy(pinned: own.favorites, modified: own.favorites_modified), to: savedFavorites) else { return }
        var pool = pooled(favorites)
        favorites = adopt(new.pinned, &pool, []).compactMap { if case .tab(let id) = $0 { id } else { nil } }
        (favoritesHash, favoritesModified) = (savedFavorites.hash, Self.next(favoritesElsewhere))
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
    private mutating func followSpaces(_ devices: [DeviceTabs]) -> (gone: [TabID], saved: [(tab: Tab, space: String?)], unheard: Set<TabID>) {
        let (all, latest) = Self.computers(devices)
        var gone: [TabID] = [], saved: [(tab: Tab, space: String?)] = [], unheard = Set<TabID>()
        guard !latest.isEmpty else { return (gone, saved, unheard) }
        let alone = devices.count == 1 && heard.count == 1
        for s in spaces where s.kind == .shared && s.inSettings != true {
            func has(_ d: DeviceTabs) -> Bool { d.spaces.contains { $0.name.lowercased() == s.name.lowercased() } }
            // One that was never in the settings was made on a computer, and others may not know it yet.
            let left = s.inSettings == false ? !latest.contains(where: has) : all.contains { s.elsewhere.seen[$0.id] != nil } && !all.contains(where: has)
            guard left, let was = s.elsewhere.synced, let i = spaces.firstIndex(of: s) else { continue }
            let tabsThen = Set(was.addresses.keys)
            // A list keeps its number when it's renamed. One with a lower number is another space that has the same tabs, or
            // was renamed on a computer that was behind another device; then the two join.
            let new = latest.flatMap(\.spaces).sorted { $0.modified >= was.modified && $1.modified < was.modified }.first { n in
                let same = tabsThen.intersection(SavedCopy(pinned: n.tree, kept: n.kept).addresses.keys).count
                return (!alone || n.modified >= was.modified) && same > 0 && same * 2 >= tabsThen.count && sharedSpace(named: n.name).map { spaces[$0].isEmpty && spaces[$0].elsewhere.synced == nil } ?? true
            }
            if let new {
                if new.modified < was.modified { spaces[i].elsewhere.forget(above: was.modified) }
                let onScreen = activeSpace == i, at = sharedSpace(named: new.name)
                order = order.map { $0 == s.name ? new.name : $0 }
                for id in tabs.keys where tabs[id]?.leaving?.to == s.name { tabs[id]?.leaving?.to = new.name }
                for m in moved.indices {
                    if moved[m].from == s.name { moved[m].from = new.name }
                    if moved[m].to == s.name { moved[m].to = new.name }
                }
                (spaces[i].name, spaces[i].inSettings) = (at.map { spaces[$0].name } ?? new.name, at.flatMap { spaces[$0].inSettings })
                if let at {
                    let other = spaces[activeSpace].name
                    spaces[at] = spaces[i]
                    spaces.remove(at: i)
                    activeSpace = onScreen ? at - (at > i ? 1 : 0) : spaces.firstIndex { $0.name == other } ?? 0
                }
            } else {
                for id in s.today.reversed() { if let t = tabs[id] { remember(t, space: s.name) } }
                let ids = Self.ids(in: s.pinned + s.kept)
                let mine = ids.compactMap { tabs[$0] }.filter { $0.leaving == nil }
                saved += mine.map { ($0, s.name) }
                unheard.formUnion(mine.filter { !tabsThen.contains($0.pinnedURL ?? $0.url) }.map(\.id))
                gone += forget(ids + s.today)
                spaces.remove(at: i)
                if activeSpace >= i, activeSpace > 0 { activeSpace -= 1 }
            }
        }
        return (gone, saved, unheard)
    }

    /// Notes what's about to go up, so that an edit made after this gets a number of its own.
    public mutating func sending(_ file: DeviceTabs) { forEachList(in: file) { e, copy, _ in e.sending(copy) } }

    /// Notes what did go up.
    public mutating func uploaded(_ file: DeviceTabs) { forEachList(in: file) { e, copy, mine in e.uploaded(copy, mine: mine) } }

    private mutating func forEachList(in file: DeviceTabs, _ f: (inout Elsewhere, _ copy: SavedCopy, _ mine: SavedCopy) -> Void) {
        func copy(_ s: SyncedSpace) -> SavedCopy { SavedCopy(pinned: s.tree, kept: s.kept, modified: s.modified) }
        for s in file.spaces { if let i = sharedSpace(named: s.name) { f(&spaces[i].elsewhere, copy(s), saved(in: i)) } }
        if let m = file.mobile, let i = spaces.firstIndex(where: { $0.kind == .mobile }) { f(&spaces[i].elsewhere, copy(m), saved(in: i)) }
        f(&favoritesElsewhere, SavedCopy(pinned: file.favorites, modified: file.favorites_modified), savedFavorites)
    }

    /// This phone's own device file. The Mobile space's saved sites go in `mobile`; its open tabs are listed under
    /// `spaces` with no tree and `modified: 0`, so the Mac can find them but never makes a space of them. A list that no
    /// other device has shown this phone yet also says 0: there may be one with saved tabs that this phone can't see. A space
    /// that the settings no longer name goes up without its saved tabs, so a computer that renamed it doesn't get it back.
    public func deviceTabs(name: String, id: String, now: Int = now()) -> DeviceTabs {
        func tab(_ id: TabID) -> SyncedTab? { tabs[id].map { SyncedTab(title: $0.displayTitle, url: $0.url) } }
        let listed = spaces.filter { $0.kind != .private }.map { s in
            s.kind == .mobile
                ? SyncedSpace(name: s.name, tabs: s.today.compactMap(tab))
                : SyncedSpace(name: s.name, pinned: (Self.ids(in: s.pinned) + Self.ids(in: s.kept)).compactMap(tab), tabs: s.today.compactMap(tab),
                              tree: s.inSettings == false ? [] : syncTree(s.pinned), kept: s.inSettings == false ? [] : syncTree(s.kept),
                              modified: s.elsewhere.synced == nil || s.inSettings == false ? 0 : s.pinnedModified)
        }
        let mobile = (spaces.first { $0.kind == .mobile } ?? hiddenMobile).map {
            SyncedSpace(name: $0.name, tree: syncTree($0.pinned), kept: syncTree($0.kept), modified: $0.pinnedModified)
        }
        return DeviceTabs(device: name, id: id, updated: now, spaces: listed, favorites: favorites.compactMap(syncTab),
                          favoritesModified: favoritesElsewhere.synced == nil ? 0 : favoritesModified, mobile: mobile)
    }
}
