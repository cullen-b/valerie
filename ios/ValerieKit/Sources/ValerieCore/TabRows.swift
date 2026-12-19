/// One line of a space's list, in the order it's drawn.
public struct TabRow: Hashable, Sendable {
    public var id: TabID
    public var depth: Int
    public var section: TabPlace
    /// nil for a tab; else whether the folder is open.
    public var folderOpen: Bool?

    public init(id: TabID, depth: Int = 0, section: TabPlace, folderOpen: Bool? = nil) {
        (self.id, self.depth, self.section, self.folderOpen) = (id, depth, section, folderOpen)
    }
}

extension BrowserState {
    /// A saved tree as rows, leaving out what closed folders hide.
    static func rows(_ nodes: [Node], _ section: TabPlace, depth: Int = 0) -> [TabRow] {
        nodes.flatMap { n -> [TabRow] in
            switch n {
            case .tab(let id): [TabRow(id: id, depth: depth, section: section)]
            case .folder(let id, _, let open, let children):
                [TabRow(id: id, depth: depth, section: section, folderOpen: open)] + (open ? rows(children, section, depth: depth + 1) : [])
            }
        }
    }

    /// Pinned tabs outside folders: the tiles.
    public func tiles(in space: Int) -> [TabID] {
        spaces[space].pinned.compactMap { if case .tab(let id) = $0 { id } else { nil } }
    }

    /// Pinned folders, then the kept list.
    public func savedRows(in space: Int) -> [TabRow] {
        Self.rows(spaces[space].pinned.filter { if case .folder = $0 { true } else { false } }, .pinned) + Self.rows(spaces[space].kept, .kept)
    }

    public func folderName(_ id: TabID) -> String? {
        for s in spaces {
            if case .folder(_, let name, _, _)? = Self.find(id, in: s.pinned) ?? Self.find(id, in: s.kept) { return name }
        }
        return nil
    }

    private static func parent(of id: TabID, in nodes: [Node], folder: TabID? = nil) -> (folder: TabID?, children: [Node])? {
        if nodes.contains(where: { $0.id == id }) { return (folder, nodes) }
        for case .folder(let f, _, _, let c) in nodes { if let hit = parent(of: id, in: c, folder: f) { return hit } }
        return nil
    }

    /// Puts `id` right before `other` in the list, or at the end of `section` when `other` is nil.
    public mutating func move(_ id: TabID, before other: TabID?, in section: TabPlace, space: Int) {
        guard id != other else { return }
        guard let other else { return move(id, to: section, in: space, at: .max) }
        switch section {
        case .favorites: move(id, to: section, in: space, at: favorites.filter { $0 != id }.firstIndex(of: other))
        case .today: move(id, to: section, in: space, at: spaces[space].today.filter { $0 != id }.firstIndex(of: other))
        case .pinned, .kept:
            let tree = section == .pinned ? spaces[space].pinned : spaces[space].kept
            guard let p = Self.parent(of: other, in: tree) else { return move(id, to: section, in: space) }
            move(id, to: section, in: space, at: p.children.filter { $0.id != id }.firstIndex { $0.id == other }, folder: p.folder)
        }
    }
}
