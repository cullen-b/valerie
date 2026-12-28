#if canImport(UIKit)
import Observation
import ValerieCore
import SwiftUI
import WebKit

/// Why a page couldn't be shown, in words for people.
struct PageProblem: Equatable {
    var title: String
    var detail: String
    var url: String
    /// A button that can help more than trying again.
    enum Fix { case signIn, setUp, openAnyway }
    var fix: Fix?
    /// It could be a site that only opens with a VPN on.
    var mayNeedVPN = false

    init(title: String, detail: String, url: String, fix: Fix? = nil) { (self.title, self.detail, self.url, self.fix) = (title, detail, url, fix) }

    init?(_ e: NSError, url: String) {
        // Stopped by the person, turned into a download, or handed to another app: not failures.
        if e.domain == NSURLErrorDomain, e.code == NSURLErrorCancelled { return nil }
        if e.domain == "WebKitErrorDomain", [102, 204].contains(e.code) { return nil }
        self.url = (e.userInfo[NSURLErrorFailingURLErrorKey] as? URL)?.absoluteString ?? (e.userInfo[NSURLErrorFailingURLStringErrorKey] as? String) ?? url
        let site = Routing.site(self.url).isEmpty ? self.url : Routing.site(self.url)
        if e.domain == "WebKitErrorDomain", e.code == 104 {
            (title, detail, fix) = (String(localized: "\(site) is blocked"), String(localized: "It’s on the lists of ads and trackers that Valerie blocks. Links in emails and ads often pass through such a site on their way."), .openAnyway)
            return
        }
        mayNeedVPN = true
        switch e.code {
        case NSURLErrorNotConnectedToInternet, NSURLErrorDataNotAllowed, NSURLErrorInternationalRoamingOff:
            (title, detail) = (String(localized: "You’re offline"), String(localized: "Connect to Wi‑Fi or turn on mobile data, then try again."))
            mayNeedVPN = false
        case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed:
            (title, detail) = (String(localized: "Can’t find \(site)"), String(localized: "Check the address for typos. If it’s right, the site may be down."))
        case NSURLErrorTimedOut:
            (title, detail) = (String(localized: "\(site) took too long"), String(localized: "The site may be busy, or your connection may be slow."))
        case NSURLErrorCannotConnectToHost, NSURLErrorNetworkConnectionLost:
            (title, detail) = (String(localized: "Can’t reach \(site)"), String(localized: "The site isn’t answering right now."))
        case NSURLErrorServerCertificateUntrusted, NSURLErrorServerCertificateHasBadDate, NSURLErrorServerCertificateHasUnknownRoot,
             NSURLErrorServerCertificateNotYetValid, NSURLErrorSecureConnectionFailed, NSURLErrorClientCertificateRejected:
            (title, detail) = (String(localized: "\(site) isn’t secure"), String(localized: "Its certificate can’t be trusted, so someone could read or change what you send. Valerie didn’t open it."))
            mayNeedVPN = false
        case NSURLErrorAppTransportSecurityRequiresSecureConnection:
            (title, detail) = (String(localized: "\(site) isn’t secure"), String(localized: "This address only works without encryption."))
            mayNeedVPN = false
        default:
            (title, detail) = (String(localized: "This page didn’t open"), e.localizedDescription)
        }
    }
}

/// One loaded tab: its web view and what the interface shows about it. A Page owns its web view for as long as it
/// lives, so moving between layouts or sizes never reloads anything.
@Observable final class Page: NSObject {
    let id: TabID
    @ObservationIgnored let web: WKWebView
    /// Whose cookies it has, and so whose saved logins, wherever its tab is by now.
    @ObservationIgnored let profile: String
    @ObservationIgnored weak var browser: Browser?
    @ObservationIgnored private var watching: [NSKeyValueObservation] = []
    @ObservationIgnored private var scrolled: CGFloat = 0
    @ObservationIgnored private var lastY: CGFloat = 0
    @ObservationIgnored private var saving: Task<Void, Never>?
    @ObservationIgnored private var rules: [WKContentRuleList] = []
    @ObservationIgnored private var asked: URL?
    /// Where the page was last headed, for errors that don’t say which address failed.
    @ObservationIgnored private var headed: URL?
    /// Addresses that turned out to be a file which WebKit shows, such as a PDF, and not a web page.
    @ObservationIgnored private var files: Set<String> = []
    @ObservationIgnored let began = ContinuousClock.now
    /// When the page's process ended lately, and how many messages the page has put up since you last went somewhere.
    @ObservationIgnored private var crashes: [ContinuousClock.Instant] = []
    @ObservationIgnored private var dialogs = 0
    @ObservationIgnored private var silenced = false
    /// The page shows its words in your language.
    var translated = false
    @ObservationIgnored private var swipes: PageSwipes?
    @ObservationIgnored private var wideSwipe: WideSwipe?
    @ObservationIgnored private var pinch: PinchToGrid?

