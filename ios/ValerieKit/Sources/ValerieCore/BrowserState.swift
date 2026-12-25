import Foundation

public typealias TabID = Int

public struct Tab: Codable, Sendable, Equatable, Identifiable {
    public var id: TabID
    public var url: String
    public var title = ""
    public var customTitle: String?
    /// Where a pinned or kept tab "lives" even after you browse away inside it; this is what syncs.
    public var pinnedURL: String?
    public var lastActive = 0
    public var desktopSite = false
    /// You asked for the phone's version on an open iPhone Duo, where sites otherwise load as on a computer; nil = no.
    public var mobileSite: Bool?
    /// Set on what's only left in a list until the other devices have it in the one it moved to.
    public var leaving: Leaving?

    enum CodingKeys: CodingKey { case id, url, title, customTitle, pinnedURL, lastActive, desktopSite, mobileSite, leaving }

    public init(id: TabID, url: String, title: String = "", lastActive: Int = 0) {
        (self.id, self.url, self.title, self.lastActive) = (id, url, title, lastActive)
    }

    public var displayTitle: String {
        if let c = customTitle, !c.isEmpty { return c }
        if !title.isEmpty { return title }
        let site = Routing.site(url)
        return site.isEmpty ? url : site
    }
}

public indirect enum Node: Codable, Sendable, Equatable, Identifiable {
    case tab(TabID)
    case folder(id: TabID, name: String, open: Bool, children: [Node])

    public var id: TabID {
        switch self { case .tab(let id): id; case .folder(let id, _, _, _): id }
    }
}

public enum TabPlace: String, Codable, Sendable { case favorites, pinned, kept, today }

public struct Space: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable { case shared, mobile, `private` }
    public var name: String
    public var kind = Kind.shared
    public var pinned: [Node] = []
    public var kept: [Node] = []
    public var today: [TabID] = []
    public var active: TabID?
    /// Tabs shown side by side, left to right, as on the desktop.
    public var splits: [[TabID]] = []
    /// The number of the last edit of the pinned and kept trees (0 = never edited, so it never overrides another device).
    public var pinnedModified = 0
    public var pinnedHash: String?
    public var elsewhere = Elsewhere()
    /// Whether the settings name it; false = they did once, nil = they never have (a computer made it without them).
    public var inSettings: Bool?
    /// You want to be asked who you are before this phone shows it; nil = no.
    public var locked: Bool?

    public init(name: String, kind: Kind = .shared) { (self.name, self.kind) = (name, kind) }

    var isEmpty: Bool { pinned.isEmpty && kept.isEmpty && today.isEmpty }

    enum CodingKeys: CodingKey { case name, kind, pinned, kept, today, active, splits, pinnedModified, pinnedHash, elsewhere, inSettings, locked }
}

public struct ClosedTab: Codable, Sendable, Equatable, Identifiable {
    public var id: TabID { tab.id }
    public var tab: Tab
    public var space: String
    public var closedAt: Int

    enum CodingKeys: CodingKey { case tab, space, closedAt }
}

/// Everything the phone remembers about its tabs. A plain value: merging and saving can happen anywhere.
public struct BrowserState: Codable, Sendable, Equatable {
    public var tabs: [TabID: Tab] = [:]
    public var spaces: [Space] = []
    public var activeSpace = 0
    public var nextID = 0
    public var favorites: [TabID] = []
    public var favoritesModified = 0
    public var favoritesHash: String?
    public var favoritesElsewhere = Elsewhere()
    /// The repo that the copies in `elsewhere` came from; another repo starts without them.
    public var syncedWith: String?
    var moved: [Moved] = []
    /// When each computer last wrote its file, by its own clock, without those that have been silent for long.
    var heard: [String: Int] = [:]
    /// The time in the last file that was about to go up. A later one there means that this phone is back from a backup.
    var sentAt: Int?
    /// Closed and archived tabs, newest first.
    public var closed: [ClosedTab] = []
    /// The order you dragged the spaces into on this device, by name. Empty = the order in the settings.
    public var order: [String] = []
    /// The Mobile space while `mobile.space.enabled` is off, so turning it back on brings its sites back.
    public var hiddenMobile: Space?
    /// Tabs sent to other devices, and which ones came from them.
    public var mail = Mail()
    /// The file it was read from has no `mail` (`recoverMail`). Never saved.
    var mailMissing = false

