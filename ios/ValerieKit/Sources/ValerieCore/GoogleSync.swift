import CryptoKit
import Foundation

// Sync through Google Drive on the phone: only the scope drive.appdata, a hidden folder that Valerie alone can open.
// How the files lie there is told in src/cloud_google.rs, and the tests of both read ios/fixtures/google-index.json.

/// What went wrong with Google, in words for people.
public enum GoogleProblem: Equatable, SyncTrouble {
    case signedOut, full, busy, offline, moved, newer, unreadable, noFolder, server(Int), refused(Int, String)

    public var errorDescription: String? {
        switch self {
        case .signedOut: String(localized: "Google no longer accepts this sign-in. Sign in again. Everything here is kept.")
        case .full: String(localized: "Your Google storage is full, so Valerie can’t save to Google Drive. Free some space there and try again.")
        case .busy: String(localized: "Google Drive asked Valerie to slow down. It tries again later.")
        case .offline: String(localized: "You’re offline. Valerie syncs when you’re back.")
        case .moved: String(localized: "Another device was syncing. Valerie tries again soon.")
        case .newer: String(localized: "A newer Valerie wrote what’s in Google Drive. Update Valerie here to go on syncing.")
        case .unreadable: String(localized: "The list of synced files in Google Drive can’t be read. Nothing here was changed.")
        case .noFolder: String(localized: "Google didn’t give Valerie its folder in your Drive. Sign in again and leave that box ticked.")
        case .server(let code): String(localized: "Google Drive had a problem (\(code)). Valerie tries again later.")
        case .refused(let code, let reason): String(localized: "Google Drive refused a request (\(code)\(reason.isEmpty ? "" : ", " + reason)).")
        }
    }

    /// Only you can fix it, so trying again by itself is no use.
    public var needsYou: Bool { [.signedOut, .full, .newer, .noFolder].contains(self) }
}

/// Sign-in on Google's own page, in the system's sheet: a code comes back to the app, and only this sign-in can trade it in.
public struct GoogleSignIn: Sendable {
    /// Where the sheet hands control back: the client ID turned around, as Google wants it for iPhone apps.
    public static func scheme(_ clientID: String) -> String { clientID.split(separator: ".").reversed().joined(separator: ".") }

    static let scope = "https://www.googleapis.com/auth/drive.appdata"
    let clientID: String, verifier: String, state: String, session: URLSession
    public var scheme: String { Self.scheme(clientID) }
    var redirect: String { scheme + ":/oauth2redirect" }

    public init(clientID: String, session: URLSession = GitHubAPI.defaultSession) {
        (self.clientID, self.session) = (clientID, session)
        (verifier, state) = (Self.base64url(Crypt.random(32)), Self.base64url(Crypt.random(32)))
    }

    static func base64url(_ b: some Sequence<UInt8>) -> String {
        Data(b).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    public var page: URL {
        var c = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        c.queryItems = [
            .init(name: "client_id", value: clientID), .init(name: "redirect_uri", value: redirect), .init(name: "response_type", value: "code"),
            .init(name: "scope", value: Self.scope), .init(name: "code_challenge", value: Self.base64url(SHA256.hash(data: Data(verifier.utf8)))),
            .init(name: "code_challenge_method", value: "S256"), .init(name: "state", value: state), .init(name: "prompt", value: "select_account"),
        ]
        return c.url!
    }

    /// What Google's page came back with, traded for a refresh token. nil: you cancelled there.
    public func finish(_ answer: URL) async throws -> String? {
        var got: [String: String] = [:]
        for i in URLComponents(url: answer, resolvingAgainstBaseURL: false)?.queryItems ?? [] { got[i.name] = i.value }
        guard answer.scheme?.lowercased() == scheme.lowercased(), got["state"] == state else { throw GoogleProblem.refused(0, "an answer to another sign-in") }
        if got["error"] == "access_denied" { return nil }
        guard let code = got["code"] else { throw GoogleProblem.refused(0, got["error"] ?? "no code") }
        let t = try await GoogleTokens.ask(session, ["client_id": clientID, "grant_type": "authorization_code", "code": code, "code_verifier": verifier, "redirect_uri": redirect])
        guard let refresh = t.refresh_token else { throw GoogleProblem.refused(0, t.error ?? "no sign-in came back") }
        guard (t.scope ?? "").split(separator: " ").contains(Substring(Self.scope)) else { throw GoogleProblem.noFolder }
        return refresh
    }
}

struct GoogleTokens: Decodable {
    var access_token, refresh_token, scope, error: String?
    var expires_in: Double?

