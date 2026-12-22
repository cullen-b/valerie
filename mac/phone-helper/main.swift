// Carries what agents ask (ask_user) from this Mac to your iPhone and the answers back, through your own iCloud.
// It is an app of its own inside Valerie.app because macOS refuses to open an app whose iCloud permission doesn’t fit
// its profile: if that ever happens, only this stops and Valerie goes on. src/phone_asks.rs starts it and seals everything
// first, so what passes here (and lies in iCloud) can’t be read without the sync passphrase.
//
// One JSON object a line. In:  {"op":"ask","id":…,"data":base64} {"op":"withdraw","id":…}
//                         Out: {"event":"sent"|"failed"|"answer","id":…,"data":base64,"error":…}
// When the input ends (Valerie quit), everything still asked is taken back.
import CloudKit
import Foundation

/// The same names as ios/ValerieKit/Sources/ValerieUI/AgentCloud.swift.
let zone = CKRecordZone.ID(zoneName: "Agents")
let askType = "AgentAsk", field = "sealed"
func askID(_ id: String) -> CKRecord.ID { CKRecord.ID(recordName: "ask-" + id, zoneID: zone) }
func answerID(_ id: String) -> CKRecord.ID { CKRecord.ID(recordName: "answer-" + id, zoneID: zone) }

struct Line: Codable { var op: String; var id: String; var data: Data? }
struct Said: Codable { var event: String; var id: String; var data: Data?; var error: String? }

func say(_ s: Said) {
    guard var line = try? JSONEncoder().encode(s) else { return }
    line.append(10)
    try? FileHandle.standardOutput.write(contentsOf: line)
}

func words(_ e: Error) -> String {
    let e = e as NSError
    return "\(e.domain) \(e.code) \(e.localizedDescription)"
}

actor Post {
    private let db: CKDatabase
    private var open: [String: Date] = [:]
    private var hasZone = false
    private var looking = false

    init(_ db: CKDatabase) { self.db = db }

    func ask(_ id: String, _ data: Data) async {
        do {
            if !hasZone {
                _ = try await db.modifyRecordZones(saving: [CKRecordZone(zoneID: zone)], deleting: [])
                hasZone = true
            }
            let r = CKRecord(recordType: askType, recordID: askID(id))
            r[field] = data as NSData
            open[id] = Date()
            _ = try await db.save(r)
            // Withdrawn while it was on its way.
            guard open[id] != nil else { return await remove([id]) }
            say(Said(event: "sent", id: id))
            if !looking { looking = true; Task { await look() } }
        } catch {
            open[id] = nil
            say(Said(event: "failed", id: id, error: words(error)))
        }
    }

    func withdraw(_ id: String) async {
        guard open.removeValue(forKey: id) != nil else { return }
        await remove([id])
    }

    func leave() async {
        let ids = Array(open.keys)
        open = [:]
        await remove(ids)
    }

    private func remove(_ ids: [String]) async {
        guard !ids.isEmpty else { return }
        _ = try? await db.modifyRecords(saving: [], deleting: ids.flatMap { [askID($0), answerID($0)] }, atomically: false)
    }

    /// Looks for answers while something is asked: often at first, then every 15 seconds.
    private func look() async {
        while let newest = open.values.max() {
            try? await Task.sleep(for: .seconds(-newest.timeIntervalSinceNow < 600 ? 3 : 15))
            let ids = Array(open.keys)
            guard !ids.isEmpty, let found = try? await db.records(for: ids.map(answerID)) else { continue }
            for id in ids where open[id] != nil {
                guard case .success(let r)? = found[answerID(id)], let data = r[field] as? Data else { continue }
                open[id] = nil
                say(Said(event: "answer", id: id, data: data))
                await remove([id])
            }
        }
        looking = false
    }
}

setvbuf(stdout, nil, _IOLBF, 0)
signal(SIGPIPE, SIG_IGN)
let post = Post(CKContainer(identifier: "iCloud.dev.valerie.browser").privateCloudDatabase)
Task.detached {
    do {
        for try await text in FileHandle.standardInput.bytes.lines {
            guard let l = try? JSONDecoder().decode(Line.self, from: Data(text.utf8)) else { continue }
            switch l.op {
            case "ask": if let d = l.data { await post.ask(l.id, d) }
            case "withdraw": await post.withdraw(l.id)
            default: break
            }
        }
    } catch {}
    await post.leave()
    exit(0)
}
dispatchMain()
