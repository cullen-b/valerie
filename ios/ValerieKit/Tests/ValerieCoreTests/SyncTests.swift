import Foundation
import Testing
@testable import ValerieCore

final class MemorySecrets: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: String] = [:]
    private(set) var synced: Set<String> = []
    func get(_ service: String, _ account: String) -> String? { lock.withLock { values[service + "/" + account] } }
    func set(_ service: String, _ account: String, _ value: String?, synced: Bool) {
        lock.withLock {
            values[service + "/" + account] = value
            if synced { self.synced.insert(service) }
        }
    }
}

func temporaryFolder() throws -> URL {
    let d = URL.temporaryDirectory.appending(path: "valerie-tests-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: d.appending(path: "devices"), withIntermediateDirectories: true)
    return d
}

struct RoundTripTests {
    /// A Mac and a phone share a folder laid out like the repo, and each ends up with the other's edits.
    @Test func macAndPhone() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        for (name, path) in [("rust-key.json", "sync-key.json"), ("rust-device.json.enc", "devices/0123456789ab.json.enc")] {
            try FileManager.default.copyItem(at: fixture(name), to: folder.appending(path: path))
        }
        try Data("spaces: [{name: Personal, theme: ember}]".utf8).write(to: folder.appending(path: "config.yaml"))
        try Data("junk".utf8).write(to: folder.appending(path: "devices/ffffffffffff.json.enc"))

        let secrets = MemorySecrets(), backend = FolderSyncBackend(folder: folder)
        let engine = SyncEngine(backend: backend, secrets: secrets, deviceID: "ba9876543210")
        var reading = try await engine.read()
        #expect(reading.locked && reading.devices.isEmpty)
        #expect(try await engine.publish(samplePhone().deviceTabs(name: "Phone", id: "ba9876543210"), after: reading, encrypted: true) == .withheld, "nothing goes up without the key")
        await #expect(throws: CryptError.wrongPassphrase) { try await engine.unlock(reading.keyFile!, passphrase: "not it, not it", iCloud: true) }
        let here = MemorySecrets()
        try await SyncEngine(backend: backend, secrets: here, deviceID: "aa").unlock(reading.keyFile!, passphrase: passphrase, iCloud: AppConfig(yaml: "passwords: {icloud_keychain: false}").iCloudKeychain)
        #expect(here.synced.isEmpty && here.get(Crypt.keyService, reading.keyFile!.salt) != nil, "the key stays on this device")
        try await engine.unlock(reading.keyFile!, passphrase: passphrase, iCloud: AppConfig.standard.iCloudKeychain)
        #expect(secrets.synced == [Crypt.keyService])

        // A second engine finds the key in the keychain, as after a relaunch.
        let again = SyncEngine(backend: backend, secrets: secrets, deviceID: "ba9876543210")
        reading = try await again.read()
        #expect(!reading.locked && reading.devices.map(\.device) == ["Test Mac"])

        var phone = BrowserState()
        let config = AppConfig(yaml: reading.config!)
        phone.reconcile(with: config)
        phone.applyRemote(reading.devices)
        #expect(config.theme(forSpace: "Personal", at: 0).accent == RGB(hex: "#ff9a4c"))
        #expect(phone.syncTree(phone.spaces[1].pinned) == reading.devices[0].spaces[0].tree)
        #expect(phone.favorites.count == 1)

        // The phone pins a page; its file then carries the newest tree.
        let page = phone.open("https://pinned-on-phone.example.com/", title: "Pinned", in: 1)
        phone.move(page, to: .pinned, in: 1)
        let changed = phone.trackChanges()
        #expect(changed)
        let me = phone.deviceTabs(name: "Phone", id: "ba9876543210", now: 1_765_009_000)
        #expect(try await again.publish(me, after: reading, encrypted: true) == .written && reading.own == nil)
        let raw = try Data(contentsOf: folder.appending(path: "devices/ba9876543210.json.enc"))
        #expect(raw.prefix(4) == Data("VLR1".utf8) && !raw.contains(Data("pinned-on-phone".utf8)))

        // Unchanged tabs aren't written again, whatever the time says.
        reading = try await again.read()
        var later = me
        later.updated += 500
        #expect(try await again.publish(later, after: reading, encrypted: true) == .unchanged && reading.own == me)

        // The Mac opens it and takes it by its own rule.
        let seen = try await SyncEngine(backend: backend, secrets: secrets, deviceID: "0123456789ab").read()
        var mac = PhoneEdits.Mac(try json(DeviceTabs.self, "rust-device.json"))
        mac.apply(seen.devices)
        #expect(mac.file.spaces.map(\.name) == ["Personal"] && PhoneEdits.titles(mac.file.spaces[0].tree) == ["Mail", "News", "Pinned"])
    }

    @Test func triesAgainUnlessOnlyYouCanFixIt() {
        for p in [SyncProblem.signedOut, .notFound, .readOnly] { #expect(SyncProblem.retry(after: p, failures: 1) == nil) }
        #expect([1, 2, 3, 99].map { SyncProblem.retry(after: SyncProblem.offline, failures: $0) } == [15, 30, 60, 300])
        #expect(SyncProblem.retry(after: URLError(.timedOut), failures: 1) == 15 && SyncProblem.retry(after: SyncProblem.rateLimited, failures: 1) == 300)
    }

    @Test func onlyWhatIsForICloudLeavesTheDevice() {
        #expect(Keychain.access(synced: false) == kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly && Keychain.access(synced: true) == kSecAttrAccessibleAfterFirstUnlock)
    }

    @Test func iconsAskForTheFrontPage() {
        #expect(Routing.frontPage("https://me:pw@shop.example.com:8443/reset/once?token=abc#x")?.absoluteString == "https://shop.example.com:8443/")
        #expect(Routing.frontPage("http://a.com")?.appending(path: "favicon.ico").absoluteString == "http://a.com/favicon.ico")
        #expect(Routing.frontPage("file:///etc/hosts") == nil && Routing.frontPage("about:blank") == nil)
    }

    @Test func readableRepo() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.copyItem(at: fixture("rust-device.json"), to: folder.appending(path: "devices/0123456789ab.json"))
        let engine = SyncEngine(backend: FolderSyncBackend(folder: folder), secrets: MemorySecrets(), deviceID: "aa")
        let r = try await engine.read()
        #expect(!r.locked && r.devices.count == 1)
        let me = samplePhone().deviceTabs(name: "P", id: "aa")
        #expect(try await engine.publish(me, after: r, encrypted: true) == .withheld, "encryption is on but has no passphrase yet")
        #expect(try await engine.publish(me, after: r, encrypted: false) == .written)
        #expect(try await engine.read().own == me)
    }
}

