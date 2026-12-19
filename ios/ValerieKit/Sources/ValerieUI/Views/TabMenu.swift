#if canImport(UIKit)
import SwiftUI
import ValerieCore

/// A menu entry that both SwiftUI menus and the list's UIKit menus can show.
struct MenuEntry: Identifiable {
    var title: String
    var symbol: String?
    var destructive = false
    var children: [MenuEntry] = []
    var run: () -> Void = {}
    var id: String { title + (symbol ?? "") }

    var element: UIMenuElement {
        let image = symbol.flatMap { UIImage(systemName: $0) }
        if !children.isEmpty { return UIMenu(title: title, image: image, children: children.map(\.element)) }
        return UIAction(title: title, image: image, attributes: destructive ? .destructive : []) { _ in run() }
    }
}

extension Browser {
    /// What you can do with a tab or folder in a list.
    func menu(for id: TabID) -> [MenuEntry] {
        guard let place = state.place(of: id) else { return [] }
        guard let tab = state.tabs[id] else {
            return [MenuEntry(title: "Rename", symbol: "pencil") { self.renaming = id },
                    MenuEntry(title: "Move to…", symbol: "arrow.up.arrow.down", children: nudges(id) + spacesToMove(id, place)),
                    MenuEntry(title: "Close Folder and Its Tabs", symbol: "xmark", destructive: true) { withAnimation(Motion.move) { self.close(id) } }]
        }
        var out: [MenuEntry] = []
        if let saved = tab.pinnedURL, saved != tab.url {
            out.append(MenuEntry(title: "Back to \(Routing.site(saved))", symbol: "arrow.uturn.backward") {
                self.go(to: id)
                self.page(id).load(saved)
            })
        }
        if !isPrivate(id) {
            if place.section == .pinned || place.section == .favorites {
                out.append(MenuEntry(title: "Unpin", symbol: "pin.slash") { self.move(id, to: .today) })
            } else {
                out.append(MenuEntry(title: "Pin", symbol: "pin") { self.move(id, to: .pinned) })
            }
            out.append(MenuEntry(title: "Move to…", symbol: "arrow.up.arrow.down", children: nudges(id) + places(id, place) + spacesToMove(id, place)))
            out.append(MenuEntry(title: "Rename", symbol: "pencil") { self.renaming = id })
        }
        if canSplit, let active = activeTab, id != active, place.space == state.activeSpace {
            out.append(MenuEntry(title: "Open Beside This Page", symbol: "rectangle.split.2x1") { self.split(with: id) })
        }
        out.append(MenuEntry(title: "Copy Link", symbol: "doc.on.doc") { self.copy(tab.url) })
        out.append(MenuEntry(title: "Close Tab", symbol: "xmark", destructive: true) { withAnimation(Motion.move) { self.close(id) } })
        return out
    }

    /// Everything a drag can do, for when you can't or would rather not drag.
    private func nudges(_ id: TabID) -> [MenuEntry] {
        [(-1, "One Up", "arrow.up"), (1, "One Down", "arrow.down")].compactMap { step, title, symbol in
            var s = state
            guard s.nudge(id, by: step) else { return nil }
            return MenuEntry(title: title, symbol: symbol) { withAnimation(Motion.move) { self.edit { $0.nudge(id, by: step) } } }
        }
    }

    private func places(_ id: TabID, _ place: (space: Int, section: TabPlace)) -> [MenuEntry] {
        var out: [MenuEntry] = []
        if place.section != .kept { out.append(MenuEntry(title: "Kept Tabs", symbol: "tray.full") { self.move(id, to: .kept) }) }
        if place.section != .today { out.append(MenuEntry(title: "Today", symbol: "sun.max") { self.move(id, to: .today) }) }
        out += state.savedRows(in: place.space).filter { $0.folderOpen != nil }.map { f in
            MenuEntry(title: state.folderName(f.id) ?? "", symbol: "folder") { self.edit { $0.move(id, to: f.section, in: place.space, folder: f.id) } }
        }
        out.append(MenuEntry(title: "New Folder", symbol: "folder.badge.plus") {
            self.edit { s in
                let f = s.newFolder("New Folder", in: place.space)
                s.move(id, to: .kept, in: place.space, folder: f)
                self.renaming = f
            }
        })
        return out
    }

    private func spacesToMove(_ id: TabID, _ place: (space: Int, section: TabPlace)) -> [MenuEntry] {
        state.spaces.indices.filter { $0 != place.space && state.spaces[$0].kind != .private }.map { i in
            MenuEntry(title: state.spaces[i].name, symbol: "square.on.circle") { self.move(id, to: place.section == .favorites ? .pinned : place.section, in: i) }
        }
    }

    /// Everything a drag can do, for when you can't or would rather not drag.
    private func nudges(_ id: TabID) -> [MenuEntry] {
        [(-1, "One Up", "arrow.up"), (1, "One Down", "arrow.down")].compactMap { step, title, symbol in
            var s = state
            guard s.nudge(id, by: step) else { return nil }
            return MenuEntry(title: title, symbol: symbol) { withAnimation(Motion.move) { self.edit { $0.nudge(id, by: step) } } }
        }
    }

    private func places(_ id: TabID, _ place: (space: Int, section: TabPlace)) -> [MenuEntry] {
        var out: [MenuEntry] = []
        if place.section != .kept { out.append(MenuEntry(title: "Kept Tabs", symbol: "tray.full") { self.move(id, to: .kept) }) }
        if place.section != .today { out.append(MenuEntry(title: "Today", symbol: "sun.max") { self.move(id, to: .today) }) }
        out += state.savedRows(in: place.space).filter { $0.folderOpen != nil }.map { f in
            MenuEntry(title: state.folderName(f.id) ?? "", symbol: "folder") { self.edit { $0.move(id, to: f.section, in: place.space, folder: f.id) } }
        }
        out.append(MenuEntry(title: "New Folder", symbol: "folder.badge.plus") {
            self.edit { s in
                let f = s.newFolder("New Folder", in: place.space)
                s.move(id, to: .kept, in: place.space, folder: f)
                self.renaming = f
            }
        })
        return out
    }

    private func spacesToMove(_ id: TabID, _ place: (space: Int, section: TabPlace)) -> [MenuEntry] {
        state.spaces.indices.filter { $0 != place.space && state.spaces[$0].kind != .private }.map { i in
            MenuEntry(title: state.spaces[i].name, symbol: "square.on.circle") { self.move(id, to: place.section == .favorites ? .pinned : place.section, in: i) }
        }
    }
}

struct TabMenu: View {
    var id: TabID
    /// Off where the menu around it already copies the link.
    var link = true
    @Environment(Browser.self) private var browser

    var body: some View { ForEach(browser.menu(for: id).filter { link || $0.title != "Copy Link" }) { Entry(entry: $0) } }

    private struct Entry: View {
        var entry: MenuEntry
        var body: some View {
            if entry.children.isEmpty {
                Button(role: entry.destructive ? .destructive : nil, action: entry.run) { label }
            } else {
                Menu { ForEach(entry.children) { c in Button(action: c.run) { Text(verbatim: c.title) } } } label: { label }
            }
        }
        private var label: some View { Label { Text(verbatim: entry.title) } icon: { if let s = entry.symbol { Image(systemName: s) } } }
    }
}
#endif
