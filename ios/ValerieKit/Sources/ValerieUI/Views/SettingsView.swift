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
                        if browser.sync.status == .locked { NavigationLink("Enter Passphrase") { setup } }
                        Button("Sync Now") { Task { await browser.sync.run() } }.disabled(browser.sync.status == .working)
                        Button("Stop Syncing", role: .destructive) { leaving = true }
                    } else {
                        NavigationLink("Sync With My Computer") { setup }
                    }
                } header: { Text("Sync") } footer: {
                    Text("Spaces, themes and routes come from Valerie on your computer.")
                }
                .listRowBackground(look.tile)

                Section("This phone") {
                    LabeledContent("Name") { TextField(UIDevice.current.name, text: $browser.device.name).multilineTextAlignment(.trailing) }
                    Picker("Search with", selection: $browser.device.searchEngine) {
                        Text("Same as computer").tag("")
                        ForEach(Self.engines, id: \.url) { Text(verbatim: $0.name).tag($0.url) }
                        if !browser.device.searchEngine.isEmpty, !Self.engines.contains(where: { $0.url == browser.device.searchEngine }) {
                            Text(verbatim: Routing.site(browser.device.searchEngine)).tag(browser.device.searchEngine)
                        }
                    }
                }
                .listRowBackground(look.tile)

                Section {
                    Button("Clear History and Website Data", role: .destructive) { clearing = true }
                } footer: {
                    Text(verbatim: "Valerie \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")")
                }
                .listRowBackground(look.tile)
            }
            .scrollContentBackground(.hidden).background(Backdrop().ignoresSafeArea())
            .navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
        .confirmationDialog("Clear history and website data?", isPresented: $clearing, titleVisibility: .visible) {
            Button("Clear", role: .destructive) { Task { dismiss(); await browser.clearEverything() } }
        } message: { Text("You’ll be signed out of websites on this phone. Your spaces and saved tabs stay.") }
        .confirmationDialog("Stop syncing this phone?", isPresented: $leaving, titleVisibility: .visible) {
            Button("Stop Syncing", role: .destructive) { browser.sync.disconnect() }
        } message: { Text("Your tabs stay on this phone and on your other devices.") }
    }

    private var setup: some View {
        ScrollView { SyncForm { dismiss() }.padding(22) }.foregroundStyle(look.text).background(Backdrop().ignoresSafeArea()).navigationTitle("Sync")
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
