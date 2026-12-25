#if canImport(UIKit)
import Observation
import SwiftUI
import ValerieCore
import WebKit

/// "Hide Something": tap a thing on the page, see a frame around it, and hide it on this site. The page gets no taps meanwhile, but
/// still scrolls.
@Observable final class HidePicker {
    /// Something is in the frame, and there's a bigger box around it.
    private(set) var has = false
    private(set) var canGrow = false
    /// What was hidden since you began, newest last.
    private(set) var done: [String] = []
    @ObservationIgnored private weak var page: Page?
    @ObservationIgnored private let site: String
    @ObservationIgnored private let cover = UIView()
    @ObservationIgnored private let frame = UIView()
    @ObservationIgnored private var watching: NSKeyValueObservation?

    init?(on page: Page) {
        guard let site = page.site, page.problem == nil else { return nil }
        (self.page, self.site) = (page, site)
        let scroll = page.web.scrollView, tint = UIColor(page.browser?.look.accentText ?? .blue)
        frame.isUserInteractionEnabled = false
        frame.layer.borderColor = tint.cgColor
        frame.layer.borderWidth = 3
        frame.layer.cornerRadius = 8
        frame.layer.cornerCurve = .continuous
        frame.backgroundColor = tint.withAlphaComponent(0.22)
        frame.isHidden = true
        cover.isAccessibilityElement = true
        cover.accessibilityLabel = String(localized: "Tap what you want to hide")
        cover.accessibilityIdentifier = "hide-cover"
        // It lies in the page's scroll view, so that dragging on it scrolls and only taps are its own.
        cover.addGestureRecognizer(TapAction { [weak self] in self?.tapped($0) })
        cover.frame = scroll.bounds
        scroll.addSubview(cover)
        scroll.addSubview(frame)
        watching = scroll.observe(\.contentOffset) { [weak cover] s, _ in MainActor.assumeIsolated { cover?.frame = s.bounds } }
    }

    private final class TapAction: UITapGestureRecognizer {
        private let run: (CGPoint) -> Void
        init(_ r: @escaping (CGPoint) -> Void) {
            run = r
            super.init(target: nil, action: nil)
            addTarget(self, action: #selector(fired))
        }
        @objc private func fired() { run(location(in: view)) }
    }

    private func tapped(_ at: CGPoint) {
        guard let web = page?.web else { return }
        let p = web.convert(at, from: cover), s = web.scrollView, zoom = s.zoomScale
        let x = (p.x - s.adjustedContentInset.left) / zoom, y = (p.y - s.adjustedContentInset.top) / zoom
        ask("pick(\(x), \(y))")
    }

    func grow() { ask("bigger()") }

    private func ask(_ call: String) {
        guard let web = page?.web else { return }
        Task { [weak self] in
            let found = await web.ask("return __valerie.\(call)")
            guard let self, page?.picker === self else { return }
            let n = found.prefix(4).compactMap(Double.init)
            has = n.count == 4
            canGrow = found.last == "more"
            frame.isHidden = !has
            guard has else { return }
            page?.browser?.feel(.snap)
            let s = web.scrollView, zoom = s.zoomScale
            let place = CGRect(x: n[0] * zoom + s.contentOffset.x + s.adjustedContentInset.left, y: n[1] * zoom + s.contentOffset.y + s.adjustedContentInset.top, width: n[2] * zoom, height: n[3] * zoom)
            UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.18, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) { self.frame.frame = place }
        }
    }

    func hide() {
        guard has, let web = page?.web else { return }
        Task { [weak self] in
            let found = await web.ask("return __valerie.take()")
            guard let self, let selector = found.first, let browser = page?.browser else { return }
            done.append(selector)
            (has, canGrow, frame.isHidden) = (false, false, true)
            browser.setHidden(browser.hidden(on: site).filter { $0 != selector } + [selector], on: site)
            browser.feel(.done)
        }
    }

    func undo() {
        guard let last = done.popLast(), let browser = page?.browser else { return }
        browser.setHidden(browser.hidden(on: site).filter { $0 != last }, on: site)
        browser.feel(.snap)
    }

    /// Another page of the same site can go on with it.
    func moved() {
        guard let page else { return }
        (has, canGrow, frame.isHidden) = (false, false, true)
        if page.site != site { end() }
    }

    func end() {
        watching = nil
        cover.removeFromSuperview()
        frame.removeFromSuperview()
        page?.picker = nil
    }
}

extension Browser {
    func hidden(on site: String) -> [String] { choice(site).hidden ?? [] }

    func setHidden(_ list: [String], on site: String) {
        device.choose(site) { $0.hidden = list.isEmpty ? nil : list }
        let words = (try? JSONEncoder().encode(list)).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
        eachPage { p in
            p.setScripts()
            if p.site == site { Task { _ = await p.web.ask("__valerie.hide(\(words)); return []") } }
        }
    }

    /// Lets you tap what you don't want to see on this site.
    func hideOnPage() {
        guard let page = activePage, page.picker == nil else { return }
        page.filter?.end()
        page.picker = HidePicker(on: page)
        if page.picker == nil { say("Open a page first") }
    }

    /// The video on the page floats over everything, or goes back into its page.
    func miniPlayer() {
        guard let page = activePage, page.problem == nil else { return say("Open a page first") }
        Task {
            switch await page.web.ask("return await __valerie.mini()").first {
            case "ok", "back": feel(.snap)
            case "no": say("This video can’t float")
            default: say("No video to float. Start it first; one from another site has its own button.")
            }
        }
    }

    func copyMarkdown() {
        guard let page = activePage, page.problem == nil else { return say("Open a page first") }
        Task {
            let found = await page.web.ask("return __valerie.markdown()")
            guard found.count == 2 else { return say("This page can’t be copied") }
            UIPasteboard.general.string = found[0]
            feel(.snap)
            say(found[1] == "page" ? "Copied as Markdown" : "No article here, so its link was copied")
        }
    }
}

/// What to do with the thing in the frame, above the bar.
struct HidePill: View {
    var bottom: CGFloat
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look

    var body: some View {
        let page = browser.activePage
        VStack {
            Spacer()
            if let p = page?.picker {
                HStack(spacing: 0) {
                    if p.has {
                        button("Hide", "hide-this") { p.hide() }
                        if p.canGrow { button("Bigger", "hide-bigger") { p.grow() } }
                        Spacer(minLength: 8)
                    } else {
                        words(p.done.count).font(.subheadline.weight(.medium)).lineLimit(2).padding(.leading, 12).contentTransition(.numericText())
                        Spacer(minLength: 8)
                        if !p.done.isEmpty { button("Undo", "hide-undo") { p.undo() } }
                    }
                    button("Done", "hide-done") { p.end() }
                }
                .foregroundStyle(look.text).padding(.horizontal, 6).frame(minHeight: 48)
                .glass(Capsule(), look: look)
                .frame(maxWidth: 420).padding(.horizontal, 20).padding(.bottom, bottom)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .animation(Motion.fade, value: p.has).animation(Motion.fade, value: p.done.count)
            }
        }
        .frame(maxWidth: .infinity)
        .animation(Motion.move, value: page?.picker == nil)
    }

    private func words(_ n: Int) -> Text { n == 0 ? Text("Tap what you want to hide") : Text("\(n) hidden on this site") }

    private func button(_ title: LocalizedStringKey, _ id: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) { Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(look.accentText).padding(.horizontal, 12).fixedSize().target() }
            .buttonStyle(.press).accessibilityIdentifier(id)
    }
}
#endif
