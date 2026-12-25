import CryptoKit
import Foundation

/// The few GitHub calls sync needs. The token only ever goes in the Authorization header.
public struct GitHubAPI: Sendable {
    let token: String
    let session: URLSession

    static var address: String {
        #if DEBUG
        if let stub = ProcessInfo.processInfo.environment["VALERIE_GITHUB_API"] { return stub }
        #endif
        return "https://api.github.com"
    }

    /// GitHub's own formats, so nothing else from the clipboard is ever sent there: github_pat_…, ghp_… and its relatives,
    /// and the 40 letters and digits that old tokens have.
    public static func looksLikeToken(_ text: String) -> Bool {
        text.wholeMatch(of: /github_pat_[A-Za-z0-9_]{30,300}|gh[a-z]_[A-Za-z0-9_.\-]{30,300}|[0-9a-f]{40}/) != nil
    }

    /// Whether this came from "Sign In With GitHub" and not from a token that somebody pasted.
    public static func isAppSignIn(_ token: String) -> Bool { token.hasPrefix("gho_") }

    /// GitHub's page for a new token, filled in as far as it allows: which repo is the one thing left to choose there.
    public static func newTokenPage(name: String) -> URL {
        var c = URLComponents(string: site + "/settings/personal-access-tokens/new")!
        c.queryItems = [.init(name: "name", value: String(name.prefix(40))), .init(name: "description", value: "Lets Valerie sync spaces and tabs"),
                        .init(name: "expires_in", value: "366"), .init(name: "contents", value: "write")]
        return c.url!
    }

    public init(token: String, session: URLSession = GitHubAPI.defaultSession) { (self.token, self.session) = (token, session) }

    public static let defaultSession: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 20
        c.urlCache = nil
        return URLSession(configuration: c)
    }()

    func send(_ method: String, _ path: String, accept: String = "application/vnd.github+json", etag: String? = nil, body: Data? = nil) async throws -> (Data, HTTPURLResponse) {
        var r = URLRequest(url: URL(string: Self.address + path)!)
        r.httpMethod = method
        r.httpBody = body
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        r.setValue(accept, forHTTPHeaderField: "Accept")
        r.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        r.setValue("Valerie", forHTTPHeaderField: "User-Agent")
        if let etag { r.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        do {
            let (data, response) = try await session.data(for: r)
            return (data, response as! HTTPURLResponse)
        } catch let e as URLError where e.code != .cancelled {
            throw SyncProblem.offline
        }
    }

    static func problem(_ response: HTTPURLResponse) -> SyncProblem {
        switch response.statusCode {
        case 401: .signedOut
        case 403 where response.value(forHTTPHeaderField: "x-ratelimit-remaining") == "0" || response.value(forHTTPHeaderField: "retry-after") != nil, 429: .rateLimited
        case 403, 404: .notFound
        case 409, 422: .busy
        default: .server(response.statusCode)
        }
    }

    func get(_ path: String, accept: String = "application/vnd.github+json") async throws -> Data {
        let (data, r) = try await send("GET", path, accept: accept)
        guard r.statusCode == 200 else { throw Self.problem(r) }
        return data
    }

    public struct Repo: Decodable, Sendable, Identifiable, Hashable {
        public var full_name: String
        public var `private`: Bool
        public var id: String { full_name }
    }

    /// Private repos this sign-in can open, the one named like a sync repo first.
    public func repos() async throws -> [Repo] {
        let all = try JSONDecoder().decode([Repo].self, from: await get("/user/repos?per_page=100&sort=pushed"))
        return all.filter(\.private).sorted { a, b in a.full_name.hasSuffix("/valerie-sync") && !b.full_name.hasSuffix("/valerie-sync") }
    }
}

extension GitHubAPI {
    /// What a repo turned out to be: the one that Valerie on a computer fills, one with nothing in it yet, one that's for
    /// something else, or one whose contents the token may not read.
    public enum Look: Sendable { case valerie, empty, other, closed }

