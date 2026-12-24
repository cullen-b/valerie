import SwiftUI
import UIKit
import UniformTypeIdentifiers
import ValerieLinks

/// Valerie in the share sheet of other apps: Open in Valerie, or Read Later.
@objc(ShareViewController)
final class ShareViewController: UIViewController {
    private let shared = SharedPage()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        let host = UIHostingController(rootView: ShareCard(shared: shared, open: { [weak self] in self?.open() }, later: { [weak self] in self?.later() }, close: { [weak self] in self?.close() }))
        host.view.backgroundColor = .clear
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
        Task { await shared.read(extensionContext?.inputItems as? [NSExtensionItem] ?? []) }
    }

    private func close() { extensionContext?.completeRequest(returningItems: nil) }

    private func later() {
        guard shared.leave(later: true) else { return }
        shared.step = .saved
        UIAccessibility.post(notification: .announcement, argument: String(localized: "Saved to your reading list"))
        Task {
            try? await Task.sleep(for: .seconds(0.9))
            close()
        }
    }

    /// iOS has no sure way to open an app from here, so the page waits in Valerie's keychain group first. Then this asks the app that shares, as
    /// Firefox does; if nothing comes of it, the page opens the next time you open Valerie.
    private func open() {
        guard shared.leave(later: false), let link = OutsideRequest.show.link else { return }
        var next: UIResponder? = self
        while let r = next, !(r is UIApplication) { next = r.next }
        (next as? UIApplication)?.open(link, options: [:]) { [weak self] ok in if ok { self?.close() } }
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            shared.step = .waits
        }
    }
}

@Observable final class SharedPage {
    enum Step { case reading, ready, nothing, saved, waits, failed }
    var step = Step.reading
    private(set) var url: URL?
    private(set) var title = ""

    func leave(later: Bool) -> Bool {
        guard step == .ready, let url else { return false }
        let done = SharedLinks.leave(SharedLink(url: url.absoluteString, title: title, later: later))
        if !done { step = .failed }
        return done
    }

    func read(_ items: [NSExtensionItem]) async {
        for item in items {
            let all = item.attachments ?? []
            for p in all where url == nil && p.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                url = await Self.words(of: p, NSURL.self).flatMap(OutsideRequest.webAddress)
            }
            // Some apps share a link as text.
            for p in all where url == nil && p.canLoadObject(ofClass: NSString.self) {
                url = await Self.words(of: p, NSString.self).flatMap(OutsideRequest.firstAddress(in:))
            }
            guard url != nil else { continue }
            let says = (item.attributedTitle ?? item.attributedContentText)?.string.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            title = says.contains("://") ? "" : String(says.prefix(200))
            break
        }
        step = url == nil ? .nothing : .ready
    }

    private static func words(of p: NSItemProvider, _ type: NSItemProviderReading.Type) async -> String? {
        await withCheckedContinuation { done in
            _ = p.loadObject(ofClass: type) { o, _ in done.resume(returning: (o as? NSURL)?.absoluteString ?? (o as? NSString).map { $0 as String }) }
        }
    }
}

private struct ShareCard: View {
    var shared: SharedPage
    var open, later, close: () -> Void

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.opacity(0.35).ignoresSafeArea().onTapGesture(perform: close).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(heading).font(.headline).lineLimit(2)
                        if let detail { Text(detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(3) }
                    }
                    Spacer(minLength: 12)
                    Button(action: close) { Text(ready ? "Cancel" : "Done").frame(minWidth: 44, minHeight: 44) }
                }
                if ready {
                    VStack(spacing: 10) {
                        button("Open in Valerie", "arrow.up.forward.app", open).buttonStyle(.borderedProminent)
                        button("Read Later", "eyeglasses", later).buttonStyle(.bordered)
                    }
                }
            }
            .padding(20).frame(maxWidth: 520)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 30, style: .continuous))
            .padding(10)
            .accessibilityElement(children: .contain).accessibilityAddTraits(.isModal)
        }
        .tint(Color(.brand))
    }

    private var ready: Bool { shared.step == .ready || shared.step == .reading }

    private func button(_ name: LocalizedStringKey, _ symbol: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) { Label(name, systemImage: symbol).font(.body.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 38) }
            .buttonBorderShape(.capsule).disabled(shared.step != .ready)
    }

    private var site: String { shared.url?.host().map { $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0 } ?? "" }

    private var heading: LocalizedStringKey {
        switch shared.step {
        case .reading, .ready: shared.title.isEmpty ? "\(site)" : "\(shared.title)"
        case .nothing: "There’s no link in this"
        case .saved: "Saved to your reading list"
        case .waits: "Open Valerie to see it"
        case .failed: "Valerie couldn’t take the page"
        }
    }

    private var detail: LocalizedStringKey? {
        switch shared.step {
        case .reading, .ready: shared.title.isEmpty ? nil : "\(site)"
        case .nothing: "Valerie takes web addresses, which start with http or https."
        case .saved: nil
        case .waits: "The page opens the next time you go to Valerie."
        case .failed: "Copy the link, and paste it into Valerie’s search field."
        }
    }
}

private extension UIColor {
    /// The accent of Valerie's icon, dark enough for white words on it.
    static let brand = UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 0.50, green: 0.42, blue: 0.93, alpha: 1) : UIColor(red: 0.40, green: 0.31, blue: 0.83, alpha: 1) }
}
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import ValerieLinks

