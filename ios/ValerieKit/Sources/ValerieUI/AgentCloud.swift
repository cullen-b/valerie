#if canImport(UIKit)
import CloudKit
import ValerieCore

/// Where agents' requests lie between your computer and this device.
protocol AgentPost: Sendable {
    /// Every request there, still sealed, by its ID.
    func look() async throws -> AgentPile
    func answer(_ id: String, _ sealed: Data) async throws
    func drop(_ id: String) async
    /// Have a notification sent for each new one.
    func subscribe() async throws
    /// Anything else by its whole name: which tab you watch, and its picture.
    func put(_ name: String, _ sealed: Data) async throws
    func get(_ name: String) async -> Data?
    func remove(_ name: String) async
}

/// What lies there, by its ID: what waits for you, and what goes on without you.
nonisolated struct AgentPile: Sendable { var asks: [String: Data] = [:], work: [String: Data] = [:] }

/// Your own iCloud, which only your devices reach. The names are those of mac/phone-helper/main.swift.
struct CloudAgentPost: AgentPost {
    private static let zone = CKRecordZone.ID(zoneName: "Agents"), askType = "AgentAsk", answerType = "AgentAnswer", field = "sealed"
    private var db: CKDatabase { CKContainer(identifier: "iCloud.dev.valerie.browser").privateCloudDatabase }
    private func record(_ name: String) -> CKRecord.ID { CKRecord.ID(recordName: name, zoneID: Self.zone) }

    func look() async throws -> AgentPile {
        var out = AgentPile(), left: [CKRecord.ID] = [], since: CKServerChangeToken?
        do {
            while true {
                let page = try await db.recordZoneChanges(inZoneWith: Self.zone, since: since)
                for case .success(let m) in page.modificationResultsByID.values {
                    let name = m.record.recordID.recordName
                    if name.hasPrefix("ask-") {
                        out.asks[String(name.dropFirst(4))] = m.record[Self.field] as? Data
                    } else if m.record.modificationDate.map({ $0.timeIntervalSinceNow < -600 }) == true {
                        // An answer nobody fetched, or work that nobody tells of any more: its computer went away.
                        left.append(m.record.recordID)
                    } else if name.hasPrefix("work-") {
                        out.work[String(name.dropFirst(5))] = m.record[Self.field] as? Data
                    }
                }
                since = page.changeToken
                if !page.moreComing { break }
            }
        } catch let e as CKError where e.code == .zoneNotFound || e.code == .userDeletedZone {
            return AgentPile()
        }
        if !left.isEmpty { _ = try? await db.modifyRecords(saving: [], deleting: left, atomically: false) }
        return out
    }

    func answer(_ id: String, _ sealed: Data) async throws { try await put("answer-" + id, sealed) }

    func get(_ name: String) async -> Data? { (try? await db.record(for: record(name)))?[Self.field] as? Data }

    func remove(_ name: String) async { _ = try? await db.deleteRecord(withID: record(name)) }

    func put(_ name: String, _ sealed: Data) async throws {
        let r = CKRecord(recordType: Self.answerType, recordID: record(name))
        r[Self.field] = sealed as NSData
        // Another device of yours may have been first.
        let saved = try await db.modifyRecords(saving: [r], deleting: [], savePolicy: .allKeys)
        for case .failure(let e) in saved.saveResults.values { throw e }
    }

    func drop(_ id: String) async { _ = try? await db.deleteRecord(withID: record("ask-" + id)) }

    func subscribe() async throws {
        _ = try await db.modifyRecordZones(saving: [CKRecordZone(zoneID: Self.zone)], deleting: [])
        let s = CKQuerySubscription(recordType: Self.askType, predicate: NSPredicate(value: true), subscriptionID: "agent-asks", options: .firesOnRecordCreation)
        s.zoneID = Self.zone
        let i = CKSubscription.NotificationInfo()
        // Apple can read these words, so what the agent wrote isn't in them.
        (i.title, i.alertBody, i.soundName) = (String(localized: "An agent needs you"), String(localized: "Tap to see what for."), "default")
        s.notificationInfo = i
        let saved = try await db.modifySubscriptions(saving: [s], deleting: [])
        for case .failure(let e) in saved.saveResults.values { throw e }
    }
}

#if DEBUG
/// A plain folder instead, for test runs: `ask-<id>` and `answer-<id>`.
struct FolderAgentPost: AgentPost {
    var folder: URL
    func look() async throws -> AgentPile {
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        func all(_ start: String) -> [String: Data] {
            Dictionary(uniqueKeysWithValues: names.filter { $0.hasPrefix(start) }.compactMap { n in (try? Data(contentsOf: folder.appending(path: n))).map { (String(n.dropFirst(start.count)), $0) } })
        }
        return AgentPile(asks: all("ask-"), work: all("work-"))
    }
    func answer(_ id: String, _ sealed: Data) async throws { try await put("answer-" + id, sealed) }
    func put(_ name: String, _ sealed: Data) async throws { try sealed.write(to: folder.appending(path: name), options: .atomic) }
    func get(_ name: String) async -> Data? { try? Data(contentsOf: folder.appending(path: name)) }
    func remove(_ name: String) async { try? FileManager.default.removeItem(at: folder.appending(path: name)) }
    func drop(_ id: String) async { try? FileManager.default.removeItem(at: folder.appending(path: "ask-" + id)) }
    func subscribe() async throws {}
}
#endif
#endif
