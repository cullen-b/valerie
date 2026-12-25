#if canImport(UIKit)
import SwiftUI
import ValerieCore

/// The desktop's shortcuts, from the same synced settings. They show in the system's own shortcut list and menu bar, which
/// only appear with a keyboard attached.
public struct ValerieCommands: Commands {
    var browser: Browser
    public init(_ browser: Browser) { self.browser = browser }

    public var body: some Commands {
        CommandGroup(replacing: .newItem) { keys([.newTab, .search, .address, .privateTab, .closeTab, .reopenTab]) }
        CommandGroup(replacing: .saveItem) {}
        CommandGroup(replacing: .sidebar) { keys([.sidebar, .endSplit]) }
        CommandMenu("Page") { keys([.back, .forward, .reload, .find, .copyLink, .pin]) }
        CommandMenu("Spaces") {
            keys([.nextSpace, .previousSpace, .nextTab, .previousTab])
            Divider()
            keys(browser.state.spaces.indices.map { .space($0) })
        }
    }

    private func keys(_ list: [Shortcut.Command]) -> some View {
        ForEach(list.compactMap { c in browser.config.shortcuts.first { $0.runs == c } }) { KeyButton(shortcut: $0, browser: browser) }
    }

    /// What the menus list. Every other binding still works through `OtherKeys`.
    static func inMenus(_ browser: Browser) -> Set<String> {
        var seen: [Shortcut.Command] = [], ids = Set<String>()
        for s in browser.config.shortcuts where !seen.contains(s.runs) {
            if case .tab = s.runs { continue }
            if [.lastTab, .sync, .settings].contains(s.runs) { continue }
            if case .space(let i) = s.runs, !browser.state.spaces.indices.contains(i) { continue }
            seen.append(s.runs)
            ids.insert(s.id)
        }
        return ids
    }
}

/// Bindings that have no menu line of their own: second keys for the same thing, and tabs by number.
struct OtherKeys: View {
    @Environment(Browser.self) private var browser
    var body: some View {
        let listed = ValerieCommands.inMenus(browser)
        ZStack { ForEach(browser.config.shortcuts.filter { !listed.contains($0.id) }) { KeyButton(shortcut: $0, browser: browser) } }
            .frame(width: 0, height: 0).opacity(0).accessibilityHidden(true)
    }
}

private struct KeyButton: View {
    var shortcut: Shortcut
    var browser: Browser

    var body: some View {
        let button = Button(title) { browser.run(shortcut.runs) }
        if let key { button.keyboardShortcut(key, modifiers: modifiers) } else { button }
    }

    private var modifiers: EventModifiers {
        var m: EventModifiers = []
        if shortcut.command { m.insert(.command) }
        if shortcut.option { m.insert(.option) }
        if shortcut.control { m.insert(.control) }
        if shortcut.shift { m.insert(.shift) }
        return m
    }

    private var key: KeyEquivalent? {
        switch shortcut.key {
        case "left": .leftArrow
        case "right": .rightArrow
        case "up": .upArrow
        case "down": .downArrow
        case "tab": .tab
        case "pageup": .pageUp
        case "pagedown": .pageDown
        case "home": .home
        case "end": .end
        case "enter", "return": .return
        case "escape", "esc": .escape
        case "space": .space
        case "backspace", "delete": .delete
        default: shortcut.key.count == 1 ? KeyEquivalent(shortcut.key.first!) : nil
        }
    }

    private var title: String {
        switch shortcut.runs {
        case .search: String(localized: "Search or Go")
        case .address: String(localized: "Edit Address")
        case .newTab: String(localized: "New Tab")
        case .closeTab: String(localized: "Close Tab")
        case .reopenTab: String(localized: "Reopen Closed Tab")
        case .privateTab: String(localized: "New Private Tab")
        case .copyLink: String(localized: "Copy Link")
        case .sidebar: browser.hasSidebar ? (browser.sidebarShown ? String(localized: "Hide Sidebar") : String(localized: "Show Sidebar")) : String(localized: "Show Tabs")
        case .pin: String(localized: "Pin or Unpin Tab")
        case .reload: String(localized: "Reload")
        case .back: String(localized: "Back")
        case .forward: String(localized: "Forward")
        case .find: String(localized: "Find on Page")
        case .sync: String(localized: "Sync Now")
        case .settings: String(localized: "Settings")
        case .downloads: String(localized: "Downloads")
        case .nextTab: String(localized: "Next Tab")
        case .previousTab: String(localized: "Previous Tab")
        case .nextSpace: String(localized: "Next Space")
        case .previousSpace: String(localized: "Previous Space")
        case .endSplit: String(localized: "Show One Page")
        case .space(let i): browser.state.spaces.indices.contains(i) ? browser.state.spaces[i].name : String(localized: "Space \(i + 1)")
        case .tab(let i): String(localized: "Tab \(i + 1)")
        case .lastTab: String(localized: "Last Tab")
        // No key has the others.
        default: ""
        }
    }
}
#endif
