#if canImport(UIKit)
import SwiftUI
import ValerieCore

/// First launch: clean up a page, bring your bookmarks, pick your spaces' colors, sync with a computer if you like, and then the few things
/// that only you can say. `SetupStep` has the order. Then two swipes to try, and the search field.
struct Welcome: View {
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @State private var step: SetupStep?
    /// The way to sync whose own steps show.
    @State private var route: SyncRoute?
    @State private var space: Int?
    @State private var importing = false
    @State private var imported = false

    private var place: SetupPlace {
        let m = browser.config.mobile
        var p = SetupPlace()
        (p.cleanPage, p.bookmarks, p.colors) = (m.setupCleanPage, m.setupBookmarks && m.importButton, m.spaceColors && m.asksSpaceColors)
        // Not again when the setup starts over after sync is on already.
        (p.sync, p.synced) = (m.setupSync && (!browser.sync.isOn || step == .sync), browser.sync.isOn)
        (p.notify, p.defaultBrowser, p.usage) = (browser.agents.asksAtSetup, browser.asksDefaultAtSetup, browser.asksUsageAtSetup)
        return p
    }

    var body: some View {
        let now = step ?? SetupStep.after(nil, in: place)
        ZStack {
            Backdrop().ignoresSafeArea()
            // From the bottom up, where your thumb is; taller than the screen, it scrolls.
            GeometryReader { g in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        switch now {
                        case .cleanPage: CleanPage { go(on: .cleanPage) }
                        case .bookmarks: bookmarks
                        case .colors: colors
                        case .sync: if let route { sync(route) } else { chooseSync }
                        case .spaces: ready
                        case .notify: NotifyAsk { go(on: .notify) }
                        case .defaultBrowser: DefaultBrowserAsk {
                                browser.device.askedDefaultAtSetup = true
                                go(on: .defaultBrowser)
                            }
                        case .usage: UsageAsk { go(on: .usage) }
                        case nil: Color.clear.frame(height: 1).onAppear { done() }
                        }
                    }
                    .frame(maxWidth: 460).padding(.horizontal, 26).padding(.top, 34).padding(.bottom, 18)
                    .frame(maxWidth: .infinity, minHeight: g.size.height, alignment: .bottom)
                }
                .scrollBounceBehavior(.basedOnSize).scrollIndicators(.hidden).scrollDismissesKeyboard(.interactively)
            }
            .id(route == nil ? now?.rawValue ?? -1 : -2)
            .transition(.opacity)
        }
        .overlay(alignment: .top) { if let now { Progress(now.progress(in: place)).padding(.top, 10) } }
        .foregroundStyle(look.text)
        .animation(Motion.move, value: now)
        .animation(Motion.move, value: route)
    }

    private func go(on from: SetupStep) {
        route = nil
        if let next = SetupStep.after(from, in: place) { step = next } else { done() }
    }

    private func head(_ title: LocalizedStringKey, _ text: LocalizedStringKey) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.title.weight(.bold)).accessibilityAddTraits(.isHeader)
            Text(text).font(.body).foregroundStyle(look.dim)
        }
        .fixedSize(horizontal: false, vertical: true).padding(.bottom, 24)
    }

    private func symbol(_ name: String) -> some View {
        Image(systemName: name).font(.system(size: 34, weight: .medium)).foregroundStyle(look.accentText)
            .frame(width: 64, height: 64).background(look.tile, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .padding(.bottom, 20).accessibilityHidden(true)
    }

    private func skip(_ title: LocalizedStringKey, _ action: @escaping () -> Void) -> some View {
        Button(title, action: action).font(.body.weight(.medium)).foregroundStyle(look.dim).frame(maxWidth: .infinity, minHeight: 48).buttonStyle(.press).padding(.top, 6)
    }

    private func onward(_ from: SetupStep) -> some View {
        WideButton(SetupStep.after(from, in: place) == nil ? "Start Browsing" : "Continue", prominent: true) { go(on: from) }.accessibilityIdentifier("setup-next")
    }

    // MARK: what you bring

    @ViewBuilder private var bookmarks: some View {
        symbol(imported ? "checkmark" : "bookmark")
        if imported {
            head("Your things are here", "You can bring more from another browser any time, in Settings.")
            onward(.bookmarks)
        } else {
            head("Bring your bookmarks", "From Safari, or from a file that Chrome, Firefox, Edge or another browser saved. History and passwords can come too. All of it is read on this \(UIDevice.current.localizedModel).")
            WideButton("Choose What to Bring", prominent: true) { importing = true }
            skip("Not Now") { go(on: .bookmarks) }.accessibilityIdentifier("setup-skip")
                .sheet(isPresented: $importing) {
                    NavigationStack {
                        ImportView { imported = true }.toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { importing = false } } }
                    }
                    .environment(browser).environment(\.look, look).tint(look.accentText).preferredColorScheme(look.scheme)
                }
        }
    }

    // MARK: sync

    @ViewBuilder private var chooseSync: some View {
        symbol("laptopcomputer.and.iphone")
        head("Valerie on your computer, too?", "Sync your spaces, saved tabs and colors, and pick up here what you left open there. What’s on this \(UIDevice.current.localizedModel) stays.")
        Choices {
            ForEach(browser.sync.routes) { r in Choice(r.title, r.detail, symbol: r.symbol) { route = r } }
        }
        .task { await browser.sync.lookForWays() }
        skip("Not Now") { go(on: .sync) }.accessibilityIdentifier("setup-skip")
    }

    @ViewBuilder private func sync(_ way: SyncRoute) -> some View {
        Button { route = nil } label: { Label("Back", systemImage: "chevron.backward").font(.body.weight(.medium)).frame(minHeight: 44).contentShape(Rectangle()) }
            .foregroundStyle(look.dim).buttonStyle(.press)
        Text(way.title).font(.title.weight(.bold)).accessibilityAddTraits(.isHeader).padding(.top, 2).padding(.bottom, 10)
        way.form { go(on: .sync) }
        skip("Not Now") { go(on: .sync) }.accessibilityIdentifier("setup-skip")
    }

    // MARK: your spaces

    private var picksColors: Bool { browser.config.mobile.spaceColors && browser.config.mobile.asksSpaceColors }
    private var picker: some View {
        SpaceColorPicker(chosen: Binding(get: { space ?? browser.state.activeSpace }, set: { space = $0 })).padding(.bottom, 26)
    }

    @ViewBuilder private var colors: some View {
        head("Make it yours", "Each space keeps its own tabs. Tap one, then the color you want for it.")
        picker
        onward(.colors)
    }

    @ViewBuilder private var ready: some View {
        if picksColors {
            head("Your spaces are here", "They stay the same here and on your computer from now on. Tap one to change its color.")
            picker
            onward(.spaces)
        } else { icons }
    }

    @ViewBuilder private var icons: some View {
        HStack(spacing: 14) {
            ForEach(Array(browser.state.spaces.prefix(6).enumerated()), id: \.offset) { i, s in
                let t = browser.theme(at: i)
                SpaceIcon(icon: browser.icon(at: i), name: s.name, size: 20).foregroundStyle(t.accentText).frame(width: 46, height: 46)
                    .background(LinearGradient(colors: [Color(t.bg1), Color(t.bg2)], startPoint: .top, endPoint: .bottom), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(look.line))
            }
        }
        .padding(.bottom, 22).accessibilityHidden(true)
        head("Your spaces are here", "They stay the same here and on your computer from now on.")
        onward(.spaces)
    }

    private func done() {
        guard !browser.device.welcomed else { return }
        withAnimation(Motion.move) { browser.device.welcomed = true }
        browser.countUse()
        browser.startFirstTour()
    }
}