    enum CodingKeys: CodingKey {
        case tabs, spaces, activeSpace, nextID, favorites, favoritesModified, favoritesHash, favoritesElsewhere, syncedWith, moved, heard, sentAt, closed, order, hiddenMobile, mail
    }

    public init() {}

    public static func now() -> Int { Int(Date().timeIntervalSince1970) }

    public mutating func newID() -> TabID {
        nextID += 1
        return nextID
    }

    public static func ids(in nodes: [Node], onlyOpen: Bool = false) -> [TabID] {
        nodes.flatMap { n -> [TabID] in
            switch n {
            case .tab(let id): [id]
            case .folder(_, _, let open, let children): onlyOpen && !open ? [] : ids(in: children, onlyOpen: onlyOpen)
            }
        }
    }

    // MARK: spaces

    /// The configured spaces in their order (`reconcile_spaces`), then spaces with tabs that the settings no longer
    /// name, plus the phone-only Mobile space.
    public mutating func reconcile(with config: AppConfig) {
        let active = spaces.indices.contains(activeSpace) ? spaces[activeSpace] : nil
        var old = spaces, out: [Space] = [], new: [Int] = []
        for sc in config.spaces where !out.contains(where: { Self.sameName($0.name, sc.name) }) {
            var all = old.filter { $0.kind == .shared && Self.sameName($0.name, sc.name) }
            old.removeAll { $0.kind == .shared && Self.sameName($0.name, sc.name) }
            if all.isEmpty { new.append(out.count) }
            var s = all.isEmpty ? Space(name: sc.name) : all.removeFirst()
            for x in all { (s, s.locked) = (joined(s, x), s.locked ?? x.locked) }
            (s.name, s.inSettings) = (sc.name, true)
            out.append(s)
        }
        // A computer that renamed a locked space shows here as one gone and one new, so the new one is locked too.
        if old.contains(where: { $0.kind == .shared && $0.locked == true && $0.inSettings == true }) { for i in new { out[i].locked = true } }
        // One that only a computer has waits here until that has heard that it's empty.
        func waits(_ s: Space) -> Bool { s.inSettings == nil && s.elsewhere.synced.map { s.pinnedModified > $0.modified } == true }
        out += old.filter { $0.kind == .shared && (!$0.isEmpty || waits($0)) }.map { s in
            var s = s
            if s.inSettings == true { s.inSettings = false }
            return s
        }
        let mobile = old.first { $0.kind == .mobile } ?? hiddenMobile
        hiddenMobile = nil
        if config.mobile.spaceEnabled {
            var m = mobile ?? newMobileSpace(config)
            m.name = config.mobile.spaceName
            out.insert(m, at: config.mobile.spacePosition == .first ? 0 : out.count)
        } else {
            hiddenMobile = mobile
        }
        order = Self.once(order)
        out = arranged(out) + old.filter { $0.kind == .private }
        spaces = out
        activeSpace = active.flatMap { a in out.firstIndex { $0.kind == a.kind && ($0.kind != .shared || Self.sameName($0.name, a.name)) } } ?? 0
        dropUnusedTabs()
    }

    /// Your own order first; a space it doesn't know comes after the one it follows in the settings.
    private func arranged(_ list: [Space]) -> [Space] {
        guard !order.isEmpty else { return list }
        var out: [Int] = []
        for n in order { if let i = list.indices.first(where: { !out.contains($0) && Self.sameName(list[$0].name, n) }) { out.append(i) } }
        for i in list.indices where !out.contains(i) { out.insert(i, at: out.firstIndex(of: i - 1).map { $0 + 1 } ?? 0) }
        return out.map { list[$0] }
    }

    /// Puts a space somewhere else in the row. The settings file isn't touched, so this is for this device only.
    public mutating func moveSpace(from a: Int, to b: Int) {
        guard spaces.indices.contains(a), spaces.indices.contains(b), a != b, spaces[a].kind != .private, spaces[b].kind != .private else { return }
        let active = spaces[activeSpace].name
        spaces.insert(spaces.remove(at: a), at: b)
        activeSpace = spaces.firstIndex { $0.name == active } ?? 0
        order = Self.once(spaces.filter { $0.kind != .private }.map(\.name))
    }

