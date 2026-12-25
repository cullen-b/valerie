#if canImport(UIKit)
import SwiftUI
import ValerieCore

/// Settings, VPN: Tailscale inside Valerie, and shortcuts for every other VPN.
struct VPNSettings: View {
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @State private var leaving = false

    private var vpn: VPN { browser.vpn }

    var body: some View {
        Form {
            tailscale.listRowBackground(look.tile)
            Section {
                ForEach(browser.state.spaces.filter { $0.kind != .private }.map(\.name), id: \.self) { name in
                    NavigationLink { SpaceShortcuts(space: name) } label: {
                        LabeledContent { Text(verbatim: vpn.shortcuts(in: name).on.isEmpty ? String(localized: "Off") : vpn.shortcuts(in: name).on).lineLimit(1) } label: { Text(verbatim: name) }
                    }
                    .accessibilityIdentifier("vpn-space-\(name)")
                }
                Picker("Turn on", selection: Binding(get: { vpn.when }, set: { vpn.when = $0 })) {
                    Text("With a button").tag(VPNConfig.When.button)
                    Text("When a page opens").tag(VPNConfig.When.open)
                }
                .accessibilityIdentifier("vpn-when")
            } header: { Text("Other VPNs, by space") } footer: {
                vpn.when == .button ? Text("For ZeroTier, WireGuard, NordVPN and any other VPN app. When a page in the space doesn’t load, a button there runs the shortcut that turns the VPN on. It goes off again when you leave the space.") :
                    Text("For ZeroTier, WireGuard, NordVPN and any other VPN app: a shortcut turns it on when you open a page in a space, and off when you leave the space.")
            }
            .listRowBackground(look.tile)
            Section { NavigationLink("Licenses") { Licenses() } }.listRowBackground(look.tile)
        }
        .scrollContentBackground(.hidden).background(Backdrop().ignoresSafeArea())
        .navigationTitle("VPN").navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Sign out of Tailscale?", isPresented: $leaving, titleVisibility: .visible) {
            Button("Sign Out", role: .destructive) { Task { await vpn.signOut() } }
        } message: { Text("Valerie leaves your tailnet. The Tailscale app isn’t affected.") }
    }

    @ViewBuilder private var tailscale: some View {
        Section {
            if vpn.device.signedIn {
                LabeledContent("Status") { status }
                if !vpn.name.isEmpty { LabeledContent("This device") { Text(verbatim: vpn.name).textSelection(.enabled) } }
                Picker("Connect", selection: Binding(get: { vpn.connect }, set: { vpn.connect = $0 })) {
                    Text("For Tailscale links").tag(VPNConfig.Connect.links)
                    Text("While Valerie is open").tag(VPNConfig.Connect.open)
                    Text("By hand").tag(VPNConfig.Connect.off)
                }
                if case .signIn = vpn.phase { Button("Sign In Again") { vpn.signIn() } }
                if vpn.phase == .off { Button("Connect") { vpn.start() } } else { Button("Disconnect") { vpn.stop(byHand: true) } }
                Button("Sign Out", role: .destructive) { leaving = true }
            } else {
                Button { vpn.signIn() } label: {
                    HStack {
                        Text("Sign In to Tailscale")
                        Spacer()
                        if vpn.phase == .connecting { ProgressView() }
                    }
                }
                .disabled(vpn.phase == .connecting)
                if case .failed(let why) = vpn.phase { Text(verbatim: why).foregroundStyle(look.dim) }
                if vpn.phase == .approval { Text("Waiting for someone to approve this device").foregroundStyle(look.dim) }
            }
        } header: { Text("Tailscale") } footer: {
            Text("Opens your tailnet’s pages without the Tailscale app. Valerie joins your tailnet as a device of its own, and only Tailscale addresses go through it.")
        }
    }

    @ViewBuilder private var status: some View {
        switch vpn.phase {
        case .off: Text("Not connected")
        case .connecting: ProgressView()
        case .on: Text("Connected")
        case .signIn: Text("Signed out")
        case .approval: Text("Waiting for approval")
        case .failed(let why): Text(verbatim: why).multilineTextAlignment(.trailing)
        }
    }
}

private struct SpaceShortcuts: View {
    var space: String
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @Environment(\.openURL) private var openURL
    @State private var pair = VPNShortcuts()
    @State private var picking: WritableKeyPath<VPNShortcuts, String>?

