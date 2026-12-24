#if canImport(UIKit)
import SwiftUI
import ValerieCore
import WebKit

/// What a window of its own on an iPad starts with. Its page isn't one of your tabs until you move it there, so no tab is ever in two places.
public struct WindowPage: Codable, Hashable, Sendable {
    var id = UUID()
    var url: String
    var profile: String
}

extension Browser {
    /// Takes a tab out of the list into a window of its own; a saved one stays where it is, and its address opens there.
    func windowPage(for id: TabID) -> WindowPage? {
        guard config.mobile.pageWindows, !isPrivate(id), let t = state.tabs[id], t.url.hasPrefix("http"), let place = state.place(of: id) else { return nil }
        return WindowPage(url: t.url, profile: profile(of: state.spaces[place.space]))
    }

    fileprivate func pageForWindow(_ w: WindowPage) -> Page {
        // Below every tab's number, so nothing takes it for one.
        let id = -1 - loose.count - (loose.keys.min().map { -$0 } ?? 0)
        let p = Page(id: id, web: PageWebView(frame: .zero, configuration: engine.configuration(store: engine.store(profile: w.profile), passkeys: offersPasskeys, extensions: extensions.controller(profile: w.profile))), profile: w.profile, browser: self)
        loose[id] = p
        if !w.url.isEmpty { p.load(w.url) }
        return p
    }
}

/// The first window has your tabs and spaces. Another one, however the system came to open it, has one page.
public struct AnyWindow: View {
    var browser: Browser
    var opens: WindowPage?
    @State private var me = UUID()

    public init(_ browser: Browser, opens: WindowPage? = nil) { (self.browser, self.opens) = (browser, opens) }

    public var body: some View {
        Group {
            if let opens {
                PageWindow(start: opens)
            } else if browser.mainWindow == nil || browser.mainWindow == me {
                RootView(browser).background { SceneFinder { browser.mainScene = $0 } }
            } else {
                PageWindow(start: WindowPage(url: "", profile: browser.profile(of: browser.space)))
            }
        }
        .environment(browser)
        .onAppear { if opens == nil, browser.mainWindow == nil { browser.mainWindow = me } }
        .onDisappear { if browser.mainWindow == me { browser.mainWindow = nil } }
    }
}

/// Tells which of the system's windows a view is in.
private struct SceneFinder: UIViewRepresentable {
    var found: (UIWindowScene) -> Void

    final class Probe: UIView {
        var found: ((UIWindowScene) -> Void)?
        override func didMoveToWindow() { if let s = window?.windowScene { found?(s) } }
    }

    func makeUIView(context: Context) -> Probe {
        let v = Probe()
        (v.found, v.isUserInteractionEnabled) = (found, false)
        return v
    }

    func updateUIView(_ v: Probe, context: Context) {}
}

/// The window's own colour for its buttons hides that the system would dim them.
private struct Off: ViewModifier {
    var off: Bool
    init(_ off: Bool) { self.off = off }
    func body(content: Content) -> some View { content.disabled(off).opacity(off ? 0.35 : 1) }
}

/// One page with the few buttons it needs.
struct PageWindow: View {
    var start: WindowPage
    @Environment(Browser.self) private var browser
    @Environment(\.dismiss) private var dismiss
    @State private var page: Page?
    @State private var text = ""
    @FocusState private var typing: Bool

