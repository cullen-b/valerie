import AppIntents
import Foundation
import ValerieLinks
import ValerieUI

// What Valerie offers to Siri and the Shortcuts app, besides Shared/ControlActions.swift. They all run in the app.

enum Actions {
    static weak var browser: Browser?

    static func begin(_ b: Browser) {
        browser = b
        Outside.take = { [weak b] in try b?.run($0) }
    }

    static func here() throws -> Browser {
        guard let browser else { throw Browser.Refusal.locked }
        return browser
    }

    nonisolated static func web(_ url: URL) throws -> URL {
        guard let url = OutsideRequest.webAddress(url.absoluteString) else { throw Browser.Refusal.notWeb }
        return url
    }
}

struct SpaceEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Space"
    static let defaultQuery = SpaceQuery()
    /// Its name, as in the settings.
    var id: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(id)") }
}

struct SpaceQuery: EntityStringQuery {
    @MainActor private func all() -> [String] { Actions.browser?.spaceNames ?? [] }
    func suggestedEntities() async throws -> [SpaceEntity] { await all().map(SpaceEntity.init) }
    func entities(for ids: [String]) async throws -> [SpaceEntity] { await all().filter(ids.contains).map(SpaceEntity.init) }
    func entities(matching text: String) async throws -> [SpaceEntity] { await all().filter { $0.localizedCaseInsensitiveContains(text) }.map(SpaceEntity.init) }
}

struct OpenLinkAction: AppIntent {
    static let title: LocalizedStringResource = "Open Link"
    static let description: IntentDescription? = "Opens a web address in a new tab. Without a space, it opens where links from other apps do."
    static let openAppWhenRun = true
    static var parameterSummary: some ParameterSummary { Summary("Open \(\.$link)") { \.$space } }

    @Parameter(title: "Link") var link: URL
    @Parameter(title: "Space") var space: SpaceEntity?

    @MainActor func perform() async throws -> some IntentResult {
        try Outside.ask(.open(Actions.web(link), space: space?.id))
        return .result()
    }
}

struct PrivateTabAction: AppIntent {
    static let title: LocalizedStringResource = "New Private Tab"
    static let description: IntentDescription? = "Opens your private tabs, ready to search."
    static let openAppWhenRun = true

    @MainActor func perform() async throws -> some IntentResult {
        try Outside.ask(.privateTab)
        return .result()
    }
}

struct OpenSpaceAction: AppIntent {
    static let title: LocalizedStringResource = "Open Space"
    static let description: IntentDescription? = "Goes to one of your spaces."
    static let openAppWhenRun = true
    static var parameterSummary: some ParameterSummary { Summary("Open the space \(\.$space)") }

    @Parameter(title: "Space") var space: SpaceEntity

    @MainActor func perform() async throws -> some IntentResult {
        try Outside.ask(.space(space.id))
        return .result()
    }
}

struct ReadLaterAction: AppIntent {
    static let title: LocalizedStringResource = "Save to Reading List"
    static let description: IntentDescription? = "Keeps a web address in Valerie’s reading list, without opening it."
    static var parameterSummary: some ParameterSummary { Summary("Save \(\.$link) to the reading list") { \.$name } }

    @Parameter(title: "Link") var link: URL
    @Parameter(title: "Title") var name: String?

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        try Actions.here().saveForLater(Actions.web(link), title: name ?? "")
        return .result(dialog: "Saved to your reading list.")
    }
}

struct PageEntity: TransientAppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Page"
    @Property(title: "Link") var link: URL?
    @Property(title: "Title") var name: String?
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name ?? "")", subtitle: "\(link?.absoluteString ?? "")") }
    init() {}
}

struct CurrentPageAction: AppIntent {
    static let title: LocalizedStringResource = "Get Current Page"
    static let description: IntentDescription? = "Gives the link and the title of the page you have open in Valerie. Never of a private tab."
    /// Nobody may ask a locked phone what you were reading.
    static let authenticationPolicy = IntentAuthenticationPolicy.requiresAuthentication

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<PageEntity> {
        let now = try Actions.here().currentPage()
        let page = PageEntity()
        (page.link, page.name) = (now.url, now.title)
        return .result(value: page)
    }
}

struct ValerieShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: SearchAction(), phrases: ["Search in \(.applicationName)", "Search with \(.applicationName)"], shortTitle: "Search", systemImageName: "magnifyingglass")
        AppShortcut(intent: NewTabAction(), phrases: ["New tab in \(.applicationName)", "Open a new tab in \(.applicationName)"], shortTitle: "New Tab", systemImageName: "plus")
        AppShortcut(intent: PrivateTabAction(), phrases: ["New private tab in \(.applicationName)", "Open a private tab in \(.applicationName)"], shortTitle: "New Private Tab", systemImageName: "eye.slash")
        AppShortcut(intent: OpenSpaceAction(), phrases: ["Open \(\.$space) in \(.applicationName)", "Open a space in \(.applicationName)"], shortTitle: "Open Space", systemImageName: "square.stack")
        AppShortcut(intent: OpenLinkAction(), phrases: ["Open a link in \(.applicationName)"], shortTitle: "Open Link", systemImageName: "link")
        AppShortcut(intent: ReadLaterAction(), phrases: ["Save a link in \(.applicationName)", "Add to my \(.applicationName) reading list"], shortTitle: "Save to Reading List", systemImageName: "eyeglasses")
        AppShortcut(intent: CurrentPageAction(), phrases: ["Get the current page from \(.applicationName)"], shortTitle: "Get Current Page", systemImageName: "doc.text")
    }
}
import AppIntents
import Foundation
import ValerieLinks
import ValerieUI

