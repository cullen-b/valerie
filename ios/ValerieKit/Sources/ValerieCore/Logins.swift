import Foundation
import Security

/// A saved login as devices send it to each other: `Synced` in src/passwords.rs, field for field.
struct SyncedLogin: Codable, Hashable, Sendable {
    var vault: String
    var origin: String
    var username: String
    var password = ""
    /// Seconds since 1970; 0 = saved before Valerie kept track.
    var modified: Int
    /// What's left of a deleted login, so that no other device brings it back.
    var deleted = false

    private enum CodingKeys: String, CodingKey { case vault, origin, username, password, modified, deleted }

    init(_ login: Login, password: String = "", modified: Int, deleted: Bool = false) {
        (vault, origin, username, self.password, self.modified, self.deleted) = (login.vault, login.origin, login.username, password, modified, deleted)
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        (vault, origin, username) = (try c.decode(String.self, forKey: .vault), try c.decode(String.self, forKey: .origin), try c.decode(String.self, forKey: .username))
        (password, modified, deleted) = (try c.decodeIfPresent(String.self, forKey: .password) ?? "", try c.decode(Int.self, forKey: .modified), try c.decodeIfPresent(Bool.self, forKey: .deleted) ?? false)
        if modified < 0 { throw DecodingError.dataCorruptedError(forKey: .modified, in: c, debugDescription: "a time before 1970") }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(vault, forKey: .vault)
        try c.encode(origin, forKey: .origin)
        try c.encode(username, forKey: .username)
        if !password.isEmpty { try c.encode(password, forKey: .password) }
        try c.encode(modified, forKey: .modified)
        try c.encode(deleted, forKey: .deleted)
    }

    var login: Login { Login(vault: vault, origin: origin, username: username) }
}

/// Which login it is, without its password.
public struct Login: Hashable, Sendable, Identifiable {
    public var vault: String
    public var origin: String
    public var username: String
    public var id: String { "\(vault)\n\(origin)\n\(username)" }
    /// The site as people read it.
    public var site: String { origin.hasPrefix("https://") ? String(origin.dropFirst(8)) : origin }

    public init(vault: String, origin: String, username: String) { (self.vault, self.origin, self.username) = (vault, origin, username) }
}

/// Where the logins are kept, as one piece, so that a save happens whole or not at all.
public protocol LoginBox: Sendable {
    /// nil only when nothing was ever saved; throws when that can't be told, such as on a locked phone.
    func read() throws -> Data?
    func write(_ data: Data) throws
}

/// One Keychain item that opens only while the device is unlocked, and leaves it neither in a backup nor through iCloud.
public struct KeychainLoginBox: LoginBox {
    public struct Failure: Error { public var status: OSStatus }
    private let account: String

    public init(account: String = "logins") { self.account = account }

    private var item: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: "Valerie logins", kSecAttrAccount: account,
         kSecUseDataProtectionKeychain: true, kSecAttrSynchronizable: false]
    }

    public func read() throws -> Data? {
        var out: CFTypeRef?
        let status = SecItemCopyMatching(item.merging([kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]) { $1 } as CFDictionary, &out)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = out as? Data else { throw Failure(status: status) }
        return data
    }

    public func write(_ data: Data) throws {
        let new = [kSecValueData: data, kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly] as [CFString: Any]
        var status = SecItemUpdate(item as CFDictionary, new as CFDictionary)
        if status == errSecItemNotFound { status = SecItemAdd(item.merging(new) { $1 } as CFDictionary, nil) }
        guard status == errSecSuccess else { throw Failure(status: status) }
    }

    /// For test runs that start afresh.
    public func erase() { SecItemDelete(item as CFDictionary) }
}

/// The logins on this device, with the desktop's rules: the newest change wins, and a deleted login leaves a trace.
public final class Logins: Sendable {
    /// Longer than this isn't a login.
    static let longest = 1024
    private let box: any LoginBox
    private let lock = NSLock()

    public init(box: any LoginBox) { self.box = box }

    private func load() throws -> [String: SyncedLogin] {
        guard let data = try box.read() else { return [:] }
        return Self.byID(try JSONDecoder().decode([SyncedLogin].self, from: data))
    }

