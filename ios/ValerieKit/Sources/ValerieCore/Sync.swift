import CryptoKit
import Foundation

/// The files sync reads, by path: `config.yaml`, `sync-key.json` and everything in `devices/`.
public typealias SyncFiles = [String: Data]

/// Where synced files live. GitHub today; a CloudKit one can be added without touching the engine.
public protocol SyncBackend: Sendable {
    /// `passwords`: also the (sealed) files with other devices' logins.
    func read(passwords: Bool) async throws -> SyncFiles
    func write(_ path: String, _ data: Data, message: String) async throws
}

extension SyncBackend {
    func read() async throws -> SyncFiles { try await read(passwords: false) }
}

public enum SyncProblem: Error, Equatable, LocalizedError {
    case signedOut, notFound, readOnly, offline, busy, rateLimited, server(Int)

    public var errorDescription: String? {
        switch self {
        case .signedOut: "GitHub didn't accept this token. It may have expired, or part of it is missing. Make a new one."
        case .notFound: "This token can't open your sync repo. Make a new one, and pick the repo under “Repository access”."
        case .readOnly: "This token can read your sync repo but not save to it. Make one with “Contents: Read and write”."
        case .offline: "You're offline. Valerie syncs when you're back."
        case .busy: "Another device was syncing. Valerie tries again soon."
        case .rateLimited: "GitHub asked Valerie to slow down. It tries again later."
        case .server(let code): "GitHub had a problem (\(code)). Valerie tries again later."
        }
    }

    /// How many seconds to wait before another try by itself, longer after each failure in a row; nil when only you can fix it.
    public static func retry(after error: any Error, failures: Int) -> Double? {
        switch error as? SyncProblem {
        case .signedOut, .notFound, .readOnly: nil
        case .rateLimited: 300
        default: min(300, 15 * pow(2, Double(max(0, min(failures, 10) - 1))))
        }
    }
}

/// A folder laid out like the sync repo, for tests.
public struct FolderSyncBackend: SyncBackend {
    let folder: URL
    public init(folder: URL) { self.folder = folder }

    public func read(passwords: Bool) async throws -> SyncFiles {
        var out: SyncFiles = [:]
        for name in ["config.yaml", Crypt.keyFileName] { out[name] = try? Data(contentsOf: folder.appending(path: name)) }
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.appending(path: "devices").path)) ?? [] where passwords || !name.hasSuffix(".passwords.enc") {
            out["devices/" + name] = try? Data(contentsOf: folder.appending(path: "devices/" + name))
        }
        return out
    }

    public func write(_ path: String, _ data: Data, message: String) async throws {
        let file = folder.appending(path: path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file, options: .atomic)
    }
}

/// Secrets by service and account, as the desktop names them.
public protocol SecretStore: Sendable {
    func get(_ service: String, _ account: String) -> String?
    func set(_ service: String, _ account: String, _ value: String?, synced: Bool)
}

extension Crypt {
    public static let keyFileName = "sync-key.json"
    public static let keyService = "Valerie sync key"
}

/// What one look at the repo found.
public struct SyncReading: Sendable {
    public var config: String?
    public var keyFile: Crypt.KeyFile?
    public var key: Crypt.Key?
    public var devices: [DeviceTabs] = []
    /// The repo is encrypted and this phone doesn't have the passphrase yet.
    public var locked: Bool { keyFile != nil && key == nil }
    var mine: Data?
    /// Every device's logins by path, still sealed.
    var passwords: SyncFiles = [:]
    /// Whether those files were asked for: without it, "none" says nothing about what's there.
    public internal(set) var readPasswords = false
    /// This repo with this key, which logins only go to after you agreed to it; nil without the key.
    public func home(in repo: String) -> String? { key == nil ? nil : keyFile.map { "\(repo)\n\($0.salt)\n\($0.check)" } }
    /// Whether those files were asked for: without it, "none" says nothing about what's there.
    public internal(set) var readPasswords = false
    /// This repo with this key, which logins only go to after you agreed to it; nil without the key.
    public func home(in repo: String) -> String? { key == nil ? nil : keyFile.map { "\(repo)\n\($0.salt)\n\($0.check)" } }
    /// This phone's own file as it's there now.
    public var own: DeviceTabs? {
        mine.flatMap { m in [m, key.flatMap { try? Data(Crypt.open($0, m)) }].lazy.compactMap { $0.flatMap { try? JSONDecoder().decode(DeviceTabs.self, from: $0) } }.first }
    }
}

