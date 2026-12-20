/// A tab that this phone moved to another list stays in the old one for the other devices, hidden here, until every
/// computer shows it in the new one: a computer may keep its own version of the new list and still take the old one
/// without the tab, and then the tab would be in neither.
public struct Leaving: Codable, Sendable, Equatable {
    /// The space it went to; nil for the favorites.
    public var to: String?
    /// How many of the folders around it went along. They go with it once they're empty.
    public var folders = 0
}

/// A tab that left its old list because every computer had it in the new one. Until they all have heard of that, someone who
/// takes it out of the new list may think that it's still in the old one.
struct Moved: Codable, Sendable, Equatable {
    var url: String
    /// The spaces it was in and went to; nil for the favorites.
    var from, to: String?
    /// The number of the first version of the old list without it; nil until that has one.
    var out: Int?
}

extension BrowserState {
    /// A computer that hasn't written for this long, compared with the one that wrote last, isn't waited for.
    static let patience = 30 * 86_400

    /// Whether this is only still here for the other devices.
    public func hides(_ node: Node) -> Bool {
        func gone(_ n: Node, _ depth: Int) -> Bool {
            switch n {
            case .tab(let id): tabs[id]?.leaving.map { $0.folders >= depth } ?? false
            case .folder(_, _, _, let c): !c.isEmpty && c.allSatisfy { gone($0, depth + 1) }
            }
        }
        return gone(node, 0)
    }

    func visible(_ nodes: [Node]) -> [Node] {
        nodes.filter { !hides($0) }.map { n in
            guard case .folder(let id, let name, let open, let c) = n else { return n }
            return .folder(id: id, name: name, open: open, children: visible(c))
        }
    }

    public var shownFavorites: [TabID] { favorites.filter { tabs[$0]?.leaving == nil } }

    /// Every saved tab of a space that shows here.
    public func savedTabs(in space: Int) -> [TabID] { Self.ids(in: visible(spaces[space].pinned + spaces[space].kept)) }

    /// How many times an address is in a list, or only where it shows. Nil when there's no such list.
    private func count(_ url: String, in list: String?, shown: Bool = false) -> Int? {
        let ids: [TabID]
        if let list {
            guard let i = sharedSpace(named: list) else { return nil }
            ids = Self.ids(in: spaces[i].pinned + spaces[i].kept)
        } else {
            ids = favorites
        }
        return ids.count { tabs[$0].map { ($0.pinnedURL ?? $0.url) == url && !(shown && $0.leaving != nil) } ?? false }
    }

    private func elsewhere(_ list: String?) -> Elsewhere? {
        guard let list else { return favoritesElsewhere }
        return sharedSpace(named: list).map { spaces[$0].elsewhere }
    }

    private var leaving: [(id: TabID, url: String, to: String?)] {
        tabs.values.compactMap { t in t.leaving.map { (t.id, t.pinnedURL ?? t.url, $0.to) } }.sorted { $0.id < $1.id }
    }

    /// What stays in the old list when `node` leaves it: tabs that others may have there, and those that were leaving it already.
    mutating func leaveBehind(_ node: Node, to: String?, depth: Int = 0, _ known: (String) -> Bool) -> Node? {
        switch node {
        case .tab(let id):
            guard let t = tabs[id] else { return nil }
            if let l = t.leaving {
                tabs[id]?.leaving?.folders = max(l.folders, depth)
                return node
            }
            let url = t.pinnedURL ?? t.url
            guard known(url) else { return nil }
            let new = newID()
            var left = Tab(id: new, url: url, title: t.title)
            (left.customTitle, left.pinnedURL, left.leaving) = (t.customTitle, url, Leaving(to: to, folders: depth))
            tabs[new] = left
            return .tab(new)
        case .folder(_, let name, let open, let inside):
            let rest = inside.compactMap { leaveBehind($0, to: to, depth: depth + 1, known) }
            return rest.isEmpty ? nil : .folder(id: newID(), name: name, open: open, children: rest)
        }
    }

    /// Puts what `leaveBehind` gives in the place of a node that goes to another list.
    mutating func leave(_ node: Node, to: String?, from: String?, space: Int) {
        let e = elsewhere(from), synced = e?.synced?.addresses ?? [:], sentMore = (e?.lastSent ?? 0) > e?.synced?.modified ?? 0
        let rest = leaveBehind(node, to: to) { synced[$0] != nil || sentMore }
        if from == nil {
            favorites = favorites.compactMap { $0 == node.id ? rest?.id : $0 }
        } else {
            spaces[space].pinned = Self.replacing(node.id, in: spaces[space].pinned, with: rest)
            spaces[space].kept = Self.replacing(node.id, in: spaces[space].kept, with: rest)
        }
        // What was on its way here is now on its way there; back in the list it came from, it's simply there again.
        for id in Self.ids(in: [node]) where tabs[id]?.leaving == nil {
            let url = tabs[id]?.pinnedURL ?? tabs[id]?.url ?? ""
            let older = leaving.filter { $0.url == url && $0.to?.lowercased() == from?.lowercased() && ($0.to == nil) == (from == nil) }
            func isHome(_ x: TabID) -> Bool {
                guard let to else { return favorites.contains(x) }
                return sharedSpace(named: to).map { Self.ids(in: spaces[$0].pinned + spaces[$0].kept).contains(x) } ?? false
            }
            let back = older.first { isHome($0.id) }
            if let back { takeOut(back.id) }
            // Once none shows here any more, all that came here go along; else one of them stays with the one that does.
            let stays = count(url, in: from, shown: true) ?? 0 > 0
            for x in (stays ? Array(older.prefix(back == nil ? 1 : 0)) : older) where x.id != back?.id { tabs[x.id]?.leaving?.to = to }
        }
    }

