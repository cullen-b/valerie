import Foundation

/// A pinned and kept tree as it was at one moment, to tell later what changed here and what changed elsewhere.
public struct SavedCopy: Codable, Sendable, Equatable {
    public var pinned: [SyncNode] = []
    public var kept: [SyncNode] = []
    public var modified = 0
    /// When this phone first sent it, by the clock.
    public var at: Int?

    var isEmpty: Bool { pinned.isEmpty && kept.isEmpty }
    var hash: String { BrowserState.treeHash(pinned + [.folder(name: "\u{1}kept", children: kept)]) }
}

/// Tabs and folders by what they are instead of where they are, so a change can be repeated on another tree.
struct Outline {
    /// The same address or folder name can be there more than once: the number tells them apart.
    enum Key: Hashable { case pinned, kept, tab(String, Int), folder(String, Int) }

    private(set) var children: [Key: [Key]] = [.pinned: [], .kept: []]
    private(set) var parent: [Key: Key] = [:]
    private var titles: [Key: (title: String, custom: String?)] = [:]
    private var tabsSeen: [String: Int] = [:], foldersSeen: [String: Int] = [:]

    init(_ copy: SavedCopy) {
        add(copy.pinned, to: .pinned)
        add(copy.kept, to: .kept)
    }

    private mutating func add(_ nodes: [SyncNode], to p: Key) {
        for n in nodes {
            let k: Key
            switch n {
            case .tab(let title, let url, let custom):
                tabsSeen[url, default: 0] += 1
                k = .tab(url, tabsSeen[url]!)
                titles[k] = (title, custom)
            case .folder(let name, _):
                foldersSeen[name, default: 0] += 1
                k = .folder(name, foldersSeen[name]!)
                children[k] = []
            }
            parent[k] = p
            children[p]!.append(k)
            if case .folder(_, let inside) = n { add(inside, to: k) }
        }
    }

    private func nodes(in p: Key) -> [SyncNode] {
        children[p]!.map { k in
            switch k {
            case .folder(let name, _): .folder(name: name, children: nodes(in: k))
            case .tab(let url, _): .tab(title: titles[k]?.title ?? "", url: url, customTitle: titles[k]?.custom)
            case .pinned, .kept: .folder(name: "", children: [])
            }
        }
    }

    private mutating func detach(_ k: Key) {
        if let p = parent.removeValue(forKey: k) { children[p]!.removeAll { $0 == k } }
    }

    private func isInside(_ k: Key, _ folder: Key) -> Bool {
        var at: Key? = k
        while let here = at {
            if here == folder { return true }
            at = parent[here]
        }
        return false
    }

    /// Puts `siblings[i]` where it is in `new`: after the neighbour before it, in the nearest folder that still exists.
    private mutating func put(_ siblings: [Key], _ i: Int, in p: Key, from new: Outline) {
        let k = siblings[i]
        var target = p
        while children[target] == nil, let up = new.parent[target] { target = up }
        guard children[target] != nil, !isInside(target, k) else { return }
        detach(k)
        parent[k] = target
        if case .folder = k, children[k] == nil { children[k] = [] }
        let list = children[target]!
        let before = siblings[..<i].reversed().lazy.compactMap { list.firstIndex(of: $0) }.first
        let after = siblings[(i + 1)...].lazy.compactMap { list.firstIndex(of: $0) }.first
        children[target]!.insert(k, at: before.map { $0 + 1 } ?? after ?? list.count)
    }

    /// What changed from `base` to `mine`, done again on `theirs`. Only something that `base` had and `mine` doesn't is
    /// ever taken away, so everything that's new in `theirs` stays.
    static func replay(_ mine: SavedCopy, since base: SavedCopy, onto theirs: SavedCopy) -> SavedCopy {
        let old = Outline(base), new = Outline(mine)
        var out = Outline(theirs)
        func visit(_ p: Key) {
            let siblings = new.children[p]!
            let still = stayed(siblings.filter { old.parent[$0] == p }, old.children[p] ?? [])
            for (i, k) in siblings.enumerated() {
                let known = old.parent[k] != nil, there = out.parent[k] != nil
                if known ? there && !still.contains(k) : !there {
                    out.put(siblings, i, in: p, from: new)
                    if !known { out.titles[k] = new.titles[k] }
                }
                let name = new.titles[k]?.custom
                if known, there, name != old.titles[k]?.custom { out.titles[k]?.custom = name }
                if case .folder = k { visit(k) }
            }
        }
        visit(.pinned)
        visit(.kept)
        var gone = old.parent.keys.filter { new.parent[$0] == nil && out.parent[$0] != nil }
        for k in gone { if case .tab = k { out.detach(k) } }
        // A folder you removed goes once nothing from elsewhere is left in it.
        while let k = gone.first(where: { out.parent[$0] != nil && out.children[$0]?.isEmpty == true }) {
            out.detach(k)
            gone.removeAll { $0 == k }
        }
        return SavedCopy(pinned: out.nodes(in: .pinned), kept: out.nodes(in: .kept), modified: theirs.modified)
    }

    /// The most items that kept their order between two lists; the others are the ones that were moved.
    private static func stayed(_ now: [Key], _ before: [Key]) -> Set<Key> {
        let at = Dictionary(uniqueKeysWithValues: before.enumerated().map { ($1, $0) })
        let places = now.map { at[$0]! }
        var length = [Int](repeating: 1, count: now.count), from = [Int?](repeating: nil, count: now.count)
        for i in now.indices { for j in 0..<i where places[j] < places[i] && length[j] + 1 > length[i] { (length[i], from[i]) = (length[j] + 1, j) } }
        var out = Set<Key>(), i = length.indices.max { length[$0] < length[$1] }
        while let here = i {
            out.insert(now[here])
            i = from[here]
        }
        return out
    }
}