    private(set) var progress = 0.0
    private(set) var loading = false
    /// The site, for a window of its own.
    private(set) var address = ""
    private(set) var canGoBack = false
    private(set) var canGoForward = false
    private(set) var secure = true
    private(set) var problem: PageProblem?
    /// The problem lies over the page you came from, which is still loaded: Back only has to uncover it.
    private var coversPage = false
    var canStepBack: Bool { coversPage || canGoBack }
    /// The tab whose page opened this one as a window.
    @ObservationIgnored var opener: TabID?
    /// The page has drawn something, so its saved picture can go.
    private(set) var painted = false
    var barHidden = false
    /// What you asked this page's list to show, while it does.
    var filter: PageFilter?
    /// While you pick what to hide on it.
    var picker: HidePicker?
    /// The colour around the page, under the clock and past its ends: the one it asks for, or its own background.
    private(set) var tone = UIColor.white
    /// What reads well on that colour.
    var scheme: ColorScheme {
        var (r, g, b, a): (CGFloat, CGFloat, CGFloat, CGFloat) = (1, 1, 1, 1)
        tone.resolvedColor(with: UIScreen.main.traitCollection).getRed(&r, green: &g, blue: &b, alpha: &a)
        return RGB(r: r, g: g, b: b).luminance > 0.36 ? .light : .dark
    }

    init(id: TabID, web: WKWebView, profile: String, browser: Browser) {
        (self.id, self.web, self.profile, self.browser) = (id, web, profile, browser)
        super.init()
        web.navigationDelegate = self
        web.uiDelegate = self
        web.allowsBackForwardNavigationGestures = true
        web.isFindInteractionEnabled = true
        web.isInspectable = true
        web.scrollView.contentInsetAdjustmentBehavior = .always
        let pull = UIRefreshControl()
        pull.addAction(UIAction { [weak self, weak pull] _ in
            self?.reload()
            pull?.endRefreshing()
        }, for: .valueChanged)
        web.scrollView.refreshControl = pull
        setRules(for: browser.state.tabs[id].flatMap { URL(string: $0.url)?.host() })
        setScripts()
        setAgent()
        watch()
        swipes = PageSwipes(self)
        wideSwipe = WideSwipe(self)
        (web as? PageWebView)?.swipe = wideSwipe
        pinch = PinchToGrid(self)
        browser.engine.taps.watch(self)
        browser.logins.watch(self)
        Passkeys.watch(self)
    }

    private func watch() {
        func on<T>(_ key: KeyPath<WKWebView, T>, _ change: @escaping @MainActor (Page, WKWebView) -> Void) {
            watching.append(web.observe(key) { [weak self] web, _ in
                MainActor.assumeIsolated { if let self { change(self, web) } }
            })
        }
        on(\.estimatedProgress) { $0.progress = $1.estimatedProgress }
        on(\.isLoading) { $0.loading = $1.isLoading; $0.browser?.extensions.tabsChanged() }
        on(\.canGoBack) { $0.canGoBack = $1.canGoBack }
        on(\.canGoForward) { $0.canGoForward = $1.canGoForward }
        on(\.hasOnlySecureContent) { $0.secure = $1.hasOnlySecureContent }
        on(\.themeColor) { p, _ in p.colorAround() }
        on(\.underPageBackgroundColor) { p, web in if let c = web.underPageBackgroundColor, c != p.tone { p.tone = c } }
        on(\.title) { p, _ in p.report() }
        on(\.url) { p, _ in
            p.report()
            p.browser?.engine.taps.moved(p)
            p.filter?.moved()
            p.picker?.moved()
        }
        watching.append(web.scrollView.observe(\.contentOffset) { [weak self] s, _ in
            MainActor.assumeIsolated { self?.scroll(s) }
        })
    }

