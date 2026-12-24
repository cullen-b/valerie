import AppIntents
import ValerieLinks

// The actions that Control Center's buttons run. Both the app and the widgets have this file, because the system finds the button's
// action in the widgets and then runs it in the app.

struct SearchAction: AppIntent {
    static let title: LocalizedStringResource = "Search"
    static let description: IntentDescription? = "Searches the web in a new tab. Without any words it opens the search field."
    static let openAppWhenRun = true
    static var parameterSummary: some ParameterSummary { Summary("Search for \(\.$words)") }

    @Parameter(title: "Words") var words: String?

    @MainActor func perform() async throws -> some IntentResult {
        try Outside.ask(.search(words.flatMap { $0.allSatisfy(\.isWhitespace) ? nil : $0 }))
        return .result()
    }
}

struct NewTabAction: AppIntent {
    static let title: LocalizedStringResource = "New Tab"
    static let description: IntentDescription? = "Opens the start page of the space you’re in."
    static let openAppWhenRun = true

    @MainActor func perform() async throws -> some IntentResult {
        try Outside.ask(.newTab)
        return .result()
    }
}
import AppIntents
import ValerieLinks

// The actions that Control Center's buttons run. Both the app and the widgets have this file, because the system finds the button's
// action in the widgets and then runs it in the app.

struct SearchAction: AppIntent {
    static let title: LocalizedStringResource = "Search"
    static let description: IntentDescription? = "Searches the web in a new tab. Without any words it opens the search field."
    static let openAppWhenRun = true
    static var parameterSummary: some ParameterSummary { Summary("Search for \(\.$words)") }

    @Parameter(title: "Words") var words: String?

    @MainActor func perform() async throws -> some IntentResult {
        try Outside.ask(.search(words.flatMap { $0.allSatisfy(\.isWhitespace) ? nil : $0 }))
        return .result()
    }
}

struct NewTabAction: AppIntent {
    static let title: LocalizedStringResource = "New Tab"
    static let description: IntentDescription? = "Opens the start page of the space you’re in."
    static let openAppWhenRun = true

    @MainActor func perform() async throws -> some IntentResult {
        try Outside.ask(.newTab)
        return .result()
    }
}