    var body: some View {
        let look = browser.theme(at: browser.state.activeSpace)
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                button("Back", "chevron.backward") { page?.stepBack() }.modifier(Off(page?.canStepBack != true))
                button("Forward", "chevron.forward") { page?.web.goForward() }.modifier(Off(page?.canGoForward != true))
                TextField("Search or go to a site", text: $text)
                    .focused($typing).keyboardType(.webSearch).textInputAutocapitalization(.never).autocorrectionDisabled().submitLabel(.go).onSubmit(go)
                    .padding(.horizontal, 14).frame(minHeight: 40).background(look.tile, in: Capsule()).accessibilityIdentifier("window-address")
                button(page?.loading == true ? "Stop" : "Reload", page?.loading == true ? "xmark" : "arrow.clockwise") { page?.loading == true ? page?.web.stopLoading() : page?.reload() }
                button("Share", "square.and.arrow.up") { page?.share() }
                button("Move to Your Tabs", "square.on.square") { moveToTabs() }.modifier(Off(page?.web.url == nil))
            }
            .padding(.horizontal, 10).padding(.vertical, 6).foregroundStyle(look.text)
            if let page {
                ZStack {
                    PageHost(web: page.web, covered: 0).opacity(page.problem == nil ? 1 : 0.011)
                    if let p = page.problem { WindowProblem(problem: p, page: page) }
                }
                .ignoresSafeArea(edges: .bottom)
            } else {
                Spacer()
            }
        }
        .background { Backdrop().ignoresSafeArea() }
        .overlay { if let page { LoginLayer(window: page.id) } }
        .environment(\.look, look).environment(\.colorScheme, look.scheme).tint(look.accentText).preferredColorScheme(look.scheme)
        .onAppear { if page == nil { page = browser.pageForWindow(start) } }
        .onDisappear { if let page { browser.loose[page.id] = nil } }
        .onChange(of: page?.address ?? "", initial: true) { _, now in if !typing { text = now } }
        .onChange(of: typing) { _, now in text = now ? page?.web.url?.absoluteString ?? text : page?.address ?? "" }
    }

    private func go() {
        let to = Routing.resolve(text, searchEngine: browser.searchEngine)
        typing = false
        page?.load(to)
    }

    private func moveToTabs() {
        guard let url = page?.web.url?.absoluteString else { return }
        let mine = page?.web.window?.windowScene?.session
        browser.open(url, title: page?.web.title ?? "")
        guard let mine else { return dismiss() }
        // In this order and at once: a window that isn't in front any more can't be closed, and without the second you'd land on the Home Screen.
        let app = UIApplication.shared, tabs = browser.mainScene.map { UISceneSessionActivationRequest(session: $0.session) } ?? UISceneSessionActivationRequest()
        app.requestSceneSessionDestruction(mine, options: nil) { Log.line("window", "it didn't close: \($0)") }
        app.activateSceneSession(for: tabs) { Log.line("window", "your tabs didn't come to the front: \($0)") }
    }

    private func button(_ name: LocalizedStringKey, _ symbol: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) { Image(systemName: symbol).font(.system(size: 16, weight: .medium)).target() }.accessibilityLabel(name).hoverEffect()
    }

    private struct WindowProblem: View {
        var problem: PageProblem
        var page: Page
        @Environment(Browser.self) private var browser
        @Environment(\.look) private var look

        var body: some View {
            VStack(alignment: .leading, spacing: 12) {
                Text(problem.title).font(.title2.weight(.bold)).foregroundStyle(look.text)
                Text(problem.detail).foregroundStyle(look.dim)
                HStack(spacing: 18) {
                    Button("Try Again") { page.reload() }
                    if problem.fix == .openAnyway { Button("Open Anyway") { browser.openAnyway(problem, in: page) } }
                }
                .fontWeight(.semibold).frame(minHeight: 44)
            }
            .frame(maxWidth: 420, alignment: .leading).padding(28)
        }
    }
}

/// "Open in New Window" in a tab's menu, where the system has windows.
struct OpenInWindow: View {
    var id: TabID
    @Environment(Browser.self) private var browser
    @Environment(\.openWindow) private var openWindow
    @Environment(\.supportsMultipleWindows) private var several

    var body: some View {
        if several, let w = browser.windowPage(for: id) {
            Button("Open in New Window", systemImage: "macwindow.badge.plus") {
                openWindow(value: w)
                if !browser.state.isSaved(id) { browser.close(id, quietly: true) }
            }
        }
    }
}
#endif
#if canImport(UIKit)
import SwiftUI
import ValerieCore
import WebKit

/// What a window of its own on an iPad starts with. Its page isn't one of your tabs until you move it there, so no tab is ever in two places.
public struct WindowPage: Codable, Hashable, Sendable {
    var id = UUID()
    var url: String
    var profile: String
}

extension Browser {
    /// Takes a tab out of the list into a window of its own; a saved one stays where it is, and its address opens there.
    func windowPage(for id: TabID) -> WindowPage? {
        guard config.mobile.pageWindows, !isPrivate(id), let t = state.tabs[id], t.url.hasPrefix("http"), let place = state.place(of: id) else { return nil }
        return WindowPage(url: t.url, profile: profile(of: state.spaces[place.space]))
    }

    fileprivate func pageForWindow(_ w: WindowPage) -> Page {
        // Below every tab's number, so nothing takes it for one.
        let id = -1 - loose.count - (loose.keys.min().map { -$0 } ?? 0)
        let p = Page(id: id, web: PageWebView(frame: .zero, configuration: engine.configuration(store: engine.store(profile: w.profile), passkeys: offersPasskeys)), browser: self)
        loose[id] = p
        if !w.url.isEmpty { p.load(w.url) }
        return p
    }
}

/// The first window has your tabs and spaces. Another one, however the system came to open it, has one page.
public struct AnyWindow: View {
    var browser: Browser
    var opens: WindowPage?
    @State private var me = UUID()

    public init(_ browser: Browser, opens: WindowPage? = nil) { (self.browser, self.opens) = (browser, opens) }

    public var body: some View {
        Group {
            if let opens {
                PageWindow(start: opens)
            } else if browser.mainWindow == nil || browser.mainWindow == me {
                RootView(browser).background { SceneFinder { browser.mainScene = $0 } }
            } else {
                PageWindow(start: WindowPage(url: "", profile: browser.profile(of: browser.space)))
            }
        }
        .environment(browser)
        .onAppear { if opens == nil, browser.mainWindow == nil { browser.mainWindow = me } }
        .onDisappear { if browser.mainWindow == me { browser.mainWindow = nil } }
    }
}

/// Tells which of the system's windows a view is in.
private struct SceneFinder: UIViewRepresentable {
    var found: (UIWindowScene) -> Void

    final class Probe: UIView {
        var found: ((UIWindowScene) -> Void)?
        override func didMoveToWindow() { if let s = window?.windowScene { found?(s) } }
    }

