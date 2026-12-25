import Foundation

/// The device file's shapes (src/sync.rs). Missing fields read as empty, as serde's defaults do on the desktop.
public struct SyncedTab: Codable, Sendable, Equatable, Hashable {
    public var title: String
    public var url: String
    public init(title: String, url: String) { (self.title, self.url) = (title, url) }
}

public indirect enum SyncNode: Codable, Sendable, Equatable {
    case tab(title: String, url: String, customTitle: String?)
    case folder(name: String, children: [SyncNode])

    private enum Key: String, CodingKey { case type, title, url, custom_title, name, children }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        switch try c.decode(String.self, forKey: .type) {
        case "folder":
            self = .folder(name: try c.decode(String.self, forKey: .name), children: try c.decode([SyncNode].self, forKey: .children))
        default:
            self = .tab(title: try c.decode(String.self, forKey: .title), url: try c.decode(String.self, forKey: .url),
                        customTitle: try c.decodeIfPresent(String.self, forKey: .custom_title))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        switch self {
        case .tab(let title, let url, let custom):
            try c.encode("tab", forKey: .type)
            try c.encode(title, forKey: .title)
            try c.encode(url, forKey: .url)
            try c.encode(custom, forKey: .custom_title)
        case .folder(let name, let children):
            try c.encode("folder", forKey: .type)
            try c.encode(name, forKey: .name)
            try c.encode(children, forKey: .children)
        }
    }
}

public struct SyncedSpace: Codable, Sendable, Equatable {
    public var name: String
    public var pinned: [SyncedTab]
    public var tabs: [SyncedTab]
    public var tree: [SyncNode]
    public var kept: [SyncNode]
    public var modified: Int
    /// In a phone's file: the number of a list as it came from another device, with nothing from this phone in it. Computers skip this field.
    public var theirs: Int?

    public init(name: String, pinned: [SyncedTab] = [], tabs: [SyncedTab] = [], tree: [SyncNode] = [], kept: [SyncNode] = [], modified: Int = 0) {
        (self.name, self.pinned, self.tabs, self.tree, self.kept, self.modified) = (name, pinned, tabs, tree, kept, modified)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        pinned = try c.decodeIfPresent([SyncedTab].self, forKey: .pinned) ?? []
        tabs = try c.decodeIfPresent([SyncedTab].self, forKey: .tabs) ?? []
        tree = try c.decodeIfPresent([SyncNode].self, forKey: .tree) ?? []
        kept = try c.decodeIfPresent([SyncNode].self, forKey: .kept) ?? []
        modified = try c.decodeIfPresent(Int.self, forKey: .modified) ?? 0
        theirs = try c.decodeIfPresent(Int.self, forKey: .theirs)
    }
}

public struct DeviceTabs: Codable, Sendable, Equatable {
    public var device: String
    public var id: String
    public var updated: Int
    public var spaces: [SyncedSpace]
    public var favorites: [SyncNode]
    public var favorites_modified: Int
    /// The Mobile space's saved sites. Only phones write and read it; the desktop skips fields it doesn't know.
    public var mobile: SyncedSpace?
    /// In a phone's file: this version knows that a list can go up one below its number, with the real one in `theirs`.
    public var below: Bool?
    /// What this phone asks computers for, and what this computer says about it (Asks.swift).
    public var asks: [Ask]?
    public var answers: [Answer]?
    /// Colors that you picked for spaces on this phone (SpaceColors.swift).
    public var colors: [SpaceColor]?
    /// The spaces that you made, renamed or removed on this phone (SpaceEdits.swift), and in a computer's file the newest of them that
    /// it has taken, by phone.
    public var space_edits: [SpaceEdit]?
    public var took_space_edits: [String: Int]?
    /// The names of this Mac's shortcuts. Only computers write it.
    public var shortcuts: [String]?
    /// The random ID that your devices share, if you opted in to one (Usage.swift). Only in encrypted files.
    public var usage_id: String?
    /// Tabs this device sends to others, and whether it opens what they send (SentTabs.swift).
    public var sent: [SentTab]?
    public var takes_tabs: Bool?

    public init(device: String, id: String, updated: Int, spaces: [SyncedSpace], favorites: [SyncNode] = [], favoritesModified: Int = 0, mobile: SyncedSpace? = nil) {
        (self.device, self.id, self.updated, self.spaces) = (device, id, updated, spaces)
        (self.favorites, favorites_modified, self.mobile) = (favorites, favoritesModified, mobile)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        device = try c.decode(String.self, forKey: .device)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        updated = try c.decodeIfPresent(Int.self, forKey: .updated) ?? 0
        spaces = try c.decode([SyncedSpace].self, forKey: .spaces)
        favorites = try c.decodeIfPresent([SyncNode].self, forKey: .favorites) ?? []
        favorites_modified = try c.decodeIfPresent(Int.self, forKey: .favorites_modified) ?? 0
        below = try c.decodeIfPresent(Bool.self, forKey: .below)
        mobile = (try? c.decodeIfPresent(SyncedSpace.self, forKey: .mobile)) ?? nil
        asks = (try? c.decodeIfPresent([Ask].self, forKey: .asks)) ?? nil
        answers = (try? c.decodeIfPresent([Answer].self, forKey: .answers)) ?? nil
        colors = (try? c.decodeIfPresent([SpaceColor].self, forKey: .colors)) ?? nil
        space_edits = (try? c.decodeIfPresent(Each<SpaceEdit>.self, forKey: .space_edits))?.all
        took_space_edits = (try? c.decodeIfPresent([String: Int].self, forKey: .took_space_edits)) ?? nil
        shortcuts = (try? c.decodeIfPresent([String].self, forKey: .shortcuts)) ?? nil
        usage_id = (try? c.decodeIfPresent(String.self, forKey: .usage_id)) ?? nil
        sent = (try? c.decodeIfPresent(Each<SentTab>.self, forKey: .sent))?.all
        takes_tabs = (try? c.decodeIfPresent(Bool.self, forKey: .takes_tabs)) ?? nil
    }
}
