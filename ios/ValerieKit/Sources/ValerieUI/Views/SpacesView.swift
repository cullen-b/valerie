#if canImport(UIKit)
import SwiftUI
import ValerieCore

/// What the alert with a name field is for.
enum SpaceNaming: Equatable { case new, rename(String) }

extension Browser {
    /// What holding a space's name or icon offers.
    func menu(forSpace i: Int) -> [MenuEntry] {
        guard state.spaces.indices.contains(i), state.spaces[i].kind != .private else { return [] }
        let name = state.spaces[i].name
        guard !hides(i) else { return [MenuEntry(title: "Unlock…", symbol: "lock.open") { self.unlockSpaces() }] }
        guard config.mobile.spaceEditing else {
            return config.mobile.spaceColors ? [MenuEntry(title: "Color…", symbol: "paintpalette") { self.pickColors(for: i) }] : []
        }
        var out = [MenuEntry(title: "Rename…", symbol: "pencil") { self.naming = .rename(name) },
                   MenuEntry(title: config.mobile.spaceColors ? "Color and Icon…" : "Icon…", symbol: "paintpalette") { (self.coloring, self.sheet) = (name, .space) },
                   MenuEntry(title: "New Space…", symbol: "plus") { self.naming = .new }]
        if canRemoveSpace(i) { out.append(MenuEntry(title: "Remove Space…", symbol: "trash", destructive: true) { self.removingSpace = name }) }
        return out
    }

    /// The place of a space that you can change.
    func editable(_ name: String?) -> Int? { name.flatMap { n in state.spaces.firstIndex { $0.kind != .private && $0.name == n } } }

    func tabCount(in i: Int) -> Int { state.savedTabs(in: i).count + state.spaces[i].today.count }
}

/// Asks for a space's name, and before one goes. Over the page and inside a sheet, because an alert only shows on what's in front.
struct SpaceQuestions: ViewModifier {
    var inSheet: Bool
    @Environment(Browser.self) private var browser
    @State private var name = ""
    /// What you typed when that name was taken.
    @State private var taken: String?

    func body(content: Content) -> some View {
        let front = (browser.sheet != nil) == inSheet
        content
            .alert(title, isPresented: Binding(get: { front && browser.naming != nil }, set: { if !$0 { browser.naming = nil } }), presenting: browser.naming) { n in
                TextField("Name", text: $name).textInputAutocapitalization(.words).accessibilityIdentifier("space-name")
                Button("Cancel", role: .cancel) { taken = nil }
                Button(n == .new ? "Add" : "Rename") { save(n) }
            } message: { _ in
                if let taken { Text("There’s already a space called “\(taken)”.") }
            }
            .onChange(of: browser.naming, initial: true) { _, n in
                guard taken == nil, front, let n else { return }
                if case .rename(let old) = n { name = old } else { name = "" }
            }
            .alert("Remove “\(browser.removingSpace ?? "")”?", isPresented: Binding(get: { front && browser.removingSpace != nil }, set: { if !$0 { browser.removingSpace = nil } }), presenting: browser.removingSpace) { n in
                Button("Remove Space", role: .destructive) { remove(n) }
                Button("Cancel", role: .cancel) {}
            } message: { n in warning(n) }
    }

    private var title: LocalizedStringKey { browser.naming == .new ? "New Space" : "Rename Space" }

    private func save(_ n: SpaceNaming) {
        let clean = BrowserState.cleanName(name)
        taken = nil
        guard !clean.isEmpty else { return }
        switch n {
        case .new:
            guard let i = browser.addSpace(clean) else { return again(n, clean) }
            // From the list of spaces its page opens; from the tabs you go there.
            if inSheet { browser.coloring = browser.state.spaces[i].name } else { browser.go(toSpace: i) }
        case .rename(let old):
            if let i = browser.editable(old), !browser.renameSpace(i, to: clean) { again(n, clean) }
        }
    }

    /// Once this alert is gone.
    private func again(_ n: SpaceNaming, _ name: String) {
        taken = name
        browser.feel(.failed)
        Task {
            try? await Task.sleep(for: .seconds(0.4))
            browser.naming = n
        }
    }

    private func remove(_ n: String) {
        guard let i = browser.editable(n) else { return }
        let looks = browser.coloring == n
        browser.removeSpace(i)
        guard looks else { return }
        // Its page goes with it.
        if browser.sheet == .space { browser.sheet = nil } else { withAnimation { browser.coloring = nil } }
    }

    private func warning(_ n: String) -> Text {
        let count = browser.editable(n).map(browser.tabCount) ?? 0
        let tabs = count == 0 ? Text("It has no tabs.") : count == 1 ? Text("Its tab closes, and stays in Recently Closed for a while.") : Text("Its \(count) tabs close, and stay in Recently Closed for a while.")
        return browser.sync.isOn ? tabs + Text(verbatim: " ") + Text("The space goes away on your other devices too.") : tabs
    }
}