    private static func byID(_ all: [SyncedLogin]) -> [String: SyncedLogin] { Dictionary(all.map { ($0.login.id, $0) }) { $1.modified > $0.modified ? $1 : $0 } }
    private static func sorted(_ all: [String: SyncedLogin]) -> [SyncedLogin] { all.sorted { $0.key < $1.key }.map(\.value) }
    private func store(_ all: [String: SyncedLogin]) throws { try box.write(JSONEncoder().encode(Self.sorted(all))) }

    /// Whether this device knows of no login, not even a deleted one.
    public var isEmpty: Bool { get throws { try lock.withLock { try load() }.isEmpty } }

    /// Every login, by site and then name.
    public func all() throws -> [Login] {
        try lock.withLock { try load() }.values.filter { !$0.deleted }.map(\.login).sorted { ($0.site, $0.username, $0.vault) < ($1.site, $1.username, $1.vault) }
    }

    /// The logins saved for exactly this site in these vaults, in the vaults' order.
    public func offered(for origin: String, in vaults: [String]) throws -> [Login] {
        let here = try all().filter { $0.origin == origin }
        return vaults.flatMap { v in here.filter { $0.vault == v } }
    }

    public func password(of login: Login) throws -> String? {
        try lock.withLock { try load() }[login.id].flatMap { $0.deleted ? nil : $0.password }
    }

    /// Later than what's known, also when another device's clock runs ahead.
    private static func stamp(after old: SyncedLogin?, now: Int) -> Int { max(now, min(old?.modified ?? 0, .max - 1) + 1) }

    /// Saves a login, in place of `old` when its name, site or vault changed. False: there's another one under that name.
    @discardableResult
    public func save(_ login: Login, password: String, replacing old: Login? = nil, now: Int = BrowserState.now()) throws -> Bool {
        try lock.withLock {
            var all = try load()
            guard Self.put(login, password, in: &all, replacing: old, now: now) else { return false }
            try store(all)
            return true
        }
    }

    private static func put(_ login: Login, _ password: String, in all: inout [String: SyncedLogin], replacing old: Login?, now: Int) -> Bool {
        if let old, old != login {
            if let other = all[login.id], !other.deleted { return false }
            all[old.id] = SyncedLogin(old, modified: stamp(after: all[old.id], now: now), deleted: true)
        }
        all[login.id] = SyncedLogin(login, password: password, modified: stamp(after: all[login.id], now: now))
        return true
    }

    public struct Added: Sendable, Equatable {
        public var new = 0, known = 0
        /// Saved here with another password, which stays: nobody can say which one is newer.
        public var different = 0
        public init() {}
    }

    /// Saves many logins at once. One that’s here already is never replaced; one that you deleted here comes back. The others get no time,
    /// because nobody knows how old they are: one that another device has saved or deleted wins, whatever is in the file.
    public func add(_ passwords: [BrowserExport.Password], vault: String, now: Int = BrowserState.now()) throws -> Added {
        try lock.withLock {
            var all = try load(), out = Added()
            for p in passwords {
                let login = Login(vault: vault, origin: p.origin, username: p.username)
                if let old = all[login.id], !old.deleted {
                    if old.password == p.password { out.known += 1 } else { out.different += 1 }
                } else {
                    if all[login.id] == nil { all[login.id] = SyncedLogin(login, password: p.password, modified: 0) } else { _ = Self.put(login, p.password, in: &all, replacing: nil, now: now) }
                    out.new += 1
                }
            }
            if out.new > 0 { try store(all) }
            return out
        }
    }

    public enum Edited: Equatable, Sendable { case saved, nameTaken, changedMeanwhile }

    /// Saves what you made of a login in the editor, which began with the password `seen`. One that you left alone stays as it is now,
    /// also when a sync changed it meanwhile. One that you typed never replaces a change you haven't heard of.
    public func edit(_ old: Login, to new: Login, password: String, seen: String, now: Int = BrowserState.now()) throws -> Edited {
        try lock.withLock {
            var all = try load()
            let saved = all[old.id].flatMap { $0.deleted ? nil : $0.password }, typed = password != seen
            if saved == nil && !seen.isEmpty || typed && ![seen, password].contains(saved ?? "") { return .changedMeanwhile }
            guard Self.put(new, typed ? password : saved ?? password, in: &all, replacing: old, now: now) else { return .nameTaken }
            try store(all)
            return .saved
        }
    }

