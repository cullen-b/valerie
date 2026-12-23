import Foundation

/// A pinned and kept tree as it was at one moment, to tell later what changed here and what changed elsewhere.
public struct SavedCopy: Codable, Sendable, Equatable {
    public var pinned: [SyncNode] = []
    public var kept: [SyncNode] = []
    public var modified = 0

    init(pinned: [SyncNode] = [], kept: [SyncNode] = [], modified: Int = 0) { (self.pinned, self.kept, self.modified) = (pinned, kept, modified) }

    init(_ s: SyncedSpace) { self.init(pinned: s.tree, kept: s.kept, modified: s.theirs ?? s.modified) }

    var isEmpty: Bool { pinned.isEmpty && kept.isEmpty }
    var hash: String { BrowserState.treeHash(pinned + [.folder(name: "\u{1}kept", children: kept)]) }

    /// How often each address is in it.
    var addresses: [String: Int] {
        func count(_ nodes: [SyncNode], _ out: inout [String: Int]) {
            for n in nodes {
                switch n {
                case .tab(_, let url, _): out[url, default: 0] += 1
                case .folder(_, let inside): count(inside, &out)
                }
            }
        }
        var out: [String: Int] = [:]
        count(pinned + kept, &out)
        return out
    }

    /// Only so many of each address. A folder that lost one goes too, unless it's among `folders`, and leaves the rest.
    func keeping(_ limit: [String: Int], folders: Set<String>) -> SavedCopy {
        var met: [String: Int] = [:]
        func cut(_ nodes: [SyncNode]) -> (nodes: [SyncNode], lost: Bool) {
            var out: [SyncNode] = [], lost = false
            for n in nodes {
                switch n {
                case .tab(_, let url, _):
                    met[url, default: 0] += 1
                    if met[url]! <= limit[url] ?? 0 { out.append(n) } else { lost = true }
                case .folder(let name, let inside):
                    let c = cut(inside)
                    if c.lost, !folders.contains(name) { out += c.nodes } else { out.append(.folder(name: name, children: c.nodes)) }
                    lost = lost || c.lost
                }
            }
            return (out, lost)
        }
        return SavedCopy(pinned: cut(pinned).nodes, kept: cut(kept).nodes, modified: modified)
    }

    func renamingFolder(_ old: String, to new: String) -> SavedCopy {
        func change(_ nodes: [SyncNode]) -> [SyncNode] {
            nodes.map { n in
                guard case .folder(let name, let inside) = n else { return n }
                return .folder(name: name == old ? new : name, children: change(inside))
            }
        }
        return SavedCopy(pinned: change(pinned), kept: change(kept), modified: modified)
    }
}

/// What this phone knows about one list (a space's, or the favorites) on your other devices.
public struct Elsewhere: Codable, Sendable, Equatable {
    /// The newest copy at the last sync. Where this phone's list differs from it, an edit made here is still on its way.
    public var synced: SavedCopy?
    /// The copies that this phone sent and may still get back from another device, by number.
    public var sent: [Int: String] = [:]
    /// Which tabs each device had while this phone had them too, by address. A tab that this phone takes out leaves it.
    public var seen: [String: [String: Int]] = [:]
    /// The number this phone's list had when `synced` came in; what it sent with a lower one was made from an older copy.
    public var from = 0
    /// How many of each address in `synced` this phone took out and has sent its list without.
    public var delivered: [String: Int] = [:]
    /// What it sent without a number, because it had seen no other device's copy: the one that's there, and later ones that
    /// may be there by now.
    public var untimed: [String] = []
    /// What each computer last had of a space's list.
    var shown: [String: Shown] = [:]
    /// Lists up to here keep their real number when they go up as they were: older versions count in steps of one, and on another phone
    /// they'd take a lower number for an older list.
    var closeUpTo = 0

    enum CodingKeys: CodingKey { case synced, sent, seen, from, delivered, untimed, shown, closeUpTo }
    public init() {}

    /// How far apart this phone's numbers are. The one between is for a list that went up as it was (`tookBack`).
    static let step = 2

