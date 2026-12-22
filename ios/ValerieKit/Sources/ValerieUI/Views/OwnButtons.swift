#if canImport(UIKit)
import SwiftUI
import ValerieCore
import WebKit

extension Browser {
    func buttons(_ place: CustomButton.Place) -> [CustomButton] { config.mobile.buttons.filter { $0.places.contains(place) } }

    /// Does what one of your buttons says, one thing after another.
    func run(_ b: CustomButton) {
        if let code = b.asCode, !asks.allowed.contains(code.id) {
            return say("“\(b.name)” needs your OK first", action: ("Show", { [weak self] in self?.customize() }))
        }
        let tab = activeTab.flatMap { state.tabs[$0] }, url = tab?.url ?? "", title = tab?.displayTitle ?? ""
        for step in b.steps {
            switch step {
            case .command(let c): run(c)
            case .open(let to, let place):
                if tab == nil, to.contains("{url}") || to.contains("{site}") || to.contains("{title}") { return say("Open a page first") }
                let address = Routing.resolve(CustomButton.fill(to, url: url, title: title, address: true), searchEngine: searchEngine)
                // A script would go around your OK.
                guard address.lowercased().hasPrefix("http") else { return say("“\(b.name)” has an address that can’t be opened") }
                if place == .thisTab, let id = activeTab { page(id).load(address) } else { open(address, activate: place != .background) }
            case .space(let name):
                if let i = state.spaces.firstIndex(where: { $0.name == name }) { go(toSpace: i) } else { say("There’s no space called \(name)") }
            case .copy(let text): copy(CustomButton.fill(text, url: url, title: title, address: false))
            case .script(let js):
                guard let page = activePage else { return say("Open a page first") }
                Task {
                    if let problem = await page.web.run(js) {
                        Log.line("custom", "a button's script failed: \(problem)")
                        say("“\(b.name)” didn’t work on this page")
                    }
                }
            }
        }
    }
}

extension WKWebView {
    /// Away from the page's own scripts, and from Valerie's.
    static let own = WKContentWorld.world(name: "valerie-custom")

    /// Runs your code in the page. Returns what went wrong.
    func run(_ js: String) async -> String? {
        await withCheckedContinuation { done in
            __callAsyncJavaScript(js, arguments: nil, inFrame: nil, in: Self.own) { _, error in
                // A result that can't be handed over isn't a mistake in the script.
                let e = (error as? WKError).flatMap { $0.code == .javaScriptResultTypeIsUnsupported ? nil : $0 }
                done.resume(returning: e.map { ($0.userInfo["WKJavaScriptExceptionMessage"] as? String) ?? $0.localizedDescription })
            }
        }
    }
}

/// An SF Symbol by name, or an emoji.
struct OwnIcon: View {
    var icon: String
    var size: CGFloat = 17
    var body: some View {
        if UIImage(systemName: icon) != nil { Image(systemName: icon).font(.system(size: size, weight: .semibold))
        } else if let c = icon.first, !c.isASCII { Text(verbatim: String(c)).font(.system(size: size))
        } else { Image(systemName: "bolt").font(.system(size: size, weight: .semibold)) }
    }
}

/// The first two of your buttons for the bar.
struct OwnBarButtons: View {
    static let most = 2, width: CGFloat = 44
    @Environment(Browser.self) private var browser
    var body: some View {
        ForEach(browser.buttons(.bar).prefix(Self.most)) { b in
            Button { browser.run(b) } label: { OwnIcon(icon: b.icon).target(Self.width, 52) }
                .contextMenu { ChangeThis("my button “\(b.name)” in the bar") }
                .accessibilityLabel(Text(verbatim: b.name)).accessibilityIdentifier("own-button")
        }
    }
}

/// Your buttons in the address's menu.
struct OwnMenuButtons: View {
    @Environment(Browser.self) private var browser
    var body: some View {
        let own = browser.buttons(.menu)
        if !own.isEmpty {
            Divider()
            ForEach(own) { b in
                Button { browser.run(b) } label: {
                    if UIImage(systemName: b.icon) != nil { Label { Text(verbatim: b.name) } icon: { Image(systemName: b.icon) } } else { Text(verbatim: b.icon.isEmpty ? b.name : "\(b.icon)  \(b.name)") }
                }
            }
        }
    }
}

