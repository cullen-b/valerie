#if canImport(UIKit)
import Photos
import SwiftUI
import ValerieCore
import WebKit

extension Browser {
    /// What goes into every page: `Resources/page-tools.js` with the settings that it needs in front.
    var pageScript: String {
        var cookieSites: [String: String] = [:], darkSites: [String: String] = [:]
        for (host, s) in config.web.sites {
            if let c = s.cookies { cookieSites[host] = c.rawValue }
            if let d = s.dark { darkSites[host] = d ? "on" : "off" }
        }
        for (host, s) in device.sites { if let d = s.dark { darkSites[host] = d ? "on" : "off" } }
        let settings: [String: Any] = ["cookies": config.web.cookies.rawValue, "cookieSites": cookieSites, "darkSites": darkSites,
                                       "dark": config.web.flipsLight && config.web.dark == .always ? "auto" : "off"]
        let json = (try? JSONSerialization.data(withJSONObject: settings, options: .sortedKeys)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        return "\(CustomScript.mark)const SETTINGS = \(json);\n\(Self.pageTools)"
    }

    private static let pageTools = Bundle.module.url(forResource: "page-tools", withExtension: "js").flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""

    func choice(_ host: String) -> SiteChoice { device.sites[host] ?? SiteChoice() }

    /// Whether ads and trackers are blocked on a site: what you chose here, then what the settings say.
    func blocksAds(on host: String?) -> Bool {
        guard let host else { return config.blockAds }
        if passed.contains(host) { return false }
        let site = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        return choice(site).adBlocking ?? config.web.site(host).adBlocking ?? (config.blockAds && !config.blockingAllowed.contains { host == $0 || host.hasSuffix("." + $0) })
    }

    func textSize(on site: String) -> Double { choice(site).textSize ?? config.mobile.textSize }

    func wantsDark(_ site: String) -> Bool { choice(site).dark ?? config.web.site(site).dark ?? (config.web.dark == .always) }

    /// Changes what you chose for the page's site and shows it at once, in every tab that's on that site.
    func choose(for page: Page, _ change: (inout SiteChoice) -> Void) {
        guard let site = page.site else { return }
        device.choose(site, change)
        eachPage { p in
            p.setScripts()
            if p.site == site { p.setLook(for: site, live: true) }
        }
    }

    /// One step bigger (1) or smaller (-1), or back to the usual size (0).
    func resizeText(_ step: Int) {
        guard let page = activePage, let site = page.site else { return }
        let sizes = DeviceSettings.textSizes, now = textSize(on: site)
        let next = switch step {
        case 1: sizes.first { $0 > now } ?? now
        case -1: sizes.last { $0 < now } ?? now
        default: config.mobile.textSize
        }
        choose(for: page) { $0.textSize = next == config.mobile.textSize ? nil : next }
        if sheet != .pageTools { say("Text size \(Int(next))%") }
    }

    func setDark(_ on: Bool) {
        guard let page = activePage, let site = page.site else { return }
        let usual = config.web.site(site).dark ?? (config.web.dark == .always)
        choose(for: page) { $0.dark = on == usual ? nil : on }
    }

    func setBlocking(_ on: Bool) {
        guard let page = activePage, let site = page.site else { return }
        passed.remove(site)
        choose(for: page) { $0.adBlocking = on }
        page.setRules(for: page.web.url?.host())
        page.reload()
    }

    /// Opens a page that a filter list blocks, until Valerie closes.
    func openAnyway(_ p: PageProblem, in page: Page) {
        guard let host = URL(string: p.url)?.host() else { return }
        passed.insert(host)
        page.load(p.url)
    }

    // MARK: reader and reading list

    /// Shows the page's article as clean text.
    func openReader() {
        guard let page = activePage, page.problem == nil else { return say("Open a page first") }
        Task {
            guard let a = await page.article() else { return say("There’s no article on this page") }
            reading = a
            sheet = .reader
        }
    }

    func readLater() {
        guard let page = activePage, let url = page.web.url?.absoluteString, url.hasPrefix("http") else { return say("Open a page first") }
        guard !isPrivate(page.id) else { return say("Private pages aren’t kept") }
        let title = page.web.title.flatMap { $0.isEmpty ? nil : $0 } ?? Routing.site(url)
        Task {
            let article = await page.article()
            keepToRead(url, title: title, article: article)
        }
    }

    func keepToRead(_ url: String, title: String, article: Article? = nil) {
        let item = ReadingList.Item(url: url, title: title, added: BrowserState.now(), hasText: article != nil)
        if let article { store.save(article, item.file) }
        readingList.add(item).forEach { store.write(nil, $0) }
        feel(.done)
        say(article == nil ? "Saved to your reading list" : "Saved to read without internet", action: ("Show", { [weak self] in self?.sheet = .readingList }))
    }

    /// Its text when that's here, otherwise the page itself.
    func open(_ item: ReadingList.Item) {
        readingList.mark(item.id, read: true)
        if item.hasText, let a = store.load(Article.self, item.file) {
            reading = a
            sheet = .reader
        } else {
            sheet = nil
            open(item.url, title: item.title)
        }
    }

    func dropFromReadingList(_ id: String) { readingList.remove(id).forEach { store.write(nil, $0) } }

    // MARK: paper

    func printPage() {
        guard let page = activePage, page.problem == nil else { return say("Open a page first") }
        let c = UIPrintInteractionController.shared, info = UIPrintInfo.printInfo()
        info.jobName = page.web.title ?? Routing.site(page.web.url?.absoluteString ?? "")
        c.printInfo = info
        c.printFormatter = page.web.viewPrintFormatter()
        if UIDevice.current.userInterfaceIdiom == .pad {
            c.present(from: CGRect(x: page.web.bounds.midX, y: page.web.bounds.maxY - 60, width: 1, height: 1), in: page.web, animated: true)
        } else {
            c.present(animated: true)
        }
    }

    func savePDF() {
        guard let page = activePage, page.problem == nil else { return say("Open a page first") }
        do { page.offer([try page.pdf()]) } catch {
            feel(.failed)
            say("The PDF couldn’t be made")
        }
    }
}

extension Page {
    /// The host that your choices go by.
    var site: String? { web.url.flatMap { $0.scheme?.hasPrefix("http") == true ? Routing.site($0.absoluteString) : nil }.flatMap { $0.isEmpty ? nil : $0 } }

