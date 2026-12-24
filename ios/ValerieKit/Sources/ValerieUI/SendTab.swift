#if canImport(UIKit)
import SwiftUI
import ValerieCore
import ValerieLinks

/// Sending tabs to your other devices, and what happens with theirs. The rules are in ValerieCore/SentTabs.swift.
extension Browser {
    var canSendTab: Bool { config.sendTabs && sync.isOn }

    /// Asks which device a tab goes to: this one, or the one on screen.
    func sendTab(_ id: TabID? = nil) {
        guard config.sendTabs else { return say("Sending tabs is turned off in the settings") }
        guard let id = id ?? activeTab, let tab = state.tabs[id] else { return say("Open a page first") }
        guard !isPrivate(id) else { return say("Private tabs are never sent") }
        guard SentTab.opens(tab.url) else { return say("Only web pages can be sent") }
        guard sync.isOn else { return say("Sending tabs needs sync", action: ("Set Up", { [weak self] in self?.sheet = .sync })) }
        sendingTab = id
        sheet = .sendTab
    }

    func send(_ id: TabID, to d: DeviceTabs) async {
        isSending = true
        defer { isSending = false }
        var sending = Mail.Sending.never
        edit { sending = $0.send(id, to: d.id) }
        switch sending {
        case .goes: break
        case .full: return say("300 sent tabs are waiting already, which is the most. Each makes room after a week")
        case .never: return say("This page can’t be sent")
        }
        saveEverything()
        feel(.snap)
        say("Sending to \(d.name)…")
        // The first may only be the end of a sync that began before this.
        for _ in 0..<2 where state.mail.waits { await sync.run() }
        say(state.mail.waits ? "It goes to \(d.name) as soon as sync works again" : "Sent to \(d.name)")
        if !state.mail.waits { feel(.done) }
    }

    /// Opens what other devices sent here. While the app isn't in front there's nobody to tell, so that waits until you're back.
    func receive(_ devices: [DeviceTabs]) {
        edit { $0.receive(devices, me: device.id, config: config) }
        if UIApplication.shared.applicationState == .active { tellCame() }
    }

    /// Once what hid it is gone, unless the next thing comes right after.
    func tellCameSoon() {
        guard state.mail.hasNews else { return }
        Task {
            try? await Task.sleep(for: .milliseconds(600))
            tellCame()
        }
    }

    /// Waits while something hides the message or would replace it. Until you were told, the tab isn't archived.
    func tellCame() {
        guard state.mail.hasNews, sheet == nil, commandBar == nil, preview == nil, tour == nil, toast == nil, !isSending, device.welcomed,
              !(privateHidden && space.kind == .private), UIApplication.shared.applicationState != .background else { return }
        var came: [(from: String, id: TabID)] = []
        edit { came = $0.tellArrived() }
        guard let last = came.last, let text = state.news(came) else { return }
        feel(.snap)
        say(text, action: ("Open", { [weak self] in self?.go(to: last.id) }))
    }
}

extension DeviceTabs {
    var name: String { device.isEmpty ? String(localized: "another device") : device }
    /// Only phones and tablets write these.
    var isMobile: Bool { mobile != nil || below != nil }
}