    static func replacing(_ id: TabID, in nodes: [Node], with other: Node?) -> [Node] {
        nodes.compactMap { n in
            if n.id == id { return other }
            guard case .folder(let f, let name, let open, let c) = n else { return n }
            return .folder(id: f, name: name, open: open, children: replacing(id, in: c, with: other))
        }
    }

    /// Takes one that was leaving out of its list, with the folders that went along.
    private mutating func takeOut(_ id: TabID) {
        let folders = tabs[id]?.leaving?.folders ?? 0
        func cut(_ nodes: [Node]) -> (nodes: [Node], more: Int?) {
            var out: [Node] = [], more: Int?
            for n in nodes {
                if n.id == id { more = folders } else if case .folder(let f, let name, let open, let c) = n {
                    let inside = cut(c)
                    if let m = inside.more {
                        more = max(0, m - 1)
                        if m > 0, inside.nodes.isEmpty { continue }
                        out.append(.folder(id: f, name: name, open: open, children: inside.nodes))
                    } else {
                        out.append(n)
                    }
                } else {
                    out.append(n)
                }
            }
            return (out, more)
        }
        favorites.removeAll { $0 == id }
        for i in spaces.indices { (spaces[i].pinned, spaces[i].kept) = (cut(spaces[i].pinned).nodes, cut(spaces[i].kept).nodes) }
        tabs[id] = nil
    }

    /// Notes when each computer last wrote. One whose file is missing, or can't be opened, may still have lists of its own.
    mutating func hear(_ computers: [DeviceTabs]) {
        for d in computers { heard[d.id] = d.updated }
        let last = heard.values.max() ?? 0
        heard = heard.filter { $0.value >= last - Self.patience }
    }

    /// The computers to wait for; nil while the file of one is missing.
    private func awake(_ computers: [DeviceTabs]) -> [DeviceTabs]? {
        let there = computers.filter { heard[$0.id] != nil }
        return there.count == heard.count ? there : nil
    }

    private static func count(_ url: String, on d: DeviceTabs, in list: String?) -> Int {
        let s = d.spaces.first { $0.name.lowercased() == list?.lowercased() }
        return SavedCopy(pinned: list == nil ? d.favorites : s?.tree ?? [], kept: s?.kept ?? []).addresses[url] ?? 0
    }

    private static func number(of list: String?, on d: DeviceTabs) -> Int? {
        guard let list else { return d.favorites_modified }
        return d.spaces.first { $0.name.lowercased() == list.lowercased() }?.modified
    }

    /// Before a sync: what you removed from the list it went to goes from the old one too.
    mutating func dropRemovedMoves() {
        for l in leaving where count(l.url, in: l.to, shown: true) == 0 { takeOut(l.id) }
        moved = moved.filter { count($0.url, in: $0.to) ?? 0 > 0 }
    }

    /// The lists that what's gone from `list`, or went with it, had just left.
    func oldPlaces(outOf list: String?) -> [(space: String?, list: SavedCopy)] {
        moved.filter { $0.to?.lowercased() == list?.lowercased() }.map { ($0.from, SavedCopy(kept: [.tab(title: "", url: $0.url, customTitle: nil)])) }
    }

    /// After a sync: forgets the moves that every computer has heard of. That the tab isn't in a computer's old list only
    /// counts once that list is as new as the phone's without it: a version with the tab may have got there before.
    mutating func settleMoves(_ computers: [DeviceTabs]) {
        let awake = awake(computers)
        moved = moved.filter { m in
            count(m.url, in: m.to) ?? 0 > 0
                && !(awake?.allSatisfy {
                    Self.count(m.url, on: $0, in: m.to) > 0 && Self.count(m.url, on: $0, in: m.from) <= count(m.url, in: m.from) ?? 0
                        && Self.number(of: m.from, on: $0) ?? .max >= m.out ?? .max
                } ?? false)
        }
    }

    mutating func numberMoves() {
        for i in moved.indices where moved[i].out == nil {
            moved[i].out = moved[i].from.map { sharedSpace(named: $0).map { spaces[$0].pinnedModified } ?? 0 } ?? favoritesModified
        }
    }

    /// After a sync: where a computer took it out of the new list, the one in the old list is the tab again. Where every
    /// computer has it in the new list, it leaves the old one.
    mutating func finishMoves(_ computers: [DeviceTabs]) {
        let awake = awake(computers)
        for l in leaving {
            guard let n = count(l.url, in: l.to), count(l.url, in: l.to, shown: true) ?? 0 > 0, let e = elsewhere(l.to) else {
                tabs[l.id]?.leaving = nil
                continue
            }
            // A computer may have deleted that space since it was seen to have the tab there, or be about to.
            guard let awake, awake.allSatisfy({ e.seen[$0.id]?[l.url] ?? 0 >= n && Self.count(l.url, on: $0, in: l.to) >= n }),
                  l.to.flatMap({ sharedSpace(named: $0) }).map({ spaces[$0].inSettings != false }) ?? true else { continue }
            moved.append(Moved(url: l.url, from: place(of: l.id).flatMap { $0.section == .favorites ? nil : spaces[$0.space].name }, to: l.to))
            takeOut(l.id)
        }
    }
}
