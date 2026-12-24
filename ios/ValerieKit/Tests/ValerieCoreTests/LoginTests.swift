import Foundation
import Testing
@testable import ValerieCore

/// Stands in for the Keychain.
final class MemoryBox: LoginBox, @unchecked Sendable {
    struct Locked: Error {}
    var data: Data?
    var locked = false
    func read() throws -> Data? { if locked { throw Locked() }; return data }
    func write(_ new: Data) throws { if locked { throw Locked() }; data = new }
}

private let me = Login(vault: "Personal", origin: "https://a.example.com", username: "me")
private func synced(_ password: String, _ modified: Int, deleted: Bool = false, _ login: Login = me) -> SyncedLogin { SyncedLogin(login, password: password, modified: modified, deleted: deleted) }

/// `newest`, `import` and `export` of src/passwords.rs, with a computer's Keychain and its times.
private struct Computer {
    var saved: [String: SyncedLogin] = [:]
    var times: [String: (modified: Int, deleted: Bool)] = [:]

    private func later(than now: Int) -> Int { max(now, (times[me.id]?.modified ?? 0) + 1) }
    mutating func save(_ password: String, at now: Int) { (saved[me.id], times[me.id]) = (synced(password, 0), (later(than: now), false)) }
    mutating func delete(at now: Int) { (saved[me.id], times[me.id]) = (nil, (later(than: now), true)) }

    mutating func take(_ lists: [[SyncedLogin]]) {
        var best: [String: SyncedLogin] = [:]
        for e in lists.joined() where best[e.login.id].map({ e.modified > $0.modified }) ?? true { best[e.login.id] = e }
        for (id, e) in best where times[id].map({ e.modified > $0.modified }) ?? (saved[id] == nil || e.modified > 0) {
            saved[id] = e.deleted ? nil : e
            times[id] = (e.modified, e.deleted)
        }
    }

    var file: [SyncedLogin] {
        saved.map { synced($1.password, times[$0]?.modified ?? 0, $1.login) } + times.filter(\.value.deleted).map { _ in synced("", times[me.id]!.modified, deleted: true) }
    }
}

struct LoginMergeTests {
    private enum Step { case save(Int, String), delete(Int), sync(Int) }

    /// Two computers and a phone, on which things happen in this order. Returns what each has at the end.
    private func play(_ steps: [Step], sameTime: Bool) throws -> [String?] {
        var computers = [Computer(), Computer()], files: [[SyncedLogin]] = [[], [], []], now = 1_765_000_000
        let phone = Logins(box: MemoryBox())
        func sync(_ d: Int) throws {
            let others = files.indices.filter { $0 != d }.map { files[$0] }
            if d == 2 { files[2] = try phone.merge(own: files[2], others: others, vaults: ["Personal"]) } else {
                computers[d].take(others)
                files[d] = computers[d].file
            }
        }
        for s in steps {
            if !sameTime { now += 1 }
            switch s {
            case .save(2, let p): try phone.save(me, password: p, now: now)
            case .save(let d, let p): computers[d].save(p, at: now)
            case .delete(2): try phone.delete(me, now: now)
            case .delete(let d): computers[d].delete(at: now)
            case .sync(let d): try sync(d)
            }
        }
        for _ in 0..<3 { for d in 0..<3 { try sync(d) } }
        return [computers[0].saved[me.id]?.password, computers[1].saved[me.id]?.password, try phone.password(of: me)]
    }

    @Test func everyOrderEndsWithTheLastChange() throws {
        // Every order of a change, a deletion and a new save on every device, with every device's sync in between or not.
        for who in 0..<27 {
            let devices = [who % 3, who / 3 % 3, who / 9]
            for order in [[0, 1, 2], [0, 2, 1], [1, 0, 2], [1, 2, 0], [2, 0, 1], [2, 1, 0]] {
                for syncs in 0..<64 {
                    var steps: [Step] = [.save(0, "first")], last: String?
                    for (n, what) in order.enumerated() {
                        for d in 0..<2 where syncs >> (n * 2 + d) & 1 == 1 { steps += d == 0 ? [.sync(devices[n])] : [.sync(0), .sync(1), .sync(2)] }
                        let d = devices[n]
                        switch what {
                        case 0: (last, steps) = ("changed", steps + [.save(d, "changed")])
                        case 1: (last, steps) = (nil, steps + [.delete(d)])
                        default: (last, steps) = ("again", steps + [.save(d, "again")])
                        }
                    }
                    #expect(try play(steps, sameTime: false) == [last, last, last], "\(steps)")
                }
            }
        }
    }

    @Test func changesInOneSecondEndUpEqual() throws {
        var random = SystemRandomNumberGenerator()
        for _ in 0..<2000 {
            let steps: [Step] = (0..<8).map { n in
                let d = Int.random(in: 0..<3, using: &random)
                return [.save(d, "p\(n)"), .delete(d), .sync(d)].randomElement(using: &random)!
            }
            #expect(Set(try play(steps, sameTime: true)).count == 1, "\(steps)")
        }
        // Two computers saved at the same second: neither gives way by itself, and nothing is lost for good before the phone says which.
        #expect(try play([.save(0, "a"), .save(1, "b")], sameTime: true) == ["b", "b", "b"])
        #expect(try play([.save(0, "a"), .delete(1)], sameTime: true) == ["a", "a", "a"], "a login goes before a deletion")
    }

    @Test func aFastClockElsewhereDoesntUndoWhatYouDoHere() throws {
        let phone = Logins(box: MemoryBox())
        _ = try phone.merge(own: [], others: [[synced("ahead", 9000)]], vaults: ["Personal"])
        try phone.save(me, password: "mine", now: 100)
        #expect(try phone.merge(own: [], others: [[synced("ahead", 9000)]], vaults: ["Personal"]) == [synced("mine", 9001)])
        try phone.delete(me, now: 100)
        #expect(try phone.merge(own: [], others: [[synced("ahead", 9000)]], vaults: ["Personal"]) == [synced("", 9002, deleted: true)])
        _ = try phone.merge(own: [], others: [[synced("far", .max)]], vaults: ["Personal"])
        try phone.save(me, password: "still works", now: 100)
        #expect(try phone.password(of: me) == "still works")
    }

    @Test func aFastClockOnThePhoneDoesntUndoWhatAComputerDoes() throws {
        for deletes in [false, true] {
            let phone = Logins(box: MemoryBox())
            var computer = Computer()
            try phone.save(me, password: "ahead", now: 9000)
            computer.take([try phone.merge(own: [], others: [], vaults: ["Personal"])])
            #expect(computer.saved[me.id]?.password == "ahead")
            if deletes { computer.delete(at: 100) } else { computer.save("newer", at: 100) }
            let own = try phone.merge(own: [], others: [computer.file], vaults: ["Personal"])
            computer.take([own])
            #expect(try phone.password(of: me) == (deletes ? nil : "newer") && computer.saved[me.id]?.password == (deletes ? nil : "newer"))
        }
    }