    /// Checked before connecting, so that a wrong pick is said at once instead of syncing with nothing.
    public func look(at repo: String, branch: String = "main") async throws -> Look {
        struct Tree: Decodable { struct Entry: Decodable { var path: String }; var tree: [Entry] }
        let (data, r) = try await send("GET", "/repos/\(repo)/git/trees/\(branch)")
        switch r.statusCode {
        case 200: return try JSONDecoder().decode(Tree.self, from: data).tree.contains { ["config.yaml", Crypt.keyFileName, "devices"].contains($0.path) } ? .valerie : .other
        case 404: return .other
        case 409: return .empty
        case 403 where Self.problem(r) == .notFound: return .closed
        default: throw Self.problem(r)
        }
    }
}

/// Sync through the desktop's private GitHub repo. Only files whose SHA changed are downloaded.
public actor GitHubSyncBackend: SyncBackend {
    private struct Entry: Codable { var path: String; var type: String; var sha: String }
    private struct Tree: Codable { var tree: [Entry] }

    private let api: GitHubAPI
    private let repo: String
    private let branch: String
    private let cache: URL
    private var head: (etag: String, tree: Tree)?
    private var shas: [String: String] = [:]
    /// Files with logins by SHA. They're sealed, and still never saved outside the Keychain.
    private var logins: [String: Data] = [:]

    /// - Parameter repo: "owner/name".
    public init(api: GitHubAPI, repo: String, branch: String = "main", cache: URL) {
        (self.api, self.repo, self.branch, self.cache) = (api, repo, branch, cache)
        try? FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        var folder = cache
        try? folder.keepOutOfBackups()
    }

    public func read(passwords: Bool) async throws -> SyncFiles {
        let root = try await headTree()
        var wanted = root.tree.filter { $0.type == "blob" && ["config.yaml", Crypt.keyFileName].contains($0.path) }
        if let devices = root.tree.first(where: { $0.path == "devices" && $0.type == "tree" }) {
            let sub = try JSONDecoder().decode(Tree.self, from: await cached(devices.sha) { try await self.api.get("/repos/\(self.repo)/git/trees/\(devices.sha)") })
            wanted += sub.tree.filter { $0.type == "blob" && (passwords || !$0.path.hasSuffix(".passwords.enc")) }.map { Entry(path: "devices/" + $0.path, type: $0.type, sha: $0.sha) }
        }
        var out: SyncFiles = [:]
        shas = [:]
        try await withThrowingTaskGroup(of: (String, Data).self) { group in
            for e in wanted {
                shas[e.path] = e.sha
                let secret = e.path.hasSuffix(".passwords.enc")
                group.addTask {
                    (e.path, try await self.cached(e.sha, onDisk: !secret) { try await self.api.get("/repos/\(self.repo)/git/blobs/\(e.sha)", accept: "application/vnd.github.raw+json") })
                }
            }
            for try await (path, data) in group { out[path] = data }
        }
        logins = logins.filter { sha, _ in wanted.contains { $0.sha == sha } }
        dropCache(keeping: Set(wanted.map(\.sha) + root.tree.filter { $0.path == "devices" }.map(\.sha)))
        return out
    }

    /// The branch as it is right now: the desktop sometimes replaces the repo's history, so nothing is assumed.
    private func headTree() async throws -> Tree {
        let (data, r) = try await api.send("GET", "/repos/\(repo)/git/trees/\(branch)", etag: head?.etag)
        if r.statusCode == 304, let head { return head.tree }
        guard r.statusCode == 200 else { throw GitHubAPI.problem(r) }
        let tree = try JSONDecoder().decode(Tree.self, from: data)
        head = r.value(forHTTPHeaderField: "ETag").map { ($0, tree) }
        return tree
    }

    // Git objects never change under a SHA, so a saved copy is always right.
    private func cached(_ sha: String, onDisk: Bool = true, _ fetch: @Sendable () async throws -> Data) async throws -> Data {
        guard onDisk else {
            if let d = logins[sha] { return d }
            let d = try await fetch()
            logins[sha] = d
            return d
        }
        let file = cache.appending(path: sha)
        if let d = try? Data(contentsOf: file) { return d }
        let d = try await fetch()
        try? d.save(to: file)
        return d
    }

    private func dropCache(keeping: Set<String>) {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: cache.path)) ?? [] where !keeping.contains(name) {
            try? FileManager.default.removeItem(at: cache.appending(path: name))
        }
    }

    public func write(_ path: String, _ data: Data, message: String) async throws {
        struct Body: Encodable { var message, content, branch: String; var sha: String? }
        struct Found: Decodable { var sha: String }
        struct Put: Decodable { var content: Found }
        for attempt in 1...4 {
            let body = try JSONEncoder().encode(Body(message: message, content: data.base64EncodedString(), branch: branch, sha: shas[path]))
            let (reply, r) = try await api.send("PUT", "/repos/\(repo)/contents/\(path)", body: body)
            if r.statusCode == 200 || r.statusCode == 201 {
                shas[path] = (try? JSONDecoder().decode(Put.self, from: reply))?.content.sha
                head = nil
                return
            }
            guard r.statusCode == 409 || r.statusCode == 422 else {
                let problem = GitHubAPI.problem(r)
                throw problem == .notFound ? .readOnly : problem // it was read a moment ago
            }
            // The file or the branch moved meanwhile: look up this phone's own file again and retry.
            try await Task.sleep(for: .milliseconds(150 * attempt * attempt))
            let (found, f) = try await api.send("GET", "/repos/\(repo)/contents/\(path)?ref=\(branch)")
            shas[path] = f.statusCode == 200 ? try JSONDecoder().decode(Found.self, from: found).sha : nil
        }
        throw SyncProblem.busy
    }
}

