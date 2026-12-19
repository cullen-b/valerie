#if canImport(UIKit)
import QuickLook
import SwiftUI
import ValerieCore

public struct RootView: View {
    @State private var browser: Browser
    @Environment(\.scenePhase) private var phase

    public init(_ browser: Browser) { _browser = State(initialValue: browser) }

    public var body: some View {
        @Bindable var browser = browser
        let look = browser.look
        WindowReader { window in
            Stage(window: window)
        }
        .ignoresSafeArea(.keyboard)
        .overlay { CommandBarLayer() }
        .overlay { if !browser.device.welcomed { Welcome().transition(.opacity) } }
        .environment(browser)
        .environment(\.look, look)
        .tint(look.tint)
        .preferredColorScheme(look.scheme)
        .sheet(item: $browser.sheet) { sheet in
            Group {
                switch sheet {
                case .settings: SettingsView()
                case .sync: SyncSetup()
                case .scanner: CodeScanner()
                case .voice: VoiceSearch()
                }
            }
            .environment(browser).environment(\.look, look).tint(look.accentText)
        }
        .quickLookPreview($browser.preview)
        .alert("Rename", isPresented: Binding(get: { browser.renaming != nil }, set: { if !$0 { browser.renaming = nil } }), presenting: browser.renaming) { id in
            RenameFields(browser: browser, id: id)
        }
        .onChange(of: phase) { _, now in if now == .active { browser.becameActive() } }
        .onAppear { LaunchClock.firstFrame() }
    }
}

private struct RenameFields: View {
    var browser: Browser
    var id: TabID
    @State private var name = ""
    var body: some View {
        TextField("Name", text: $name)
            .onAppear { name = browser.state.folderName(id) ?? browser.state.tabs[id]?.displayTitle ?? "" }
        Button("Cancel", role: .cancel) {}
        Button("Save") { browser.edit { $0.rename(id, to: name) } }
    }
}

/// How long the launch took, from the process starting to the first frame with the last page's picture.
enum LaunchClock {
    private static var done = false

    static func firstFrame() {
        guard !done else { return }
        done = true
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return }
        let t = info.kp_proc.p_starttime, start = Double(t.tv_sec) + Double(t.tv_usec) / 1e6
        Log.line("speed", "launch to first frame \(Int((Date().timeIntervalSince1970 - start) * 1000)) ms")
    }
}

/// Turns what the system says about the window into a `StageLayout.Window`.
private struct WindowReader<Content: View>: View {
    @ViewBuilder var content: (StageLayout.Window) -> Content
    @Environment(Browser.self) private var browser: Browser?
    @Environment(\.horizontalSizeClass) private var width

    var body: some View {
        if #available(iOS 27.1, *) {
            FoldAware(regular: width == .regular, content: content)
        } else {
            GeometryReader { g in content(StageLayout.Window(g, regular: width == .regular)) }
        }
    }
}

@available(iOS 27.1, *)
private struct FoldAware<Content: View>: View {
    var regular: Bool
    var content: (StageLayout.Window) -> Content
    @Environment(\.toolbarVerticalEdge) private var edge

    var body: some View {
        GeometryReader { g in
            var w = StageLayout.Window(g, regular: regular)
            let _ = {
                // Region frames start below the safe area, like everything GeometryReader measures.
                let move = { (r: CGRect) in r.offsetBy(dx: g.safeAreaInsets.leading, dy: g.safeAreaInsets.top) }
                w.barEdge = edge.map { $0 == .leading ? .leading : .trailing } ?? .bottom
                w.fold = g.reservedRegions(kind: .division).first(where: \.isActive).map { move($0.frame) }
                w.covered = g.reservedRegions(kind: .occlusion).filter(\.isActive).map { move($0.frame) }
            }()
            content(w)
        }
    }
}

extension StageLayout.Window {
    init(_ g: GeometryProxy, regular: Bool) {
        let s = g.safeAreaInsets
        self.init(size: CGSize(width: g.size.width + s.leading + s.trailing, height: g.size.height + s.top + s.bottom),
                  safe: .init(top: s.top, leading: s.leading, bottom: s.bottom, trailing: s.trailing), regular: regular)
    }
}

extension View {
    /// Places a view in a rectangle measured from the leading edge, so right-to-left languages mirror by themselves.
    func placed(_ r: CGRect, in size: CGSize) -> some View {
        frame(width: max(0, r.width), height: max(0, r.height))
            .padding(.leading, r.minX).padding(.top, r.minY)
            .frame(width: size.width, height: size.height, alignment: .topLeading)
    }
}

/// The whole window: gradient, sidebar, page and bar. The same views serve every shape, so folding, rotating or resizing
/// moves them and never rebuilds a page.
private struct Stage: View {
    var window: StageLayout.Window
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        let window = {
            var w = window
            w.sidebar = browser.sidebarShown
            if browser.config.mobile.bar == .bottom { w.barEdge = .bottom }
            return w
        }()
        let l = StageLayout(window), size = window.size
        ZStack(alignment: .topLeading) {
            Backdrop()
            PageStage(layout: l, width: size.width)
                .placed(l.page, in: size)
                .scaleEffect(browser.drawerOpen && !still ? 0.97 : 1, anchor: .top)
            if let s = l.sidebar {
                Sidebar().placed(s, in: size).transition(.move(edge: .leading).combined(with: .opacity))
            }
            if let b = l.bar {
                Bar(edge: l.barEdge)
                    .placed(b, in: size)
                    .offset(y: hidden(l) ? size.height - b.minY + 12 : 0)
                    .animation(Motion.move, value: hidden(l))
                    .transition(.opacity)
            }
            if l.sidebar == nil { Drawer(bottom: window.safe.bottom, height: size.height - window.safe.top, width: size.width) }
            ToastView(bottom: toastClearance(l, size))
        }
        .frame(width: size.width, height: size.height)
        .ignoresSafeArea()
        .animation(Motion.move, value: l)
        .onChange(of: window.regular, initial: true) { _, regular in
            browser.canSplit = regular
            if regular { browser.drawerOpen = false }
        }
    }

    private func hidden(_ l: StageLayout) -> Bool { l.barEdge == .bottom && browser.activePage?.barHidden == true && !browser.drawerOpen }

    private func toastClearance(_ l: StageLayout, _ size: CGSize) -> CGFloat {
        guard let b = l.bar, l.barEdge == .bottom else { return 24 }
        return hidden(l) ? 40 : size.height - b.minY + 12
    }
}

struct ToastView: View {
    var bottom: CGFloat
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look

    var body: some View {
        VStack {
            Spacer()
            if let t = browser.toast {
                HStack(spacing: 14) {
                    Text(t.text).font(.subheadline.weight(.medium)).foregroundStyle(look.text).lineLimit(2)
                    if let label = t.label {
                        Button(label) { t.run(); browser.dismissToast() }.font(.subheadline.weight(.semibold)).foregroundStyle(look.accentText)
                            .buttonStyle(.press).target(44, 36)
                    }
                }
                .padding(.horizontal, 18).padding(.vertical, t.label == nil ? 12 : 4)
                .glass(Capsule(), look: look)
                .padding(.horizontal, 20).padding(.bottom, bottom)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .id(t.id)
            }
        }
        .frame(maxWidth: .infinity)
        .animation(Motion.move, value: browser.toast)
    }
}
#endif