    @Test func loginsFromBeforeTimesWereKept() throws {
        let phone = Logins(box: MemoryBox())
        #expect(try phone.merge(own: [], others: [[synced("a", 0)], [synced("b", 0)]], vaults: ["Personal"]) == [synced("a", 0)])
        #expect(try phone.merge(own: [], others: [[synced("b", 0)], [synced("a", 0)]], vaults: ["Personal"]) == [synced("a", 0)], "what's here stays")
        #expect(try phone.merge(own: [], others: [[synced("c", 1)]], vaults: ["Personal"]) == [synced("c", 1)])
    }

    @Test func onlyTheVaultsInTheSettingsComeIn() throws {
        let work = Login(vault: "Gone", origin: me.origin, username: "me"), phone = Logins(box: MemoryBox())
        #expect(try phone.merge(own: [synced("kept", 5, work)], others: [[synced("x", 9, work), synced("y", 9)]], vaults: ["Personal"]) == [synced("kept", 5, work), synced("y", 9)].sorted { $0.login.id < $1.login.id })
    }
}

struct LoginSyncTests {
    private let id = "ba9876543210"
    /// The repo of `setUp`, as one that logins went to before.
    private var home: String? { get throws { let kf = try json(Crypt.KeyFile.self, "rust-key.json"); return "me/sync\n\(kf.salt)\n\(kf.check)" } }
    private func setUp() async throws -> (URL, SyncEngine, Crypt.Key) {
        let folder = try temporaryFolder(), secrets = MemorySecrets(), kf = try json(Crypt.KeyFile.self, "rust-key.json")
        try FileManager.default.copyItem(at: fixture("rust-key.json"), to: folder.appending(path: "sync-key.json"))
        let engine = SyncEngine(backend: FolderSyncBackend(folder: folder), secrets: secrets, deviceID: id)
        try await engine.unlock(kf, passphrase: passphrase, iCloud: false)
        return (folder, engine, try Crypt.unlock(kf, passphrase: passphrase))
    }
    private func put(_ list: some Encodable, _ device: String, _ folder: URL, _ key: Crypt.Key) throws {
        try Data(Crypt.seal(key, JSONEncoder().encode(list))).write(to: folder.appending(path: "devices/\(device).passwords.enc"))
    }
    private func own(_ folder: URL, _ key: Crypt.Key) throws -> [SyncedLogin] {
        try JSONDecoder().decode([SyncedLogin].self, from: Data(Crypt.open(key, Data(contentsOf: folder.appending(path: "devices/\(id).passwords.enc")))))
    }

    @Test func opensWhatTheMacSealedAndTheOtherWay() throws {
        let plain = try json([SyncedLogin].self, "passwords.json")
        #expect(plain.count == 4 && plain.contains { $0.deleted && $0.password.isEmpty } && plain.contains { $0.password == "pä\"ss\\wörd ☕" })
        for (key, file) in [("rust-key.json", "rust-passwords.json.enc"), ("swift-key.json", "swift-passwords.json.enc")] {
            let key = try Crypt.unlock(json(Crypt.KeyFile.self, key), passphrase: passphrase)
            #expect(try JSONDecoder().decode([SyncedLogin].self, from: Data(Crypt.open(key, Data(contentsOf: fixture(file))))) == plain)
        }
    }

