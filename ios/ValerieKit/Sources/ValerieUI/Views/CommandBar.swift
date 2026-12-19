#if canImport(UIKit)
import SwiftUI
import ValerieCore

/// Search, addresses, open tabs, saved tabs, history and other devices in one field. On a phone it grows up from the
/// keyboard with the best match nearest your thumb; with more room it floats near the top like the desktop's.
struct CommandBarLayer: View {
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @Environment(\.horizontalSizeClass) private var width

    var body: some View {
        ZStack {
            if let mode = browser.commandBar {
                Color.black.opacity(look.light ? 0.2 : 0.45).ignoresSafeArea().onTapGesture { browser.commandBar = nil }
                    .accessibilityLabel("Close").accessibilityAddTraits(.isButton).transition(.opacity)
                CommandBar(mode: mode, floats: width == .regular)
                    .transition(width == .regular ? .scale(scale: 0.97).combined(with: .opacity) : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(Motion.fade, value: browser.commandBar)
    }
}

private struct CommandBar: View {
    var mode: CommandBarMode
    var floats: Bool
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @State private var text = ""
    @State private var edited = false
    @State private var search = CommandSearch([])
    @State private var suggestions: [String] = []

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 26, style: .continuous)
        let rows = results
        VStack(spacing: 0) {
            if floats { field; line }
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(floats ? rows : rows.reversed()) { item in
                        ResultRow(item: item, best: item.id == rows.first?.id && edited) { choose(item) }
                    }
                }
                .padding(8)
            }
            .scrollIndicators(.hidden).defaultScrollAnchor(floats ? .top : .bottom).scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.never)
            .frame(maxHeight: floats ? 420 : 396).fixedSize(horizontal: false, vertical: true)
            if !edited, mode == .thisTab, browser.activeTab != nil { PageActions() }
            if !floats { line; field }
        }
        .background { Backdrop().clipShape(shape) }
        .overlay(shape.strokeBorder(look.light ? Color.white.opacity(0.7) : .white.opacity(0.12), lineWidth: 0.75).allowsHitTesting(false))
        .clipShape(shape)
        .shadow(color: .black.opacity(0.3), radius: 28, y: 10)
        .frame(maxWidth: 600).padding(.horizontal, 8).padding(.bottom, floats ? 0 : 8).padding(.top, floats ? 72 : 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: floats ? .top : .bottom)
        .onAppear {
            if mode == .thisTab { text = browser.activeTab.flatMap { browser.state.tabs[$0]?.url } ?? "" }
            search = CommandSearch(items())
        }
        .task(id: text) {
            guard edited, browser.space.kind != .private, browser.config.mobile.searchSuggestions else { return suggestions = [] }
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            let found = await Suggestions.fetch(text.trimmingCharacters(in: .whitespaces), searchEngine: browser.searchEngine)
            if !Task.isCancelled { suggestions = found }
        }
        .accessibilityElement(children: .contain)
        .accessibilityAction(.escape) { browser.commandBar = nil }
    }

    private var line: some View { Rectangle().fill(look.line).frame(height: 1) }

    private var field: some View {
        HStack(spacing: 4) {
            AddressField(text: $text, edited: $edited, look: look) { choose(results.first) }
                .frame(minHeight: 54)
            if !text.isEmpty {
                Button { text = ""; edited = true } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 18)).foregroundStyle(look.dim).target() }
                    .buttonStyle(.press).accessibilityLabel("Clear text")
            }
        }
        .padding(.leading, 20).padding(.trailing, text.isEmpty ? 20 : 6)
    }

    private var query: String { edited ? text : "" }

    private var results: [CommandItem] {
        var rows = search.results(for: query, limit: 14)
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty, let go = rows.first else { return rows }
        let extra = suggestions.map { CommandItem(kind: .suggestion, title: $0, url: "") }
        // Right under what you typed, but after a tab or page that clearly matches.
        rows = [go] + rows.dropFirst().prefix(5) + extra + rows.dropFirst(6)
        return rows
    }

    /// Open tabs first, then saved ones, other devices and history. Private tabs only see themselves.
    private func items() -> [CommandItem] {
        let s = browser.state, hidden = browser.space.kind == .private
        func tab(_ id: TabID, _ kind: CommandItem.Kind, _ space: Space) -> CommandItem? {
            guard let t = s.tabs[id], id != browser.activeTab else { return nil }
            return CommandItem(kind: kind, title: t.displayTitle, url: t.url, detail: space.name)
        }
        if hidden { return browser.space.today.compactMap { tab($0, .tab($0), browser.space) } }
        var out: [CommandItem] = []
        let order = [s.activeSpace] + s.spaces.indices.filter { $0 != s.activeSpace }
        for i in order where s.spaces[i].kind != .private {
            out += s.spaces[i].today.sorted { (s.tabs[$0]?.lastActive ?? 0) > (s.tabs[$1]?.lastActive ?? 0) }.compactMap { tab($0, .tab($0), s.spaces[i]) }
        }
        out = Array(out.prefix(80))
        for i in order where s.spaces[i].kind != .private {
            out += BrowserState.ids(in: s.spaces[i].pinned + s.spaces[i].kept).compactMap { tab($0, .saved($0), s.spaces[i]) }
        }
        out += s.favorites.compactMap { tab($0, .saved($0), browser.space) }
        out += browser.fromOtherDevices.map { CommandItem(kind: .synced(device: $0.device), title: $0.tab.title, url: $0.tab.url, detail: $0.device) }
        out += browser.history.entries.prefix(2000).map { CommandItem(kind: .history, title: $0.title.isEmpty ? Routing.site($0.url) : $0.title, url: $0.url, visits: $0.visits) }
        out += s.closed.prefix(100).map { CommandItem(kind: .closed($0.id), title: $0.tab.displayTitle, url: $0.tab.url) }
        return out
    }

    private func choose(_ item: CommandItem?) {
        let newTab = mode == .newTab || browser.activeTab == nil
        guard let item else { return browser.commandBar = nil }
        if !edited, mode == .thisTab, item.id == results.first?.id, text == browser.activeTab.flatMap({ browser.state.tabs[$0]?.url }) {
            // Return on the untouched address just loads it again.
            browser.activePage?.reload()
        } else {
            switch item.kind {
            case .go, .suggestion: browser.go(item.title, newTab: newTab)
            case .tab(let id), .saved(let id): browser.go(to: id)
            case .closed(let id): browser.reopen(id)
            case .history, .synced: newTab ? { _ = browser.open(item.url, title: item.title) }() : browser.go(item.url, newTab: false)
            }
        }
        browser.commandBar = nil
        browser.drawerOpen = false
    }
}