    public func delete(_ login: Login, now: Int = BrowserState.now()) throws {
        try lock.withLock {
            var all = try load()
            all[login.id] = SyncedLogin(login, modified: Self.stamp(after: all[login.id], now: now), deleted: true)
            try store(all)
        }
    }

    /// What to offer after a sign-in with these: nothing when it's saved already. As `credential` in src/app.rs decides.
    public func offer(username: String, password: String, origin: String, vaults: [String]) throws -> (login: Login, isNew: Bool)? {
        guard let vault = vaults.first, !password.isEmpty, password.utf8.count <= Self.longest, username.utf8.count <= Self.longest,
              !username.contains(where: \.isNewline) else { return nil }
        let known = try offered(for: origin, in: vaults)
        let name = username.isEmpty && known.count == 1 ? known[0].username : username
        for l in known where l.username == name { if try self.password(of: l) == password { return nil } }
        return known.first { $0.username == name }.map { ($0, false) } ?? (Login(vault: vault, origin: origin, username: name), true)
    }

    /// Takes in what devices sent and returns everything this one knows, for its own file. `own` is that file as it is now:
    /// a phone set up anew has nothing else left of what it had.
    func merge(own: [SyncedLogin], others: [[SyncedLogin]], vaults: Set<String>) throws -> [SyncedLogin] {
        try lock.withLock {
            let mine = try load()
            let all = Self.merged([Self.sorted(mine), own] + others.map { $0.filter { vaults.contains($0.vault) } })
            if all != mine { try store(all) }
            return Self.sorted(all)
        }
    }

    /// The newest of each. Computers keep their own when two changes have the same time, so then the winner, the same one on
    /// every phone, gets a later time that all of them follow. Without a time, the first list's stays.
    static func merged(_ lists: [[SyncedLogin]]) -> [String: SyncedLogin] {
        Dictionary(lists.joined().map { ($0.login.id, [$0]) }, uniquingKeysWith: +).mapValues { same in
            let last = same.map(\.modified).max()!
            let tied = Set(same.filter { $0.modified == last })
            guard tied.count > 1, last > 0 else { return same.first { $0.modified == last }! }
            var winner = tied.max { (!$0.deleted ? 1 : 0, $0.password) < (!$1.deleted ? 1 : 0, $1.password) }!
            winner.modified = min(last, .max - 1) + 1
            return winner
        }
    }
}

extension Logins {
    /// "https://accounts.example.com", as the desktop's `origin_of` writes it.
    public static func origin(scheme: String, host: String, port: Int?) -> String? {
        let scheme = scheme.lowercased(), bare = host.lowercased().trimmingCharacters(in: ["[", "]"])
        guard ["https", "http"].contains(scheme), !bare.isEmpty else { return nil }
        let usual = port == nil || port == 0 || port == (scheme == "https" ? 443 : 80)
        return "\(scheme)://\(bare.contains(":") ? "[\(bare)]" : bare)\(usual ? "" : ":\(port!)")"
    }

    public static func origin(of url: String) -> String? {
        guard let u = URL(string: url), let c = URLComponents(url: u, resolvingAgainstBaseURL: true), let scheme = c.scheme, let host = c.encodedHost else { return nil }
        return origin(scheme: scheme, host: host, port: c.port)
    }

    /// Whether nobody on the way can read or change what goes to this site: https, or this device itself.
    public static func isSafe(_ origin: String) -> Bool {
        if origin.hasPrefix("https://") { return true }
        guard let host = URLComponents(string: origin)?.host else { return false }
        return origin.hasPrefix("http://") && (["localhost", "127.0.0.1", "[::1]", "::1"].contains(host) || host.hasSuffix(".localhost"))
    }

    /// 20 characters that nobody mixes up, in four groups of five: about 115 bits. With capitals, small letters and digits, as sites ask.
    public static func strongPassword() -> String {
        let letters = Array("abcdefghijkmnpqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789")
        while true {
            let c = (0..<20).map { _ in letters.randomElement()! }
            guard c.contains(where: \.isUppercase), c.contains(where: \.isLowercase), c.contains(where: \.isNumber) else { continue }
            return stride(from: 0, to: 20, by: 5).map { String(c[$0..<$0 + 5]) }.joined(separator: "-")
        }
    }
}

