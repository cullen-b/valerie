#if canImport(UIKit)
import Observation
import SwiftUI
import ValerieCore
import WebKit

/// What each tab looked like when you left it, shown at once while its page comes back.
@Observable final class PictureStore {
    private var images: [TabID: UIImage] = [:]
    @ObservationIgnored private var order: [TabID] = []
    @ObservationIgnored private var missing: Set<TabID> = []
    @ObservationIgnored private let folder: URL

    /// Goes up when there's a new picture.
    private(set) var changes = 0

    init(folder: URL) { self.folder = folder }

    private func file(_ id: TabID) -> URL { folder.appending(path: "\(id).jpg") }

    /// At launch the first picture has to be there before the first frame.
    func loadNow(_ id: TabID) {
        if let i = UIImage(contentsOfFile: file(id).path)?.preparingForDisplay() { put(i, id) }
    }

    func image(_ id: TabID) -> UIImage? {
        if let i = images[id] { return i }
        guard missing.insert(id).inserted else { return nil }
        let path = file(id).path
        Task {
            if let i = await Task.detached(priority: .userInitiated, operation: { UIImage(contentsOfFile: path)?.preparingForDisplay() }).value { put(i, id) }
        }
        return nil
    }

    /// The picture for a card in the grid. It isn't kept here: a long list would push out the ones that switching needs.
    func small(_ id: TabID, width: CGFloat) async -> UIImage? {
        let kept = images[id], path = file(id).path
        return await Task.detached(priority: .userInitiated) {
            guard let i = kept ?? UIImage(contentsOfFile: path), i.size.width > 0 else { return nil }
            return await i.byPreparingThumbnail(ofSize: CGSize(width: width, height: width * i.size.height / i.size.width))
        }.value
    }

    private func put(_ image: UIImage, _ id: TabID) {
        images[id] = image
        order.removeAll { $0 == id }
        order.append(id)
        while order.count > 8 {
            let old = order.removeFirst()
            images[old] = nil
            missing.remove(old)
        }
    }

    func keep(_ image: UIImage, for id: TabID, save: Bool) {
        put(image, id)
        changes += 1
        guard save else { return }
        let file = file(id)
        Task.detached(priority: .utility) { try? image.jpegData(compressionQuality: 0.7)?.save(to: file) }
    }

    func drop(_ id: TabID) {
        images[id] = nil
        order.removeAll { $0 == id }
        missing.remove(id)
        try? FileManager.default.removeItem(at: file(id))
    }

    func clear() { order.forEach(drop) }
}

