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
            } header: { Text("Other VPNs, by space") } footer: {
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

    var body: some View {
        Form {
            Section {
                field("Turn on with", $pair.on, id: "vpn-on")
                field("Turn off with", $pair.off, id: "vpn-off")
            } footer: { Text("The names of two shortcuts, exactly as in the Shortcuts app. Leave both empty for no VPN here.") }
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
        .onAppear { pair = browser.vpn.shortcuts(in: space) }
        .onDisappear {
            guard clean != browser.vpn.shortcuts(in: space) else { return }
            browser.vpn.setShortcuts(clean, in: space)
            browser.vpn.look()
        }
    }

    private var clean: VPNShortcuts { VPNShortcuts(on: pair.on.trimmingCharacters(in: .whitespaces), off: pair.off.trimmingCharacters(in: .whitespaces)) }

    private func field(_ title: LocalizedStringKey, _ text: Binding<String>, id: String) -> some View {
        LabeledContent(title) {
            TextField("Shortcut’s name", text: text).multilineTextAlignment(.trailing).autocorrectionDisabled().textInputAutocapitalization(.never).accessibilityIdentifier(id)
        }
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