/// GitHub's device flow: show a code, wait while the person approves Valerie in a browser.
public struct GitHubDeviceFlow: Sendable {
    public enum Problem: Error, Equatable, LocalizedError {
        case denied, expired

        public var errorDescription: String? {
            switch self {
            case .denied: String(localized: "GitHub says that the sign-in was cancelled. You can try again.")
            case .expired: String(localized: "That code has expired. Sign in again to get a new one.")
            }
        }
    }

    public struct Code: Decodable, Sendable { public var user_code, verification_uri: String; var device_code: String; var interval: Int?; var expires_in: Int? }
    private struct Reply: Decodable { var access_token: String?; var error: String? }
    let clientID: String
    let session: URLSession

    public init(clientID: String, session: URLSession = GitHubAPI.defaultSession) { (self.clientID, self.session) = (clientID, session) }

    private func post<T: Decodable>(_ url: String, _ form: [(String, String)]) async throws -> T {
        var r = URLRequest(url: URL(string: url)!)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        r.httpBody = Data(form.map { "\($0)=\(Routing.formEncode($1))" }.joined(separator: "&").utf8)
        do { return try JSONDecoder().decode(T.self, from: try await session.data(for: r).0) } catch is URLError { throw SyncProblem.offline }
    }

    public func start() async throws -> Code {
        try await post(GitHubAPI.site + "/login/device/code", [("client_id", clientID), ("scope", "repo")])
    }

    public func token(for code: Code) async throws -> String {
        var wait = code.interval ?? 5
        let deadline = Date(timeIntervalSinceNow: Double(code.expires_in ?? 900))
        while Date() < deadline {
            try await Task.sleep(for: .seconds(wait))
            // One lost request doesn't end the sign-in: iOS drops them while you're in another app.
            guard let r: Reply = try? await post(GitHubAPI.site + "/login/oauth/access_token", [
                ("client_id", clientID), ("device_code", code.device_code), ("grant_type", "urn:ietf:params:oauth:grant-type:device_code"),
            ]) else { continue }
            if let t = r.access_token { return t }
            switch r.error {
            case "authorization_pending": continue
            case "slow_down": wait += 5
            case "access_denied": throw Problem.denied
            case "expired_token": throw Problem.expired
            default: throw SyncProblem.signedOut
            }
        }
        throw Problem.expired
    }
}
