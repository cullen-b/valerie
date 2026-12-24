import Foundation

/// What the app saves is read field by field: one that an older version didn't write gets its standard value, so a new
/// field never costs anyone their tabs. A field with something unexpected in it is an error, and `Store` keeps the file.
private extension KeyedDecodingContainer {
    func get<T: Decodable>(_ key: Key, _ standard: T) throws -> T { try decodeIfPresent(T.self, forKey: key) ?? standard }
}

extension Tab {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.get(.id, 0), url: try c.get(.url, "about:blank"), title: try c.get(.title, ""), lastActive: try c.get(.lastActive, 0))
        customTitle = try c.decodeIfPresent(String.self, forKey: .customTitle)
        pinnedURL = try c.decodeIfPresent(String.self, forKey: .pinnedURL)
        desktopSite = try c.get(.desktopSite, false)
        leaving = try? c.decodeIfPresent(Leaving.self, forKey: .leaving)
    }
}

extension Node {
    private enum Kind: String, CodingKey { case tab, folder }
    private enum TabKey: String, CodingKey { case _0 }
    private enum FolderKey: String, CodingKey { case id, name, open, children }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Kind.self)
        if c.contains(.tab) {
            self = .tab(try c.nestedContainer(keyedBy: TabKey.self, forKey: .tab).decode(TabID.self, forKey: ._0))
        } else {
            let f = try c.nestedContainer(keyedBy: FolderKey.self, forKey: .folder)
            self = .folder(id: try f.decode(TabID.self, forKey: .id), name: try f.get(.name, ""), open: try f.get(.open, true), children: try f.get(.children, []))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Kind.self)
        switch self {
        case .tab(let id):
            var t = c.nestedContainer(keyedBy: TabKey.self, forKey: .tab)
            try t.encode(id, forKey: ._0)
        case .folder(let id, let name, let open, let children):
            var f = c.nestedContainer(keyedBy: FolderKey.self, forKey: .folder)
            try f.encode(id, forKey: .id)
            try f.encode(name, forKey: .name)
            try f.encode(open, forKey: .open)
            try f.encode(children, forKey: .children)
        }
    }
}

extension Elsewhere {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        synced = try c.decodeIfPresent(SavedCopy.self, forKey: .synced)
        sent = try c.get(.sent, [:])
        seen = try c.get(.seen, [:])
        from = try c.get(.from, 0)
        delivered = try c.get(.delivered, [:])
        untimed = try c.get(.untimed, [])
        shown = try c.get(.shown, [:])
        closeUpTo = try c.decodeIfPresent(Int.self, forKey: .closeUpTo) ?? (max(synced?.modified ?? 0, lastSent) + 1)
    }
}

extension Space {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(name: try c.get(.name, ""), kind: try c.get(.kind, .shared))
        pinned = try c.get(.pinned, [])
        kept = try c.get(.kept, [])
        today = try c.get(.today, [])
        active = try c.decodeIfPresent(TabID.self, forKey: .active)
        splits = try c.get(.splits, [])
        pinnedModified = try c.get(.pinnedModified, 0)
        pinnedHash = try c.decodeIfPresent(String.self, forKey: .pinnedHash)
        if c.contains(.pinned), c.contains(.kept) {
            elsewhere = (try? c.decodeIfPresent(Elsewhere.self, forKey: .elsewhere)) ?? Elsewhere()
        }
        inSettings = try c.decodeIfPresent(Bool.self, forKey: .inSettings)
    }

    /// Nothing to compare with: the next sync adds this list to the others' instead of taking away what's missing here.
    mutating func forgetSync() { elsewhere.forget() }
}

extension ClosedTab {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(tab: try c.decode(Tab.self, forKey: .tab), space: try c.get(.space, ""), closedAt: try c.get(.closedAt, 0))
    }
}

extension BrowserState {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        for (id, var tab) in try c.get(.tabs, [TabID: Tab]()) {
            tab.id = id
            tabs[id] = tab
        }
        spaces = try c.get(.spaces, [])
        activeSpace = try c.get(.activeSpace, 0)
        nextID = max(try c.get(.nextID, 0), tabs.keys.max() ?? 0)
        favorites = try c.get(.favorites, [])
        favoritesModified = try c.get(.favoritesModified, 0)
        favoritesHash = try c.decodeIfPresent(String.self, forKey: .favoritesHash)
        favoritesElsewhere = (try? c.decodeIfPresent(Elsewhere.self, forKey: .favoritesElsewhere)) ?? Elsewhere()
        syncedWith = try c.decodeIfPresent(String.self, forKey: .syncedWith)
        moved = (try? c.get(.moved, [])) ?? []
        heard = (try? c.get(.heard, [:])) ?? [:]
        sentAt = try c.decodeIfPresent(Int.self, forKey: .sentAt)
        closed = try c.get(.closed, [])
        order = try c.get(.order, [])
        hiddenMobile = try c.decodeIfPresent(Space.self, forKey: .hiddenMobile)
        mail = (try? c.get(.mail, Mail())) ?? Mail()
        mailMissing = !c.contains(.mail)