    var body: some View {
        Form {
            Section {
                field("Turn on with", \.on, id: "vpn-on")
                field("Turn off with", \.off, id: "vpn-off")
            } footer: { browser.vpn.listsShortcuts ? Text("Two shortcuts from the Shortcuts app. Choose None in both for no VPN here.") : Text("The names of two shortcuts, exactly as in the Shortcuts app. Leave both empty for no VPN here.") }
            .listRowBackground(look.tile)
            Section {
                Button("Try Turning On") { browser.vpn.run(clean.on) }.disabled(clean.on.isEmpty)
                Button("Try Turning Off") { browser.vpn.run(clean.off) }.disabled(clean.off.isEmpty)
            }
            .listRowBackground(look.tile)
            Section {
                Text("1. Tap Make a Shortcut and add the action “Set VPN”.")
                Text("2. Pick Connect and your VPN, and give the shortcut a name.")
                Text("3. Make another one with Disconnect.")
                Button("Make a Shortcut") { openURL(URL(string: "shortcuts://create-shortcut")!) }
            } header: { Text("How to make them") } footer: { Text("Your screen shows the Shortcuts app for a moment each time one runs. iOS doesn’t let one app switch another app’s VPN directly.") }
            .listRowBackground(look.tile)
        }
        .scrollContentBackground(.hidden).background(Backdrop().ignoresSafeArea())
        .navigationTitle(Text(verbatim: space)).navigationBarTitleDisplayMode(.inline)
        // A sheet and not another page: this page saves when it goes away.
        .sheet(isPresented: Binding(get: { picking != nil }, set: { if !$0 { picking = nil } })) {
            if let picking { ShortcutPicker(name: Binding(get: { pair[keyPath: picking] }, set: { pair[keyPath: picking] = $0 }), title: picking == \.on ? "Turn on with" : "Turn off with") }
        }
        .onAppear { pair = browser.vpn.shortcuts(in: space) }
        .onDisappear {
            guard clean != browser.vpn.shortcuts(in: space) else { return }
            browser.vpn.setShortcuts(clean, in: space)
            browser.vpn.look()
        }
    }

    private var clean: VPNShortcuts { VPNShortcuts(on: pair.on.trimmingCharacters(in: .whitespaces), off: pair.off.trimmingCharacters(in: .whitespaces)) }

    @ViewBuilder private func field(_ title: LocalizedStringKey, _ which: WritableKeyPath<VPNShortcuts, String>, id: String) -> some View {
        if browser.vpn.listsShortcuts {
            Button { picking = which } label: {
                HStack {
                    LabeledContent(title) { pair[keyPath: which].isEmpty ? Text("None") : Text(verbatim: pair[keyPath: which]) }
                    Image(systemName: "chevron.up.chevron.down").font(.footnote).foregroundStyle(look.dim).accessibilityHidden(true)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain).accessibilityIdentifier(id)
        } else {
            LabeledContent(title) {
                TextField("Shortcut’s name", text: $pair[dynamicMember: which]).multilineTextAlignment(.trailing).autocorrectionDisabled().textInputAutocapitalization(.never).accessibilityIdentifier(id)
            }
        }
    }
}

/// The shortcuts that Valerie knows of, from your computers and from its own shortcut on this device. Any other name can be typed.
private struct ShortcutPicker: View {
    @Binding var name: String
    var title: LocalizedStringKey
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    private var typed: String { search.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        let all = browser.vpn.shortcutNames, found = typed.isEmpty ? all : all.filter { $0.localizedStandardContains(typed) }
        NavigationStack {
            Form {
                Section {
                    if typed.isEmpty { row("", Text("None")) }
                    // The one in use stays in the list when nothing sends its name any more.
                    if typed.isEmpty, !name.isEmpty, !all.contains(name) { row(name, Text(verbatim: name)) }
                    ForEach(found, id: \.self) { row($0, Text(verbatim: $0)) }
                    if !typed.isEmpty, !found.contains(typed) { row(typed, Text("Use “\(typed)”")) }
                }
                .listRowBackground(look.tile)
                if typed.isEmpty {
                    Section {
                        if let file = Self.helper { ShareLink("Add Valerie’s Shortcut", item: file) }
                        Button("Refresh the List", systemImage: "arrow.clockwise") { browser.vpn.askForNames() }
                    } header: { Text("Is one missing?") } footer: {
                        browser.vpn.noNames ? Text("The list didn’t come. Add Valerie’s shortcut first, and keep its name: \(VPNSwitch.helper)") :
                            Text("A Mac with Valerie sends its shortcuts here by itself. Without one, tap Add Valerie’s Shortcut and then Shortcuts, once. After that, refreshing gets the names of the shortcuts on this device; tap Always Allow when iOS asks. You can also type any name in the search.")
                    }
                    .listRowBackground(look.tile)
                }
            }
            .scrollContentBackground(.hidden).background(Backdrop().ignoresSafeArea())
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search or type a name")
            .autocorrectionDisabled().textInputAutocapitalization(.never)
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }

    private static let helper = Bundle.module.url(forResource: VPNSwitch.helper, withExtension: "shortcut")

    private func row(_ value: String, _ label: Text) -> some View {
        Button {
            name = value
            dismiss()
        } label: {
            HStack {
                label
                Spacer()
                if value == name { Image(systemName: "checkmark").foregroundStyle(look.accentText).accessibilityHidden(true) }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain).accessibilityAddTraits(value == name ? .isSelected : [])
    }
}

/// The licenses of the open-source projects that Tailscale inside Valerie is made of.
private struct Licenses: View {
    @State private var parts: [String] = []

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 20) { ForEach(parts.indices, id: \.self) { Text(verbatim: parts[$0]).font(.caption.monospaced()) } }.padding(20)
        }
        .background(Backdrop().ignoresSafeArea())
        .navigationTitle("Licenses").navigationBarTitleDisplayMode(.inline)
        .task {
            let file = Bundle.module.url(forResource: "vpn-licenses", withExtension: "txt")
            parts = await Task.detached { file.flatMap { try? String(contentsOf: $0, encoding: .utf8) }?.components(separatedBy: "\n\n\n") ?? [] }.value
        }
    }
}
#endif