/// What the settings say about passwords: `passwords:`, `mobile.passwords:` and who may use which vault.
public struct LoginConfig: Sendable, Equatable {
    private struct Shared: Equatable { var name: String, profiles: [String] }
    public private(set) var enabled, fills, offersToSave, needsFaceID, syncs, otherSpaces: Bool
    /// How long the offer to save stays.
    public private(set) var offerSeconds: Double
    private var profiles: [String]
    private var namedBySpaces: Set<String>
    private var shared: [Shared]

    init(_ raw: YAMLValue) {
        let p = raw["passwords"], m = raw["mobile"]["passwords"]
        enabled = p["enabled"].bool ?? true
        (fills, offersToSave, needsFaceID) = (enabled && m["fill"].bool ?? true, enabled && m["offer_to_save"].bool ?? true, m["face_id"].bool ?? true)
        syncs = enabled && raw["sync"]["encrypt"].bool ?? true && raw["sync"]["passwords"].bool ?? true
        otherSpaces = p["other_spaces"].bool ?? true
        offerSeconds = min(600, max(5, p["save_prompt_seconds"].double ?? 30))
        profiles = (raw["profiles"].list ?? []).compactMap { $0["name"].string }
        shared = (p["shared"].list ?? []).compactMap { v in v["name"].string.map { Shared(name: $0, profiles: v["profiles"].strings ?? []) } }
        namedBySpaces = Set((raw["spaces"].list ?? []).compactMap { $0["profile"].string })
    }

    /// Every vault, as computers sync them.
    public var vaults: [String] { profiles + shared.map(\.name).filter { !profiles.contains($0) } }

    /// The vaults of a page's profile, its own first: `profile_for` and `vaults_for` on a computer. Here a space without a profile keeps
    /// its cookies under its own name, and that's no vault: its logins are the first profile's.
    public func vaults(of profile: String) -> [String] {
        let own = profiles.contains(profile) || namedBySpaces.contains(profile) ? profile : profiles.first ?? profile
        return [own] + shared.filter { $0.profiles.contains(own) && $0.name != own }.map(\.name)
    }

    /// Those whose logins it's offered: with `passwords.other_spaces` the others' too, at the end.
    public func offered(for profile: String) -> [String] {
        let own = vaults(of: profile)
        return otherSpaces ? own + vaults.filter { !own.contains($0) } : own
    }
}

extension AppConfig {
    /// Whose cookies and logins a space's pages have. Mobile and private tabs have the first space's, so you don't sign in to the same
    /// sites twice.
    public func profile(of s: Space) -> String {
        let c = spaces.first { $0.name == s.name && s.kind == .shared } ?? spaces.first
        return c?.profile ?? c?.name ?? "Personal"
    }
}

extension SyncEngine {
    /// Merges every device's passwords into this one's and writes its own file when that changed. Never without encryption.
    /// - Parameter agreed: the `SyncReading.home` that logins went to before. Any other could be the repo of somebody who only holds
    ///   your phone, so saved logins don't go there, and nothing comes from there, until you've shown that it's you.
    public func syncPasswords(_ logins: Logins, after reading: SyncReading, repo: String, agreed: String?, vaults: Set<String>, device: String) async throws -> Published {
        // Turned on while this reading was on its way: this device's own file may hold what it no longer knows.
        guard reading.readPasswords, let key = reading.key else { return .withheld }
        if reading.home(in: repo) != agreed, try !logins.isEmpty { return .asks }
        let path = "devices/\(deviceID).passwords.enc"
        var own: [SyncedLogin] = [], others: [[SyncedLogin]] = []
        for (name, sealed) in reading.passwords.sorted(by: { $0.key < $1.key }) {
            guard let plain = try? Data(Crypt.open(key, sealed)) else {
                Log.line("sync", "couldn't decrypt \(name == path ? "this" : "another") device's passwords (written with an older passphrase?)")
                continue
            }
            guard let list = try? JSONDecoder().decode([SyncedLogin].self, from: plain) else {
                Log.line("sync", "\(name == path ? "this" : "another") device's passwords file has a shape this version doesn't know")
                // A newer version's, from before this one was put back: it may hold more than what's here.
                if name == path { return .withheld }
                continue
            }
            if name == path { own = list } else { others.append(list) }
        }
        let all = try logins.merge(own: own, others: others, vaults: vaults)
        guard !all.isEmpty, Set(all) != Set(own) else { return .unchanged }
        try await backend.write(path, Data(Crypt.seal(key, JSONEncoder().encode(all))), message: "Sync from \(device)")
        return .written
    }
}
import Foundation
import Security