private struct ResultRow: View {
    var item: CommandItem
    var best: Bool
    var run: () -> Void
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look

    var body: some View {
        Button(action: run) {
            HStack(spacing: 12) {
                mark.frame(width: 24)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: item.title).font(.body).foregroundStyle(look.text).lineLimit(1)
                    if let d = detail { Text(verbatim: d).font(.caption).foregroundStyle(look.dim).lineLimit(1) }
                }
                Spacer(minLength: 0)
                if let tag { Text(tag).font(.caption).foregroundStyle(look.dim).lineLimit(1).layoutPriority(-1) }
            }
            .padding(.horizontal, 12).frame(minHeight: 50)
            .background(best ? look.active : .clear, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.press).accessibilityElement(children: .combine)
    }

    @ViewBuilder private var mark: some View {
        switch item.kind {
        case .go(let address): Image(systemName: address ? "arrow.up.forward" : "magnifyingglass").font(.system(size: 16, weight: .semibold)).foregroundStyle(look.accentText)
        case .suggestion: Image(systemName: "magnifyingglass").font(.system(size: 15)).foregroundStyle(look.dim)
        default: SiteIcon(url: item.url, title: item.title, size: 24, fetches: false)
        }
    }

    private var detail: String? {
        switch item.kind {
        case .go(let address): address ? String(localized: "Open this address") : String(localized: "Search")
        case .suggestion: nil
        default: Routing.site(item.url)
        }
    }

    private var tag: String? {
        switch item.kind {
        case .tab, .saved, .synced: item.detail
        case .closed: String(localized: "Closed")
        default: nil
        }
    }
}

