#if canImport(UIKit)
import SwiftUI
import ValerieCore

/// The lists that ads and trackers are blocked with: those in your settings, which this phone can leave out, and its own.
struct AdBlockingView: View {
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @State private var typed = ""
    @State private var problem: String?

    private var blocker: Blocker { browser.blocker }
    private var here: String { UIDevice.current.localizedModel }

    var body: some View {
        @Bindable var browser = browser
        let theirs = browser.config.filterLists.compactMap(AdLists.address)
        Form {
            Section {
                LabeledContent("Last refreshed") {
                    if let at = blocker.state.refreshed(blocker.settings.lists) { Text(Date(timeIntervalSince1970: Double(at)), format: .relative(presentation: .named)) } else { Text("Not yet") }
                }
                Button { blocker.check(byHand: true) } label: {
                    HStack {
                        Text(blocker.working ? "Refreshing…" : "Refresh Now")
                        Spacer()
                        if blocker.working { ProgressView() }
                    }
                }
                .disabled(blocker.working || blocker.settings.lists.isEmpty).accessibilityIdentifier("refresh-lists")
            } footer: { Text(about) }
            .listRowBackground(look.tile)
            if !theirs.isEmpty {
                Section {
                    ForEach(theirs, id: \.self) { l in
                        Toggle(isOn: Binding(get: { !browser.device.adListsOff.contains(l) }, set: { on in
                            browser.device.adListsOff.removeAll { $0 == l }
                            if !on { browser.device.adListsOff.append(l) }
                        })) { row(l) }
                    }
                } header: { Text("From Your Settings") } footer: { Text("Turning one off counts only for this \(here).") }
                .listRowBackground(look.tile)
            }
            Section {
                ForEach(browser.device.adLists, id: \.self) { l in
                    row(l)
                        .swipeActions { Button("Remove", role: .destructive) { remove(l) } }
                        .contextMenu {
                            Button("Copy Link", systemImage: "doc.on.doc") { browser.copy(l) }
                            Button("Remove", systemImage: "trash", role: .destructive) { remove(l) }
                        }
                }
                HStack {
                    TextField("Address of a list", text: $typed)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .submitLabel(.done).onSubmit(add).accessibilityIdentifier("list-address")
                    Button("Add", action: add).disabled(typed.trimmingCharacters(in: .whitespaces).isEmpty).accessibilityIdentifier("add-list")
                }
                if let problem { Text(problem).font(.footnote).foregroundStyle(.red) }
            } header: { Text("Only on This \(here)") } footer: { Text("A hosts file, or a list in Adblock or uBlock form. You’ll find many at filterlists.com.") }
            .listRowBackground(look.tile)
        }
        .scrollContentBackground(.hidden).background(Backdrop().ignoresSafeArea())
        .navigationTitle("Ad Blocking").navigationBarTitleDisplayMode(.inline)
        .onChange(of: typed) { problem = nil }
    }

    private var about: String {
        if !blocker.settings.on { return String(localized: "Ad blocking is off in your settings. You can turn it on for a site in Page Tools.") }
        let days = Int(browser.config.filterDays.rounded(.up))
        return switch browser.config.mobile.adListDownloads {
        case .any: String(localized: "New copies are downloaded every \(days) days.")
        case .wifi: String(localized: "New copies are downloaded every \(days) days, on Wi-Fi.")
        case .never: String(localized: "New copies are downloaded only when you tap Refresh Now.")
        }
    }

    private func row(_ l: String) -> some View {
        let s = blocker.state.lists[l], site = Routing.site(l), name = URL(string: l)?.lastPathComponent ?? ""
        return VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: s?.title ?? (name.isEmpty || name == "/" ? site : name)).lineLimit(2)
            Text(verbatim: site).font(.footnote).lineLimit(1).foregroundStyle(look.dim)
            if let p = s?.problem { Text(verbatim: s?.at == nil ? p : String(localized: "\(p). The copy from before is in use.")).font(.footnote).foregroundStyle(.red) }
        }
    }

    private func add() {
        guard let l = AdLists.address(typed) else { return problem = String(localized: "That isn’t a web address.") }
        guard !blocker.settings.lists.contains(l) else { return problem = String(localized: "That list is already here.") }
        // One from the settings that's off here only has to come back.
        if browser.device.adListsOff.contains(l) { browser.device.adListsOff.removeAll { $0 == l } } else { browser.device.adLists.append(l) }
        typed = ""
    }

    private func remove(_ l: String) { browser.device.adLists.removeAll { $0 == l } }
}
#endif