/// A saved login as devices send it to each other: `Synced` in src/passwords.rs, field for field.
struct SyncedLogin: Codable, Hashable, Sendable {
    var vault: String
    var origin: String
    var username: String
    var password = ""
    /// Seconds since 1970; 0 = saved before Valerie kept track.
    var modified: Int
    /// What's left of a deleted login, so that no other device brings it back.
    var deleted = false

    private enum CodingKeys: String, CodingKey { case vault, origin, username, password, modified, deleted }

    init(_ login: Login, password: String = "", modified: Int, deleted: Bool = false) {
        (vault, origin, username, self.password, self.modified, self.deleted) = (login.vault, login.origin, login.username, password, modified, deleted)
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        (vault, origin, username) = (try c.decode(String.self, forKey: .vault), try c.decode(String.self, forKey: .origin), try c.decode(String.self, forKey: .username))
        (password, modified, deleted) = (try c.decodeIfPresent(String.self, forKey: .password) ?? "", try c.decode(Int.self, forKey: .modified), try c.decodeIfPresent(Bool.self, forKey: .deleted) ?? false)
        if modified < 0 { throw DecodingError.dataCorruptedError(forKey: .modified, in: c, debugDescription: "a time before 1970") }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(vault, forKey: .vault)
        try c.encode(origin, forKey: .origin)
        try c.encode(username, forKey: .username)
        if !password.isEmpty { try c.encode(password, forKey: .password) }
        try c.encode(modified, forKey: .modified)
        try c.encode(deleted, forKey: .deleted)
    }

    var login: Login { Login(vault: vault, origin: origin, username: username) }
}

/// Which login it is, without its password.
public struct Login: Hashable, Sendable, Identifiable {
    public var vault: String
    public var origin: String
    public var username: String
    public var id: String { "\(vault)\n\(origin)\n\(username)" }
    /// The site as people read it.
    public var site: String { origin.hasPrefix("https://") ? String(origin.dropFirst(8)) : origin }

    public init(vault: String, origin: String, username: String) { (self.vault, self.origin, self.username) = (vault, origin, username) }
}

/// Where the logins are kept, as one piece, so that a save happens whole or not at all.
public protocol LoginBox: Sendable {
    /// nil only when nothing was ever saved; throws when that can't be told, such as on a locked phone.
    func read() throws -> Data?
    func write(_ data: Data) throws
}

/// One Keychain item that opens only while the device is unlocked, and leaves it neither in a backup nor through iCloud.
public struct KeychainLoginBox: LoginBox {
    public struct Failure: Error { public var status: OSStatus }
    private let account: String

    public init(account: String = "logins") { self.account = account }

    private var item: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: "Valerie logins", kSecAttrAccount: account,
         kSecUseDataProtectionKeychain: true, kSecAttrSynchronizable: false]
    }

    public func read() throws -> Data? {
        var out: CFTypeRef?
        let status = SecItemCopyMatching(item.merging([kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]) { $1 } as CFDictionary, &out)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = out as? Data else { throw Failure(status: status) }
        return data
    }

    public func write(_ data: Data) throws {
        let new = [kSecValueData: data, kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly] as [CFString: Any]
        var status = SecItemUpdate(item as CFDictionary, new as CFDictionary)
        if status == errSecItemNotFound { status = SecItemAdd(item.merging(new) { $1 } as CFDictionary, nil) }
        guard status == errSecSuccess else { throw Failure(status: status) }
    }

    /// For test runs that start afresh.
    public func erase() { SecItemDelete(item as CFDictionary) }
}

/// The logins on this device, with the desktop's rules: the newest change wins, and a deleted login leaves a trace.
public final class Logins: Sendable {
    /// Longer than this isn't a login.
    static let longest = 1024
    private let box: any LoginBox
    private let lock = NSLock()

    public init(box: any LoginBox) { self.box = box }

    private func load() throws -> [String: SyncedLogin] {
        guard let data = try box.read() else { return [:] }
        return Self.byID(try JSONDecoder().decode([SyncedLogin].self, from: data))
    }