/// What became of a file that was ready to go up. It's only in the repo with `written` and `unchanged`.
/// `asks`: logins are saved here that never went to this repo, so they wait until you agree.
public enum Published: Sendable { case written, unchanged, withheld, asks }

/// Reads other devices' files and writes this phone's own. All of it runs off the main thread.
public actor SyncEngine {
    let backend: any SyncBackend
    private let secrets: any SecretStore
    public let deviceID: String
    private var known: Crypt.Key?

    public init(backend: any SyncBackend, secrets: any SecretStore, deviceID: String) {
        (self.backend, self.secrets, self.deviceID) = (backend, secrets, deviceID)
    }

    public func read(passwords: Bool = false) async throws -> SyncReading {
        let files = try await backend.read(passwords: passwords)
        var out = SyncReading()
        out.readPasswords = passwords
        out.config = files["config.yaml"].map { String(decoding: $0, as: UTF8.self) }
        out.keyFile = files[Crypt.keyFileName].flatMap { try? JSONDecoder().decode(Crypt.KeyFile.self, from: $0) }
        if let kf = out.keyFile { out.key = key(for: kf) }
        for (path, data) in files.sorted(by: { $0.key < $1.key }) where path.hasPrefix("devices/") {
            let name = path.dropFirst("devices/".count)
            let plain: Data?
            if name.hasSuffix(".passwords.enc") {
                out.passwords[path] = data
                continue
            } else if name.hasSuffix(".json.enc") {
                if name == "\(deviceID).json.enc" { out.mine = data; continue }
                plain = out.key.flatMap { try? Data(Crypt.open($0, data)) }
                if plain == nil, out.key != nil { Log.line("sync", "couldn't decrypt another device's tabs (written with an older passphrase?)") }
            } else if name.hasSuffix(".json") {
                if name == "\(deviceID).json" { out.mine = data; continue }
                plain = data
            } else {
                continue
            }
            guard let plain else { continue }
            do {
                var d = try JSONDecoder().decode(DeviceTabs.self, from: plain)
                // Where files are encrypted, a plain one could be anybody's who can write to the repo.
                if out.keyFile != nil, !name.hasSuffix(".enc") { (d.asks, d.answers, d.sent, d.takes_tabs) = (nil, nil, nil, nil) }
                out.devices.append(d)
            } catch {
                Log.line("sync", "another device's tabs file has a shape this version doesn't know")
            }
        }
        out.devices.sort { $0.updated > $1.updated }
        return out
    }

    private func key(for kf: Crypt.KeyFile) -> Crypt.Key? {
        if let k = known, Crypt.fits(kf, k) { return k }
        known = secrets.get(Crypt.keyService, kf.salt).flatMap(Crypt.unhex).flatMap { Crypt.fits(kf, $0) ? $0 : nil }
        return known
    }

    /// Typed once: the key then lives in iCloud Keychain, where the desktop keeps it too, or on this device only
    /// (`passwords.icloud_keychain: false`).
    public func unlock(_ kf: Crypt.KeyFile, passphrase: String, iCloud: Bool) throws {
        let key = try Crypt.unlock(kf, passphrase: passphrase)
        known = key
        secrets.set(Crypt.keyService, kf.salt, Crypt.hex(key), synced: iCloud)
    }

    /// Writes this phone's file when its tabs changed since what's in the repo (`updated` alone doesn't count).
    @discardableResult
    public func publish(_ me: DeviceTabs, after reading: SyncReading, encrypted: Bool) async throws -> Published {
        let path = "devices/\(deviceID).json", encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        func same(_ old: Data?) -> Bool {
            guard var was = old.flatMap({ try? JSONDecoder().decode(DeviceTabs.self, from: $0) }) else { return false }
            was.updated = me.updated
            return was == me
        }
        let message = "Sync from \(me.device)"
        if encrypted {
            // Without the key nothing is written: tabs never go up readable while encryption is on.
            guard let key = reading.key else { return .withheld }
            guard !same(reading.mine.flatMap { try? Data(Crypt.open(key, $0)) }) else { return .unchanged }
            try await backend.write(path + ".enc", Data(Crypt.seal(key, encoder.encode(me))), message: message)
        } else {
            guard reading.keyFile == nil else { return .withheld }
            guard !same(reading.mine) else { return .unchanged }
            try await backend.write(path, encoder.encode(me), message: message)
        }
        return .written
    }
}
