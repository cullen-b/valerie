#if canImport(UIKit)
import SwiftUI
import ValerieCore
import WebKit

/// Valerie's own page, valerie://page/whats-new: the file that the Mac shows too, and the answers to what it asks. No other page gets
/// anything here: each time it's served, the page gets a new key that it has to say.
final class WhatsNewPage: NSObject, WKURLSchemeHandler {
    weak var browser: Browser?
    private var keys: Set<String> = []

    static let notes: [WhatsNew.Note] = {
        do { return try WhatsNew.notes(Data(contentsOf: Bundle.module.url(forResource: "whats-new", withExtension: "json")!)) } catch {
            Log.line("whats-new", "couldn't read the notes: \(error)")
            return []
        }
    }()

    static func isPage(_ url: URL?) -> Bool {
        guard let url, url.scheme?.lowercased() == "valerie", url.host() == "page" else { return false }
        return url.path() == "/whats-new"
    }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        let r = task.request
        guard let url = r.url, Self.isPage(r.mainDocumentURL), let browser else { return task.didFailWithError(URLError(.noPermissionsToReadFile)) }
        if Self.isPage(url), let html = page(browser) { return answer(task, url, Data(html.utf8), "text/html") }
        let ask = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { ask.first { $0.name == name }?.value }
        guard let key = value("key"), keys.contains(key), let out = reply(url.lastPathComponent, value("answer"), browser) else {
            return task.didFailWithError(URLError(.fileDoesNotExist))
        }
        answer(task, url, out, "application/json")
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}

    private func answer(_ task: any WKURLSchemeTask, _ url: URL, _ data: Data, _ type: String) {
        let head = ["Content-Type": type + "; charset=utf-8", "Cache-Control": "no-store"]
        task.didReceive(HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: head)!)
        task.didReceive(data)
        task.didFinish()
    }

    private func reply(_ asked: String, _ answer: String?, _ browser: Browser) -> Data? {
        switch asked {
        case "whats_new":
            let seen = browser.device.news?.seen ?? [], info = Bundle.main.infoDictionary
            return try? JSONSerialization.data(withJSONObject: [
                "version": "\(info?["CFBundleShortVersionString"] as? String ?? "") (\(info?["CFBundleVersion"] as? String ?? ""))",
                "device": UIDevice.current.localizedModel, "ask": browser.asksUsageInNews,
                "notes": Self.notes.map { ["id": $0.id, "date": $0.date, "title": $0.title, "text": $0.text, "isNew": !seen.contains($0.id)] as [String: Any] },
            ] as [String: Any])
        case "whats_new_seen":
            browser.device.news?.saw(Self.notes)
        case "whats_new_usage":
            browser.device.news?.asked = true
            if answer == "choices" { browser.sheet = .usage }
        default: return nil
        }
        return Data("true".utf8)
    }

    /// With the space's colors and the page's way to ask, as the Mac gives them.
    private func page(_ browser: Browser) -> String? {
        guard let file = Bundle.module.url(forResource: "whats-new", withExtension: "html"), let html = try? String(contentsOf: file, encoding: .utf8), let at = html.range(of: "<head>") else { return nil }
        let key = Crypt.hex(Crypt.random(12)), nonce = Crypt.hex(Crypt.random(12)), look = browser.look, bg = look.bg1.css, fg = look.fg.css
        keys.insert(key)
        let head = """
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; img-src data:; connect-src valerie:; script-src 'nonce-\(nonce)'; base-uri 'none'">
        <style>:root{color-scheme:\(look.light ? "light" : "dark");--v-bg:\(bg);--v-fg:\(fg);--v-dim:color-mix(in srgb,\(fg) 55%,transparent);--v-line:color-mix(in srgb,\(fg) 9%,transparent);--v-card:color-mix(in srgb,\(fg) 5%,transparent);--v-accent:\(look.accent.css)}</style>
        <script>
        Object.defineProperty(window, "valerie", { value: Object.freeze({ page: "whats-new", on() {}, async call(what, args) {
          const q = new URLSearchParams({ key: "\(key)", ...(args || {}) }), r = await fetch("valerie://page/whats-new/" + what + "?" + q);
          return r.json();
        } }) });
        </script>
        """
        return html.replacingCharacters(in: at, with: "<head>" + head).replacingOccurrences(of: "<script>", with: "<script nonce=\"\(nonce)\">")
    }
}

private extension RGB {
    var css: String { "rgb(\(Int((r * 255).rounded())),\(Int((g * 255).rounded())),\(Int((b * 255).rounded())))" }
}

extension Browser {
    #if DEBUG
    /// Tests see it only when they ask for it, so it isn't among the tabs of all the others.
    private static let hasNews = ProcessInfo.processInfo.environment["VALERIE_WHATS_NEW"] != nil
    #else
    private static let hasNews = true
    #endif

    /// Whether the card about usage numbers shows: until you answered, here or in the setup.
    var asksUsageInNews: Bool { config.whatsNewUsageCard && countsUse && device.usage.share == .nothing && device.news?.asked != true }

    /// After an update that brought something: the page goes among your tabs, and what's on screen stays.
    func tellNews() {
        // Until the phone is unlocked, the saved settings can't be read, and this would write over them.
        guard Self.hasNews, !store.waitsForUnlock else { return }
        var news = device.news ?? WhatsNew(WhatsNewPage.notes, newInstall: !device.welcomed)
        defer { if device.news != news { device.news = news } }
        guard device.welcomed, config.whatsNewOpens, tour == nil, news.opensNow(WhatsNewPage.notes, now: BrowserState.now()),
              !state.tabs.values.contains(where: { $0.url == WhatsNew.page }) else { return }
        let space = space.kind == .private ? state.spaces.firstIndex { $0.kind != .private } : state.activeSpace
        guard let space else { return }
        var new = 0
        edit { new = $0.open(WhatsNew.page, title: "What’s New", in: space, onTop: config.newTabsOnTop, activate: false) }
        say("Valerie was updated", action: ("What’s New", { [weak self] in self?.go(to: new) }))
    }

    func openNews() {
        if let t = state.tabs.values.first(where: { $0.url == WhatsNew.page }) { go(to: t.id) } else { open(WhatsNew.page, title: "What’s New") }
    }
}
#endif
