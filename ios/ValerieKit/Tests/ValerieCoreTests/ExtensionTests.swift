import CryptoKit
import Foundation
import Testing
@testable import ValerieCore

/// A .zip made by hand, so that it can lie about itself.
struct ZipMaker {
    struct Entry { var name: String, data: Data, packed: Data?, mode = 0, flags = 0, size: Int?, crc: UInt32? }
    var entries: [Entry] = []

    mutating func add(_ name: String, _ text: String, deflated: Bool = false, mode: Int = 0, flags: Int = 0, size: Int? = nil, crc: UInt32? = nil) {
        let data = Data(text.utf8)
        entries.append(Entry(name: name, data: data, packed: deflated ? try? (data as NSData).compressed(using: .zlib) as Data : nil, mode: mode, flags: flags, size: size, crc: crc))
    }

    var data: Data {
        func n(_ v: Int, _ bytes: Int) -> Data { Data((0..<bytes).map { UInt8(v >> ($0 * 8) & 0xFF) }) }
        var files = Data(), list = Data()
        for e in entries {
            let body = e.packed ?? e.data, name = Data(e.name.utf8), method = e.packed == nil ? 0 : 8
            let common = n(e.flags, 2) + n(method, 2) + n(0, 4) + n(Int(e.crc ?? ZipArchive.crc(e.data)), 4) + n(body.count, 4) + n(e.size ?? e.data.count, 4) + n(name.count, 2) + n(0, 2)
            list += n(0x0201_4B50, 4) + n(0x0314, 2) + n(20, 2) + common + n(0, 2) + n(0, 2) + n(0, 2) + n(e.mode << 16, 4) + n(files.count, 4) + name
            files += n(0x0403_4B50, 4) + n(20, 2) + common + name + body
        }
        return files + list + n(0x0605_4B50, 4) + n(0, 4) + n(entries.count, 2) + n(entries.count, 2) + n(list.count, 4) + n(files.count, 4) + n(0, 2)
    }
}

struct ExtensionTests {
    let folder = FileManager.default.temporaryDirectory.appending(path: "ext-\(UUID().uuidString)/inside")

    func names() -> [String] {
        ((try? FileManager.default.subpathsOfDirectory(atPath: folder.path)) ?? []).filter { !(folder.appending(path: $0).hasDirectoryPath) && $0.contains(".") }.sorted()
    }

    func unpack(_ change: (inout ZipMaker) -> Void, limits: ZipArchive.Limits = .init()) throws {
        var z = ZipMaker()
        change(&z)
        try ZipArchive(z.data, limits: limits).unpackExtension(to: folder)
    }

    @Test func unpacksWhatIsPackedEitherWay() throws {
        let long = String(repeating: "valerie ", count: 5000)
        try unpack { z in
            z.add("manifest.json", "{}")
            z.add("js/", "")
            z.add("js/content.js", long, deflated: true, mode: 0o100644)
            z.add("empty.css", "", deflated: true)
            z.add(".DS_Store", "x")
            z.add("__MACOSX/manifest.json", "x")
        }
        #expect(names() == ["empty.css", "js/content.js", "manifest.json"])
        #expect(try String(contentsOf: folder.appending(path: "js/content.js"), encoding: .utf8) == long)
    }

    @Test func findsTheExtensionOneFolderDown() throws {
        try unpack { $0.add("my-extension/manifest.json", "{}"); $0.add("my-extension/a/b.js", "1") }
        #expect(names() == ["a/b.js", "manifest.json"])
        #expect(throws: ExtensionProblem.noManifest) { try unpack { $0.add("one/manifest.json", "{}"); $0.add("two/b.js", "1") } }
        #expect(throws: ExtensionProblem.noManifest) { try unpack { $0.add("readme.txt", "hello") } }
    }

