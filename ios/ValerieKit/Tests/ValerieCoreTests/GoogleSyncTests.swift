import CryptoKit
import Foundation
import Testing
@testable import ValerieCore

/// Google Drive as far as sync uses it, behind the session of these tests.
final class FakeGoogle: URLProtocol, @unchecked Sendable {
    struct Stored { var name: String, data: Data }
    struct World {
        var files: [String: Stored] = [:], used: Set<String> = [], count = 0
        var calls: [String] = [], forms: [String] = []
        /// Answers that come before anything else: (part of the call, code, body).
        var troubles: [(String, Int, String)] = []
        var revoked = false, access = "a1", hidden: Set<String> = []
        /// Runs once, right before an index is created.
        var before: (@Sendable (inout World) -> Void)?
        /// Does the work for the next index, then answers 503.
        var losesAnswer = false
        /// Does the work for as many uploads of files, then answers 503.
        var losesFiles = 0
        var now = "Thu, 24 Dec 2026 10:00:00 GMT"
    }
    nonisolated(unsafe) static var world = World()
    static let lock = NSLock()

    static var session: URLSession {
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [FakeGoogle.self]
        return URLSession(configuration: c)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        var body = Data()
        if let s = request.httpBodyStream {
            s.open()
            var buffer = [UInt8](repeating: 0, count: 1 << 16)
            while case let n = s.read(&buffer, maxLength: buffer.count), n > 0 { body.append(contentsOf: buffer[0..<n]) }
        }
        let (code, data, date) = Self.lock.withLock { let r = Self.answer(request, body, &Self.world); return (r.0, r.1, Self.world.now) }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: ["Date": date])!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    static func json(_ o: Any) -> Data { try! JSONSerialization.data(withJSONObject: o) }

    private static func answer(_ r: URLRequest, _ body: Data, _ w: inout World) -> (Int, Data) {
        let url = r.url!, call = r.httpMethod! + " " + url.path(), query = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems ?? []
        w.calls.append(call)
        if let i = w.troubles.firstIndex(where: { call.contains($0.0) }) {
            let t = w.troubles.remove(at: i)
            return (t.1, Data(t.2.utf8))
        }
        if url.path() == "/token" {
            w.forms.append(String(decoding: body, as: UTF8.self))
            if w.revoked { return (400, json(["error": "invalid_grant"])) }
            return (200, json(["access_token": w.access, "refresh_token": "r1", "expires_in": 3600, "scope": GoogleSignIn.scope]))
        }
        guard r.value(forHTTPHeaderField: "Authorization") == "Bearer " + w.access else { return (401, Data()) }
        let id = url.lastPathComponent
        switch r.httpMethod! {
        case "GET" where id == "generateIds":
            let n = Int(query.first { $0.name == "count" }!.value!)!
            defer { w.count += n }
            return (200, json(["ids": (0..<n).map { String(format: "id%05d", w.count + $0) }]))
        case "GET" where id == "files":
            // Two to a page.
            let some = query.contains { $0.name == "q" }
            let all = w.files.filter { (!some || $0.value.name.hasPrefix("index-")) && !w.hidden.contains($0.key) }.sorted { $0.key < $1.key }
            let from = Int(query.first { $0.name == "pageToken" }?.value ?? "0")!
            var page: [String: Any] = ["files": all.dropFirst(from).prefix(2).map { ["id": $0.key, "name": $0.value.name] }]
            if from + 2 < all.count { page["nextPageToken"] = "\(from + 2)" }
            return (200, json(page))
        case "GET":
            guard let f = w.files[id] else { return (404, Data()) }
            return (200, query.contains { $0.name == "alt" } ? f.data : json(["id": id]))
        case "DELETE":
            return (w.files.removeValue(forKey: id) == nil ? 404 : 204, Data())
        case "POST":
            let blank = Data("\r\n\r\n".utf8), first = body.range(of: blank)!, end = body.range(of: Data("\r\n--".utf8), in: first.upperBound..<body.endIndex)!
            let about = try! JSONSerialization.jsonObject(with: body[first.upperBound..<end.lowerBound]) as! [String: Any]
            let second = body.range(of: blank, in: end.upperBound..<body.endIndex)!, last = body.range(of: Data("\r\n--".utf8), options: .backwards)!
            let (new, name) = (about["id"] as! String, about["name"] as! String)
            let index = name.hasPrefix("index-")
            if index, let before = w.before { w.before = nil; before(&w) }
            let isNew = w.used.insert(new).inserted
            if isNew { w.files[new] = Stored(name: name, data: Data(body[second.upperBound..<last.lowerBound])) }
            if !index, w.losesFiles > 0 { w.losesFiles -= 1; return (503, Data()) }
            guard isNew else { return (409, Data()) }
            if index, w.losesAnswer { w.losesAnswer = false; return (503, Data()) }
            return (200, json(["id": new]))
        default: return (400, Data())
        }
    }
}

