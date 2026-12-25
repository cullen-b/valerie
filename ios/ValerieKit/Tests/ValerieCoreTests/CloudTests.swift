import Foundation
import Testing
@testable import ValerieCore

/// A zone in memory that several devices share.
actor MemoryShelf: CloudShelf {
    var records: [String: Data] = [:]
    var top: (data: Data, tag: Int)?
    var clock = 0
    var trouble: CloudTrouble?
    var stopsBeforeIndex = false
    /// Saves the next index and then says that it didn't: true for a broken line, false for a refusal.
    var losesAnswer: Bool?
    var faster: (@Sendable (MemoryShelf) async -> Void)?
    /// The next add stops after this many parts.
    var addsOnly: Int?
    var zoneGone = false
    var indexFails = false
    /// Runs between an index that was taken and the answer that says it wasn't.
    var afterwards: (@Sendable (MemoryShelf) async -> Void)?

    func then(_ afterwards: @escaping @Sendable (MemoryShelf) async -> Void) { self.afterwards = afterwards }
    func set(addsOnly: Int) { self.addsOnly = addsOnly }
    func set(zoneGone: Bool) { self.zoneGone = zoneGone }
    func set(indexFails: Bool) { self.indexFails = indexFails }
    func set(trouble: CloudTrouble?) { self.trouble = trouble }
    func set(stopsBeforeIndex: Bool) { self.stopsBeforeIndex = stopsBeforeIndex }
    func set(losesAnswer: Bool) { self.losesAnswer = losesAnswer }
    func set(faster: @escaping @Sendable (MemoryShelf) async -> Void) { self.faster = faster }
    func lose(_ start: String) { records = records.filter { !$0.key.hasPrefix(start) } }
    func wipe() { (records, top) = ([:], nil) }
    func garble() { top?.data = Data("{}".utf8) }
    func put(old: String) { records[old] = Data() }

    func account() throws -> String {
        if let trouble { throw trouble }
        return "me"
    }
    func index() throws -> (data: Data, tag: Int)? {
        if indexFails { throw CloudTrouble.offline }
        return top
    }
    func replaceIndex(_ data: Data, tag: Int?) async throws -> Int? {
        if let f = faster {
            faster = nil
            await f(self)
        }
        if stopsBeforeIndex { throw CloudTrouble.offline }
        guard top?.tag == tag else { return nil }
        clock += 1
        top = (data, clock)
        if let broken = losesAnswer {
            losesAnswer = nil
            if broken { throw CloudTrouble.offline }
            if let f = afterwards {
                afterwards = nil
                await f(self)
            }
            return nil
        }
        return clock
    }
    func read(_ names: [String]) -> [String: Data] { records.filter { names.contains($0.key) } }
    func add(_ new: [(name: String, data: Data)], newZone: Bool) throws -> Bool {
        if zoneGone { return false }
        for (n, (name, data)) in new.enumerated() {
            if n == addsOnly {
                addsOnly = nil
                throw CloudTrouble.full
            }
            #expect(records[name] == nil && data.count <= 10, "a name is used once")
            records[name] = Data(data)
        }
        return true
    }
    func remove(_ names: [String]) { for n in names { records[n] = nil } }
    func oldParts() -> [String] { records.keys.filter { !$0.hasPrefix("f-new") } }
}

struct CloudTests {
    private func files(_ s: MemoryShelf) -> CloudFiles<MemoryShelf> { CloudFiles(s, part: 10) }
    private func d(_ s: String) -> Data { Data(s.utf8) }