    var lastSent: Int { sent.keys.max() ?? 0 }

    mutating func sending(_ copy: SavedCopy) {
        if copy.modified > 0 { sent[copy.modified] = copy.hash } else if !untimed.contains(copy.hash) { untimed.append(copy.hash) }
        let last = lastSent
        sent = sent.filter { $0.key >= synced?.modified ?? 0 || $0.key == last }
    }

    /// Nothing to compare with from here on. The last number stays taken, because a device may hold an older list under it.
    mutating func forget(above number: Int = 0) {
        let last = max(lastSent, number), before = (untimed, closeUpTo)
        self = Elsewhere()
        (untimed, closeUpTo) = before
        reserve(last)
    }

    /// Whether this list from the phone's own file is one that this phone doesn't remember sending: it has a higher number,
    /// or the same one as another list that it was about to send before it was restored. One without a number can only be told by
    /// its content.
    func isUnknown(_ copy: SavedCopy) -> Bool {
        if copy.modified == 0 { return !copy.isEmpty && !untimed.contains(copy.hash) }
        return copy.modified > lastSent || sent[copy.modified].map { !$0.isEmpty && $0 != copy.hash } ?? false
    }

    /// `mine` after what's `there` in the phone's own file, for one that this phone doesn't remember sending. It becomes this phone's
    /// own edit again, of `others`, if that was there before it or is the same. What's only in `mine` is added (with `own`); a
    /// removal isn't done again, because everything that this phone remembers is older than the file.
    /// A file that's `later` than all this phone remembers, with a lower number, has a space that was deleted and made again since.
    mutating func recall(_ there: SavedCopy, to mine: SavedCopy, own: Bool, _ others: SavedCopy?, later: Bool = false) -> SavedCopy? {
        let restarted = later && there.modified > 0 && there.modified < lastSent && sent[there.modified] != there.hash
        guard restarted || isUnknown(there) else { return nil }
        let have = mine.addresses
        let base = synced.map { s in s.keeping(s.addresses.reduce(into: [:]) { $0[$1.key] = min($1.value, have[$1.key] ?? 0) }, folders: Outline(mine).folderNames) }
        var new = own ? Outline.replay(mine, since: base ?? SavedCopy(), onto: there) : there
        new.modified = there.modified > 0 && new.hash == there.hash ? there.modified : max(synced?.modified ?? 0, lastSent, there.modified) + Self.step
        if let others, others.modified < there.modified || others.modified == there.modified && others.hash == there.hash,
           others.modified > synced?.modified ?? -1 { take(others, from: there.modified) }
        seen = [:]
        return new
    }

    private mutating func reserve(_ number: Int) { if number > lastSent { sent[number] = "" } }

    /// The newest copy is now `copy`, and this phone's list made from it has the number `modified`.
    mutating func take(_ copy: SavedCopy, from modified: Int) { (synced, from, delivered) = (copy, modified, [:]) }

    /// This phone's list went up as `copy`. A removal in it was said once, and isn't repeated after that: a newer list that
    /// still has the tab may come from someone who saved it again. When more went up than this phone remembers doing, it's
    /// back from an old backup, and every removal it knows of is an old one.
    mutating func uploaded(_ copy: SavedCopy, mine: SavedCopy) {
        let unknown = isUnknown(copy)
        reserve(copy.modified)
        untimed = copy.modified == 0 ? [copy.hash] : []
        guard let synced, copy.modified > synced.modified, copy.modified >= from else { return }
        let has = unknown ? [:] : copy.addresses, have = mine.addresses
        for (url, n) in synced.addresses {
            let out = n - max(has[url] ?? 0, have[url] ?? 0)
            if out > 0 { delivered[url] = max(out, delivered[url] ?? 0) }
        }
    }