/// "Spaces" in Settings: all of them in your order. Tap one to change it, drag it to move it.
struct SpacesView: View {
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look

    var body: some View {
        List {
            Section {
                ForEach(browser.state.spaces.indices.filter { browser.state.spaces[$0].kind != .private }.map { (i: $0, space: browser.state.spaces[$0]) }, id: \.space.key) { row($0.i, $0.space) }
                    .onMove(perform: move).deleteDisabled(true)
            } footer: {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Tap a space to change it, or drag it to where you want it. The order is only for this \(UIDevice.current.localizedModel).")
                    if browser.sync.isOn { Text("New spaces, names, icons and colors reach your other devices once a computer with Valerie has synced.") }
                }
                .foregroundStyle(look.dim)
            }
            .listRowBackground(look.tile)
        }
        // The handles are always there, so nobody has to look for a way to reorder.
        .environment(\.editMode, .constant(.active))
        .scrollContentBackground(.hidden).background(Backdrop().ignoresSafeArea())
        .navigationTitle("Spaces").navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .primaryAction) { Button("New Space", systemImage: "plus") { browser.naming = .new }.accessibilityIdentifier("new-space") } }
        .navigationDestination(isPresented: Binding(get: { browser.coloring != nil }, set: { if !$0 { browser.coloring = nil } })) { SpaceEditor() }
    }

    private func row(_ i: Int, _ s: Space) -> some View {
        let count = browser.tabCount(in: i)
        return Button { if browser.hides(i) { browser.unlockSpaces { browser.coloring = s.name } } else { browser.coloring = s.name } } label: {
            HStack(spacing: 14) {
                SpaceTile(space: i, size: 42)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: s.name).font(.body.weight(.medium)).foregroundStyle(look.text).lineLimit(1)
                    Text(count == 0 ? "No tabs" : count == 1 ? "1 tab" : "\(count) tabs").font(.footnote).monospacedDigit().foregroundStyle(look.dim)
                }
                Spacer(minLength: 0)
                if browser.isLocked(i) { Image(systemName: "lock.fill").font(.footnote).foregroundStyle(look.dim).accessibilityLabel("Locked") }
            }
            .padding(.vertical, 4).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityElement(children: .combine).accessibilityAddTraits(.isButton).accessibilityIdentifier("space-\(s.name)")
    }

    private func move(_ from: IndexSet, _ to: Int) {
        guard let a = from.first else { return }
        browser.edit { $0.moveSpace(from: a, to: to > a ? to - 1 : to) }
        browser.feel(.drop)
    }
}

/// One space: its name, color and icon. The page wears the space's look, so you see what you pick.
struct SpaceEditor: View {
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var outside
    /// Which one it was while the page slides away.
    @State private var last: String?

    var body: some View {
        let i = browser.editable(browser.coloring ?? last)
        let look = i.map(browser.theme(at:)) ?? outside
        Form {
            if let i {
                Section { SpaceHead(space: i).id(browser.state.spaces[i].kind) }.listRowBackground(Color.clear).listRowInsets(EdgeInsets())
                if browser.config.mobile.spaceColors {
                    Section("Color") { SpaceSwatches(space: i).padding(.vertical, 10) }.listRowBackground(look.tile)
                }
                Section("Icon") { SpaceIconPicker(space: i).padding(.vertical, 10) }.listRowBackground(look.tile)
                if browser.config.mobile.spaceLock {
                    Section {
                        Toggle("Lock with \(Browser.proof)", isOn: Binding(get: { browser.isLocked(i) }, set: { browser.setLock($0, for: i) })).foregroundStyle(look.text).accessibilityIdentifier("space-lock")
                    } footer: {
                        Text("Asks before it shows this space, each time you come back to Valerie. Until then its tabs aren’t in search either. Pages you visited still show in History. Only on this \(UIDevice.current.localizedModel).").foregroundStyle(look.dim)
                    }
                    .listRowBackground(look.tile)
                }
                if browser.canRemoveSpace(i) {
                    Section { Button("Remove Space", role: .destructive) { browser.removingSpace = browser.state.spaces[i].name } }.listRowBackground(look.tile)
                } else {
                    Section {} footer: {
                        Text(browser.state.spaces[i].kind == .mobile ? "This space is only on phones and tablets, and can’t be removed here." : "This is your only space, so it can’t be removed.").foregroundStyle(look.dim)
                    }
                }
            }
        }
        .environment(\.look, look).tint(look.accentText)
        .scrollContentBackground(.hidden).background(Backdrop().environment(\.look, look).ignoresSafeArea())
        .scrollDismissesKeyboard(.interactively)
        .environment(\.colorScheme, look.scheme)
        .navigationTitle(Text(verbatim: i.map { browser.state.spaces[$0].name } ?? "")).navigationBarTitleDisplayMode(.inline)
        .onChange(of: browser.coloring, initial: true) { if let c = browser.coloring { last = c } }
    }
}

