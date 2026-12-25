import CloudKit
import CryptoKit
import Foundation

// How synced files lie in iCloud. The iPhone and the Mac's helper (mac/phone-helper, which src/cloud_icloud.rs talks to) both
// compile this file, so there's one description of it and one piece of code. It uses nothing else of ValerieCore.
//
// They're in the private database, in a zone of their own ("Sync"). Every record is of the type `AgentAnswer` with the one field
// `sealed`, because Apple's production database knows that type already; agents' requests are in another zone.
//
//   index            JSON: {"format":1,"id":random,"files":{path:{"version":…,"record":name,"parts":n}}}
//   f-<random>-<n>   part n of one file's bytes, which are those of the same file in the GitHub repo
//
// A record holds 1 MB at most, so files are cut into parts, and one request can't carry a large change. So a change uploads its
// parts first, under names nobody has used, and then replaces the index if it's still the one it was made from. Until that
// moment nobody sees any of it, and of two devices only one can be first. After it, the parts that no file needs are deleted.
// `version` is a digest of the bytes. `id` is made with the first index: a wiped zone that's filled again has another one.

public enum CloudTrouble: Error, Equatable, Sendable {
    case signedOut, restricted, full, offline, busy, newer, tooMany, other(String)

    /// As the helper says it to Valerie.
    public var code: String {
        switch self {
        case .signedOut: "signed-out"
        case .restricted: "restricted"
        case .full: "full"
        case .offline: "offline"
        case .busy: "busy"
        case .newer: "newer"
        case .tooMany: "too-many"
        case .other: "other"
        }
    }
}

public struct CloudIndex: Codable, Equatable, Sendable {
    public struct File: Codable, Equatable, Sendable { var version: String, record: String, parts: Int }
    var format = 1
    var id: String
    var files: [String: File] = [:]
}

/// Records by name, in one zone of one account.
public protocol CloudShelf: Sendable {
    associatedtype Tag: Sendable
    func account() async throws -> String
    /// nil when there's none, or no zone.
    func index() async throws -> (data: Data, tag: Tag)?
    /// Only if it's still the one with this tag (nil: if there's none). Gives the new tag, or nil when somebody was faster.
    func replaceIndex(_ data: Data, tag: Tag?) async throws -> Tag?
    /// Those that are gone are left out.
    func read(_ names: [String]) async throws -> [String: Data]
    /// False: the zone went away.
    func add(_ records: [(name: String, data: Data)], newZone: Bool) async throws -> Bool
    func remove(_ names: [String]) async
    /// Parts that were saved over a day before the newest record.
    func oldParts() async -> [String]
}