    private static func byID(_ all: [SyncedLogin]) -> [String: SyncedLogin] { Dictionary(all.map { ($0.login.id, $0) }) { $1.modified > $0.modified ? $1 : $0 } }
    private static func sorted(_ all: [String: SyncedLogin]) -> [SyncedLogin] { all.sorted { $0.key < $1.key }.map(\.value) }
    private func store(_ all: [String: SyncedLogin]) throws { try box.write(JSONEncoder().encode(Self.sorted(all))) }

    /// Whether this device knows of no login, not even a deleted one.
    public var isEmpty: Bool { get throws { try lock.withLock { try load() }.isEmpty } }

    /// Every login, by site and then name.
    public func all() throws -> [Login] {
        try lock.withLock { try load() }.values.filter { !$0.deleted }.map(\.login).sorted { ($0.site, $0.username, $0.vault) < ($1.site, $1.username, $1.vault) }
    }

    /// The logins saved for exactly this site in these vaults, in the vaults' order.
    public func offered(for origin: String, in vaults: [String]) throws -> [Login] {
        let here = try all().filter { $0.origin == origin }
        return vaults.flatMap { v in here.filter { $0.vault == v } }
    }

    public func password(of login: Login) throws -> String? {
        try lock.withLock { try load() }[login.id].flatMap { $0.deleted ? nil : $0.password }
    }

    /// Later than what's known, also when another device's clock runs ahead.
    private static func stamp(after old: SyncedLogin?, now: Int) -> Int { max(now, min(old?.modified ?? 0, .max - 1) + 1) }

    /// Saves a login, in place of `old` when its name, site or vault changed. False: there's another one under that name.
    @discardableResult
    public func save(_ login: Login, password: String, replacing old: Login? = nil, now: Int = BrowserState.now()) throws -> Bool {
        try lock.withLock {
            var all = try load()
            guard Self.put(login, password, in: &all, replacing: old, now: now) else { return false }
            try store(all)
            return true
        }
    }

    private static func put(_ login: Login, _ password: String, in all: inout [String: SyncedLogin], replacing old: Login?, now: Int) -> Bool {
        if let old, old != login {
            if let other = all[login.id], !other.deleted { return false }
            all[old.id] = SyncedLogin(old, modified: stamp(after: all[old.id], now: now), deleted: true)
        }
        all[login.id] = SyncedLogin(login, password: password, modified: stamp(after: all[login.id], now: now))
        return true
    }

    public struct Added: Sendable, Equatable {
        public var new = 0, known = 0
        /// Saved here with another password, which stays: nobody can say which one is newer.
        public var different = 0
        public init() {}
    }

    /// Saves many logins at once. One that’s here already is never replaced; one that you deleted here comes back. The others get no time,
    /// because nobody knows how old they are: one that another device has saved or deleted wins, whatever is in the file.
    public func add(_ passwords: [BrowserExport.Password], vault: String, now: Int = BrowserState.now()) throws -> Added {
        try lock.withLock {
            var all = try load(), out = Added()
            for p in passwords {
                let login = Login(vault: vault, origin: p.origin, username: p.username)
                if let old = all[login.id], !old.deleted {
                    if old.password == p.password { out.known += 1 } else { out.different += 1 }
                } else {
                    if all[login.id] == nil { all[login.id] = SyncedLogin(login, password: p.password, modified: 0) } else { _ = Self.put(login, p.password, in: &all, replacing: nil, now: now) }
                    out.new += 1
                }
            }
            if out.new > 0 { try store(all) }
            return out
        }
    }

    public enum Edited: Equatable, Sendable { case saved, nameTaken, changedMeanwhile }

    /// Saves what you made of a login in the editor, which began with the password `seen`. One that you left alone stays as it is now,
    /// also when a sync changed it meanwhile. One that you typed never replaces a change you haven't heard of.
    public func edit(_ old: Login, to new: Login, password: String, seen: String, now: Int = BrowserState.now()) throws -> Edited {
        try lock.withLock {
            var all = try load()
            let saved = all[old.id].flatMap { $0.deleted ? nil : $0.password }, typed = password != seen
            if saved == nil && !seen.isEmpty || typed && ![seen, password].contains(saved ?? "") { return .changedMeanwhile }
            guard Self.put(new, typed ? password : saved ?? password, in: &all, replacing: old, now: now) else { return .nameTaken }
            try store(all)
            return .saved
        }
    }

    public func delete(_ login: Login, now: Int = BrowserState.now()) throws {
        try lock.withLock {
            var all = try load()
            all[login.id] = SyncedLogin(login, modified: Self.stamp(after: all[login.id], now: now), deleted: true)
            try store(all)
        }
    }