    private mutating func newMobileSpace(_ config: AppConfig) -> Space {
        var m = Space(name: config.mobile.spaceName, kind: .mobile)
        for site in config.mobile.spaceSites {
            let id = newID()
            tabs[id] = Tab(id: id, url: Routing.resolve(site, searchEngine: config.searchEngine))
            m.pinned.append(.tab(id))
        }
        return m
    }

    mutating func dropUnusedTabs() {
        var live = Set(favorites)
        for s in spaces + [hiddenMobile].compactMap({ $0 }) {
            live.formUnion(Self.ids(in: s.pinned) + Self.ids(in: s.kept) + s.today)
        }
        tabs = tabs.filter { live.contains($0.key) }
    }

    /// Whether a computer takes both for the same space: it ignores the case of A to Z and nothing else (`eq_ignore_ascii_case`).
    static func sameName(_ a: String, _ b: String) -> Bool {
        func key(_ s: String) -> [UInt8] { s.utf8.map { 65...90 ~= $0 ? $0 + 32 : $0 } }
        return key(a) == key(b)
    }

    /// Each name once, in its first place.
    static func once(_ names: [String]) -> [String] {
        names.reduce(into: []) { out, n in if !out.contains(where: { sameName($0, n) }) { out.append(n) } }
    }

    /// The same for a list's name, which is nil for the favorites.
    static func sameList(_ a: String?, _ b: String?) -> Bool {
        if let a, let b { sameName(a, b) } else { a == nil && b == nil }
    }

    /// Spaces the desktop knows, by name ignoring case (`space_index`); the Mobile and private spaces never match.
    public func sharedSpace(named name: String) -> Int? {
        spaces.firstIndex { $0.kind == .shared && Self.sameName($0.name, name) }
    }

    public func place(of id: TabID) -> (space: Int, section: TabPlace)? {
        if favorites.contains(id) { return (activeSpace, .favorites) }
        for (i, s) in spaces.enumerated() {
            if s.today.contains(id) { return (i, .today) }
            if Self.find(id, in: s.pinned) != nil { return (i, .pinned) }
            if Self.find(id, in: s.kept) != nil { return (i, .kept) }
        }
        return nil
    }

    // MARK: tabs

    @discardableResult
    public mutating func open(_ url: String, title: String = "", in space: Int, after opener: TabID? = nil, onTop: Bool = true, activate: Bool = true) -> TabID {
        let id = newID()
        tabs[id] = Tab(id: id, url: url, title: title, lastActive: Self.now())
        let at = opener.flatMap { spaces[space].today.firstIndex(of: $0) }.map { $0 + 1 } ?? (onTop ? 0 : spaces[space].today.count)
        spaces[space].today.insert(id, at: at)
        if activate {
            activeSpace = space
            spaces[space].active = id
        }
        return id
    }

    public mutating func activate(_ id: TabID) {
        guard let p = place(of: id) else { return }
        activeSpace = p.space
        spaces[p.space].active = id
        tabs[id]?.lastActive = Self.now()
    }

    static func removing(_ id: TabID, from nodes: [Node]) -> [Node] {
        nodes.compactMap { n in
            if n.id == id { return nil }
            if case .folder(let f, let name, let open, let children) = n {
                return .folder(id: f, name: name, open: open, children: removing(id, from: children))
            }
            return n
        }
    }

    public static func find(_ id: TabID, in nodes: [Node]) -> Node? {
        for n in nodes {
            if n.id == id { return n }
            if case .folder(_, _, _, let c) = n, let hit = find(id, in: c) { return hit }
        }
        return nil
    }

    static func edit(_ id: TabID, in nodes: [Node], _ change: (Node) -> Node) -> [Node] {
        nodes.map { n in
            if n.id == id { return change(n) }
            if case .folder(let f, let name, let open, let c) = n { return .folder(id: f, name: name, open: open, children: edit(id, in: c, change)) }
            return n
        }
    }

