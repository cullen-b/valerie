#if canImport(UIKit)
import SwiftUI
import ValerieCore
import WebKit

/// An article as clean text, from the page on screen or from the reading list.
struct ReaderSheet: View {
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @Environment(\.dismiss) private var dismiss
    @State private var styling = false

    var body: some View {
        let style = browser.device.reader ?? browser.config.web.reader
        NavigationStack {
            Group {
                if let a = browser.reading {
                    ReaderPage(html: a.html(style, dark: look.scheme == .dark)) { url in
                        dismiss()
                        browser.open(url.absoluteString)
                    }
                    .ignoresSafeArea(edges: .bottom)
                    .navigationTitle(Text("\(a.minutes) min")).navigationBarTitleDisplayMode(.inline)
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                ToolbarItemGroup(placement: .primaryAction) {
                    Button("Text Style", systemImage: "textformat.size") { styling = true }
                        .popover(isPresented: $styling) { StylePicker(style: Binding(get: { browser.device.reader ?? browser.config.web.reader }, set: { browser.device.reader = $0 })).presentationCompactAdaptation(.popover) }
                    if browser.config.mobile.readingList, let a = browser.reading, !browser.readingList.contains(a.url), browser.space.kind != .private {
                        Button("Read Later", systemImage: "eyeglasses") { browser.keepToRead(a.url, title: a.title, article: a) }
                    }
                }
            }
        }
        .presentationDetents([.large])
    }

    private struct StylePicker: View {
        @Binding var style: ReaderStyle
        @Environment(\.look) private var look

        var body: some View {
            VStack(spacing: 14) {
                HStack {
                    Button("Smaller text", systemImage: "textformat.size.smaller") { style.size = max(12, style.size - 1) }.labelStyle(.iconOnly).target()
                    Text(verbatim: "\(Int(style.size))").monospacedDigit().frame(maxWidth: .infinity).accessibilityLabel("Text size \(Int(style.size))")
                    Button("Bigger text", systemImage: "textformat.size.larger") { style.size = min(40, style.size + 1) }.labelStyle(.iconOnly).target()
                }
                Picker("Font", selection: $style.font) {
                    Text("Serif").tag(ReaderStyle.Font.serif)
                    Text("Sans").tag(ReaderStyle.Font.sans)
                    Text("Mono").tag(ReaderStyle.Font.mono)
                }
                .pickerStyle(.segmented)
                Picker("Background", selection: $style.theme) {
                    Text("Automatic").tag(ReaderStyle.Theme.auto)
                    Text("Light").tag(ReaderStyle.Theme.light)
                    Text("Sepia").tag(ReaderStyle.Theme.sepia)
                    Text("Gray").tag(ReaderStyle.Theme.gray)
                    Text("Dark").tag(ReaderStyle.Theme.dark)
                    Text("Black").tag(ReaderStyle.Theme.black)
                }
                .pickerStyle(.menu)
            }
            .padding(16).frame(width: 280).tint(look.accentText)
        }
    }
}

/// Shows the article's own small page, which has no scripts. A new style keeps your place.
private struct ReaderPage: UIViewRepresentable {
    var html: String
    var open: (URL) -> Void

    final class Coordinator: NSObject, WKNavigationDelegate {
        var html = "", place = 0.0
        var open: (URL) -> Void = { _ in }

        func webView(_ web: WKWebView, didFinish navigation: WKNavigation!) {
            let s = web.scrollView, most = s.contentSize.height - s.bounds.height
            if place > 0, most > 0 { s.contentOffset.y = place * most }
        }

        func webView(_ web: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard action.navigationType == .linkActivated, let url = action.request.url else { return .allow }
            open(url)
            return .cancel
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let c = WKWebViewConfiguration()
        c.websiteDataStore = .nonPersistent()
        c.defaultWebpagePreferences.allowsContentJavaScript = false
        let web = WKWebView(frame: .zero, configuration: c)
        web.navigationDelegate = context.coordinator
        web.isOpaque = false
        web.isFindInteractionEnabled = true
        web.accessibilityIdentifier = "reader"
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {
        let c = context.coordinator, s = web.scrollView
        c.open = open
        guard c.html != html else { return }
        c.html = html
        c.place = s.contentSize.height > s.bounds.height ? s.contentOffset.y / (s.contentSize.height - s.bounds.height) : 0
        web.loadHTMLString(html, baseURL: nil)
    }
}

/// Pages you kept to read later.
struct ReadingListView: View {
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look

