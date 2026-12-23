#if canImport(UIKit)
import SwiftUI
import ValerieCore

/// Only what belongs to this phone. Everything else is in the settings your computer syncs.
struct SettingsView: View {
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @Environment(\.dismiss) private var dismiss
    @State private var clearing = false
    @State private var leaving = false
    @State private var setup = false
    @State private var height = PresentationDetent.medium

    private static let engines: [(name: String, url: String)] = [
        ("Google", "https://www.google.com/search?q=%s"), ("DuckDuckGo", "https://duckduckgo.com/?q=%s"), ("Bing", "https://www.bing.com/search?q=%s"),
        ("Kagi", "https://kagi.com/search?q=%s"), ("Brave", "https://search.brave.com/search?q=%s"),
    ]

    var body: some View {
        @Bindable var browser = browser
        NavigationStack {
            Form {
                Section {
                    if browser.sync.isOn {
                        LabeledContent("Repo") { Text(verbatim: browser.sync.repo ?? "") }
                        LabeledContent("Last synced") { status }
                        if browser.sync.status == .locked { row("Enter Passphrase") }
                        if case .failed = browser.sync.status { row("Fix Sync") }
                        Button("Sync Now") { Task { await browser.sync.runByHand() } }.disabled(browser.sync.status == .working)
                        Button("Stop Syncing", role: .destructive) { leaving = true }
                    } else {
                        row("Set Up Sync")
                    }
                } header: { Text("Sync") } footer: {
                    if browser.sync.isOn {
                        Text("Spaces, themes and routes come from Valerie on your computer.")
                    } else {
                        Text("Brings your spaces, themes and tabs from Valerie on your computer, and keeps them the same.")
                    }
                }
                .listRowBackground(look.tile)

                Section("This \(UIDevice.current.localizedModel)") {
                    LabeledContent("Name") { TextField(UIDevice.current.name, text: $browser.device.name).multilineTextAlignment(.trailing) }
                    Picker("Search with", selection: $browser.device.searchEngine) {
                        Text(browser.sync.isOn ? "Same as computer" : "Standard").tag("")
                        ForEach(Self.engines, id: \.url) { Text(verbatim: $0.name).tag($0.url) }
                        if !browser.device.searchEngine.isEmpty, !Self.engines.contains(where: { $0.url == browser.device.searchEngine }) {
                            Text(verbatim: Routing.site(browser.device.searchEngine)).tag(browser.device.searchEngine)
                        }
                    }
                }
                .listRowBackground(look.tile)

                if browser.config.mobile.customizes || !browser.config.mobile.code.isEmpty { Section { NavigationLink("Customize Valerie") { CustomizeView() } }.listRowBackground(look.tile) }

                Section {
                    NavigationLink("Downloads") { DownloadsView() }
                    NavigationLink("VPN") { VPNSettings() }
                }
                .listRowBackground(look.tile)

                if DeviceModel.couldRun, browser.config.mobile.onDeviceAI {
                    Section {
                        Toggle("On-Device AI", isOn: Binding(get: { !browser.device.aiOff }, set: { browser.device.aiOff = !$0 }))
                    } footer: {
                        Text("Filters the list on a page and compares tabs with Apple’s model. Nothing you read leaves this \(UIDevice.current.localizedModel). Tap the address to use it.")
                    }
                    .listRowBackground(look.tile)
                }

                if browser.agents.isOn { AgentRow().listRowBackground(look.tile) }
                if Browser.canBeDefault { DefaultBrowserRow().listRowBackground(look.tile) }

                Section {
                    Button("Take the Tour") {
                        dismiss()
                        browser.startTour()
                    }
                }
                .listRowBackground(look.tile)

                Section {
                    Button("Clear History and Website Data", role: .destructive) { clearing = true }
                } footer: {
                    Text(verbatim: "Valerie \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "") (\(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""))")
                }
                .listRowBackground(look.tile)
            }
            .scrollContentBackground(.hidden).background(Backdrop().ignoresSafeArea())
            .navigationDestination(isPresented: $setup) { SyncPage { dismiss() } }
            .navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large], selection: $height).presentationDragIndicator(.visible)
        // What shows below the page while the sheet grows.
        .presentationBackground { Backdrop().ignoresSafeArea() }
        // The steps, the button and the field all fit at full height.
        .onChange(of: setup) { if setup { height = .large } }
        .confirmationDialog("Clear history and website data?", isPresented: $clearing, titleVisibility: .visible) {
            Button("Clear", role: .destructive) { Task { dismiss(); await browser.clearEverything() } }
        } message: { Text("You’ll be signed out of websites on this \(UIDevice.current.localizedModel). Your spaces and saved tabs stay.") }
        .confirmationDialog("Stop syncing this \(UIDevice.current.localizedModel)?", isPresented: $leaving, titleVisibility: .visible) {
            Button("Stop Syncing", role: .destructive) { browser.sync.disconnect() }
        } message: { Text("Your tabs stay on this \(UIDevice.current.localizedModel) and on your other devices.") }
    }

    /// Opens the setup. It isn't a link, because its row goes away while the setup is still open.
    private func row(_ title: LocalizedStringKey) -> some View {
        Button { setup = true } label: {
            HStack {
                Text(title).foregroundStyle(look.text)
                Spacer()
                Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(look.dim)
            }
            .contentShape(Rectangle())
        }
    }

    @ViewBuilder private var status: some View {
        switch browser.sync.status {
        case .working: ProgressView()
        case .locked: Text("Needs your passphrase")
        case .failed(let words): Text(verbatim: words).multilineTextAlignment(.trailing)
        default:
            if let t = browser.device.lastSync { Text(Date(timeIntervalSince1970: Double(t)), style: .relative) } else { Text("Not yet") }
        }
    }
}
#endif