/// Valerie in the share sheet of other apps: Open in Valerie, or Read Later.
@objc(ShareViewController)
final class ShareViewController: UIViewController {
    private let shared = SharedPage()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        let host = UIHostingController(rootView: ShareCard(shared: shared, open: { [weak self] in self?.open() }, later: { [weak self] in self?.later() }, close: { [weak self] in self?.close() }))
        host.view.backgroundColor = .clear
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
        Task { await shared.read(extensionContext?.inputItems as? [NSExtensionItem] ?? []) }
    }

    private func close() { extensionContext?.completeRequest(returningItems: nil) }

    private func later() {
        guard shared.leave(later: true) else { return }
        shared.step = .saved
        UIAccessibility.post(notification: .announcement, argument: String(localized: "Saved to your reading list"))
        Task {
            try? await Task.sleep(for: .seconds(0.9))
            close()
        }
    }

    /// iOS has no sure way to open an app from here, so the page waits in Valerie's keychain group first. Then this asks the app that shares, as
    /// Firefox does; if nothing comes of it, the page opens the next time you open Valerie.
    private func open() {
        guard shared.leave(later: false), let link = OutsideRequest.show.link else { return }
        var next: UIResponder? = self
        while let r = next, !(r is UIApplication) { next = r.next }
        (next as? UIApplication)?.open(link, options: [:]) { [weak self] ok in if ok { self?.close() } }
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            shared.step = .waits
        }
    }
}

@Observable final class SharedPage {
    enum Step { case reading, ready, nothing, saved, waits, failed }
    var step = Step.reading
    private(set) var url: URL?
    private(set) var title = ""

    func leave(later: Bool) -> Bool {
        guard step == .ready, let url else { return false }
        let done = SharedLinks.leave(SharedLink(url: url.absoluteString, title: title, later: later))
        if !done { step = .failed }
        return done
    }

    func read(_ items: [NSExtensionItem]) async {
        for item in items {
            let all = item.attachments ?? []
            for p in all where url == nil && p.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                url = await Self.words(of: p, NSURL.self).flatMap(OutsideRequest.webAddress)
            }
            // Some apps share a link as text.
            for p in all where url == nil && p.canLoadObject(ofClass: NSString.self) {
                url = await Self.words(of: p, NSString.self).flatMap(OutsideRequest.firstAddress(in:))
            }
            guard url != nil else { continue }
            let says = (item.attributedTitle ?? item.attributedContentText)?.string.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            title = says.contains("://") ? "" : String(says.prefix(200))
            break
        }
        step = url == nil ? .nothing : .ready
    }

    private static func words(of p: NSItemProvider, _ type: NSItemProviderReading.Type) async -> String? {
        await withCheckedContinuation { done in
            _ = p.loadObject(ofClass: type) { o, _ in done.resume(returning: (o as? NSURL)?.absoluteString ?? (o as? NSString).map { $0 as String }) }
        }
    }
}

private struct ShareCard: View {
    var shared: SharedPage
    var open, later, close: () -> Void

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.opacity(0.35).ignoresSafeArea().onTapGesture(perform: close).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(heading).font(.headline).lineLimit(2)
                        if let detail { Text(detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(3) }
                    }
                    Spacer(minLength: 12)
                    Button(action: close) { Text(ready ? "Cancel" : "Done").frame(minWidth: 44, minHeight: 44) }
                }
                if ready {
                    VStack(spacing: 10) {
                        button("Open in Valerie", "arrow.up.forward.app", open).buttonStyle(.borderedProminent)
                        button("Read Later", "eyeglasses", later).buttonStyle(.bordered)
                    }
                }
            }
            .padding(20).frame(maxWidth: 520)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 30, style: .continuous))
            .padding(10)
            .accessibilityElement(children: .contain).accessibilityAddTraits(.isModal)
        }
        .tint(Color(.brand))
    }

    private var ready: Bool { shared.step == .ready || shared.step == .reading }

    private func button(_ name: LocalizedStringKey, _ symbol: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) { Label(name, systemImage: symbol).font(.body.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 38) }
            .buttonBorderShape(.capsule).disabled(shared.step != .ready)
    }

    private var site: String { shared.url?.host().map { $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0 } ?? "" }

    private var heading: LocalizedStringKey {
        switch shared.step {
        case .reading, .ready: shared.title.isEmpty ? "\(site)" : "\(shared.title)"
        case .nothing: "There’s no link in this"
        case .saved: "Saved to your reading list"
        case .waits: "Open Valerie to see it"
        case .failed: "Valerie couldn’t take the page"
        }
    }

    private var detail: LocalizedStringKey? {
        switch shared.step {
        case .reading, .ready: shared.title.isEmpty ? nil : "\(site)"
        case .nothing: "Valerie takes web addresses, which start with http or https."
        case .saved: nil
        case .waits: "The page opens the next time you go to Valerie."
        case .failed: "Copy the link, and paste it into Valerie’s search field."
        }
    }
}

private extension UIColor {
    /// The accent of Valerie's icon, dark enough for white words on it.
    static let brand = UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 0.50, green: 0.42, blue: 0.93, alpha: 1) : UIColor(red: 0.40, green: 0.31, blue: 0.83, alpha: 1) }
}
