import Foundation

// Sync through iCloud on the phone. How the files lie there is in CloudFiles.swift, which the Mac's helper uses too.

extension CloudTrouble: LocalizedError, SyncTrouble {
    public var errorDescription: String? {
        switch self {
        case .signedOut: String(localized: "This device isn’t signed in to iCloud. Sign in at the top of the Settings app and turn on iCloud Drive there. Everything here is kept.")
        case .restricted: String(localized: "iCloud isn’t allowed on this device, by Screen Time or by whoever manages it.")
        case .full: String(localized: "Your iCloud storage is full, so Valerie can’t save there. Free some space and try again.")
        case .offline: String(localized: "You’re offline. Valerie syncs when you’re back.")
        case .busy: String(localized: "iCloud is busy, or another device was syncing. Valerie tries again soon.")
        case .newer: String(localized: "A newer Valerie wrote what’s in iCloud. Update Valerie here to go on syncing.")
        case .tooMany: String(localized: "There are more files in Valerie’s settings folder than iCloud sync can hold. Take some out on a computer, for example a plugin you don’t use.")
        case .other: String(localized: "iCloud had a problem. Valerie tries again later.")
        }
    }

    public var needsYou: Bool { [.signedOut, .restricted, .full, .newer, .tooMany].contains(self) }
}

/// Sync through the private part of your own iCloud. Only files that changed are downloaded.
public actor ICloudSyncBackend<Shelf: CloudShelf>: SyncBackend {
    private let files: CloudFiles<Shelf>
    private let cache: URL
    /// Files with logins by version. They're sealed, and still never saved outside the Keychain.
    private var logins: [String: Data] = [:]
    /// The account and the index's own ID: a wiped zone that was filled again is another place.
    public private(set) var place: String?

    public init(_ files: CloudFiles<Shelf>, cache: URL) {
        (self.files, self.cache) = (files, cache)
        try? FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        var folder = cache
        try? folder.keepOutOfBackups()
    }

    public func read(passwords: Bool) async throws -> SyncFiles {
        for _ in 0..<3 {
            let look = try await files.look()
            place = "icloud/" + look.place
            let wanted = look.files.filter { SyncPaths.reads($0.key, passwords: passwords) }
            var out: SyncFiles = [:]
            for (path, version) in wanted { out[path] = kept(version) }
            for (path, f) in try await files.get(wanted.keys.filter { out[$0] == nil }) {
                out[path] = f.data
                if SyncPaths.isSecret(path) { logins[f.version] = f.data } else { try? f.data.save(to: cache.appending(path: f.version)) }
            }
            // Another device replaced one of them since the look, and its parts are gone.
            guard out.count == wanted.count else { continue }
            let versions = Set(wanted.values)
            logins = logins.filter { versions.contains($0.key) }
            for name in (try? FileManager.default.contentsOfDirectory(atPath: cache.path)) ?? [] where !versions.contains(name) {
                try? FileManager.default.removeItem(at: cache.appending(path: name))
            }
            return out
        }
        throw CloudTrouble.busy
    }

    /// A version is a digest of the bytes, so a copy is right or it isn't one.
    private func kept(_ version: String) -> Data? {
        if let d = logins[version] { return d }
        guard version.wholeMatch(of: /[0-9a-f]{32}/) != nil, let d = try? Data(contentsOf: cache.appending(path: version)) else { return nil }
        return CloudFiles<Shelf>.version(d) == version ? d : nil
    }

    public func write(_ path: String, _ data: Data, message: String) async throws {
        guard try await files.write(path, data, first: path == Crypt.keyFileName) else { throw CloudTrouble.busy }
    }
}