    private mutating func detach(_ id: TabID) {
        favorites.removeAll { $0 == id }
        for i in spaces.indices {
            spaces[i].today.removeAll { $0 == id }
            spaces[i].pinned = Self.removing(id, from: spaces[i].pinned)
            spaces[i].kept = Self.removing(id, from: spaces[i].kept)
        }
    }

    public func isSaved(_ id: TabID) -> Bool {
        favorites.contains(id) || spaces.contains { Self.find(id, in: $0.pinned) ?? Self.find(id, in: $0.kept) != nil }
    }

    /// Takes a tab off the screen: the one used last in Today comes up instead.
    private mutating func leave(_ id: TabID) {
        for i in spaces.indices {
            if spaces[i].active == id {
                let rest = spaces[i].today.filter { $0 != id }
                spaces[i].active = rest.max { (tabs[$0]?.lastActive ?? 0) < (tabs[$1]?.lastActive ?? 0) }
            }
            spaces[i].splits.removeAll { $0.contains(id) }
        }
    }

    /// Closes a tab. As on the desktop, a saved one (pinned, kept or a favorite) stays in its list and goes back to the
    /// address it was saved with (`goesHome`); folders don't close.
    public mutating func close(_ id: TabID, goesHome: Bool = true, homeTitle: String? = nil) {
        guard isSaved(id) else { return remove(id) }
        guard let tab = tabs[id] else { return }
        leave(id)
        if goesHome, let home = tab.pinnedURL, home != tab.url {
            tabs[id]?.url = home
            tabs[id]?.title = homeTitle ?? Routing.site(home)
        }
    }

    /// Takes a tab, or a folder with everything in it, out of its list, on every device. Only for an action that says so.
    /// Tabs can be reopened; private ones are forgotten.
    public mutating func remove(_ id: TabID) {
        let folder = spaces.lazy.compactMap { Self.find(id, in: $0.pinned) ?? Self.find(id, in: $0.kept) }.first
        for t in folder.map({ Self.ids(in: [$0]) }) ?? [id] where tabs[t]?.leaving == nil {
            if let tab = tabs[t], let p = place(of: t), spaces[p.space].kind != .private { remember(tab, space: spaces[p.space].name) }
            leave(t)
        }
        if let folder, let rest = leaveBehind(folder, to: nil, { _ in false }) {
            for i in spaces.indices { (spaces[i].pinned, spaces[i].kept) = (Self.replacing(id, in: spaces[i].pinned, with: rest), Self.replacing(id, in: spaces[i].kept, with: rest)) }
        }
        detach(id)
        dropUnusedTabs()
    }

    /// Takes a folder away and keeps its tabs, at the end of the same list (`delete_folder` on the desktop).
    public mutating func deleteFolder(_ id: TabID) {
        func out(_ nodes: [Node]) -> [Node] {
            guard case .folder(_, _, _, let inside)? = Self.find(id, in: nodes) else { return nodes }
            return Self.removing(id, from: nodes) + inside
        }
        for i in spaces.indices { (spaces[i].pinned, spaces[i].kept) = (out(spaces[i].pinned), out(spaces[i].kept)) }
    }

    mutating func remember(_ tab: Tab, space: String) {
        if tab.url.hasPrefix("http") { putInClosed(tab, space: space) }
    }

    /// A saved tab that went away without you closing it here, with the address it was saved with.
    mutating func rememberSaved(_ tab: Tab, space: String) {
        var tab = tab
        tab.url = tab.pinnedURL ?? tab.url
        putInClosed(tab, space: space)
    }

    private mutating func putInClosed(_ tab: Tab, space: String) {
        closed.removeAll { $0.tab.url == tab.url }
        closed.insert(ClosedTab(tab: tab, space: space, closedAt: Self.now()), at: 0)
        // Room for a few whole spaces: what a deleted space held is only here.
        if closed.count > 2000 { closed.removeLast(closed.count - 2000) }
    }

    @discardableResult
    public mutating func reopenClosed(_ id: TabID? = nil) -> TabID? {
        guard let i = id == nil ? closed.indices.first : closed.firstIndex(where: { $0.id == id }) else { return nil }
        let c = closed.remove(at: i)
        let new = open(c.tab.url, title: c.tab.title, in: home(named: c.space))
        tabs[new]?.customTitle = c.tab.customTitle
        return new
    }