/// The space as it looks, with its name to type over.
private struct SpaceHead: View {
    var space: Int
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @State private var name = ""
    /// Whose name that is: by the time it's saved, another space can be in its place.
    @State private var whose = ""
    @FocusState private var typing: Bool

    var body: some View {
        let now = browser.state.spaces.indices.contains(space) ? browser.state.spaces[space].name : ""
        let free = browser.canName(name, at: space) || BrowserState.cleanName(name).isEmpty
        VStack(spacing: 14) {
            SpaceTile(space: space, size: 88)
            TextField("Name", text: $name).font(.title3.weight(.semibold)).multilineTextAlignment(.center).foregroundStyle(look.text)
                .submitLabel(.done).textInputAutocapitalization(.words).focused($typing).onSubmit { typing = false }
                .padding(.horizontal, 16).frame(minHeight: 48).background(look.tile, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .accessibilityLabel("Name").accessibilityIdentifier("space-name")
            if !free { Text("There’s already a space called “\(BrowserState.cleanName(name))”.").font(.footnote).foregroundStyle(look.text) }
        }
        .frame(maxWidth: .infinity).padding(.bottom, 4)
        .onChange(of: now, initial: true) { (name, whose) = (now, now) }
        .onChange(of: typing) { if !typing { save() } }
        .onDisappear { save() }
    }

    /// A name that can't be used goes back to what it was.
    private func save() {
        guard name != whose else { return }
        if let i = browser.state.spaces.firstIndex(where: { $0.kind != .private && $0.name == whose }), browser.renameSpace(i, to: name) {
            whose = browser.state.spaces[i].name
        }
        name = whose
    }
}

/// The first letter of its name, a symbol, or an emoji.
private struct SpaceIconPicker: View {
    var space: Int
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @ScaledMetric(relativeTo: .body) private var width = 44.0
    @State private var own = ""

    private static let icons = ["●", "✦", "◆", "■", "▲", "✿", "❖", "✎", "♪", "☾", "∞", "⌘",
                                "🏡", "💼", "🎓", "📚", "🛒", "🎮", "🎬", "🎧", "🧳", "🍳", "🌱", "💪", "🧪", "💡", "💰", "🐶"]

    var body: some View {
        let icon = browser.icon(at: space), name = browser.state.spaces.indices.contains(space) ? browser.state.spaces[space].name : ""
        VStack(alignment: .leading, spacing: 12) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: width), spacing: 6)], spacing: 6) {
                choice("", name, icon.isEmpty, "First letter")
                ForEach(Self.icons, id: \.self) { choice($0, name, icon == $0, nil) }
            }
            HStack {
                Text("Your Own Icon").fontWeight(!icon.isEmpty && !Self.icons.contains(icon) ? .semibold : .regular)
                Spacer()
                TextField("Emoji", text: $own).multilineTextAlignment(.trailing).frame(maxWidth: 120, minHeight: 44).accessibilityIdentifier("own-icon")
            }
            .foregroundStyle(look.text)
        }
        .onAppear { if !icon.isEmpty, !Self.icons.contains(icon) { own = icon } }
        .onChange(of: own) {
            // Only the last one typed counts, so a new one takes the place of the old one.
            guard own != browser.icon(at: space), let c = own.last(where: { !$0.isWhitespace }) else { return }
            if own != String(c) { own = String(c) } else { browser.setIcon(own, for: space) }
        }
    }

    private func choice(_ icon: String, _ name: String, _ on: Bool, _ label: LocalizedStringKey?) -> some View {
        Button {
            own = ""
            browser.setIcon(icon, for: space)
            browser.feel(.snap)
        } label: {
            SpaceIcon(icon: icon, name: name, size: 20).foregroundStyle(on ? look.accentText : look.text)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(on ? look.active : .clear, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay { if on { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(look.accentText, lineWidth: 2) } }
                .contentShape(Rectangle())
        }
        .buttonStyle(.press).accessibilityLabel(label.map { Text($0) } ?? Text(verbatim: icon)).accessibilityAddTraits(on ? .isSelected : []).accessibilityIdentifier("icon-\(icon.isEmpty ? "letter" : icon)")
    }
}

/// The same page from the menu of a space's name or icon.
struct SpaceSheet: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            SpaceEditor().toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
        .presentationBackground { Backdrop().ignoresSafeArea() }
    }
}
#endif