/// Answers requests from a closure and remembers them.
final class StubProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var answer: (URLRequest, Data?) -> (Int, [String: String], Data) = { _, _ in (500, [:], Data()) }
    nonisolated(unsafe) static var seen: [(method: String, path: String, etag: String?)] = []

    static var session: URLSession {
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [StubProtocol.self]
        return URLSession(configuration: c)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        var body: Data?
        if let s = request.httpBodyStream {
            s.open()
            var buffer = [UInt8](repeating: 0, count: 1 << 16), all = Data()
            while case let n = s.read(&buffer, maxLength: buffer.count), n > 0 { all.append(contentsOf: buffer[0..<n]) }
            body = all
        }
        Self.seen.append((request.httpMethod!, request.url!.path() + (request.url!.query().map { "?" + $0 } ?? ""), request.value(forHTTPHeaderField: "If-None-Match")))
        let (code, headers, data) = Self.answer(request, body)
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: headers)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Suite(.serialized) struct GitHubTests {
    let cache = URL.temporaryDirectory.appending(path: "valerie-cache-" + UUID().uuidString)
    var backend: GitHubSyncBackend { GitHubSyncBackend(api: GitHubAPI(token: "t0ken", session: StubProtocol.session), repo: "me/valerie-sync", cache: cache) }

    func serve(devices: String = "d1", mac: String = "m1") {
        StubProtocol.seen = []
        StubProtocol.answer = { r, _ in
            func j(_ s: String) -> (Int, [String: String], Data) { (200, ["ETag": "\"\(devices)\""], Data(s.utf8)) }
            #expect(r.value(forHTTPHeaderField: "Authorization") == "Bearer t0ken")
            switch r.url!.path() {
            case "/repos/me/valerie-sync/git/trees/main":
                if r.value(forHTTPHeaderField: "If-None-Match") == "\"\(devices)\"" { return (304, [:], Data()) }
                return j(#"{"sha":"root","truncated":false,"tree":[{"path":"config.yaml","mode":"100644","type":"blob","sha":"c1","size":3,"url":""},{"path":"sync-key.json","type":"blob","sha":"k1"},{"path":"plugins","type":"tree","sha":"p1"},{"path":"devices","type":"tree","sha":"\#(devices)"}]}"#)
            case "/repos/me/valerie-sync/git/trees/\(devices)":
                return j(#"{"sha":"x","tree":[{"path":"aa.json.enc","type":"blob","sha":"\#(mac)"},{"path":"aa.passwords.enc","type":"blob","sha":"pw"},{"path":"me.json.enc","type":"blob","sha":"old"}]}"#)
            default:
                return (200, [:], Data("blob \(r.url!.lastPathComponent)".utf8))
            }
        }
    }

    @Test func downloadsOnlyWhatChanged() async throws {
        defer { try? FileManager.default.removeItem(at: cache) }
        serve()
        let b = backend
        let files = try await b.read()
        #expect(Set(files.keys) == ["config.yaml", "sync-key.json", "devices/aa.json.enc", "devices/me.json.enc"])
        #expect(files["config.yaml"] == Data("blob c1".utf8))
        #expect(StubProtocol.seen.count == 6 && !StubProtocol.seen.contains { $0.path.contains("pw") || $0.path.contains("p1") })
        StubProtocol.seen = []
        #expect(try await b.read() == files)
        #expect(StubProtocol.seen.count == 1 && StubProtocol.seen[0].etag == "\"d1\"", "nothing changed: one conditional request")
        serve(devices: "d2", mac: "m2")
        #expect(try await b.read()["devices/aa.json.enc"] == Data("blob m2".utf8))
        #expect(StubProtocol.seen.map(\.path).sorted() == ["/repos/me/valerie-sync/git/blobs/m2", "/repos/me/valerie-sync/git/trees/d2", "/repos/me/valerie-sync/git/trees/main"])
    }

    @Test func filesWithPasswordsAreNeverSavedOnTheDisk() async throws {
        defer { try? FileManager.default.removeItem(at: cache) }
        serve()
        let b = backend, files = try await b.read(passwords: true)
        #expect(files["devices/aa.passwords.enc"] == Data("blob pw".utf8))
        let kept = try FileManager.default.contentsOfDirectory(atPath: cache.path)
        #expect(kept.contains("m1") && !kept.contains("pw"), "\(kept)")
        StubProtocol.seen = []
        #expect(try await b.read(passwords: true) == files && StubProtocol.seen.count == 1, "it's still there while the app runs")
    }

    @Test func retriesWhenTheFileMoved() async throws {
        defer { try? FileManager.default.removeItem(at: cache) }
        serve()
        let b = backend
        _ = try await b.read()
        var sent: [[String: String]] = []
        StubProtocol.answer = { r, body in
            if r.httpMethod == "PUT" {
                let j = try! JSONSerialization.jsonObject(with: body!) as! [String: String]
                sent.append(j)
                return j["sha"] == "fresh" ? (200, [:], Data(#"{"content":{"sha":"new"},"commit":{}}"#.utf8)) : (409, [:], Data(#"{"message":"does not match"}"#.utf8))
            }
            return (200, [:], Data(#"{"sha":"fresh","path":"x"}"#.utf8))
        }
        try await b.write("devices/me.json.enc", Data("hi".utf8), message: "Sync from Phone")
        #expect(sent.map { $0["sha"] } == ["old", "fresh"])
        #expect(sent[1]["content"] == Data("hi".utf8).base64EncodedString() && sent[1]["branch"] == "main" && sent[1]["message"] == "Sync from Phone")
    }

    @Test func createsItsFileAfterHistoryStartedOver() async throws {
        defer { try? FileManager.default.removeItem(at: cache) }
        var sent: [[String: String]] = []
        StubProtocol.answer = { r, body in
            if r.httpMethod == "PUT" {
                sent.append(try! JSONSerialization.jsonObject(with: body!) as! [String: String])
                return sent.count == 1 ? (409, [:], Data()) : (201, [:], Data(#"{"content":{"sha":"new"}}"#.utf8))
            }
            return (404, [:], Data())
        }
        try await backend.write("devices/me.json.enc", Data([1]), message: "m")
        #expect(sent.count == 2 && sent[1]["sha"] == nil)
    }

    @Test func knowsATokenWhenItSeesOne() {
        for t in ["github_pat_" + String(repeating: "aB3_", count: 20), "ghp_" + String(repeating: "x9", count: 18), "gho_" + String(repeating: "Q", count: 36), String(repeating: "0af1", count: 10)] {
            #expect(GitHubAPI.looksLikeToken(t))
        }
        for t in ["", "hunter2", "my bank password is hunter2", "https://github.com/settings/tokens", "github_pat_", "ghp_short", "correct horse battery staple",
                  "github_pat_" + String(repeating: "a", count: 40) + " and a note", String(repeating: "0af1", count: 10) + "\n" + "x"] {
            #expect(!GitHubAPI.looksLikeToken(t), "\(t)")
        }
    }

    /// Its answers while you're still on GitHub's page, a request that got lost among them.
    @Test func waitsForTheSignIn() async throws {
        let flow = GitHubDeviceFlow(clientID: "id", session: StubProtocol.session)
        func run(_ replies: [String]) async throws -> String {
            var left = replies
            StubProtocol.answer = { r, body in
                #expect(String(decoding: body ?? Data(), as: UTF8.self).contains("client_id=id"))
                if r.url!.path().hasSuffix("/device/code") {
                    return (200, [:], Data(#"{"device_code":"d","user_code":"AAAA-BBBB","verification_uri":"https://github.com/login/device","expires_in":900,"interval":0}"#.utf8))
                }
                return (200, [:], Data(left.removeFirst().utf8))
            }
            return try await flow.token(for: flow.start())
        }
        let token = try await run([#"{"error":"authorization_pending"}"#, "<html>502</html>", #"{"access_token":"gho_abc"}"#])
        #expect(token == "gho_abc" && GitHubAPI.isAppSignIn(token) && !GitHubAPI.isAppSignIn("github_pat_x") && !GitHubAPI.isAppSignIn("ghp_x"))
        await #expect(throws: GitHubDeviceFlow.Problem.denied) { _ = try await run([#"{"error":"access_denied"}"#]) }
        await #expect(throws: GitHubDeviceFlow.Problem.expired) { _ = try await run([#"{"error":"expired_token"}"#]) }
    }

    @Test func knowsWhichRepoIsValeries() async throws {
        let api = GitHubAPI(token: "t0ken", session: StubProtocol.session)
        func tree(_ names: String...) -> Data { try! JSONEncoder().encode(["tree": names.map { ["path": $0] }]) }
        for (code, body, want) in [(200, tree("README.md", "sync-key.json"), GitHubAPI.Look.valerie), (200, tree("devices"), .valerie), (200, tree("README.md"), .other),
                                   (404, Data(), .other), (409, Data(), .empty), (403, Data(), .closed)] {
            StubProtocol.answer = { _, _ in (code, [:], body) }
            #expect(try await api.look(at: "me/notes") == want)
        }
        for (code, headers, want) in [(401, [:], SyncProblem.signedOut), (403, ["retry-after": "60"], .rateLimited)] as [(Int, [String: String], SyncProblem)] {
            StubProtocol.answer = { _, _ in (code, headers, Data()) }
            await #expect(throws: want) { _ = try await api.look(at: "me/notes") }
        }
    }

    @Test func saysWhatWentWrong() async throws {
        defer { try? FileManager.default.removeItem(at: cache) }
        for (code, headers, want) in [(401, [:], SyncProblem.signedOut), (404, [:], .notFound), (403, ["x-ratelimit-remaining": "0"], .rateLimited), (502, [:], .server(502))] {
            StubProtocol.answer = { _, _ in (code, headers, Data()) }
            await #expect(throws: want) { _ = try await self.backend.read() }
        }
        StubProtocol.answer = { _, _ in (403, [:], Data()) }
        await #expect(throws: SyncProblem.readOnly) { try await self.backend.write("devices/me.json.enc", Data([1]), message: "m") }
    }
}
