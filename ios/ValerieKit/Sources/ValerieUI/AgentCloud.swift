#if canImport(UIKit)
import CloudKit
import ValerieCore

/// Where agents' requests lie between your computer and this device.
protocol AgentPost: Sendable {
    /// Every request there, still sealed, by its ID.
    func asks() async throws -> [String: Data]
    func answer(_ id: String, _ sealed: Data) async throws
    func drop(_ id: String) async
    /// Have a notification sent for each new one.
    func subscribe() async throws
}

/// Your own iCloud, which only your devices reach. The names are those of mac/phone-helper/main.swift.
struct CloudAgentPost: AgentPost {
    private static let zone = CKRecordZone.ID(zoneName: "Agents"), askType = "AgentAsk", answerType = "AgentAnswer", field = "sealed"
    private var db: CKDatabase { CKContainer(identifier: "iCloud.dev.valerie.browser").privateCloudDatabase }
    private func record(_ name: String) -> CKRecord.ID { CKRecord.ID(recordName: name, zoneID: Self.zone) }

    func asks() async throws -> [String: Data] {
        var out: [String: Data] = [:], left: [CKRecord.ID] = [], since: CKServerChangeToken?
        do {
            while true {
                let page = try await db.recordZoneChanges(inZoneWith: Self.zone, since: since)
                for case .success(let m) in page.modificationResultsByID.values {
                    let name = m.record.recordID.recordName
                    if name.hasPrefix("ask-") {
                        out[String(name.dropFirst(4))] = m.record[Self.field] as? Data
                    } else if m.record.modificationDate.map({ $0.timeIntervalSinceNow < -600 }) == true {
                        // An answer nobody fetched: its computer went away first.
                        left.append(m.record.recordID)
                    }
                }
                since = page.changeToken
                if !page.moreComing { break }
            }
        } catch let e as CKError where e.code == .zoneNotFound || e.code == .userDeletedZone {
            return [:]
        }
        if !left.isEmpty { _ = try? await db.modifyRecords(saving: [], deleting: left, atomically: false) }
        return out
    }

    func answer(_ id: String, _ sealed: Data) async throws {
        let r = CKRecord(recordType: Self.answerType, recordID: record("answer-" + id))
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
    func asks() async throws -> [String: Data] {
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix("ask-") }
        return Dictionary(uniqueKeysWithValues: names.compactMap { n in (try? Data(contentsOf: folder.appending(path: n))).map { (String(n.dropFirst(4)), $0) } })
    }
    func answer(_ id: String, _ sealed: Data) async throws { try sealed.write(to: folder.appending(path: "answer-" + id), options: .atomic) }
    func drop(_ id: String) async { try? FileManager.default.removeItem(at: folder.appending(path: "ask-" + id)) }
    func subscribe() async throws {}
}
#endif
#endif