    /// Where a tab of this space comes back. Not in a private one, which forgets its tabs, when the space is gone.
    private func home(named name: String) -> Int {
        let open = { (s: Space) in s.kind != .private }
        return spaces.firstIndex { $0.name == name && open($0) } ?? (open(spaces[activeSpace]) ? activeSpace : spaces.firstIndex(where: open) ?? activeSpace)
    }

    /// What closing all of today's tabs in a space took, and which tab the space showed before and right after.
    public struct Cleared: Sendable, Equatable {
        public var tabs: [Tab]
        var space: String
        var before: TabID?, after: TabID?
    }

    public mutating func clearToday(in i: Int) -> Cleared {
        let gone = spaces[i].today, before = spaces[i].active
        var was = Cleared(tabs: gone.compactMap { tabs[$0] }, space: spaces[i].name, before: before)
        gone.forEach { close($0) }
        was.after = spaces.indices.contains(i) ? spaces[i].active : nil
        return was
    }

    /// Every tab comes back. You see what you saw before, unless you went somewhere else since.
    public mutating func putBack(_ was: Cleared) {
        let onScreen = activeSpace, i = home(named: was.space), now = spaces[i].active
        var new: [TabID: TabID] = [:]
        for t in was.tabs.reversed() {
            // Of tabs with the same address, the closed ones only have one.
            if let id = reopenClosed(t.id) {
                new[t.id] = id
            } else {
                let id = open(t.url, title: t.title, in: i)
                tabs[id]?.customTitle = t.customTitle
                new[t.id] = id
            }
        }
        let untouched = spaces[i].name == was.space && now == was.after
        spaces[i].active = untouched ? was.before.map { new[$0] ?? $0 } : now
        activeSpace = onScreen
    }

    /// A saved tab remembers the address it was saved with.
    mutating func pinAddress(_ id: TabID) {
        guard var tab = tabs[id], tab.pinnedURL == nil else { return }
        tab.pinnedURL = tab.url
        tabs[id] = tab
    }

    /// Moves a tab or folder to a place in a section. `index` counts within the section's top level (or the folder),
    /// after the item has been taken out of its old place. A saved one that goes to a space which computers don't have
    /// (Mobile) is copied there, because moving it would take it off them.
    public mutating func move(_ id: TabID, to section: TabPlace, in space: Int, at index: Int? = nil, folder: TabID? = nil) {
        move(id, to: section, in: space, at: index, folder: folder, node: .tab(id))
    }

    /// `node` is what `id` stands for when it isn't in any list.
    private mutating func move(_ id: TabID, to section: TabPlace, in space: Int, at index: Int?, folder: TabID?, node: Node) {
        guard spaces.indices.contains(space) else { return }
        var id = id, node = node
        for s in spaces { if let n = Self.find(id, in: s.pinned) ?? Self.find(id, in: s.kept) { node = n } }
        // What's only still there for other devices stays there.
        let whole = node
        node = visible([node]).first ?? node
        let copied = copies(id, to: section, in: space)
        if copied {
            node = copy(node)
            id = node.id
        }
        // A sync may have rebuilt the folder since you picked it.
        let folder = folder.flatMap { Self.find($0, in: section == .pinned ? spaces[space].pinned : spaces[space].kept) == nil ? nil : $0 }
        if case .folder = node {
            guard section == .pinned || section == .kept, folder.map({ Self.find($0, in: [node]) == nil }) ?? true else { return }
        }
        let wasActive = spaces.firstIndex { $0.active == id }
        for i in spaces.indices where i != space { spaces[i].splits.removeAll { $0.contains(id) } }
        if !copied, section != .today, let p = place(of: id), p.section != .today, spaces[space].kind == .shared || section == .favorites {
            let from = p.section == .favorites ? nil : spaces[p.space].name, to = section == .favorites ? nil : spaces[space].name
            if from == nil || spaces[p.space].kind == .shared {
                if from != to { leave(whole, to: to, from: from, space: p.space) } else { node = whole }
            }
        }
        detach(id)
        func put<T>(_ x: T, _ list: inout [T]) { list.insert(x, at: min(max(0, index ?? list.count), list.count)) }
        func putNode(_ list: inout [Node]) {
            guard let f = folder else { return put(node, &list) }
            list = Self.edit(f, in: list) { n in
                guard case .folder(let i, let name, let open, var c) = n else { return n }
                put(node, &c)
                return .folder(id: i, name: name, open: open, children: c)
            }
        }
        switch section {
        case .favorites: put(id, &favorites)
        case .today: spaces[space].today.insert(id, at: min(max(0, index ?? 0), spaces[space].today.count))
        case .pinned: putNode(&spaces[space].pinned)
        case .kept: putNode(&spaces[space].kept)
        }
        if section == .today { tabs[id]?.pinnedURL = nil } else { pinAddress(id) }
        if let w = wasActive, w != space, section != .favorites {
            spaces[w].active = nil
        }
    }

