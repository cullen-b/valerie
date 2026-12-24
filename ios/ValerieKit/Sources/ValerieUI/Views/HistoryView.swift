#if canImport(UIKit)
import SwiftUI
import ValerieCore

/// The pages you visited on this phone, by day.
struct HistoryView: View {
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @State private var words = ""
    @State private var clearing = false

    var body: some View {
        let days = browser.history.days(matching: words)
        List {
            if days.isEmpty { Text(words.isEmpty ? "Pages you visit show up here. Private tabs never do." : "Nothing found").foregroundStyle(look.dim).listRowBackground(look.tile) }
            ForEach(days, id: \.day) { d in
                Section {
                    ForEach(d.entries, id: \.url) { e in
                        Button { browser.sheet = nil; browser.open(e.url, title: e.title) } label: {
                            HStack(spacing: 12) {
                                SiteIcon(url: e.url, title: e.title, size: 24, fetches: false)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(verbatim: e.title.isEmpty ? Routing.site(e.url) : e.title).lineLimit(1).foregroundStyle(look.text)
                                    Text(verbatim: Routing.site(e.url)).font(.footnote).lineLimit(1).foregroundStyle(look.dim)
                                }
                                Spacer(minLength: 8)
                                Text(Date(timeIntervalSince1970: Double(e.last)), style: .time).font(.footnote).monospacedDigit().foregroundStyle(look.dim)
                            }
                            .contentShape(Rectangle())
                        }
                        .accessibilityIdentifier("visit")
                        .swipeActions { Button("Delete", role: .destructive) { browser.forgetVisit(e.url) } }
                        .contextMenu {
                            Button("Open in Background", systemImage: "square.stack") { browser.open(e.url, title: e.title, activate: false) }
                            Button("Copy Link", systemImage: "doc.on.doc") { browser.copy(e.url) }
                            Button("Delete", systemImage: "trash", role: .destructive) { browser.forgetVisit(e.url) }
                        }
                    }
                } header: { Text(d.day, format: .dateTime.weekday(.wide).day().month()).textCase(nil) }
                .listRowBackground(look.tile)
            }
        }
        .scrollContentBackground(.hidden).background(Backdrop().ignoresSafeArea())
        .searchable(text: $words, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search History")
        .navigationTitle("History").navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Clear…") { clearing = true }.disabled(browser.history.entries.isEmpty) } }
        .modifier(ClearData(asking: $clearing))
    }
}

/// Asks how far back to clear.
struct ClearData: ViewModifier {
    @Binding var asking: Bool
    @Environment(Browser.self) private var browser

    func body(content: Content) -> some View {
        content.confirmationDialog("Clear history and website data?", isPresented: $asking, titleVisibility: .visible) {
            Button("Last Hour", role: .destructive) { clear(.now.addingTimeInterval(-3600)) }
            Button("Today", role: .destructive) { clear(Calendar.current.startOfDay(for: .now)) }
            Button("Everything", role: .destructive) { clear(nil) }
        } message: { Text("You’ll be signed out of websites that you used in that time on this \(UIDevice.current.localizedModel). Your spaces and saved tabs stay.") }
    }

    private func clear(_ since: Date?) {
        browser.sheet = nil
        Task { if let since { await browser.clear(since: since) } else { await browser.clearEverything() } }
    }
}
#endif
#if canImport(UIKit)
import SwiftUI
import ValerieCore

/// The pages you visited on this phone, by day.
struct HistoryView: View {
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @State private var words = ""
    @State private var clearing = false

    var body: some View {
        let days = browser.history.days(matching: words)
        List {
            if days.isEmpty { Text(words.isEmpty ? "Pages you visit show up here. Private tabs never do." : "Nothing found").foregroundStyle(look.dim).listRowBackground(look.tile) }
            ForEach(days, id: \.day) { d in
                Section {
                    ForEach(d.entries, id: \.url) { e in
                        Button { browser.sheet = nil; browser.open(e.url, title: e.title) } label: {
                            HStack(spacing: 12) {
                                SiteIcon(url: e.url, title: e.title, size: 24, fetches: false)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(verbatim: e.title.isEmpty ? Routing.site(e.url) : e.title).lineLimit(1).foregroundStyle(look.text)
                                    Text(verbatim: Routing.site(e.url)).font(.footnote).lineLimit(1).foregroundStyle(look.dim)
                                }
                                Spacer(minLength: 8)
                                Text(Date(timeIntervalSince1970: Double(e.last)), style: .time).font(.footnote).monospacedDigit().foregroundStyle(look.dim)
                            }
                            .contentShape(Rectangle())
                        }
                        .swipeActions { Button("Delete", role: .destructive) { browser.forgetVisit(e.url) } }
                        .contextMenu {
                            Button("Open in Background", systemImage: "square.stack") { browser.open(e.url, title: e.title, activate: false) }
                            Button("Copy Link", systemImage: "doc.on.doc") { browser.copy(e.url) }
                            Button("Delete", systemImage: "trash", role: .destructive) { browser.forgetVisit(e.url) }
                        }
                    }
                } header: { Text(d.day, format: .dateTime.weekday(.wide).day().month()).textCase(nil) }
                .listRowBackground(look.tile)
            }
        }
        .scrollContentBackground(.hidden).background(Backdrop().ignoresSafeArea())
        .searchable(text: $words, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search History")
        .navigationTitle("History").navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Clear…") { clearing = true }.disabled(browser.history.entries.isEmpty) } }
        .modifier(ClearData(asking: $clearing))
    }
}

/// Asks how far back to clear.
struct ClearData: ViewModifier {
    @Binding var asking: Bool
    @Environment(Browser.self) private var browser

    func body(content: Content) -> some View {
        content.confirmationDialog("Clear history and website data?", isPresented: $asking, titleVisibility: .visible) {
            Button("Last Hour", role: .destructive) { clear(.now.addingTimeInterval(-3600)) }
            Button("Today", role: .destructive) { clear(Calendar.current.startOfDay(for: .now)) }
            Button("Everything", role: .destructive) { clear(nil) }
        } message: { Text("You’ll be signed out of websites that you used in that time on this \(UIDevice.current.localizedModel). Your spaces and saved tabs stay.") }
    }

    private func clear(_ since: Date?) {
        browser.sheet = nil
        Task { if let since { await browser.clear(since: since) } else { await browser.clearEverything() } }
    }
}
#endif
