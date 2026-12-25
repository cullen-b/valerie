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
                        LabeledContent(browser.sync.route?.startsHere == true ? "Through" : "Repo") { Text(verbatim: browser.sync.home ?? "") }
                        LabeledContent("Last synced") { status }
                        if browser.sync.asksPassphrase { row(browser.sync.status == .locked ? "Enter Passphrase" : "Choose a Passphrase") }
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
                    Toggle("Left-Handed", isOn: Binding(get: { browser.leftHanded }, set: { browser.device.leftHanded = $0 })).accessibilityIdentifier("left-handed")
                    Picker("Search with", selection: $browser.device.searchEngine) {
                        Text(browser.sync.isOn ? "Same as computer" : "Standard").tag("")
                        ForEach(Self.engines, id: \.url) { Text(verbatim: $0.name).tag($0.url) }
                        if !browser.device.searchEngine.isEmpty, !Self.engines.contains(where: { $0.url == browser.device.searchEngine }) {
                            Text(verbatim: Routing.site(browser.device.searchEngine)).tag(browser.device.searchEngine)
                        }
                    }
                    Picker("In private tabs", selection: $browser.device.privateSearchEngine) {
                        let usual = browser.config.mobile.privateSearchEngine
                        if usual.isEmpty { Text("The same").tag("") } else { Text(verbatim: Self.engines.first { $0.url == usual }?.name ?? Routing.site(usual)).tag("") }
                        ForEach(Self.engines.filter { $0.url != usual }, id: \.url) { Text(verbatim: $0.name).tag($0.url) }
                    }
                    .accessibilityIdentifier("private-search")
                    Picker("Ask AI with", selection: Binding(get: { browser.askAI }, set: { browser.device.askAI = $0 })) {
                        ForEach(browser.config.siteSearch.assistants(with: browser.askAI), id: \.self) { Text(verbatim: $0).tag($0) }
                        Text("Off").tag("")
                    }
                    .accessibilityIdentifier("ask-ai")
                }
                .listRowBackground(look.tile)

                if browser.config.mobile.spaceEditing {
                    Section { NavigationLink("Spaces") { SpacesView() } }.listRowBackground(look.tile)
                } else if browser.config.mobile.spaceColors {
                    Section { NavigationLink("Space Colors") { SpaceColorsView() } }.listRowBackground(look.tile)
                }

                if browser.config.mobile.customizes || !browser.config.mobile.code.isEmpty { Section { NavigationLink("Customize Valerie") { CustomizeView() } }.listRowBackground(look.tile) }

                Section {
                    if browser.config.mobile.historyButton { NavigationLink("History") { HistoryView() } }
                    if browser.config.mobile.readingList { NavigationLink("Reading List") { ReadingListView() } }
                    if browser.config.logins.enabled { NavigationLink("Passwords") { PasswordsView() } }
                    NavigationLink("Downloads") { DownloadsView() }
                    if browser.config.mobile.adBlockingButton { NavigationLink("Ad Blocking") { AdBlockingView() } }
                    if browser.extensions.works { NavigationLink("Extensions") { ExtensionsView() } }
                    NavigationLink("VPN") { VPNSettings() }
                    if browser.config.mobile.iconChoice, UIApplication.shared.supportsAlternateIcons { NavigationLink("App Icon") { IconView() } }
                    if browser.config.mobile.importButton { NavigationLink("Import from Another Browser") { ImportView() } }
                }
                .listRowBackground(look.tile)

                if DeviceModel.couldRun, browser.config.mobile.onDeviceAI {
                    Section {
                        Toggle("On-Device AI", isOn: Binding(get: { !browser.device.aiOff }, set: { browser.device.aiOff = !$0 }))
                    } footer: {
                        Text("Filters the list on a page, compares tabs and answers questions about a page, all with Apple’s model. Nothing you read leaves this \(UIDevice.current.localizedModel). Tap the address to use it.")
                    }
                    .listRowBackground(look.tile)
                }

                if browser.agents.isOn { AgentRow().listRowBackground(look.tile) }
                if Browser.canBeDefault { DefaultBrowserRow().listRowBackground(look.tile) }

                Section { NavigationLink("Usage Numbers") { UsageNumbersView() } }.listRowBackground(look.tile)

                Section {
                    Button("Take the Tour") {
                        dismiss()
                        browser.startTour()
                    }
                    Button("What’s New") {
                        dismiss()
                        browser.openNews()
                    }
                    if browser.config.mobile.reportButton { Button("Report a Bug") { browser.reportBug() } }
                } footer: {
                    if browser.config.mobile.reportButton, browser.shakeReports { Text("You can also shake your \(UIDevice.current.localizedModel) to report a bug.") }
                }
                .listRowBackground(look.tile)

                Section {
                    Button("Clear History and Website Data", role: .destructive) { clearing = true }
                } footer: {
                    Text(verbatim: "Valerie \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "") (\(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""))")
                }
                .listRowBackground(look.tile)

                if browser.config.mobile.tips { TipsRow() }

                if browser.config.mobile.websiteLink {
                    Section {} footer: {
                        Button {
                            dismiss()
                            browser.open("https://cullen-b.github.io/valerie/")
                        } label: {
                            Text("Valerie’s Website").underline().foregroundStyle(look.text).frame(minHeight: 44).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).font(.footnote).accessibilityAddTraits(.isLink).accessibilityIdentifier("website-link").frame(maxWidth: .infinity)
                    }
                }
            }
            .scrollContentBackground(.hidden).background(Backdrop().ignoresSafeArea())
            .task { if browser.config.mobile.tips { await browser.tips.look() } }
            .navigationDestination(isPresented: $setup) { SyncPage { dismiss() } }
            .navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large], selection: $height).presentationDragIndicator(.visible)
        // What shows below the page while the sheet grows.
        .presentationBackground { Backdrop().ignoresSafeArea() }
        // The steps, the button and the field all fit at full height.
        .onChange(of: setup) { if setup { height = .large } }
        .modifier(ClearData(asking: $clearing))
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