    var body: some View {
        let list = browser.readingList.items
        Form {
            Section {
                if list.isEmpty { Text("Choose Read Later in Page Tools to keep a page’s text here, also without internet.").foregroundStyle(look.dim) }
                ForEach(list) { i in
                    Button { browser.open(i) } label: {
                        HStack(spacing: 12) {
                            SiteIcon(url: i.url, title: i.title, size: 24)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(verbatim: i.title).lineLimit(2).foregroundStyle(i.read ? look.dim : look.text).fontWeight(i.read ? .regular : .medium)
                                Text(verbatim: Routing.site(i.url)).font(.footnote).foregroundStyle(look.dim)
                            }
                            Spacer(minLength: 0)
                            if i.hasText { Image(systemName: "arrow.down.circle.fill").font(.footnote).foregroundStyle(look.dim).accessibilityLabel("Opens without internet") }
                        }
                        .contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("reading-item")
                    .swipeActions(edge: .leading) { Button(i.read ? "Unread" : "Read") { browser.readingList.mark(i.id, read: !i.read) }.tint(look.tint) }
                    .swipeActions { Button("Remove", role: .destructive) { browser.dropFromReadingList(i.id) } }
                    .contextMenu {
                        Button("Open Page", systemImage: "safari") { browser.sheet = nil; browser.open(i.url, title: i.title) }
                        Button("Copy Link", systemImage: "doc.on.doc") { browser.copy(i.url) }
                        Button("Remove", systemImage: "trash", role: .destructive) { browser.dropFromReadingList(i.id) }
                    }
                }
            }
            .listRowBackground(look.tile)
        }
        .scrollContentBackground(.hidden).background(Backdrop().ignoresSafeArea())
        .navigationTitle("Reading List").navigationBarTitleDisplayMode(.inline)
    }
}

/// A list on its own, from a menu or a command.
struct ListSheet<Content: View>: View {
    @ViewBuilder var content: Content
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack { content.toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } } }
            .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
            .presentationBackground { Backdrop().ignoresSafeArea() }
    }
}
#endif
#if canImport(UIKit)
import SwiftUI
import ValerieCore
import WebKit

/// An article as clean text, from the page on screen or from the reading list.
struct ReaderSheet: View {
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @Environment(\.dismiss) private var dismiss
    @State private var styling = false

    var body: some View {
        let style = browser.device.reader ?? browser.config.web.reader
        NavigationStack {
            Group {
                if let a = browser.reading {
                    ReaderPage(html: a.html(style, dark: look.scheme == .dark)) { url in
                        dismiss()
                        browser.open(url.absoluteString)
                    }
                    .ignoresSafeArea(edges: .bottom)
                    .navigationTitle(Text("\(a.minutes) min")).navigationBarTitleDisplayMode(.inline)
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                ToolbarItemGroup(placement: .primaryAction) {
                    Button("Text Style", systemImage: "textformat.size") { styling = true }
                        .popover(isPresented: $styling) { StylePicker(style: Binding(get: { browser.device.reader ?? browser.config.web.reader }, set: { browser.device.reader = $0 })).presentationCompactAdaptation(.popover) }
                    if browser.config.mobile.readingList, let a = browser.reading, !browser.readingList.contains(a.url), browser.space.kind != .private {
                        Button("Read Later", systemImage: "eyeglasses") { browser.keepToRead(a.url, title: a.title, article: a) }
                    }
                }
            }
        }
        .presentationDetents([.large])
    }

    private struct StylePicker: View {
        @Binding var style: ReaderStyle
        @Environment(\.look) private var look

        var body: some View {
            VStack(spacing: 14) {
                HStack {
                    Button("Smaller text", systemImage: "textformat.size.smaller") { style.size = max(12, style.size - 1) }.labelStyle(.iconOnly).target()
                    Text(verbatim: "\(Int(style.size))").monospacedDigit().frame(maxWidth: .infinity).accessibilityLabel("Text size \(Int(style.size))")
                    Button("Bigger text", systemImage: "textformat.size.larger") { style.size = min(40, style.size + 1) }.labelStyle(.iconOnly).target()
                }
                Picker("Font", selection: $style.font) {
                    Text("Serif").tag(ReaderStyle.Font.serif)
                    Text("Sans").tag(ReaderStyle.Font.sans)
                    Text("Mono").tag(ReaderStyle.Font.mono)
                }
                .pickerStyle(.segmented)
                Picker("Background", selection: $style.theme) {
                    Text("Automatic").tag(ReaderStyle.Theme.auto)
                    Text("Light").tag(ReaderStyle.Theme.light)
                    Text("Sepia").tag(ReaderStyle.Theme.sepia)
                    Text("Gray").tag(ReaderStyle.Theme.gray)
                    Text("Dark").tag(ReaderStyle.Theme.dark)
                    Text("Black").tag(ReaderStyle.Theme.black)
                }
                .pickerStyle(.menu)
            }
            .padding(16).frame(width: 280).tint(look.accentText)
        }
    }
}

/// Shows the article's own small page, which has no scripts. A new style keeps your place.
private struct ReaderPage: UIViewRepresentable {
    var html: String
    var open: (URL) -> Void

