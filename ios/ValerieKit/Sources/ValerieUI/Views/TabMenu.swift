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
    var id: String { title }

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
            if place.section == .kept {
                out.append(MenuEntry(title: "Move to Today", symbol: "sun.max") { self.move(id, to: .today) })
            } else {
                out.append(MenuEntry(title: "Keep", symbol: "tray.full") { self.move(id, to: .kept) })
            }
            let folders = state.savedRows(in: place.space).filter { $0.folderOpen != nil }
            if !folders.isEmpty {
                out.append(MenuEntry(title: "Move to Folder", symbol: "folder", children: folders.map { f in
                    MenuEntry(title: state.folderName(f.id) ?? "", symbol: "folder") { self.edit { $0.move(id, to: f.section, in: place.space, folder: f.id) } }
                }))
            }
            let others = state.spaces.indices.filter { $0 != place.space && state.spaces[$0].kind != .private }
            if !others.isEmpty {
                out.append(MenuEntry(title: "Move to Space", symbol: "square.on.circle", children: others.map { i in
                    MenuEntry(title: state.spaces[i].name) { self.move(id, to: place.section == .favorites ? .pinned : place.section, in: i) }
                }))
            }
            out.append(MenuEntry(title: "Rename", symbol: "pencil") { self.renaming = id })
        }
        if canSplit, let active = activeTab, id != active, place.space == state.activeSpace {
            out.append(MenuEntry(title: "Open Beside This Page", symbol: "rectangle.split.2x1") { self.split(with: id) })
        }
        out.append(MenuEntry(title: "Copy Link", symbol: "doc.on.doc") { self.copy(tab.url) })
        out.append(MenuEntry(title: "Close Tab", symbol: "xmark", destructive: true) { withAnimation(Motion.move) { self.close(id) } })
        return out
    }
}

struct TabMenu: View {
    var id: TabID
    @Environment(Browser.self) private var browser

    var body: some View { ForEach(browser.menu(for: id)) { Entry(entry: $0) } }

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
