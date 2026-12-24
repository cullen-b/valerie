import Foundation
import Testing
@testable import ValerieCore

struct ImportTests {
    /// As Safari writes them, with the names it uses in German: only what’s in a file says what it is.
    static let bookmarks = """
    <!DOCTYPE NETSCAPE-Bookmark-file-1>
    <HTML><META HTTP-EQUIV="Content-Type" CONTENT="text/html; charset=UTF-8"><Title>Lesezeichen</Title><H1>Lesezeichen</H1>
    <DT><H3 FOLDED>Favoriten</H3>
    <DL><p>
        <DT><A HREF="https://example.com/?a=1&amp;b=2">Tom &amp; Jerry&#39;s  &lt;b&gt;</A>
        <DT><H3 FOLDED>Kochen</H3>
        <DL><p>
            <DT><A HREF="https://cook.example/" ICON="data:image/png;base64,AA>BB">Rezepte</A>
            <DT><A HREF="javascript:alert(1)">Knopf</A>
        </DL><p>
        <DT><H3 FOLDED>Leer</H3>
        <DL><p></DL><p>
    </DL><p>
    <DT><H3 FOLDED id="com.apple.ReadingList">Leseliste</H3>
    <DL><p><DT><A HREF="https://news.example/long" ADD_DATE="1700000000">Long read</A></DL><p>
    <DT><A HREF="https://last.example">Zuletzt</A>
    </HTML>
    """
    static let history = #"""
    {"metadata": {"browser_name": "Safari", "data_type": "history", "schema_version": 1},
     "history": [{"url": "https://old.example/", "title": "Old", "time_usec": 1700000000000000, "visits_count": 3},
                 {"url": "https://maps.example/", "time_usec": 1700000500000000, "destination_url": "https://maps.example/new", "visits_count": 1},
                 {"url": "https://down.example/", "time_usec": 1700000600000000, "latest_visit_was_load_failure": true, "visits_count": 1},
                 {"url": "https://maps.example/new", "title": "Maps", "time_usec": 1700000500000100, "source_url": "https://maps.example/", "visits_count": 1}]}
    """#
    static let passwords = "Title,URL,Username,Password,Notes,OTPAuth\r\nexample.com (me),https://example.com/login,me@example.com,\"a,\"\"b\"\"\r\nc\",,otpauth://totp?secret=AA\r\nApp,,me,secret,,\r\nNothing,https://empty.example,me,,,\r\n"

    func read(_ text: String) throws -> BrowserExport { try BrowserExport(Data(text.utf8), now: 1_800_000_000) }

    @Test func readsBookmarks() throws {
        let e = try read(Self.bookmarks)
        #expect(e.bookmarks == [
            .folder(name: "Favoriten", marks: [.page(url: "https://example.com/?a=1&b=2", title: "Tom & Jerry\u{27}s <b>"), .folder(name: "Kochen", marks: [.page(url: "https://cook.example/", title: "Rezepte")])]),
            .page(url: "https://last.example", title: "Zuletzt"),
        ])
        #expect(e.bookmarkCount == 3)
        #expect(e.readingList.map(\.url) == ["https://news.example/long"] && e.readingList[0].added == 1_700_000_000 && e.readingList[0].title == "Long read")
    }

    @Test func readsChromesBookmarks() throws {
        let e = try read("""
        <!DOCTYPE NETSCAPE-Bookmark-file-1>
        <!-- This is an automatically generated file. It will be read and overwritten. DO NOT EDIT! -->
        <META HTTP-EQUIV="Content-Type" CONTENT="text/html; charset=UTF-8">
        <TITLE>Bookmarks</TITLE>
        <H1>Bookmarks</H1>
        <DL><p>
            <DT><H3 ADD_DATE="1" LAST_MODIFIED="2" PERSONAL_TOOLBAR_FOLDER="true">Bookmarks bar</H3>
            <DL><p><DT><A HREF="https://a.example/" ADD_DATE="1">A</A></DL><p>
            <DT><A HREF="https://b.example/" ADD_DATE="1">B</A>
        </DL><p>
        """)
        #expect(e.bookmarks == [.folder(name: "Bookmarks bar", marks: [.page(url: "https://a.example/", title: "A")]), .page(url: "https://b.example/", title: "B")])
    }

    @Test func readsHistoryWithoutDetours() throws {
        let e = try read(Self.history)
        #expect(e.history == [HistoryEntry(url: "https://maps.example/new", title: "Maps", visits: 1, last: 1_700_000_500), HistoryEntry(url: "https://old.example/", title: "Old", visits: 3, last: 1_700_000_000)])
    }

    @Test func readsPasswords() throws {
        let e = try read(Self.passwords)
        #expect(e.passwords == [.init(origin: "https://example.com", username: "me@example.com", password: "a,\"b\"\r\nc")])
        #expect(e.withoutSite == 1 && e.codes == 1 && e.skipped == 0 && e.notes == 0)
        #expect(try read("\u{FEFF}\"url\",\"username\",\"password\",\"httpRealm\"\n\"https://f.example:8443\",\"\",\"pä\"\"ss\",\"\"").passwords == [.init(origin: "https://f.example:8443", username: "", password: "pä\"ss")])
        #expect(try read("folder,name,login_uri,login_username,login_password,login_totp\n,B,\"b.example,https://two.example\",u,p\"q,").passwords == [.init(origin: "https://b.example", username: "u", password: "p\"q")])
        // Letters in some old encoding: no password at all is better than a wrong one.
        #expect(throws: ImportProblem.damaged) { try BrowserExport(Data("url,username,password\nhttps://a.example,u,p".utf8) + [0xE4]) }
    }

    @Test func leavesOutWhatMightBeWrong() throws {
        // A quote that never ends would take the rows after it along, other passwords included.
        #expect(throws: ImportProblem.damaged) { try read("url,username,password\nhttps://a.example,u,\"hunter2\nhttps://b.example,u,two") }
        let e = try read("url,username,password,note\nhttps://a.example,u,pa,ss,\nhttps://b.example,u\nhttps://c.example,u,good,remember\nhttps://d.example,u,\(String(repeating: "x", count: 1025)),\n")
        #expect(e.passwords == [.init(origin: "https://c.example", username: "u", password: "good")] && e.skipped == 3 && e.notes == 1)
        #expect(try read("url,username,password,extra,name,totp\nhttps://a.example,u,p,,A,JBSW").codes == 1)
        #expect(try read(#"{"history": [{"url": "https://a.example/", "time_usec": 1, "visits_count": 9223372036854775807}]}"#).history[0].visits == 1_000_000)
    }

    /// Computers and phones take the newest, and nobody knows how old one from a file is.
    @Test func anImportedPasswordNeverBeatsOneFromAnotherDevice() throws {
        let logins = Logins(box: MemoryBox()), a = Login(vault: "Personal", origin: "https://a.example", username: "me"), b = Login(vault: "Personal", origin: "https://b.example", username: "me")
        _ = try logins.add([.init(origin: a.origin, username: "me", password: "old"), .init(origin: b.origin, username: "me", password: "mine")], vault: "Personal")
        _ = try logins.merge(own: [], others: [[SyncedLogin(a, password: "current", modified: 5)]], vaults: ["Personal"])
        #expect(try logins.password(of: a) == "current" && logins.password(of: b) == "mine")
    }

    /// The first sync after a big import does it again on the other devices' list, item by item.
    @Test func aBigImportSyncsQuickly() {
        let many = SyncNode.folder(name: "Imported Bookmarks", children: (0..<5000).map { .tab(title: "", url: "https://example.com/\($0)", customTitle: nil) })
        let theirs = SyncNode.tab(title: "Theirs", url: "https://theirs.example/", customTitle: nil), began = ContinuousClock.now
        let out = Outline.replay(SavedCopy(pinned: [], kept: [many]), since: SavedCopy(pinned: [], kept: []), onto: SavedCopy(pinned: [], kept: [theirs]))
        #expect(out.kept.count == 2 && ContinuousClock.now - began < .seconds(20))
    }

    @Test func readsSafarisZip() throws {
        var z = ZipMaker()
        z.add("Lesezeichen.html", Self.bookmarks, deflated: true)
        z.add("Verlauf – Arbeit.json", Self.history, deflated: true)
        z.add("Verlauf.json", #"{"metadata": {"data_type": "history"}, "history": [{"url": "https://newest.example/", "time_usec": 1750000000000000}]}"#)
        z.add("Passwörter.csv", Self.passwords, deflated: true)
        z.add("Zahlungskarten.json", #"{"metadata": {"data_type": "payment_cards"}, "payment_cards": [{"card_number": "4111111111111111"}]}"#)
        z.add("Erweiterungen.json", #"{"metadata": {"data_type": "extensions"}, "extensions": []}"#)
        z.add("broken.json", #"{"history": 5}"#)
        let e = try BrowserExport(z.data)
        #expect(e.bookmarkCount == 3 && e.readingList.count == 1 && e.passwords.count == 1)
        #expect(e.history.map(\.url) == ["https://newest.example/", "https://maps.example/new", "https://old.example/"])
        #expect(e.unread == ["broken.json"])
    }

    @Test func saysWhatIsWrong() throws {
        #expect(throws: ImportProblem.nothing) { try read("") }
        #expect(throws: ImportProblem.nothing) { try read("Dear diary, nothing to see") }
        #expect(throws: ImportProblem.nothing) { try read("<html><body>Hello</body></html>") }
        #expect(throws: ImportProblem.nothing) { try read(#"{"metadata": {"data_type": "payment_cards"}}"#) }
        #expect(throws: ImportProblem.damaged) { try read(#"{"history": ["#) }
        var z = ZipMaker()
        z.add("Bookmarks.html", Self.bookmarks, deflated: true)
        #expect(throws: ImportProblem.damaged) { try BrowserExport(z.data.dropLast(5)) }
        z.add("Passwords.csv", Self.passwords, flags: 1)
        #expect(throws: ImportProblem.locked) { try BrowserExport(z.data) }
    }

    @Test func survivesAnything() throws {
        let deep = String(repeating: "<DT><H3>x</H3><DL><p>", count: 20000) + "<DT><A HREF=\"https://deep.example/\">Deep</A>"
        let e = try read(deep)
        #expect(e.bookmarkCount == 1)
        for cut in stride(from: 0, to: Self.bookmarks.utf8.count, by: 7) { _ = try? BrowserExport(Data(Self.bookmarks.utf8.prefix(cut))) }
        for cut in 0..<Self.passwords.utf8.count { _ = try? BrowserExport(Data(Self.passwords.utf8.prefix(cut))) }
        for odd in ["<", "<A", "<A HREF", "<A HREF=", "<A HREF=\"", "<A =x>", "<A  = >", "</DL></DL></DL>", "<DL><DL></DL>"] { _ = try? read(odd) }
        #expect(BrowserExport.plain("a &b &amp &#x1F600; &#xD800; &#99999999999; &;") == "a &b &amp 😀 &#xD800; &#99999999999; &;")
    }

    @Test func putsBookmarksInAFolderOnce() throws {
        var s = BrowserState()
        s.reconcile(with: AppConfig(yaml: "spaces: [{ name: Home }]"))
        let e = try read(Self.bookmarks), home = try #require(s.sharedSpace(named: "Home"))
        s.trackChanges()
        #expect(s.addBookmarks(e.bookmarks, named: "Imported Bookmarks", in: home) == (3, 0))
        s.trackChanges()
        guard case .folder(_, "Imported Bookmarks", false, let inside)? = s.spaces[home].kept.last else { Issue.record("no folder"); return }
        #expect(inside.count == 2 && s.spaces[home].pinnedModified > 0)
        let ids = BrowserState.ids(in: s.spaces[home].kept)
        #expect(ids.compactMap { s.tabs[$0]?.pinnedURL } == ["https://example.com/?a=1&b=2", "https://cook.example/", "https://last.example"])
        let before = s
        #expect(s.addBookmarks(e.bookmarks, named: "Imported Bookmarks", in: home) == (0, 0) && s.spaces == before.spaces && s.tabs == before.tabs)
        // Saved and read again, all of it is there.
        #expect(try JSONDecoder().decode(BrowserState.self, from: JSONEncoder().encode(s)).spaces[home].kept == s.spaces[home].kept)
    }

    @Test func bringsNoMoreThanTheListsCanTake() {
        var s = BrowserState()
        s.reconcile(with: AppConfig(yaml: "spaces: [{ name: Home }]"))
        let many = (0..<6000).map { BrowserExport.Mark.page(url: "https://example.com/\($0)", title: "") }
        #expect(s.addBookmarks(many, named: "All", in: 0) == (5000, 1000))
        #expect(s.addBookmarks(many, named: "All", in: 0) == (1000, 0))
    }

    @Test func neverReplacesAPassword() throws {
        let box = MemoryBox(), logins = Logins(box: box)
        try logins.save(Login(vault: "Personal", origin: "https://a.example", username: "me"), password: "mine")
        try logins.save(Login(vault: "Personal", origin: "https://b.example", username: "me"), password: "same")
        try logins.save(Login(vault: "Personal", origin: "https://c.example", username: "me"), password: "gone")
        try logins.delete(Login(vault: "Personal", origin: "https://c.example", username: "me"))
        let out = try logins.add([.init(origin: "https://a.example", username: "me", password: "theirs"), .init(origin: "https://b.example", username: "me", password: "same"),
                                  .init(origin: "https://c.example", username: "me", password: "back"), .init(origin: "https://d.example", username: "me", password: "one"),
                                  .init(origin: "https://d.example", username: "me", password: "two")], vault: "Personal")
        #expect(out.new == 2 && out.known == 1 && out.different == 2)
        func password(_ host: String) throws -> String? { try logins.password(of: Login(vault: "Personal", origin: "https://\(host).example", username: "me")) }
        #expect(try password("a") == "mine" && password("c") == "back" && password("d") == "one")
    }

    @Test func mixesHistoryAndReadingList() {
        var h = History()
        h.visit("https://a.example/", title: "A", now: 100)
        h.visit("https://b.example/", title: "", now: 300)
        h.add([HistoryEntry(url: "https://b.example/", title: "B", visits: 4, last: 200), HistoryEntry(url: "https://c.example/", title: "C", last: 250)])
        #expect(h.entries == [HistoryEntry(url: "https://b.example/", title: "B", visits: 5, last: 300), HistoryEntry(url: "https://c.example/", title: "C", last: 250), HistoryEntry(url: "https://a.example/", title: "A", last: 100)])
        h.add((0..<6000).map { HistoryEntry(url: "https://x.example/\($0)", title: "", last: $0 + 1000) })
        #expect(h.entries.count == 5000 && h.entries[0].last == 6999)

        var r = ReadingList()
        _ = r.add(.init(id: "1", url: "https://a.example/", title: "A", added: 100, hasText: true))
        #expect(r.add([.init(url: "https://a.example/", title: "Other", added: 500), .init(url: "https://z.example/", title: "Z", added: 200), .init(url: "https://z.example/", title: "Z", added: 200)]) == 1)
        #expect(r.items.map(\.url) == ["https://z.example/", "https://a.example/"] && r.items[1].hasText)
    }
}
import Foundation
import Testing
@testable import ValerieCore

struct ImportTests {
    /// As Safari writes them, with the names it uses in German: only what’s in a file says what it is.
    static let bookmarks = """
    <!DOCTYPE NETSCAPE-Bookmark-file-1>
    <HTML><META HTTP-EQUIV="Content-Type" CONTENT="text/html; charset=UTF-8"><Title>Lesezeichen</Title><H1>Lesezeichen</H1>
    <DT><H3 FOLDED>Favoriten</H3>
    <DL><p>
        <DT><A HREF="https://example.com/?a=1&amp;b=2">Tom &amp; Jerry&#39;s  &lt;b&gt;</A>
        <DT><H3 FOLDED>Kochen</H3>
        <DL><p>
            <DT><A HREF="https://cook.example/" ICON="data:image/png;base64,AA>BB">Rezepte</A>
            <DT><A HREF="javascript:alert(1)">Knopf</A>
        </DL><p>
        <DT><H3 FOLDED>Leer</H3>
        <DL><p></DL><p>
    </DL><p>
    <DT><H3 FOLDED id="com.apple.ReadingList">Leseliste</H3>
    <DL><p><DT><A HREF="https://news.example/long" ADD_DATE="1700000000">Long read</A></DL><p>
    <DT><A HREF="https://last.example">Zuletzt</A>
    </HTML>
    """
    static let history = #"""
    {"metadata": {"browser_name": "Safari", "data_type": "history", "schema_version": 1},
     "history": [{"url": "https://old.example/", "title": "Old", "time_usec": 1700000000000000, "visits_count": 3},
                 {"url": "https://maps.example/", "time_usec": 1700000500000000, "destination_url": "https://maps.example/new", "visits_count": 1},
                 {"url": "https://down.example/", "time_usec": 1700000600000000, "latest_visit_was_load_failure": true, "visits_count": 1},
                 {"url": "https://maps.example/new", "title": "Maps", "time_usec": 1700000500000100, "source_url": "https://maps.example/", "visits_count": 1}]}
    """#
    static let passwords = "Title,URL,Username,Password,Notes,OTPAuth\r\nexample.com (me),https://example.com/login,me@example.com,\"a,\"\"b\"\"\r\nc\",,otpauth://totp?secret=AA\r\nApp,,me,secret,,\r\nNothing,https://empty.example,me,,,\r\n"

    func read(_ text: String) throws -> BrowserExport { try BrowserExport(Data(text.utf8), now: 1_800_000_000) }

    @Test func readsBookmarks() throws {
        let e = try read(Self.bookmarks)
        #expect(e.bookmarks == [
            .folder(name: "Favoriten", marks: [.page(url: "https://example.com/?a=1&b=2", title: "Tom & Jerry\u{27}s <b>"), .folder(name: "Kochen", marks: [.page(url: "https://cook.example/", title: "Rezepte")])]),
            .page(url: "https://last.example", title: "Zuletzt"),
        ])
        #expect(e.bookmarkCount == 3)
        #expect(e.readingList.map(\.url) == ["https://news.example/long"] && e.readingList[0].added == 1_700_000_000 && e.readingList[0].title == "Long read")
    }

    @Test func readsChromesBookmarks() throws {
        let e = try read("""
        <!DOCTYPE NETSCAPE-Bookmark-file-1>
        <!-- This is an automatically generated file. It will be read and overwritten. DO NOT EDIT! -->
        <META HTTP-EQUIV="Content-Type" CONTENT="text/html; charset=UTF-8">
        <TITLE>Bookmarks</TITLE>
        <H1>Bookmarks</H1>
        <DL><p>
            <DT><H3 ADD_DATE="1" LAST_MODIFIED="2" PERSONAL_TOOLBAR_FOLDER="true">Bookmarks bar</H3>
            <DL><p><DT><A HREF="https://a.example/" ADD_DATE="1">A</A></DL><p>
            <DT><A HREF="https://b.example/" ADD_DATE="1">B</A>
        </DL><p>
        """)
        #expect(e.bookmarks == [.folder(name: "Bookmarks bar", marks: [.page(url: "https://a.example/", title: "A")]), .page(url: "https://b.example/", title: "B")])
    }

    @Test func readsHistoryWithoutDetours() throws {
        let e = try read(Self.history)
        #expect(e.history == [HistoryEntry(url: "https://maps.example/new", title: "Maps", visits: 1, last: 1_700_000_500), HistoryEntry(url: "https://old.example/", title: "Old", visits: 3, last: 1_700_000_000)])
    }

    @Test func readsPasswords() throws {
        let e = try read(Self.passwords)
        #expect(e.passwords == [.init(origin: "https://example.com", username: "me@example.com", password: "a,\"b\"\r\nc")])
        #expect(e.withoutSite == 1 && e.codes == 1 && e.skipped == 0 && e.notes == 0)
        #expect(try read("\u{FEFF}\"url\",\"username\",\"password\",\"httpRealm\"\n\"https://f.example:8443\",\"\",\"pä\"\"ss\",\"\"").passwords == [.init(origin: "https://f.example:8443", username: "", password: "pä\"ss")])
        #expect(try read("folder,name,login_uri,login_username,login_password,login_totp\n,B,\"b.example,https://two.example\",u,p\"q,").passwords == [.init(origin: "https://b.example", username: "u", password: "p\"q")])
        // Letters in some old encoding: no password at all is better than a wrong one.
        #expect(throws: ImportProblem.damaged) { try BrowserExport(Data("url,username,password\nhttps://a.example,u,p".utf8) + [0xE4]) }
    }

    @Test func leavesOutWhatMightBeWrong() throws {
        // A quote that never ends would take the rows after it along, other passwords included.
        #expect(throws: ImportProblem.damaged) { try read("url,username,password\nhttps://a.example,u,\"hunter2\nhttps://b.example,u,two") }
        let e = try read("url,username,password,note\nhttps://a.example,u,pa,ss,\nhttps://b.example,u\nhttps://c.example,u,good,remember\nhttps://d.example,u,\(String(repeating: "x", count: 1025)),\n")
        #expect(e.passwords == [.init(origin: "https://c.example", username: "u", password: "good")] && e.skipped == 3 && e.notes == 1)
        #expect(try read("url,username,password,extra,name,totp\nhttps://a.example,u,p,,A,JBSW").codes == 1)
        #expect(try read(#"{"history": [{"url": "https://a.example/", "time_usec": 1, "visits_count": 9223372036854775807}]}"#).history[0].visits == 1_000_000)
    }

    /// Computers and phones take the newest, and nobody knows how old one from a file is.
    @Test func anImportedPasswordNeverBeatsOneFromAnotherDevice() throws {
        let logins = Logins(box: MemoryBox()), a = Login(vault: "Personal", origin: "https://a.example", username: "me"), b = Login(vault: "Personal", origin: "https://b.example", username: "me")
        _ = try logins.add([.init(origin: a.origin, username: "me", password: "old"), .init(origin: b.origin, username: "me", password: "mine")], vault: "Personal")
        _ = try logins.merge(own: [], others: [[SyncedLogin(a, password: "current", modified: 5)]], vaults: ["Personal"])
        #expect(try logins.password(of: a) == "current" && logins.password(of: b) == "mine")
    }

    /// The first sync after a big import does it again on the other devices' list, item by item.
    @Test func aBigImportSyncsQuickly() {
        let many = SyncNode.folder(name: "Imported Bookmarks", children: (0..<5000).map { .tab(title: "", url: "https://example.com/\($0)", customTitle: nil) })
        let theirs = SyncNode.tab(title: "Theirs", url: "https://theirs.example/", customTitle: nil), began = ContinuousClock.now
        let out = Outline.replay(SavedCopy(pinned: [], kept: [many]), since: SavedCopy(pinned: [], kept: []), onto: SavedCopy(pinned: [], kept: [theirs]))
        #expect(out.kept.count == 2 && ContinuousClock.now - began < .seconds(20))
    }

    @Test func readsSafarisZip() throws {
        var z = ZipMaker()
        z.add("Lesezeichen.html", Self.bookmarks, deflated: true)
        z.add("Verlauf – Arbeit.json", Self.history, deflated: true)
        z.add("Verlauf.json", #"{"metadata": {"data_type": "history"}, "history": [{"url": "https://newest.example/", "time_usec": 1750000000000000}]}"#)
        z.add("Passwörter.csv", Self.passwords, deflated: true)
        z.add("Zahlungskarten.json", #"{"metadata": {"data_type": "payment_cards"}, "payment_cards": [{"card_number": "4111111111111111"}]}"#)
        z.add("Erweiterungen.json", #"{"metadata": {"data_type": "extensions"}, "extensions": []}"#)
        z.add("broken.json", #"{"history": 5}"#)
        let e = try BrowserExport(z.data)
        #expect(e.bookmarkCount == 3 && e.readingList.count == 1 && e.passwords.count == 1)
        #expect(e.history.map(\.url) == ["https://newest.example/", "https://maps.example/new", "https://old.example/"])
        #expect(e.unread == ["broken.json"])
    }

    @Test func saysWhatIsWrong() throws {
        #expect(throws: ImportProblem.nothing) { try read("") }
        #expect(throws: ImportProblem.nothing) { try read("Dear diary, nothing to see") }
        #expect(throws: ImportProblem.nothing) { try read("<html><body>Hello</body></html>") }
        #expect(throws: ImportProblem.nothing) { try read(#"{"metadata": {"data_type": "payment_cards"}}"#) }
        #expect(throws: ImportProblem.damaged) { try read(#"{"history": ["#) }
        var z = ZipMaker()
        z.add("Bookmarks.html", Self.bookmarks, deflated: true)
        #expect(throws: ImportProblem.damaged) { try BrowserExport(z.data.dropLast(5)) }
        z.add("Passwords.csv", Self.passwords, flags: 1)
        #expect(throws: ImportProblem.locked) { try BrowserExport(z.data) }
    }

    @Test func survivesAnything() throws {
        let deep = String(repeating: "<DT><H3>x</H3><DL><p>", count: 20000) + "<DT><A HREF=\"https://deep.example/\">Deep</A>"
        let e = try read(deep)
        #expect(e.bookmarkCount == 1)
        for cut in stride(from: 0, to: Self.bookmarks.utf8.count, by: 7) { _ = try? BrowserExport(Data(Self.bookmarks.utf8.prefix(cut))) }
        for cut in 0..<Self.passwords.utf8.count { _ = try? BrowserExport(Data(Self.passwords.utf8.prefix(cut))) }
        for odd in ["<", "<A", "<A HREF", "<A HREF=", "<A HREF=\"", "<A =x>", "<A  = >", "</DL></DL></DL>", "<DL><DL></DL>"] { _ = try? read(odd) }
        #expect(BrowserExport.plain("a &b &amp &#x1F600; &#xD800; &#99999999999; &;") == "a &b &amp 😀 &#xD800; &#99999999999; &;")
    }

    @Test func putsBookmarksInAFolderOnce() throws {
        var s = BrowserState()
        s.reconcile(with: AppConfig(yaml: "spaces: [{ name: Home }]"))
        let e = try read(Self.bookmarks), home = try #require(s.sharedSpace(named: "Home"))
        s.trackChanges()
        #expect(s.addBookmarks(e.bookmarks, named: "Imported Bookmarks", in: home) == (3, 0))
        s.trackChanges()
        guard case .folder(_, "Imported Bookmarks", false, let inside)? = s.spaces[home].kept.last else { Issue.record("no folder"); return }
        #expect(inside.count == 2 && s.spaces[home].pinnedModified > 0)
        let ids = BrowserState.ids(in: s.spaces[home].kept)
        #expect(ids.compactMap { s.tabs[$0]?.pinnedURL } == ["https://example.com/?a=1&b=2", "https://cook.example/", "https://last.example"])
        let before = s
        #expect(s.addBookmarks(e.bookmarks, named: "Imported Bookmarks", in: home) == (0, 0) && s.spaces == before.spaces && s.tabs == before.tabs)
        // Saved and read again, all of it is there.
        #expect(try JSONDecoder().decode(BrowserState.self, from: JSONEncoder().encode(s)).spaces[home].kept == s.spaces[home].kept)
    }

    @Test func bringsNoMoreThanTheListsCanTake() {
        var s = BrowserState()
        s.reconcile(with: AppConfig(yaml: "spaces: [{ name: Home }]"))
        let many = (0..<6000).map { BrowserExport.Mark.page(url: "https://example.com/\($0)", title: "") }
        #expect(s.addBookmarks(many, named: "All", in: 0) == (5000, 1000))
        #expect(s.addBookmarks(many, named: "All", in: 0) == (1000, 0))
    }

    @Test func neverReplacesAPassword() throws {
        let box = MemoryBox(), logins = Logins(box: box)
        try logins.save(Login(vault: "Personal", origin: "https://a.example", username: "me"), password: "mine")
        try logins.save(Login(vault: "Personal", origin: "https://b.example", username: "me"), password: "same")
        try logins.save(Login(vault: "Personal", origin: "https://c.example", username: "me"), password: "gone")
        try logins.delete(Login(vault: "Personal", origin: "https://c.example", username: "me"))
        let out = try logins.add([.init(origin: "https://a.example", username: "me", password: "theirs"), .init(origin: "https://b.example", username: "me", password: "same"),
                                  .init(origin: "https://c.example", username: "me", password: "back"), .init(origin: "https://d.example", username: "me", password: "one"),
                                  .init(origin: "https://d.example", username: "me", password: "two")], vault: "Personal")
        #expect(out.new == 2 && out.known == 1 && out.different == 2)
        func password(_ host: String) throws -> String? { try logins.password(of: Login(vault: "Personal", origin: "https://\(host).example", username: "me")) }
        #expect(try password("a") == "mine" && password("c") == "back" && password("d") == "one")
    }

    @Test func mixesHistoryAndReadingList() {
        var h = History()
        h.visit("https://a.example/", title: "A", now: 100)
        h.visit("https://b.example/", title: "", now: 300)
        h.add([HistoryEntry(url: "https://b.example/", title: "B", visits: 4, last: 200), HistoryEntry(url: "https://c.example/", title: "C", last: 250)])
        #expect(h.entries == [HistoryEntry(url: "https://b.example/", title: "B", visits: 5, last: 300), HistoryEntry(url: "https://c.example/", title: "C", last: 250), HistoryEntry(url: "https://a.example/", title: "A", last: 100)])
        h.add((0..<6000).map { HistoryEntry(url: "https://x.example/\($0)", title: "", last: $0 + 1000) })
        #expect(h.entries.count == 5000 && h.entries[0].last == 6999)

        var r = ReadingList()
        _ = r.add(.init(id: "1", url: "https://a.example/", title: "A", added: 100, hasText: true))
        #expect(r.add([.init(url: "https://a.example/", title: "Other", added: 500), .init(url: "https://z.example/", title: "Z", added: 200), .init(url: "https://z.example/", title: "Z", added: 200)]) == 1)
        #expect(r.items.map(\.url) == ["https://z.example/", "https://a.example/"] && r.items[1].hasText)
    }
}