    /// Text size and light or dark, for the site a page is on or goes to.
    func setLook(for host: String?, live: Bool = false) {
        guard let browser else { return }
        let site = host.map { $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0 } ?? ""
        let zoom = browser.textSize(on: site) / 100, dark = browser.wantsDark(site)
        // Safari's own way to bigger text. On an iPhone `pageZoom` widens the page and shrinks it to fit again, so nothing grows (WebKit bug 213603).
        if web.responds(to: NSSelectorFromString("_setViewScale:")) {
            if web.value(forKey: "viewScale") as? Double != zoom { web.setValue(zoom, forKey: "viewScale") }
        } else if web.pageZoom != zoom { web.pageZoom = zoom }
        (web as? PageWebView)?.dark = dark
        guard live else { return }
        let mode = browser.choice(site).dark ?? browser.config.web.site(site).dark
        let word = mode.map { $0 ? "on" : "off" } ?? (browser.config.web.flipsLight && dark ? "auto" : "off")
        // The site first gets the time to use a dark look of its own.
        Task { _ = await web.ask("await new Promise(r => setTimeout(r, 150)); __valerie.dark('\(word)')") }
    }

    func article() async -> Article? {
        guard let url = web.url?.absoluteString else { return nil }
        var got = await web.ask("return __valerie.article()")
        guard !got.isEmpty else { return nil }
        let title = got.removeFirst()
        let blocks = stride(from: 0, to: got.count - 2, by: 3).map { Article.Block(kind: got[$0], text: got[$0 + 1], alt: got[$0 + 2].isEmpty ? nil : got[$0 + 2]) }
        return blocks.isEmpty ? nil : Article(url: url, title: title, blocks: blocks)
    }

