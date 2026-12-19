import CryptoKit
import Foundation

/// Merging with other devices, ported from src/state.rs (`track_changes`, `apply_remote`).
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

    private func spaceHash(_ i: Int) -> String {
        Self.treeHash(syncTree(spaces[i].pinned) + [.folder(name: "\u{1}kept", children: syncTree(spaces[i].kept))])
    }

    /// Notes local edits to pinned and kept tabs. The first look only records a baseline.
    @discardableResult
    public mutating func trackChanges(now: Int = now()) -> Bool {
        var saved = favorites
        for s in spaces { saved += Self.ids(in: s.pinned) + Self.ids(in: s.kept) }
        for id in saved { pinAddress(id) }
        var changed = false
        for i in spaces.indices where spaces[i].kind != .private {
            let h = spaceHash(i)
            if let old = spaces[i].pinnedHash, old != h {
                spaces[i].pinnedModified = now
                changed = true
            }
            spaces[i].pinnedHash = h
        }
        let h = Self.treeHash(favorites.compactMap(syncTab))
        if let old = favoritesHash, old != h {
            favoritesModified = now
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

    private mutating func replace(_ i: Int, with best: SyncedSpace) -> [TabID] {
        let old = spaces[i].pinned + spaces[i].kept
        var pool = pooled(Self.ids(in: old))
        let open = Self.openFolders(old)
        spaces[i].pinned = adopt(best.tree, &pool, open)
        spaces[i].kept = adopt(best.kept, &pool, open)
        spaces[i].pinnedHash = spaceHash(i)
        spaces[i].pinnedModified = best.modified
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

    /// On equal times the later one wins, as Rust's `max_by_key` picks.
    private static func newest<T>(_ list: [T], _ time: (T) -> Int) -> T? {
        var best: T?
        for x in list where best.map({ time(x) >= time($0) }) ?? true { best = x }
        return best
    }

    /// Adopt any pinned tree or favorites edited more recently on another device. Returns tabs that went away.
    @discardableResult
    public mutating func applyRemote(_ devices: [DeviceTabs]) -> [TabID] {
        var removed: [TabID] = [], names: [String] = []
        let all = devices.flatMap(\.spaces)
        for s in all where !names.contains(s.name) { names.append(s.name) }
        for name in names {
            guard let best = Self.newest(all.filter({ $0.name == name }), \.modified), best.modified > 0 else { continue }
            let i: Int
            if let have = sharedSpace(named: name) {
                i = have
            } else if !best.tree.isEmpty {
                i = spaces.lastIndex { $0.kind == .shared }.map { $0 + 1 } ?? spaces.count
                spaces.insert(Space(name: name), at: i)
                if activeSpace >= i { activeSpace += 1 }
            } else {
                continue
            }
            if best.modified > spaces[i].pinnedModified { removed += replace(i, with: best) }
        }
        if let best = Self.newest(devices.compactMap(\.mobile), \.modified), best.modified > 0,
           let i = spaces.firstIndex(where: { $0.kind == .mobile }), best.modified > spaces[i].pinnedModified {
            removed += replace(i, with: best)
        }
        if let best = Self.newest(devices, \.favorites_modified), best.favorites_modified > favoritesModified {
            var pool = pooled(favorites)
            favorites = adopt(best.favorites, &pool, []).compactMap { if case .tab(let id) = $0 { id } else { nil } }
            favoritesHash = Self.treeHash(favorites.compactMap(syncTab))
            favoritesModified = best.favorites_modified
            removed += forget(pool.map(\.id))
        }
        return removed
    }

    private static func addresses(_ nodes: [SyncNode]) -> [String] {
        nodes.flatMap { n -> [String] in
            switch n {
            case .tab(_, let url, _): [url]
            case .folder(_, let children): addresses(children)
            }
        }
    }

    /// The first sync with a repo: sites saved on the phone before sync was set up join what's already there. The
    /// desktop's rule alone would let a brand-new phone overwrite the Mac's pinned tabs.
    @discardableResult
    public mutating func joinRemote(_ devices: [DeviceTabs]) -> [TabID] {
        trackChanges()
        struct Mine { var name: String; var kind: Space.Kind; var pinned, kept: [SyncNode] }
        let mine = spaces.filter { $0.kind != .private && $0.pinnedModified > 0 }
            .map { Mine(name: $0.name, kind: $0.kind, pinned: syncTree($0.pinned), kept: syncTree($0.kept)) }
        let myFavorites = favoritesModified > 0 ? favorites.compactMap(syncTab) : []
        for i in spaces.indices { spaces[i].pinnedModified = 0 }
        favoritesModified = 0
        let removed = applyRemote(devices)
        for m in mine {
            guard let i = spaces.firstIndex(where: { $0.name == m.name && $0.kind == m.kind }) else { continue }
            let have = Set(Self.addresses(syncTree(spaces[i].pinned + spaces[i].kept)))
            func missing(_ nodes: [SyncNode]) -> [SyncNode] { nodes.filter { !Self.addresses([$0]).allSatisfy(have.contains) } }
            var none: Pool = []
            spaces[i].pinned += adopt(missing(m.pinned), &none, [])
            spaces[i].kept += adopt(missing(m.kept), &none, [])
            // Nothing came from elsewhere: the phone's own tree is the newest there is.
            if spaces[i].pinnedModified == 0 { spaces[i].pinnedModified = Self.now() }
        }
        let have = Set(Self.addresses(favorites.compactMap(syncTab)))
        var none: Pool = []
        favorites += Self.ids(in: adopt(myFavorites.filter { !Self.addresses([$0]).allSatisfy(have.contains) }, &none, []))
        trackChanges()
        return removed
    }

    /// This phone's own device file. The Mobile space's saved sites go in `mobile`; its open tabs are listed under
    /// `spaces` with no tree and `modified: 0`, so the Mac can find them but never makes a space of them.
    public func deviceTabs(name: String, id: String, now: Int = now()) -> DeviceTabs {
        func tab(_ id: TabID) -> SyncedTab? { tabs[id].map { SyncedTab(title: $0.displayTitle, url: $0.url) } }
        let listed = spaces.filter { $0.kind != .private }.map { s in
            s.kind == .mobile
                ? SyncedSpace(name: s.name, tabs: s.today.compactMap(tab))
                : SyncedSpace(name: s.name, pinned: (Self.ids(in: s.pinned) + Self.ids(in: s.kept)).compactMap(tab), tabs: s.today.compactMap(tab),
                              tree: syncTree(s.pinned), kept: syncTree(s.kept), modified: s.pinnedModified)
        }
        let mobile = (spaces.first { $0.kind == .mobile } ?? hiddenMobile).map {
            SyncedSpace(name: $0.name, tree: syncTree($0.pinned), kept: syncTree($0.kept), modified: $0.pinnedModified)
        }
        return DeviceTabs(device: name, id: id, updated: now, spaces: listed, favorites: favorites.compactMap(syncTab),
                          favoritesModified: favoritesModified, mobile: mobile)
    }
}