/// Which of your devices a tab goes to.
struct SendTabSheet: View {
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let places = Mail.places(browser.devices, me: browser.device.id)
        NavigationStack {
            Form {
                if let id = browser.sendingTab, let tab = browser.state.tabs[id] {
                    Section {
                        HStack(spacing: 12) {
                            SiteIcon(url: tab.url, title: tab.displayTitle, size: 24)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: tab.displayTitle).font(.body.weight(.medium)).lineLimit(2).foregroundStyle(look.text)
                                Text(verbatim: Routing.site(tab.url)).font(.footnote).lineLimit(1).foregroundStyle(look.dim)
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                    .listRowBackground(look.tile)
                    Section {
                        if browser.sync.status == .locked {
                            note("Enter your sync passphrase first, in Settings under Sync.")
                        } else if browser.sync.needsPassphrase {
                            note("Sent tabs travel encrypted, so sync needs a passphrase. Set one in Valerie on your computer.")
                        } else if places.isEmpty {
                            note("No other device has synced yet. Your computers and phones show up here once they sync with the same repo.")
                        } else {
                            ForEach(places, id: \.id) { d in row(d, id) }
                        }
                    } footer: { if places.contains(where: { $0.takes_tabs == true }) { Text("It opens there behind the page, the next time that device syncs. It waits for a week.") } }
                    .listRowBackground(look.tile)
                }
            }
            .scrollContentBackground(.hidden).background(Backdrop().ignoresSafeArea())
            .navigationTitle("Send to Another Device").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
        .presentationBackground { Backdrop().ignoresSafeArea() }
        // The list is as old as the last sync.
        .task { await browser.sync.run(quietly: true) }
    }

    private func note(_ text: LocalizedStringKey) -> some View { Text(text).foregroundStyle(look.dim) }

    private func row(_ d: DeviceTabs, _ id: TabID) -> some View {
        let takes = d.takes_tabs == true
        return Button {
            dismiss()
            Task { await browser.send(id, to: d) }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: d.isMobile ? "iphone" : "laptopcomputer").frame(width: 28).foregroundStyle(takes ? look.accentText : look.dim).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: d.name).foregroundStyle(takes ? look.text : look.dim)
                    Group {
                        if !takes {
                            Text("Needs a newer Valerie there, with sending tabs turned on")
                        } else if d.updated > 0 {
                            // Its clock may be ahead of this one.
                            Text("Last heard from \(min(Date(timeIntervalSince1970: Double(d.updated)), .now), format: .relative(presentation: .named))")
                        }
                    }
                    .font(.footnote).foregroundStyle(look.dim)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .disabled(!takes).accessibilityIdentifier("send-to")
    }
}

/// Handoff: offers the page on screen to your other Apple devices nearby. A view of its own, so that only this follows the address.
struct HandsOff: View {
    var browser: Browser

    private var page: URL? {
        guard browser.config.mobile.handsOff, browser.space.kind != .private, let id = browser.activeTab else { return nil }
        // Anything but a web address would raise an exception.
        return browser.state.tabs[id].flatMap { OutsideRequest.webAddress($0.url) }
    }

    var body: some View {
        Color.clear.userActivity(NSUserActivityTypeBrowsingWeb, element: page) { url, activity in
            activity.webpageURL = url
            activity.isEligibleForHandoff = true
            activity.isEligibleForSearch = false
            activity.isEligibleForPrediction = false
        }
    }
}
#endif
#if canImport(UIKit)
import SwiftUI
import ValerieCore
import ValerieLinks

/// Sending tabs to your other devices, and what happens with theirs. The rules are in ValerieCore/SentTabs.swift.
extension Browser {
    var canSendTab: Bool { config.sendTabs && sync.isOn }

    /// Asks which device a tab goes to: this one, or the one on screen.
    func sendTab(_ id: TabID? = nil) {
        guard config.sendTabs else { return say("Sending tabs is turned off in the settings") }
        guard let id = id ?? activeTab, let tab = state.tabs[id] else { return say("Open a page first") }
        guard !isPrivate(id) else { return say("Private tabs are never sent") }
        guard SentTab.opens(tab.url) else { return say("Only web pages can be sent") }
        guard sync.isOn else { return say("Sending tabs needs sync", action: ("Set Up", { [weak self] in self?.sheet = .sync })) }
        sendingTab = id
        sheet = .sendTab
    }

    func send(_ id: TabID, to d: DeviceTabs) async {
        var sending = Mail.Sending.never
        edit { sending = $0.send(id, to: d.id) }
        switch sending {
        case .goes: break
        case .full: return say("300 sent tabs are waiting already, which is the most. Each makes room after a week")
        case .never: return say("This page can’t be sent")
        }
        saveEverything()
        feel(.snap)
        say("Sending to \(d.name)…")
        // The first may only be the end of a sync that began before this.
        for _ in 0..<2 where state.mail.waits { await sync.run() }
        say(state.mail.waits ? "It goes to \(d.name) as soon as sync works again" : "Sent to \(d.name)")
        if !state.mail.waits { feel(.done) }
    }

    /// Opens what other devices sent here. While the app isn't in front there's nobody to tell, so that waits until you're back.
    func receive(_ devices: [DeviceTabs]) {
        edit { $0.receive(devices, me: device.id, config: config) }
        if UIApplication.shared.applicationState == .active { tellCame() }
    }