    /// The color a site asks for goes behind a clock in a band of its own. Without a band the page's background is what's around it.
    func colorAround() {
        web.underPageBackgroundColor = browser?.clockHasBand == false ? nil : web.themeColor.flatMap { $0.cgColor.alpha > 0.9 ? $0 : nil }
    }

    /// Down hides the bar, up brings it back, and it's always there at both ends of a page.
    private func scroll(_ s: UIScrollView) {
        let y = s.contentOffset.y + s.adjustedContentInset.top, at = s.contentOffset.y
        defer { lastY = at }
        let end = s.contentSize.height + s.adjustedContentInset.top + s.adjustedContentInset.bottom - s.bounds.height
        guard browser?.config.mobile.hideBarOnScroll == true, end > 240, y > 24, at > 24 || browser?.clockHides != true, y < end - 24 else {
            if barHidden { barHidden = false }
            scrolled = 0
            return
        }
        guard s.isDragging || s.isDecelerating else { return }
        // From the offset alone: the room at the top changes when the clock goes.
        let d = at - lastY
        scrolled = d * scrolled < 0 ? d : scrolled + d
        if scrolled > 28, !barHidden { barHidden = true }
        if scrolled < -18, barHidden { barHidden = false }
    }

    func report() {
        guard let url = web.url?.absoluteString, url.hasPrefix("http") else { return }
        if id < 0 { address = Routing.site(url) }
        // Until a new page arrives, the title is still the one before it's.
        let early = web.isLoading && web.backForwardList.currentItem.map { $0.url != web.url } ?? false
        browser?.pageChanged(id, url: url, title: early ? "" : web.title ?? "")
    }

    // MARK: loading

    /// Brings back a page that was put away, or opens it fresh. The saved state is read off the main thread.
    func start(_ url: String, saved: @escaping @Sendable () -> Data?) {
        Task { [weak self] in
            let data = await Task.detached(operation: saved).value
            // It may be gone again already.
            guard let self else { return }
            await browser?.extensions.ready(for: web)
            if let data {
                web.interactionState = data
                if web.url != nil { return }
            }
            load(url)
        }
    }

    func setAgent() { web.customUserAgent = browser?.isDesktop(id) == true ? Engine.desktopAgent : nil }

