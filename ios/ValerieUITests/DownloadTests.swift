import Network
import XCTest

/// Files from a small site inside the test, and where they end up. The folder picker is the system's own.
@MainActor final class DownloadTests: Walk {
    private var site: FileSite!
    private var folder: URL!

    private func begin(chosen: Bool = true, settings: String = "") async throws {
        site = try await FileSite()
        folder = FileManager.default.temporaryDirectory.appending(path: "downloads-" + UUID().uuidString).appending(path: "Downloads")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        app = XCUIApplication()
        app.terminate()
        // What a test before this one left in Valerie's own folder would move to the chosen one.
        for own in inside("Data/Application").map({ $0.appending(path: "Documents") }) {
            for f in (try? FileManager.default.contentsOfDirectory(at: own, includingPropertiesForKeys: nil)) ?? [] where f.lastPathComponent.hasPrefix("report") { try? FileManager.default.removeItem(at: f) }
        }
        app.launchEnvironment = ["VALERIE_PROFILE": "downloads", "VALERIE_FRESH": "1", "VALERIE_WELCOMED": "1", "VALERIE_SPACE": "Personal", "VALERIE_UNDO_STAYS": "20",
                                 "VALERIE_SETTINGS": "mobile: {tour: false\(settings)}", "VALERIE_OPEN": site.address + "/"]
        if chosen { app.launchEnvironment["VALERIE_DOWNLOADS"] = folder.path }
        app.launch()
        wait(app.webViews.links["Attachment"], 40)
        settle(2)
    }

    /// Every app's folders on this simulator are beside the test's own: `data/Containers/Data/Application/<this one>`.
    private var containers: URL { URL(filePath: NSHomeDirectory()).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent() }
    private func inside(_ folder: String) -> [URL] { (try? FileManager.default.contentsOfDirectory(at: containers.appending(path: folder), includingPropertiesForKeys: nil)) ?? [] }
    /// Where Files keeps "On My iPhone".
    private var onMyPhone: URL? {
        inside("Shared/AppGroup").first {
            let about = NSDictionary(contentsOf: $0.appending(path: ".com.apple.mobile_container_manager.metadata.plist"))
            return about?["MCMMetadataIdentifier"] as? String == "group.com.apple.FileProvider.LocalStorage"
        }?.appending(path: "File Provider Storage")
    }
    private var appLog: String {
        inside("Data/Application").flatMap { (try? FileManager.default.contentsOfDirectory(at: $0.appending(path: "Library/Application Support/logs"), includingPropertiesForKeys: nil)) ?? [] }
            .compactMap { try? String(contentsOf: $0, encoding: .utf8) }.joined().split(separator: "\n").filter { $0.contains("[download]") }.suffix(12).joined(separator: "\n")
    }