    /// The page on paper of this region's size, in a file that can be shared.
    func pdf() throws -> URL {
        let paper = Locale.current.measurementSystem == .us ? CGSize(width: 612, height: 792) : CGSize(width: 595, height: 842)
        let r = UIPrintPageRenderer()
        r.addPrintFormatter(web.viewPrintFormatter(), startingAtPageAt: 0)
        r.setValue(CGRect(origin: .zero, size: paper), forKey: "paperRect")
        r.setValue(CGRect(origin: .zero, size: paper).insetBy(dx: 36, dy: 40), forKey: "printableRect")
        r.prepare(forDrawingPages: NSRange(location: 0, length: 1))
        let pages = min(r.numberOfPages, 500)
        guard pages > 0 else { throw CocoaError(.fileWriteUnknown) }
        let data = UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: paper)).pdfData { c in
            for i in 0..<pages {
                c.beginPage()
                r.drawPage(at: i, in: c.pdfContextBounds)
            }
        }
        let name = (web.title.flatMap { $0.isEmpty ? nil : $0 } ?? site ?? "Page").components(separatedBy: CharacterSet(charactersIn: "/:\\\n")).joined(separator: " ").prefix(80)
        let file = FileManager.default.temporaryDirectory.appending(path: "\(name).pdf")
        try data.write(to: file)
        return file
    }

    // MARK: pictures

    /// The address of the picture under the finger that opened a menu.
    func picture(under finger: CGPoint) async -> URL? {
        guard let window = web.window else { return nil }
        let p = web.convert(finger, from: window), s = web.scrollView, zoom = s.zoomScale
        let x = (p.x - s.adjustedContentInset.left) / zoom, y = (p.y - s.adjustedContentInset.top) / zoom
        let found = await web.ask("return __valerie.picture(\(x), \(y))")
        return found.first.flatMap { URL(string: $0, relativeTo: web.url)?.absoluteURL }
    }

    /// Asks the page for what only it can read, and the site for the rest, with this tab's cookies.
    private func data(of picture: URL) async -> Data? {
        if picture.scheme == "data" { return try? Data(contentsOf: picture) }
        if picture.scheme == "blob" { return await web.ask("return await __valerie.bytes('\(picture.absoluteString)')").first.flatMap(URL.init).flatMap { try? Data(contentsOf: $0) } }
        var r = URLRequest(url: picture)
        let cookies = await web.configuration.websiteDataStore.httpCookieStore.allCookies().filter { c in
            let d = c.domain.hasPrefix(".") ? String(c.domain.dropFirst()) : c.domain, host = picture.host() ?? ""
            return (host == d || c.domain.hasPrefix(".") && host.hasSuffix("." + d)) && picture.path().hasPrefix(c.path) && (!c.isSecure || picture.scheme == "https")
        }
        HTTPCookie.requestHeaderFields(with: cookies).forEach { r.setValue($1, forHTTPHeaderField: $0) }
        if let page = web.url, page.scheme == picture.scheme { r.setValue("\(page.scheme ?? "https")://\(page.host() ?? "")/", forHTTPHeaderField: "Referer") }
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        guard let (data, answer) = try? await session.data(for: r), (answer as? HTTPURLResponse)?.statusCode ?? 200 < 400 else { return nil }
        return data
    }

    func pictureMenu(_ picture: URL, _ browser: Browser) -> UIMenu {
        func item(_ title: String, _ symbol: String, _ run: @escaping @MainActor (Data) async -> Void) -> UIAction {
            UIAction(title: title, image: UIImage(systemName: symbol)) { [weak self] _ in
                Task {
                    guard let data = await self?.data(of: picture), UIImage(data: data) != nil else {
                        browser.feel(.failed)
                        return browser.say("The picture couldn’t be loaded")
                    }
                    await run(data)
                }
            }
        }
        var items: [UIMenuElement] = [
            item("Save to Photos", "square.and.arrow.down") { data in
                do {
                    try await PHPhotoLibrary.shared().performChanges { @Sendable in PHAssetCreationRequest.forAsset().addResource(with: .photo, data: data, options: nil) }
                    browser.feel(.done)
                    browser.say("Saved to Photos")
                } catch {
                    browser.feel(.failed)
                    browser.say("Valerie may not add to Photos. Allow it in the Settings app.")
                }
            },
            item("Copy Picture", "photo.on.rectangle") { data in
                UIPasteboard.general.image = UIImage(data: data)
                browser.feel(.snap)
                browser.say("Copied")
            },
            item("Share Picture…", "square.and.arrow.up") { [weak self] data in if let i = UIImage(data: data) { self?.offer([i]) } },
        ]
        if picture.scheme?.hasPrefix("http") == true {
            items.append(UIAction(title: "Open Picture in New Tab", image: UIImage(systemName: "plus.square.on.square")) { [weak self] _ in browser.open(picture.absoluteString, after: self?.id) })
        }
        return UIMenu(options: .displayInline, children: items)
    }
}
#endif
#if canImport(UIKit)
import Photos
import SwiftUI
import ValerieCore
import WebKit