/// Files in a cloud, all or nothing.
public actor CloudFiles<Shelf: CloudShelf> {
    public struct Look: Equatable, Sendable { public var place: String, files: [String: String] }

    private let shelf: Shelf
    private let part: Int
    private let random: @Sendable () -> String
    private var seen: (index: CloudIndex, tag: Shelf.Tag)?
    private var account = ""
    private var swept = false
    private let now: @Sendable () -> Date

    public init(_ shelf: Shelf, part: Int = 700_000, random: @escaping @Sendable () -> String = { UUID().uuidString.lowercased() }, now: @escaping @Sendable () -> Date = { Date() }) {
        (self.shelf, self.part, self.random, self.now) = (shelf, part, random, now)
    }

    public static func version(_ data: Data) -> String { SHA256.hash(data: data).prefix(16).map { String(format: "%02x", $0) }.joined() }

    private var looked: Look { Look(place: account + "/" + (seen?.index.id ?? ""), files: seen?.index.files.mapValues(\.version) ?? [:]) }

    public func look() async throws -> Look {
        account = try await shelf.account()
        seen = nil
        if let (data, tag) = try await shelf.index() {
            // One that can't be read must never count as an empty cloud.
            guard let i = try? JSONDecoder().decode(CloudIndex.self, from: data), i.format == 1 else { throw CloudTrouble.newer }
            seen = (i, tag)
        }
        return looked
    }

    /// The files as they were at the last look, with their versions. One whose parts are gone is left out: look again.
    public func get(_ paths: [String]) async throws -> [String: (version: String, data: Data)] {
        var out: [String: (version: String, data: Data)] = [:]
        let files = paths.compactMap { p in seen?.index.files[p].map { (p, $0) } }
        let parts = try await shelf.read(files.flatMap { Self.names($0.1) })
        for (path, f) in files {
            let found = Self.names(f).compactMap { parts[$0] }
            guard found.count == f.parts else { continue }
            let data = found.reduce(into: Data()) { $0.append($1) }
            guard Self.version(data) == f.version else { throw CloudTrouble.other("a file came back damaged") }
            out[path] = (f.version, data)
        }
        return out
    }

    /// Writes and deletes (nil) all of these, or nothing (nil) when the cloud isn't as at the last look any more.
    public func put(_ changes: [String: Data?]) async throws -> Look? {
        var index = seen?.index ?? CloudIndex(id: random()), new: [(name: String, data: Data)] = [], old: [String] = []
        for (path, data) in changes.sorted(by: { $0.key < $1.key }) {
            if let f = index.files.removeValue(forKey: path) { old += Self.names(f) }
            guard let data else { continue }
            let f = CloudIndex.File(version: Self.version(data), record: "f-" + random(), parts: max(1, (data.count + part - 1) / part))
            for (n, name) in Self.names(f).enumerated() { new.append((name, data.dropFirst(n * part).prefix(part))) }
            index.files[path] = f
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(index)
        guard data.count < 950_000 else { throw CloudTrouble.tooMany }
        // First, so that it also happens when no change ever gets through.
        await sweep()
        let start = now()
        do { guard try await shelf.add(new, newZone: seen == nil) else { return nil } } catch {
            // No index names these.
            await shelf.remove(new.map(\.name))
            throw error
        }
        // This device slept meanwhile, so others may take the new parts for old ones that nobody needs.
        guard now().timeIntervalSince(start) < 43200 else {
            await shelf.remove(new.map(\.name))
            return nil
        }
        // When this throws, the index may be saved all the same or still be on its way, so the new parts stay: `sweep` takes them
        // away once they're old and no index names them.
        if let tag = try await shelf.replaceIndex(data, tag: seen?.tag) {
            seen = (index, tag)
        } else {
            // Refused, but maybe because it was sent twice and the first one was taken.
            guard let now = try await shelf.index() else { return nil }
            guard now.data == data else {
                if let used = try? JSONDecoder().decode(CloudIndex.self, from: now.data) {
                    let names = Set(used.files.values.flatMap(Self.names))
                    await shelf.remove(new.map(\.name).filter { !names.contains($0) })
                }
                return nil
            }
            seen = (index, now.tag)
        }
        await shelf.remove(old)
        return looked
    }

    /// One file whatever else happens there, or (`first`) only if there's none by that name. False: there was.
    public func write(_ path: String, _ data: Data, first: Bool = false) async throws -> Bool {
        for _ in 0..<6 {
            let now = try await look()
            if first, now.files[path] != nil { return false }
            if try await put([path: data]) != nil { return true }
        }
        throw CloudTrouble.busy
    }

    /// Parts that a device left behind when it was stopped halfway.
    private func sweep() async {
        guard !swept, seen != nil else { return }
        swept = true
        let old = await shelf.oldParts()
        // The index as it is by now: one that another device saved since the look may need them.
        guard !old.isEmpty, let now = try? await shelf.index(), let index = try? JSONDecoder().decode(CloudIndex.self, from: now.data) else { return }
        let used = Set(index.files.values.flatMap(Self.names))
        await shelf.remove(old.filter { !used.contains($0) })
    }

    private static func names(_ f: CloudIndex.File) -> [String] { (0..<max(0, f.parts)).map { "\(f.record)-\($0)" } }
}

/// The helper's side of the talk with src/cloud_icloud.rs, one JSON object a line.
public struct CloudLines<Shelf: CloudShelf>: Sendable {
    private struct Asked: Decodable { var op: String, paths: [String]?, files: [String: Data?]? }
    private struct Found: Encodable { var version: String, data: Data }
    private struct Said: Encodable {
        var event = "sync"
        var place: String?, files: [String: String]?, data: [String: Found]?, moved: Bool?, error: String?, words: String?
    }
    let files: CloudFiles<Shelf>
    public init(_ files: CloudFiles<Shelf>) { self.files = files }

    /// Said each time iCloud took or gave something, so that a long sync isn't taken for one that hangs.
    public static var busy: Data { Data(#"{"event":"sync-busy"}"#.utf8) }

    /// nil: the line isn't about sync.
    public func answer(_ line: Data) async -> Data? {
        guard let a = try? JSONDecoder().decode(Asked.self, from: line), a.op.hasPrefix("sync-") else { return nil }
        var s = Said()
        do {
            switch a.op {
            case "sync-look": (s.place, s.files) = { ($0.place, $0.files) }(try await files.look())
            case "sync-get": s.data = try await files.get(a.paths ?? []).mapValues { Found(version: $0.version, data: $0.data) }
            case "sync-put":
                if let look = try await files.put(a.files ?? [:]) { (s.place, s.files) = (look.place, look.files) } else { s.moved = true }
            default: throw CloudTrouble.other("unknown: \(a.op)")
            }
        } catch {
            let t = error as? CloudTrouble ?? .other("\(error)")
            s = Said(error: t.code, words: "\(t)")
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try? encoder.encode(s)
    }
}

/// iCloud itself.
public struct ICloudShelf: CloudShelf {
    public static let containerID = "iCloud.dev.valerie.browser"
    private static let type = "AgentAnswer", field = "sealed", indexName = "index"
    private let zone: CKRecordZone.ID
    private let progress: @Sendable () -> Void

    /// `progress` runs after each request that worked.
    public init(zone: String = "Sync", progress: @escaping @Sendable () -> Void = {}) { (self.zone, self.progress) = (CKRecordZone.ID(zoneName: zone), progress) }

    private var container: CKContainer { CKContainer(identifier: Self.containerID) }
    private func id(_ name: String) -> CKRecord.ID { CKRecord.ID(recordName: name, zoneID: zone) }

    /// Somebody may be waiting, and without this a request waits for a connection for days.
    private func run<R: Sendable>(_ work: @Sendable (CKDatabase) async throws -> R) async throws -> R {
        let c = CKOperation.Configuration()
        (c.qualityOfService, c.timeoutIntervalForRequest, c.timeoutIntervalForResource) = (.userInitiated, 30, 120)
        var tries = 0
        while true {
            do {
                let out = try await container.privateCloudDatabase.configuredWith(configuration: c) { try await work($0) }
                progress()
                return out
            } catch {
                // iCloud says how long to wait. When that's long, the next sync is the next try.
                tries += 1
                guard tries < 4, let wait = (error as? CKError)?.retryAfterSeconds, wait <= 60 else { throw Self.trouble(error) }
                try await Task.sleep(for: .seconds(wait))
            }
        }
    }

    private static func code(_ e: any Error) -> CKError.Code? { (e as? CKError)?.code }

    private static func trouble(_ e: any Error) -> any Error {
        guard let e = e as? CKError else { return e is CloudTrouble || e is CancellationError ? e : CloudTrouble.other("\((e as NSError).domain) \((e as NSError).code)") }
        switch e.code {
        case .notAuthenticated, .accountTemporarilyUnavailable: return CloudTrouble.signedOut
        case .managedAccountRestricted: return CloudTrouble.restricted
        case .quotaExceeded: return CloudTrouble.full
        case .networkUnavailable, .networkFailure: return CloudTrouble.offline
        case .requestRateLimited, .serviceUnavailable, .zoneBusy: return CloudTrouble.busy
        default: return CloudTrouble.other("CKError \(e.code.rawValue) \(e.localizedDescription)")
        }
    }

    public static func status() async -> CloudTrouble? {
        do {
            switch try await CKContainer(identifier: containerID).accountStatus() {
            case .available: return nil
            case .restricted: return .restricted
            case .noAccount, .temporarilyUnavailable: return .signedOut
            case .couldNotDetermine: return .offline
            @unknown default: return .other("account status")
            }
        } catch { return trouble(error) as? CloudTrouble ?? .other("account status") }
    }

    public func account() async throws -> String {
        if let t = await Self.status() { throw t }
        do { return try await container.userRecordID().recordName } catch { throw Self.trouble(error) }
    }

    private static let gone: Set<CKError.Code> = [.unknownItem, .zoneNotFound, .userDeletedZone]

    public func index() async throws -> (data: Data, tag: CKRecord)? {
        try await run { db in
            do {
                let r = try await db.record(for: id(Self.indexName))
                guard let data = r[Self.field] as? Data else { throw CloudTrouble.newer }
                return (data, r)
            } catch let e as CKError where Self.gone.contains(e.code) { return nil }
        }
    }

    public func replaceIndex(_ data: Data, tag: CKRecord?) async throws -> CKRecord? {
        let r = tag?.copy() as? CKRecord ?? CKRecord(recordType: Self.type, recordID: id(Self.indexName))
        r[Self.field] = data as NSData
        return try await run { db in
            do {
                let saved = try await db.modifyRecords(saving: [r], deleting: [], savePolicy: .ifServerRecordUnchanged)
                return try saved.saveResults[r.recordID]?.get()
            } catch let e as CKError where e.code == .serverRecordChanged || Self.gone.contains(e.code) { return nil }
        }
    }

    public func read(_ names: [String]) async throws -> [String: Data] {
        var out: [String: Data] = [:]
        // An answer has a limit too, and nobody knows a part's size before it's here.
        for start in stride(from: 0, to: names.count, by: 20) {
            let some = names[start..<min(start + 20, names.count)].map(id)
            let found = try await run { try await fetch(some, $0) }
            for (name, data) in found { out[name] = data }
        }
        return out
    }

    private func fetch(_ ids: [CKRecord.ID], _ db: CKDatabase) async throws -> [String: Data] {
        do {
            var out: [String: Data] = [:]
            for (id, r) in try await db.records(for: ids) {
                do { out[id.recordName] = try r.get()[Self.field] as? Data } catch let e as CKError where Self.gone.contains(e.code) {}
            }
            return out
        } catch let e as CKError where e.code == .limitExceeded && ids.count > 1 {
            let half = ids.count / 2
            return try await fetch(Array(ids[..<half]), db).merging(try await fetch(Array(ids[half...]), db)) { a, _ in a }
        }
    }

    public func add(_ records: [(name: String, data: Data)], newZone: Bool) async throws -> Bool {
        if newZone { _ = try await run { try await $0.modifyRecordZones(saving: [CKRecordZone(zoneID: zone)], deleting: []).saveResults[zone]?.get() } }
        // One request takes about 2 MB and 400 records.
        var batch: [CKRecord] = [], size = 0
        for (i, (name, data)) in records.enumerated() {
            let r = CKRecord(recordType: Self.type, recordID: id(name))
            r[Self.field] = Data(data) as NSData
            batch.append(r)
            size += data.count + 500
            guard i == records.count - 1 || batch.count == 200 || size + records[i + 1].data.count > 1_500_000 else { continue }
            let now = batch
            guard try await run({ try await save(now, $0) }) else { return false }
            (batch, size) = ([], 0)
        }
        return true
    }

    private func save(_ records: [CKRecord], _ db: CKDatabase) async throws -> Bool {
        do {
            let saved = try await db.modifyRecords(saving: records, deleting: [], savePolicy: .allKeys)
            let failed = saved.saveResults.values.compactMap { r -> (any Error)? in if case .failure(let e) = r { e } else { nil } }
            // The others fail along with the one that has a reason.
            if let e = failed.first(where: { Self.code($0) != .batchRequestFailed }) ?? failed.first { throw e }
            return true
        } catch let e as CKError where e.code == .zoneNotFound || e.code == .userDeletedZone {
            return false
        } catch let e as CKError where e.code == .limitExceeded && records.count > 1 {
            let half = records.count / 2
            guard try await save(Array(records[..<half]), db) else { return false }
            return try await save(Array(records[half...]), db)
        }
    }

    public func remove(_ names: [String]) async {
        for start in stride(from: 0, to: names.count, by: 200) {
            let some = names[start..<min(start + 200, names.count)].map(id)
            _ = try? await run { try await $0.modifyRecords(saving: [], deleting: some, atomically: false).deleteResults.count }
        }
    }

    public func oldParts() async -> [String] {
        let dates: [String: Date]? = try? await run { db in
            var out: [String: Date] = [:], since: CKServerChangeToken?
            while true {
                let page = try await db.recordZoneChanges(inZoneWith: zone, since: since, desiredKeys: [])
                for (id, r) in page.modificationResultsByID { if case .success(let m) = r { out[id.recordName] = m.record.modificationDate } }
                since = page.changeToken
                if !page.moreComing { return out }
            }
        }
        // By iCloud's own clock: this device's may be wrong.
        guard let dates, let newest = dates.values.max() else { return [] }
        return dates.filter { $0.key.hasPrefix("f-") && $0.value < newest.addingTimeInterval(-86400) }.map(\.key)
    }

    /// Takes the whole zone away, for tests. Never the one that people sync with.
    public func forget() async throws {
        guard zone.zoneName != "Sync" else { throw CloudTrouble.other("this zone holds somebody's files") }
        _ = try await run { try await $0.modifyRecordZones(saving: [], deleting: [zone]).deleteResults.count }
    }
}
