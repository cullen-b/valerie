import Foundation
import Testing
@testable import ValerieCore

/// Tabs sent from one device to another, as src/sent_tabs.rs has them.
struct SentTabTests {
    static let day = 24 * 3600

    final class Repo { var files: [DeviceTabs] = [] }

    /// A phone and the sync repo, as one sync after another leaves them.
    final class Phone {
        let id: String
        var name: String
        var state = BrowserState()
        /// How far its clock is off.
        var off = 0
        var config = mobileLast
        /// Whether the app is in front.
        var tells = true

        init(_ id: String, off: Int = 0, config: AppConfig = mobileLast) {
            (self.id, name, self.off, self.config) = (id, id.uppercased(), off, config)
            state.reconcile(with: config)
        }

        func send(_ page: String, to: String, at t: Int) {
            let tab = state.open("https://\(page).example.com/", title: page, in: 0)
            let ok = state.send(tab, to: to, now: t + off)
            #expect(ok == .goes)
            state.remove(tab)
        }

        /// What `SyncController.once` does. `answered`: it hears that its file went up.
        func sync(_ repo: Repo, at t: Int, answered: Bool = true) throws -> [String] {
            state.receive(repo.files.filter { $0.id != id }, me: id, config: config)
            let came = tells ? state.tellArrived(now: t + off) : []
            var file = state.deviceTabs(name: name, id: id, now: t + off)
            let sent = state.mail.outgoing(now: t + off)
            if !sent.isEmpty { file.sent = sent }
            file.takes_tabs = true
            // Through the words of the file, as it travels.
            file = try JSONDecoder().decode(DeviceTabs.self, from: JSONEncoder().encode(file))
            repo.files.removeAll { $0.id == id }
            repo.files.append(file)
            if answered { state.uploaded(file, now: t + off) }
            return came.map { state.tabs[$0.id]!.title }
        }

        /// The app stops and starts again with what was on disk.
        func restart() throws { state = try JSONDecoder().decode(BrowserState.self, from: JSONEncoder().encode(state)) }

        var pages: [String] { state.spaces[0].today.map { state.tabs[$0]!.title }.sorted() }
    }

    @Test func eachTabComesOnceAndOnlyWhereItWasSent() throws {
        let a = Phone("a"), b = Phone("b"), c = Phone("c"), repo = Repo()
        // b is off for days; a sends, gets another name, and sends again.
        a.send("one", to: "b", at: 100)
        a.send("one", to: "b", at: 103)
        _ = try a.sync(repo, at: 110)
        a.name = "Desk"
        a.send("two", to: "b", at: 3 * Self.day)
        _ = try a.sync(repo, at: 3 * Self.day)
        #expect(try c.sync(repo, at: 4 * Self.day) == [])
        #expect(try b.sync(repo, at: 5 * Self.day) == ["one", "two"], "a second tap is no second tab")
        for t in 0..<3 {
            try b.restart()
            #expect(try b.sync(repo, at: 5 * Self.day + t) == [], "it came before")
        }
        #expect(b.pages == ["one", "two"] && b.state.spaces[0].active == nil, "behind what you look at")
        // The same page again later is meant.
        a.send("one", to: "b", at: 6 * Self.day)
        _ = try a.sync(repo, at: 6 * Self.day)
        #expect(try b.sync(repo, at: 6 * Self.day + 1) == ["one"])
        #expect(a.pages.isEmpty && c.pages.isEmpty)
        // a's file is out of sight for a while, or a is removed: nothing comes twice. What was closed stays closed.
        for id in b.state.spaces[0].today { b.state.remove(id) }
        let all = repo.files
        repo.files.removeAll { $0.id == "a" }
        #expect(try b.sync(repo, at: 7 * Self.day) == [])
        repo.files = all
        #expect(try b.sync(repo, at: 7 * Self.day) == [])
        #expect(b.pages.isEmpty)
    }

    @Test func aRestartBetweenOpeningAndSavingCostsNothing() throws {
        let a = Phone("a"), b = Phone("b"), repo = Repo()
        a.send("one", to: "b", at: 100)
        _ = try a.sync(repo, at: 100)
        let disk = b.state
        #expect(try b.sync(repo, at: 101) == ["one"])
        // The app stopped before anything was written: tab and note are both gone, so it comes again, once.
        b.state = disk
        #expect(try b.sync(repo, at: 102) == ["one"])
        try b.restart()
        #expect(try b.sync(repo, at: 103) == [] && b.pages == ["one"])
    }