    static func ask(_ session: URLSession, _ form: [String: String]) async throws -> GoogleTokens {
        var r = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        r.httpMethod = "POST"
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        r.httpBody = Data(form.sorted { $0.key < $1.key }.map { "\($0)=\(Routing.formEncode($1))" }.joined(separator: "&").utf8)
        let data: Data, response: URLResponse
        do { (data, response) = try await session.data(for: r) } catch let e as URLError where e.code != .cancelled { throw GoogleProblem.offline }
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if code == 429 || code >= 500 { throw GoogleProblem.busy }
        guard let t = try? JSONDecoder().decode(GoogleTokens.self, from: data) else { throw GoogleProblem.refused(code, "") }
        return t
    }
}

/// The few calls to Google Drive that sync needs. The tokens only ever go in a header or in the body of the token call.
actor GoogleDrive {
    struct Item: Decodable, Sendable { var id, name: String }
    struct Reply: Sendable { var code: Int, data: Data, date: Double }

    private static let api = "https://www.googleapis.com"
    private let clientID: String, refresh: String, session: URLSession, pause: Double
    private var access: (token: String, until: Date)?

    init(clientID: String, refresh: String, session: URLSession, pause: Double) {
        (self.clientID, self.refresh, self.session, self.pause) = (clientID, refresh, session, pause)
    }

    private func token() async throws -> String {
        if let access, access.until > Date() { return access.token }
        let t = try await GoogleTokens.ask(session, ["client_id": clientID, "grant_type": "refresh_token", "refresh_token": refresh])
        guard let a = t.access_token else {
            Log.line("sync", "Google gave no access: \(t.error ?? "no reason")")
            // `invalid_grant` is a sign-in that was taken back or ran out. Anything else may pass.
            throw t.error == "invalid_grant" ? GoogleProblem.signedOut : GoogleProblem.refused(0, t.error ?? "")
        }
        access = (a, Date(timeIntervalSinceNow: (t.expires_in ?? 3600) - 120))
        return a
    }

    /// One call, again after a wait when Google is busy. Each may safely happen twice: a new file has an ID of its own.
    private func call(_ method: String, _ path: String, type: String? = nil, body: Data? = nil, fine: Set<Int> = [200]) async throws -> Reply {
        struct Trouble: Decodable { struct E: Decodable { struct R: Decodable { var reason: String? }; var errors: [R]? }; var error: E? }
        var last = GoogleProblem.offline, fresh = false, n = 0
        while n < 4 {
            if n > 0 { try await Task.sleep(for: .seconds(pause * pow(2, Double(n - 1)) * .random(in: 1...1.5))) }
            var r = URLRequest(url: URL(string: Self.api + path)!)
            r.httpMethod = method
            r.httpBody = body
            r.setValue("Bearer \(try await token())", forHTTPHeaderField: "Authorization")
            if let type { r.setValue(type, forHTTPHeaderField: "Content-Type") }
            let data: Data, response: HTTPURLResponse
            do {
                let got = try await session.data(for: r)
                (data, response) = (got.0, got.1 as! HTTPURLResponse)
            } catch let e as URLError where e.code != .cancelled { throw GoogleProblem.offline }
            let code = response.statusCode
            if fine.contains(code) { return Reply(code: code, data: data, date: Self.seconds(response.value(forHTTPHeaderField: "Date"))) }
            if code == 401, !fresh {
                (fresh, access) = (true, nil)
                continue
            }
            let reason = (try? JSONDecoder().decode(Trouble.self, from: data))?.error?.errors?.first?.reason ?? ""
            switch (code, reason) {
            case (401, _), (403, "insufficientPermissions"), (403, "authError"): throw GoogleProblem.signedOut
            case (403, "storageQuotaExceeded"): throw GoogleProblem.full
            case (429, _), (403, "userRateLimitExceeded"), (403, "rateLimitExceeded"): last = .busy
            case (500..., _): last = .server(code)
            default: throw GoogleProblem.refused(code, reason)
            }
            n += 1
        }
        throw last
    }

    /// "Thu, 24 Dec 2026 10:00:00 GMT" → seconds since 1970, or 0.
    static func seconds(_ date: String?) -> Double {
        let f = DateFormatter()
        (f.locale, f.timeZone, f.dateFormat) = (Locale(identifier: "en_US_POSIX"), TimeZone(identifier: "GMT"), "EEE, dd MMM yyyy HH:mm:ss zzz")
        return date.flatMap(f.date(from:))?.timeIntervalSince1970 ?? 0
    }

    /// IDs that no other file has or will have, and Google's clock.
    func ids(_ n: Int) async throws -> (ids: [String], now: Double) {
        struct Ids: Decodable { var ids: [String] }
        let r = try await call("GET", "/drive/v3/files/generateIds?space=appDataFolder&count=\(n)")
        guard let ids = try? JSONDecoder().decode(Ids.self, from: r.data).ids, ids.count == n else { throw GoogleProblem.refused(r.code, "no IDs") }
        return (ids, r.date)
    }

    /// False: a file with this ID is already there, or was. In one step, which Google wants for files up to 5 MB; the phone's
    /// own are far smaller.
    func create(_ id: String, _ name: String, _ data: Data) async throws -> Bool {
        struct About: Encodable { var id, name: String; var parents = ["appDataFolder"], mimeType = "application/octet-stream" }
        let edge = "valerie-" + Crypt.hex(Crypt.random(16))
        var body = Data("--\(edge)\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n".utf8)
        body += try JSONEncoder().encode(About(id: id, name: name))
        body += Data("\r\n--\(edge)\r\nContent-Type: application/octet-stream\r\n\r\n".utf8) + data + Data("\r\n--\(edge)--\r\n".utf8)
        return try await call("POST", "/upload/drive/v3/files?fields=id&uploadType=multipart", type: "multipart/related; boundary=\(edge)", body: body, fine: [200, 201, 409]).code != 409
    }

    /// nil: no file with this ID.
    func read(_ id: String) async throws -> Data? {
        let r = try await call("GET", "/drive/v3/files/\(id)?alt=media", fine: [200, 404])
        return r.code == 200 ? r.data : nil
    }

    func exists(_ id: String) async throws -> Bool { try await call("GET", "/drive/v3/files/\(id)?fields=id", fine: [200, 404]).code == 200 }

    func delete(_ id: String) async throws { _ = try await call("DELETE", "/drive/v3/files/\(id)", fine: [200, 204, 404]) }

    func indexes() async throws -> [Item] { try await list("&q=" + Routing.formEncode("name contains 'index-'")) }

    func list(_ only: String = "") async throws -> [Item] {
        struct Page: Decodable { var nextPageToken: String?, incompleteSearch: Bool?, files: [Item] }
        var all: [Item] = [], next = ""
        while true {
            let q = "spaces=appDataFolder&pageSize=1000&fields=nextPageToken,incompleteSearch,files(id,name)" + only
            let r = try await call("GET", "/drive/v3/files?" + q + (next.isEmpty ? "" : "&pageToken=" + Routing.formEncode(next)))
            // Half a list looks like files that are gone.
            guard let page = try? JSONDecoder().decode(Page.self, from: r.data), page.incompleteSearch != true else { throw GoogleProblem.server(r.code) }
            all += page.files
            guard let more = page.nextPageToken, !more.isEmpty else { return all }
            next = more
        }
    }
}

/// Which files there are at one moment. Never changed: the next one has the ID `next`, which only one device can take.
struct GoogleIndex: Codable, Equatable, Sendable {
    struct File: Codable, Equatable, Sendable { var id, sha256: String }
    /// A Drive file that isn't needed any more, and when it was replaced: `["id", seconds]`.
    struct Old: Codable, Equatable, Sendable {
        var id: String, at: Int
        init(_ id: String, _ at: Int) { (self.id, self.at) = (id, at) }
        init(from d: any Decoder) throws {
            var c = try d.unkeyedContainer()
            (id, at) = (try c.decode(String.self), try c.decode(Int.self))
        }
        func encode(to e: any Encoder) throws {
            var c = e.unkeyedContainer()
            try c.encode(id)
            try c.encode(at)
        }
    }

