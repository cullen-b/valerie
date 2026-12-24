import AppIntents
import SwiftUI
import ValerieLinks
import WidgetKit

@main
struct ValerieWidgets: WidgetBundle {
    var body: some Widget {
        SearchWidget()
        OneButtonWidget()
        if #available(iOS 18.0, *) {
            SearchControl()
            NewTabControl()
        }
    }
}

/// What a widget opens. Widgets know nothing about your tabs: each part is only a link.
enum Place: String, AppEnum {
    case search, newTab, privateTab, readingList

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Button"
    static let caseDisplayRepresentations: [Place: DisplayRepresentation] = [.search: "Search", .newTab: "New Tab", .privateTab: "Private Tab", .readingList: "Reading List"]

    var link: URL {
        let r: OutsideRequest = switch self {
        case .search: .search()
        case .newTab: .newTab
        case .privateTab: .privateTab
        case .readingList: .readingList
        }
        return r.link!
    }

    var name: LocalizedStringKey {
        switch self {
        case .search: "Search"
        case .newTab: "New Tab"
        case .privateTab: "Private Tab"
        case .readingList: "Reading List"
        }
    }

    var symbol: String {
        switch self {
        case .search: "magnifyingglass"
        case .newTab: "plus"
        case .privateTab: "eye.slash"
        case .readingList: "eyeglasses"
        }
    }
}

/// The colours of Valerie's icon.
private enum Ink {
    static let top = Color(red: 0x23 / 255, green: 0x28 / 255, blue: 0x46 / 255), bottom = Color(red: 0x3a / 255, green: 0x25 / 255, blue: 0x58 / 255)
    static let text = Color(red: 0xec / 255, green: 0xeb / 255, blue: 0xf5 / 255), accent = Color(red: 0xb9 / 255, green: 0xac / 255, blue: 1)
    static var back: LinearGradient { LinearGradient(colors: [top, bottom], startPoint: .topLeading, endPoint: .bottomTrailing) }
}

private struct Still: TimelineEntry { var date = Date.now }

/// Nothing in it ever changes.
private struct Never: TimelineProvider {
    func placeholder(in context: Context) -> Still { Still() }
    func getSnapshot(in context: Context, completion: @escaping (Still) -> Void) { completion(Still()) }
    func getTimeline(in context: Context, completion: @escaping (Timeline<Still>) -> Void) { completion(Timeline(entries: [Still()], policy: .never)) }
}

/// A search field with three buttons under it; on the Lock Screen only the field.
struct SearchWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "search", provider: Never()) { _ in
            SearchView().containerBackground(for: .widget) { Ink.back }
        }
        .configurationDisplayName("Search and Tabs").description("Search, or open a tab, a private tab or your reading list.")
        .supportedFamilies([.systemMedium, .accessoryRectangular])
    }
}

private struct SearchView: View {
    @Environment(\.widgetFamily) private var family

    var body: some View {
        if family == .accessoryRectangular {
            HStack(spacing: 8) {
                Image(systemName: Place.search.symbol).font(.headline).widgetAccentable()
                Text("Search").font(.headline)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12).frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { AccessoryWidgetBackground().clipShape(Capsule()) }
            .accessibilityElement(children: .combine)
            .widgetURL(Place.search.link)
        } else {
            VStack(spacing: 10) {
                Link(destination: Place.search.link) {
                    HStack(spacing: 10) {
                        Image(systemName: Place.search.symbol).fontWeight(.semibold).foregroundStyle(Ink.accent).widgetAccentable().accessibilityHidden(true)
                        Text("Search or go to a site").lineLimit(1).minimumScaleFactor(0.8)
                        Spacer(minLength: 0)
                    }
                    .font(.body).padding(.horizontal, 16).frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Ink.text.opacity(0.14), in: Capsule())
                }
                HStack(spacing: 10) { ForEach([Place.newTab, .privateTab, .readingList], id: \.self, content: button) }
            }
            .foregroundStyle(Ink.text)
        }
    }

    private func button(_ p: Place) -> some View {
        Link(destination: p.link) {
            VStack(spacing: 5) {
                Image(systemName: p.symbol).font(.title3.weight(.medium)).foregroundStyle(Ink.accent).widgetAccentable().frame(height: 24).accessibilityHidden(true)
                Text(p.name).font(.caption.weight(.medium)).lineLimit(1).minimumScaleFactor(0.75)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
        }
    }
}

struct PickPlace: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Button"
    @Parameter(title: "Opens", default: .search) var place: Place
}