/// Your widgets and buttons on the Mobile space's start page, above its tiles.
struct OwnStart: View {
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    var body: some View {
        let widgets = browser.config.mobile.widgets, buttons = browser.buttons(.start)
        if !widgets.isEmpty || !buttons.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(widgets.enumerated()), id: \.offset) { WidgetCard(widget: $1) }
                if !buttons.isEmpty {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 10)], spacing: 10) {
                        ForEach(buttons) { b in
                            Button { browser.run(b) } label: {
                                HStack(spacing: 8) {
                                    OwnIcon(icon: b.icon, size: 16)
                                    Text(verbatim: b.name).font(.body.weight(.medium)).lineLimit(1).minimumScaleFactor(0.8)
                                }
                                .padding(.horizontal, 14).frame(maxWidth: .infinity, minHeight: 50).background(look.tile, in: Capsule()).contentShape(Capsule())
                            }
                            .contextMenu { ChangeThis("my button “\(b.name)” on the start page") }
                            .accessibilityLabel(Text(verbatim: b.name))
                            .accessibilityIdentifier("own-button")
                        }
                    }
                }
            }
            .padding(.horizontal, 20)
        }
    }
}

private struct WidgetCard: View {
    var widget: CustomWidget
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        VStack(alignment: .leading, spacing: 6) {
            if !widget.name.isEmpty { Text(verbatim: widget.name).font(.footnote.weight(.semibold)).foregroundStyle(look.dim).accessibilityAddTraits(.isHeader) }
            switch widget.content {
            case .text(let t):
                TimelineView(.everyMinute) { now in
                    Text(verbatim: CustomWidget.fill(t, now: now.date)).font(.title3.weight(.medium)).monospacedDigit().foregroundStyle(look.text)
                }
            case .links(let links):
                ForEach(Array(links.enumerated()), id: \.offset) { _, l in
                    Button { open(l.url) } label: {
                        HStack(spacing: 12) {
                            SiteIcon(url: l.url, title: l.name, size: 22)
                            Text(verbatim: l.name).font(.body).foregroundStyle(look.text).lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .accessibilityLabel(Text(verbatim: l.name))
                }
            case .html(let html, let height):
                if let code = widget.asCode, browser.asks.allowed.contains(code.id) {
                    HTMLWidget(html: html, look: look) { open($0) }.frame(height: height).clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                } else {
                    Button("Needs your OK") { browser.customize() }.font(.subheadline.weight(.semibold)).foregroundStyle(look.accentText).frame(minHeight: 44)
                }
            }
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading).background(look.tile, in: shape).contentShape(shape)
        .contextMenu { ChangeThis("my widget “\(widget.name)” on the start page") }
        .accessibilityElement(children: .contain).accessibilityIdentifier("own-widget")
    }

    private func open(_ url: String) {
        let to = Routing.resolve(url, searchEngine: browser.searchEngine)
        if to.lowercased().hasPrefix("http") { browser.open(to) }
    }
}

/// A small page of your own. It has no logins, keeps nothing and can't reach the app.
private struct HTMLWidget: UIViewRepresentable {
    var html: String
    var look: Theme
    var open: (String) -> Void

    final class Coordinator: NSObject, WKNavigationDelegate {
        var open: (String) -> Void = { _ in }
        var shown = ""
        func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            // Its own page comes from the settings; a link you tap opens in a tab, and nothing else takes its place.
            guard a.targetFrame?.isMainFrame != false, a.request.url?.absoluteString != "about:blank" else { return decisionHandler(a.targetFrame == nil ? .cancel : .allow) }
            if a.navigationType == .linkActivated, let u = a.request.url?.absoluteString { open(u) }
            decisionHandler(.cancel)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let c = WKWebViewConfiguration()
        c.websiteDataStore = .nonPersistent()
        c.mediaTypesRequiringUserActionForPlayback = .all
        c.allowsInlineMediaPlayback = true
        let w = WKWebView(frame: .zero, configuration: c)
        w.navigationDelegate = context.coordinator
        (w.isOpaque, w.backgroundColor, w.scrollView.backgroundColor) = (false, .clear, .clear)
        w.scrollView.bounces = false
        return w
    }

    func updateUIView(_ w: WKWebView, context: Context) {
        context.coordinator.open = open
        func css(_ c: RGB, _ a: Double = 1) -> String { "rgba(\(Int(c.r * 255)),\(Int(c.g * 255)),\(Int(c.b * 255)),\(a))" }
        let page = """
        <!doctype html><meta name=viewport content="width=device-width,initial-scale=1"><style>:root{color-scheme:\(look.light ? "light" : "dark");--text:\(css(look.fg));--dim:\(css(look.fg, 0.6));--accent:\(css(look.accent))}
        body{margin:0;background:transparent;color:var(--text);font:-apple-system-body}a{color:var(--accent)}</style>\(html)
        """
        guard context.coordinator.shown != page else { return }
        context.coordinator.shown = page
        w.loadHTMLString(page, baseURL: nil)
    }
}
#endif
