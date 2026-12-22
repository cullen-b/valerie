#if canImport(UIKit)
import CryptoKit
import Network
import ValerieCore
import WebKit

/// What every page shares: a data store per profile, the blocking rules and the web view settings.
final class Engine {
    let taps = LinkTaps()
    private(set) var rules: WKContentRuleList?
    private var stores: [String: WKWebsiteDataStore] = [:]
    private var privateStore: WKWebsiteDataStore?
    /// The way to a tailnet, for every store: the ones there are and the ones still to come.
    var proxies: [ProxyConfiguration] = [] {
        didSet { for s in Array(stores.values) + [privateStore].compactMap(\.self) { s.proxyConfigurations = proxies } }
    }
    /// Told when the rules are ready, so pages that opened before then get them too.
    var rulesReady: () -> Void = {}

    static let userAgentName: String = {
        let v = UIDevice.current.systemVersion.split(separator: ".").prefix(2).joined(separator: ".")
        return "Version/\(v) Mobile/15E148 Safari/604.1"
    }()

    /// Each profile keeps its own cookies and logins, under an ID made from its name.
    func store(profile: String) -> WKWebsiteDataStore {
        if let s = stores[profile] { return s }
        let h = Array(SHA256.hash(data: Data("valerie-profile:\(profile)".utf8)))
        let id = UUID(uuid: (h[0], h[1], h[2], h[3], h[4], h[5], h[6], h[7], h[8], h[9], h[10], h[11], h[12], h[13], h[14], h[15]))
        let s = WKWebsiteDataStore(forIdentifier: id)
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

    func configuration(store: WKWebsiteDataStore, passkeys: Bool) -> WKWebViewConfiguration {
        let c = WKWebViewConfiguration()
        c.websiteDataStore = store
        c.applicationNameForUserAgent = Self.userAgentName
        c.allowsInlineMediaPlayback = true
        c.allowsPictureInPictureMediaPlayback = true
        c.mediaTypesRequiringUserActionForPlayback = .audio
        c.ignoresViewportScaleLimits = true
        c.preferences.isElementFullscreenEnabled = true
        c.preferences.isFraudulentWebsiteWarningEnabled = true
        if !passkeys { c.userContentController.addUserScript(Passkeys.hidden) }
        return c
    }

    /// WebKit compiles the bundled list once per version of it and keeps the result.
    func loadRules() async {
        guard let url = Bundle.module.url(forResource: "blocklist.json", withExtension: "zlib"), let lists = WKContentRuleListStore.default() else { return }
        let began = ContinuousClock.now
        let packed = await Task.detached { try? Data(contentsOf: url) }.value
        guard let packed else { return }
        let id = "blocklist-" + SHA256.hash(data: packed).prefix(6).map { String(format: "%02x", $0) }.joined()
        if let ready = try? await lists.contentRuleList(forIdentifier: id) {
            rules = ready
        } else {
            let json = await Task.detached(priority: .utility) { (try? (packed as NSData).decompressed(using: .zlib)).map { String(decoding: $0 as Data, as: UTF8.self) } }.value
            do { rules = try await lists.compileContentRuleList(forIdentifier: id, encodedContentRuleList: json ?? "") } catch {
                Log.line("blocking", "couldn't compile the block list: \(error.localizedDescription)")
                return
            }
            for old in await lists.availableIdentifiers() ?? [] where old != id { try? await lists.removeContentRuleList(forIdentifier: old) }
            Log.line("blocking", "compiled the block list in \(ContinuousClock.now - began)")
        }
        rulesReady()
    }

    func clearWebsiteData() async {
        let all = WKWebsiteDataStore.allWebsiteDataTypes()
        for id in await WKWebsiteDataStore.allDataStoreIdentifiers {
            await WKWebsiteDataStore(forIdentifier: id).removeData(ofTypes: all, modifiedSince: .distantPast)
        }
        await WKWebsiteDataStore.default().removeData(ofTypes: all, modifiedSince: .distantPast)
    }
}
#endif