    func makeUIView(context: Context) -> Probe {
        let v = Probe()
        (v.found, v.isUserInteractionEnabled) = (found, false)
        return v
    }

    func updateUIView(_ v: Probe, context: Context) {}
}

/// The window's own colour for its buttons hides that the system would dim them.
private struct Off: ViewModifier {
    var off: Bool
    init(_ off: Bool) { self.off = off }
    func body(content: Content) -> some View { content.disabled(off).opacity(off ? 0.35 : 1) }
}

/// One page with the few buttons it needs.
struct PageWindow: View {
    var start: WindowPage
    @Environment(Browser.self) private var browser
    @Environment(\.dismiss) private var dismiss
    @State private var page: Page?
    @State private var text = ""
    @FocusState private var typing: Bool

    var body: some View {
        let look = browser.theme(at: browser.state.activeSpace)
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                button("Back", "chevron.backward") { page?.stepBack() }.modifier(Off(page?.canStepBack != true))
                button("Forward", "chevron.forward") { page?.web.goForward() }.modifier(Off(page?.canGoForward != true))
                TextField("Search or go to a site", text: $text)
                    .focused($typing).keyboardType(.webSearch).textInputAutocapitalization(.never).autocorrectionDisabled().submitLabel(.go).onSubmit(go)
                    .padding(.horizontal, 14).frame(minHeight: 40).background(look.tile, in: Capsule()).accessibilityIdentifier("window-address")
                button(page?.loading == true ? "Stop" : "Reload", page?.loading == true ? "xmark" : "arrow.clockwise") { page?.loading == true ? page?.web.stopLoading() : page?.reload() }
                button("Share", "square.and.arrow.up") { page?.share() }
                button("Move to Your Tabs", "square.on.square") { moveToTabs() }.modifier(Off(page?.web.url == nil))
            }
            .padding(.horizontal, 10).padding(.vertical, 6).foregroundStyle(look.text)
            if let page {
                ZStack {
                    PageHost(web: page.web, covered: 0).opacity(page.problem == nil ? 1 : 0.011)
                    if let p = page.problem { WindowProblem(problem: p, page: page) }
                }
                .ignoresSafeArea(edges: .bottom)
            } else {
                Spacer()
            }
        }
        .background { Backdrop().ignoresSafeArea() }
        .environment(\.look, look).environment(\.colorScheme, look.scheme).tint(look.accentText).preferredColorScheme(look.scheme)
        .onAppear { if page == nil { page = browser.pageForWindow(start) } }
        .onDisappear { if let page { browser.loose[page.id] = nil } }
        .onChange(of: page?.address ?? "", initial: true) { _, now in if !typing { text = now } }
        .onChange(of: typing) { _, now in text = now ? page?.web.url?.absoluteString ?? text : page?.address ?? "" }
    }

    private func go() {
        let to = Routing.resolve(text, searchEngine: browser.searchEngine)
        typing = false
        page?.load(to)
    }

    private func moveToTabs() {
        guard let url = page?.web.url?.absoluteString else { return }
        browser.open(url, title: page?.web.title ?? "")
        guard let mine else { return dismiss() }
        // In this order and at once: a window that isn't in front any more can't be closed, and without the second you'd land on the Home Screen.
        let app = UIApplication.shared, tabs = browser.mainScene.map { UISceneSessionActivationRequest(session: $0.session) } ?? UISceneSessionActivationRequest()
        app.requestSceneSessionDestruction(mine, options: nil) { Log.line("window", "it didn't close: \($0)") }
        app.activateSceneSession(for: tabs) { Log.line("window", "your tabs didn't come to the front: \($0)") }
    }

    private func button(_ name: LocalizedStringKey, _ symbol: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) { Image(systemName: symbol).font(.system(size: 16, weight: .medium)).target() }.accessibilityLabel(name).hoverEffect()
    }

    private struct WindowProblem: View {
        var problem: PageProblem
        var page: Page
        @Environment(Browser.self) private var browser
        @Environment(\.look) private var look

        var body: some View {
            VStack(alignment: .leading, spacing: 12) {
                Text(problem.title).font(.title2.weight(.bold)).foregroundStyle(look.text)
                Text(problem.detail).foregroundStyle(look.dim)
                HStack(spacing: 18) {
                    Button("Try Again") { page.reload() }
                    if problem.fix == .openAnyway { Button("Open Anyway") { browser.openAnyway(problem, in: page) } }
                }
                .fontWeight(.semibold).frame(minHeight: 44)
            }
            .frame(maxWidth: 420, alignment: .leading).padding(28)
        }
    }
}

/// "Open in New Window" in a tab's menu, where the system has windows.
struct OpenInWindow: View {
    var id: TabID
    @Environment(Browser.self) private var browser
    @Environment(\.openWindow) private var openWindow
    @Environment(\.supportsMultipleWindows) private var several

    var body: some View {
        if several, let w = browser.windowPage(for: id) {
            Button("Open in New Window", systemImage: "macwindow.badge.plus") {
                openWindow(value: w)
                if !browser.state.isSaved(id) { browser.close(id, quietly: true) }
            }
        }
    }
}
#endif