    private func there(_ name: String) -> Data? { try? Data(contentsOf: folder.appending(path: name)) }
    private func follow(_ link: String) { app.webViews.links[link].tap() }
    private func message(_ start: String) -> XCUIElement { app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", start)).firstMatch }
    private func listed(_ name: String) -> XCUIElement { app.buttons["download-" + name].firstMatch }

    func testTheyGoToTheChosenFolder() async throws {
        try await begin()
        follow("Attachment")
        until("the attachment isn't in the folder", 15) { self.there("report.csv") == FileSite.small }
        wait(message("Saved report.csv to Downloads"))
        settle()
        follow("Attachment")
        until("the second one isn't beside the first", 15) { self.there("report 2.csv") == FileSite.small }
        settle()
        follow("In a new tab")
        until("nothing came from the new tab", 15) { self.there("other.csv") == FileSite.small }
        settle()
        check(app.webViews.links["Attachment"].isHittable, "the empty tab stayed")
        follow("Made here")
        until("the page's own file isn't there", 15) { self.there("made.txt") == Data("made here".utf8) }
        settle()
        follow("Gone")
        wait(message("Couldn’t download"), 15)
        check(there("gone.csv") == nil, "the error page was saved")
        app.buttons["Show"].firstMatch.tap()
        wait(listed("made.txt"))
        settle()
        shot("downloads-list")
        check(message("The site doesn’t have it any more").exists, "the list doesn't say why")
        drag(app.navigationBars["Downloads"].at(0.4, 0.5), app.windows.firstMatch.at(0.4, 0.1), speed: 800, hold: 0.2)
        settle()
        for name in ["report.csv", "report 2.csv", "other.csv"] { wait(listed(name)) }
        shot("downloads-list-tall")
        listed("made.txt").tap()
        until("the file didn't open", 15) { self.message("made here").exists || self.app.textViews.firstMatch.exists || self.app.navigationBars["made.txt"].exists || self.app.navigationBars["made"].exists }
        shot("downloads-preview")
    }

    /// The app goes away, the connection ends in the middle, and it comes back.
    func testOneThatWasCutOffGoesOn() async throws {
        try await begin()
        follow("Big")
        until("it never began", 15) { self.site.asked.contains { $0.hasPrefix("GET /big") } }
        settle(2)
        XCUIDevice.shared.press(.home)
        settle(2)
        site.cut()
        settle(3)
        // Where the app still runs, it may have gone on already.
        check(there("big.bin").map { $0 == FileSite.big } ?? true, "half a file is in the folder")
        app.activate()
        let end = Date(timeIntervalSinceNow: 30)
        while there("big.bin") != FileSite.big, Date() < end { settle(0.3) }
        print("DOWNLOAD asked: \(site.asked.filter { $0.contains("/big") }), log: \(appLog)")
        until("it didn't go on: \(there("big.bin")?.count ?? -1) bytes", 1) { self.there("big.bin") == FileSite.big }
    }

    /// The question comes once, and what the picker gives is where files go.
    func testChoosingAFolder() async throws {
        try await begin(chosen: false)
        follow("Attachment")
        let choose = app.buttons["Choose Folder"].firstMatch
        wait(choose, 15)
        shot("downloads-question")
        choose.tap()
        // Browse is a tab, on a folded iPhone Duo a folder at the side, and an iPad lists the places instead.
        let browse = app.buttons["Browse"].firstMatch, phone = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'On My iP'")).firstMatch
        let shown = Date(timeIntervalSinceNow: 25)
        while !browse.exists, !phone.exists, Date() < shown { settle(0.5) }
        settle(2)
        shot("downloads-picker-first")
        if browse.exists { browse.tap(); settle(2) } else if !phone.exists { print("DOWNLOAD no Browse: \(app.debugDescription)") }
        if phone.exists { phone.tap(); settle(2) }
        shot("downloads-picker-phone")
        let place = try XCTUnwrap(onMyPhone, "no folder for On My iPhone")
        // A simulator starts without it. A phone gets it with the first thing that Safari saves there.
        try FileManager.default.createDirectory(at: place.appending(path: "Downloads"), withIntermediateDirectories: true)
        folder = place.appending(path: "Downloads")
        for f in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) where f.lastPathComponent.hasPrefix("report") { try FileManager.default.removeItem(at: f) }
        let downloads = app.cells.matching(NSPredicate(format: "label BEGINSWITH 'Downloads'")).firstMatch
        if !downloads.waitForExistence(timeout: 10) { print("DOWNLOAD picker: \(app.debugDescription)") }
        shot("downloads-picker")
        wait(downloads, 5)
        downloads.tap()
        settle(2)
        shot("downloads-picked")
        // The message about the first file has an Open too.
        until("the message stayed", 30) { !self.message("Saved report").exists }
        app.buttons["Open"].firstMatch.tap()
        // The message that says so is gone after two seconds, too soon for a busy simulator. The first file moves there too.
        until("the first file didn't move to the chosen folder", 15) { self.there("report.csv") == FileSite.small }
        settle()
        follow("Attachment")
        wait(message("Saved report"), 15)
        check(message("Saved report").label.hasSuffix("to Downloads"), message("Saved report").label)
        check(!choose.exists, "it asked again")
        check(there("report.csv") == FileSite.small && there("report 2.csv") == FileSite.small, "On My iPhone, Downloads has \((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])")
        // The permission lasts when the app starts again.
        app.launchEnvironment["VALERIE_FRESH"] = nil
        app.terminate()
        app.launch()
        wait(app.webViews.links["Attachment"], 40)
        settle(2)
        follow("Attachment")
        wait(message("Saved report"), 15)
        check(message("Saved report").label.hasSuffix("to Downloads"), "after a restart: " + message("Saved report").label)
    }

