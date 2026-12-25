import Foundation

/// The ways to sync, in the order the setup shows them. Another one is another case, and the compiler then lists what it needs.
/// `SyncController.routes` says which of them this device can use. The names are saved in `DeviceSettings.syncsThrough`.
public enum SyncRoute: String, Codable, Sendable, CaseIterable, Identifiable {
    case iCloud, gitHub, google

    public var id: Self { self }
    /// The name that people know it by.
    public var service: String {
        switch self {
        case .iCloud: "iCloud"
        case .gitHub: "GitHub"
        case .google: "Google Drive"
        }
    }
    /// A cloud of your own can start on a phone. The GitHub repo is made by Valerie on a computer.
    public var startsHere: Bool { self != .gitHub }
}

/// Whether `text` will do as a new sync passphrase: as long as Valerie on a computer wants it.
public func isPassphraseLongEnough(_ text: String) -> Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).count >= 12 }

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
