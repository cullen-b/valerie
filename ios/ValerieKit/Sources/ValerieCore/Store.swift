import Foundation

/// What belongs to this one phone and never syncs.
public struct DeviceSettings: Codable, Sendable, Equatable {
    public var id = Crypt.hex(Crypt.random(6))
    /// This phone's name as other devices show it; empty = the system's name for it.
    public var name = ""
    /// A search address with %s for this phone only; empty = the one in the synced settings.
    public var searchEngine = ""
    /// The same for private tabs; empty = as the settings have it.
    public var privateSearchEngine = ""
    /// Which AI "Ask AI" asks, by its name in `site_search`; empty = none, nil = as the settings have it.
    public var askAI: String?
    /// The sync repo as "owner/name", when this phone syncs through GitHub.
    public var repo: String?
    /// The way that this phone syncs; nil = as before there were several: GitHub with a repo, off without.
    public var syncsThrough: SyncRoute?
    public var route: SyncRoute? { syncsThrough == nil || syncsThrough == .gitHub ? repo.map { _ in .gitHub } : syncsThrough }
    public var lastSync: Int?
    public var welcomed = false
    /// Whether you left the sidebar showing, for a "wide" and a "tall" window; empty = as the settings start it.
    public var sidebar: [String: Bool] = [:]
    /// How much of the width the first of two pages side by side gets.
    public var splitShare = 0.5
    /// How many times you've opened the app.
    public var opens = 0
    /// Whether you were asked to make Valerie your default browser while setting up, and again later.
    public var askedDefaultAtSetup = false
    public var askedDefaultLater = false
    /// You switched off the model on this phone.
    public var aiOff = false
    /// The iOS version that said it has no model for this phone, so that Valerie stops offering it; empty = none did.
    public var noModelIn = ""
    /// What you chose for a site in Page Tools, by its host without "www.".
    public var sites: [String: SiteChoice] = [:]
    /// Filter lists that you added on this phone, and those of the settings that you switched off here.
    public var adLists: [String] = []
    public var adListsOff: [String] = []
    /// Sites whose passwords Valerie never offers to save, as "https://example.com".
    public var neverSave: [String] = []
    /// The repo and key that your logins sync with, and one that you said no to: `SyncReading.home`.
    public var loginsGoTo: String?
    public var loginsStayFrom: String?
    /// The device on which you agreed that passwords open without Face ID, as `mobile.passwords.face_id: false` asks. Another one
    /// that gets this from a backup asks again.
    public var opensLoginsOn: String?
    /// How you set the reader; nil: as the settings have it.
    public var reader: ReaderStyle?
    /// Whether the reader is a book, and the bar is for a left hand; nil: as the settings have it.
    public var readerBook: Bool?
    public var leftHanded: Bool?
    /// Whether Valerie may count you, which it may not unless you opt in (Usage.swift).
    public var usage = Usage()
    /// You gave something once, so the supporter icons are yours.
    public var supporter = false
    /// Which news you've had (WhatsNew.swift); nil before a version that has any.
    public var news: WhatsNew?

    enum CodingKeys: CodingKey { case id, name, searchEngine, privateSearchEngine, askAI, repo, syncsThrough, lastSync, welcomed, sidebar, splitShare, opens, askedDefaultAtSetup, askedDefaultLater, aiOff, noModelIn, sites, adLists, adListsOff, neverSave, loginsGoTo, loginsStayFrom, opensLoginsOn, reader, readerBook, leftHanded, usage, news, supporter }
    public init() {}

    /// The time you open the app on which you're asked once more.
    public static let askDefaultAgainOn = 8

    /// Counts one more time you opened the app.
    public mutating func opened() { opens += 1 }

    /// Whether now is the one later time to ask about the default browser.
    public var asksDefaultLater: Bool { welcomed && !askedDefaultLater && opens >= Self.askDefaultAgainOn }
}

/// Reads at launch, writes on a background queue. Each file is replaced whole, so a crash never leaves half a file.
public final class Store: Sendable {
    public let folder: URL
    private let queue = DispatchQueue(label: "valerie.store", qos: .utility)
    private let lock = NSLock()
    nonisolated(unsafe) private var locked: Set<String> = []

    public init(folder: URL) {
        self.folder = folder
        try? FileManager.default.createDirectory(at: folder.appending(path: "tabs"), withIntermediateDirectories: true)
    }

    public func load<T: Decodable>(_ type: T.Type, _ name: String) -> T? {
        let file = folder.appending(path: name)
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        do {
            let data: Data
            do { data = try Data(contentsOf: file) } catch {
                // Before the first unlock after a restart nothing can be read yet. It's still there, so it stays.
                lock.withLock { _ = locked.insert(name) }
                Log.line("store", "can't open \(name) now, leaving it alone: \(error)")
                return nil
            }
            lock.withLock { _ = locked.remove(name) }
            return try JSONDecoder().decode(type, from: data)
        } catch {
            // Kept beside the new one, and beside any kept before, so nothing is lost for good.
            let stamp = Date.now.formatted(.iso8601.timeZoneSeparator(.omitted).dateTimeSeparator(.standard).timeSeparator(.omitted))
            do { try FileManager.default.moveItem(at: file, to: folder.appending(path: "\(name).unreadable-\(stamp)-\(Crypt.hex(Crypt.random(2)))")) } catch {
                lock.withLock { _ = locked.insert(name) }
            }
            Log.line("store", "couldn't read \(name), starting fresh: \(error)")
            return nil
        }
    }

    /// Whether something that's saved couldn't be opened yet. What can't be opened is never written over.
    public var waitsForUnlock: Bool { lock.withLock { !locked.isEmpty } }

    /// - Parameter backedUp: off keeps it out of the device's backups.
    public func save(_ value: some Encodable & Sendable, _ name: String, backedUp: Bool = true) {
        queue.async { [self] in
            guard !lock.withLock({ locked.contains(name) }) else { return }
            var file = folder.appending(path: name)
            do {
                try JSONEncoder().encode(value).save(to: file)
                if !backedUp { try file.keepOutOfBackups() }
            } catch { Log.line("store", "couldn't save \(name): \(error)") }
        }
    }

    public func text(_ name: String) -> String? { try? String(contentsOf: folder.appending(path: name), encoding: .utf8) }
    public func data(_ name: String) -> Data? { try? Data(contentsOf: folder.appending(path: name)) }

    /// nil removes the file.
    public func write(_ data: Data?, _ name: String) {
        queue.async { [folder] in
            let file = folder.appending(path: name)
            if let data { try? data.save(to: file) } else { try? FileManager.default.removeItem(at: file) }
        }
    }

    /// Page state and pictures of tabs that no longer exist.
    public func dropPages(keeping live: Set<TabID>) {
        guard !waitsForUnlock else { return }
        queue.async { [folder] in
            let pages = folder.appending(path: "tabs")
            for name in (try? FileManager.default.contentsOfDirectory(atPath: pages.path)) ?? [] {
                if let id = Int(name.prefix { $0 != "." }), !live.contains(id) { try? FileManager.default.removeItem(at: pages.appending(path: name)) }
            }
        }
    }

    /// Waits for pending writes (before the app is suspended).
    public func flush() { queue.sync {} }
}

extension Data {
    /// Replaced whole, and locked by the system until you've unlocked the device once after it starts.
    public func save(to file: URL) throws { try write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]) }
}

extension URL {
    mutating func keepOutOfBackups() throws {
        var v = URLResourceValues()
        v.isExcludedFromBackup = true
        try setResourceValues(v)
    }
}