    /// One made by the system's own archiver, as Files makes them.
    @Test func readsAZipFromTheSystem() throws {
        let from = FileManager.default.temporaryDirectory.appending(path: "zip-\(UUID().uuidString)/tiny")
        try FileManager.default.createDirectory(at: from, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: from.appending(path: "manifest.json"))
        try Data(String(repeating: "a", count: 9000).utf8).write(to: from.appending(path: "long.js"))
        var zip: Data?, trouble: NSError?
        NSFileCoordinator().coordinate(readingItemAt: from, options: .forUploading, error: &trouble) { zip = try? Data(contentsOf: $0) }
        try ZipArchive(#require(zip)).unpackExtension(to: folder)
        #expect(names() == ["long.js", "manifest.json"])
    }

    @Test(arguments: ["../out.js", "a/../../out.js", "/etc/out.js", "a//b.js", "a\\..\\b.js", "./b.js", "a/..", "", "a\u{0}b.js"])
    func neverWritesOutsideItsFolder(_ name: String) {
        #expect(throws: ExtensionProblem.unsafe) { try unpack { $0.add("manifest.json", "{}"); $0.add(name, "x") } }
        #expect(!FileManager.default.fileExists(atPath: folder.path), "nothing is written before all of it is looked at")
        #expect(throws: ExtensionProblem.unsafe) { try ExtensionFiles.write(Data(), name, in: folder) }
    }

    @Test func refusesLinksPasswordsAndDoubles() {
        #expect(throws: ExtensionProblem.unsafe) { try unpack { $0.add("manifest.json", "{}"); $0.add("link", "/etc/passwd", mode: 0o120777) } }
        #expect(throws: ExtensionProblem.cantRead) { try unpack { $0.add("manifest.json", "{}", flags: 1) } }
        #expect(throws: ExtensionProblem.unsafe) { try unpack { $0.add("manifest.json", "{}"); $0.add("Manifest.json", "[]") } }
    }

    @Test func refusesWhatIsTooBigOrDamaged() {
        var small = ZipArchive.Limits()
        (small.file, small.total, small.count) = (100, 150, 3)
        let hundred = String(repeating: "x", count: 100)
        #expect(throws: ExtensionProblem.tooBig) { try unpack({ $0.add("manifest.json", hundred + "x") }, limits: small) }
        #expect(throws: ExtensionProblem.tooBig) { try unpack({ $0.add("manifest.json", hundred); $0.add("b", hundred) }, limits: small) }
        #expect(throws: ExtensionProblem.tooBig) { try unpack({ z in for i in 0..<4 { z.add("\(i)", "") } }, limits: small) }
        #expect(throws: ExtensionProblem.damaged, "says it's small and isn't") { try unpack { $0.add("manifest.json", hundred, deflated: true, size: 50) } }
        #expect(throws: ExtensionProblem.damaged) { try unpack { $0.add("manifest.json", "{}", crc: 7) } }
        #expect(throws: ExtensionProblem.notAZip) { try ZipArchive(Data("<html>".utf8)) }
        var z = ZipMaker()
        z.add("manifest.json", hundred)
        for cut in 1..<z.data.count { #expect(throws: (any Error).self) { try ZipArchive(z.data.dropLast(cut)).unpackExtension(to: folder) } }
        for cut in 1..<z.data.count { _ = try? ZipArchive(z.data.dropFirst(cut)).unpackExtension(to: folder.appending(path: "\(cut)")) }
    }

    @Test func saysWhatAnExtensionCanDo() throws {
        func read(_ json: String) throws -> [String] {
            let m = try ExtensionManifest(Data(json.utf8))
            return ExtensionManifest.access(permissions: m.permissions, hosts: m.hosts)
        }
        #expect(try read(#"{"manifest_version":3,"name":"A","permissions":["storage","activeTab"]}"#) == ["Read and change the page you’re on when you tap its button"])
        #expect(try read(#"{"manifest_version":3,"name":"A","permissions":["storage"]}"#) == ["Nothing on your pages"])
        #expect(try read(#"{"manifest_version":3,"name":"A","content_scripts":[{"matches":["*://*.example.com/*","https://a.org/x*"],"js":["a.js"]}]}"#)
            == ["Read and change pages on example.com, a.org"])
        let all = try read(#"{"manifest_version":2,"name":"A","permissions":["tabs","cookies","<all_urls>","activeTab"]}"#)
        #expect(all.count == 3 && all[0].hasPrefix("Read and change every page") && all[2].contains("signed in"))
        #expect(try read(#"{"manifest_version":3,"name":"A","host_permissions":["https://*/*"]}"#)[0].contains("every page"))
    }

    @Test func readsTheManifest() throws {
        let words = Data(#"{"appName":{"message":"Tiny Tool"}}"#.utf8)
        let m = try ExtensionManifest(Data("\u{FEFF}{\"manifest_version\":3,\"name\":\"__MSG_appname__\",\"version\":\"1.2\",\"default_locale\":\"en\",\"options_ui\":{\"page\":\"o.html\"}}".utf8)) { $0 == "en" ? words : nil }
        #expect(m.name == "Tiny Tool" && m.version == "1.2" && m.hasOptions && m.limits.isEmpty)
        for bad in ["[]", "{", #"{"name":"A"}"#, #"{"manifest_version":3}"#, #"{"manifest_version":1,"name":"A"}"#] {
            #expect(throws: ExtensionProblem.badManifest) { try ExtensionManifest(Data(bad.utf8)) }
        }
    }

    @Test func runsTheBackgroundWithoutAServiceWorker() throws {
        try unpack { $0.add("manifest.json", #"{"manifest_version":3,"name":"A","background":{"service_worker":"w.js","type":"module"},"action":{"default_popup":"p.html"}}"#); $0.add("w.js", "importScripts('b.js')") }
        #expect(try ExtensionManifest.prepare(folder).limits == ["Some of what it does in the background"])
        let m = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: folder.appending(path: "manifest.json"))) as? [String: Any]), b = try #require(m["background"] as? [String: Any])
        #expect(b["scripts"] as? [String] == ["w.js"] && b["type"] as? String == "module" && b["service_worker"] == nil && b["persistent"] as? Bool == false && m["action"] != nil)
        #expect(ExtensionManifest.withoutWorker(Data(#"{"background":{"scripts":["a.js"]}}"#.utf8)) == nil)
    }

    @Test func namesWhatDoesNotWorkHere() throws {
        let m = try ExtensionManifest(Data(#"{"manifest_version":3,"name":"A","permissions":["nativeMessaging","webRequestBlocking","offscreen","sidePanel","tabs"],"side_panel":{},"commands":{}}"#.utf8))
        #expect(m.limits.count == 5 && m.limits.last == "Features that only computer browsers have (offscreen)")
        #expect(InstalledExtension(m, place: "p").agreed == ["tabs"], "what WebKit doesn't know or can't do is never given")
    }

    @Test func offersOnlySoundEntries() throws {
        let sha = String(repeating: "ab", count: 32)
        func entry(_ name: String, path: String = "manifest.json", url: String = "https://x.org/a", sha: String = "\(String(repeating: "ab", count: 32))") -> String {
            #"{"name":"\#(name)","description":"d","files":[{"path":"\#(path)","url":"\#(url)","sha256":"\#(sha)"}]}"#
        }
        let list = [entry("dark-reader"), entry("../up"), entry("Big"), entry("no-manifest", path: "a.js"), entry("up", path: "../manifest.json"), entry("plain", url: "http://x.org/a"), entry("short", sha: "abc"), "7"]
        let offers = try ExtensionOffer.list(Data(#"{"plugins":[],"extensions":[\#(list.joined(separator: ","))]}"#.utf8))
        #expect(offers.map(\.name) == ["dark-reader"] && offers[0].title == "Dark Reader" && offers[0].stamp == String(sha.prefix(8)))
        #expect(try ExtensionOffer.list(Data(#"{"plugins":[]}"#.utf8)).isEmpty)
        #expect(throws: ExtensionProblem.noList) { try ExtensionOffer.list(Data("<html>".utf8)) }
    }

    @Test func takesOnlyTheFileThatWasChecked() throws {
        let data = Data("hello".utf8), sha = Crypt.hex(SHA256.hash(data: data))
        let f = ExtensionOffer.File(path: "a.js", url: "https://x.org/a.js", sha256: sha.uppercased())
        #expect(try f.checked(data) == data)
        #expect(throws: ExtensionProblem.changed("a.js")) { try f.checked(Data("hello!".utf8)) }
    }

    @Test func anUpdateKeepsYourChoicesAndOlderFilesStillOpen() throws {
        var e = InstalledExtension(try ExtensionManifest(Data(#"{"manifest_version":3,"name":"A","version":"1","permissions":["tabs"]}"#.utf8)), place: "one", market: "a", stamp: "s")
        (e.on, e.inPrivate, e.given) = (false, true, ["cookies"])
        let next = e.updated(try ExtensionManifest(Data(#"{"manifest_version":3,"name":"B","version":"2"}"#.utf8)), place: "two", stamp: "t")
        #expect(next.id == e.id && next.place == "two" && !next.on && next.inPrivate && next.given == ["cookies"] && next.agreed.isEmpty && next.market == "a")
        #expect(try JSONDecoder().decode(InstalledExtension.self, from: JSONEncoder().encode(e)) == e)
        let old = try JSONDecoder().decode([InstalledExtension].self, from: Data(#"[{"id":"x","place":"p"}]"#.utf8))
        #expect(old[0].on && !old[0].inPrivate && old[0].agreed.isEmpty)
    }
}
import CryptoKit
import Foundation
import Testing
@testable import ValerieCore

/// A .zip made by hand, so that it can lie about itself.
struct ZipMaker {
    struct Entry { var name: String, data: Data, packed: Data?, mode = 0, flags = 0, size: Int?, crc: UInt32? }
    var entries: [Entry] = []

    mutating func add(_ name: String, _ text: String, deflated: Bool = false, mode: Int = 0, flags: Int = 0, size: Int? = nil, crc: UInt32? = nil) {
        let data = Data(text.utf8)
        entries.append(Entry(name: name, data: data, packed: deflated ? try? (data as NSData).compressed(using: .zlib) as Data : nil, mode: mode, flags: flags, size: size, crc: crc))
    }

    var data: Data {
        func n(_ v: Int, _ bytes: Int) -> Data { Data((0..<bytes).map { UInt8(v >> ($0 * 8) & 0xFF) }) }
        var files = Data(), list = Data()
        for e in entries {
            let body = e.packed ?? e.data, name = Data(e.name.utf8), method = e.packed == nil ? 0 : 8
            let common = n(e.flags, 2) + n(method, 2) + n(0, 4) + n(Int(e.crc ?? ZipArchive.crc(e.data)), 4) + n(body.count, 4) + n(e.size ?? e.data.count, 4) + n(name.count, 2) + n(0, 2)
            list += n(0x0201_4B50, 4) + n(0x0314, 2) + n(20, 2) + common + n(0, 2) + n(0, 2) + n(0, 2) + n(e.mode << 16, 4) + n(files.count, 4) + name
            files += n(0x0403_4B50, 4) + n(20, 2) + common + name + body
        }
        return files + list + n(0x0605_4B50, 4) + n(0, 4) + n(entries.count, 2) + n(entries.count, 2) + n(list.count, 4) + n(files.count, 4) + n(0, 2)
    }
}

struct ExtensionTests {
    let folder = FileManager.default.temporaryDirectory.appending(path: "ext-\(UUID().uuidString)/inside")

    func names() -> [String] {
        ((try? FileManager.default.subpathsOfDirectory(atPath: folder.path)) ?? []).filter { !(folder.appending(path: $0).hasDirectoryPath) && $0.contains(".") }.sorted()
    }

    func unpack(_ change: (inout ZipMaker) -> Void, limits: ZipArchive.Limits = .init()) throws {
        var z = ZipMaker()
        change(&z)
        try ZipArchive(z.data, limits: limits).unpackExtension(to: folder)
    }

    @Test func unpacksWhatIsPackedEitherWay() throws {
        let long = String(repeating: "valerie ", count: 5000)
        try unpack { z in
            z.add("manifest.json", "{}")
            z.add("js/", "")
            z.add("js/content.js", long, deflated: true, mode: 0o100644)
            z.add("empty.css", "", deflated: true)
            z.add(".DS_Store", "x")
            z.add("__MACOSX/manifest.json", "x")
        }
        #expect(names() == ["empty.css", "js/content.js", "manifest.json"])
        #expect(try String(contentsOf: folder.appending(path: "js/content.js"), encoding: .utf8) == long)
    }

    @Test func findsTheExtensionOneFolderDown() throws {
        try unpack { $0.add("my-extension/manifest.json", "{}"); $0.add("my-extension/a/b.js", "1") }
        #expect(names() == ["a/b.js", "manifest.json"])
        #expect(throws: ExtensionProblem.noManifest) { try unpack { $0.add("one/manifest.json", "{}"); $0.add("two/b.js", "1") } }
        #expect(throws: ExtensionProblem.noManifest) { try unpack { $0.add("readme.txt", "hello") } }
    }

    /// One made by the system's own archiver, as Files makes them.
    @Test func readsAZipFromTheSystem() throws {
        let from = FileManager.default.temporaryDirectory.appending(path: "zip-\(UUID().uuidString)/tiny")
        try FileManager.default.createDirectory(at: from, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: from.appending(path: "manifest.json"))
        try Data(String(repeating: "a", count: 9000).utf8).write(to: from.appending(path: "long.js"))
        var zip: Data?, trouble: NSError?
        NSFileCoordinator().coordinate(readingItemAt: from, options: .forUploading, error: &trouble) { zip = try? Data(contentsOf: $0) }
        try ZipArchive(#require(zip)).unpackExtension(to: folder)
        #expect(names() == ["long.js", "manifest.json"])
    }

    @Test(arguments: ["../out.js", "a/../../out.js", "/etc/out.js", "a//b.js", "a\\..\\b.js", "./b.js", "a/..", "", "a\u{0}b.js"])
    func neverWritesOutsideItsFolder(_ name: String) {
        #expect(throws: ExtensionProblem.unsafe) { try unpack { $0.add("manifest.json", "{}"); $0.add(name, "x") } }
        #expect(!FileManager.default.fileExists(atPath: folder.path), "nothing is written before all of it is looked at")
        #expect(throws: ExtensionProblem.unsafe) { try ExtensionFiles.write(Data(), name, in: folder) }
    }

    @Test func refusesLinksPasswordsAndDoubles() {
        #expect(throws: ExtensionProblem.unsafe) { try unpack { $0.add("manifest.json", "{}"); $0.add("link", "/etc/passwd", mode: 0o120777) } }
        #expect(throws: ExtensionProblem.cantRead) { try unpack { $0.add("manifest.json", "{}", flags: 1) } }
        #expect(throws: ExtensionProblem.unsafe) { try unpack { $0.add("manifest.json", "{}"); $0.add("Manifest.json", "[]") } }
    }

    @Test func refusesWhatIsTooBigOrDamaged() {
        var small = ZipArchive.Limits()
        (small.file, small.total, small.count) = (100, 150, 3)
        let hundred = String(repeating: "x", count: 100)
        #expect(throws: ExtensionProblem.tooBig) { try unpack({ $0.add("manifest.json", hundred + "x") }, limits: small) }
        #expect(throws: ExtensionProblem.tooBig) { try unpack({ $0.add("manifest.json", hundred); $0.add("b", hundred) }, limits: small) }
        #expect(throws: ExtensionProblem.tooBig) { try unpack({ z in for i in 0..<4 { z.add("\(i)", "") } }, limits: small) }
        #expect(throws: ExtensionProblem.damaged, "says it's small and isn't") { try unpack { $0.add("manifest.json", hundred, deflated: true, size: 50) } }
        #expect(throws: ExtensionProblem.damaged) { try unpack { $0.add("manifest.json", "{}", crc: 7) } }
        #expect(throws: ExtensionProblem.notAZip) { try ZipArchive(Data("<html>".utf8)) }
        var z = ZipMaker()
        z.add("manifest.json", hundred)
        for cut in 1..<z.data.count { #expect(throws: (any Error).self) { try ZipArchive(z.data.dropLast(cut)).unpackExtension(to: folder) } }
        for cut in 1..<z.data.count { _ = try? ZipArchive(z.data.dropFirst(cut)).unpackExtension(to: folder.appending(path: "\(cut)")) }
    }

    @Test func saysWhatAnExtensionCanDo() throws {
        func read(_ json: String) throws -> [String] {
            let m = try ExtensionManifest(Data(json.utf8))
            return ExtensionManifest.access(permissions: m.permissions, hosts: m.hosts)
        }
        #expect(try read(#"{"manifest_version":3,"name":"A","permissions":["storage","activeTab"]}"#) == ["Read and change the page you’re on when you tap its button"])
        #expect(try read(#"{"manifest_version":3,"name":"A","permissions":["storage"]}"#) == ["Nothing on your pages"])
        #expect(try read(#"{"manifest_version":3,"name":"A","content_scripts":[{"matches":["*://*.example.com/*","https://a.org/x*"],"js":["a.js"]}]}"#)
            == ["Read and change pages on example.com, a.org"])
        let all = try read(#"{"manifest_version":2,"name":"A","permissions":["tabs","cookies","<all_urls>","activeTab"]}"#)
        #expect(all.count == 3 && all[0].hasPrefix("Read and change every page") && all[2].contains("signed in"))
        #expect(try read(#"{"manifest_version":3,"name":"A","host_permissions":["https://*/*"]}"#)[0].contains("every page"))
    }

    @Test func readsTheManifest() throws {
        let words = Data(#"{"appName":{"message":"Tiny Tool"}}"#.utf8)
        let m = try ExtensionManifest(Data("\u{FEFF}{\"manifest_version\":3,\"name\":\"__MSG_appname__\",\"version\":\"1.2\",\"default_locale\":\"en\",\"options_ui\":{\"page\":\"o.html\"}}".utf8)) { $0 == "en" ? words : nil }
        #expect(m.name == "Tiny Tool" && m.version == "1.2" && m.hasOptions && m.limits.isEmpty)
        for bad in ["[]", "{", #"{"name":"A"}"#, #"{"manifest_version":3}"#, #"{"manifest_version":1,"name":"A"}"#] {
            #expect(throws: ExtensionProblem.badManifest) { try ExtensionManifest(Data(bad.utf8)) }
        }
    }

    @Test func namesWhatDoesNotWorkHere() throws {
        let m = try ExtensionManifest(Data(#"{"manifest_version":3,"name":"A","permissions":["nativeMessaging","webRequestBlocking","offscreen","sidePanel","tabs"],"side_panel":{},"commands":{}}"#.utf8))
        #expect(m.limits.count == 5 && m.limits.last == "Features that only computer browsers have (offscreen)")
        #expect(InstalledExtension(m, place: "p").agreed == ["tabs"], "what WebKit doesn't know or can't do is never given")
    }

    @Test func offersOnlySoundEntries() throws {
        let sha = String(repeating: "ab", count: 32)
        func entry(_ name: String, path: String = "manifest.json", url: String = "https://x.org/a", sha: String = "\(String(repeating: "ab", count: 32))") -> String {
            #"{"name":"\#(name)","description":"d","files":[{"path":"\#(path)","url":"\#(url)","sha256":"\#(sha)"}]}"#
        }
        let list = [entry("dark-reader"), entry("../up"), entry("Big"), entry("no-manifest", path: "a.js"), entry("up", path: "../manifest.json"), entry("plain", url: "http://x.org/a"), entry("short", sha: "abc"), "7"]
        let offers = try ExtensionOffer.list(Data(#"{"plugins":[],"extensions":[\#(list.joined(separator: ","))]}"#.utf8))
        #expect(offers.map(\.name) == ["dark-reader"] && offers[0].title == "Dark Reader" && offers[0].stamp == String(sha.prefix(8)))
        #expect(try ExtensionOffer.list(Data(#"{"plugins":[]}"#.utf8)).isEmpty)
        #expect(throws: ExtensionProblem.noList) { try ExtensionOffer.list(Data("<html>".utf8)) }
    }

    @Test func takesOnlyTheFileThatWasChecked() throws {
        let data = Data("hello".utf8), sha = Crypt.hex(SHA256.hash(data: data))
        let f = ExtensionOffer.File(path: "a.js", url: "https://x.org/a.js", sha256: sha.uppercased())
        #expect(try f.checked(data) == data)
        #expect(throws: ExtensionProblem.changed("a.js")) { try f.checked(Data("hello!".utf8)) }
    }

    @Test func anUpdateKeepsYourChoicesAndOlderFilesStillOpen() throws {
        var e = InstalledExtension(try ExtensionManifest(Data(#"{"manifest_version":3,"name":"A","version":"1","permissions":["tabs"]}"#.utf8)), place: "one", market: "a", stamp: "s")
        (e.on, e.inPrivate, e.given) = (false, true, ["cookies"])
        let next = e.updated(try ExtensionManifest(Data(#"{"manifest_version":3,"name":"B","version":"2"}"#.utf8)), place: "two", stamp: "t")
        #expect(next.id == e.id && next.place == "two" && !next.on && next.inPrivate && next.given == ["cookies"] && next.agreed.isEmpty && next.market == "a")
        #expect(try JSONDecoder().decode(InstalledExtension.self, from: JSONEncoder().encode(e)) == e)
        let old = try JSONDecoder().decode([InstalledExtension].self, from: Data(#"[{"id":"x","place":"p"}]"#.utf8))
        #expect(old[0].on && !old[0].inPrivate && old[0].agreed.isEmpty)
    }
}
