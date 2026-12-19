#if canImport(UIKit)
import SwiftUI
import ValerieCore
import VisionKit

/// The Mobile space's own start page, built from the bottom up for one hand: quick actions by the bar, big sites above
/// them, then what's open on your computer.
struct Launcher: View {
    var space: Int
    var covered: CGFloat
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        let tiles = browser.state.tiles(in: space), closed = browser.state.closed.prefix(3)
        GeometryReader { g in
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    Spacer(minLength: 12)
                    if !closed.isEmpty {
                        Shelf(title: "Recently closed") {
                            VStack(spacing: 0) {
                                ForEach(closed) { c in
                                    Button { browser.reopen(c.id) } label: {
                                        HStack(spacing: 12) {
                                            SiteIcon(url: c.tab.url, title: c.tab.displayTitle, size: 22)
                                            Text(verbatim: c.tab.displayTitle).font(.subheadline).lineLimit(1)
                                            Spacer(minLength: 0)
                                            Text(verbatim: Routing.site(c.tab.url)).font(.caption).foregroundStyle(look.dim).lineLimit(1)
                                        }
                                        .frame(minHeight: 44).contentShape(Rectangle())
                                    }
                                }
                            }
                            .padding(.horizontal, 20)
                        }
                    }
                    ForEach(devices(), id: \.name) { d in
                        Shelf(title: "From \(d.name)") {
                            ScrollView(.horizontal) {
                                HStack(spacing: 10) { ForEach(Array(d.tabs.enumerated()), id: \.offset) { RemoteCard(tab: $1) } }.padding(.horizontal, 20)
                            }
                            .scrollIndicators(.hidden)
                        }
                    }
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: type.isAccessibilitySize ? 2 : g.size.width > 560 ? 6 : 3), spacing: 10) {
                        ForEach(tiles, id: \.self) { BigTile(id: $0) }
                    }
                    .padding(.horizontal, 20)
                    QuickActions().padding(.horizontal, 20)
                }
                .frame(minHeight: g.size.height - covered - 12, alignment: .bottom)
                .padding(.bottom, covered + 12)
            }
            .scrollIndicators(.hidden).defaultScrollAnchor(.bottom).scrollBounceBehavior(.basedOnSize)
        }
        .buttonStyle(.press).foregroundStyle(look.text)
    }

    private func devices() -> [(name: String, tabs: [SyncedTab])] {
        var out: [(name: String, tabs: [SyncedTab])] = []
        for (device, tab) in browser.fromOtherDevices.prefix(24) {
            if let i = out.firstIndex(where: { $0.name == device }) { out[i].tabs.append(tab) } else { out.append((device, [tab])) }
        }
        return Array(out.prefix(2))
    }
}

private struct Shelf<Content: View>: View {
    var title: String
    @ViewBuilder var content: Content
    @Environment(\.look) private var look
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: title).font(.footnote.weight(.semibold)).foregroundStyle(look.dim).padding(.horizontal, 20).accessibilityAddTraits(.isHeader)
            content
        }
    }
}

private struct RemoteCard: View {
    var tab: SyncedTab
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look

    var body: some View {
        Button { browser.open(tab.url, title: tab.title) } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 7) {
                    SiteIcon(url: tab.url, title: tab.title, size: 18)
                    Text(verbatim: Routing.site(tab.url)).font(.caption).foregroundStyle(look.dim).lineLimit(1)
                }
                Text(verbatim: tab.title.isEmpty ? Routing.site(tab.url) : tab.title).font(.subheadline.weight(.medium)).lineLimit(2, reservesSpace: true).multilineTextAlignment(.leading)
            }
            .padding(13).frame(width: 176, alignment: .leading)
            .background(look.tile, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .accessibilityElement(children: .combine)
    }
}

private struct BigTile: View {
    var id: TabID
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look

    var body: some View {
        let tab = browser.state.tabs[id], url = tab?.pinnedURL ?? tab?.url ?? ""
        Button { browser.go(to: id) } label: {
            VStack(spacing: 9) {
                SiteIcon(url: url, title: tab?.displayTitle ?? "", size: 40)
                Text(verbatim: name(tab, url)).font(.caption.weight(.medium)).lineLimit(1)
            }
            .frame(maxWidth: .infinity, minHeight: 92)
            .background(look.tile, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .contextMenu { TabMenu(id: id) }
        .accessibilityElement(children: .combine)
    }

    /// "mail.google.com" reads better as "Mail", and "youtube.com" as "Youtube".
    private func name(_ tab: ValerieCore.Tab?, _ url: String) -> String {
        if let c = tab?.customTitle { return c }
        let parts = Routing.site(url).split(separator: ".").filter { !["en", "m", "mobile"].contains($0) }
        return parts.first.map { $0.prefix(1).uppercased() + $0.dropFirst() } ?? tab?.displayTitle ?? ""
    }
}

private struct QuickActions: View {
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look

    var body: some View {
        HStack(spacing: 10) {
            if DataScannerViewController.isSupported {
                action("Scan", "qrcode.viewfinder", "Scan a QR code") { browser.sheet = .scanner }
            }
            // The system's own paste button, so there's no "allow paste" question.
            PasteButton(payloadType: String.self) { texts in
                if let t = texts.first?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty { Task { browser.go(String(t.prefix(2000)), newTab: true) } }
            }
            .buttonBorderShape(.capsule).controlSize(.large).tint(look.tint).labelStyle(.titleAndIcon).frame(maxWidth: .infinity)
            action("Speak", "mic", "Search by voice") { browser.sheet = .voice }
        }
    }

    private func action(_ title: LocalizedStringKey, _ symbol: String, _ label: LocalizedStringKey, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Label(title, systemImage: symbol).font(.body.weight(.medium)).lineLimit(1).frame(maxWidth: .infinity, minHeight: 50)
                .background(look.tile, in: Capsule())
        }
        .accessibilityLabel(label)
    }
}
#endif