@Suite(.serialized) struct GoogleSyncTests {
    let cache = URL.temporaryDirectory.appending(path: "valerie-google-" + UUID().uuidString)
    init() { FakeGoogle.world = .init() }

    func device(_ name: String = "a", lostAfter: TimeInterval = 900) -> GoogleSyncBackend {
        GoogleSyncBackend(clientID: "id1", refresh: "refresh-" + name, session: FakeGoogle.session, cache: cache.appending(path: name), pause: 0.01, lostAfter: lostAfter)
    }
    func count(_ name: String) -> Int { world.files.values.count { $0.name.hasPrefix(name) } }
    var world: FakeGoogle.World { FakeGoogle.lock.withLock { FakeGoogle.world } }
    func change(_ f: (inout FakeGoogle.World) -> Void) { FakeGoogle.lock.withLock { f(&FakeGoogle.world) } }
    func text(_ files: SyncFiles) -> [String: String] { files.mapValues { String(decoding: $0, as: UTF8.self) } }

    @Test func theLayoutThatTheMacShares() throws {
        struct Shared: Decodable { var name, config: String, index: GoogleIndex, names, best_first: [String] }
        let s = try json(Shared.self, "google-index.json")
        #expect(s.index.name == s.name && s.index.files["config.yaml"]?.sha256 == GoogleSyncBackend.sha256(Data(s.config.utf8)))
        #expect(s.index.old.first == .init("1indexEleven", 1_800_000_000))
        #expect(GoogleIndex.bestFirst(s.names.map { .init(id: $0, name: $0) }).map(\.id) == s.best_first)
        // What this writes has the same shape as what it read.
        let raw = try JSONSerialization.jsonObject(with: Data(contentsOf: fixture("google-index.json"))) as! [String: Any]
        let mine = try JSONSerialization.jsonObject(with: JSONEncoder().encode(s.index)) as! NSDictionary
        #expect(mine == raw["index"] as! NSDictionary)
        #expect(throws: GoogleProblem.newer) { try GoogleIndex.read(Data(#"{"valerie":2}"#.utf8)) }
        #expect(throws: GoogleProblem.unreadable) { try GoogleIndex.read(Data("oops".utf8)) }
    }

    @Test func writesAndReadsAndKeepsLoginsOffTheDisk() async throws {
        defer { try? FileManager.default.removeItem(at: cache) }
        let a = device(), b = device("b")
        #expect(try await a.read(passwords: true).isEmpty)
        #expect(await a.place == nil)
        try await a.write("devices/a.json.enc", Data("one".utf8), message: "")
        try await a.write("devices/a.passwords.enc", Data("sealed".utf8), message: "")
        try await b.write("devices/b.json.enc", Data("two".utf8), message: "")
        #expect(text(try await a.read(passwords: false)) == ["devices/a.json.enc": "one", "devices/b.json.enc": "two"])
        #expect(text(try await b.read(passwords: true))["devices/a.passwords.enc"] == "sealed")
        let (one, two) = (await a.place, await b.place)
        #expect(one == two && one != nil)
        let kept = try FileManager.default.contentsOfDirectory(at: cache.appending(path: "b"), includingPropertiesForKeys: nil).map { try String(contentsOf: $0, encoding: .utf8) }
        #expect(Set(kept) == ["one", "two"])
        // Nothing changed: a list and one look for the next index, and no downloads.
        change { $0.calls = [] }
        _ = try await b.read(passwords: true)
        #expect(world.calls.count <= 4, "\(world.calls)")
        // The same bytes again aren't written.
        let files = world.files.count
        try await a.write("devices/a.json.enc", Data("one".utf8), message: "")
        #expect(world.files.count == files)
    }

