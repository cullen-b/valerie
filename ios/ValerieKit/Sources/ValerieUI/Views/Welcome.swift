#if canImport(UIKit)
import SwiftUI
import ValerieCore

/// First launch: choose a way to sync or none, pick your spaces' colors, with sync say whether agents may notify you, say whether Valerie is your
/// default browser, and you're in. Then the tour.
struct Welcome: View {
    private enum Step: Equatable { case choose, sync(SyncRoute), colors, ready, notify, defaultBrowser, usage }
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @State private var step = Step.choose
    @State private var space: Int?

    var body: some View {
        ZStack {
            Backdrop().ignoresSafeArea()
            // From the bottom up, where your thumb is; taller than the screen, it scrolls.
            GeometryReader { g in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        switch step {
                        case .choose: choose
                        case .sync(let route): sync(route)
                        case .colors: colors
                        case .ready: ready
                        case .notify: NotifyAsk { afterNotify() }
                        case .defaultBrowser: DefaultBrowserAsk {
                                browser.device.askedDefaultAtSetup = true
                                afterDefault()
                            }
                        case .usage: UsageAsk { done() }
                        }
                    }
                    .frame(maxWidth: 460).padding(.horizontal, 26).padding(.top, 20).padding(.bottom, 18)
                    .frame(maxWidth: .infinity, minHeight: g.size.height, alignment: .bottom)
                }
                .scrollBounceBehavior(.basedOnSize).scrollIndicators(.hidden).scrollDismissesKeyboard(.interactively)
            }
            .id(step == .choose ? 0 : step == .ready ? 2 : step == .colors ? 5 : step == .defaultBrowser ? 3 : step == .notify ? 4 : step == .usage ? 6 : 1)
            .transition(.opacity)
        }
        .foregroundStyle(look.text)
        .animation(Motion.move, value: step)
    }

    @ViewBuilder private var choose: some View {
        Mark(size: 170, ink: look.text, dot: look.tint, draws: true).padding(.leading, -48).padding(.bottom, -6)
        Wordmark()
        Text("How do you want to start?").font(.title3).foregroundStyle(look.dim).padding(.top, 8).padding(.bottom, 26)
        Choices {
            ForEach(SyncRoute.available) { r in Choice(r.title, r.detail, symbol: r.symbol) { step = .sync(r) } }
            Choice("Start Without Sync", "Nothing to set up. Sync is in Settings if you ever want it.", symbol: UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone") { alone() }
        }
    }

    @ViewBuilder private func sync(_ route: SyncRoute) -> some View {
        Button { step = .choose } label: { Label("Back", systemImage: "chevron.backward").font(.body.weight(.medium)).frame(minHeight: 44).contentShape(Rectangle()) }
            .foregroundStyle(look.dim).buttonStyle(.press)
        Text(route.title).font(.title.weight(.bold)).accessibilityAddTraits(.isHeader).padding(.top, 2).padding(.bottom, 10)
        route.form { step = .ready }
        Button("Start Without Sync") { alone() }.font(.body.weight(.medium)).foregroundStyle(look.dim).frame(maxWidth: .infinity, minHeight: 48).buttonStyle(.press).padding(.top, 6)
    }

    private var picksColors: Bool { browser.config.mobile.spaceColors && browser.config.mobile.asksSpaceColors }
    private var picker: some View {
        SpaceColorPicker(chosen: Binding(get: { space ?? browser.state.activeSpace }, set: { space = $0 })).padding(.bottom, 26)
    }

    @ViewBuilder private var colors: some View {
        Text("Pick your colors").font(.title.weight(.bold)).accessibilityAddTraits(.isHeader)
        Text("Each space keeps its own tabs. Tap one, then the color you want for it.").font(.body).foregroundStyle(look.dim).padding(.top, 8).padding(.bottom, 24)
            .fixedSize(horizontal: false, vertical: true)
        picker
        WideButton("Start Browsing", prominent: true) { finish() }
    }

    @ViewBuilder private var ready: some View {
        if picksColors {
            Text("Your spaces are here").font(.title.weight(.bold)).accessibilityAddTraits(.isHeader)
            Text("They stay the same here and on your computer from now on. Tap one to change its color.").font(.body).foregroundStyle(look.dim).padding(.top, 8).padding(.bottom, 24)
                .fixedSize(horizontal: false, vertical: true)
            picker
            WideButton("Start Browsing", prominent: true) { finish() }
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
        Text("Your spaces are here").font(.title.weight(.bold)).accessibilityAddTraits(.isHeader)
        Text("They stay the same here and on your computer from now on.").font(.body).foregroundStyle(look.dim).padding(.top, 8).padding(.bottom, 30)
            .fixedSize(horizontal: false, vertical: true)
        WideButton("Start Browsing", prominent: true) { finish() }
    }

    /// Without sync.
    private func alone() { if picksColors { step = .colors } else { finish() } }

    private func finish() {
        if browser.agents.asksAtSetup { step = .notify } else { afterNotify() }
    }

    /// Asks about the default browser, once, where it can be.
    private func afterNotify() {
        if browser.asksDefaultAtSetup { step = .defaultBrowser } else { afterDefault() }
    }

    /// The very last question: whether Valerie may count you.
    private func afterDefault() {
        if browser.asksUsageAtSetup { step = .usage } else { done() }
    }

    private func done() {
        withAnimation(Motion.move) { browser.device.welcomed = true }
        browser.countUse()
        if browser.config.mobile.tour { browser.startTour() }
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