    /// Waits while something hides the message or would replace it. Until you were told, the tab isn't archived.
    func tellCame() {
        guard state.mail.hasNews, sheet == nil, commandBar == nil, preview == nil, tour == nil, toast == nil, !isSending, device.welcomed,
              !(privateHidden && space.kind == .private), UIApplication.shared.applicationState != .background else { return }
        var came: [(from: String, id: TabID)] = []
        edit { came = $0.tellArrived() }
        guard let last = came.last, let text = state.news(came) else { return }
        feel(.snap)
        say(text, action: ("Open", { [weak self] in self?.go(to: last.id) }))
    }
}

extension DeviceTabs {
    var name: String { device.isEmpty ? String(localized: "another device") : device }
    /// Only phones and tablets write these.
    var isMobile: Bool { mobile != nil || below != nil }
}

/// Which of your devices a tab goes to.
struct SendTabSheet: View {
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let places = Mail.places(browser.devices, me: browser.device.id)
        NavigationStack {
            Form {
                if let id = browser.sendingTab, let tab = browser.state.tabs[id] {
                    Section {
                        HStack(spacing: 12) {
                            SiteIcon(url: tab.url, title: tab.displayTitle, size: 24)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: tab.displayTitle).font(.body.weight(.medium)).lineLimit(2).foregroundStyle(look.text)
                                Text(verbatim: Routing.site(tab.url)).font(.footnote).lineLimit(1).foregroundStyle(look.dim)
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                    .listRowBackground(look.tile)
                    Section {
                        if browser.sync.status == .locked {
                            note("Enter your sync passphrase first, in Settings under Sync.")
                        } else if browser.sync.needsPassphrase {
                            note("Sent tabs travel encrypted, so sync needs a passphrase. Set one in Valerie on your computer.")
                        } else if places.isEmpty {
                            note("No other device has synced yet. Your computers and phones show up here once they sync with the same repo.")
                        } else {
                            ForEach(places, id: \.id) { d in row(d, id) }
                        }
                    } footer: { if places.contains(where: { $0.takes_tabs == true }) { Text("It opens there behind the page, the next time that device syncs. It waits for a week.") } }
                    .listRowBackground(look.tile)
                }
            }
            .scrollContentBackground(.hidden).background(Backdrop().ignoresSafeArea())
            .navigationTitle("Send to Another Device").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
        .presentationBackground { Backdrop().ignoresSafeArea() }
        // The list is as old as the last sync.
        .task { await browser.sync.run(quietly: true) }
    }

    private func note(_ text: LocalizedStringKey) -> some View { Text(text).foregroundStyle(look.dim) }

    private func row(_ d: DeviceTabs, _ id: TabID) -> some View {
        let takes = d.takes_tabs == true
        return Button {
            dismiss()
            Task { await browser.send(id, to: d) }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: d.isMobile ? "iphone" : "laptopcomputer").frame(width: 28).foregroundStyle(takes ? look.accentText : look.dim).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: d.name).foregroundStyle(takes ? look.text : look.dim)
                    Group {
                        if !takes {
                            Text("Needs a newer Valerie there, with sending tabs turned on")
                        } else if d.updated > 0 {
                            // Its clock may be ahead of this one.
                            Text("Last heard from \(min(Date(timeIntervalSince1970: Double(d.updated)), .now), format: .relative(presentation: .named))")
                        }
                    }
                    .font(.footnote).foregroundStyle(look.dim)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .disabled(!takes).accessibilityIdentifier("send-to")
    }
}

/// Handoff: offers the page on screen to your other Apple devices nearby. A view of its own, so that only this follows the address.
struct HandsOff: View {
    var browser: Browser

    private var page: URL? {
        guard browser.config.mobile.handsOff, browser.space.kind != .private, let id = browser.activeTab else { return nil }
        // Anything but a web address would raise an exception.
        return browser.state.tabs[id].flatMap { OutsideRequest.webAddress($0.url) }
    }

    var body: some View {
        Color.clear.userActivity(NSUserActivityTypeBrowsingWeb, element: page) { url, activity in
            activity.webpageURL = url
            activity.isEligibleForHandoff = true
            activity.isEligibleForSearch = false
            activity.isEligibleForPrediction = false
        }
    }
}
#endif
