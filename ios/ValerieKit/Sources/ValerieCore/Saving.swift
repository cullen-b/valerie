import Foundation

/// Saving the page you're on. In the Mobile space that makes a tile for exactly that page, even while the page is open in
/// another tile's tab; in the other spaces it pins the tab, as everywhere in Valerie.
extension BrowserState {
    /// What `save` did, for Undo.
    public struct JustSaved: Sendable, Equatable {
        public let id: TabID
        /// Where the tab was in Today; nil when a new tile was made and the tab stayed what it was.
        let wasAt: Int?
    }

    /// The saved tab that stands for the page in `id`: the tab itself, or in Mobile a tile with the same address.
    /// `atHome` says that the page is still the one that the tab was opened with, wherever the site sent it from there.
    public func savedPage(of id: TabID, atHome: Bool = false) -> TabID? {
        guard let p = place(of: id), let tab = tabs[id] else { return nil }
        guard spaces[p.space].kind == .mobile else { return p.section == .pinned || p.section == .favorites ? id : nil }
        let isSaved = p.section != .today
        if isSaved, atHome || Routing.samePage(tab.url, tab.pinnedURL ?? tab.url) { return id }
        return (Self.ids(in: spaces[p.space].pinned) + Self.ids(in: spaces[p.space].kept)).first { t in
            t != id && tabs[t].map { Routing.samePage($0.pinnedURL ?? $0.url, tab.url) } == true
        }
    }

    public mutating func save(_ id: TabID) -> JustSaved? {
        guard let p = place(of: id), let tab = tabs[id], spaces[p.space].kind != .private else { return nil }
        if p.section == .today {
            let at = spaces[p.space].today.firstIndex(of: id)
            move(id, to: .pinned, in: p.space)
            return JustSaved(id: id, wasAt: at)
        }
        guard spaces[p.space].kind == .mobile else {
            move(id, to: .pinned, in: p.space)
            return nil
        }
        let new = open(tab.url, title: tab.title, in: p.space, activate: false)
        move(new, to: .pinned, in: p.space)
        return JustSaved(id: new, wasAt: nil)
    }

    /// Undoes `save`: the tab goes back where it was, and a tile that was made for it goes without a trace.
    public mutating func undoSave(_ s: JustSaved) {
        guard let p = place(of: s.id), p.section != .today else { return }
        if let at = s.wasAt { return move(s.id, to: .today, in: p.space, at: at) }
        remove(s.id)
        closed.removeAll { $0.id == s.id }
    }
}

extension Routing {
    /// Whether two addresses are the same page to a person: "www.", "m.", a last slash and the place on the page don't count.
    public static func samePage(_ a: String, _ b: String) -> Bool { a == b || plain(a) == plain(b) }

    private static func plain(_ url: String) -> String {
        guard let c = URLComponents(string: url), let host = c.host?.lowercased() else { return url }
        let short = ["www.", "m.", "mobile."].first { host.hasPrefix($0) }.map { String(host.dropFirst($0.count)) } ?? host
        let path = c.percentEncodedPath
        return short + (c.port.map { ":\($0)" } ?? "") + (path.hasSuffix("/") ? String(path.dropLast()) : path) + (c.percentEncodedQuery.map { "?" + $0 } ?? "")
    }

    /// Whether an address is a site's front page.
    public static func isFrontPage(_ url: String) -> Bool {
        guard let c = URLComponents(string: url) else { return false }
        return c.path.isEmpty || c.path == "/"
    }
}

extension Tab {
    /// Where a saved tab lives, also while you're on another page in it.
    public var savedURL: String { pinnedURL ?? url }

    /// What a saved tab is called on its tile: the site for a front page, the page's own title for one deeper in.
    public var savedName: String {
        if let c = customTitle, !c.isEmpty { return c }
        return Routing.isFrontPage(savedURL) || title.isEmpty || !Routing.samePage(url, savedURL) ? Routing.name(savedURL) : title
    }
}

extension BrowserState {
    /// Which tile's place is under your finger. Beside the grid counts for the nearest one; nil far above or below it.
    public static func tileSlot(at p: CGPoint, in grid: CGRect, columns: Int, count: Int, mirrored: Bool = false) -> Int? {
        guard count > 0, columns > 0, grid.width > 0, grid.height > 0, p.y > grid.minY - 60, p.y < grid.maxY + 30 else { return nil }
        let rows = (count + columns - 1) / columns
        let x = (p.x - grid.minX) / grid.width, y = (p.y - grid.minY) / grid.height
        let column = min(columns - 1, max(0, Int((mirrored ? 1 - x : x) * CGFloat(columns)))), row = min(rows - 1, max(0, Int(y * CGFloat(rows))))
        return min(count - 1, row * columns + column)
    }
}