    var valerie = 1
    var seq: Int, first: String, next: String, by: String
    var files: [String: File] = [:]
    var old: [Old] = []
    var swept: Int

    var name: String { "index-" + String(repeating: "0", count: max(0, 8 - "\(seq)".count)) + "\(seq)-\(first)" }

    static func read(_ data: Data) throws -> GoogleIndex {
        struct Version: Decodable { var valerie: Int }
        // The version first: a later layout may not fit the rest.
        if let v = try? JSONDecoder().decode(Version.self, from: data), v.valerie > 1 { throw GoogleProblem.newer }
        do { return try JSONDecoder().decode(GoogleIndex.self, from: data) } catch { throw GoogleProblem.unreadable }
    }

    /// "index-00000012-abc" → (12, "abc").
    static func parse(_ name: String) -> (seq: Int, first: String)? {
        let p = name.split(separator: "-", maxSplits: 2, omittingEmptySubsequences: false)
        guard p.count == 3, p[0] == "index", let seq = Int(p[1]), !p[2].isEmpty else { return nil }
        return (seq, String(p[2]))
    }

    /// The order in which indexes count: the longest chain first, then the smaller first ID.
    static func bestFirst(_ items: [GoogleDrive.Item]) -> [(id: String, seq: Int, first: String)] {
        items.compactMap { i in parse(i.name).map { (i.id, $0.seq, $0.first) } }
            .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : Array($0.2.utf8).lexicographicallyPrecedes(Array($1.2.utf8)) }
            .map { (id: $0.0, seq: $0.1, first: $0.2) }
    }
}

