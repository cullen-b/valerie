#if canImport(UIKit)
import SwiftUI
import ValerieCore

extension Browser {
    /// Whether this build may be the default browser: only once Apple has given it the entitlement for that (`VALERIE_DEFAULT_BROWSER` in Valerie.xcconfig).
    static let canBeDefault = Bundle.main.object(forInfoDictionaryKey: "ValerieDefaultBrowser") as? String == "YES"

    /// Whether Valerie is the default browser; nil where the system can't say (before iOS 18.2, or asked too often).
    var isDefaultBrowser: Bool? {
        guard #available(iOS 18.2, *) else { return nil }
        do { return try UIApplication.shared.isDefault(.webBrowser) } catch {
            Log.line("default-browser", "can't tell whether Valerie is the default browser: \(error)")
            return nil
        }
    }

    /// Whether to ask while setting up.
    var asksDefaultAtSetup: Bool { Self.canBeDefault && config.mobile.askDefaultBrowser && !device.askedDefaultAtSetup && isDefaultBrowser != true }

    /// Valerie's own page in the Settings app, where "Default Browser App" is.
    func openDefaultBrowserSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    /// Each time you open the app, once however often the system says so; the 8th time, it asks once more.
    func cameOnScreen() {
        guard away else { return }
        away = false
        device.opened()
        guard Self.canBeDefault, config.mobile.askDefaultBrowser, device.asksDefaultLater,
              tour == nil, sheet == nil, commandBar == nil else { return }
        device.askedDefaultLater = true
        if isDefaultBrowser != true { sheet = .defaultBrowser }
    }

    /// A web address another app hands over: it opens in a new tab.
    func openFromOutside(_ url: URL) {
        guard !vpn.takes(url), ["http", "https"].contains(url.scheme?.lowercased()) else { return }
        sheet = nil
        commandBar = nil
        go(url.absoluteString, newTab: true)
    }
}

/// What asking says, while setting up and later.
struct DefaultBrowserAsk: View {
    var done: () -> Void
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Image(systemName: "link").font(.system(size: 34, weight: .medium)).foregroundStyle(look.accentText)
                .frame(width: 64, height: 64).background(look.tile, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .padding(.bottom, 20).accessibilityHidden(true)
            Text("Open links in Valerie?").font(.title.weight(.bold)).accessibilityAddTraits(.isHeader)
            Text("Make Valerie your default browser, and links you tap in other apps open here. In Settings, tap Default Browser App and pick Valerie.")
                .font(.body).foregroundStyle(look.dim).padding(.top, 8).padding(.bottom, 28).fixedSize(horizontal: false, vertical: true)
            WideButton("Open Settings", prominent: true) {
                browser.openDefaultBrowserSettings()
                done()
            }
            Button("Not Now") { done() }.font(.body.weight(.medium)).foregroundStyle(look.dim)
                .frame(maxWidth: .infinity, minHeight: 48).buttonStyle(.press).padding(.top, 6)
        }
        .foregroundStyle(look.text)
    }
}

/// The later ask, as a sheet over the page.
struct DefaultBrowserSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        DefaultBrowserAsk { dismiss() }
            .frame(maxWidth: 460).padding(.horizontal, 26).padding(.top, 28).padding(.bottom, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .presentationDetents([.medium]).presentationDragIndicator(.visible)
            .presentationBackground { Backdrop().ignoresSafeArea() }
    }
}

/// In Settings: make it the default by hand, any time.
struct DefaultBrowserRow: View {
    @Environment(Browser.self) private var browser
    @Environment(\.scenePhase) private var phase
    @State private var isDefault: Bool?

    var body: some View {
        Section {
            if isDefault == true {
                LabeledContent("Default browser") { Text("Valerie") }
            } else {
                Button("Make Valerie Your Default Browser") { browser.openDefaultBrowserSettings() }
            }
        } footer: {
            if isDefault != true { Text("Links you tap in other apps open in Valerie. In Settings, tap Default Browser App and pick Valerie.") }
        }
        // Again when you come back from the Settings app.
        .onChange(of: phase, initial: true) { _, now in if now == .active { isDefault = browser.isDefaultBrowser } }
    }
}
#endif