// What Valerie offers to Siri and the Shortcuts app, besides Shared/ControlActions.swift. They all run in the app.

enum Actions {
    static weak var browser: Browser?

    static func begin(_ b: Browser) {
        browser = b
        Outside.take = { [weak b] in try b?.run($0) }
    }

    static func here() throws -> Browser {
        guard let browser else { throw Browser.Refusal.locked }
        return browser
    }

    nonisolated static func web(_ url: URL) throws -> URL {
        guard let url = OutsideRequest.webAddress(url.absoluteString) else { throw Browser.Refusal.notWeb }
        return url
    }
}

struct SpaceEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Space"
    static let defaultQuery = SpaceQuery()
    /// Its name, as in the settings.
    var id: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(id)") }
}

struct SpaceQuery: EntityStringQuery {
    @MainActor private func all() -> [String] { Actions.browser?.spaceNames ?? [] }
    func suggestedEntities() async throws -> [SpaceEntity] { await all().map(SpaceEntity.init) }
    func entities(for ids: [String]) async throws -> [SpaceEntity] { await all().filter(ids.contains).map(SpaceEntity.init) }
    func entities(matching text: String) async throws -> [SpaceEntity] { await all().filter { $0.localizedCaseInsensitiveContains(text) }.map(SpaceEntity.init) }
}

struct OpenLinkAction: AppIntent {
    static let title: LocalizedStringResource = "Open Link"
    static let description: IntentDescription? = "Opens a web address in a new tab. Without a space, it opens where links from other apps do."
    static let openAppWhenRun = true
    static var parameterSummary: some ParameterSummary { Summary("Open \(\.$link)") { \.$space } }

    @Parameter(title: "Link") var link: URL
    @Parameter(title: "Space") var space: SpaceEntity?

    @MainActor func perform() async throws -> some IntentResult {
        try Outside.ask(.open(Actions.web(link), space: space?.id))
        return .result()
    }
}

struct PrivateTabAction: AppIntent {
    static let title: LocalizedStringResource = "New Private Tab"
    static let description: IntentDescription? = "Opens your private tabs, ready to search."
    static let openAppWhenRun = true

    @MainActor func perform() async throws -> some IntentResult {
        try Outside.ask(.privateTab)
        return .result()
    }
}

struct OpenSpaceAction: AppIntent {
    static let title: LocalizedStringResource = "Open Space"
    static let description: IntentDescription? = "Goes to one of your spaces."
    static let openAppWhenRun = true
    static var parameterSummary: some ParameterSummary { Summary("Open the space \(\.$space)") }

    @Parameter(title: "Space") var space: SpaceEntity

    @MainActor func perform() async throws -> some IntentResult {
        try Outside.ask(.space(space.id))
        return .result()
    }
}

struct ReadLaterAction: AppIntent {
    static let title: LocalizedStringResource = "Save to Reading List"
    static let description: IntentDescription? = "Keeps a web address in Valerie’s reading list, without opening it."
    static var parameterSummary: some ParameterSummary { Summary("Save \(\.$link) to the reading list") { \.$name } }

    @Parameter(title: "Link") var link: URL
    @Parameter(title: "Title") var name: String?

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        try Actions.here().saveForLater(Actions.web(link), title: name ?? "")
        return .result(dialog: "Saved to your reading list.")
    }
}

struct PageEntity: TransientAppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Page"
    @Property(title: "Link") var link: URL?
    @Property(title: "Title") var name: String?
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name ?? "")", subtitle: "\(link?.absoluteString ?? "")") }
    init() {}
}

struct CurrentPageAction: AppIntent {
    static let title: LocalizedStringResource = "Get Current Page"
    static let description: IntentDescription? = "Gives the link and the title of the page you have open in Valerie. Never of a private tab."
    /// Nobody may ask a locked phone what you were reading.
    static let authenticationPolicy = IntentAuthenticationPolicy.requiresAuthentication

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<PageEntity> {
        let now = try Actions.here().currentPage()
        let page = PageEntity()
        (page.link, page.name) = (now.url, now.title)
        return .result(value: page)
    }
}

struct ValerieShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: SearchAction(), phrases: ["Search in \(.applicationName)", "Search with \(.applicationName)"], shortTitle: "Search", systemImageName: "magnifyingglass")
        AppShortcut(intent: NewTabAction(), phrases: ["New tab in \(.applicationName)", "Open a new tab in \(.applicationName)"], shortTitle: "New Tab", systemImageName: "plus")
        AppShortcut(intent: PrivateTabAction(), phrases: ["New private tab in \(.applicationName)", "Open a private tab in \(.applicationName)"], shortTitle: "New Private Tab", systemImageName: "eye.slash")
        AppShortcut(intent: OpenSpaceAction(), phrases: ["Open \(\.$space) in \(.applicationName)", "Open a space in \(.applicationName)"], shortTitle: "Open Space", systemImageName: "square.stack")
        AppShortcut(intent: OpenLinkAction(), phrases: ["Open a link in \(.applicationName)"], shortTitle: "Open Link", systemImageName: "link")
        AppShortcut(intent: ReadLaterAction(), phrases: ["Save a link in \(.applicationName)", "Add to my \(.applicationName) reading list"], shortTitle: "Save to Reading List", systemImageName: "eyeglasses")
        AppShortcut(intent: CurrentPageAction(), phrases: ["Get the current page from \(.applicationName)"], shortTitle: "Get Current Page", systemImageName: "doc.text")
    }
}