/// Sync through Valerie's hidden folder in Google Drive. Nothing there is ever changed in place, so what was read once is right.
public actor GoogleSyncBackend: SyncBackend {
    private typealias Head = (id: String, index: GoogleIndex)
    private static let day = 86_400
    /// A phone that slept longer than this in the middle of writing looks again: the chain may have gone on for long.
    private static let longest: TimeInterval = 15 * 60

    private let drive: GoogleDrive
    private let cache: URL
    private let pause: Double
    /// How long a file has to be missing until it counts as lost, as on the Mac.
    private let lostAfter: TimeInterval
    /// The newest index seen. A list that doesn't show it yet can't hide it.
    private var last: Head?
    /// Files with logins by their Drive ID. They're sealed, and still never saved outside the Keychain.
    private var logins: [String: Data] = [:]
    /// Files that the index names and Google doesn't have, by their Drive ID, and since when.
    private var missing: [String: Date] = [:]
    /// Names what was read last: another answer than before is another account or a folder that was wiped and filled again.
    /// nil while nothing was saved there yet.
    public private(set) var place: String?

    public init(clientID: String, refresh: String, session: URLSession = GitHubAPI.defaultSession, cache: URL, pause: Double = 1, lostAfter: TimeInterval = 15 * 60) {
        drive = GoogleDrive(clientID: clientID, refresh: refresh, session: session, pause: pause)
        (self.cache, self.pause, self.lostAfter) = (cache, pause, lostAfter)
        try? FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        var folder = cache
        try? folder.keepOutOfBackups()
    }

    private func index(_ id: String) async throws -> GoogleIndex? {
        if let last, last.id == id { return last.index }
        return try await drive.read(id).map(GoogleIndex.read)
    }

    private func head() async throws -> Head? {
        var listed = try await drive.indexes()
        if let last, !listed.contains(where: { $0.id == last.id }), try await drive.exists(last.id) { listed.append(.init(id: last.id, name: last.index.name)) }
        let all = GoogleIndex.bestFirst(listed)
        guard !all.isEmpty else {
            last = nil
            return nil
        }
        for best in all {
            guard var now = try await index(best.id).map({ (id: best.id, index: $0) }) else { continue }
            // The list may lag behind, so the chain is followed from there.
            while let after = try await index(now.index.next) { now = (now.index.next, after) }
            last = now
            return now
        }
        throw GoogleProblem.moved
    }

    public func read(passwords: Bool) async throws -> SyncFiles {
        guard let (_, index) = try await head() else {
            place = nil
            return [:]
        }
        let wanted = index.files.filter { SyncPaths.reads($0.key, passwords: passwords) }
        var out: SyncFiles = [:]
        try await withThrowingTaskGroup(of: (String, Data?).self) { group in
            for (path, f) in wanted { group.addTask { (path, try await self.file(f, path)) } }
            for try await (path, data) in group { out[path] = data }
        }
        let ids = Set(wanted.values.map(\.id))
        logins = logins.filter { ids.contains($0.key) }
        missing = missing.filter { ids.contains($0.key) }
        for name in (try? FileManager.default.contentsOfDirectory(atPath: cache.path)) ?? [] where !ids.contains(name) {
            try? FileManager.default.removeItem(at: cache.appending(path: name))
        }
        place = "google/" + index.first
        return out
    }

    /// nil: lost, until its device sends it again. The rest is read without it, as if that device hadn't synced yet.
    private func file(_ f: GoogleIndex.File, _ path: String) async throws -> Data? {
        let onDisk = !SyncPaths.isSecret(path)
        // IDs are letters, digits, - and _. Anything else would be a path.
        guard f.id.wholeMatch(of: /[A-Za-z0-9_-]+/) != nil else { throw GoogleProblem.unreadable }
        let kept = cache.appending(path: f.id)
        if let d = onDisk ? try? Data(contentsOf: kept) : logins[f.id], Self.sha256(d) == f.sha256 { return d }
        guard let d = try await drive.read(f.id), Self.sha256(d) == f.sha256 else {
            // Gone or not what its index says: somebody replaced it a while ago, or it's late, so look again.
            let since = missing[f.id] ?? Date()
            missing[f.id] = since
            // Without the passphrase's file, the cloud would look as if nobody had chosen one.
            guard path != Crypt.keyFileName, Date().timeIntervalSince(since) >= lostAfter else { throw GoogleProblem.moved }
            Log.line("sync", "Google Drive lost a file that its index names")
            return nil
        }
        missing[f.id] = nil
        if onDisk { try? d.save(to: kept) } else { logins[f.id] = d }
        return d
    }

    static func sha256(_ d: Data) -> String { Crypt.hex(SHA256.hash(data: d)) }

    /// Saves one file, whatever else happens there meanwhile: it's this phone's own. The passphrase's file is everybody's, so
    /// that one is only written when there's none.
    public func write(_ path: String, _ data: Data, message: String) async throws {
        var unnamed: String?
        do { try await save(path, data, &unnamed) } catch {
            if let unnamed { try? await drive.delete(unnamed) }
            if error as? GoogleProblem == .full { await makeRoom() }
            throw error
        }
        if let unnamed { try? await drive.delete(unnamed) }
    }

    /// Only a write that gets through deletes what was replaced, and none does when Google is full.
    private func makeRoom() async {
        guard let old = last?.index.old, let now = try? await drive.ids(1).now, now > 0, let there = try? await drive.list() else { return }
        let ids = Set(there.map(\.id))
        for o in old.filter({ $0.at + Self.day < Int(now) && ids.contains($0.id) }).prefix(20) { try? await drive.delete(o.id) }
    }

    /// - Parameter unnamed: the upload while no index that names it can be there. With an index whose answer is unknown it's nil.
    private func save(_ path: String, _ data: Data, _ unnamed: inout String?) async throws {
        let sha = Self.sha256(data)
        var file: String?, began = Date()
        for attempt in 0..<6 {
            if attempt > 0 { try await Task.sleep(for: .seconds(pause * Double(attempt) * .random(in: 0.2...0.6))) }
            let head = try await head(), was = head?.index.files[path]
            if let was, was.sha256 == sha, missing[was.id] == nil { return }
            if path == Crypt.keyFileName, was != nil { throw GoogleProblem.moved }
            if Date().timeIntervalSince(began) > Self.longest {
                if let unnamed { try? await drive.delete(unnamed) }
                (file, unnamed, began) = (nil, nil, Date())
            }

            let (ids, googles) = try await drive.ids(3)
            let now = Int(googles > 0 ? googles : Date().timeIntervalSince1970)
            if file == nil {
                unnamed = ids[0]
                _ = try await drive.create(ids[0], "file", data)
                file = ids[0]
            }
            let id = head?.index.next ?? ids[2]
            var index = head?.index ?? GoogleIndex(seq: 0, first: ids[2], next: "", by: "", swept: now)
            (index.seq, index.next, index.by) = (index.seq + 1, ids[1], Crypt.hex(Crypt.random(16)))
            if let head { index.old.append(.init(head.id, now)) }
            if let was { index.old.append(.init(was.id, now)) }
            index.files[path] = .init(id: file!, sha256: sha)
            let expired = googles > 0 ? Array(index.old.filter { $0.at + Self.day < now }.prefix(20)) : []
            index.old.removeAll(where: expired.contains)

            // After a long sleep, or when another device was faster: look again, with the same upload.
            guard Date().timeIntervalSince(began) < Self.longest else { continue }
            let before = unnamed
            unnamed = nil
            if try await !drive.create(id, index.name, JSONEncoder().encode(index)) {
                // Taken, maybe by a try of ours whose answer got lost.
                let there = try await drive.read(id).map(GoogleIndex.read)
                guard there?.by == index.by else {
                    // Only another device's index proves that ours isn't there.
                    if there != nil { unnamed = before }
                    continue
                }
            }
            if head == nil {
                // Another device may have begun as well, and the list may take a moment to say so.
                try await Task.sleep(for: .seconds(pause * 2))
                if let best = try? await GoogleIndex.bestFirst(drive.indexes()).first, best.first != index.first {
                    last = nil
                    continue
                }
            }
            last = (id, index)
            place = "google/" + index.first
            for o in expired { try? await drive.delete(o.id) }
            return
        }
        throw GoogleProblem.moved
    }
}