    @Test func manyDevicesLoseNothing() async throws {
        defer { try? FileManager.default.removeItem(at: cache) }
        try await device("first").write("config.yaml", Data("c".utf8), message: "")
        try await withThrowingTaskGroup(of: Void.self) { g in
            for n in ["a", "b", "c"] { g.addTask { try await self.device(n).write("devices/\(n).json.enc", Data(n.utf8), message: "") } }
            try await g.waitForAll()
        }
        #expect(text(try await device("z").read(passwords: false)) == ["config.yaml": "c", "devices/a.json.enc": "a", "devices/b.json.enc": "b", "devices/c.json.enc": "c"])
    }

    /// Another device begins while this one does, with a first ID that counts before this one's.
    @Test func twoDevicesBeginAtOnce() async throws {
        defer { try? FileManager.default.removeItem(at: cache) }
        change { w in
            w.before = { w in
                let other = GoogleIndex(seq: 1, first: "aa", next: "ab", by: "x", files: ["config.yaml": .init(id: "ac", sha256: GoogleSyncBackend.sha256(Data("c".utf8)))], swept: 0)
                w.files["aa"] = .init(name: other.name, data: try! JSONEncoder().encode(other))
                w.files["ac"] = .init(name: "file", data: Data("c".utf8))
                w.used.formUnion(["aa", "ac"])
            }
        }
        let a = device()
        try await a.write("devices/a.json.enc", Data("one".utf8), message: "")
        #expect(text(try await a.read(passwords: false)) == ["config.yaml": "c", "devices/a.json.enc": "one"])
        #expect(await a.place == "google/aa")
    }

    @Test func theFirstPassphraseWins() async throws {
        defer { try? FileManager.default.removeItem(at: cache) }
        try await device().write(Crypt.keyFileName, Data("k1".utf8), message: "")
        await #expect(throws: GoogleProblem.moved) { try await self.device("b").write(Crypt.keyFileName, Data("k2".utf8), message: "") }
        #expect(text(try await device("c").read(passwords: false)) == [Crypt.keyFileName: "k1"])
    }

    @Test func aLostAnswerWritesOnce() async throws {
        defer { try? FileManager.default.removeItem(at: cache) }
        let a = device()
        try await a.write("devices/a.json.enc", Data("one".utf8), message: "")
        change { $0.losesAnswer = true }
        try await a.write("devices/a.json.enc", Data("two".utf8), message: "")
        #expect(world.files.values.filter { $0.name.hasPrefix("index-") }.count == 2)
        #expect(text(try await a.read(passwords: false)) == ["devices/a.json.enc": "two"])
    }

    @Test func anUploadThatNoIndexNamesGoesAway() async throws {
        defer { try? FileManager.default.removeItem(at: cache) }
        let a = device()
        try await a.write("devices/a.json.enc", Data("one".utf8), message: "")
        // It got there, and no answer said so.
        change { $0.losesFiles = 4 }
        await #expect(throws: GoogleProblem.server(503)) { try await a.write("devices/a.json.enc", Data("two".utf8), message: "") }
        #expect(count("file") == 1 && count("index-") == 1)
        // Another device was faster, and then Google had trouble.
        let next = try GoogleIndex.read(world.files.values.first { $0.name.hasPrefix("index-") }!.data)
        change { w in
            w.before = { w in
                var other = next
                (other.seq, other.next, other.by) = (2, "later", "other")
                w.files[next.next] = .init(name: other.name, data: try! JSONEncoder().encode(other))
                w.used.insert(next.next)
                w.troubles = [("GET /drive/v3/files", 200, String(decoding: w.files[next.next]!.data, as: UTF8.self)), ("GET /drive/v3/files", 400, "")]
            }
        }
        await #expect(throws: GoogleProblem.refused(400, "")) { try await a.write("devices/a.json.enc", Data("two".utf8), message: "") }
        #expect(count("file") == 1 && count("index-") == 2)
        #expect(text(try await a.read(passwords: false)) == ["devices/a.json.enc": "one"])
    }