private struct OneButton: TimelineEntry {
    var date = Date.now
    var place: Place
}

private struct Picked: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> OneButton { OneButton(place: .search) }
    func snapshot(for pick: PickPlace, in context: Context) async -> OneButton { OneButton(place: pick.place) }
    func timeline(for pick: PickPlace, in context: Context) async -> Timeline<OneButton> { Timeline(entries: [OneButton(place: pick.place)], policy: .never) }
}

/// One button, which you choose: hold the widget and edit it.
struct OneButtonWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "button", intent: PickPlace.self, provider: Picked()) { e in
            OneButtonView(place: e.place).widgetURL(e.place.link).containerBackground(for: .widget) { Ink.back }
        }
        .configurationDisplayName("One Button").description("Search, New Tab, Private Tab or Reading List. Hold the widget to choose.")
        .supportedFamilies([.systemSmall, .accessoryCircular, .accessoryInline])
    }
}

private struct OneButtonView: View {
    var place: Place
    @Environment(\.widgetFamily) private var family

    var body: some View {
        switch family {
        case .accessoryInline: Label(place.name, systemImage: place.symbol)
        case .accessoryCircular:
            ZStack {
                AccessoryWidgetBackground()
                Image(systemName: place.symbol).font(.title2.weight(.semibold)).widgetAccentable()
            }
            .accessibilityElement().accessibilityLabel(Text(place.name))
        default:
            VStack(alignment: .leading) {
                Image(systemName: place.symbol).font(.system(size: 34, weight: .semibold)).foregroundStyle(Ink.accent).widgetAccentable().accessibilityHidden(true)
                Spacer()
                Text(place.name).font(.title3.weight(.semibold)).foregroundStyle(Ink.text).lineLimit(2).minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
    }
}

@available(iOS 18.0, *)
struct SearchControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "dev.valerie.browser.search") {
            ControlWidgetButton(action: SearchAction()) { Label("Search", systemImage: Place.search.symbol) }
        }
        .displayName("Search").description("Opens Valerie’s search field.")
    }
}

@available(iOS 18.0, *)
struct NewTabControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "dev.valerie.browser.new-tab") {
            ControlWidgetButton(action: NewTabAction()) { Label("New Tab", systemImage: "plus.square") }
        }
        .displayName("New Tab").description("Opens a start page in Valerie.")
    }
}
import AppIntents
import SwiftUI
import ValerieLinks
import WidgetKit

@main
struct ValerieWidgets: WidgetBundle {
    var body: some Widget {
        SearchWidget()
        OneButtonWidget()
        if #available(iOS 18.0, *) {
            SearchControl()
            NewTabControl()
        }
    }
}

/// What a widget opens. Widgets know nothing about your tabs: each part is only a link.
enum Place: String, AppEnum {
    case search, newTab, privateTab, readingList

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Button"
    static let caseDisplayRepresentations: [Place: DisplayRepresentation] = [.search: "Search", .newTab: "New Tab", .privateTab: "Private Tab", .readingList: "Reading List"]

    var link: URL {
        let r: OutsideRequest = switch self {
        case .search: .search()
        case .newTab: .newTab
        case .privateTab: .privateTab
        case .readingList: .readingList
        }
        return r.link!
    }

    var name: LocalizedStringKey {
        switch self {
        case .search: "Search"
        case .newTab: "New Tab"
        case .privateTab: "Private Tab"
        case .readingList: "Reading List"
        }
    }

    var symbol: String {
        switch self {
        case .search: "magnifyingglass"
        case .newTab: "plus"
        case .privateTab: "eye.slash"
        case .readingList: "eyeglasses"
        }
    }
}

/// The colours of Valerie's icon.
private enum Ink {
    static let top = Color(red: 0x23 / 255, green: 0x28 / 255, blue: 0x46 / 255), bottom = Color(red: 0x3a / 255, green: 0x25 / 255, blue: 0x58 / 255)
    static let text = Color(red: 0xec / 255, green: 0xeb / 255, blue: 0xf5 / 255), accent = Color(red: 0xb9 / 255, green: 0xac / 255, blue: 1)
    static var back: LinearGradient { LinearGradient(colors: [top, bottom], startPoint: .topLeading, endPoint: .bottomTrailing) }
}

private struct Still: TimelineEntry { var date = Date.now }

/// Nothing in it ever changes.
private struct Never: TimelineProvider {
    func placeholder(in context: Context) -> Still { Still() }
    func getSnapshot(in context: Context, completion: @escaping (Still) -> Void) { completion(Still()) }
    func getTimeline(in context: Context, completion: @escaping (Timeline<Still>) -> Void) { completion(Timeline(entries: [Still()], policy: .never)) }
}