/// Site icons, taken from the sites themselves and kept on disk. No icon service ever hears which sites you use.
@Observable final class IconStore {
    private var images: [String: UIImage] = [:]
    @ObservationIgnored private var asked: Set<String> = []
    @ObservationIgnored private let folder: URL
    @ObservationIgnored private let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 12
        c.httpShouldSetCookies = false
        c.httpMaximumConnectionsPerHost = 2
        return URLSession(configuration: c)
    }()

    init(folder: URL) {
        self.folder = folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func file(_ site: String) -> URL { folder.appending(path: site.replacingOccurrences(of: "/", with: "_") + ".png") }

    /// The icon if it's known; asks the site for it once when it isn't. With `fetches` off (private tabs, pages you only
    /// visited) it's only ever read from this phone.
    func icon(_ url: String, fetches: Bool = true) -> UIImage? {
        let site = Routing.place(url)
        if let i = images[site] { return i }
        guard !site.isEmpty, asked.insert(fetches ? site : "kept:" + site).inserted else { return nil }
        let file = file(site), session = session
        Task {
            if let i = await Task.detached(priority: .userInitiated, operation: { UIImage(contentsOfFile: file.path)?.preparingForDisplay() }).value {
                images[site] = i
            } else if fetches, let front = Routing.frontPage(url) {
                forgetShared(Routing.site(url), by: site)
                var small: UIImage?
                for name in ["apple-touch-icon.png", "favicon.ico"] {
                    guard let i = await Self.fetch(front.appending(path: name), session) else { continue }
                    if i.size.width >= 48 { return set(i, site, save: true) }
                    small = i
                }
                // Never the address itself: it can be another device's tab, or a link that works only once.
                if let i = await Self.fromHTML(front, session) ?? small { set(i, site, save: true) }
            }
        }
        return nil
    }

    /// Icons used to be kept without the port, so the one for this name may be another app's. It's asked for again.
    private func forgetShared(_ name: String, by site: String) {
        guard site != name else { return }
        (images[name], asked) = (nil, asked.subtracting([name, "kept:" + name]))
        try? FileManager.default.removeItem(at: file(name))
    }

    private func set(_ image: UIImage, _ site: String, save: Bool) {
        images[site] = image
        let file = file(site)
        if save { Task.detached(priority: .utility) { try? image.pngData()?.save(to: file) } }
    }

    nonisolated private static func fetch(_ url: URL, _ session: URLSession) async -> UIImage? {
        guard let (data, r) = try? await session.data(from: url), (r as? HTTPURLResponse)?.statusCode == 200, data.count < 2_000_000,
              let i = UIImage(data: data), i.size.width >= 16 else { return nil }
        return await i.byPreparingThumbnail(ofSize: CGSize(width: 120, height: 120 * i.size.height / i.size.width)) ?? i
    }

    /// Reads the icon links out of a page's head, for sites that keep no icon in the usual places.
    nonisolated private static func fromHTML(_ url: URL, _ session: URLSession) async -> UIImage? {
        guard let (data, r) = try? await session.data(from: url) else { return nil }
        let html = String(decoding: data.prefix(300_000), as: UTF8.self)
        let links = html.matches(of: /<link\b[^>]*>/.ignoresCase()).map { String($0.output) }.filter { $0.range(of: "icon", options: .caseInsensitive) != nil && !$0.contains("mask-icon") }
        let best = links.sorted { a, _ in a.contains("apple-touch") }
        for l in best.prefix(3) {
            guard let m = l.firstMatch(of: /href\s*=\s*["']?([^"'\s>]+)/.ignoresCase()) else { continue }
            let href = String(m.output.1).replacingOccurrences(of: "&amp;", with: "&")
            if let u = URL(string: href, relativeTo: r.url ?? url), let i = await fetch(u.absoluteURL, session) { return i }
        }
        return nil
    }

    /// A loaded page knows its own icons best.
    func learn(from web: WKWebView, url: String, save: Bool) async {
        let site = Routing.place(url)
        guard images[site] == nil, !site.isEmpty else { return }
        let script = """
        return [...document.querySelectorAll('link[rel~="icon"],link[rel="apple-touch-icon"],link[rel="apple-touch-icon-precomposed"]')]
          .map(l => ({ href: l.href, touch: l.rel.includes("apple"), size: parseInt((l.sizes && l.sizes.value) || "0") || 0 }))
          .sort((a, b) => b.touch - a.touch || Math.min(b.size, 192) - Math.min(a.size, 192)).map(l => l.href).slice(0, 3)
        """
        let links = await web.ask(script)
        for l in links {
            guard let u = URL(string: l), let i = await Self.fetch(u, session) else { continue }
            return set(i, site, save: save)
        }
        if save { _ = icon(url) }
    }

    func clear() {
        images = [:]
        asked = []
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
}

/// A site's icon, or its first letter on a quiet tile until there is one.
struct SiteIcon: View {
    var url: String
    var title: String = ""
    var size: CGFloat
    var fetches = true
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.22, style: .continuous)
        Group {
            if let i = browser.icons.icon(url, fetches: fetches) {
                Image(uiImage: i).resizable().interpolation(.high).scaledToFit()
                    .clipShape(shape)
                    .overlay(shape.strokeBorder(look.light ? .black.opacity(0.08) : .white.opacity(0.08), lineWidth: 0.5))
            } else {
                let site = Routing.site(url)
                Text(verbatim: String((site.isEmpty ? title : site).prefix(1)).uppercased())
                    .font(.system(size: size * 0.56, weight: .bold, design: .rounded)).foregroundStyle(look.dim)
                    .frame(width: size, height: size).background(shape.fill(look.active))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
#endif
