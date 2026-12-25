#if canImport(UIKit)
import SwiftUI
import ValerieCore

extension Browser {
    /// Your own scripts, buttons and widgets with code that this phone hasn't allowed yet.
    var codeToAllow: [CustomCode] { config.mobile.code.filter { !asks.allowed.contains($0.id) } }

    /// Opens the place to ask for a change, about what you held if that's how you came.
    func customize(about: String = "") {
        askAbout = about
        sheet = .customize
    }

    /// Off to your computer's AI with it, at the next sync, which is now.
    func ask(_ text: String, about: String = "") {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return customize(about: about) }
        asks.add(text, about: about, context: askContext)
        feel(.snap)
        sync.soon(after: 0)
        if sheet != .customize { say("Sent to your computer", action: ("Show", { [weak self] in self?.customize() })) }
    }

    func takeBack(_ id: String) {
        asks.undo(id)
        feel(.snap)
        sync.soon(after: 0)
    }

    func callOff(_ id: String) {
        asks.cancel(id)
        feel(.snap)
        sync.soon(after: 0)
    }

    /// What the AI needs to know about the screen. A private tab's site stays out of it.
    private var askContext: String {
        var out = [UIDevice.current.localizedModel, canSplit ? "wide screen" : "narrow screen", look.light ? "light theme" : "dark theme"]
        out.append(space.kind == .private ? "in private tabs" : "in the space \(space.name)")
        if space.kind != .private, let id = activeTab, let t = state.tabs[id], !Routing.site(t.url).isEmpty { out.append("on the site \(Routing.site(t.url))") }
        if activeTab == nil { out.append("on the space's start page") }
        return out.joined(separator: ", ")
    }

    /// What computers say in their files. The settings they changed have been taken in before this.
    func heard(_ devices: [DeviceTabs]) {
        var next = asks
        let news = next.heard(devices)
        if next != asks { asks = next }
        guard let e = news.last, let a = e.answer else { return }
        feel(a.state == "done" ? .done : .failed)
        guard sheet != .customize else { return }
        let show = (label: LocalizedStringResource("Show"), run: { [weak self] in self?.customize() } as () -> Void)
        if a.state != "done" { return say(a.state == "failed" && e.ask.undo.isEmpty ? String(localized: "That change didn’t work") : a.text, action: show) }
        if !codeToAllow.isEmpty { return say("Ready. It needs your OK to run", action: show) }
        // An undo needs nothing more; an answer without a change is an explanation, which can be long.
        say(a.text, action: a.undo ? ("Undo", { [weak self] in self?.takeBack(e.id) }) : e.ask.undo.isEmpty ? show : nil)
    }

    /// Lets code of yours run on this phone, or stops it. The page on screen shows the difference at once.
    func allow(_ code: CustomCode, _ on: Bool) {
        asks.allow(code.id, on)
        applyScripts()
        guard code.kind == .script, let page = activePage, let host = page.web.url?.host()?.lowercased() else { return }
        if code.sites.contains(where: { $0 == "*" || host == $0 || host.hasSuffix("." + $0) }) { page.reload() }
    }
}

/// "Change This…" in the menu of a button or a tile: what it's about, in words that the AI finds the setting by.
struct ChangeThis: View {
    var about: String
    @Environment(Browser.self) private var browser
    init(_ about: String) { self.about = about }
    var body: some View {
        if browser.offersChanges { Button("Change This…", systemImage: "wand.and.stars") { browser.customize(about: about) } }
    }
}

extension Browser {
    /// Without sync there's no computer to ask, so menus don't offer it.
    var offersChanges: Bool { config.mobile.customizes && config.mobile.customizeInMenus && sync.isOn }
    func changeThis(_ about: String) -> [MenuEntry] {
        offersChanges ? [MenuEntry(title: "Change This…", symbol: "wand.and.stars") { self.customize(about: about) }] : []
    }
}

/// Ask your computer's AI for a change, see what came of the ones before, and allow code of your own.
struct CustomizeSheet: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            CustomizeView().toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
        .presentationBackground { Backdrop().ignoresSafeArea() }
    }
}

struct CustomizeView: View {
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @State private var text = ""
    @State private var setup = false
    @FocusState private var typing: Bool

    var body: some View {
        let code = browser.config.mobile.code, open = browser.codeToAllow
        Form {
            if browser.config.mobile.customizes { compose }
            if !open.isEmpty {
                Section { ForEach(open) { CodeRow(code: $0) } } header: { Text("Needs your OK") } footer: {
                    Text("This code can read and change the pages it runs on. Look at it first if you’re not sure where it came from.")
                }
                .listRowBackground(look.tile)
            }
            if !browser.asks.shown.isEmpty {
                Section("Recent") { ForEach(browser.asks.shown.prefix(15)) { AskRow(entry: $0) { text = $0; typing = true } } }.listRowBackground(look.tile)
            }
            if code.count > open.count {
                Section("Allowed on this \(UIDevice.current.localizedModel)") { ForEach(code.filter { browser.asks.allowed.contains($0.id) }) { CodeRow(code: $0) } }.listRowBackground(look.tile)
            }
        }
        .scrollContentBackground(.hidden).background(Backdrop().ignoresSafeArea())
        .navigationTitle("Customize Valerie").navigationBarTitleDisplayMode(.inline)
        .navigationDestination(isPresented: $setup) { SyncPage { setup = false } }
        .onAppear { if ready, open.isEmpty, browser.asks.shown.isEmpty || !browser.askAbout.isEmpty { typing = true } }
        .onDisappear { if browser.sheet != .customize { browser.askAbout = "" } }
    }