    /// Whether moving this there makes a copy and leaves the saved one where it is: computers don't get that space, or have
    /// the list it's in now and don't show that space yet.
    public func copies(_ id: TabID, to section: TabPlace, in space: Int) -> Bool {
        func reachesComputers(_ i: Int) -> Bool { spaces[i].kind == .shared && spaces[i].inSettings != false }
        guard section != .favorites, let p = place(of: id), p.section != .today else { return false }
        let favorite = p.section == .favorites, there = (favorite ? favoritesElsewhere : spaces[p.space].elsewhere).synced != nil
        guard favorite || (p.space != space && reachesComputers(p.space)) else { return false }
        return !reachesComputers(space) || (there && spaces[space].elsewhere.synced == nil)
    }

    /// A saved tab, or a folder with its tabs, as it was and where it was.
    public struct Saved: Sendable {
        public let section: TabPlace
        public let space: String
        let node: Node
        let tabs: [Tab]
        let index: Int
        let folder: TabID?
    }

    /// What `putBack` needs to undo whatever happens to this next; nil when it isn't saved.
    public func saved(_ id: TabID) -> Saved? {
        guard let p = place(of: id), p.section != .today else { return nil }
        var node = Node.tab(id), index = favorites.firstIndex(of: id), folder: TabID?
        if p.section != .favorites, let home = Self.parent(of: id, in: p.section == .pinned ? spaces[p.space].pinned : spaces[p.space].kept) {
            index = home.children.firstIndex { $0.id == id }
            folder = home.folder
            node = visible([home.children[index!]]).first ?? node
        }
        return index.map { Saved(section: p.section, space: spaces[p.space].name, node: node, tabs: Self.ids(in: [node]).compactMap { tabs[$0] }, index: $0, folder: folder) }
    }

    /// Undoes a removal, or a move to Today: the same tabs, saved with the same addresses, in the same place.
    public mutating func putBack(_ was: Saved) {
        guard let space = spaces.firstIndex(where: { $0.name == was.space && $0.kind != .private }) ?? (was.section == .favorites ? activeSpace : nil) else { return }
        for old in was.tabs {
            if tabs[old.id] == nil { tabs[old.id] = old } else { tabs[old.id]?.pinnedURL = old.pinnedURL }
            closed.removeAll { $0.id == old.id }
        }
        move(was.node.id, to: was.section, in: space, at: was.index, folder: was.folder, node: was.node)
    }

    private mutating func copy(_ n: Node) -> Node {
        let new = newID()
        switch n {
        case .tab(let old):
            guard let t = tabs[old] else { return .tab(new) }
            tabs[new] = Tab(id: new, url: t.pinnedURL ?? t.url, title: t.title, lastActive: Self.now())
            tabs[new]?.customTitle = t.customTitle
            return .tab(new)
        case .folder(_, let name, let open, let children):
            return .folder(id: new, name: name, open: open, children: children.map { copy($0) })
        }
    }

