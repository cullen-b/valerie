import CryptoKit
import Foundation

/// Merging with other devices. The desktop (src/state.rs: `apply_remote`) takes a space's whole tree from the device with
/// the highest `modified`, so the phone must never send a tree that lacks something a newer one has. It remembers the last
/// tree it got for each space, repeats its own edits on newer ones, and counts `modified` up from there instead of using
/// its clock: an edit made on a computer in the meantime always wins there, and the phone adds its own to that.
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
    private static func next(_ synced: SavedCopy?, _ sent: SavedCopy?) -> Int { max(synced?.modified ?? 0, sent?.modified ?? 0) + 1 }

    /// Notes local edits to pinned and kept tabs. The first look only records a baseline.
    @discardableResult
    public mutating func trackChanges() -> Bool {
        var ids = favorites
        for s in spaces { ids += Self.ids(in: s.pinned) + Self.ids(in: s.kept) }
        for id in ids { pinAddress(id) }
        var changed = false
        for i in spaces.indices where spaces[i].kind != .private {
            let h = saved(in: i).hash
            if let old = spaces[i].pinnedHash, old != h {
                spaces[i].pinnedModified = Self.next(spaces[i].synced, spaces[i].sent)
                changed = true
            }
            spaces[i].pinnedHash = h
        }
        let h = savedFavorites.hash
        if let old = favoritesHash, old != h {
            favoritesModified = Self.next(favoritesSynced, favoritesSent)
            changed = true
        }
        favoritesHash = h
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
        ids.compactMap { id in tabs[id].map { ($0.pinnedURL ?? $0.url, id) } }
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

    /// Computers look for changes every 5 minutes, so a newer edit than this after ours was made with ours in view.
    private static let seenAfter = 360

    /// What this phone's tree becomes now that `theirs` is the newest elsewhere; nil when there's nothing new in it.
    private static func settle(_ mine: SavedCopy, edited: Bool, synced: SavedCopy?, sent: SavedCopy?, theirs: SavedCopy) -> SavedCopy? {
        if let synced {
            let both0 = theirs.modified == 0 && synced.modified == 0
            guard both0 ? theirs.hash != synced.hash : theirs.modified > synced.modified else { return nil }
        }
        guard edited else { return theirs }
        let seen = sent.flatMap { s in s.at.map { theirs.modified > $0 + seenAfter } == true ? s : nil }
        var out = Outline.replay(mine, since: seen ?? synced ?? SavedCopy(), onto: theirs)
        if out.hash != theirs.hash { out.modified = next(theirs, sent) }
        return out
    }

    private mutating func take(_ theirs: SavedCopy, in i: Int) -> [TabID] {
        let mine = saved(in: i), s = spaces[i]
        // The tiles that a new phone starts with aren't edits.
        let edited = s.synced.map { $0.hash != mine.hash } ?? (s.kind == .mobile ? s.pinnedModified > 0 : !mine.isEmpty)
        guard let out = Self.settle(mine, edited: edited, synced: s.synced, sent: s.sent, theirs: theirs) else { return [] }
        (spaces[i].synced, spaces[i].sent) = (theirs, nil)
        return replace(i, with: out)
    }

    /// Takes what changed on other devices, and repeats on it what changed here. Meeting a repo for the first time is the
    /// same with nothing to compare to: this phone's tabs join the ones that are there. Returns tabs that went away.
    @discardableResult
    public mutating func applyRemote(_ devices: [DeviceTabs], from repo: String = "") -> [TabID] {
        trackChanges()
        if syncedWith != repo {
            for i in spaces.indices { (spaces[i].synced, spaces[i].sent) = (nil, nil) }
            hiddenMobile?.synced = nil
            hiddenMobile?.sent = nil
            (favoritesSynced, favoritesSent) = (nil, nil)
            syncedWith = repo
        }
        var removed: [TabID] = [], names: [String] = []
        let all = devices.flatMap(\.spaces)
        for s in all where !names.contains(where: { $0.lowercased() == s.name.lowercased() }) { names.append(s.name) }
        for name in names {
            let copies = all.filter { $0.name.lowercased() == name.lowercased() }.map { SavedCopy(pinned: $0.tree, kept: $0.kept, modified: $0.modified) }
            guard let best = Self.newest(copies) else { continue }
            let i: Int
            if let have = sharedSpace(named: name) {
                i = have
            } else if !best.pinned.isEmpty {
                i = spaces.lastIndex { $0.kind == .shared }.map { $0 + 1 } ?? spaces.count
                spaces.insert(Space(name: name), at: i)
                if activeSpace >= i { activeSpace += 1 }
            } else {
                continue
            }
            removed += take(best, in: i)
        }
        let mobiles = devices.compactMap(\.mobile).filter { $0.modified > 0 }.map { SavedCopy(pinned: $0.tree, kept: $0.kept, modified: $0.modified) }
        if let best = Self.newest(mobiles), let i = spaces.firstIndex(where: { $0.kind == .mobile }) { removed += take(best, in: i) }
        if let best = Self.newest(devices.map { SavedCopy(pinned: $0.favorites, modified: $0.favorites_modified) }) {
            let mine = savedFavorites
            let edited = favoritesSynced.map { $0.hash != mine.hash } ?? !mine.isEmpty
            if let out = Self.settle(mine, edited: edited, synced: favoritesSynced, sent: favoritesSent, theirs: best) {
                (favoritesSynced, favoritesSent) = (best, nil)
                var pool = pooled(favorites)
                favorites = adopt(out.pinned, &pool, []).compactMap { if case .tab(let id) = $0 { id } else { nil } }
                (favoritesHash, favoritesModified) = (savedFavorites.hash, out.modified)
                removed += forget(pool.map(\.id))
            }
        }
        return removed
    }

    /// Remembers what went up, and gives an edit made while it was on its way a number of its own.
    public mutating func published(_ file: DeviceTabs, now: Int = now()) {
        trackChanges()
        func note(_ mine: SavedCopy, _ up: SavedCopy, _ synced: SavedCopy?, _ sent: SavedCopy?) -> (SavedCopy?, Int) {
            guard up.modified > synced?.modified ?? 0 else { return (sent, mine.modified) }
            var up = up
            up.at = sent.flatMap { $0.modified == up.modified && $0.hash == up.hash ? $0.at : nil } ?? now
            return (up, mine.hash == up.hash ? mine.modified : Self.next(synced, up))
        }
        for s in file.spaces + [file.mobile].compactMap({ $0 }) {
            guard let i = file.mobile == s ? spaces.firstIndex(where: { $0.kind == .mobile }) : sharedSpace(named: s.name) else { continue }
            (spaces[i].sent, spaces[i].pinnedModified) = note(saved(in: i), SavedCopy(pinned: s.tree, kept: s.kept, modified: s.modified), spaces[i].synced, spaces[i].sent)
        }
        (favoritesSent, favoritesModified) = note(savedFavorites, SavedCopy(pinned: file.favorites, modified: file.favorites_modified), favoritesSynced, favoritesSent)
    }

    /// This phone's own device file. The Mobile space's saved sites go in `mobile`; its open tabs are listed under
    /// `spaces` with no tree and `modified: 0`, so the Mac can find them but never makes a space of them. A list that no
    /// other device has shown this phone yet also says 0: there may be one with saved tabs that this phone can't see.
    public func deviceTabs(name: String, id: String, now: Int = now()) -> DeviceTabs {
        func tab(_ id: TabID) -> SyncedTab? { tabs[id].map { SyncedTab(title: $0.displayTitle, url: $0.url) } }
        let listed = spaces.filter { $0.kind != .private }.map { s in
            s.kind == .mobile
                ? SyncedSpace(name: s.name, tabs: s.today.compactMap(tab))
                : SyncedSpace(name: s.name, pinned: (Self.ids(in: s.pinned) + Self.ids(in: s.kept)).compactMap(tab), tabs: s.today.compactMap(tab),
                              tree: syncTree(s.pinned), kept: syncTree(s.kept), modified: s.synced == nil ? 0 : s.pinnedModified)
        }
        let mobile = (spaces.first { $0.kind == .mobile } ?? hiddenMobile).map {
            SyncedSpace(name: $0.name, tree: syncTree($0.pinned), kept: syncTree($0.kept), modified: $0.pinnedModified)
        }
        return DeviceTabs(device: name, id: id, updated: now, spaces: listed, favorites: favorites.compactMap(syncTab),
                          favoritesModified: favoritesSynced == nil ? 0 : favoritesModified, mobile: mobile)
    }
}