    /// `WRITE_LOGIN_FIXTURE=1 swift test --filter writesLogins` writes what the phone seals, for `cargo test ios_compat` to open.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["WRITE_LOGIN_FIXTURE"] != nil)) func writesLogins() throws {
        let key = try Crypt.unlock(json(Crypt.KeyFile.self, "swift-key.json"), passphrase: passphrase)
        try Data(Crypt.seal(key, JSONEncoder().encode(json([SyncedLogin].self, "passwords.json")))).write(to: fixture("swift-passwords.json.enc"))
    }

    @Test func aFileThatDoesntOpenIsSkipped() async throws {
        let (folder, engine, key) = try await setUp()
        defer { try? FileManager.default.removeItem(at: folder) }
        let phone = Logins(box: MemoryBox())
        try phone.save(me, password: "mine", now: 5)
        try put([synced("theirs", 3, Login(vault: "Personal", origin: "https://b.example.com", username: "me"))], "aaaaaaaaaaaa", folder, key)
        try Data("junk".utf8).write(to: folder.appending(path: "devices/bbbbbbbbbbbb.passwords.enc"))
        try put(["a": "new shape"], "cccccccccccc", folder, key)
        try Data("junk".utf8).write(to: folder.appending(path: "devices/\(id).passwords.enc"))
        #expect(try await engine.syncPasswords(phone, after: engine.read(passwords: true), repo: "me/sync", agreed: home, vaults: ["Personal"], device: "Phone") == .written)
        #expect(try own(folder, key).map(\.password).sorted() == ["mine", "theirs"])
        #expect(try await engine.syncPasswords(phone, after: engine.read(passwords: true), repo: "me/sync", agreed: home, vaults: ["Personal"], device: "Phone") == .unchanged)
        let raw = try Data(contentsOf: folder.appending(path: "devices/\(id).passwords.enc"))
        #expect(raw.prefix(4) == Data("VLR1".utf8) && !raw.contains(Data("example.com".utf8)))
    }

    @Test func aPhoneThatKnowsNothingWritesNothingAway() async throws {
        let (folder, engine, key) = try await setUp()
        defer { try? FileManager.default.removeItem(at: folder) }
        // Nothing anywhere: no file.
        let box = MemoryBox(), phone = Logins(box: box)
        #expect(try await engine.syncPasswords(phone, after: engine.read(passwords: true), repo: "me/sync", agreed: home, vaults: ["Personal"], device: "Phone") == .unchanged)
        #expect(!FileManager.default.fileExists(atPath: folder.appending(path: "devices/\(id).passwords.enc").path))
        // Set up anew: its own file gives back what it had, and stays as it was.
        try put([synced("was here", 5)], id, folder, key)
        #expect(try await engine.syncPasswords(phone, after: engine.read(passwords: true), repo: "me/sync", agreed: home, vaults: ["Personal"], device: "Phone") == .unchanged)
        #expect(try phone.password(of: me) == "was here")
        // Locked, or a Keychain that doesn't answer: nothing is written.
        box.locked = true
        await #expect(throws: MemoryBox.Locked.self) { try await engine.syncPasswords(phone, after: engine.read(passwords: true), repo: "me/sync", agreed: home, vaults: ["Personal"], device: "Phone") }
        #expect(try own(folder, key) == [synced("was here", 5)])
        // Something else than logins in the Keychain isn't taken for "none".
        (box.locked, box.data) = (false, Data("junk".utf8))
        await #expect(throws: (any Error).self) { try await engine.syncPasswords(phone, after: engine.read(passwords: true), repo: "me/sync", agreed: home, vaults: ["Personal"], device: "Phone") }
        #expect(throws: (any Error).self) { try phone.save(me, password: "x") }
        #expect(box.data == Data("junk".utf8))
        // This phone's own file from a newer version stays.
        box.data = nil
        try put(["a": "new shape"], id, folder, key)
        #expect(try await engine.syncPasswords(phone, after: engine.read(passwords: true), repo: "me/sync", agreed: home, vaults: ["Personal"], device: "Phone") == .withheld)
    }

    /// Somebody who holds your phone could set up sync with a repo and a passphrase of their own.
    @Test func anotherRepoOrKeyGetsNothingBeforeYouAgree() async throws {
        let (folder, engine, key) = try await setUp()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "devices/\(id).passwords.enc"), phone = Logins(box: MemoryBox())
        func sync(_ repo: String, _ agreed: String?) async throws -> ValerieCore.Published { try await engine.syncPasswords(phone, after: engine.read(passwords: true), repo: repo, agreed: agreed, vaults: ["Personal"], device: "Phone") }
        try phone.save(me, password: "mine", now: 5)
        try put([synced("theirs", 9)], "aaaaaaaaaaaa", folder, key)
        let reading = try await engine.read(passwords: true)
        #expect(try reading.home(in: "me/sync") == home)
        for agreed in [nil, reading.home(in: "me/other"), reading.home(in: "me/sync").map { $0 + "0" }] {
            #expect(try await sync("me/sync", agreed) == .asks)
        }
        #expect(!FileManager.default.fileExists(atPath: file.path), "written before you agreed")
        #expect(try phone.password(of: me) == "mine", "changed by a repo that you didn't agree to")
        #expect(try await sync("me/sync", home) == .written)
        #expect(try phone.password(of: me) == "theirs")
        // With nothing to lose there's nothing to ask, but a deleted login still says where you had one.
        let fresh = Logins(box: MemoryBox())
        #expect(try await engine.syncPasswords(fresh, after: reading, repo: "me/sync", agreed: nil, vaults: ["Personal"], device: "Phone") != .asks)
        let deleted = Logins(box: MemoryBox())
        try deleted.save(me, password: "x", now: 5)
        try deleted.delete(me, now: 6)
        #expect(try await engine.syncPasswords(deleted, after: reading, repo: "me/sync", agreed: nil, vaults: ["Personal"], device: "Phone") == .asks)
        // Without the key there's no repo to agree to.
        let locked = try await SyncEngine(backend: FolderSyncBackend(folder: folder), secrets: MemorySecrets(), deviceID: id).read(passwords: true)
        #expect(locked.home(in: "me/sync") == nil)
    }

    /// Turned on again while a reading without them was on its way.
    @Test func aFileThatWasntReadIsntWrittenOver() async throws {
        let (folder, engine, key) = try await setUp()
        defer { try? FileManager.default.removeItem(at: folder) }
        let phone = Logins(box: MemoryBox())
        try phone.save(me, password: "new", now: 9)
        let old = [synced("only here", 5, Login(vault: "Personal", origin: "https://b.example.com", username: "me"))]
        try put(old, id, folder, key)
        #expect(try await engine.syncPasswords(phone, after: engine.read(), repo: "me/sync", agreed: home, vaults: ["Personal"], device: "Phone") == .withheld)
        #expect(try own(folder, key) == old)
        #expect(try await engine.syncPasswords(phone, after: engine.read(passwords: true), repo: "me/sync", agreed: home, vaults: ["Personal"], device: "Phone") == .written)
        #expect(try own(folder, key).map(\.password).sorted() == ["new", "only here"])
    }

    @Test func passwordFilesAreOnlyReadWhenAskedFor() async throws {
        let (folder, engine, key) = try await setUp()
        defer { try? FileManager.default.removeItem(at: folder) }
        try put([synced("theirs", 3)], "aaaaaaaaaaaa", folder, key)
        #expect(try await engine.read().passwords.isEmpty)
        #expect(try await engine.read(passwords: true).passwords.count == 1)
        // Without the key nothing is opened or written.
        let locked = SyncEngine(backend: FolderSyncBackend(folder: folder), secrets: MemorySecrets(), deviceID: id)
        #expect(try await locked.syncPasswords(Logins(box: MemoryBox()), after: locked.read(passwords: true), repo: "me/sync", agreed: home, vaults: ["Personal"], device: "Phone") == .withheld)
    }
}

struct LoginTests {
    private let vaults = ["Personal", "Shared"]

    @Test func offersOnlyThisSitesLogins() throws {
        let logins = Logins(box: MemoryBox())
        for (vault, origin) in [("Shared", me.origin), ("Personal", me.origin), ("Work", me.origin), ("Personal", "https://example.com"), ("Personal", "http://a.example.com"), ("Personal", "https://a.example.com:8443")] {
            try logins.save(Login(vault: vault, origin: origin, username: "me"), password: "p")
        }
        #expect(try logins.offered(for: me.origin, in: vaults).map(\.vault) == ["Personal", "Shared"])
        try logins.delete(me)
        #expect(try logins.offered(for: me.origin, in: ["Personal"]).isEmpty && logins.password(of: me) == nil)
        #expect(try logins.all().count == 5)
    }

    @Test func offersToSaveOnlyWhatIsNew() throws {
        let logins = Logins(box: MemoryBox())
        func offer(_ name: String, _ password: String) throws -> String? { try logins.offer(username: name, password: password, origin: me.origin, vaults: vaults).map { "\($0.isNew ? "save" : "update") \($0.login.username) in \($0.login.vault)" } }
        #expect(try offer("me", "one") == "save me in Personal")
        try logins.save(Login(vault: "Shared", origin: me.origin, username: "me"), password: "one")
        #expect(try offer("me", "one") == nil && offer("", "one") == nil)
        #expect(try offer("me", "two") == "update me in Shared" && offer("", "two") == "update me in Shared")
        #expect(try offer("you", "two") == "save you in Personal")
        #expect(try offer("me", "") == nil && offer("me", String(repeating: "x", count: 1025)) == nil && offer("a\nb", "x") == nil)
        #expect(try logins.offer(username: "me", password: "x", origin: me.origin, vaults: []) == nil)
    }