        // A list with tabs that aren't here isn't what this phone wants the list to be.
        func whole(_ s: Space) -> Bool { Self.ids(in: s.pinned + s.kept).allSatisfy { tabs[$0] != nil } }
        for i in spaces.indices where !whole(spaces[i]) { spaces[i].forgetSync() }
        if let m = hiddenMobile, !whole(m) { hiddenMobile?.forgetSync() }
        if !c.contains(.favorites) || !favorites.allSatisfy({ tabs[$0] != nil }) { favoritesElsewhere.forget() }
    }
}

extension HistoryEntry {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(url: try c.get(.url, ""), title: try c.get(.title, ""), visits: try c.get(.visits, 1), last: try c.get(.last, 0))
    }
}

extension DeviceSettings {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        id = try c.get(.id, id)
        name = try c.get(.name, name)
        searchEngine = try c.get(.searchEngine, searchEngine)
        repo = try c.decodeIfPresent(String.self, forKey: .repo)
        lastSync = try c.decodeIfPresent(Int.self, forKey: .lastSync)
        welcomed = try c.get(.welcomed, welcomed)
        sidebar = try c.get(.sidebar, sidebar)
        splitShare = try c.get(.splitShare, splitShare)
        opens = try c.get(.opens, opens)
        askedDefaultAtSetup = try c.get(.askedDefaultAtSetup, askedDefaultAtSetup)
        askedDefaultLater = try c.get(.askedDefaultLater, askedDefaultLater)
        aiOff = try c.get(.aiOff, aiOff)
        noModelIn = try c.get(.noModelIn, noModelIn)
        sites = (try? c.get(.sites, sites)) ?? sites
        adLists = try c.get(.adLists, adLists)
        adListsOff = try c.get(.adListsOff, adListsOff)
        neverSave = try c.get(.neverSave, neverSave)
        loginsGoTo = try c.decodeIfPresent(String.self, forKey: .loginsGoTo)
        loginsStayFrom = try c.decodeIfPresent(String.self, forKey: .loginsStayFrom)
        opensLoginsOn = try? c.decodeIfPresent(String.self, forKey: .opensLoginsOn)
        reader = try? c.decodeIfPresent(ReaderStyle.self, forKey: .reader)
    }
}

extension InstalledExtension {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(ExtensionManifest(name: try c.get(.title, "")), place: try c.decode(String.self, forKey: .place), market: try c.decodeIfPresent(String.self, forKey: .market), stamp: try c.get(.stamp, ""))
        id = try c.decode(String.self, forKey: .id)
        summary = try c.get(.summary, "")
        version = try c.get(.version, "")
        on = try c.get(.on, true)
        inPrivate = try c.get(.inPrivate, false)
        agreed = try c.get(.agreed, [])
        agreedHosts = try c.get(.agreedHosts, [])
        given = try c.get(.given, [])
        givenHosts = try c.get(.givenHosts, [])
        loginsGoTo = try c.decodeIfPresent(String.self, forKey: .loginsGoTo)
        loginsStayFrom = try c.decodeIfPresent(String.self, forKey: .loginsStayFrom)
        opensLogins = try c.get(.opensLogins, opensLogins)
    }
}

extension InstalledExtension {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(ExtensionManifest(name: try c.get(.title, "")), place: try c.decode(String.self, forKey: .place), market: try c.decodeIfPresent(String.self, forKey: .market), stamp: try c.get(.stamp, ""))
        id = try c.decode(String.self, forKey: .id)
        summary = try c.get(.summary, "")
        version = try c.get(.version, "")
        on = try c.get(.on, true)
        inPrivate = try c.get(.inPrivate, false)
        agreed = try c.get(.agreed, [])
        agreedHosts = try c.get(.agreedHosts, [])
        given = try c.get(.given, [])
        givenHosts = try c.get(.givenHosts, [])
        sites = (try? c.get(.sites, sites)) ?? sites
        reader = try? c.decodeIfPresent(ReaderStyle.self, forKey: .reader)
    }
}
