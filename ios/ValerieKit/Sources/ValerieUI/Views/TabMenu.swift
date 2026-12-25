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
    /// The words in English, whatever language it shows: what code compares.
    private(set) var key: String
    var id: String { title + (symbol ?? "") }

    init(title: LocalizedStringResource, symbol: String? = nil, destructive: Bool = false, children: [MenuEntry] = [], run: @escaping () -> Void = {}) {
        self.init(title: String(localized: title), symbol: symbol, destructive: destructive, children: children, run: run)
        key = title.key
    }
    /// A name of yours, as it is.
    @_disfavoredOverload init(title: String, symbol: String? = nil, destructive: Bool = false, children: [MenuEntry] = [], run: @escaping () -> Void = {}) {
        (self.title, key, self.symbol, self.destructive, self.children, self.run) = (title, title, symbol, destructive, children, run)
    }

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
                    MenuEntry(title: "Delete Folder (keep tabs)", symbol: "folder.badge.minus") { withAnimation(Motion.move) { self.edit { $0.deleteFolder(id) } } },
                    MenuEntry(title: "Delete Folder and Its Tabs", symbol: "trash", destructive: true) { withAnimation(Motion.move) { self.remove(id) } }]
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
                out.append(MenuEntry(title: "Unpin (no longer saved)", symbol: "pin.slash") { self.move(id, to: .today) })
            } else {
                out.append(MenuEntry(title: "Pin", symbol: "pin") { self.move(id, to: .pinned) })
            }
            out.append(MenuEntry(title: "Move to…", symbol: "arrow.up.arrow.down", children: nudges(id) + places(id, place) + spacesToMove(id, place)))
        }
        if canSplit, let active = activeTab, id != active, place.space == state.activeSpace {
            out.append(MenuEntry(title: "Open Beside This Page", symbol: "rectangle.split.2x1") { self.split(with: id) })
        }
        out.append(MenuEntry(title: "Copy Link", symbol: "doc.on.doc") { self.copy(tab.url) })
        if let url = Routing.shareable(tab.url) { out.append(MenuEntry(title: "Share…", symbol: "square.and.arrow.up") { self.share(url) }) }
        if canSendTab, !isPrivate(id), SentTab.opens(tab.url) { out.append(MenuEntry(title: "Send to Another Device…", symbol: "iphone.and.arrow.forward") { self.sendTab(id) }) }
        if !isPrivate(id) { out.append(MenuEntry(title: "Rename", symbol: "pencil") { self.renaming = id }) }
        let saved = place.section != .today
        if canClose(id) { out.append(MenuEntry(title: "Close Tab", symbol: saved ? "minus" : "xmark", destructive: !saved) { withAnimation(Motion.move) { self.close(id) } }) }
        if saved { out.append(MenuEntry(title: "Close and Remove from Sidebar", symbol: "trash", destructive: true) { withAnimation(Motion.move) { self.remove(id) } }) }
        return out
    }

    /// The system's share sheet, over whatever is on screen.
    private func share(_ url: URL) {
        let windows = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }
        guard var top = (mainScene?.keyWindow ?? windows.first)?.rootViewController else { return }
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        top.present(Page.shareSheet([url], from: top.view, self), animated: true)
    }

    /// Everything a drag can do, for when you can't or would rather not drag.
    private func nudges(_ id: TabID) -> [MenuEntry] {
        [(-1, LocalizedStringResource("One Up"), "arrow.up"), (1, LocalizedStringResource("One Down"), "arrow.down")].compactMap { step, title, symbol in
            var s = state
            guard s.nudge(id, by: step) else { return nil }
            return MenuEntry(title: title, symbol: symbol) { withAnimation(Motion.move) { self.edit { $0.nudge(id, by: step) } } }
        }
    }

    private func places(_ id: TabID, _ place: (space: Int, section: TabPlace)) -> [MenuEntry] {
        var out: [MenuEntry] = []
        if place.section != .kept { out.append(MenuEntry(title: "Kept Tabs", symbol: "tray.full") { self.move(id, to: .kept) }) }
        if place.section != .today { out.append(MenuEntry(title: "Today (no longer saved)", symbol: "sun.max") { self.move(id, to: .today) }) }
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
            let section = place.section == .favorites ? .pinned : place.section, name = state.spaces[i].name
            return MenuEntry(title: state.copies(id, to: section, in: i) ? String(localized: "\(name) (a copy)") : name, symbol: "square.on.circle") { self.move(id, to: section, in: i) }
        }
    }
}

struct TabMenu: View {
    var id: TabID
    /// Off where the menu around it already copies and shares the link.
    var link = true
    @Environment(Browser.self) private var browser

    var body: some View { ForEach(browser.menu(for: id).filter { link || !["Copy Link", "Share…"].contains($0.key) }) { Entry(entry: $0) } }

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
