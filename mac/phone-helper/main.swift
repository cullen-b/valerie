// Carries what agents ask (ask_user) from this Mac to your iPhone and the answers back, through your own iCloud.
// It is an app of its own inside Valerie.app because macOS refuses to open an app whose iCloud permission doesn’t fit
// its profile: if that ever happens, only this stops and Valerie goes on. src/phone_asks.rs starts it and seals everything
// first, so what passes here (and lies in iCloud) can’t be read without the sync passphrase.
//
// One JSON object a line. In:  {"op":"ask","id":…,"data":base64} {"op":"withdraw","id":…}
//                              {"op":"put","id":name,"data":base64} {"op":"remove","id":name}   (work-… and picture-…)
//                         Out: {"event":"sent"|"failed"|"answer","id":…,"data":base64,"error":…}
//                              {"event":"watch","id":…,"data":base64}   while the phone watches a tab of work-…
//                              {"event":"unsaved","id":name,"error":…}
// When the input ends (Valerie quit), everything still asked is taken back.
//
// Sync through iCloud goes through here too, in a process of its own (src/cloud_icloud.rs): lines that start with "sync-", with
// ios/ValerieKit/Sources/ValerieCore/CloudFiles.swift behind them, which is compiled into this app. Those files have a zone of
// their own that nothing in this file touches, so what's taken back when the input ends is never one of them.
import CloudKit
import Foundation

/// The same names as ios/ValerieKit/Sources/ValerieUI/AgentCloud.swift.
let zone = CKRecordZone.ID(zoneName: "Agents")
// Work and pictures are of the answers' type: a new request makes iCloud send a notification, and these mustn't.
let askType = "AgentAsk", quietType = "AgentAnswer", field = "sealed"
func askID(_ id: String) -> CKRecord.ID { CKRecord.ID(recordName: "ask-" + id, zoneID: zone) }
func named(_ name: String) -> CKRecord.ID { CKRecord.ID(recordName: name, zoneID: zone) }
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
    private var kept: Set<String> = []
    private var saving: Set<String> = []
    private var watched = false

    init(_ db: CKDatabase) { self.db = db }

    private func makeZone() async throws {
        guard !hasZone else { return }
        _ = try await db.modifyRecordZones(saving: [CKRecordZone(zoneID: zone)], deleting: [])
        hasZone = true
    }

    /// Overwrites what's there by that name. One that comes while the last is still on its way is left out: another follows soon.
    func put(_ name: String, _ data: Data) async {
        guard saving.insert(name).inserted else { return }
        defer { saving.remove(name) }
        kept.insert(name)
        do {
            try await makeZone()
            let r = CKRecord(recordType: quietType, recordID: named(name))
            r[field] = data as NSData
            let saved = try await db.modifyRecords(saving: [r], deleting: [], savePolicy: .allKeys)
            for case .failure(let e) in saved.saveResults.values { throw e }
        } catch { return say(Said(event: "unsaved", id: name, error: words(error))) }
        // Removed while it was on its way.
        guard kept.contains(name) else { return await drop([name]) }
        if name.hasPrefix("work-"), !watched { watched = true; Task { await watch(String(name.dropFirst(5))) } }
    }

    func remove(_ name: String) async {
        if kept.remove(name) != nil { await drop([name]) }
    }

    private func drop(_ names: [String]) async {
        guard !names.isEmpty else { return }
        _ = try? await db.modifyRecords(saving: [], deleting: names.map(named), atomically: false)
    }

    /// While agents work, looks whether the phone has one of their tabs open: often once it does.
    private func watch(_ id: String) async {
        var close = false
        while kept.contains("work-" + id) {
            try? await Task.sleep(for: .seconds(close ? 2 : 6))
            guard let found = try? await db.records(for: [named("watch-" + id)]), case .success(let r)? = found[named("watch-" + id)],
                  let data = r[field] as? Data, r.modificationDate.map({ $0.timeIntervalSinceNow > -40 }) == true else {
                if close { close = false; await remove("picture-" + id) }
                continue
            }
            close = true
            say(Said(event: "watch", id: id, data: data))
        }
        watched = false
    }

    func ask(_ id: String, _ data: Data) async {
        do {
            try await makeZone()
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
        let names = Array(kept)
        (open, kept) = ([:], [])
        await remove(ids)
        await drop(names)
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
// Tests that use a real account name another zone, and take it away at the end.
let syncZone = ProcessInfo.processInfo.environment["VALERIE_SYNC_ZONE"] ?? "Sync"
let sync = CloudLines(CloudFiles(ICloudShelf(zone: syncZone) { try? FileHandle.standardOutput.write(contentsOf: CloudLines<ICloudShelf>.busy + [10]) }))
if CommandLine.arguments.contains("--forget-test-zone") {
    guard syncZone != "Sync" else { print("name a test zone in VALERIE_SYNC_ZONE"); exit(1) }
    Task.detached {
        do { try await ICloudShelf(zone: syncZone).forget(); print("forgot \(syncZone)"); exit(0) } catch { print("\(error)"); exit(1) }
    }
    dispatchMain()
}
let post = Post(CKContainer(identifier: "iCloud.dev.valerie.browser").privateCloudDatabase)
Task.detached {
    do {
        for try await text in FileHandle.standardInput.bytes.lines {
            if let said = await sync.answer(Data(text.utf8)) {
                try? FileHandle.standardOutput.write(contentsOf: said + [10])
                continue
            }
            guard let l = try? JSONDecoder().decode(Line.self, from: Data(text.utf8)) else { continue }
            switch l.op {
            case "ask": if let d = l.data { await post.ask(l.id, d) }
            case "withdraw": await post.withdraw(l.id)
            // Not waited for: a request mustn't stand behind a picture.
            case "put": if let d = l.data { Task { await post.put(l.id, d) } }
            case "remove": await post.remove(l.id)
            default: break
            }
        }
    } catch {}
    await post.leave()
    exit(0)
}
dispatchMain()
