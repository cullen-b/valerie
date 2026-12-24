import CryptoKit
import Foundation

/// Why an extension can't be added, in words for people.
public enum ExtensionProblem: LocalizedError, Equatable {
    case notAZip, tooBig, damaged, unsafe, cantRead, noManifest, badManifest, changed(String), noList

    public var errorDescription: String? {
        switch self {
        case .notAZip: "That isn’t a .zip file that Valerie can open."
        case .tooBig: "It’s too big for an extension."
        case .damaged: "The file is damaged. Download it again and try once more."
        case .unsafe: "Something in it tries to reach outside its own folder, so Valerie didn’t open it."
        case .cantRead: "It’s locked with a password or packed in a way that Valerie can’t read."
        case .noManifest: "There’s no browser extension in it: manifest.json is missing."
        case .badManifest: "Its manifest.json can’t be read, or has no name or version of its format."
        case .changed(let file): "\(file) isn’t the file that was checked for the marketplace, so nothing was added."
        case .noList: "The marketplace can’t be read right now."
        }
    }
}

/// The files of an extension, which all stay inside its folder.
public enum ExtensionFiles {
    /// The names on the way to a file; an error when they could lead anywhere else.
    static func parts(_ path: String) throws(ExtensionProblem) -> [Substring] {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !path.isEmpty, path.utf8.count <= 1000, !path.contains("\\"), !path.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }),
              parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && $0.utf8.count <= 255 }) else { throw .unsafe }
        return parts
    }

    public static func write(_ data: Data, _ path: String, in folder: URL) throws {
        guard !(try parts(path)).contains(where: { $0.hasPrefix(".") }) else { throw ExtensionProblem.unsafe }
        let file = folder.appending(path: path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file, options: [.withoutOverwriting, .completeFileProtectionUntilFirstUserAuthentication])
    }
}

/// What an extension says about itself.
public struct ExtensionManifest: Sendable, Equatable {
    public var name = ""
    public var summary = ""
    public var version = ""
    /// What it wants from the start, and the sites: those of its scripts too.
    public var permissions: [String] = []
    public var hosts: [String] = []
    public var hasOptions = false
    /// What it uses that doesn't work here.
    public var limits: [String] = []

    /// The permissions that WebKit knows and Valerie gives. Without `nativeMessaging`: there's no app on this device for it to talk to.
    public static let known: Set<String> = ["activeTab", "alarms", "clipboardWrite", "contextMenus", "cookies", "declarativeNetRequest", "declarativeNetRequestFeedback",
                                            "declarativeNetRequestWithHostAccess", "menus", "scripting", "storage", "tabs", "unlimitedStorage", "webNavigation", "webRequest"]

    init(name: String) { self.name = name }

    public init(folder: URL) throws(ExtensionProblem) {
        guard let data = try? Data(contentsOf: folder.appending(path: "manifest.json")) else { throw .noManifest }
        try self.init(data) { locale in try? Data(contentsOf: folder.appending(path: "_locales/\(locale)/messages.json")) }
        // Only a worker can do this, see `withoutWorker`.
        let background = Self.object(data)?["background"] as? [String: Any], scripts = background?["scripts"] as? [String] ?? [background?["service_worker"] as? String].compactMap(\.self)
        let loads = scripts.contains { s in
            guard (try? ExtensionFiles.parts(s)) != nil, let d = try? Data(contentsOf: folder.appending(path: s), options: .mappedIfSafe) else { return false }
            return d.range(of: Data("importScripts(".utf8)) != nil
        }
        if loads { limits.append("Some of what it does in the background") }
    }

    /// The manifest with its background as a page's scripts instead of a service worker, or nil when it has none. WebKit runs service workers
    /// only in apps that Apple lets be a default browser, and elsewhere the extension would wait for its own forever, without an error.
    static func withoutWorker(_ data: Data) -> Data? {
        guard var m = object(data), let b = m["background"] as? [String: Any], let worker = b["service_worker"] as? String else { return nil }
        var new: [String: Any] = ["persistent": false]
        if let page = b["page"] { new["page"] = page } else { new["scripts"] = b["scripts"] ?? [worker] }
        new["type"] = b["type"]
        m["background"] = new
        return try? JSONSerialization.data(withJSONObject: m)
    }

