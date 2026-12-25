import Foundation

/// The ways to sync that the setup offers, in the order it shows them. Another one is another case, and the compiler then
/// lists what it needs. One that only works on some devices goes in `available` when it does.
public enum SyncRoute: String, Codable, Sendable, CaseIterable, Identifiable {
    case gitHub

    public var id: Self { self }
    public static var available: [SyncRoute] { allCases }
}

/// Where you are on GitHub's page for a new token. The page's address says most of it, so the steps follow along without
/// reading the page itself.
public enum TokenStep: Int, Sendable, CaseIterable {
    case signIn, repo, generate, copy

    public static func at(_ url: URL, after now: TokenStep) -> TokenStep {
        let path = url.path()
        if ["/login", "/session", "/sessions"].contains(where: { path == $0 || path.hasPrefix($0 + "/") }) { return .signIn }
        if path == "/settings/personal-access-tokens/new" { return now == .generate ? .generate : .repo }
        // After "Generate token", GitHub goes to the list of tokens, with the new one at the top.
        return path.hasPrefix("/settings/personal-access-tokens") ? .copy : now
    }
}
