import Foundation
import Testing
@testable import ValerieCore

let repo = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../..").standardized
func fixture(_ name: String) -> URL { repo.appending(path: "ios/fixtures/" + name) }
func json<T: Decodable>(_ type: T.Type, _ name: String) throws -> T { try JSONDecoder().decode(type, from: Data(contentsOf: fixture(name))) }
let passphrase = "correct horse battery staple"

func node(_ title: String) -> SyncNode { .tab(title: title, url: "https://\(title.lowercased()).example.com/", customTitle: nil) }

/// A phone that got these spaces from devices with these names.
func state(_ spaces: [SyncedSpace], from devices: [String] = ["seed"]) -> BrowserState {
    var s = BrowserState()
    s.spaces = spaces.map { Space(name: $0.name) }
    for i in s.spaces.indices { s.spaces[i].inSettings = true }
    s.applyRemote(devices.map { DeviceTabs(device: $0, id: $0, updated: 1, spaces: spaces) })
    return s
}

/// Six tiles for a phone's Mobile space, which has none by itself. The fixtures were made with them.
let sixTiles = "sites: [https://mail.google.com, https://calendar.google.com, https://maps.google.com, https://www.youtube.com, https://www.reddit.com, https://en.wikipedia.org]"
/// Mobile after the computer's spaces, so that a test can count on Personal being number 0.
let mobileLast = AppConfig(yaml: "mobile: {space: {position: last, \(sixTiles)}}")

/// A phone with a pinned edit, an open tab and a Mobile space.
func samplePhone() -> BrowserState {
    var s = BrowserState()
    s.reconcile(with: mobileLast)
    s.trackChanges()
    let pinned = s.open("https://new.example.com/", title: "New", in: 0)
    s.move(pinned, to: .pinned, in: 0)
    s.open("https://today.example.com/", title: "Today ☕", in: 0)
    s.open("https://tiles.example.com/", title: "On the go", in: s.spaces.firstIndex { $0.kind == .mobile }!)
    s.trackChanges()
    return s
}

/// Both directions with the real Rust code: src/ios_compat.rs holds the other half.
struct FormatTests {
    @Test func opensWhatTheMacSealed() throws {
        let kf = try json(Crypt.KeyFile.self, "rust-key.json")
        let key = try Crypt.unlock(kf, passphrase: "  \(passphrase)\n")
        #expect(throws: CryptError.wrongPassphrase) { try Crypt.unlock(kf, passphrase: "wrong words here") }
        let plain = try Crypt.open(key, Data(contentsOf: fixture("rust-device.json.enc")))
        let device = try JSONDecoder().decode(DeviceTabs.self, from: Data(plain))
        #expect(device == (try json(DeviceTabs.self, "rust-device.json")))
        #expect(device.spaces[0].tabs[0].title == "Ünïcode — ☕")
        #expect(device.spaces[0].kept == [.tab(title: "Docs", url: "https://docs.example.com/", customTitle: "My docs")])
    }

    /// `WRITE_FIXTURES=1 swift test` writes what the phone seals, for `cargo test ios_compat` to open.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["WRITE_FIXTURES"] != nil)) func writesFixtures() throws {
        let (kf, key) = try Crypt.newKeyFile(passphrase)
        let pretty = JSONEncoder()
        pretty.outputFormatting = [.prettyPrinted, .sortedKeys]
        try pretty.encode(kf).write(to: fixture("swift-key.json"))
        var phone = samplePhone()
        phone.applyRemote([PhoneEdits.mac([node("Old")], modified: 5)])
        let me = phone.deviceTabs(name: "Test iPhone", id: "ba9876543210", now: 1_765_000_600)
        try Data(Crypt.seal(key, JSONEncoder().encode(me))).write(to: fixture("swift-device.json.enc"))
    }

    @Test func sealsAndNoticesTampering() throws {
        let key = Crypt.random(32), sealed = try Crypt.seal(key, Array("tabs".utf8))
        #expect(try Crypt.open(key, sealed) == Array("tabs".utf8))
        #expect(try Crypt.open(key, Crypt.seal(key, [])) == [])
        var bad = sealed
        bad[bad.count - 1] ^= 1
        #expect(throws: CryptError.cantDecrypt) { try Crypt.open(key, bad) }
        #expect(throws: CryptError.notValerieFile) { try Crypt.open(key, Array("plain text, long enough to look at twice over".utf8)) }
    }

    struct Inputs: Decodable {
        var search_engine: String
        var resolve: [[String]], routes: [[String]], routed: [[String?]], tracking_params: [String], stripped: [[String]]
    }

    @Test func readsAddressesLikeTheMac() throws {
        let i = try json(Inputs.self, "inputs.json")
        for c in i.resolve { #expect(Routing.resolve(c[0], searchEngine: i.search_engine) == c[1]) }
        let routes = i.routes.map { Route(pattern: $0[0], space: $0[1]) }
        for c in i.routed { #expect(Routing.route(routes, url: c[0]!) == c[1], "\(c[0]!)") }
        for c in i.stripped { #expect(Routing.stripTracking(c[0], params: i.tracking_params) == c[1]) }
    }

    struct MergeCase: Decodable {
        var name: String
        var local: [SyncedSpace], devices: [DeviceTabs], expected: [SyncedSpace]
        var expected_favorites: [SyncNode]?
    }

    @Test func mergesLikeTheMac() throws {
        for c in try json([MergeCase].self, "merge.json") {
            var s = state(c.local, from: c.devices.map(\.id))
            // The lists that it starts with came from yet another device.
            for i in s.spaces.indices { s.spaces[i].elsewhere.shown = [:] }
            s.applyRemote(c.devices)
            #expect(s.spaces.map(\.name) == c.expected.map(\.name), "\(c.name)")
            for (got, want) in zip(s.spaces, c.expected) {
                #expect(s.syncTree(got.pinned) == want.tree, "\(c.name)")
                #expect(s.syncTree(got.kept) == want.kept, "\(c.name)")
                #expect(got.pinnedModified == want.modified, "\(c.name)")
            }
            #expect(s.syncTree(s.favorites.map(Node.tab)) == c.expected_favorites ?? [], "\(c.name)")
        }
    }

    @Test(arguments: ["generate-defaults.py", "generate-page-scripts.py", "strings.py"]) func madeFromTheMacs(_ script: String) throws {
        let p = Process()
        p.executableURL = URL(filePath: "/usr/bin/python3")
        p.arguments = [repo.appending(path: "ios/scripts/" + script).path, "--check"]
        try p.run()
        p.waitUntilExit()
        #expect(p.terminationStatus == 0, "run ios/scripts/\(script)")
    }
}