/// A search field with three buttons under it; on the Lock Screen only the field.
struct SearchWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "search", provider: Never()) { _ in
            SearchView().containerBackground(for: .widget) { Ink.back }
        }
        .configurationDisplayName("Search and Tabs").description("Search, or open a tab, a private tab or your reading list.")
        .supportedFamilies([.systemMedium, .accessoryRectangular])
    }
}

private struct SearchView: View {
    @Environment(\.widgetFamily) private var family

    var body: some View {
        if family == .accessoryRectangular {
            HStack(spacing: 8) {
                Image(systemName: Place.search.symbol).font(.headline).widgetAccentable()
                Text("Search").font(.headline)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12).frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { AccessoryWidgetBackground().clipShape(Capsule()) }
            .accessibilityElement(children: .combine)
            .widgetURL(Place.search.link)
        } else {
            VStack(spacing: 10) {
                Link(destination: Place.search.link) {
                    HStack(spacing: 10) {
                        Image(systemName: Place.search.symbol).fontWeight(.semibold).foregroundStyle(Ink.accent).widgetAccentable().accessibilityHidden(true)
                        Text("Search or go to a site").lineLimit(1).minimumScaleFactor(0.8)
                        Spacer(minLength: 0)
                    }
                    .font(.body).padding(.horizontal, 16).frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Ink.text.opacity(0.14), in: Capsule())
                }
                HStack(spacing: 10) { ForEach([Place.newTab, .privateTab, .readingList], id: \.self, content: button) }
            }
            .foregroundStyle(Ink.text)
        }
    }

    private func button(_ p: Place) -> some View {
        Link(destination: p.link) {
            VStack(spacing: 5) {
                Image(systemName: p.symbol).font(.title3.weight(.medium)).foregroundStyle(Ink.accent).widgetAccentable().frame(height: 24).accessibilityHidden(true)
                Text(p.name).font(.caption.weight(.medium)).lineLimit(1).minimumScaleFactor(0.75)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
        }
    }
}

struct PickPlace: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Button"
    @Parameter(title: "Opens", default: .search) var place: Place
}

private struct OneButton: TimelineEntry {
    var date = Date.now
    var place: Place
}

private struct Picked: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> OneButton { OneButton(place: .search) }
    func snapshot(for pick: PickPlace, in context: Context) async -> OneButton { OneButton(place: pick.place) }
    func timeline(for pick: PickPlace, in context: Context) async -> Timeline<OneButton> { Timeline(entries: [OneButton(place: pick.place)], policy: .never) }
}

/// One button, which you choose: hold the widget and edit it.
struct OneButtonWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "button", intent: PickPlace.self, provider: Picked()) { e in
            OneButtonView(place: e.place).widgetURL(e.place.link).containerBackground(for: .widget) { Ink.back }
        }
        .configurationDisplayName("One Button").description("Search, New Tab, Private Tab or Reading List. Hold the widget to choose.")
        .supportedFamilies([.systemSmall, .accessoryCircular, .accessoryInline])
    }
}

private struct OneButtonView: View {
    var place: Place
    @Environment(\.widgetFamily) private var family

    var body: some View {
        switch family {
        case .accessoryInline: Label(place.name, systemImage: place.symbol)
        case .accessoryCircular:
            ZStack {
                AccessoryWidgetBackground()
                Image(systemName: place.symbol).font(.title2.weight(.semibold)).widgetAccentable()
            }
            .accessibilityElement().accessibilityLabel(Text(place.name))
        default:
            VStack(alignment: .leading) {
                Image(systemName: place.symbol).font(.system(size: 34, weight: .semibold)).foregroundStyle(Ink.accent).widgetAccentable().accessibilityHidden(true)
                Spacer()
                Text(place.name).font(.title3.weight(.semibold)).foregroundStyle(Ink.text).lineLimit(2).minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
    }
}

@available(iOS 18.0, *)
struct SearchControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "dev.valerie.browser.search") {
            ControlWidgetButton(action: SearchAction()) { Label("Search", systemImage: Place.search.symbol) }
        }
        .displayName("Search").description("Opens Valerie’s search field.")
    }
}

@available(iOS 18.0, *)
struct NewTabControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "dev.valerie.browser.new-tab") {
            ControlWidgetButton(action: NewTabAction()) { Label("New Tab", systemImage: "plus.square") }
        }
        .displayName("New Tab").description("Opens a start page in Valerie.")
    }
}