    @Test func filesGoUpInPartsAndComeBackWhole() async throws {
        let s = MemoryShelf(), a = files(s), b = files(s)
        #expect(try await a.look() == .init(place: "me/", files: [:]))
        let long = String(repeating: "0123456789", count: 3) + "end"
        let up = try #require(try await a.put(["long": d(long), "empty": Data(), "ten": d("0123456789")]))
        #expect(await s.records.count == 4 + 1 + 1)
        #expect(try await b.look() == up)
        #expect(up.place != "me/")
        let got = try await b.get(["long", "empty", "ten", "none"])
        #expect(got.mapValues { String(decoding: $0.data, as: UTF8.self) } == ["long": long, "empty": "", "ten": "0123456789"])
        #expect(got["long"]?.version == up.files["long"])
        // A new version's parts take the old one's place.
        let gone: Data? = nil
        #expect(try await b.put(["long": d("short"), "ten": gone])?.files.keys.sorted() == ["empty", "long"])
        #expect(await s.records.count == 2)
    }

    @Test func onlyOneIsFirst() async throws {
        let s = MemoryShelf(), a = files(s), b = files(s)
        // Both find it empty.
        _ = try await a.look()
        _ = try await b.look()
        #expect(try await a.put(["sync-key.json": d("a")]) != nil)
        #expect(try await b.put(["sync-key.json": d("b")]) == nil)
        #expect(await s.records.count == 1, "what the slower one sent is gone again")
        // Any other change counts too, also between its parts and its index.
        _ = try await a.look()
        await s.set { s in _ = try? await CloudFiles(s, part: 10).write("other", Data("x".utf8)) }
        #expect(try await a.put(["mine": d("a")]) == nil)
        #expect(try await a.look().files.keys.sorted() == ["other", "sync-key.json"])
        // One file by itself keeps trying, but doesn't replace what has to be the first.
        await s.set { s in _ = try? await CloudFiles(s, part: 10).write("other", Data("y".utf8)) }
        #expect(try await b.write("mine", d("b")))
        #expect(try await b.write("sync-key.json", d("b"), first: true) == false)
        #expect(try await b.write("new", d("b"), first: true))
        #expect(try await a.look().files.count == 4)
    }

    @Test func aBrokenLineLeavesEverythingAsItWas() async throws {
        let s = MemoryShelf(), a = files(s)
        _ = try await a.look()
        let before = try #require(try await a.put(["x": d("1")]))
        await s.set(stopsBeforeIndex: true)
        await #expect(throws: CloudTrouble.offline) { try await a.put(["x": d("2")]) }
        #expect(try await a.look() == before)
        #expect(try await a.get(["x"])["x"]?.data == d("1"))
        await s.set(stopsBeforeIndex: false)
        // Saved, though nobody heard: its parts stay, also when another device came after it.
        await s.set(losesAnswer: true)
        await #expect(throws: CloudTrouble.offline) { try await a.put(["x": d("2")]) }
        #expect(try await files(s).write("other", d("o")))
        #expect(try await files(s).look().files.count == 2)
        _ = try await a.look()
        #expect(try await a.get(["x"])["x"]?.data == d("2"))
        await s.set(losesAnswer: false)
        #expect(try await a.put(["x": d("3")]) != nil, "refused because it was there already")
        #expect(try await a.get(["x"])["x"]?.data == d("3"))
        // What a stopped device left goes with the next change, once it's a day old, and what's in use stays.
        await s.put(old: "f-old-0")
        await s.put(old: "f-new-0")
        let b = files(s)
        _ = try await b.look()
        _ = try await b.put(["y": d("1")])
        let left = await s.records.keys
        #expect(left.contains("f-new-0") && !left.contains("f-old-0"))
        #expect(try await b.get(["x", "y"]).count == 2)
        #expect(await s.records.count == 4, "x, y, other and the new part")
    }