    @Test func aChangedNameLeavesTheOldOneDeleted() throws {
        let box = MemoryBox(), logins = Logins(box: box), new = Login(vault: "Personal", origin: me.origin, username: "new")
        try logins.save(me, password: "p", now: 5)
        #expect(try logins.save(new, password: "p", replacing: me, now: 6))
        #expect(try logins.all() == [new] && logins.merge(own: [], others: [], vaults: []) == [synced("", 6, deleted: true), synced("p", 6, new)])
        try logins.save(me, password: "q", now: 7)
        #expect(try !logins.save(new, password: "q", replacing: me, now: 8), "another login isn't overwritten")
        #expect(try logins.password(of: new) == "p" && logins.password(of: me) == "q")
    }

    @Test func anOpenEditorDoesntUndoASync() throws {
        let logins = Logins(box: MemoryBox()), new = Login(vault: "Personal", origin: me.origin, username: "new")
        try logins.save(me, password: "old", now: 5)
        // The name changed here, the password on a computer: both stay.
        _ = try logins.merge(own: [], others: [[synced("from a computer", 9)]], vaults: ["Personal"])
        #expect(try logins.edit(me, to: new, password: "old", seen: "old", now: 10) == .saved)
        #expect(try logins.password(of: new) == "from a computer" && logins.password(of: me) == nil)
        // Both changed the password: you hear of it first.
        _ = try logins.merge(own: [], others: [[synced("again", 20, new)]], vaults: ["Personal"])
        #expect(try logins.edit(new, to: new, password: "typed", seen: "from a computer", now: 21) == .changedMeanwhile)
        #expect(try logins.password(of: new) == "again")
        #expect(try logins.edit(new, to: new, password: "typed", seen: "again", now: 22) == .saved && logins.password(of: new) == "typed")
        // Deleted meanwhile.
        try logins.delete(new, now: 30)
        #expect(try logins.edit(new, to: new, password: "typed", seen: "typed", now: 31) == .changedMeanwhile && logins.password(of: new) == nil)
        #expect(try logins.edit(new, to: new, password: "typed", seen: "", now: 32) == .saved && logins.password(of: new) == "typed")
        try logins.save(me, password: "p", now: 40)
        #expect(try logins.edit(me, to: new, password: "p", seen: "p", now: 41) == .nameTaken && logins.password(of: me) == "p")
    }

    @Test func cookiesAndLoginsHaveOneProfile() {
        let c = AppConfig(yaml: "profiles: [{name: Me}, {name: Job}]\nspaces: [{name: Office, profile: Job}, {name: Home}]\npasswords: {other_spaces: false}")
        func space(_ name: String, _ kind: Space.Kind) -> Space { var s = Space(name: name); s.kind = kind; return s }
        // Mobile and private tabs have the first space's, which isn't the first profile here.
        for s in [space("Office", .shared), space("Mobile", .mobile), space("Private", .private), space("Home", .mobile)] {
            #expect(c.profile(of: s) == "Job" && c.logins.offered(for: c.profile(of: s)) == ["Job"], "\(s.name)")
        }
        #expect(c.profile(of: space("Home", .shared)) == "Home" && c.logins.vaults(of: "Home") == ["Me"], "a space without a profile keeps its cookies")
    }

    @Test func settingsAndVaults() {
        let c = AppConfig(yaml: "profiles: [{name: Me}, {name: Job}]\nspaces: [{name: Home}, {name: Office, profile: Job}]\npasswords: {shared: [{name: Both, profiles: [Me, Job]}, {name: Team, profiles: [Job]}]}").logins
        #expect(c.vaults == ["Me", "Job", "Both", "Team"] && c.vaults(of: "Home") == ["Me", "Both"] && c.vaults(of: "Job") == ["Job", "Both", "Team"])
        #expect(c.vaults(of: "Me") == ["Me", "Both"] && c.offered(for: "Me") == ["Me", "Both", "Job", "Team"])
        #expect(c.enabled && c.fills && c.offersToSave && c.needsFaceID && c.syncs && c.offerSeconds == 30)
        let off = AppConfig(yaml: "passwords: {enabled: false, other_spaces: false}\nmobile: {passwords: {face_id: false}}").logins
        #expect(!off.enabled && !off.fills && !off.offersToSave && !off.syncs && !off.needsFaceID && off.offered(for: "Personal") == ["Personal"])
        #expect(!AppConfig(yaml: "sync: {encrypt: false}").logins.syncs && !AppConfig(yaml: "sync: {passwords: false}").logins.syncs)
        #expect(!AppConfig(yaml: "mobile: {passwords: {fill: false}}").logins.fills && !AppConfig(yaml: "mobile: {passwords: {offer_to_save: false}}").logins.offersToSave)
    }