    @Test func clocksDontMatterAndTheWeekStartsWhenItWentUp() throws {
        for (x, y) in [(0, 0), (400, 0), (0, 400), (-400, 1)] {
            let a = Phone("a", off: x * Self.day), b = Phone("b", off: y * Self.day), repo = Repo()
            let t = 500 * Self.day
            a.send("one", to: "b", at: t)
            // Offline for ten days, and then it doesn't hear that it went up.
            try a.restart()
            #expect(a.state.mail.waits)
            _ = try a.sync(repo, at: t + 10 * Self.day, answered: false)
            _ = try a.sync(repo, at: t + 10 * Self.day + 60)
            #expect(!a.state.mail.waits)
            #expect(try b.sync(repo, at: t + 16 * Self.day) == ["one"], "\(x) \(y)")
            _ = try a.sync(repo, at: t + 18 * Self.day)
            #expect(repo.files.allSatisfy { $0.sent == nil } && a.state.mail == Mail(), "a week in the repo is enough")
        }
    }

    @Test func keepsToItsLimits() {
        var m = Mail()
        let went = (0...Mail.most).map { m.send("https://p\($0).example.com/", title: "p\($0)", to: "b", now: $0) }
        // Full: it says so, and nothing that may not have come yet makes room.
        #expect(went == Array(repeating: .goes, count: Mail.most) + [.full])
        #expect(m.outgoing(now: 400).map(\.title) == (0..<Mail.most).map { "p\($0)" })
        m.uploaded(m.outgoing(now: 1000), now: 1000)
        let later = [1000 + Mail.week - 1, 1000 + Mail.week].map { m.send("https://more.example.com/", title: "", to: "b", now: $0) }
        #expect(later == [.full, .goes], "a week in the repo makes room")
        // Ids that are still in a file are never forgotten, whatever else came since.
        func from(_ id: String, _ ids: Range<Int>) -> DeviceTabs {
            var d = DeviceTabs(device: id, id: id, updated: 0, spaces: [])
            d.sent = ids.map { SentTab(id: String($0), to: "b", url: "https://x.example", title: "", at: 0) }
            return d
        }
        var got = Mail()
        let most = Mail.most
        var came = [got.take([from("a", 0..<most)], me: "b").count]
        for n in 1..<40 { came.append(got.take([from("a", 0..<most), from("c", n * most..<(n + 1) * most)], me: "b").count) }
        came.append(got.take([from("a", 0..<most)], me: "b").count)
        #expect(came == Array(repeating: most, count: 40) + [0] && got.got.count <= Mail.remembered)
    }

    @Test func privateTabsNeverTravel() {
        var s = Phone("a").state
        s.spaces.append(Space(name: "Private", kind: .private))
        let i = s.spaces.count - 1, hidden = s.open("https://secret.example.com/", in: i), open = s.open("about:blank", in: 0)
        let went = [hidden, open, 999].map { s.send($0, to: "b") }
        #expect(went == [.never, .never, .never] && !s.mail.waits)
        // And what comes doesn't open among them, also while you're there.
        s.activeSpace = i
        var d = DeviceTabs(device: "Mac", id: "b", updated: 0, spaces: [])
        d.sent = [SentTab(id: "x", to: "a", url: "https://example.com/", title: "One", at: 0)]
        s.receive([d], me: "a", config: mobileLast)
        let came = s.tellArrived()
        #expect(came.count == 1 && s.place(of: came[0].id)?.space == 0 && s.activeSpace == i && s.spaces[i].active == hidden)
        #expect(s.news(came) == "From Mac: One")
    }

    @Test func opensWhereTheRoutesSay() {
        let config = AppConfig(yaml: "spaces: [{name: Personal}, {name: Work}]\nroutes: [{match: work.example.com, space: Work}, {match: gone.example.com, space: Nowhere}]\nmobile: {space: {position: last}}")
        let p = Phone("a", config: config)
        var d = DeviceTabs(device: "Mac", id: "b", updated: 0, spaces: [])
        d.sent = ["work", "gone"].map { SentTab(id: $0, to: "a", url: "https://\($0).example.com/", title: $0, at: 0) }
        p.state.receive([d], me: "a", config: config)
        let came = p.state.tellArrived()
        #expect(came.map { p.state.place(of: $0.id)?.space } == [1, 0] && p.state.activeSpace == 0)
        #expect(p.state.news(came) == "2 tabs from Mac")
        // Before there are spaces, nothing is taken, and so nothing is lost.
        var none = BrowserState()
        none.receive([d], me: "a", config: config)
        #expect(none.mail == Mail())
    }