    /// The last copy, without the tabs that `best` lacks although nobody removed them as far as this phone can tell. Those
    /// count as added here, so they're added again. A device can only have removed what it was seen to have; one that
    /// was asleep when the tab was saved never had it, and its newer list says nothing about it. Tabs whose removal was
    /// delivered are left out too, so that they come back with a newer list that has them.
    func agreed(with best: SavedCopy, _ copies: [DeviceCopy]) -> SavedCopy {
        guard let synced else { return SavedCopy() }
        let news = copies.filter { $0.list.modified > synced.modified }.map { (had: seen[$0.device] ?? [:], has: $0.list.addresses) }
        let there = best.addresses
        var keep = synced.addresses
        for (url, n) in keep where there[url] ?? 0 < n {
            let removed = news.filter { $0.has[url] ?? 0 < n }.map { ($0.had[url] ?? 0) - ($0.has[url] ?? 0) }.min() ?? 0
            keep[url] = min(n, (there[url] ?? 0) + max(0, removed))
        }
        for (url, out) in delivered { if let n = synced.addresses[url] { keep[url] = min(keep[url] ?? 0, n - out) } }
        return keep == synced.addresses ? synced : synced.keeping(keep, folders: Outline(best).folderNames)
    }

    /// Notes what each device has of `mine`. One with a lower number than `upTo`, the newest list there or sent from here, may
    /// have taken another list since or be about to, so what its file says proves nothing new. Where another device has a newer
    /// one than `c`, that may be a list that never had the tab, and then what was known of `c` proves nothing either. Where only
    /// this phone has, what it sent has the tab too.
    mutating func notice(_ copies: [DeviceCopy], mine: SavedCopy, upTo: Int) {
        let have = mine.addresses, newest = copies.map(\.list.modified).max() ?? 0
        for c in copies {
            let has = Self.both(c.list.addresses, have)
            seen[c.device] = c.list.modified >= upTo ? has : c.list.modified < newest ? [:] : Self.both(has, seen[c.device] ?? [:])
        }
    }

    /// What's in `mine` and not in the newest copy goes out again, and until a device shows it, every device may be about to
    /// take that newest copy over. So whoever had the tab before can't be taken to have removed it.
    mutating func addedAgain(_ mine: SavedCopy, to best: SavedCopy) {
        let there = best.addresses
        let more = mine.addresses.filter { $0.value > there[$0.key] ?? 0 }
        guard !more.isEmpty else { return }
        seen = seen.mapValues { had in had.reduce(into: [:]) { out, x in out[x.key] = more[x.key] == nil ? x.value : min(x.value, there[x.key] ?? 0) } }
    }

    /// What this phone took out was never seen, so adding it again can't be mistaken for something a device removed.
    mutating func keepSeen(in mine: SavedCopy) {
        let have = mine.addresses
        seen = seen.mapValues { Self.both($0, have) }
    }

    private static func both(_ a: [String: Int], _ b: [String: Int]) -> [String: Int] {
        a.reduce(into: [:]) { out, x in if let n = b[x.key] { out[x.key] = min(x.value, n) } }
    }
}

struct Shown: Codable, Sendable, Equatable {
    var modified: Int, hash: String
    /// Whether it has two spaces with this name, in different case. They're one list here, which is neither of those.
    var twice: Bool?
    init(_ copy: SavedCopy, twice: Bool = false) { (modified, hash, self.twice) = (copy.modified, copy.hash, twice ? true : nil) }
}

extension Elsewhere {
    /// Whether a computer took this list from the phone's file although it had it before: its own was an old one from a backup, or gone, or
    /// another space's that has the name now.
    func tookBack(_ copy: SavedCopy) -> Bool { synced.map { copy.modified == $0.modified - 1 && copy.hash == $0.hash } ?? false }

    /// Whether this phone sent this list, under its number or one below it.
    func isFromHere(_ copy: SavedCopy) -> Bool { [copy.modified, copy.modified + 1].contains { sent[$0] == copy.hash } }

    /// Whether a computer that shows `copy` now has another space under this name, or is back from a backup: its numbers only go up,
    /// and a list that changed has a new one.
    func isOther(_ copy: SavedCopy, on device: String) -> Bool {
        guard let was = shown[device], !tookBack(copy) else { return false }
        return copy.modified < was.modified || copy.modified > 0 && copy.modified == was.modified && copy.hash != was.hash
    }