    /// Reads an extension that was just unpacked, and makes it ready to run here.
    public static func prepare(_ folder: URL) throws -> ExtensionManifest {
        let file = folder.appending(path: "manifest.json")
        if let new = (try? Data(contentsOf: file)).flatMap(withoutWorker) { try new.save(to: file) }
        return try ExtensionManifest(folder: folder)
    }

    init(_ data: Data, messages: (String) -> Data? = { _ in nil }) throws(ExtensionProblem) {
        guard let m = Self.object(data), let format = m["manifest_version"] as? Int, [2, 3].contains(format) else { throw .badManifest }
        let locale = (m["default_locale"] as? String).flatMap { $0.contains("/") || $0.hasPrefix(".") ? nil : $0 } ?? "en"
        let words = messages(locale).flatMap(Self.object) ?? [:]
        func text(_ key: String) -> String {
            let raw = m[key] as? String ?? ""
            guard raw.hasPrefix("__MSG_"), raw.hasSuffix("__") else { return raw.trimmingCharacters(in: .whitespacesAndNewlines) }
            let name = raw.dropFirst(6).dropLast(2).lowercased()
            return (words.first { $0.key.lowercased() == name }?.value as? [String: Any])?["message"] as? String ?? ""
        }
        func list(_ key: String, in o: [String: Any]? = nil) -> [String] { ((o ?? m)[key] as? [Any] ?? []).compactMap { $0 as? String } }
        (name, summary, version) = (String(text("name").prefix(80)), String(text("description").prefix(300)), String(text("version").prefix(40)))
        guard !name.isEmpty else { throw .badManifest }
        let asked = list("permissions")
        permissions = asked.filter { !Self.isSite($0) }.once
        let scripts = (m["content_scripts"] as? [[String: Any]] ?? []).flatMap { list("matches", in: $0) }
        hosts = (asked.filter(Self.isSite) + list("host_permissions") + scripts).once
        hasOptions = m["options_ui"] != nil || m["options_page"] != nil

        var others = permissions.filter { !Self.known.contains($0) }
        func has(_ p: String) -> Bool { others.contains(p) }
        if has("nativeMessaging") { limits.append("Talking to its app on a computer") }
        if has("webRequestBlocking") { limits.append("Stopping what pages load in the way older ad blockers do") }
        if has("sidePanel") || m["side_panel"] != nil || m["sidebar_action"] != nil { limits.append("Its side panel") }
        if m["devtools_page"] != nil { limits.append("Its panels for developers") }
        if m["chrome_url_overrides"] != nil { limits.append("Its own new tab page") }
        if m["commands"] != nil { limits.append("Its keyboard shortcuts") }
        if asked.contains("contextMenus") || asked.contains("menus") { limits.append("Its items in menus") }
        others.removeAll { ["nativeMessaging", "webRequestBlocking", "sidePanel"].contains($0) }
        if !others.isEmpty { limits.append("Features that only computer browsers have (\(others.map { String($0.prefix(40)) }.joined(separator: ", ")))") }
    }

    private static func object(_ d: Data) -> [String: Any]? {
        let bom = Data([0xEF, 0xBB, 0xBF])
        return (try? JSONSerialization.jsonObject(with: d.starts(with: bom) ? Data(d.dropFirst(3)) : d)) as? [String: Any]
    }

    static func isSite(_ p: String) -> Bool { p == "<all_urls>" || p.contains("://") }

    /// What it can read and do with these, in plain words.
    public static func access(permissions: [String], hosts: [String]) -> [String] {
        let sites = hosts.compactMap(site).once, all = sites.contains("*"), has = Set(permissions)
        var out: [String] = []
        if all {
            out.append("Read and change every page you open, with what you type there")
        } else if !sites.isEmpty {
            let some = sites.prefix(4).joined(separator: ", ")
            out.append("Read and change pages on \(some)\(sites.count > 4 ? " and \(sites.count - 4) more" : "")")
        }
        if !all, has.contains("activeTab") { out.append("Read and change the page you’re on when you tap its button") }
        if has.contains("tabs") { out.append("See the addresses and titles of your open tabs") }
        if has.contains("cookies") { out.append("Read and change cookies, which keep you signed in, on the sites it can read") }
        if has.contains("webNavigation") || has.contains("webRequest") { out.append("See which addresses pages load") }
        if has.contains(where: { $0.hasPrefix("declarativeNetRequest") }) { out.append("Block or change what pages load") }
        if has.contains("clipboardWrite") { out.append("Put things on the clipboard") }
        return out.isEmpty ? ["Nothing on your pages"] : out
    }