    @Test func sitesAreWrittenAsTheDesktopWritesThem() {
        #expect(Logins.origin(of: "https://Accounts.Example.com:443/a?b#c") == "https://accounts.example.com")
        #expect(Logins.origin(of: "http://example.com:8080/") == "http://example.com:8080")
        #expect(Logins.origin(of: "http://[::1]:80/") == "http://[::1]")
        #expect(Logins.origin(of: "https://münchen.example/") == "https://xn--mnchen-3ya.example")
        #expect(Logins.origin(of: "https://good.example@evil.example/") == "https://evil.example")
        #expect(Logins.origin(of: "about:blank") == nil && Logins.origin(of: "file:///a") == nil && Logins.origin(of: "") == nil)
        #expect(Logins.origin(scheme: "https", host: "", port: 0) == nil)
        #expect(Logins.origin(scheme: "https", host: "a.example", port: 0) == "https://a.example")
        for safe in ["https://a.example", "http://localhost:3000", "http://127.0.0.1:81", "http://[::1]:81", "http://app.localhost"] { #expect(Logins.isSafe(safe), "\(safe)") }
        for not in ["http://a.example", "http://localhost.example", "http://127.0.0.1.example", "http://notlocalhost", "ftp://localhost", ""] { #expect(!Logins.isSafe(not), "\(not)") }
    }

    @Test func strongPasswords() {
        let many = (0..<200).map { _ in Logins.strongPassword() }
        #expect(Set(many).count == 200)
        for p in many {
            #expect(p.count == 23 && p.split(separator: "-").map(\.count) == [5, 5, 5, 5])
            #expect(p.contains(where: \.isUppercase) && p.contains(where: \.isLowercase) && p.contains(where: \.isNumber) && !p.contains { "0O1lI".contains($0) })
        }
    }
}
import Foundation
import Testing
@testable import ValerieCore

/// Stands in for the Keychain.
final class MemoryBox: LoginBox, @unchecked Sendable {
    struct Locked: Error {}
    var data: Data?
    var locked = false
    func read() throws -> Data? { if locked { throw Locked() }; return data }
    func write(_ new: Data) throws { if locked { throw Locked() }; data = new }
}

private let me = Login(vault: "Personal", origin: "https://a.example.com", username: "me")
private func synced(_ password: String, _ modified: Int, deleted: Bool = false, _ login: Login = me) -> SyncedLogin { SyncedLogin(login, password: password, modified: modified, deleted: deleted) }

/// `newest`, `import` and `export` of src/passwords.rs, with a computer's Keychain and its times.
private struct Computer {
    var saved: [String: SyncedLogin] = [:]
    var times: [String: (modified: Int, deleted: Bool)] = [:]

    private func later(than now: Int) -> Int { max(now, (times[me.id]?.modified ?? 0) + 1) }
    mutating func save(_ password: String, at now: Int) { (saved[me.id], times[me.id]) = (synced(password, 0), (later(than: now), false)) }
    mutating func delete(at now: Int) { (saved[me.id], times[me.id]) = (nil, (later(than: now), true)) }

    mutating func take(_ lists: [[SyncedLogin]]) {
        var best: [String: SyncedLogin] = [:]
        for e in lists.joined() where best[e.login.id].map({ e.modified > $0.modified }) ?? true { best[e.login.id] = e }
        for (id, e) in best where times[id].map({ e.modified > $0.modified }) ?? (saved[id] == nil || e.modified > 0) {
            saved[id] = e.deleted ? nil : e
            times[id] = (e.modified, e.deleted)
        }
    }

    var file: [SyncedLogin] {
        saved.map { synced($1.password, times[$0]?.modified ?? 0, $1.login) } + times.filter(\.value.deleted).map { _ in synced("", times[me.id]!.modified, deleted: true) }
    }
}

struct LoginMergeTests {
    private enum Step { case save(Int, String), delete(Int), sync(Int) }

    /// Two computers and a phone, on which things happen in this order. Returns what each has at the end.
    private func play(_ steps: [Step], sameTime: Bool) throws -> [String?] {
        var computers = [Computer(), Computer()], files: [[SyncedLogin]] = [[], [], []], now = 1_765_000_000
        let phone = Logins(box: MemoryBox())
        func sync(_ d: Int) throws {
            let others = files.indices.filter { $0 != d }.map { files[$0] }
            if d == 2 { files[2] = try phone.merge(own: files[2], others: others, vaults: ["Personal"]) } else {
                computers[d].take(others)
                files[d] = computers[d].file
            }
        }
        for s in steps {
            if !sameTime { now += 1 }
            switch s {
            case .save(2, let p): try phone.save(me, password: p, now: now)
            case .save(let d, let p): computers[d].save(p, at: now)
            case .delete(2): try phone.delete(me, now: now)
            case .delete(let d): computers[d].delete(at: now)
            case .sync(let d): try sync(d)
            }
        }
        for _ in 0..<3 { for d in 0..<3 { try sync(d) } }
        return [computers[0].saved[me.id]?.password, computers[1].saved[me.id]?.password, try phone.password(of: me)]
    }

    @Test func everyOrderEndsWithTheLastChange() throws {
        // Every order of a change, a deletion and a new save on every device, with every device's sync in between or not.
        for who in 0..<27 {
            let devices = [who % 3, who / 3 % 3, who / 9]
            for order in [[0, 1, 2], [0, 2, 1], [1, 0, 2], [1, 2, 0], [2, 0, 1], [2, 1, 0]] {
                for syncs in 0..<64 {
                    var steps: [Step] = [.save(0, "first")], last: String?
                    for (n, what) in order.enumerated() {
                        for d in 0..<2 where syncs >> (n * 2 + d) & 1 == 1 { steps += d == 0 ? [.sync(devices[n])] : [.sync(0), .sync(1), .sync(2)] }
                        let d = devices[n]
                        switch what {
                        case 0: (last, steps) = ("changed", steps + [.save(d, "changed")])
                        case 1: (last, steps) = (nil, steps + [.delete(d)])
                        default: (last, steps) = ("again", steps + [.save(d, "again")])
                        }
                    }
                    #expect(try play(steps, sameTime: false) == [last, last, last], "\(steps)")
                }
            }
        }
    }

    @Test func changesInOneSecondEndUpEqual() throws {
        var random = SystemRandomNumberGenerator()
        for _ in 0..<2000 {
            let steps: [Step] = (0..<8).map { n in
                let d = Int.random(in: 0..<3, using: &random)
                return [.save(d, "p\(n)"), .delete(d), .sync(d)].randomElement(using: &random)!
            }
            #expect(Set(try play(steps, sameTime: true)).count == 1, "\(steps)")
        }
        // Two computers saved at the same second: neither gives way by itself, and nothing is lost for good before the phone says which.
        #expect(try play([.save(0, "a"), .save(1, "b")], sameTime: true) == ["b", "b", "b"])
        #expect(try play([.save(0, "a"), .delete(1)], sameTime: true) == ["a", "a", "a"], "a login goes before a deletion")
    }

    @Test func aFastClockElsewhereDoesntUndoWhatYouDoHere() throws {
        let phone = Logins(box: MemoryBox())
        _ = try phone.merge(own: [], others: [[synced("ahead", 9000)]], vaults: ["Personal"])
        try phone.save(me, password: "mine", now: 100)
        #expect(try phone.merge(own: [], others: [[synced("ahead", 9000)]], vaults: ["Personal"]) == [synced("mine", 9001)])
        try phone.delete(me, now: 100)
        #expect(try phone.merge(own: [], others: [[synced("ahead", 9000)]], vaults: ["Personal"]) == [synced("", 9002, deleted: true)])
        _ = try phone.merge(own: [], others: [[synced("far", .max)]], vaults: ["Personal"])
        try phone.save(me, password: "still works", now: 100)
        #expect(try phone.password(of: me) == "still works")
    }

    @Test func aFastClockOnThePhoneDoesntUndoWhatAComputerDoes() throws {
        for deletes in [false, true] {
            let phone = Logins(box: MemoryBox())
            var computer = Computer()
            try phone.save(me, password: "ahead", now: 9000)
            computer.take([try phone.merge(own: [], others: [], vaults: ["Personal"])])
            #expect(computer.saved[me.id]?.password == "ahead")
            if deletes { computer.delete(at: 100) } else { computer.save("newer", at: 100) }
            let own = try phone.merge(own: [], others: [computer.file], vaults: ["Personal"])
            computer.take([own])
            #expect(try phone.password(of: me) == (deletes ? nil : "newer") && computer.saved[me.id]?.password == (deletes ? nil : "newer"))
        }
    }

    @Test func loginsFromBeforeTimesWereKept() throws {
        let phone = Logins(box: MemoryBox())
        #expect(try phone.merge(own: [], others: [[synced("a", 0)], [synced("b", 0)]], vaults: ["Personal"]) == [synced("a", 0)])
        #expect(try phone.merge(own: [], others: [[synced("b", 0)], [synced("a", 0)]], vaults: ["Personal"]) == [synced("a", 0)], "what's here stays")
        #expect(try phone.merge(own: [], others: [[synced("c", 1)]], vaults: ["Personal"]) == [synced("c", 1)])
    }

    @Test func onlyTheVaultsInTheSettingsComeIn() throws {
        let work = Login(vault: "Gone", origin: me.origin, username: "me"), phone = Logins(box: MemoryBox())
        #expect(try phone.merge(own: [synced("kept", 5, work)], others: [[synced("x", 9, work), synced("y", 9)]], vaults: ["Personal"]) == [synced("kept", 5, work), synced("y", 9)].sorted { $0.login.id < $1.login.id })
    }
}

struct LoginSyncTests {
    private let id = "ba9876543210"
    /// The repo of `setUp`, as one that logins went to before.
    private var home: String? { get throws { let kf = try json(Crypt.KeyFile.self, "rust-key.json"); return "me/sync\n\(kf.salt)\n\(kf.check)" } }
    private func setUp() async throws -> (URL, SyncEngine, Crypt.Key) {
        let folder = try temporaryFolder(), secrets = MemorySecrets(), kf = try json(Crypt.KeyFile.self, "rust-key.json")
        try FileManager.default.copyItem(at: fixture("rust-key.json"), to: folder.appending(path: "sync-key.json"))
        let engine = SyncEngine(backend: FolderSyncBackend(folder: folder), secrets: secrets, deviceID: id)
        try await engine.unlock(kf, passphrase: passphrase, iCloud: false)
        return (folder, engine, try Crypt.unlock(kf, passphrase: passphrase))
    }
    private func put(_ list: some Encodable, _ device: String, _ folder: URL, _ key: Crypt.Key) throws {
        try Data(Crypt.seal(key, JSONEncoder().encode(list))).write(to: folder.appending(path: "devices/\(device).passwords.enc"))
    }
    private func own(_ folder: URL, _ key: Crypt.Key) throws -> [SyncedLogin] {
        try JSONDecoder().decode([SyncedLogin].self, from: Data(Crypt.open(key, Data(contentsOf: folder.appending(path: "devices/\(id).passwords.enc")))))
    }

    @Test func opensWhatTheMacSealedAndTheOtherWay() throws {
        let plain = try json([SyncedLogin].self, "passwords.json")
        #expect(plain.count == 4 && plain.contains { $0.deleted && $0.password.isEmpty } && plain.contains { $0.password == "pä\"ss\\wörd ☕" })
        for (key, file) in [("rust-key.json", "rust-passwords.json.enc"), ("swift-key.json", "swift-passwords.json.enc")] {
            let key = try Crypt.unlock(json(Crypt.KeyFile.self, key), passphrase: passphrase)
            #expect(try JSONDecoder().decode([SyncedLogin].self, from: Data(Crypt.open(key, Data(contentsOf: fixture(file))))) == plain)
        }
    }

    /// `WRITE_LOGIN_FIXTURE=1 swift test --filter writesLogins` writes what the phone seals, for `cargo test ios_compat` to open.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["WRITE_LOGIN_FIXTURE"] != nil)) func writesLogins() throws {
        let key = try Crypt.unlock(json(Crypt.KeyFile.self, "swift-key.json"), passphrase: passphrase)
        try Data(Crypt.seal(key, JSONEncoder().encode(json([SyncedLogin].self, "passwords.json")))).write(to: fixture("swift-passwords.json.enc"))
    }

    @Test func aFileThatDoesntOpenIsSkipped() async throws {
        let (folder, engine, key) = try await setUp()
        defer { try? FileManager.default.removeItem(at: folder) }
        let phone = Logins(box: MemoryBox())
        try phone.save(me, password: "mine", now: 5)
        try put([synced("theirs", 3, Login(vault: "Personal", origin: "https://b.example.com", username: "me"))], "aaaaaaaaaaaa", folder, key)
        try Data("junk".utf8).write(to: folder.appending(path: "devices/bbbbbbbbbbbb.passwords.enc"))
        try put(["a": "new shape"], "cccccccccccc", folder, key)
        try Data("junk".utf8).write(to: folder.appending(path: "devices/\(id).passwords.enc"))
        #expect(try await engine.syncPasswords(phone, after: engine.read(passwords: true), repo: "me/sync", agreed: home, vaults: ["Personal"], device: "Phone") == .written)
        #expect(try own(folder, key).map(\.password).sorted() == ["mine", "theirs"])
        #expect(try await engine.syncPasswords(phone, after: engine.read(passwords: true), repo: "me/sync", agreed: home, vaults: ["Personal"], device: "Phone") == .unchanged)
        let raw = try Data(contentsOf: folder.appending(path: "devices/\(id).passwords.enc"))
        #expect(raw.prefix(4) == Data("VLR1".utf8) && !raw.contains(Data("example.com".utf8)))
    }

    @Test func aPhoneThatKnowsNothingWritesNothingAway() async throws {
        let (folder, engine, key) = try await setUp()
        defer { try? FileManager.default.removeItem(at: folder) }
        // Nothing anywhere: no file.
        let box = MemoryBox(), phone = Logins(box: box)
        #expect(try await engine.syncPasswords(phone, after: engine.read(passwords: true), repo: "me/sync", agreed: home, vaults: ["Personal"], device: "Phone") == .unchanged)
        #expect(!FileManager.default.fileExists(atPath: folder.appending(path: "devices/\(id).passwords.enc").path))
        // Set up anew: its own file gives back what it had, and stays as it was.
        try put([synced("was here", 5)], id, folder, key)
        #expect(try await engine.syncPasswords(phone, after: engine.read(passwords: true), repo: "me/sync", agreed: home, vaults: ["Personal"], device: "Phone") == .unchanged)
        #expect(try phone.password(of: me) == "was here")
        // Locked, or a Keychain that doesn't answer: nothing is written.
        box.locked = true
        await #expect(throws: MemoryBox.Locked.self) { try await engine.syncPasswords(phone, after: engine.read(passwords: true), repo: "me/sync", agreed: home, vaults: ["Personal"], device: "Phone") }
        #expect(try own(folder, key) == [synced("was here", 5)])
        // Something else than logins in the Keychain isn't taken for "none".
        (box.locked, box.data) = (false, Data("junk".utf8))
        await #expect(throws: (any Error).self) { try await engine.syncPasswords(phone, after: engine.read(passwords: true), repo: "me/sync", agreed: home, vaults: ["Personal"], device: "Phone") }
        #expect(throws: (any Error).self) { try phone.save(me, password: "x") }
        #expect(box.data == Data("junk".utf8))
        // This phone's own file from a newer version stays.
        box.data = nil
        try put(["a": "new shape"], id, folder, key)
        #expect(try await engine.syncPasswords(phone, after: engine.read(passwords: true), repo: "me/sync", agreed: home, vaults: ["Personal"], device: "Phone") == .withheld)
    }

    /// Somebody who holds your phone could set up sync with a repo and a passphrase of their own.
    @Test func anotherRepoOrKeyGetsNothingBeforeYouAgree() async throws {
        let (folder, engine, key) = try await setUp()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "devices/\(id).passwords.enc"), phone = Logins(box: MemoryBox())
        func sync(_ repo: String, _ agreed: String?) async throws -> ValerieCore.Published { try await engine.syncPasswords(phone, after: engine.read(passwords: true), repo: repo, agreed: agreed, vaults: ["Personal"], device: "Phone") }
        try phone.save(me, password: "mine", now: 5)
        try put([synced("theirs", 9)], "aaaaaaaaaaaa", folder, key)
        let reading = try await engine.read(passwords: true)
        #expect(try reading.home(in: "me/sync") == home)
        for agreed in [nil, reading.home(in: "me/other"), reading.home(in: "me/sync").map { $0 + "0" }] {
            #expect(try await sync("me/sync", agreed) == .asks)
        }
        #expect(!FileManager.default.fileExists(atPath: file.path), "written before you agreed")
        #expect(try phone.password(of: me) == "mine", "changed by a repo that you didn't agree to")
        #expect(try await sync("me/sync", home) == .written)
        #expect(try phone.password(of: me) == "theirs")
        // With nothing to lose there's nothing to ask, but a deleted login still says where you had one.
        let fresh = Logins(box: MemoryBox())
        #expect(try await engine.syncPasswords(fresh, after: reading, repo: "me/sync", agreed: nil, vaults: ["Personal"], device: "Phone") != .asks)
        let deleted = Logins(box: MemoryBox())
        try deleted.save(me, password: "x", now: 5)
        try deleted.delete(me, now: 6)
        #expect(try await engine.syncPasswords(deleted, after: reading, repo: "me/sync", agreed: nil, vaults: ["Personal"], device: "Phone") == .asks)
        // Without the key there's no repo to agree to.
        let locked = try await SyncEngine(backend: FolderSyncBackend(folder: folder), secrets: MemorySecrets(), deviceID: id).read(passwords: true)
        #expect(locked.home(in: "me/sync") == nil)
    }