    @Test func aFailedUploadLeavesNothingBehind() async throws {
        let s = MemoryShelf(), a = files(s)
        _ = try await a.look()
        let before = try #require(try await a.put(["x": d("1")]))
        await s.put(old: "f-old-0")
        await s.set(addsOnly: 2)
        await #expect(throws: CloudTrouble.full) { try await a.put(["x": d(String(repeating: "0123456789", count: 4))]) }
        #expect(await s.records.count == 1, "neither its parts nor what an earlier one left")
        #expect(try await a.look() == before)
        #expect(try await a.get(["x"])["x"]?.data == d("1"))
        // The zone went away between the look and the upload.
        await s.set(zoneGone: true)
        #expect(try await a.put(["x": d("2")]) == nil)
        await s.set(zoneGone: false)
        #expect(try await a.get(["x"])["x"]?.data == d("1"))
        // A Mac that slept for a day between its parts and its index.
        let slow = CloudFiles(s, part: 10, now: { [clock = Clock()] in clock.next() })
        _ = try await slow.look()
        #expect(try await slow.put(["x": d("3")]) == nil)
        #expect(try await a.look() == before)
        #expect(await s.records.count == 1)
    }

    private final class Clock: @unchecked Sendable {
        var days = 0.0
        func next() -> Date { days += 1; return Date(timeIntervalSince1970: days * 86400) }
    }

    @Test func aRefusalThatIsntOne() async throws {
        let s = MemoryShelf(), a = files(s)
        _ = try await a.look()
        _ = try await a.put(["x": d("1")])
        // Refused, and then nobody says what's there: the index may name the new parts.
        await s.set { s in await s.set(indexFails: true) }
        await s.set(losesAnswer: false)
        await #expect(throws: CloudTrouble.offline) { try await a.put(["x": d("2")]) }
        await s.set(indexFails: false)
        _ = try await a.look()
        #expect(try await a.get(["x"])["x"]?.data == d("2"))
        // Taken, and another device came on top before the refusal: its index names this one's parts.
        await s.set(losesAnswer: false)
        await s.then { s in _ = try? await CloudFiles(s, part: 10).write("other", Data("o".utf8)) }
        #expect(try await a.put(["x": d("3")]) == nil)
        #expect(try await a.look().files.keys.sorted() == ["other", "x"])
        #expect(try await a.get(["x"])["x"]?.data == d("3"))
    }

    @Test func anEmptyCloudIsNeverAMistake() async throws {
        let s = MemoryShelf(), a = files(s)
        _ = try await a.look()
        let first = try #require(try await a.put(["x": d("1")]))
        await s.lose("f-")
        #expect(try await a.get(["x"]).isEmpty, "left out, not empty")
        await s.wipe()
        #expect(try await a.look() == .init(place: "me/", files: [:]))
        #expect(try await a.put(["x": d("1")])?.place != first.place, "filled again, it's another cloud")
        // An index that this version can't read isn't an empty cloud.
        await s.garble()
        await #expect(throws: CloudTrouble.newer) { try await a.look() }
        await s.set(trouble: .signedOut)
        await #expect(throws: CloudTrouble.signedOut) { try await a.look() }
    }