    /// The site that a pattern like `*://*.example.com/*` is about; "*" for all of them.
    static func site(_ pattern: String) -> String? {
        if pattern == "<all_urls>" { return "*" }
        guard let r = pattern.range(of: "://"), !pattern.hasPrefix("file:") else { return nil }
        let host = String(pattern[r.upperBound...].prefix { $0 != "/" })
        return host.hasPrefix("*.") ? String(host.dropFirst(2)) : host.isEmpty ? nil : host
    }
}

/// An extension on this device. Nothing about it syncs.
public struct InstalledExtension: Codable, Sendable, Equatable, Identifiable {
    /// WebKit keeps what the extension saves under this.
    public var id = UUID().uuidString.lowercased()
    /// Where its own pages live, and the name of its folder. Each version has a new one, so WebKit never runs an old version's worker.
    public var place = ""
    public var title = ""
    public var summary = ""
    public var version = ""
    public var on = true
    /// You let it into private tabs.
    public var inPrivate = false
    /// Its name in the marketplace, and which files came from there; nil: from a file.
    public var market: String?
    public var stamp = ""
    /// What you agreed to when you added it, and what you gave it since.
    public var agreed: [String] = []
    public var agreedHosts: [String] = []
    public var given: [String] = []
    public var givenHosts: [String] = []

    enum CodingKeys: CodingKey { case id, place, title, summary, version, on, inPrivate, market, stamp, agreed, agreedHosts, given, givenHosts }

    public init(_ m: ExtensionManifest, place: String, market: String? = nil, stamp: String = "") {
        (self.place, title, summary, version, self.market, self.stamp) = (place, m.name, m.summary, m.version, market, stamp)
        (agreed, agreedHosts) = (m.permissions.filter(ExtensionManifest.known.contains), m.hosts)
    }

    /// A new version of it: it keeps what it saved and how you set it.
    public func updated(_ m: ExtensionManifest, place: String, stamp: String) -> InstalledExtension {
        var e = InstalledExtension(m, place: place, market: market, stamp: stamp)
        (e.id, e.on, e.inPrivate, e.given, e.givenHosts) = (id, on, inPrivate, given, givenHosts)
        return e
    }

    public var access: [String] { ExtensionManifest.access(permissions: (agreed + given).once, hosts: (agreedHosts + givenHosts).once) }
}

/// An extension that the marketplace lists, with each of its files and what that file must be.
public struct ExtensionOffer: Decodable, Sendable, Equatable, Identifiable {
    public struct File: Decodable, Sendable, Equatable {
        public var path: String
        public var url: String
        public var sha256: String

        /// The file, if it's the one that was checked.
        public func checked(_ data: Data) throws(ExtensionProblem) -> Data {
            guard Crypt.hex(SHA256.hash(data: data)).caseInsensitiveCompare(sha256) == .orderedSame else { throw .changed(path) }
            return data
        }
    }

    public var name: String
    public var description: String?
    public var author: String?
    public var files: [File]
    public var id: String { name }
    /// Changes when any of its files does.
    public var stamp: String { files.map { $0.sha256.prefix(8).lowercased() }.joined() }
    public var title: String { name.split(separator: "-").map(\.capitalized).joined(separator: " ") }

    /// What the marketplace's list offers. An entry with anything odd about it isn't offered.
    public static func list(_ json: Data, limits: ZipArchive.Limits = .init()) throws(ExtensionProblem) -> [ExtensionOffer] {
        struct Lenient: Decodable {
            var offer: ExtensionOffer?
            init(from d: Decoder) throws { offer = try? ExtensionOffer(from: d) }
        }
        struct Index: Decodable { var extensions: [Lenient]? }
        guard let index = try? JSONDecoder().decode(Index.self, from: json) else { throw .noList }
        return (index.extensions ?? []).compactMap(\.offer).filter { $0.isSound && $0.files.count <= limits.count }
    }