    /// Turned on again while a reading without them was on its way.
    @Test func aFileThatWasntReadIsntWrittenOver() async throws {
        let (folder, engine, key) = try await setUp()
        defer { try? FileManager.default.removeItem(at: folder) }
        let phone = Logins(box: MemoryBox())
        try phone.save(me, password: "new", now: 9)
        let old = [synced("only here", 5, Login(vault: "Personal", origin: "https://b.example.com", username: "me"))]
        try put(old, id, folder, key)
        #expect(try await engine.syncPasswords(phone, after: engine.read(), repo: "me/sync", agreed: home, vaults: ["Personal"], device: "Phone") == .withheld)
        #expect(try own(folder, key) == old)
        #expect(try await engine.syncPasswords(phone, after: engine.read(passwords: true), repo: "me/sync", agreed: home, vaults: ["Personal"], device: "Phone") == .written)
        #expect(try own(folder, key).map(\.password).sorted() == ["new", "only here"])
    }

    @Test func passwordFilesAreOnlyReadWhenAskedFor() async throws {
        let (folder, engine, key) = try await setUp()
        defer { try? FileManager.default.removeItem(at: folder) }
        try put([synced("theirs", 3)], "aaaaaaaaaaaa", folder, key)
        #expect(try await engine.read().passwords.isEmpty)
        #expect(try await engine.read(passwords: true).passwords.count == 1)
        // Without the key nothing is opened or written.
        let locked = SyncEngine(backend: FolderSyncBackend(folder: folder), secrets: MemorySecrets(), deviceID: id)
        #expect(try await locked.syncPasswords(Logins(box: MemoryBox()), after: locked.read(passwords: true), repo: "me/sync", agreed: home, vaults: ["Personal"], device: "Phone") == .withheld)
    }
}