    @Test func theMacsHelperSpeaksLikeValerie() async throws {
        final class Next: @unchecked Sendable { var n = 0; func word() -> String { n += 1; return "r\(n)" } }
        // The index gets its name first, then the parts.
        let s = MemoryShelf(), next = Next(), lines = CloudLines(CloudFiles(s, part: 10, random: { next.word() }))
        let all = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: fixture("icloud-lines.json"))) as? [[String: Any]])
        for l in all {
            if l["faster"] != nil { await s.set { s in _ = try? await CloudFiles(s, part: 10).write("other", Data("hi".utf8)) } }
            await s.set(trouble: l["trouble"] == nil ? nil : .full)
            let line = try JSONSerialization.data(withJSONObject: #require(l["in"]))
            let said = try #require(await lines.answer(line))
            #expect(try JSONSerialization.jsonObject(with: said) as? NSDictionary == l["out"] as? NSDictionary)
        }
        #expect(await lines.answer(d(#"{"op":"ask","id":"1","data":"aGk="}"#)) == nil)
        #expect(CloudLines<MemoryShelf>.busy == d(#"{"event":"sync-busy"}"#))
    }

    /// Two phones and nobody's computer: the first one chooses the passphrase, the second one is asked for it.
    @Test func aPhoneStartsTheCloud() async throws {
        let s = MemoryShelf(), folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        func phone(_ id: String) -> SyncEngine {
            SyncEngine(backend: ICloudSyncBackend(CloudFiles(s, part: 10), cache: folder.appending(path: id)), secrets: MemorySecrets(), deviceID: id)
        }
        let a = phone("aaaa"), b = phone("bbbb")
        var there = try await a.read()
        #expect(there.keyFile == nil && !there.locked && there.place == "icloud/me/")
        let me = samplePhone().deviceTabs(name: "A", id: "aaaa")
        #expect(try await a.publish(me, after: there, encrypted: true) == .withheld)
        try await a.create(passphrase: passphrase, iCloud: true)
        await #expect(throws: CloudTrouble.busy) { try await b.create(passphrase: "another good passphrase", iCloud: true) }
        there = try await a.read()
        #expect(there.key != nil && there.place != "icloud/me/")
        #expect(try await a.publish(me, after: there, encrypted: true) == .written)
        #expect(try await a.read().own == me)

        var other = try await b.read()
        #expect(other.locked && other.devices.isEmpty && other.place == there.place)
        try await b.unlock(#require(other.keyFile), passphrase: passphrase, iCloud: true)
        other = try await b.read()
        #expect(other.devices == [me])
        #expect(try await b.publish(samplePhone().deviceTabs(name: "B", id: "bbbb"), after: other, encrypted: true) == .written)
        #expect(try await a.read().devices.map(\.device) == ["B"])

        // What's kept on disk is right or it isn't used, and files with logins aren't kept there.
        #expect(try await CloudFiles(s, part: 10).write("devices/aaaa.passwords.enc", Data("sealed".utf8)))
        #expect(try await b.read().passwords.isEmpty)
        #expect(try await b.read(passwords: true).passwords.count == 1)
        let own = folder.appending(path: "bbbb")
        let kept = try FileManager.default.contentsOfDirectory(at: own, includingPropertiesForKeys: nil)
        #expect(kept.count == 3)
        for f in kept { try Data("junk".utf8).write(to: f) }
        #expect(try await b.read().devices == [me])

        // Parts that are gone are never read as a file that's empty or deleted.
        await s.lose("f-")
        for f in try FileManager.default.contentsOfDirectory(at: own, includingPropertiesForKeys: nil) { try FileManager.default.removeItem(at: f) }
        await #expect(throws: CloudTrouble.busy) { try await b.read() }
    }

    @Test func saysWhatOnlyYouCanFix() {
        for t in [CloudTrouble.signedOut, .restricted, .full, .newer, .tooMany] { #expect(SyncProblem.retry(after: t, failures: 1) == nil) }
        for t in [CloudTrouble.offline, .busy, .other("CKError 1")] { #expect(SyncProblem.retry(after: t, failures: 1) == 15) }
        #expect((CloudTrouble.full as any Error as? any LocalizedError)?.errorDescription?.contains("iCloud storage is full") == true)
        #expect(!isPassphraseLongEnough("  short one  ") && isPassphraseLongEnough("twelve chars"))
    }

    @Test func whichWayIsRemembered() throws {
        func route(_ json: String) throws -> SyncRoute? { try JSONDecoder().decode(DeviceSettings.self, from: Data(json.utf8)).route }
        #expect(try route("{}") == nil)
        #expect(try route(#"{"repo":"me/valerie-sync"}"#) == .gitHub, "from before there were several ways")
        #expect(try route(#"{"syncsThrough":"iCloud"}"#) == .iCloud)
        #expect(try route(#"{"syncsThrough":"gitHub"}"#) == nil)
        #expect(try route(#"{"syncsThrough":"pigeon"}"#) == nil)
        var d = DeviceSettings()
        d.syncsThrough = .iCloud
        #expect(try JSONDecoder().decode(DeviceSettings.self, from: JSONEncoder().encode(d)).route == .iCloud)
        #expect(!AppConfig.standard.offersICloud && AppConfig(yaml: "sync: {offer_icloud: true}").offersICloud)
    }
}