extension Browser {
    /// What goes into every page: `Resources/page-tools.js` with the settings that it needs in front.
    var pageScript: String {
        var cookieSites: [String: String] = [:], darkSites: [String: String] = [:]
        for (host, s) in config.web.sites {
            if let c = s.cookies { cookieSites[host] = c.rawValue }
            if let d = s.dark { darkSites[host] = d ? "on" : "off" }
        }
        for (host, s) in device.sites { if let d = s.dark { darkSites[host] = d ? "on" : "off" } }
        let settings: [String: Any] = ["cookies": config.web.cookies.rawValue, "cookieSites": cookieSites, "darkSites": darkSites,
                                       "dark": config.web.flipsLight && config.web.dark == .always ? "auto" : "off"]
        let json = (try? JSONSerialization.data(withJSONObject: settings, options: .sortedKeys)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        return "\(CustomScript.mark)const SETTINGS = \(json);\n\(Self.pageTools)"
    }

    private static let pageTools = Bundle.module.url(forResource: "page-tools", withExtension: "js").flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""

    func choice(_ host: String) -> SiteChoice { device.sites[host] ?? SiteChoice() }

    /// Whether ads and trackers are blocked on a site: what you chose here, then what the settings say.
    func blocksAds(on host: String?) -> Bool {
        guard let host else { return config.blockAds }
        if passed.contains(host) { return false }
        let site = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        return choice(site).adBlocking ?? config.web.site(host).adBlocking ?? (config.blockAds && !config.blockingAllowed.contains { host == $0 || host.hasSuffix("." + $0) })
    }

    func textSize(on site: String) -> Double { choice(site).textSize ?? config.mobile.textSize }

    func wantsDark(_ site: String) -> Bool { choice(site).dark ?? config.web.site(site).dark ?? (config.web.dark == .always) }

    /// Changes what you chose for the page's site and shows it at once, in every tab that's on that site.
    func choose(for page: Page, _ change: (inout SiteChoice) -> Void) {
        guard let site = page.site else { return }
        device.choose(site, change)
        eachPage { p in
            p.setScripts()
            if p.site == site { p.setLook(for: site, live: true) }
        }
    }

    /// One step bigger (1) or smaller (-1), or back to the usual size (0).
    func resizeText(_ step: Int) {
        guard let page = activePage, let site = page.site else { return }
        let sizes = DeviceSettings.textSizes, now = textSize(on: site)
        let next = switch step {
        case 1: sizes.first { $0 > now } ?? now
        case -1: sizes.last { $0 < now } ?? now
        default: config.mobile.textSize
        }
        choose(for: page) { $0.textSize = next == config.mobile.textSize ? nil : next }
        if sheet != .pageTools { say("Text size \(Int(next))%") }
    }

    func setDark(_ on: Bool) {
        guard let page = activePage, let site = page.site else { return }
        let usual = config.web.site(site).dark ?? (config.web.dark == .always)
        choose(for: page) { $0.dark = on == usual ? nil : on }
    }

    func setBlocking(_ on: Bool) {
        guard let page = activePage, let site = page.site else { return }
        passed.remove(site)
        choose(for: page) { $0.adBlocking = on }
        page.setRules(for: page.web.url?.host())
        page.reload()
    }

    /// Opens a page that a filter list blocks, until Valerie closes.
    func openAnyway(_ p: PageProblem, in page: Page) {
        guard let host = URL(string: p.url)?.host() else { return }
        passed.insert(host)
        page.load(p.url)
    }

    // MARK: reader and reading list

    /// Shows the page's article as clean text.
    func openReader() {
        guard let page = activePage, page.problem == nil else { return say("Open a page first") }
        Task {
            guard let a = await page.article() else { return say("There’s no article on this page") }
            reading = a
            sheet = .reader
        }
    }

    func readLater() {
        guard let page = activePage, let url = page.web.url?.absoluteString, url.hasPrefix("http") else { return say("Open a page first") }
        guard !isPrivate(page.id) else { return say("Private pages aren’t kept") }
        let title = page.web.title.flatMap { $0.isEmpty ? nil : $0 } ?? Routing.site(url)
        Task {
            let article = await page.article()
            keepToRead(url, title: title, article: article)
        }
    }

    func keepToRead(_ url: String, title: String, article: Article? = nil) {
        let item = ReadingList.Item(url: url, title: title, added: BrowserState.now(), hasText: article != nil)
        if let article { store.save(article, item.file) }
        readingList.add(item).forEach { store.write(nil, $0) }
        feel(.done)
        say(article == nil ? "Saved to your reading list" : "Saved to read without internet", action: ("Show", { [weak self] in self?.sheet = .readingList }))
    }

    /// Its text when that's here, otherwise the page itself.
    func open(_ item: ReadingList.Item) {
        readingList.mark(item.id, read: true)
        if item.hasText, let a = store.load(Article.self, item.file) {
            reading = a
            sheet = .reader
        } else {
            sheet = nil
            open(item.url, title: item.title)
        }
    }

    func dropFromReadingList(_ id: String) { readingList.remove(id).forEach { store.write(nil, $0) } }

    // MARK: paper

    func printPage() {
        guard let page = activePage, page.problem == nil else { return say("Open a page first") }
        let c = UIPrintInteractionController.shared, info = UIPrintInfo.printInfo()
        info.jobName = page.web.title ?? Routing.site(page.web.url?.absoluteString ?? "")
        c.printInfo = info
        c.printFormatter = page.web.viewPrintFormatter()
        if UIDevice.current.userInterfaceIdiom == .pad {
            c.present(from: CGRect(x: page.web.bounds.midX, y: page.web.bounds.maxY - 60, width: 1, height: 1), in: page.web, animated: true)
        } else {
            c.present(animated: true)
        }
    }

    func savePDF() {
        guard let page = activePage, page.problem == nil else { return say("Open a page first") }
        do { page.offer([try page.pdf()]) } catch {
            feel(.failed)
            say("The PDF couldn’t be made")
        }
    }
}

extension Page {
    /// The host that your choices go by.
    var site: String? { web.url.flatMap { $0.scheme?.hasPrefix("http") == true ? Routing.site($0.absoluteString) : nil }.flatMap { $0.isEmpty ? nil : $0 } }