    var isSound: Bool {
        let plain = Set("abcdefghijklmnopqrstuvwxyz0123456789-")
        guard !name.isEmpty, name.count <= 60, !name.hasPrefix("-"), name.allSatisfy(plain.contains), files.contains(where: { $0.path == "manifest.json" }),
              Set(files.map { $0.path.lowercased() }).count == files.count else { return false }
        return files.allSatisfy { f in
            guard let parts = try? ExtensionFiles.parts(f.path) else { return false }
            return !parts.contains { $0.hasPrefix(".") } && URL(string: f.url)?.scheme == "https" && f.sha256.count == 64 && f.sha256.allSatisfy(\.isHexDigit)
        }
    }
}

extension Array where Element: Hashable {
    /// Each once, in the order they came.
    public var once: [Element] {
        var seen = Set<Element>()
        return filter { seen.insert($0).inserted }
    }
}
import CryptoKit
import Foundation

/// Why an extension can't be added, in words for people.
public enum ExtensionProblem: LocalizedError, Equatable {
    case notAZip, tooBig, damaged, unsafe, cantRead, noManifest, badManifest, changed(String), noList

    public var errorDescription: String? {
        switch self {
        case .notAZip: "That isn’t a .zip file that Valerie can open."
        case .tooBig: "It’s too big for an extension."
        case .damaged: "The file is damaged. Download it again and try once more."
        case .unsafe: "Something in it tries to reach outside its own folder, so Valerie didn’t open it."
        case .cantRead: "It’s locked with a password or packed in a way that Valerie can’t read."
        case .noManifest: "There’s no browser extension in it: manifest.json is missing."
        case .badManifest: "Its manifest.json can’t be read, or has no name or version of its format."
        case .changed(let file): "\(file) isn’t the file that was checked for the marketplace, so nothing was added."
        case .noList: "The marketplace can’t be read right now."
        }
    }
}

/// The files of an extension, which all stay inside its folder.
public enum ExtensionFiles {
    /// The names on the way to a file; an error when they could lead anywhere else.
    static func parts(_ path: String) throws(ExtensionProblem) -> [Substring] {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !path.isEmpty, path.utf8.count <= 1000, !path.contains("\\"), !path.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }),
              parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && $0.utf8.count <= 255 }) else { throw .unsafe }
        return parts
    }

    public static func write(_ data: Data, _ path: String, in folder: URL) throws {
        guard !(try parts(path)).contains(where: { $0.hasPrefix(".") }) else { throw ExtensionProblem.unsafe }
        let file = folder.appending(path: path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file, options: [.withoutOverwriting, .completeFileProtectionUntilFirstUserAuthentication])
    }
}

/// What an extension says about itself.
public struct ExtensionManifest: Sendable, Equatable {
    public var name = ""
    public var summary = ""
    public var version = ""
    /// What it wants from the start, and the sites: those of its scripts too.
    public var permissions: [String] = []
    public var hosts: [String] = []
    public var hasOptions = false
    /// What it uses that doesn't work here.
    public var limits: [String] = []

    /// The permissions that WebKit knows and Valerie gives. Without `nativeMessaging`: there's no app on this device for it to talk to.
    public static let known: Set<String> = ["activeTab", "alarms", "clipboardWrite", "contextMenus", "cookies", "declarativeNetRequest", "declarativeNetRequestFeedback",
                                            "declarativeNetRequestWithHostAccess", "menus", "scripting", "storage", "tabs", "unlimitedStorage", "webNavigation", "webRequest"]

    public init(folder: URL) throws(ExtensionProblem) {
        guard let data = try? Data(contentsOf: folder.appending(path: "manifest.json")) else { throw .noManifest }
        try self.init(data) { locale in try? Data(contentsOf: folder.appending(path: "_locales/\(locale)/messages.json")) }
    }

