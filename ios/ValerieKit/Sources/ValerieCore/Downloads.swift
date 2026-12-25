import Foundation

/// A file from a website: on its way, saved, or stopped.
public struct Download: Codable, Identifiable, Sendable, Equatable {
    public enum State: String, Codable, Sendable { case running, done, failed }
    public var id = UUID()
    public var name: String
    /// What was asked for, to ask for it again.
    public var url: String
    /// Whose logins it was asked with; nil = a private tab's, which is never written down.
    public var profile: String?
    public var began: Date
    /// Bytes so far, and in all; 0 = the site doesn't say.
    public var got: Int64 = 0
    public var size: Int64 = 0
    public var state = State.running
    /// Why it stopped, in words for people.
    public var problem: String?
    /// Asking for the address gets the file: not when a form was sent for it.
    public var asksAgain = true
    /// The system's bookmark of the file in the folder you chose; nil = it's in Valerie's own, under its name.
    public var place: Data?

    public init(name: String, url: String, profile: String?, began: Date = .now) {
        (self.name, self.url, self.profile, self.began) = (name, url, profile, began)
    }

    /// Only an address can be asked for again, not what a page made up itself.
    public var canRetry: Bool { state == .failed && asksAgain && (url.hasPrefix("https:") || url.hasPrefix("http:")) }
}

/// What the phone remembers about downloads. It never syncs.
public struct DownloadList: Codable, Sendable, Equatable {
    /// The newest first.
    public var items: [Download] = []
    /// The system's permission for the folder that you chose: iOS lets no app into Downloads without it.
    public var folder: Data?
    public var folderName: String?
    /// The question about the folder comes once.
    public var asked = false
    public static let most = 200

    public init() {}

    /// As it is on disk: nothing of private tabs.
    public var saved: DownloadList {
        var l = self
        l.items = Array(items.filter { $0.profile != nil }.prefix(Self.most))
        return l
    }

    /// Nothing runs any more after the app was closed.
    public mutating func startOver() {
        for i in items.indices where items[i].state == .running {
            items[i].state = .failed
            items[i].problem = String(localized: "Valerie was closed")
        }
    }

    /// A name that a site suggests, as one that a folder takes and shows.
    public static func fileName(_ suggested: String) -> String {
        let plain = suggested.components(separatedBy: CharacterSet(charactersIn: "/:\\").union(.controlCharacters)).joined(separator: "-")
        let shown = String(plain.drop { $0 == "." || $0 == " " }).trimmingCharacters(in: .whitespaces)
        guard !shown.isEmpty else { return "Download" }
        // A folder takes 255 bytes; this leaves room for a number.
        let name = shown as NSString, end = name.pathExtension.isEmpty || name.pathExtension.utf8.count > 20 ? "" : "." + name.pathExtension
        var stem = end.isEmpty ? shown : name.deletingPathExtension
        while stem.utf8.count + end.utf8.count > 240 { stem.removeLast() }
        return stem + end
    }

    /// `name`, or "name 2", "name 3" and so on when that's taken.
    public static func free(_ name: String, taken: (String) -> Bool) -> String {
        guard taken(name) else { return name }
        let n = name as NSString, end = n.pathExtension.isEmpty ? "" : "." + n.pathExtension
        var i = 2
        while taken("\(n.deletingPathExtension) \(i)\(end)") { i += 1 }
        return "\(n.deletingPathExtension) \(i)\(end)"
    }
}