/// The page's own actions, one tap from its address.
private struct PageActions: View {
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look

    var body: some View {
        if let id = browser.activeTab, let tab = browser.state.tabs[id], let page = browser.activePage {
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    chip("Copy Link", "doc.on.doc") { browser.copy(tab.url) }
                    chip("Share", "square.and.arrow.up") { after { page.share() } }
                    chip("Find", "doc.text.magnifyingglass") { after { page.web.findInteraction?.presentFindNavigator(showingReplace: false) } }
                    if browser.state.place(of: id)?.section == .today, !browser.isPrivate(id) { chip("Pin", "pin") { browser.move(id, to: .pinned) } }
                    chip(tab.desktopSite ? "Mobile Site" : "Desktop Site", tab.desktopSite ? "iphone" : "desktopcomputer") { browser.setDesktopSite(!tab.desktopSite, for: id) }
                }
                .padding(.horizontal, 14)
            }
            .scrollIndicators(.hidden).padding(.bottom, 12)
        }
    }

    /// The sheet or find bar can only come up once the keyboard and this bar are gone.
    private func after(_ run: @escaping () -> Void) { Task { try? await Task.sleep(for: .milliseconds(250)); run() } }

    private func chip(_ title: LocalizedStringKey, _ symbol: String, _ run: @escaping () -> Void) -> some View {
        Button { browser.commandBar = nil; run() } label: {
            Label(title, systemImage: symbol).font(.subheadline.weight(.medium)).foregroundStyle(look.text).padding(.horizontal, 14).frame(minHeight: 44)
                .background(look.tile, in: Capsule())
        }
        .buttonStyle(.press)
    }
}

/// A text field that opens with its address selected and the right keyboard.
private struct AddressField: UIViewRepresentable {
    @Binding var text: String
    @Binding var edited: Bool
    var look: Theme
    var submit: () -> Void

    final class Field: UITextField {
        private var appeared = false
        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil, !appeared else { return }
            appeared = true
            becomeFirstResponder()
            Task { selectAll(nil) }
        }
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: AddressField
        init(_ p: AddressField) { parent = p }
        func textFieldShouldReturn(_ f: UITextField) -> Bool {
            parent.submit()
            return false
        }
        func changed(_ f: UITextField) {
            parent.edited = true
            parent.text = f.text ?? ""
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> Field {
        let f = Field(), c = context.coordinator
        f.delegate = c
        f.addAction(UIAction { [weak f] _ in if let f { c.changed(f) } }, for: .editingChanged)
        f.keyboardType = .webSearch
        f.returnKeyType = .go
        f.autocorrectionType = .no
        f.autocapitalizationType = .none
        f.spellCheckingType = .no
        f.smartQuotesType = .no
        f.smartDashesType = .no
        f.enablesReturnKeyAutomatically = true
        f.adjustsFontForContentSizeCategory = true
        f.font = .preferredFont(forTextStyle: .body)
        f.accessibilityIdentifier = "address"
        f.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return f
    }

    func updateUIView(_ f: Field, context: Context) {
        context.coordinator.parent = self
        if f.text != text { f.text = text }
        f.textColor = UIColor(look.fg)
        f.tintColor = UIColor(look.accentText)
        f.keyboardAppearance = look.light ? .light : .dark
        f.attributedPlaceholder = NSAttributedString(string: String(localized: "Search or go to a site"), attributes: [.foregroundColor: UIColor(look.fg).withAlphaComponent(0.5)])
    }
}
#endif