    @Test func oldAndBrokenFilesCostNothing() throws {
        // A state from before this, one with something unreadable in the new field, and a device file like it.
        for mail in ["", ", \"mail\": 7", ", \"mail\": {\"out\": [1]}"] {
            let s = try JSONDecoder().decode(BrowserState.self, from: Data(#"{"spaces": [{"name": "Personal", "today": [1]}], "tabs": {"1": {"id": 1, "url": "https://example.com/"}}\#(mail)}"#.utf8))
            #expect(s.tabs.count == 1 && s.spaces[0].today == [1] && s.mail == Mail())
        }
        let d = try JSONDecoder().decode(DeviceTabs.self, from: Data(#"{"device": "Mac", "spaces": [], "sent": "later", "takes_tabs": []}"#.utf8))
        #expect(d.sent == nil && d.takes_tabs == nil)
        // Each part and each entry by itself.
        func mail(_ words: String) throws -> Mail { try JSONDecoder().decode(Mail.self, from: Data(words.utf8)) }
        #expect(try mail(#"{"out": 7, "got": ["a", 1, null, "b"], "unseen": {}}"#).got == ["a", "b"])
        let m = try mail(#"{"out": [1, {}, {"tab": {"id": "x", "to": "b", "url": "https://x.example/"}, "up": 5}], "got": "all", "unseen": [{"tab": 4, "from": "Mac"}, "five"]}"#)
        #expect(m.out.map(\.tab.id) == ["x"] && m.out[0].up == 5 && m.got.isEmpty && m.unseen == [Mail.Arrived(tab: 4, from: "Mac")])
    }

    /// As `Browser` saves and reads: the state, then the copy.
    @Test func anOlderVersionInBetweenOpensNothingAgain() throws {
        let a = Phone("a"), b = Phone("b"), repo = Repo(), store = Store(folder: try temporaryFolder())
        defer { try? FileManager.default.removeItem(at: store.folder) }
        a.send("one", to: "b", at: 100)
        _ = try a.sync(repo, at: 100)
        #expect(try b.sync(repo, at: 101) == ["one"])
        b.send("back", to: "a", at: 102)
        let known = b.state.mail
        store.save(known, "sent-tabs.json")
        func read(_ change: (inout [String: Any]) -> Void) throws {
            var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(b.state)) as! [String: Any]
            change(&json)
            store.write(try JSONSerialization.data(withJSONObject: json), "state.json")
            store.flush()
            b.state = try #require(store.load(BrowserState.self, "state.json"))
            b.state.recoverMail(from: store.load(Mail.self, "sent-tabs.json"))
        }
        // The older version saves what it knows.
        try read { $0["mail"] = nil }
        #expect(b.state.mail == known)
        #expect(try b.sync(repo, at: 103) == [] && b.pages == ["one"])
        // A state that has the field wins, whatever the copy says.
        try read { $0["mail"] = ["got": ["z"]] }
        #expect(b.state.mail.got == ["z"])
        // No copy: as if nothing had come.
        store.write(nil, "sent-tabs.json")
        try read { $0["mail"] = nil }
        #expect(b.state.mail == Mail())
    }

    @Test func whatCameIsntArchivedBeforeYouWereTold() throws {
        // The Mobile space closes its tabs after 6 hours.
        let config = AppConfig(yaml: "spaces: [{name: Personal}]\nmobile: {space: {position: first, archive_after_hours: 6}}")
        let a = Phone("a"), b = Phone("b", config: config), repo = Repo()
        let i = try #require(b.state.spaces.firstIndex { $0.kind == .mobile })
        b.state.activeSpace = i
        a.send("one", to: "b", at: 100)
        _ = try a.sync(repo, at: 100)
        b.tells = false
        _ = try b.sync(repo, at: 101)
        let old = b.state.open("https://old.example.com/", in: i, activate: false), now = BrowserState.now(), hour = 3600
        // The app was stopped in the background, and starts days later.
        try b.restart()
        let gone = b.state.archiveOldTabs(config: config, now: now + 72 * hour)
        #expect(gone == [old] && b.state.spaces[i].today.count == 1)
        let came = b.state.tellArrived(now: now + 72 * hour)
        #expect(came.map(\.from) == ["A"] && came.map(\.id) == b.state.spaces[i].today)
        let then = [77, 79].map { b.state.archiveOldTabs(config: config, now: now + $0 * hour) }
        #expect(then == [[], came.map(\.id)], "its six hours start now")
        let again = b.state.tellArrived()
        #expect(again.isEmpty)
    }

    @Test func aPageWithoutATitleGoesWithoutOne() {
        var s = Phone("a").state
        let url = "https://secret.example.com/token"
        for title in ["", url] {
            let ok = s.send(s.open(url, title: title, in: 0), to: title.isEmpty ? "b" : "c")
            #expect(ok == .goes)
        }
        let named = s.open(url, title: url, in: 0)
        s.tabs[named]?.customTitle = "Mine"
        _ = s.send(named, to: "d")
        #expect(s.mail.outgoing().map(\.title) == ["", "", "Mine"])
        #expect(s.news([(from: "Mac", id: s.spaces[0].today.last!)]) == "Tab from Mac")
    }

    @Test func turningSyncOffForgetsWhatHadntGone() throws {
        let a = Phone("a"), b = Phone("b"), repo = Repo()
        b.send("one", to: "a", at: 1)
        _ = try b.sync(repo, at: 1)
        #expect(try a.sync(repo, at: 2) == ["one"])
        a.send("two", to: "b", at: 3)
        a.state.forgetSync()
        #expect(!a.state.mail.waits && a.state.mail.outgoing(now: 4).isEmpty)
        #expect(try a.sync(repo, at: 5) == [], "what came stays known")
    }

    /// Where files are encrypted, a readable one could be from anybody who can write to the repo.
    @Test func onlySealedFilesCount() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.copyItem(at: fixture("rust-key.json"), to: folder.appending(path: "sync-key.json"))
        let secrets = MemorySecrets(), engine = SyncEngine(backend: FolderSyncBackend(folder: folder), secrets: secrets, deviceID: "ba9876543210")
        let kf = try json(Crypt.KeyFile.self, "rust-key.json")
        try await engine.unlock(kf, passphrase: passphrase, iCloud: false)
        let mac = try json(Files.self, "sent-tabs.json").mac, plain = try JSONEncoder().encode(mac)
        try plain.write(to: folder.appending(path: "devices/0123456789ab.json"))
        var found = try await engine.read()
        #expect(found.devices.count == 1 && found.devices[0].sent == nil && found.devices[0].takes_tabs == nil)
        try Data(Crypt.seal(Crypt.unlock(kf, passphrase: passphrase), plain)).write(to: folder.appending(path: "devices/0123456789ab.json.enc"))
        found = try await engine.read()
        #expect(found.devices.contains { $0.sent?.count == 1 && $0.takes_tabs == true })
    }

    struct Files: Decodable {
        var phone, mac, later: DeviceTabs
        var came: [String: [[String]]]
        var opens, refused: [String]
    }

    /// The phone writes such a file letter for letter, and opens the same tabs as a computer (`cargo test ios_compat`).
    @Test func sendsTabsLikeTheMac() throws {
        let f = try json(Files.self, "sent-tabs.json")
        var made = DeviceTabs(device: "Test iPhone", id: "ba9876543210", updated: 1_766_300_000,
                              spaces: [SyncedSpace(name: "Personal", tabs: [SyncedTab(title: "The Mill", url: "https://mill.example.com/a?q=a+b#c")])])
        made.sent = [SentTab(id: "a1a1a1a1a1a1a1a1", to: "0123456789ab", url: "https://mill.example.com/a?q=a+b#c", title: "Ünïcode — ☕", at: 1_766_299_990),
                     SentTab(id: "a2a2a2a2a2a2a2a2", to: "ffffffffffff", url: "https://other.example.com/", title: "Not for the Mac", at: 1_766_299_991)]
        made.takes_tabs = true
        let raw = try JSONSerialization.jsonObject(with: Data(contentsOf: fixture("sent-tabs.json"))) as! NSDictionary
        #expect(try JSONSerialization.jsonObject(with: JSONEncoder().encode(made)) as? NSDictionary == raw["phone"] as? NSDictionary)
        for (me, want) in f.came {
            var s = Phone(me).state
            s.receive([f.phone, f.mac, f.later], me: me, config: mobileLast)
            let came = s.tellArrived()
            #expect(came.map { [$0.from, s.tabs[$0.id]!.title, s.tabs[$0.id]!.url] } == want)
            s.receive([f.phone, f.mac, f.later], me: me, config: mobileLast)
            let again = s.tellArrived()
            #expect(again.isEmpty)
        }
        for u in f.opens { #expect(SentTab.opens(u), "\(u)") }
        for u in f.refused { #expect(!SentTab.opens(u), "\(u)") }
    }

    @Test func listsOnlyOtherDevicesOnce() {
        let d = [("Old Mac", "m", 1), ("Mac", "m", 5), ("Me", "a", 9), ("iPad", "p", 7), ("iPad", "q", 3), ("Nameless", "", 8)].map { DeviceTabs(device: $0.0, id: $0.1, updated: $0.2, spaces: []) }
        #expect(Mail.places(d, me: "a").map(\.id) == ["p", "m", "q"], "two iPads may well be two, so the list says when each was heard from")
        #expect(!AppConfig(yaml: "sync: {send_tabs: false}\nmobile: {handoff: false}").sendTabs && AppConfig.standard.sendTabs && AppConfig.standard.mobile.handsOff)
        #expect(!AppConfig(yaml: "mobile: {handoff: false}").mobile.handsOff)
    }
}
import Foundation
import Testing
@testable import ValerieCore

/// Tabs sent from one device to another, as src/sent_tabs.rs has them.
struct SentTabTests {
    static let day = 24 * 3600

    final class Repo { var files: [DeviceTabs] = [] }

    /// A phone and the sync repo, as one sync after another leaves them.
    final class Phone {
        let id: String
        var name: String
        var state = BrowserState()
        /// How far its clock is off.
        var off = 0
        var config = mobileLast

        init(_ id: String, off: Int = 0, config: AppConfig = mobileLast) {
            (self.id, name, self.off, self.config) = (id, id.uppercased(), off, config)
            state.reconcile(with: config)
        }

        func send(_ page: String, to: String, at t: Int) {
            let tab = state.open("https://\(page).example.com/", title: page, in: 0)
            let ok = state.send(tab, to: to, now: t + off)
            #expect(ok == .goes)
            state.remove(tab)
        }

        /// What `SyncController.once` does. `answered`: it hears that its file went up.
        func sync(_ repo: Repo, at t: Int, answered: Bool = true) throws -> [String] {
            state.receive(repo.files.filter { $0.id != id }, me: id, config: config)
            let came = tells ? state.tellArrived(now: t + off) : []
            var file = state.deviceTabs(name: name, id: id, now: t + off)
            let sent = state.mail.outgoing(now: t + off)
            if !sent.isEmpty { file.sent = sent }
            file.takes_tabs = true
            // Through the words of the file, as it travels.
            file = try JSONDecoder().decode(DeviceTabs.self, from: JSONEncoder().encode(file))
            repo.files.removeAll { $0.id == id }
            repo.files.append(file)
            if answered { state.uploaded(file, now: t + off) }
            return came.map { state.tabs[$0.id]!.title }
        }

        /// The app stops and starts again with what was on disk.
        func restart() throws { state = try JSONDecoder().decode(BrowserState.self, from: JSONEncoder().encode(state)) }

        var pages: [String] { state.spaces[0].today.map { state.tabs[$0]!.title }.sorted() }
    }

    @Test func eachTabComesOnceAndOnlyWhereItWasSent() throws {
        let a = Phone("a"), b = Phone("b"), c = Phone("c"), repo = Repo()
        // b is off for days; a sends, gets another name, and sends again.
        a.send("one", to: "b", at: 100)
        a.send("one", to: "b", at: 103)
        _ = try a.sync(repo, at: 110)
        a.name = "Desk"
        a.send("two", to: "b", at: 3 * Self.day)
        _ = try a.sync(repo, at: 3 * Self.day)
        #expect(try c.sync(repo, at: 4 * Self.day) == [])
        #expect(try b.sync(repo, at: 5 * Self.day) == ["one", "two"], "a second tap is no second tab")
        for t in 0..<3 {
            try b.restart()
            #expect(try b.sync(repo, at: 5 * Self.day + t) == [], "it came before")
        }
        #expect(b.pages == ["one", "two"] && b.state.spaces[0].active == nil, "behind what you look at")
        // The same page again later is meant.
        a.send("one", to: "b", at: 6 * Self.day)
        _ = try a.sync(repo, at: 6 * Self.day)
        #expect(try b.sync(repo, at: 6 * Self.day + 1) == ["one"])
        #expect(a.pages.isEmpty && c.pages.isEmpty)
        // a's file is out of sight for a while, or a is removed: nothing comes twice. What was closed stays closed.
        for id in b.state.spaces[0].today { b.state.remove(id) }
        let all = repo.files
        repo.files.removeAll { $0.id == "a" }
        #expect(try b.sync(repo, at: 7 * Self.day) == [])
        repo.files = all
        #expect(try b.sync(repo, at: 7 * Self.day) == [])
        #expect(b.pages.isEmpty)
    }

    @Test func aRestartBetweenOpeningAndSavingCostsNothing() throws {
        let a = Phone("a"), b = Phone("b"), repo = Repo()
        a.send("one", to: "b", at: 100)
        _ = try a.sync(repo, at: 100)
        let disk = b.state
        #expect(try b.sync(repo, at: 101) == ["one"])
        // The app stopped before anything was written: tab and note are both gone, so it comes again, once.
        b.state = disk
        #expect(try b.sync(repo, at: 102) == ["one"])
        try b.restart()
        #expect(try b.sync(repo, at: 103) == [] && b.pages == ["one"])
    }

    @Test func clocksDontMatterAndTheWeekStartsWhenItWentUp() throws {
        for (x, y) in [(0, 0), (400, 0), (0, 400), (-400, 1)] {
            let a = Phone("a", off: x * Self.day), b = Phone("b", off: y * Self.day), repo = Repo()
            let t = 500 * Self.day
            a.send("one", to: "b", at: t)
            // Offline for ten days, and then it doesn't hear that it went up.
            try a.restart()
            #expect(a.state.mail.waits)
            _ = try a.sync(repo, at: t + 10 * Self.day, answered: false)
            _ = try a.sync(repo, at: t + 10 * Self.day + 60)
            #expect(!a.state.mail.waits)
            #expect(try b.sync(repo, at: t + 16 * Self.day) == ["one"], "\(x) \(y)")
            _ = try a.sync(repo, at: t + 18 * Self.day)
            #expect(repo.files.allSatisfy { $0.sent == nil } && a.state.mail == Mail(), "a week in the repo is enough")
        }
    }

    @Test func keepsToItsLimits() {
        var m = Mail()
        let went = (0...Mail.most).map { m.send("https://p\($0).example.com/", title: "p\($0)", to: "b", now: $0) }
        // Full: it says so, and nothing that may not have come yet makes room.
        #expect(went == Array(repeating: .goes, count: Mail.most) + [.full])
        #expect(m.outgoing(now: 400).map(\.title) == (0..<Mail.most).map { "p\($0)" })
        m.uploaded(m.outgoing(now: 1000), now: 1000)
        let later = [1000 + Mail.week - 1, 1000 + Mail.week].map { m.send("https://more.example.com/", title: "", to: "b", now: $0) }
        #expect(later == [.full, .goes], "a week in the repo makes room")
        // Ids that are still in a file are never forgotten, whatever else came since.
        func from(_ id: String, _ ids: Range<Int>) -> DeviceTabs {
            var d = DeviceTabs(device: id, id: id, updated: 0, spaces: [])
            d.sent = ids.map { SentTab(id: String($0), to: "b", url: "https://x.example", title: "", at: 0) }
            return d
        }
        var got = Mail()
        let most = Mail.most
        var came = [got.take([from("a", 0..<most)], me: "b").count]
        for n in 1..<40 { came.append(got.take([from("a", 0..<most), from("c", n * most..<(n + 1) * most)], me: "b").count) }
        came.append(got.take([from("a", 0..<most)], me: "b").count)
        #expect(came == Array(repeating: most, count: 40) + [0] && got.got.count <= Mail.remembered)
    }

    @Test func privateTabsNeverTravel() {
        var s = Phone("a").state
        s.spaces.append(Space(name: "Private", kind: .private))
        let i = s.spaces.count - 1, hidden = s.open("https://secret.example.com/", in: i), open = s.open("about:blank", in: 0)
        let went = [hidden, open, 999].map { s.send($0, to: "b") }
        #expect(went == [.never, .never, .never] && !s.mail.waits)
        // And what comes doesn't open among them, also while you're there.
        s.activeSpace = i
        var d = DeviceTabs(device: "Mac", id: "b", updated: 0, spaces: [])
        d.sent = [SentTab(id: "x", to: "a", url: "https://example.com/", title: "One", at: 0)]
        s.receive([d], me: "a", config: mobileLast)
        let came = s.tellArrived()
        #expect(came.count == 1 && s.place(of: came[0].id)?.space == 0 && s.activeSpace == i && s.spaces[i].active == hidden)
        #expect(s.news(came) == "From Mac: One")
    }

    @Test func opensWhereTheRoutesSay() {
        let config = AppConfig(yaml: "spaces: [{name: Personal}, {name: Work}]\nroutes: [{match: work.example.com, space: Work}, {match: gone.example.com, space: Nowhere}]\nmobile: {space: {position: last}}")
        let p = Phone("a", config: config)
        var d = DeviceTabs(device: "Mac", id: "b", updated: 0, spaces: [])
        d.sent = ["work", "gone"].map { SentTab(id: $0, to: "a", url: "https://\($0).example.com/", title: $0, at: 0) }
        p.state.receive([d], me: "a", config: config)
        let came = p.state.tellArrived()
        #expect(came.map { p.state.place(of: $0.id)?.space } == [1, 0] && p.state.activeSpace == 0)
        #expect(p.state.news(came) == "2 tabs from Mac")
        // Before there are spaces, nothing is taken, and so nothing is lost.
        var none = BrowserState()
        none.receive([d], me: "a", config: config)
        #expect(none.mail == Mail())
    }

    @Test func oldAndBrokenFilesCostNothing() throws {
        // A state from before this, one with something unreadable in the new field, and a device file like it.
        for mail in ["", ", \"mail\": 7", ", \"mail\": {\"out\": [1]}"] {
            let s = try JSONDecoder().decode(BrowserState.self, from: Data(#"{"spaces": [{"name": "Personal", "today": [1]}], "tabs": {"1": {"id": 1, "url": "https://example.com/"}}\#(mail)}"#.utf8))
            #expect(s.tabs.count == 1 && s.spaces[0].today == [1] && s.mail == Mail())
        }
        let d = try JSONDecoder().decode(DeviceTabs.self, from: Data(#"{"device": "Mac", "spaces": [], "sent": "later", "takes_tabs": []}"#.utf8))
        #expect(d.sent == nil && d.takes_tabs == nil)
        // Each part and each entry by itself.
        func mail(_ words: String) throws -> Mail { try JSONDecoder().decode(Mail.self, from: Data(words.utf8)) }
        #expect(try mail(#"{"out": 7, "got": ["a", 1, null, "b"], "unseen": {}}"#).got == ["a", "b"])
        let m = try mail(#"{"out": [1, {}, {"tab": {"id": "x", "to": "b", "url": "https://x.example/"}, "up": 5}], "got": "all", "unseen": [{"tab": 4, "from": "Mac"}, "five"]}"#)
        #expect(m.out.map(\.tab.id) == ["x"] && m.out[0].up == 5 && m.got.isEmpty && m.unseen == [Mail.Arrived(tab: 4, from: "Mac")])
    }

    /// As `Browser` saves and reads: the state, then the copy.
    @Test func anOlderVersionInBetweenOpensNothingAgain() throws {
        let a = Phone("a"), b = Phone("b"), repo = Repo(), store = Store(folder: try temporaryFolder())
        defer { try? FileManager.default.removeItem(at: store.folder) }
        a.send("one", to: "b", at: 100)
        _ = try a.sync(repo, at: 100)
        #expect(try b.sync(repo, at: 101) == ["one"])
        b.send("back", to: "a", at: 102)
        let known = b.state.mail
        store.save(known, "sent-tabs.json")
        func read(_ change: (inout [String: Any]) -> Void) throws {
            var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(b.state)) as! [String: Any]
            change(&json)
            store.write(try JSONSerialization.data(withJSONObject: json), "state.json")
            store.flush()
            b.state = try #require(store.load(BrowserState.self, "state.json"))
            b.state.recoverMail(from: store.load(Mail.self, "sent-tabs.json"))
        }
        // The older version saves what it knows.
        try read { $0["mail"] = nil }
        #expect(b.state.mail == known)
        #expect(try b.sync(repo, at: 103) == [] && b.pages == ["one"])
        // A state that has the field wins, whatever the copy says.
        try read { $0["mail"] = ["got": ["z"]] }
        #expect(b.state.mail.got == ["z"])
        // No copy: as if nothing had come.
        store.write(nil, "sent-tabs.json")
        try read { $0["mail"] = nil }
        #expect(b.state.mail == Mail())
    }

    @Test func whatCameIsntArchivedBeforeYouWereTold() throws {
        // The Mobile space closes its tabs after 6 hours.
        let config = AppConfig(yaml: "spaces: [{name: Personal}]\nmobile: {space: {position: first, archive_after_hours: 6}}")
        let a = Phone("a"), b = Phone("b", config: config), repo = Repo()
        let i = try #require(b.state.spaces.firstIndex { $0.kind == .mobile })
        b.state.activeSpace = i
        a.send("one", to: "b", at: 100)
        _ = try a.sync(repo, at: 100)
        b.tells = false
        _ = try b.sync(repo, at: 101)
        let old = b.state.open("https://old.example.com/", in: i, activate: false), now = BrowserState.now(), hour = 3600
        // The app was stopped in the background, and starts days later.
        try b.restart()
        let gone = b.state.archiveOldTabs(config: config, now: now + 72 * hour)
        #expect(gone == [old] && b.state.spaces[i].today.count == 1)
        let came = b.state.tellArrived(now: now + 72 * hour)
        #expect(came.map(\.from) == ["A"] && came.map(\.id) == b.state.spaces[i].today)
        let then = [77, 79].map { b.state.archiveOldTabs(config: config, now: now + $0 * hour) }
        #expect(then == [[], came.map(\.id)], "its six hours start now")
        let again = b.state.tellArrived()
        #expect(again.isEmpty)
    }

    @Test func aPageWithoutATitleGoesWithoutOne() {
        var s = Phone("a").state
        let url = "https://secret.example.com/token"
        for title in ["", url] {
            let ok = s.send(s.open(url, title: title, in: 0), to: title.isEmpty ? "b" : "c")
            #expect(ok == .goes)
        }
        let named = s.open(url, title: url, in: 0)
        s.tabs[named]?.customTitle = "Mine"
        _ = s.send(named, to: "d")
        #expect(s.mail.outgoing().map(\.title) == ["", "", "Mine"])
        #expect(s.news([(from: "Mac", id: s.spaces[0].today.last!)]) == "Tab from Mac")
    }

    @Test func turningSyncOffForgetsWhatHadntGone() throws {
        let a = Phone("a"), b = Phone("b"), repo = Repo()
        b.send("one", to: "a", at: 1)
        _ = try b.sync(repo, at: 1)
        #expect(try a.sync(repo, at: 2) == ["one"])
        a.send("two", to: "b", at: 3)
        a.state.forgetSync()
        #expect(!a.state.mail.waits && a.state.mail.outgoing(now: 4).isEmpty)
        #expect(try a.sync(repo, at: 5) == [], "what came stays known")
    }

    /// Where files are encrypted, a readable one could be from anybody who can write to the repo.
    @Test func onlySealedFilesCount() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.copyItem(at: fixture("rust-key.json"), to: folder.appending(path: "sync-key.json"))
        let secrets = MemorySecrets(), engine = SyncEngine(backend: FolderSyncBackend(folder: folder), secrets: secrets, deviceID: "ba9876543210")
        let kf = try json(Crypt.KeyFile.self, "rust-key.json")
        try await engine.unlock(kf, passphrase: passphrase, iCloud: false)
        let mac = try json(Files.self, "sent-tabs.json").mac, plain = try JSONEncoder().encode(mac)
        try plain.write(to: folder.appending(path: "devices/0123456789ab.json"))
        var found = try await engine.read()
        #expect(found.devices.count == 1 && found.devices[0].sent == nil && found.devices[0].takes_tabs == nil)
        try Data(Crypt.seal(Crypt.unlock(kf, passphrase: passphrase), plain)).write(to: folder.appending(path: "devices/0123456789ab.json.enc"))
        found = try await engine.read()
        #expect(found.devices.contains { $0.sent?.count == 1 && $0.takes_tabs == true })
    }

    struct Files: Decodable {
        var phone, mac, later: DeviceTabs
        var came: [String: [[String]]]
        var opens, refused: [String]
    }

    /// The phone writes such a file letter for letter, and opens the same tabs as a computer (`cargo test ios_compat`).
    @Test func sendsTabsLikeTheMac() throws {
        let f = try json(Files.self, "sent-tabs.json")
        var made = DeviceTabs(device: "Test iPhone", id: "ba9876543210", updated: 1_766_300_000,
                              spaces: [SyncedSpace(name: "Personal", tabs: [SyncedTab(title: "The Mill", url: "https://mill.example.com/a?q=a+b#c")])])
        made.sent = [SentTab(id: "a1a1a1a1a1a1a1a1", to: "0123456789ab", url: "https://mill.example.com/a?q=a+b#c", title: "Ünïcode — ☕", at: 1_766_299_990),
                     SentTab(id: "a2a2a2a2a2a2a2a2", to: "ffffffffffff", url: "https://other.example.com/", title: "Not for the Mac", at: 1_766_299_991)]
        made.takes_tabs = true
        let raw = try JSONSerialization.jsonObject(with: Data(contentsOf: fixture("sent-tabs.json"))) as! NSDictionary
        #expect(try JSONSerialization.jsonObject(with: JSONEncoder().encode(made)) as? NSDictionary == raw["phone"] as? NSDictionary)
        for (me, want) in f.came {
            var s = Phone(me).state
            s.receive([f.phone, f.mac, f.later], me: me, config: mobileLast)
            let came = s.tellArrived()
            #expect(came.map { [$0.from, s.tabs[$0.id]!.title, s.tabs[$0.id]!.url] } == want)
            s.receive([f.phone, f.mac, f.later], me: me, config: mobileLast)
            let again = s.tellArrived()
            #expect(again.isEmpty)
        }
        for u in f.opens { #expect(SentTab.opens(u), "\(u)") }
        for u in f.refused { #expect(!SentTab.opens(u), "\(u)") }
    }

    @Test func listsOnlyOtherDevicesOnce() {
        let d = [("Old Mac", "m", 1), ("Mac", "m", 5), ("Me", "a", 9), ("iPad", "p", 7), ("iPad", "q", 3), ("Nameless", "", 8)].map { DeviceTabs(device: $0.0, id: $0.1, updated: $0.2, spaces: []) }
        #expect(Mail.places(d, me: "a").map(\.id) == ["p", "m", "q"], "two iPads may well be two, so the list says when each was heard from")
        #expect(!AppConfig(yaml: "sync: {send_tabs: false}\nmobile: {handoff: false}").sendTabs && AppConfig.standard.sendTabs && AppConfig.standard.mobile.handsOff)
        #expect(!AppConfig(yaml: "mobile: {handoff: false}").mobile.handsOff)
    }
}