    /// The index got there, and every answer that would say so was lost: its file has to stay.
    @Test func aFileStaysWhenItsIndexMayBeThere() async throws {
        defer { try? FileManager.default.removeItem(at: cache) }
        let a = device()
        try await a.write("devices/a.json.enc", Data("one".utf8), message: "")
        change { w in
            w.losesAnswer = true
            w.before = { $0.troubles = Array(repeating: ("/upload/", 503, ""), count: 3) }
        }
        await #expect(throws: GoogleProblem.server(503)) { try await a.write("devices/a.json.enc", Data("two".utf8), message: "") }
        #expect(world.troubles.isEmpty && count("file") == 2)
        #expect(text(try await device("b").read(passwords: false)) == ["devices/a.json.enc": "two"])
    }

    @Test func aFullDriveLosesWhatIsOld() async throws {
        defer { try? FileManager.default.removeItem(at: cache) }
        let a = device(), full = ("/upload/", 403, #"{"error":{"errors":[{"reason":"storageQuotaExceeded"}]}}"#)
        for n in ["1", "2"] { try await a.write("devices/a.json.enc", Data(n.utf8), message: "") }
        change { $0.troubles = [full] }
        await #expect(throws: GoogleProblem.full) { try await a.write("devices/a.json.enc", Data("3".utf8), message: "") }
        #expect(world.files.count == 4, "somebody may still read them")
        change { $0.now = "Sat, 26 Dec 2026 10:00:00 GMT"; $0.troubles = [full] }
        await #expect(throws: GoogleProblem.full) { try await a.write("devices/a.json.enc", Data("3".utf8), message: "") }
        #expect(world.files.count == 2)
        #expect(text(try await device("b").read(passwords: false)) == ["devices/a.json.enc": "2"])
    }

    @Test func aLostFileDoesNotStopTheOthers() async throws {
        defer { try? FileManager.default.removeItem(at: cache) }
        let a = device()
        for path in ["config.yaml", Crypt.keyFileName, "devices/a.json.enc", "devices/b.json.enc"] { try await a.write(path, Data(path.utf8), message: "") }
        func lose(_ path: String) { change { w in w.files = w.files.filter { $0.value.name != "file" || $0.value.data != Data(path.utf8) } } }
        lose("devices/b.json.enc")
        await #expect(throws: GoogleProblem.moved, "it may only be late") { _ = try await self.device("c").read(passwords: false) }
        let late = device("d", lostAfter: 0)
        #expect(Set(try await late.read(passwords: false).keys) == ["config.yaml", Crypt.keyFileName, "devices/a.json.enc"])
        // Its own device sends it again, even when it has the same bytes.
        try await late.write("devices/b.json.enc", Data("devices/b.json.enc".utf8), message: "")
        #expect(try await device("e").read(passwords: false).count == 4)
        // Without this one the cloud would look as if nobody had chosen a passphrase.
        lose(Crypt.keyFileName)
        await #expect(throws: GoogleProblem.moved) { _ = try await self.device("f", lostAfter: 0).read(passwords: false) }
    }

    @Test func aListThatLagsAndAFolderThatWasWiped() async throws {
        defer { try? FileManager.default.removeItem(at: cache) }
        let a = device(), b = device("b")
        try await a.write("devices/a.json.enc", Data("one".utf8), message: "")
        try await a.write("devices/a.json.enc", Data("two".utf8), message: "")
        let newest = world.files.first { $0.value.name.hasPrefix("index-00000002") }!.key
        change { $0.hidden = [newest] }
        #expect(text(try await b.read(passwords: false)) == ["devices/a.json.enc": "two"])
        change { $0.hidden = Set($0.files.keys) }
        #expect(text(try await b.read(passwords: false)) == ["devices/a.json.enc": "two"], "it saw that one before")
        let was = await a.place
        change { $0.files = [:]; $0.hidden = [] }
        #expect(try await a.read(passwords: false).isEmpty)
        try await a.write("devices/a.json.enc", Data("two".utf8), message: "")
        let now = await a.place
        #expect(now != nil && now != was)
    }

    @Test func oldFilesStayADay() async throws {
        defer { try? FileManager.default.removeItem(at: cache) }
        let a = device()
        for n in ["1", "2", "3"] { try await a.write("devices/a.json.enc", Data(n.utf8), message: "") }
        #expect(world.files.count == 6)
        change { $0.now = "Sat, 26 Dec 2026 10:00:00 GMT" }
        try await a.write("devices/a.json.enc", Data("4".utf8), message: "")
        #expect(world.files.count == 4, "the newest two indexes and what they name")
        #expect(text(try await a.read(passwords: false)) == ["devices/a.json.enc": "4"])
    }

    @Test func troubleIsNeverAnEmptyCloud() async throws {
        defer { try? FileManager.default.removeItem(at: cache) }
        let a = device()
        try await a.write("devices/a.json.enc", Data("one".utf8), message: "")
        // An access token that ran out early is replaced without a word.
        change { $0.access = "a2" }
        #expect(try await a.read(passwords: false).count == 1)
        let limited = #"{"error":{"errors":[{"reason":"userRateLimitExceeded"}]}}"#
        change { $0.troubles = [("/files", 429, ""), ("/files", 403, limited), ("/files", 500, "")] }
        #expect(try await a.read(passwords: false).count == 1, "asks again")
        for (code, body, want) in [(429, "", GoogleProblem.busy), (503, "", .server(503)), (403, #"{"error":{"errors":[{"reason":"storageQuotaExceeded"}]}}"#, .full), (400, "", .refused(400, ""))] {
            change { $0.troubles = Array(repeating: ("/files", code, body), count: 4) }
            await #expect(throws: want) { _ = try await a.read(passwords: false) }
            change { $0.troubles = [] }
        }
        change { $0.access = "a3"; $0.revoked = true }
        await #expect(throws: GoogleProblem.signedOut) { _ = try await a.read(passwords: false) }
        #expect(GoogleProblem.signedOut.needsYou && !GoogleProblem.busy.needsYou)
    }

    @Test func signsInWithPKCEAndACheckedState() async throws {
        let s = GoogleSignIn(clientID: "123-abc.apps.googleusercontent.com", session: FakeGoogle.session)
        #expect(s.scheme == "com.googleusercontent.apps.123-abc")
        var q: [String: String] = [:]
        for i in URLComponents(url: s.page, resolvingAgainstBaseURL: false)!.queryItems! { q[i.name] = i.value }
        #expect(q["scope"] == "https://www.googleapis.com/auth/drive.appdata" && q["code_challenge_method"] == "S256" && q["redirect_uri"] == s.scheme + ":/oauth2redirect")
        #expect(q["code_challenge"] == GoogleSignIn.base64url(SHA256.hash(data: Data(s.verifier.utf8))) && s.verifier.count == 43)
        func answer(_ query: String) -> URL { URL(string: s.scheme + ":/oauth2redirect?" + query)! }
        await #expect(throws: GoogleProblem.self) { _ = try await s.finish(answer("state=other&code=c")) }
        #expect(world.calls.isEmpty, "somebody else's answer isn't sent on")
        #expect(try await s.finish(answer("state=\(q["state"]!)&error=access_denied")) == nil)
        #expect(try await s.finish(answer("state=\(q["state"]!)&code=c%2F1")) == "r1")
        let form = world.forms.last!
        #expect(form.contains("code=c%2F1") && form.contains("code_verifier=" + s.verifier) && !form.contains("secret"))
        change { $0.troubles = [("/token", 200, #"{"refresh_token":"r","scope":"openid"}"#)] }
        await #expect(throws: GoogleProblem.noFolder) { _ = try await s.finish(answer("state=\(q["state"]!)&code=c")) }
    }
}