    func load(_ url: String) {
        guard !url.lowercased().hasPrefix("view-source:") else { browser?.say("Valerie shows a page’s source only on a computer"); return }
        guard let u = URL(string: url) ?? URL(string: url.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) ?? "") else {
            Log.line("page", "an address couldn't be read")
            return
        }
        (problem, coversPage) = (nil, false)
        web.load(URLRequest(url: u))
    }

    func stepBack() {
        if coversPage { (problem, coversPage) = (nil, false) } else { web.goBack() }
    }

    func reload() {
        if let p = problem { return load(p.url) }
        if web.url == nil, let url = browser?.state.tabs[id]?.url { return load(url) }
        web.reload()
    }

    /// Loads the page once more if nothing of it shows a while after it came. Apple's sign-in page did that right after a notification.
    func reloadIfBlank() {
        Task { [weak self] in
            for _ in 0..<60 {
                try? await Task.sleep(for: .milliseconds(500))
                guard let self else { return }
                if painted, !loading { break }
            }
            try? await Task.sleep(for: .seconds(4))
            guard let self, painted, !loading, problem == nil, web.window != nil, await isBlank() else { return }
            let found = await web.ask("return [document.readyState, String(document.body?.innerText.trim().length ?? -1), String(document.querySelectorAll('iframe').length)]")
            Log.line("page", "a page stayed blank and is loaded again (state, letters, frames: \(found.joined(separator: ", ")))")
            reload()
        }
    }

    /// Every point of it has the same colour.
    private func isBlank() async -> Bool {
        let c = WKSnapshotConfiguration()
        c.snapshotWidth = 160
        let image: UIImage? = await withCheckedContinuation { done in web.takeSnapshot(with: c) { i, _ in done.resume(returning: i) } }
        guard let g = image?.cgImage, g.width > 0, g.height > 0 else { return false }
        var dots = [UInt8](repeating: 0, count: g.width * g.height * 4)
        let drawn = dots.withUnsafeMutableBytes { b in
            guard let x = CGContext(data: b.baseAddress, width: g.width, height: g.height, bitsPerComponent: 8, bytesPerRow: g.width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            x.draw(g, in: CGRect(x: 0, y: 0, width: g.width, height: g.height))
            return true
        }
        return drawn && dots.indices.allSatisfy { abs(Int(dots[$0]) - Int(dots[$0 % 4])) < 8 }
    }

    /// To one end of the page. The top is below what lies over it.
    func scroll(toTop: Bool) {
        let s = web.scrollView, top = -s.adjustedContentInset.top
        let y = toTop ? top : max(top, s.contentSize.height + s.adjustedContentInset.bottom - s.bounds.height)
        s.setContentOffset(CGPoint(x: s.contentOffset.x, y: y), animated: !UIAccessibility.isReduceMotionEnabled)
        barHidden = false
    }

    @ObservationIgnored private var finding: Task<Void, Never>?

    /// Opens the system's find bar. It doesn't say when it steps to another match, so Valerie looks while it's open.
    func find() {
        web.findInteraction?.presentFindNavigator(showingReplace: false)
        finding?.cancel()
        finding = Task { [weak self] in
            var feel = FindFeel(), opened = false
            for look in 0... {
                try? await Task.sleep(for: .milliseconds(50))
                guard !Task.isCancelled, let self, let bar = web.findInteraction else { return }
                guard bar.isFindNavigatorVisible else {
                    if opened || look > 40 { return }
                    continue
                }
                opened = true
                guard let s = bar.activeFindSession else { continue }
                let at = s.highlightedResultIndex
                if let f = feel.saw(words: bar.searchText ?? "", count: s.resultCount, at: at == NSNotFound ? nil : at) { browser?.feel(f) }
            }
        }
    }

    func setRules(for host: String? = nil) {
        guard let browser else { return }
        let want = browser.blocksAds(on: host) ? browser.blocker.rules : []
        guard !want.elementsEqual(rules, by: ===) else { return }
        let c = web.configuration.userContentController
        rules.forEach(c.remove)
        want.forEach(c.add)
        rules = want
    }

    /// Saves where this tab is, so it can come back after it's put away or the app closes.
    func saveSoon() {
        saving?.cancel()
        saving = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { self?.save() }
        }
    }

    func save() {
        guard let browser, id >= 0, !browser.isPrivate(id), problem == nil, web.url != nil else { return }
        browser.store.write(web.interactionState as? Data, "tabs/\(id).state")
    }

    func picture(_ done: @escaping @MainActor (UIImage?) -> Void) {
        guard painted, problem == nil, web.bounds.width > 0, web.window != nil else { return done(nil) }
        let c = WKSnapshotConfiguration()
        c.afterScreenUpdates = false
        web.takeSnapshot(with: c) { image, _ in done(image) }
    }

    /// Links can be dragged out of pages on every device; the system leaves this off on a phone.
    func allowLinkDrags() {
        for case let d as UIDragInteraction in web.scrollView.subviews.flatMap(\.interactions) where !d.isEnabled { d.isEnabled = true }
    }

    private func paintedSoon() {
        guard !painted else { return }
        Task {
            // Two frames of the new document, so the saved picture never gives way to a blank page.
            _ = await web.ask("await new Promise(r => requestAnimationFrame(() => requestAnimationFrame(r)))")
            painted = true
        }
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            painted = true
        }
    }
}

// MARK: - Navigation

