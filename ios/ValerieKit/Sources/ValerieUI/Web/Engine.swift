#if canImport(UIKit)
import CryptoKit
import Network
import ValerieCore
import WebKit

/// What every page shares: a data store per profile and the web view settings.
final class Engine {
    let taps = LinkTaps()
    let news = WhatsNewPage()
    private var stores: [String: WKWebsiteDataStore] = [:]
    private var privateStore: WKWebsiteDataStore?
    /// The way to a tailnet, for every store: the ones there are and the ones still to come.
    var proxies: [ProxyConfiguration] = [] {
        didSet { for s in Array(stores.values) + [privateStore].compactMap(\.self) { s.proxyConfigurations = proxies } }
    }

    static let userAgentName: String = {
        let v = UIDevice.current.systemVersion.split(separator: ".").prefix(2).joined(separator: ".")
        // As Safari has it: an iPad asks for the sites that a computer gets.
        return UIDevice.current.userInterfaceIdiom == .pad ? "Version/\(v) Safari/605.1.15" : "Version/\(v) Mobile/15E148 Safari/604.1"
    }()

    /// What a phone says when you ask for the desktop site. The word Mobile alone gets the phone's site from many.
    static let desktopAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/\(UIDevice.current.systemVersion.split(separator: ".").prefix(2).joined(separator: ".")) Safari/605.1.15"

    /// The same ID for the same words, always.
    static func id(_ words: String) -> UUID {
        let h = Array(SHA256.hash(data: Data(words.utf8)))
        return UUID(uuid: (h[0], h[1], h[2], h[3], h[4], h[5], h[6], h[7], h[8], h[9], h[10], h[11], h[12], h[13], h[14], h[15]))
    }

    /// Each profile keeps its own cookies and logins, under an ID made from its name.
    func store(profile: String) -> WKWebsiteDataStore {
        if let s = stores[profile] { return s }
        let s = WKWebsiteDataStore(forIdentifier: Self.id("valerie-profile:\(profile)"))
        if !proxies.isEmpty { s.proxyConfigurations = proxies }
        stores[profile] = s
        return s
    }

    /// Private tabs share one store that lives only in memory, until the last of them closes.
    func privateDataStore() -> WKWebsiteDataStore {
        if let s = privateStore { return s }
        let s = WKWebsiteDataStore.nonPersistent()
        if !proxies.isEmpty { s.proxyConfigurations = proxies }
        privateStore = s
        return s
    }

    func forgetPrivate() { privateStore = nil }

    /// `extensions`: what `ExtensionDesk.controller` gives, only for pages you browse with and never for Valerie's own.
    func configuration(store: WKWebsiteDataStore, passkeys: Bool, extensions: AnyObject? = nil) -> WKWebViewConfiguration {
        let c = WKWebViewConfiguration()
        if #available(iOS 18.4, *) { c.webExtensionController = extensions as? WKWebExtensionController }
        c.websiteDataStore = store
        c.setURLSchemeHandler(news, forURLScheme: "valerie")
        c.applicationNameForUserAgent = Self.userAgentName
        c.allowsInlineMediaPlayback = true
        c.allowsPictureInPictureMediaPlayback = true
        c.mediaTypesRequiringUserActionForPlayback = .audio
        c.ignoresViewportScaleLimits = true
        c.preferences.isElementFullscreenEnabled = true
        c.preferences.isFraudulentWebsiteWarningEnabled = true
        c.userContentController = Self.controller(passkeys: passkeys)
        return c
    }

    static func controller(passkeys: Bool) -> WKUserContentController {
        let c = WKUserContentController()
        if !passkeys { c.addUserScript(Passkeys.hidden) }
        return c
    }

    /// What one website kept, in every profile. WebKit keeps it by the site's main name.
    func forget(site: String) async {
        let all = WKWebsiteDataStore.allWebsiteDataTypes()
        var from = [WKWebsiteDataStore.default()]
        for id in await WKWebsiteDataStore.allDataStoreIdentifiers { from.append(WKWebsiteDataStore(forIdentifier: id)) }
        for s in from {
            let its = await s.dataRecords(ofTypes: all).filter { $0.displayName == site || site.hasSuffix("." + $0.displayName) }
            if !its.isEmpty { await s.removeData(ofTypes: all, for: its) }
        }
    }

    func clearWebsiteData(since: Date = .distantPast) async {
        let all = WKWebsiteDataStore.allWebsiteDataTypes()
        for id in await WKWebsiteDataStore.allDataStoreIdentifiers {
            await WKWebsiteDataStore(forIdentifier: id).removeData(ofTypes: all, modifiedSince: since)
        }
        await WKWebsiteDataStore.default().removeData(ofTypes: all, modifiedSince: since)
    }
}
#endif