    func testSavingALink() async throws {
        try await begin()
        app.webViews.links["Attachment"].press(forDuration: 1.2)
        let save = app.buttons["Download Linked File"].firstMatch
        wait(save, 8)
        save.tap()
        until("the linked file isn't in the folder", 15) { self.there("report.csv") == FileSite.small }
    }

    func testNeverAsksWithItsOwnFolder() async throws {
        try await begin(chosen: false, settings: ", downloads: {folder: valerie}")
        follow("Attachment")
        wait(message("Saved report"), 15)
        settle(2)
        check(message("Saved report").label.hasSuffix("to Valerie’s folder"), message("Saved report").label)
        check(!app.buttons["Choose Folder"].exists, "it asked")
    }
}

nonisolated private final class FileSite: @unchecked Sendable {
    static let small = Data("a,b\n1,2\n".utf8), big = Data((0..<400_000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 8) })
    private let listener: NWListener, queue = DispatchQueue(label: "files"), lock = NSLock()
    private var log: [String] = [], held: NWConnection?
    /// The first line of each request, and which part of the file it wants.
    var asked: [String] { lock.withLock { log } }
    var address: String { "http://127.0.0.1:\(listener.port?.rawValue ?? 0)" }

    init() async throws {
        listener = try NWListener(using: .tcp, on: .any)
        listener.newConnectionHandler = { [weak self] c in
            guard let self else { return }
            c.start(queue: queue)
            answer(c)
        }
        listener.start(queue: queue)
        for _ in 0..<100 where (listener.port?.rawValue ?? 0) == 0 { try await Task.sleep(for: .milliseconds(20)) }
    }

    /// Ends the big file's connection halfway.
    func cut() { queue.sync { held?.forceCancel(); held = nil } }

    private func answer(_ c: NWConnection) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [self] data, _, _, _ in
            let lines = String(decoding: data ?? Data(), as: UTF8.self).components(separatedBy: "\r\n"), words = lines[0].split(separator: " ")
            guard words.count > 1 else { return c.cancel() }
            let range = lines.first { $0.lowercased().hasPrefix("range:") }
            lock.withLock { log.append(lines[0] + (range.map { " " + $0 } ?? "")) }
            func send(_ status: String, _ headers: [String], _ body: Data, length: Int? = nil, ends: Bool = true) {
                let head = (["HTTP/1.1 " + status, "Content-Length: \(length ?? body.count)", "Connection: close"] + headers).joined(separator: "\r\n") + "\r\n\r\n"
                c.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in if ends { c.cancel() } })
            }
            let file = "Content-Type: text/csv", bin = ["Content-Type: application/octet-stream", "Content-Disposition: attachment; filename=big.bin", "Accept-Ranges: bytes", "ETag: \"one\"", "Last-Modified: Mon, 01 Dec 2025 10:00:00 GMT"]
            switch words[1] {
            case "/":
                let page = """
                <!doctype html><meta charset=utf-8><meta name=viewport content='width=device-width'><body style='font:24px system-ui;padding:80px 24px'>
                <p><a href='/report'>Attachment</a></p><p><a href='/other' target=_blank>In a new tab</a></p><p><a id=made download='made.txt'>Made here</a></p>
                <p><a href='/gone' download='gone.csv'>Gone</a></p><p><a href='/big'>Big</a></p>
                <script>made.href = URL.createObjectURL(new Blob(['made here'], { type: 'text/plain' }))</script>
                """
                send("200 OK", ["Content-Type: text/html"], Data(page.utf8))
            case "/report": send("200 OK", [file, "Content-Disposition: attachment; filename=report.csv"], Self.small)
            case "/other": send("200 OK", [file, "Content-Disposition: attachment; filename=other.csv"], Self.small)
            case "/big":
                if let from = range?.split(separator: "=").last.flatMap({ Int($0.split(separator: "-")[0]) }) {
                    send("206 Partial Content", bin + ["Content-Range: bytes \(from)-\(Self.big.count - 1)/\(Self.big.count)"], Self.big.dropFirst(from))
                } else if held == nil, asked.count(where: { $0.hasPrefix("GET /big") }) == 1 {
                    held = c
                    send("200 OK", bin, Self.big.prefix(200_000), length: Self.big.count, ends: false)
                } else {
                    send("200 OK", bin, Self.big)
                }
            default: send("404 Not Found", ["Content-Type: text/html"], Data("Nothing here".utf8))
            }
        }
    }
}