    private var ready: Bool { browser.sync.isOn && browser.sync.status != .locked && !browser.sync.needsPassphrase }

    @ViewBuilder private var compose: some View {
        Section {
            if ready {
                if !browser.askAbout.isEmpty {
                    HStack {
                        Label { Text(verbatim: browser.askAbout) } icon: { Image(systemName: "scope") }.font(.subheadline).foregroundStyle(look.accentText)
                        Spacer(minLength: 0)
                        Button { browser.askAbout = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(look.dim).target() }
                            .buttonStyle(.press).accessibilityLabel("Not about this")
                    }
                    .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 8))
                }
                TextField(browser.askAbout.isEmpty ? "What should be different?" : "What should be different about it?", text: $text, axis: .vertical)
                    .lineLimit(2...6).focused($typing).accessibilityIdentifier("ask-text")
                Button("Send to Your Computer") { send() }.disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty).accessibilityIdentifier("ask-send")
            } else if browser.sync.isOn, browser.sync.status != .locked {
                Text("Choose a sync passphrase in Valerie on your computer first (“Sync Passphrase” in its command bar), so that nobody else can ask for changes.")
            } else {
                Button(browser.sync.isOn ? "Enter Passphrase" : "Set Up Sync") { setup = true }
            }
        } footer: {
            if ready {
                Text("The AI on your computer makes the change. For example: “Make the bar smaller”, “Add a button that opens this page in Google Translate”, “Hide Shorts on YouTube”.")
            } else if !browser.sync.isOn {
                Text("The AI on your computer can change how Valerie looks and works here. It needs sync with a computer that has Valerie.")
            }
        }
        .listRowBackground(look.tile)
    }

    private func send() {
        browser.ask(text, about: browser.askAbout)
        withAnimation(Motion.move) { (text, browser.askAbout, typing) = ("", "", false) }
    }
}

private struct AskRow: View {
    var entry: Asks.Entry
    /// Puts the words back in the field.
    var again: (String) -> Void
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look

    var body: some View {
        // "No computer has it yet" comes with time, not with a sync.
        TimelineView(.periodic(from: .now, by: entry.isOpen || browser.asks.undoing(entry.id) != nil ? 10 : 3600)) { _ in
            let state = browser.asks.state(entry), undoing = browser.asks.undoing(entry.id), stuck = undoing.map { browser.asks.waitsLong($0) } ?? false
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: entry.ask.text).foregroundStyle(look.text)
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        if entry.isOpen || undoing != nil { ProgressView().controlSize(.mini) }
                        words(state, undoing: undoing != nil, stuck: stuck)
                    }
                    .font(.footnote).foregroundStyle(look.dim)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if entry.isOpen {
                    button("Cancel") { browser.callOff(entry.id) }
                } else if stuck, let undoing {
                    button("Cancel") { browser.callOff(undoing.id) }
                } else if entry.answer?.undo == true, undoing == nil {
                    button("Undo") { browser.takeBack(entry.id) }
                } else if state == .failed || state == .cancelled {
                    button("Edit") { again(entry.ask.text) }
                }
            }
            .animation(Motion.fade, value: state)
        }
        .accessibilityElement(children: .contain).accessibilityIdentifier("ask")
    }

    private func button(_ title: LocalizedStringKey, _ run: @escaping () -> Void) -> some View {
        Button(title, action: run).font(.subheadline.weight(.semibold)).foregroundStyle(look.accentText).buttonStyle(.press).target()
    }

    private func words(_ s: Asks.State, undoing: Bool, stuck: Bool) -> Text {
        if stuck { return Text("Waiting for the computer that made this change") }
        if undoing { return Text("Changing it back…") }
        return switch s {
        case .sending: Text("Sending…")
        case .waiting(let long): long ? Text("Waiting for a computer that’s on, with Valerie open and an AI set up") : Text("Sent to your computer")
        case .working: Text("Your computer is on it…")
        case .cancelled: Text("Cancelled")
        case .done, .failed: Text(verbatim: entry.answer?.text ?? "")
        }
    }
}

private struct CodeRow: View {
    var code: CustomCode
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look

    var body: some View {
        Toggle(isOn: Binding(get: { browser.asks.allowed.contains(code.id) }, set: { on in withAnimation(Motion.move) { browser.allow(code, on) } })) {
            Text(verbatim: code.name.isEmpty ? String(localized: "Widget") : code.name).foregroundStyle(look.text)
            Text(place).font(.footnote).foregroundStyle(look.dim)
        }
        .accessibilityIdentifier("allow-code")
        DisclosureGroup("Show the Code") {
            Text(verbatim: code.code).font(.caption.monospaced()).foregroundStyle(look.text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.subheadline).tint(look.accentText)
    }

    private var place: LocalizedStringKey {
        switch code.kind {
        case .script: code.sites.contains("*") ? "Runs on every website" : "Runs on \(code.sites.joined(separator: ", "))"
        case .button: "Runs on the page you’re on when you use this button"
        case .widget: "A widget on the start page. It can load things from the web"
        }
    }
}
#endif