/// How far you are.
private struct Progress: View {
    var at: Int, of: Int
    @Environment(\.look) private var look

    init(_ p: (at: Int, of: Int)) { (at, of) = p }

    var body: some View {
        HStack(spacing: 6) {
            ForEach(0..<of, id: \.self) { i in Capsule().fill(i == at ? look.tint : look.text.opacity(i < at ? 0.4 : 0.16)).frame(width: i == at ? 22 : 7, height: 7) }
        }
        .animation(Motion.move, value: at)
        .accessibilityElement(children: .ignore).accessibilityLabel("Step \(at + 1) of \(of)")
    }
}

/// A few things to pick from, all equal.
struct Choices<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View { VStack(spacing: 10) { content } }
}

struct Choice: View {
    var title: LocalizedStringKey
    var detail: LocalizedStringKey
    var symbol: String
    var action: () -> Void
    @Environment(\.look) private var look

    init(_ title: LocalizedStringKey, _ detail: LocalizedStringKey, symbol: String, action: @escaping () -> Void) {
        (self.title, self.detail, self.symbol, self.action) = (title, detail, symbol, action)
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: symbol).font(.title3.weight(.medium)).foregroundStyle(look.accentText).frame(width: 28)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.body.weight(.semibold))
                    Text(detail).font(.subheadline).foregroundStyle(look.dim)
                }
                .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(look.dim)
            }
            .padding(.horizontal, 16).padding(.vertical, 14).frame(minHeight: 76)
            .background(look.tile, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        .buttonStyle(.press).accessibilityLabel(title).accessibilityHint(detail)
    }
}
#endif
