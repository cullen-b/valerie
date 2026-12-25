/// A keyboard shortcut from the settings (`keybindings:`), for an iPad or phone with a keyboard attached.
public struct Shortcut: Sendable, Equatable, Identifiable {
    /// The desktop's commands that make sense here, by the names its settings use.
    public enum Command: Sendable, Equatable {
        case search, address, newTab, closeTab, reopenTab, privateTab, copyLink, sidebar, pin, reload, back, forward, find, sync, settings, downloads
        case nextTab, previousTab, nextSpace, previousSpace, endSplit
        case space(Int), tab(Int), lastTab
        // Only for `mobile.buttons` and `mobile.gestures`.
        case home, savePage, share, desktopSite, scan, speak, clearToday, scrollTop, scrollBottom, customize, filterPage, compareTabs
        case pageTools, reader, readLater, readingList, translate, darkPage, printPage, savePDF, biggerText, smallerText, normalText, adBlocking, history, askPage, sendTab, passwords, extensions, report, hideOnPage, miniPlayer, copyMarkdown, tabGrid

        fileprivate static let desktop: [String: Command] = [
            "new_tab": .newTab, "close_tab": .closeTab, "reopen_closed_tab": .reopenTab, "new_private_window": .privateTab, "copy_url": .copyLink,
            "toggle_sidebar": .sidebar, "toggle_pin": .pin, "reload": .reload, "hard_reload": .reload, "back": .back, "forward": .forward,
            "find_in_page": .find, "sync": .sync, "open_config": .settings, "downloads": .downloads, "next_tab": .nextTab, "prev_tab": .previousTab,
            "next_space": .nextSpace, "prev_space": .previousSpace, "unsplit": .endSplit,
            "reader_view": .reader, "translate_page": .translate, "toggle_dark_page": .darkPage, "print": .printPage, "zoom_in": .biggerText,
            "zoom_out": .smallerText, "zoom_reset": .normalText, "history": .history, "extensions": .extensions,
        ]
        private static let phone: [String: Command] = [
            "open_command_bar": .search, "home": .home, "save_page": .savePage, "share": .share, "desktop_site": .desktopSite, "scan": .scan,
            "speak": .speak, "clear_today": .clearToday, "scroll_top": .scrollTop, "scroll_bottom": .scrollBottom, "customize": .customize,
            "filter_page": .filterPage, "compare_tabs": .compareTabs, "page_tools": .pageTools, "read_later": .readLater, "reading_list": .readingList,
            "save_pdf": .savePDF, "toggle_ad_blocking": .adBlocking, "ask_page": .askPage, "send_tab": .sendTab, "passwords": .passwords,
            "submit_issue": .report, "hide_element": .hideOnPage, "mini_player": .miniPlayer, "copy_markdown": .copyMarkdown, "tab_grid": .tabGrid,
        ]

        /// The names that buttons and gestures use (`PHONE_COMMANDS` in src/phone_requests.rs).
        public init?(named name: String) {
            guard let c = Self.desktop[name] ?? Self.phone[name] else { return nil }
            self = c
        }
    }

    public var key: String
    public var command, option, control, shift: Bool
    public var runs: Command
    public var id: String { "\(command)\(option)\(control)\(shift)\(key)" }

    /// nil for a key sequence, a shortcut that's turned off, or a command that only computers have.
    init?(_ keys: String, _ value: YAMLValue) {
        guard !keys.contains(" ") else { return nil }
        var parts = keys.split(separator: "+").map { $0.lowercased() }
        guard let last = parts.popLast() else { return nil }
        command = parts.contains("cmdorctrl") || parts.contains("cmd")
        option = parts.contains("alt")
        control = parts.contains("ctrl")
        shift = parts.contains("shift")
        key = ["equal": "=", "minus": "-", "comma": ",", "period": ".", "slash": "/", "quote": "'"][last] ?? last
        let name = value.string ?? value["cmd"].string ?? "", index = value["index"].string.flatMap(Int.init)
        switch name {
        case "open_command_bar": runs = value["mode"].string == "current" ? .address : .search
        case "switch_space":
            guard let index else { return nil }
            runs = .space(index)
        case "go_to_tab":
            guard let index else { runs = .lastTab; return }
            runs = .tab(index)
        default:
            guard let c = Command.desktop[name] else { return nil }
            runs = c
        }
    }

    /// The bindings in a steady order, with ⌘T for a new tab unless the settings give it another job.
    static func all(_ y: YAMLValue) -> [Shortcut] {
        let bound = y.map ?? [:]
        var out = bound.sorted { $0.key < $1.key }.compactMap { Shortcut($0.key, $0.value) }
        if bound["CmdOrCtrl+T"] == nil, bound["Cmd+T"] == nil, let t = Shortcut("CmdOrCtrl+T", .scalar("new_tab", quoted: false)) { out.append(t) }
        var seen = Set<String>()
        return out.filter { seen.insert($0.id).inserted }
    }
}