struct LoginTests {
    private let vaults = ["Personal", "Shared"]

    @Test func offersOnlyThisSitesLogins() throws {
        let logins = Logins(box: MemoryBox())
        for (vault, origin) in [("Shared", me.origin), ("Personal", me.origin), ("Work", me.origin), ("Personal", "https://example.com"), ("Personal", "http://a.example.com"), ("Personal", "https://a.example.com:8443")] {
            try logins.save(Login(vault: vault, origin: origin, username: "me"), password: "p")
        }
        #expect(try logins.offered(for: me.origin, in: vaults).map(\.vault) == ["Personal", "Shared"])
        try logins.delete(me)
        #expect(try logins.offered(for: me.origin, in: ["Personal"]).isEmpty && logins.password(of: me) == nil)
        #expect(try logins.all().count == 5)
    }

    @Test func offersToSaveOnlyWhatIsNew() throws {
        let logins = Logins(box: MemoryBox())
        func offer(_ name: String, _ password: String) throws -> String? { try logins.offer(username: name, password: password, origin: me.origin, vaults: vaults).map { "\($0.isNew ? "save" : "update") \($0.login.username) in \($0.login.vault)" } }
        #expect(try offer("me", "one") == "save me in Personal")
        try logins.save(Login(vault: "Shared", origin: me.origin, username: "me"), password: "one")
        #expect(try offer("me", "one") == nil && offer("", "one") == nil)
        #expect(try offer("me", "two") == "update me in Shared" && offer("", "two") == "update me in Shared")
        #expect(try offer("you", "two") == "save you in Personal")
        #expect(try offer("me", "") == nil && offer("me", String(repeating: "x", count: 1025)) == nil && offer("a\nb", "x") == nil)
        #expect(try logins.offer(username: "me", password: "x", origin: me.origin, vaults: []) == nil)
    }