    /// What to offer after a sign-in with these: nothing when it's saved already. As `credential` in src/app.rs decides.
    public func offer(username: String, password: String, origin: String, vaults: [String]) throws -> (login: Login, isNew: Bool)? {
        guard let vault = vaults.first, !password.isEmpty, password.utf8.count <= Self.longest, username.utf8.count <= Self.longest,
              !username.contains(where: \.isNewline) else { return nil }
        let known = try offered(for: origin, in: vaults)
        let name = username.isEmpty && known.count == 1 ? known[0].username : username
        for l in known where l.username == name { if try self.password(of: l) == password { return nil } }
        return known.first { $0.username == name }.map { ($0, false) } ?? (Login(vault: vault, origin: origin, username: name), true)
    }

    /// Takes in what devices sent and returns everything this one knows, for its own file. `own` is that file as it is now:
    /// a phone set up anew has nothing else left of what it had.
    func merge(own: [SyncedLogin], others: [[SyncedLogin]], vaults: Set<String>) throws -> [SyncedLogin] {
        try lock.withLock {
            let mine = try load()
            let all = Self.merged([Self.sorted(mine), own] + others.map { $0.filter { vaults.contains($0.vault) } })
            if all != mine { try store(all) }
            return Self.sorted(all)
        }
    }

    /// The newest of each. Computers keep their own when two changes have the same time, so then the winner, the same one on
    /// every phone, gets a later time that all of them follow. Without a time, the first list's stays.
    static func merged(_ lists: [[SyncedLogin]]) -> [String: SyncedLogin] {
        Dictionary(lists.joined().map { ($0.login.id, [$0]) }, uniquingKeysWith: +).mapValues { same in
            let last = same.map(\.modified).max()!
            let tied = Set(same.filter { $0.modified == last })
            guard tied.count > 1, last > 0 else { return same.first { $0.modified == last }! }
            var winner = tied.max { (!$0.deleted ? 1 : 0, $0.password) < (!$1.deleted ? 1 : 0, $1.password) }!
            winner.modified = min(last, .max - 1) + 1
            return winner
        }
    }
}

extension Logins {
    /// "https://accounts.example.com", as the desktop's `origin_of` writes it.
    public static func origin(scheme: String, host: String, port: Int?) -> String? {
        let scheme = scheme.lowercased(), bare = host.lowercased().trimmingCharacters(in: ["[", "]"])
        guard ["https", "http"].contains(scheme), !bare.isEmpty else { return nil }
        let usual = port == nil || port == 0 || port == (scheme == "https" ? 443 : 80)
        return "\(scheme)://\(bare.contains(":") ? "[\(bare)]" : bare)\(usual ? "" : ":\(port!)")"
    }

    public static func origin(of url: String) -> String? {
        guard let u = URL(string: url), let c = URLComponents(url: u, resolvingAgainstBaseURL: true), let scheme = c.scheme, let host = c.encodedHost else { return nil }
        return origin(scheme: scheme, host: host, port: c.port)
    }

    /// Whether nobody on the way can read or change what goes to this site: https, or this device itself.
    public static func isSafe(_ origin: String) -> Bool {
        if origin.hasPrefix("https://") { return true }
        guard let host = URLComponents(string: origin)?.host else { return false }
        return origin.hasPrefix("http://") && (["localhost", "127.0.0.1", "[::1]", "::1"].contains(host) || host.hasSuffix(".localhost"))
    }

    /// 20 characters that nobody mixes up, in four groups of five: about 115 bits. With capitals, small letters and digits, as sites ask.
    public static func strongPassword() -> String {
        let letters = Array("abcdefghijkmnpqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789")
        while true {
            let c = (0..<20).map { _ in letters.randomElement()! }
            guard c.contains(where: \.isUppercase), c.contains(where: \.isLowercase), c.contains(where: \.isNumber) else { continue }
            return stride(from: 0, to: 20, by: 5).map { String(c[$0..<$0 + 5]) }.joined(separator: "-")
        }
    }
}