extension Page: WKNavigationDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, preferences: WKWebpagePreferences,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy, WKWebpagePreferences) -> Void) {
        guard let browser, let url = action.request.url, browser.engine.taps.allows(self, action) else { return decisionHandler(.cancel, preferences) }
        if browser.isDesktop(id) { preferences.preferredContentMode = .desktop }
        if action.shouldPerformDownload { return decisionHandler(.download, preferences) }
        let scheme = url.scheme?.lowercased() ?? ""
        // A part of the page that an extension put there.
        if scheme == "webkit-extension" { return decisionHandler(action.targetFrame?.isMainFrame == false ? .allow : .cancel, preferences) }
        // A website can't put it in a frame.
        if WhatsNewPage.isPage(url) { return decisionHandler(action.targetFrame?.isMainFrame == true ? .allow : .cancel, preferences) }
        guard ["http", "https", "about", "data", "blob", "file", "javascript"].contains(scheme) else {
            decisionHandler(.cancel, preferences)
            return openElsewhere(url, tapped: action.navigationType == .linkActivated)
        }
        guard action.targetFrame?.isMainFrame == true else { return decisionHandler(.allow, preferences) }
        if browser.config.stripTracking, scheme.hasPrefix("http"), (action.request.httpMethod ?? "GET") == "GET",
           [.linkActivated, .other].contains(action.navigationType) {
            let clean = Routing.stripTracking(url.absoluteString, params: browser.config.trackingParams)
            if clean != url.absoluteString, let u = URL(string: clean), asked != u {
                asked = u
                decisionHandler(.cancel, preferences)
                web.load(URLRequest(url: u))
                return
            }
        }
        setRules(for: url.host())
        setLook(for: url.host())
        headed = url
        guard browser.vpn.wants(url) else { return decisionHandler(.allow, preferences) }
        Task {
            let trouble = await browser.vpn.ready(for: url)
            decisionHandler(trouble == nil ? .allow : .cancel, preferences)
            if let trouble, headed == url { show(trouble) }
        }
    }

    private func openElsewhere(_ url: URL, tapped: Bool) {
        func go() {
            UIApplication.shared.open(url) { [weak self] ok in
                if !ok { self?.browser?.say("No app on this device opens that link") }
            }
        }
        if tapped { return go() }
        // A page that jumps to another app on its own has to ask first.
        let site = Routing.site(web.url?.absoluteString ?? "")
        let ask = UIAlertController(title: String(localized: "Leave Valerie?"), message: site.isEmpty ? String(localized: "This page wants to open another app.") : String(localized: "\(site) wants to open another app."), preferredStyle: .alert)
        ask.addAction(UIAlertAction(title: String(localized: "Stay Here"), style: .cancel))
        ask.addAction(UIAlertAction(title: String(localized: "Open App"), style: .default) { _ in go() })
        present(ask)
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse, decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void) {
        let disposition = (response.response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Disposition")?.lowercased() ?? ""
        if response.isForMainFrame, let url = response.response.url?.absoluteString {
            let type = response.response.mimeType ?? ""
            if type == "application/pdf" || ["image/", "video/", "audio/"].contains(where: type.hasPrefix) { files.insert(url) } else { files.remove(url) }
        }
        decisionHandler(response.canShowMIMEType && !disposition.hasPrefix("attachment") ? .allow : .download)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        (problem, coversPage) = (nil, false)
        browser?.logins.left(self)
        (dialogs, silenced, translated) = (0, false, false)
        barHidden = false
        allowLinkDrags()
        paintedSoon()
        report()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        report()
        saveSoon()
        browser?.pageFinished(self)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        fail(error)
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) { fail(error) }

    private func fail(_ error: any Error) {
        guard var p = PageProblem(error as NSError, url: headed?.absoluteString ?? browser?.state.tabs[id]?.url ?? "") else { return }
        if browser?.vpn.offers(for: p.url) == true { p.fix = .setUp }
        show(p)
        Log.line("page", "a page didn't load: \((error as NSError).domain) \((error as NSError).code)")
    }

    private func show(_ p: PageProblem) {
        problem = p
        painted = true
        barHidden = false
        if let under = web.backForwardList.currentItem { coversPage = under.url.absoluteString != p.url }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        Log.line("page", "the system closed a page to free memory")
        browser?.logins.left(self)
        guard webView.window != nil else { browser?.putAway(id); return }
        crashes = crashes.filter { .now - $0 < .seconds(60) } + [.now]
        // Loading a page again that can't stay up would never end.
        guard crashes.count > 2 else { webView.reload(); return }
        crashes = []
        show(PageProblem(title: String(localized: "This page keeps stopping"), detail: String(localized: "It may need more memory than this \(UIDevice.current.localizedModel) has. Closing other tabs can help."), url: webView.url?.absoluteString ?? browser?.state.tabs[id]?.url ?? ""))
    }

    func webView(_ webView: WKWebView, respondTo challenge: URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        let method = challenge.protectionSpace.authenticationMethod
        guard [NSURLAuthenticationMethodHTTPBasic, NSURLAuthenticationMethodHTTPDigest, NSURLAuthenticationMethodNTLM].contains(method), challenge.previousFailureCount < 3 else {
            return (.performDefaultHandling, nil)
        }
        let ask = UIAlertController(title: String(localized: "Sign in to \(challenge.protectionSpace.host)"), message: nil, preferredStyle: .alert)
        ask.addTextField { $0.placeholder = String(localized: "User name"); $0.textContentType = .username; $0.autocapitalizationType = .none }
        ask.addTextField { $0.placeholder = String(localized: "Password"); $0.textContentType = .password; $0.isSecureTextEntry = true }
        return await withCheckedContinuation { done in
            ask.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel) { _ in done.resume(returning: (.cancelAuthenticationChallenge, nil)) })
            ask.addAction(UIAlertAction(title: String(localized: "Sign In"), style: .default) { _ in
                done.resume(returning: (.useCredential, URLCredential(user: ask.textFields?[0].text ?? "", password: ask.textFields?[1].text ?? "", persistence: .forSession)))
            })
            if !present(ask) { done.resume(returning: (.cancelAuthenticationChallenge, nil)) }
        }
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) { hold(download) }
    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) { hold(download) }

    private func hold(_ download: WKDownload) { browser?.began(download, on: self) }

    /// The page is a file by itself, which can be saved.
    var isFile: Bool { web.url.map { files.contains($0.absoluteString) } ?? false }

    func save(_ url: URL) {
        // Not `await`: WebKit would ask where the file goes before anybody listens.
        web.startDownload(using: URLRequest(url: url)) { [weak self] d in if let self { browser?.began(d, on: self) } }
    }
}