    /// Text size and light or dark, for the site a page is on or goes to.
    func setLook(for host: String?, live: Bool = false) {
        guard let browser else { return }
        let site = host.map { $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0 } ?? ""
        let zoom = browser.textSize(on: site) / 100, dark = browser.wantsDark(site)
        // Safari's own way to bigger text. On an iPhone `pageZoom` widens the page and shrinks it to fit again, so nothing grows (WebKit bug 213603).
        if web.responds(to: NSSelectorFromString("_setViewScale:")) {
            if web.value(forKey: "viewScale") as? Double != zoom { web.setValue(zoom, forKey: "viewScale") }
        } else if web.pageZoom != zoom { web.pageZoom = zoom }
        (web as? PageWebView)?.dark = dark
        guard live else { return }
        let mode = browser.choice(site).dark ?? browser.config.web.site(site).dark
        let word = mode.map { $0 ? "on" : "off" } ?? (browser.config.web.flipsLight && dark ? "auto" : "off")
        // The site first gets the time to use a dark look of its own.
        Task { _ = await web.ask("await new Promise(r => setTimeout(r, 150)); __valerie.dark('\(word)')") }
    }

    func article() async -> Article? {
        guard let url = web.url?.absoluteString else { return nil }
        var got = await web.ask("return __valerie.article()")
        guard !got.isEmpty else { return nil }
        let title = got.removeFirst()
        let blocks = stride(from: 0, to: got.count - 2, by: 3).map { Article.Block(kind: got[$0], text: got[$0 + 1], alt: got[$0 + 2].isEmpty ? nil : got[$0 + 2]) }
        return blocks.isEmpty ? nil : Article(url: url, title: title, blocks: blocks)
    }