    init(_ data: Data, messages: (String) -> Data? = { _ in nil }) throws(ExtensionProblem) {
        guard let m = Self.object(data), let format = m["manifest_version"] as? Int, [2, 3].contains(format) else { throw .badManifest }
        let locale = (m["default_locale"] as? String).flatMap { $0.contains("/") || $0.hasPrefix(".") ? nil : $0 } ?? "en"
        let words = messages(locale).flatMap(Self.object) ?? [:]
        func text(_ key: String) -> String {
            let raw = m[key] as? String ?? ""
            guard raw.hasPrefix("__MSG_"), raw.hasSuffix("__") else { return raw.trimmingCharacters(in: .whitespacesAndNewlines) }
            let name = raw.dropFirst(6).dropLast(2).lowercased()
            return (words.first { $0.key.lowercased() == name }?.value as? [String: Any])?["message"] as? String ?? ""
        }
        func list(_ key: String, in o: [String: Any]? = nil) -> [String] { ((o ?? m)[key] as? [Any] ?? []).compactMap { $0 as? String } }
        (name, summary, version) = (String(text("name").prefix(80)), String(text("description").prefix(300)), String(text("version").prefix(40)))
        guard !name.isEmpty else { throw .badManifest }
        let asked = list("permissions")
        permissions = asked.filter { !Self.isSite($0) }.once
        let scripts = (m["content_scripts"] as? [[String: Any]] ?? []).flatMap { list("matches", in: $0) }
        hosts = (asked.filter(Self.isSite) + list("host_permissions") + scripts).once
        hasOptions = m["options_ui"] != nil || m["options_page"] != nil

        var others = permissions.filter { !Self.known.contains($0) }
        func has(_ p: String) -> Bool { others.contains(p) }
        if has("nativeMessaging") { limits.append("Talking to its app on a computer") }
        if has("webRequestBlocking") { limits.append("Stopping what pages load in the way older ad blockers do") }
        if has("sidePanel") || m["side_panel"] != nil || m["sidebar_action"] != nil { limits.append("Its side panel") }
        if m["devtools_page"] != nil { limits.append("Its panels for developers") }
        if m["chrome_url_overrides"] != nil { limits.append("Its own new tab page") }
        if m["commands"] != nil { limits.append("Its keyboard shortcuts") }
        if asked.contains("contextMenus") || asked.contains("menus") { limits.append("Its items in menus") }
        others.removeAll { ["nativeMessaging", "webRequestBlocking", "sidePanel"].contains($0) }
        if !others.isEmpty { limits.append("Features that only computer browsers have (\(others.map { String($0.prefix(40)) }.joined(separator: ", ")))") }
    }

    private static func object(_ d: Data) -> [String: Any]? {
        let bom = Data([0xEF, 0xBB, 0xBF])
        return (try? JSONSerialization.jsonObject(with: d.starts(with: bom) ? Data(d.dropFirst(3)) : d)) as? [String: Any]
    }

    static func isSite(_ p: String) -> Bool { p == "<all_urls>" || p.contains("://") }

    /// What it can read and do with these, in plain words.
    public static func access(permissions: [String], hosts: [String]) -> [String] {
        let sites = hosts.compactMap(site).once, all = sites.contains("*"), has = Set(permissions)
        var out: [String] = []
        if all {
            out.append("Read and change every page you open, with what you type there")
        } else if !sites.isEmpty {
            let some = sites.prefix(4).joined(separator: ", ")
            out.append("Read and change pages on \(some)\(sites.count > 4 ? " and \(sites.count - 4) more" : "")")
        }
        if !all, has.contains("activeTab") { out.append("Read and change the page you’re on when you tap its button") }
        if has.contains("tabs") { out.append("See the addresses and titles of your open tabs") }
        if has.contains("cookies") { out.append("Read and change cookies, which keep you signed in, on the sites it can read") }
        if has.contains("webNavigation") || has.contains("webRequest") { out.append("See which addresses pages load") }
        if has.contains(where: { $0.hasPrefix("declarativeNetRequest") }) { out.append("Block or change what pages load") }
        if has.contains("clipboardWrite") { out.append("Put things on the clipboard") }
        return out.isEmpty ? ["Nothing on your pages"] : out
    }

    /// The site that a pattern like `*://*.example.com/*` is about; "*" for all of them.
    static func site(_ pattern: String) -> String? {
        if pattern == "<all_urls>" { return "*" }
        guard let r = pattern.range(of: "://"), !pattern.hasPrefix("file:") else { return nil }
        let host = String(pattern[r.upperBound...].prefix { $0 != "/" })
        return host.hasPrefix("*.") ? String(host.dropFirst(2)) : host.isEmpty ? nil : host
    }
}