    final class Coordinator: NSObject, WKNavigationDelegate {
        var html = "", place = 0.0
        var open: (URL) -> Void = { _ in }

        func webView(_ web: WKWebView, didFinish navigation: WKNavigation!) {
            let s = web.scrollView, most = s.contentSize.height - s.bounds.height
            if place > 0, most > 0 { s.contentOffset.y = place * most }
        }

        func webView(_ web: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard action.navigationType == .linkActivated, let url = action.request.url else { return .allow }
            open(url)
            return .cancel
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let c = WKWebViewConfiguration()
        c.websiteDataStore = .nonPersistent()
        c.defaultWebpagePreferences.allowsContentJavaScript = false
        let web = WKWebView(frame: .zero, configuration: c)
        web.navigationDelegate = context.coordinator
        web.isOpaque = false
        web.isFindInteractionEnabled = true
        web.accessibilityIdentifier = "reader"
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {
        let c = context.coordinator, s = web.scrollView
        c.open = open
        guard c.html != html else { return }
        c.html = html
        c.place = s.contentSize.height > s.bounds.height ? s.contentOffset.y / (s.contentSize.height - s.bounds.height) : 0
        web.loadHTMLString(html, baseURL: nil)
    }
}

/// Pages you kept to read later.
struct ReadingListView: View {
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look

    var body: some View {
        let list = browser.readingList.items
        Form {
            Section {
                if list.isEmpty { Text("Choose Read Later in Page Tools to keep a page’s text here, also without internet.").foregroundStyle(look.dim) }
                ForEach(list) { i in
                    Button { browser.open(i) } label: {
                        HStack(spacing: 12) {
                            SiteIcon(url: i.url, title: i.title, size: 24)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(verbatim: i.title).lineLimit(2).foregroundStyle(i.read ? look.dim : look.text).fontWeight(i.read ? .regular : .medium)
                                Text(verbatim: Routing.site(i.url)).font(.footnote).foregroundStyle(look.dim)
                            }
                            Spacer(minLength: 0)
                            if i.hasText { Image(systemName: "arrow.down.circle.fill").font(.footnote).foregroundStyle(look.dim).accessibilityLabel("Opens without internet") }
                        }
                        .contentShape(Rectangle())
                    }
                    .swipeActions(edge: .leading) { Button(i.read ? "Unread" : "Read") { browser.readingList.mark(i.id, read: !i.read) }.tint(look.tint) }
                    .swipeActions { Button("Remove", role: .destructive) { browser.dropFromReadingList(i.id) } }
                    .contextMenu {
                        Button("Open Page", systemImage: "safari") { browser.sheet = nil; browser.open(i.url, title: i.title) }
                        Button("Copy Link", systemImage: "doc.on.doc") { browser.copy(i.url) }
                        Button("Remove", systemImage: "trash", role: .destructive) { browser.dropFromReadingList(i.id) }
                    }
                }
            }
            .listRowBackground(look.tile)
        }
        .scrollContentBackground(.hidden).background(Backdrop().ignoresSafeArea())
        .navigationTitle("Reading List").navigationBarTitleDisplayMode(.inline)
    }
}

/// A list on its own, from a menu or a command.
struct ListSheet<Content: View>: View {
    @ViewBuilder var content: Content
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack { content.toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } } }
            .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
            .presentationBackground { Backdrop().ignoresSafeArea() }
    }
}
#endif