    /// The page on paper of this region's size, in a file that can be shared.
    func pdf() throws -> URL {
        let paper = Locale.current.measurementSystem == .us ? CGSize(width: 612, height: 792) : CGSize(width: 595, height: 842)
        let r = UIPrintPageRenderer()
        r.addPrintFormatter(web.viewPrintFormatter(), startingAtPageAt: 0)
        r.setValue(CGRect(origin: .zero, size: paper), forKey: "paperRect")
        r.setValue(CGRect(origin: .zero, size: paper).insetBy(dx: 36, dy: 40), forKey: "printableRect")
        r.prepare(forDrawingPages: NSRange(location: 0, length: 1))
        let pages = min(r.numberOfPages, 500)
        guard pages > 0 else { throw CocoaError(.fileWriteUnknown) }
        let data = UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: paper)).pdfData { c in
            for i in 0..<pages {
                c.beginPage()
                r.drawPage(at: i, in: c.pdfContextBounds)
            }
        }
        let name = (web.title.flatMap { $0.isEmpty ? nil : $0 } ?? site ?? "Page").components(separatedBy: CharacterSet(charactersIn: "/:\\\n")).joined(separator: " ").prefix(80)
        let file = FileManager.default.temporaryDirectory.appending(path: "\(name).pdf")
        try data.write(to: file)
        return file
    }

    // MARK: pictures

    /// The address of the picture under the finger that opened a menu.
    func picture(under finger: CGPoint) async -> URL? {
        guard let window = web.window else { return nil }
        let p = web.convert(finger, from: window), s = web.scrollView, zoom = s.zoomScale
        let x = (p.x - s.adjustedContentInset.left) / zoom, y = (p.y - s.adjustedContentInset.top) / zoom
        let found = await web.ask("return __valerie.picture(\(x), \(y))")
        return found.first.flatMap { URL(string: $0, relativeTo: web.url)?.absoluteURL }
    }

    /// Asks the page for what only it can read, and the site for the rest, with this tab's cookies.
    private func data(of picture: URL) async -> Data? {
        if picture.scheme == "data" { return try? Data(contentsOf: picture) }
        if picture.scheme == "blob" { return await web.ask("return await __valerie.bytes('\(picture.absoluteString)')").first.flatMap(URL.init).flatMap { try? Data(contentsOf: $0) } }
        var r = URLRequest(url: picture)
        let cookies = await web.configuration.websiteDataStore.httpCookieStore.allCookies().filter { c in
            let d = c.domain.hasPrefix(".") ? String(c.domain.dropFirst()) : c.domain, host = picture.host() ?? ""
            return (host == d || c.domain.hasPrefix(".") && host.hasSuffix("." + d)) && picture.path().hasPrefix(c.path) && (!c.isSecure || picture.scheme == "https")
        }
        HTTPCookie.requestHeaderFields(with: cookies).forEach { r.setValue($1, forHTTPHeaderField: $0) }
        if let page = web.url, page.scheme == picture.scheme { r.setValue("\(page.scheme ?? "https")://\(page.host() ?? "")/", forHTTPHeaderField: "Referer") }
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        guard let (data, answer) = try? await session.data(for: r), (answer as? HTTPURLResponse)?.statusCode ?? 200 < 400 else { return nil }
        return data
    }

    func pictureMenu(_ picture: URL, _ browser: Browser) -> UIMenu {
        func item(_ title: String, _ symbol: String, _ run: @escaping @MainActor (Data) async -> Void) -> UIAction {
            UIAction(title: title, image: UIImage(systemName: symbol)) { [weak self] _ in
                Task {
                    guard let data = await self?.data(of: picture), UIImage(data: data) != nil else {
                        browser.feel(.failed)
                        return browser.say("The picture couldn’t be loaded")
                    }
                    await run(data)
                }
            }
        }
        var items: [UIMenuElement] = [
            item("Save to Photos", "square.and.arrow.down") { data in
                do {
                    try await PHPhotoLibrary.shared().performChanges { @Sendable in PHAssetCreationRequest.forAsset().addResource(with: .photo, data: data, options: nil) }
                    browser.feel(.done)
                    browser.say("Saved to Photos")
                } catch {
                    browser.feel(.failed)
                    browser.say("Valerie may not add to Photos. Allow it in the Settings app.")
                }
            },
            item("Copy Picture", "photo.on.rectangle") { data in
                UIPasteboard.general.image = UIImage(data: data)
                browser.feel(.snap)
                browser.say("Copied")
            },
            item("Share Picture…", "square.and.arrow.up") { [weak self] data in if let i = UIImage(data: data) { self?.offer([i]) } },
        ]
        if picture.scheme?.hasPrefix("http") == true {
            items.append(UIAction(title: "Open Picture in New Tab", image: UIImage(systemName: "plus.square.on.square")) { [weak self] _ in browser.open(picture.absoluteString, after: self?.id) })
        }
        return UIMenu(options: .displayInline, children: items)
    }
}
#endif