/// An extension on this device. Nothing about it syncs.
public struct InstalledExtension: Codable, Sendable, Equatable, Identifiable {
    /// WebKit keeps what the extension saves under this.
    public var id = UUID().uuidString.lowercased()
    /// Where its own pages live, and the name of its folder. Each version has a new one, so WebKit never runs an old version's worker.
    public var place = ""
    public var title = ""
    public var summary = ""
    public var version = ""
    public var on = true
    /// You let it into private tabs.
    public var inPrivate = false
    /// Its name in the marketplace, and which files came from there; nil: from a file.
    public var market: String?
    public var stamp = ""
    /// What you agreed to when you added it, and what you gave it since.
    public var agreed: [String] = []
    public var agreedHosts: [String] = []
    public var given: [String] = []
    public var givenHosts: [String] = []

    enum CodingKeys: CodingKey { case id, place, title, summary, version, on, inPrivate, market, stamp, agreed, agreedHosts, given, givenHosts }

    public init(_ m: ExtensionManifest, place: String, market: String? = nil, stamp: String = "") {
        (self.place, title, summary, version, self.market, self.stamp) = (place, m.name, m.summary, m.version, market, stamp)
        (agreed, agreedHosts) = (m.permissions.filter(ExtensionManifest.known.contains), m.hosts)
    }

    /// A new version of it: it keeps what it saved and how you set it.
    public func updated(_ m: ExtensionManifest, place: String, stamp: String) -> InstalledExtension {
        var e = InstalledExtension(m, place: place, market: market, stamp: stamp)
        (e.id, e.on, e.inPrivate, e.given, e.givenHosts) = (id, on, inPrivate, given, givenHosts)
        return e
    }

    public var access: [String] { ExtensionManifest.access(permissions: (agreed + given).once, hosts: (agreedHosts + givenHosts).once) }
}

/// An extension that the marketplace lists, with each of its files and what that file must be.
public struct ExtensionOffer: Decodable, Sendable, Equatable, Identifiable {
    public struct File: Decodable, Sendable, Equatable {
        public var path: String
        public var url: String
        public var sha256: String

        /// The file, if it's the one that was checked.
        public func checked(_ data: Data) throws(ExtensionProblem) -> Data {
            guard Crypt.hex(SHA256.hash(data: data)).caseInsensitiveCompare(sha256) == .orderedSame else { throw .changed(path) }
            return data
        }
    }

    public var name: String
    public var description: String?
    public var author: String?
    public var files: [File]
    public var id: String { name }
    /// Changes when any of its files does.
    public var stamp: String { files.map { $0.sha256.prefix(8).lowercased() }.joined() }
    public var title: String { name.split(separator: "-").map(\.capitalized).joined(separator: " ") }

    /// What the marketplace's list offers. An entry with anything odd about it isn't offered.
    public static func list(_ json: Data, limits: ZipArchive.Limits = .init()) throws(ExtensionProblem) -> [ExtensionOffer] {
        struct Lenient: Decodable {
            var offer: ExtensionOffer?
            init(from d: Decoder) throws { offer = try? ExtensionOffer(from: d) }
        }
        struct Index: Decodable { var extensions: [Lenient]? }
        guard let index = try? JSONDecoder().decode(Index.self, from: json) else { throw .noList }
        return (index.extensions ?? []).compactMap(\.offer).filter { $0.isSound && $0.files.count <= limits.count }
    }

    var isSound: Bool {
        let plain = Set("abcdefghijklmnopqrstuvwxyz0123456789-")
        guard !name.isEmpty, name.count <= 60, !name.hasPrefix("-"), name.allSatisfy(plain.contains), files.contains(where: { $0.path == "manifest.json" }),
              Set(files.map { $0.path.lowercased() }).count == files.count else { return false }
        return files.allSatisfy { f in
            guard let parts = try? ExtensionFiles.parts(f.path) else { return false }
            return !parts.contains { $0.hasPrefix(".") } && URL(string: f.url)?.scheme == "https" && f.sha256.count == 64 && f.sha256.allSatisfy(\.isHexDigit)
        }
    }
}

extension Array where Element: Hashable {
    /// Each once, in the order they came.
    public var once: [Element] {
        var seen = Set<Element>()
        return filter { seen.insert($0).inserted }
    }
}
