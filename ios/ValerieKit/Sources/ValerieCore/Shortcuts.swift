/// A keyboard shortcut from the settings (`keybindings:`), for an iPad or phone with a keyboard attached.
public struct Shortcut: Sendable, Equatable, Identifiable {
    /// The desktop's commands that make sense here, by the names its settings use.
    public enum Command: Sendable, Equatable {
        case search, address, newTab, closeTab, reopenTab, privateTab, copyLink, sidebar, pin, reload, back, forward, find, sync, settings, downloads
        case nextTab, previousTab, nextSpace, previousSpace, endSplit
        case space(Int), tab(Int), lastTab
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
        case "new_tab": runs = .newTab
        case "close_tab": runs = .closeTab
        case "reopen_closed_tab": runs = .reopenTab
        case "new_private_window": runs = .privateTab
        case "copy_url": runs = .copyLink
        case "toggle_sidebar": runs = .sidebar
        case "toggle_pin": runs = .pin
        case "reload", "hard_reload": runs = .reload
        case "back": runs = .back
        case "forward": runs = .forward
        case "find_in_page": runs = .find
        case "sync": runs = .sync
        case "open_config": runs = .settings
        case "downloads": runs = .downloads
        case "next_tab": runs = .nextTab
        case "prev_tab": runs = .previousTab
        case "next_space": runs = .nextSpace
        case "prev_space": runs = .previousSpace
        case "unsplit": runs = .endSplit
        case "switch_space":
            guard let index else { return nil }
            runs = .space(index)
        case "go_to_tab":
            guard let index else { runs = .lastTab; return }
            runs = .tab(index)
        default: return nil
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