// MARK: - Windows, dialogs and menus

extension Page: WKUIDelegate {
    func offer(_ items: [Any]) { present(Page.shareSheet(items, from: web, browser)) }

    /// A page that goes on putting up messages can be told to stop, from the third one on.
    private func add(stopTo a: UIAlertController, _ done: @escaping () -> Void) {
        dialogs += 1
        guard dialogs > 2 else { return }
        a.addAction(UIAlertAction(title: String(localized: "Stop These Messages"), style: .destructive) { [weak self] _ in
            self?.silenced = true
            done()
        })
    }

    @discardableResult private func present(_ c: UIViewController) -> Bool {
        guard var top = web.window?.rootViewController else { return false }
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        top.present(c, animated: true)
        return true
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard let browser, browser.engine.taps.allowsWindow(self, action) else { return nil }
        defer { browser.engine.taps.openedWindow(self) }
        return browser.openWindow(from: id, configuration: configuration, url: action.request.url?.absoluteString ?? "about:blank")
    }

    func webViewDidClose(_ webView: WKWebView) {
        guard let browser, id >= 0 else { return }
        // Back to the page that opened it, such as one that signs you in.
        if browser.activeTab == id, let opener, browser.state.place(of: opener) != nil { browser.go(to: opener) }
        browser.close(id, quietly: true)
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async {
        guard !silenced else { return }
        let a = UIAlertController(title: frame.securityOrigin.host, message: message, preferredStyle: .alert)
        await withCheckedContinuation { done in
            a.addAction(UIAlertAction(title: "OK", style: .default) { _ in done.resume() })
            add(stopTo: a) { done.resume() }
            if !present(a) { done.resume() }
        }
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async -> Bool {
        guard !silenced else { return false }
        let a = UIAlertController(title: frame.securityOrigin.host, message: message, preferredStyle: .alert)
        return await withCheckedContinuation { done in
            add(stopTo: a) { done.resume(returning: false) }
            a.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel) { _ in done.resume(returning: false) })
            a.addAction(UIAlertAction(title: "OK", style: .default) { _ in done.resume(returning: true) })
            if !present(a) { done.resume(returning: false) }
        }
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?, initiatedByFrame frame: WKFrameInfo) async -> String? {
        guard !silenced else { return nil }
        let a = UIAlertController(title: frame.securityOrigin.host, message: prompt, preferredStyle: .alert)
        a.addTextField { $0.text = defaultText }
        return await withCheckedContinuation { done in
            add(stopTo: a) { done.resume(returning: nil) }
            a.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel) { _ in done.resume(returning: nil) })
            a.addAction(UIAlertAction(title: "OK", style: .default) { _ in done.resume(returning: a.textFields?.first?.text ?? "") })
            if !present(a) { done.resume(returning: nil) }
        }
    }

    /// WebKit only asks about links. A picture that isn't one has the system's own menu, which saves, copies and shares it.
    func webView(_ webView: WKWebView, contextMenuConfigurationForElement element: WKContextMenuElementInfo, completionHandler: @escaping @MainActor (UIContextMenuConfiguration?) -> Void) {
        guard let browser, let url = element.linkURL, url.scheme?.hasPrefix("http") == true else { return completionHandler(nil) }
        let finger = browser.touch.at
        Task {
            let picture = browser.config.mobile.pictureMenu ? await picture(under: finger) : nil
            completionHandler(UIContextMenuConfiguration(identifier: nil, previewProvider: browser.config.mobile.linkPreview ? { [weak self] in self?.preview(url) } : nil) { [weak self] _ in
                guard let self else { return nil }
                let menu = linkMenu(url, browser)
                return UIMenu(title: menu.title, children: menu.children + (picture.map { [self.pictureMenu($0, browser)] } ?? []))
            })
        }
    }

    func webView(_ webView: WKWebView, contextMenuForElement element: WKContextMenuElementInfo, willCommitWithAnimator animator: any UIContextMenuInteractionCommitAnimating) {
        guard let url = element.linkURL, url.scheme?.hasPrefix("http") == true else { return }
        animator.addCompletion { [weak self] in self?.load(url.absoluteString) }
    }

    /// The page behind a link, with this tab's sign-ins and ad blocking. A tap on it opens the link.
    private func preview(_ url: URL) -> UIViewController {
        let c = WKWebViewConfiguration(), v = UIViewController()
        c.websiteDataStore = web.configuration.websiteDataStore
        c.applicationNameForUserAgent = Engine.userAgentName
        c.mediaTypesRequiringUserActionForPlayback = .all
        if let browser, browser.blocksAds(on: url.host()) { browser.blocker.rules.forEach(c.userContentController.add) }
        let look = WKWebView(frame: .zero, configuration: c)
        look.customUserAgent = web.customUserAgent
        look.load(URLRequest(url: url))
        v.view = look
        return v
    }

    private func linkMenu(_ url: URL, _ browser: Browser) -> UIMenu {
        let link = url.absoluteString
        func item(_ title: String, _ symbol: String, _ run: @escaping @MainActor () -> Void) -> UIAction {
            UIAction(title: title, image: UIImage(systemName: symbol)) { _ in run() }
        }
        let here = browser.state.place(of: id)?.space ?? browser.state.activeSpace
        let others = browser.state.spaces.indices.filter { $0 != here }.map { i in
            UIAction(title: browser.state.spaces[i].name) { _ in browser.open(link, in: i) }
        }
        var top: [UIMenuElement] = [item(String(localized: "Open in New Tab"), "plus.square.on.square") { browser.open(link, in: here, after: self.id) },
                   item(String(localized: "Open in Background"), "square.stack") { browser.open(link, in: here, after: self.id, activate: false) }]
        if browser.canSplit { top.append(item(String(localized: "Open Beside This Page"), "rectangle.split.2x1") { browser.openBeside(link, of: self.id) }) }
        if !others.isEmpty { top.append(UIMenu(title: String(localized: "Open in Another Space"), image: UIImage(systemName: "square.on.circle"), children: others)) }
        let share = [item(String(localized: "Copy Link"), "doc.on.doc") { browser.copy(link) },
                     browser.config.mobile.downloadsMenu ? item(String(localized: "Download Linked File"), "arrow.down.circle") { self.save(url) } : nil,
                     item(String(localized: "Share…"), "square.and.arrow.up") { self.present(Page.shareSheet([url], from: self.web, self.browser)) }].compactMap(\.self)
        return UIMenu(title: Routing.site(link), children: [UIMenu(options: .displayInline, children: top), UIMenu(options: .displayInline, children: share)])
    }

    static func shareSheet(_ items: [Any], from view: UIView, _ browser: Browser?) -> UIActivityViewController {
        let c = UIActivityViewController(activityItems: items, applicationActivities: nil)
        // It may have been shared to Valerie itself.
        c.completionWithItemsHandler = { [weak browser] _, _, _, _ in browser?.takeShared() }
        c.popoverPresentationController?.sourceView = view
        c.popoverPresentationController?.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.maxY - 60, width: 1, height: 1)
        return c
    }

    func share() {
        if let url = web.url { present(Page.shareSheet([url], from: web, browser)) }
    }
}

extension WKWebView {
    /// Runs a script beside the page's own and returns its list of words. WebKit's async version would need a library
    /// that iOS 18 and older don't have, and the app wouldn't open there.
    func ask(_ script: String) async -> [String] {
        await withCheckedContinuation { c in
            __callAsyncJavaScript(script, arguments: nil, inFrame: nil, in: .defaultClient) { found, _ in c.resume(returning: found as? [String] ?? []) }
        }
    }
}
#endif