    /// Forgets what was there if the newest list is another space's that has the name now, or an old one from a backup. There's nothing
    /// to compare it with, so the two join. That computer may still take what this phone sent over it.
    mutating func startAgain(with copies: [DeviceCopy], newest: SavedCopy) {
        guard let number = synced?.modified,
              copies.contains(where: { $0.list == newest && isOther(newest, on: $0.device) }) else { return }
        let before = sent
        forget(above: number)
        sent.merge(before) { $1 }
    }
}

/// One device's copy of a list.
struct DeviceCopy {
    var device: String
    var list: SavedCopy
}

extension DeviceTabs {
    /// What this device has saved in a space. A computer can have two whose names differ only in case, if someone changed the name
    /// in the settings file by hand. It puts what others send under either name into the first, so here they are one list.
    func list(named name: String) -> SavedCopy? {
        let all = spaces.filter { BrowserState.sameName($0.name, name) }.map { SavedCopy($0) }
        guard var out = all.first else { return nil }
        for x in all.dropFirst() {
            let number = max(out.modified, x.modified)
            if !x.isEmpty { out = Outline.replay(x, since: SavedCopy(), onto: out) }
            out.modified = number
        }
        return out
    }
}

/// Tabs and folders by what they are instead of where they are, so a change can be repeated on another tree.
struct Outline {
    /// The same address or folder name can be there more than once: the number tells them apart.
    enum Key: Hashable { case pinned, kept, tab(String, Int), folder(String, Int) }

    private(set) var children: [Key: [Key]] = [.pinned: [], .kept: []]
    private(set) var parent: [Key: Key] = [:]
    private var titles: [Key: (title: String, custom: String?)] = [:]
    private var tabsSeen: [String: Int] = [:], foldersSeen: [String: Int] = [:]

    var folderNames: Set<String> { Set(foldersSeen.keys) }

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
        // Only looked for without one before it: in a big new folder nothing after it is there yet, which takes long to find out.
        children[target]!.insert(k, at: before.map { $0 + 1 } ?? siblings[(i + 1)...].lazy.compactMap { list.firstIndex(of: $0) }.first ?? list.count)
    }

    /// Folders of `a` that are gone in `b`, where a new one holds at least half of what was in them.
    private static func renamed(_ a: SavedCopy, _ b: SavedCopy) -> [(old: String, new: String)] {
        let x = Outline(a), y = Outline(b)
        let fresh = y.foldersSeen.filter { $0.value == 1 && x.foldersSeen[$0.key] == nil }.keys.sorted()
        return x.foldersSeen.filter { $0.value == 1 && y.foldersSeen[$0.key] == nil }.keys.sorted().compactMap { old in
            let was = Set(x.children[.folder(old, 1)]!)
            func shared(_ name: String) -> Int { was.intersection(y.children[.folder(name, 1)]!).count }
            guard let new = fresh.max(by: { shared($0) < shared($1) }), shared(new) > 0, shared(new) * 2 >= was.count else { return nil }
            return (old, new)
        }
    }

    /// What changed from `base` to `mine`, done again on `theirs`. Only something that `base` had and `mine` doesn't is
    /// ever taken away, so everything that's new in `theirs` stays.
    static func replay(_ mine: SavedCopy, since base: SavedCopy, onto theirs: SavedCopy) -> SavedCopy {
        var (base, mine, theirs) = (base, mine, theirs)
        func has(_ c: SavedCopy, _ name: String) -> Bool { Outline(c).folderNames.contains(name) }
        // A folder renamed on one side is the same folder on the other, with whatever was put in it there.
        for r in renamed(base, theirs) where has(mine, r.old) && !has(mine, r.new) {
            (base, mine) = (base.renamingFolder(r.old, to: r.new), mine.renamingFolder(r.old, to: r.new))
        }
        for r in renamed(base, mine) where has(theirs, r.old) && !has(theirs, r.new) {
            (base, theirs) = (base.renamingFolder(r.old, to: r.new), theirs.renamingFolder(r.old, to: r.new))
        }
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