    /// Puts a tab on one side of the active one. Dropped on a page that's already in a pair, it takes that page's place. A
    /// saved tab from another space stays there and a copy opens here (the desktop's `split_copies_pinned`).
    public mutating func place(_ id: TabID, leading: Bool) {
        var id = id
        guard tabs[id] != nil, let a = spaces[activeSpace].active else { return }
        let pair = split(containing: a) ?? [a]
        var stays = leading ? pair.last! : pair.first!
        if stays == id { stays = leading ? pair.first! : pair.last! }
        guard stays != id else { return }
        id = bring(id)
        if leading { makeSplit(id, stays) } else { makeSplit(stays, id) }
        activate(id)
    }

    /// Has a tab from another space in this one: one from its Today moves, and a saved one stays and opens as a new tab, which this returns.
    public mutating func bring(_ id: TabID) -> TabID {
        guard let t = tabs[id], let p = place(of: id), p.section != .favorites, p.space != activeSpace else { return id }
        if p.section == .today {
            move(id, to: .today, in: activeSpace)
            return id
        }
        let new = open(t.url, title: t.title, in: activeSpace, activate: false)
        tabs[new]?.customTitle = t.customTitle
        return new
    }

    public mutating func setFolder(_ id: TabID, open: Bool) {
        editNode(id) { n in
            guard case .folder(let i, let name, _, let c) = n else { return n }
            return .folder(id: i, name: name, open: open, children: c)
        }
    }

    public mutating func rename(_ id: TabID, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if tabs[id] != nil {
            tabs[id]?.customTitle = name.isEmpty ? nil : name
        } else if !name.isEmpty {
            editNode(id) { n in
                guard case .folder(let i, _, let open, let c) = n else { return n }
                return .folder(id: i, name: name, open: open, children: c)
            }
        }
    }

    private mutating func editNode(_ id: TabID, _ change: (Node) -> Node) {
        for i in spaces.indices {
            spaces[i].pinned = Self.edit(id, in: spaces[i].pinned, change)
            spaces[i].kept = Self.edit(id, in: spaces[i].kept, change)
        }
    }

    @discardableResult
    public mutating func newFolder(_ name: String, in space: Int) -> TabID {
        let id = newID()
        spaces[space].kept.append(.folder(id: id, name: name, open: true, children: []))
        return id
    }

    /// Today tabs not used for this long close, except the one on screen, the one beside it, and those that came from another
    /// device without you being told yet. Returns what went away.
    public mutating func archiveOldTabs(config: AppConfig, now: Int = now()) -> [TabID] {
        var gone: [TabID] = []
        let unseen = Set(mail.unseen.map(\.tab))
        for (i, s) in spaces.enumerated() where s.kind != .private {
            let hours = s.kind == .mobile ? config.mobile.spaceArchiveAfterHours : config.forSpace(s.name).archiveAfterHours
            guard hours > 0 else { continue }
            let shown = i == activeSpace ? s.active.map { a in s.splits.first { $0.contains(a) } ?? [a] } ?? [] : []
            gone += s.today.filter { id in
                !shown.contains(id) && !unseen.contains(id) && now - (tabs[id]?.lastActive ?? now) >= Int(hours * 3600)
            }
        }
        gone.forEach { close($0) }
        return gone
    }

    // MARK: split view

    public func split(containing id: TabID) -> [TabID]? {
        for s in spaces { if let hit = s.splits.first(where: { $0.contains(id) }) { return hit } }
        return nil
    }

    public mutating func makeSplit(_ a: TabID, _ b: TabID) {
        guard a != b, let p = place(of: a) else { return }
        for i in spaces.indices where i != p.space { spaces[i].splits.removeAll { $0.contains(a) || $0.contains(b) } }
        spaces[p.space].splits.removeAll { $0.contains(a) || $0.contains(b) }
        spaces[p.space].splits.append([a, b])
    }

    public mutating func endSplit(_ id: TabID) {
        for i in spaces.indices { spaces[i].splits.removeAll { $0.contains(id) } }
    }

    /// What's written to disk: private tabs never are.
    public var withoutPrivateTabs: BrowserState {
        guard spaces.contains(where: { $0.kind == .private }) else { return self }
        var s = self
        s.spaces.removeAll { $0.kind == .private }
        s.activeSpace = min(activeSpace, max(0, s.spaces.count - 1))
        s.dropUnusedTabs()
        return s
    }
}
