import Foundation

/// What belongs to this one phone and never syncs.
public struct DeviceSettings: Codable, Sendable, Equatable {
    public var id = Crypt.hex(Crypt.random(6))
    /// This phone's name as other devices show it; empty = the system's name for it.
    public var name = ""
    /// A search address with %s for this phone only; empty = the one in the synced settings.
    public var searchEngine = ""
    /// The sync repo as "owner/name"; nil = sync off.
    public var repo: String?
    /// Whether this phone has merged with that repo before (the first time joins instead of replacing).
    public var joined = false
    public var lastSync: Int?
    public var welcomed = false
    /// Whether you left the sidebar showing, for a "wide" and a "tall" window; empty = as the settings start it.
    public var sidebar: [String: Bool] = [:]
    /// How much of the width the first of two pages side by side gets.
    public var splitShare = 0.5
    public init() {}
}

/// Reads at launch, writes on a background queue. Each file is replaced whole, so a crash never leaves half a file.
public final class Store: Sendable {
    public let folder: URL
    private let queue = DispatchQueue(label: "valerie.store", qos: .utility)

    public init(folder: URL) {
        self.folder = folder
        try? FileManager.default.createDirectory(at: folder.appending(path: "tabs"), withIntermediateDirectories: true)
    }

    public func load<T: Decodable>(_ type: T.Type, _ name: String) -> T? {
        guard let data = try? Data(contentsOf: folder.appending(path: name)) else { return nil }
        do { return try JSONDecoder().decode(type, from: data) } catch {
            // Kept aside rather than overwritten, so nothing is lost for good.
            let aside = folder.appending(path: name + ".unreadable")
            try? FileManager.default.removeItem(at: aside)
            try? FileManager.default.moveItem(at: folder.appending(path: name), to: aside)
            Log.line("store", "couldn't read \(name), starting fresh: \(error)")
            return nil
        }
    }

    /// Like `load`, with `standard`'s values for fields an older version of the app didn't save.
    public func load<T: Codable>(_ name: String, standard: T) -> T {
        guard let data = data(name) else { return standard }
        if let saved = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let base = try? JSONSerialization.jsonObject(with: JSONEncoder().encode(standard)) as? [String: Any],
           let merged = try? JSONSerialization.data(withJSONObject: base.merging(saved) { $1 }),
           let value = try? JSONDecoder().decode(T.self, from: merged) { return value }
        return load(T.self, name) ?? standard
    }

    public func save(_ value: some Encodable & Sendable, _ name: String) {
        queue.async { [folder] in
            do { try JSONEncoder().encode(value).write(to: folder.appending(path: name), options: .atomic) } catch { Log.line("store", "couldn't save \(name): \(error)") }
        }
    }

    public func text(_ name: String) -> String? { try? String(contentsOf: folder.appending(path: name), encoding: .utf8) }
    public func data(_ name: String) -> Data? { try? Data(contentsOf: folder.appending(path: name)) }

    /// nil removes the file.
    public func write(_ data: Data?, _ name: String) {
        queue.async { [folder] in
            let file = folder.appending(path: name)
            if let data { try? data.write(to: file, options: .atomic) } else { try? FileManager.default.removeItem(at: file) }
        }
    }

    /// Page state and pictures of tabs that no longer exist.
    public func dropPages(keeping live: Set<TabID>) {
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