    @Test func aChangedNameLeavesTheOldOneDeleted() throws {
        let box = MemoryBox(), logins = Logins(box: box), new = Login(vault: "Personal", origin: me.origin, username: "new")
        try logins.save(me, password: "p", now: 5)
        #expect(try logins.save(new, password: "p", replacing: me, now: 6))
        #expect(try logins.all() == [new] && logins.merge(own: [], others: [], vaults: []) == [synced("", 6, deleted: true), synced("p", 6, new)])
        try logins.save(me, password: "q", now: 7)
        #expect(try !logins.save(new, password: "q", replacing: me, now: 8), "another login isn't overwritten")
        #expect(try logins.password(of: new) == "p" && logins.password(of: me) == "q")
    }

    @Test func anOpenEditorDoesntUndoASync() throws {
        let logins = Logins(box: MemoryBox()), new = Login(vault: "Personal", origin: me.origin, username: "new")
        try logins.save(me, password: "old", now: 5)
        // The name changed here, the password on a computer: both stay.
        _ = try logins.merge(own: [], others: [[synced("from a computer", 9)]], vaults: ["Personal"])
        #expect(try logins.edit(me, to: new, password: "old", seen: "old", now: 10) == .saved)
        #expect(try logins.password(of: new) == "from a computer" && logins.password(of: me) == nil)
        // Both changed the password: you hear of it first.
        _ = try logins.merge(own: [], others: [[synced("again", 20, new)]], vaults: ["Personal"])
        #expect(try logins.edit(new, to: new, password: "typed", seen: "from a computer", now: 21) == .changedMeanwhile)
        #expect(try logins.password(of: new) == "again")
        #expect(try logins.edit(new, to: new, password: "typed", seen: "again", now: 22) == .saved && logins.password(of: new) == "typed")
        // Deleted meanwhile.
        try logins.delete(new, now: 30)
        #expect(try logins.edit(new, to: new, password: "typed", seen: "typed", now: 31) == .changedMeanwhile && logins.password(of: new) == nil)
        #expect(try logins.edit(new, to: new, password: "typed", seen: "", now: 32) == .saved && logins.password(of: new) == "typed")
        try logins.save(me, password: "p", now: 40)
        #expect(try logins.edit(me, to: new, password: "p", seen: "p", now: 41) == .nameTaken && logins.password(of: me) == "p")
    }

    @Test func cookiesAndLoginsHaveOneProfile() {
        let c = AppConfig(yaml: "profiles: [{name: Me}, {name: Job}]\nspaces: [{name: Office, profile: Job}, {name: Home}]\npasswords: {other_spaces: false}")
        func space(_ name: String, _ kind: Space.Kind) -> Space { var s = Space(name: name); s.kind = kind; return s }
        // Mobile and private tabs have the first space's, which isn't the first profile here.
        for s in [space("Office", .shared), space("Mobile", .mobile), space("Private", .private), space("Home", .mobile)] {
            #expect(c.profile(of: s) == "Job" && c.logins.offered(for: c.profile(of: s)) == ["Job"], "\(s.name)")
        }
        #expect(c.profile(of: space("Home", .shared)) == "Home" && c.logins.vaults(of: "Home") == ["Me"], "a space without a profile keeps its cookies")
    }

    @Test func settingsAndVaults() {
        let c = AppConfig(yaml: "profiles: [{name: Me}, {name: Job}]\nspaces: [{name: Home}, {name: Office, profile: Job}]\npasswords: {shared: [{name: Both, profiles: [Me, Job]}, {name: Team, profiles: [Job]}]}").logins
        #expect(c.vaults == ["Me", "Job", "Both", "Team"] && c.vaults(of: "Home") == ["Me", "Both"] && c.vaults(of: "Job") == ["Job", "Both", "Team"])
        #expect(c.vaults(of: "Me") == ["Me", "Both"] && c.offered(for: "Me") == ["Me", "Both", "Job", "Team"])
        #expect(c.enabled && c.fills && c.offersToSave && c.needsFaceID && c.syncs && c.offerSeconds == 30)
        let off = AppConfig(yaml: "passwords: {enabled: false, other_spaces: false}\nmobile: {passwords: {face_id: false}}").logins
        #expect(!off.enabled && !off.fills && !off.offersToSave && !off.syncs && !off.needsFaceID && off.offered(for: "Personal") == ["Personal"])
        #expect(!AppConfig(yaml: "sync: {encrypt: false}").logins.syncs && !AppConfig(yaml: "sync: {passwords: false}").logins.syncs)
        #expect(!AppConfig(yaml: "mobile: {passwords: {fill: false}}").logins.fills && !AppConfig(yaml: "mobile: {passwords: {offer_to_save: false}}").logins.offersToSave)
    }

    @Test func sitesAreWrittenAsTheDesktopWritesThem() {
        #expect(Logins.origin(of: "https://Accounts.Example.com:443/a?b#c") == "https://accounts.example.com")
        #expect(Logins.origin(of: "http://example.com:8080/") == "http://example.com:8080")
        #expect(Logins.origin(of: "http://[::1]:80/") == "http://[::1]")
        #expect(Logins.origin(of: "https://münchen.example/") == "https://xn--mnchen-3ya.example")
        #expect(Logins.origin(of: "https://good.example@evil.example/") == "https://evil.example")
        #expect(Logins.origin(of: "about:blank") == nil && Logins.origin(of: "file:///a") == nil && Logins.origin(of: "") == nil)
        #expect(Logins.origin(scheme: "https", host: "", port: 0) == nil)
        #expect(Logins.origin(scheme: "https", host: "a.example", port: 0) == "https://a.example")
        for safe in ["https://a.example", "http://localhost:3000", "http://127.0.0.1:81", "http://[::1]:81", "http://app.localhost"] { #expect(Logins.isSafe(safe), "\(safe)") }
        for not in ["http://a.example", "http://localhost.example", "http://127.0.0.1.example", "http://notlocalhost", "ftp://localhost", ""] { #expect(!Logins.isSafe(not), "\(not)") }
    }

    @Test func strongPasswords() {
        let many = (0..<200).map { _ in Logins.strongPassword() }
        #expect(Set(many).count == 200)
        for p in many {
            #expect(p.count == 23 && p.split(separator: "-").map(\.count) == [5, 5, 5, 5])
            #expect(p.contains(where: \.isUppercase) && p.contains(where: \.isLowercase) && p.contains(where: \.isNumber) && !p.contains { "0O1lI".contains($0) })
        }
    }
}