/// What the settings say about passwords: `passwords:`, `mobile.passwords:` and who may use which vault.
public struct LoginConfig: Sendable, Equatable {
    private struct Shared: Equatable { var name: String, profiles: [String] }
    public private(set) var enabled, fills, offersToSave, needsFaceID, syncs, otherSpaces: Bool
    /// How long the offer to save stays.
    public private(set) var offerSeconds: Double
    private var profiles: [String]
    private var namedBySpaces: Set<String>
    private var shared: [Shared]

    init(_ raw: YAMLValue) {
        let p = raw["passwords"], m = raw["mobile"]["passwords"]
        enabled = p["enabled"].bool ?? true
        (fills, offersToSave, needsFaceID) = (enabled && m["fill"].bool ?? true, enabled && m["offer_to_save"].bool ?? true, m["face_id"].bool ?? true)
        syncs = enabled && raw["sync"]["encrypt"].bool ?? true && raw["sync"]["passwords"].bool ?? true
        otherSpaces = p["other_spaces"].bool ?? true
        offerSeconds = min(600, max(5, p["save_prompt_seconds"].double ?? 30))
        profiles = (raw["profiles"].list ?? []).compactMap { $0["name"].string }
        shared = (p["shared"].list ?? []).compactMap { v in v["name"].string.map { Shared(name: $0, profiles: v["profiles"].strings ?? []) } }
        namedBySpaces = Set((raw["spaces"].list ?? []).compactMap { $0["profile"].string })
    }

    /// Every vault, as computers sync them.
    public var vaults: [String] { profiles + shared.map(\.name).filter { !profiles.contains($0) } }

    /// The vaults of a page's profile, its own first: `profile_for` and `vaults_for` on a computer. Here a space without a profile keeps
    /// its cookies under its own name, and that's no vault: its logins are the first profile's.
    public func vaults(of profile: String) -> [String] {
        let own = profiles.contains(profile) || namedBySpaces.contains(profile) ? profile : profiles.first ?? profile
        return [own] + shared.filter { $0.profiles.contains(own) && $0.name != own }.map(\.name)
    }

    /// Those whose logins it's offered: with `passwords.other_spaces` the others' too, at the end.
    public func offered(for profile: String) -> [String] {
        let own = vaults(of: profile)
        return otherSpaces ? own + vaults.filter { !own.contains($0) } : own
    }
}

extension AppConfig {
    /// Whose cookies and logins a space's pages have. Mobile and private tabs have the first space's, so you don't sign in to the same
    /// sites twice.
    public func profile(of s: Space) -> String {
        let c = spaces.first { $0.name == s.name && s.kind == .shared } ?? spaces.first
        return c?.profile ?? c?.name ?? "Personal"
    }
}

extension SyncEngine {
    /// Merges every device's passwords into this one's and writes its own file when that changed. Never without encryption.
    /// - Parameter agreed: the `SyncReading.home` that logins went to before. Any other could be the repo of somebody who only holds
    ///   your phone, so saved logins don't go there, and nothing comes from there, until you've shown that it's you.
    public func syncPasswords(_ logins: Logins, after reading: SyncReading, repo: String, agreed: String?, vaults: Set<String>, device: String) async throws -> Published {
        // Turned on while this reading was on its way: this device's own file may hold what it no longer knows.
        guard reading.readPasswords, let key = reading.key else { return .withheld }
        if reading.home(in: repo) != agreed, try !logins.isEmpty { return .asks }
        let path = "devices/\(deviceID).passwords.enc"
        var own: [SyncedLogin] = [], others: [[SyncedLogin]] = []
        for (name, sealed) in reading.passwords.sorted(by: { $0.key < $1.key }) {
            guard let plain = try? Data(Crypt.open(key, sealed)) else {
                Log.line("sync", "couldn't decrypt \(name == path ? "this" : "another") device's passwords (written with an older passphrase?)")
                continue
            }
            guard let list = try? JSONDecoder().decode([SyncedLogin].self, from: plain) else {
                Log.line("sync", "\(name == path ? "this" : "another") device's passwords file has a shape this version doesn't know")
                // A newer version's, from before this one was put back: it may hold more than what's here.
                if name == path { return .withheld }
                continue
            }
            if name == path { own = list } else { others.append(list) }
        }
        let all = try logins.merge(own: own, others: others, vaults: vaults)
        guard !all.isEmpty, Set(all) != Set(own) else { return .unchanged }
        try await backend.write(path, Data(Crypt.seal(key, JSONEncoder().encode(all))), message: "Sync from \(device)")
        return .written
    }
}
