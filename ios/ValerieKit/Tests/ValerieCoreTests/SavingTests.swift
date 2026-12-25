import Foundation
import Testing
@testable import ValerieCore

@Suite struct SavingTests {
    private func phone() -> (BrowserState, mobile: Int, shared: Int) {
        var s = BrowserState()
        s.reconcile(with: mobileLast)
        s.trackChanges()
        return (s, s.spaces.firstIndex { $0.kind == .mobile }!, s.spaces.firstIndex { $0.kind == .shared }!)
    }

    @Test func savingMakesATileAndUndoPutsTheTabBack() {
        var (s, m, _) = phone()
        let first = s.open("https://a.example.com/", in: m), page = s.open("https://b.example.com/post", title: "Post", in: m, onTop: false), before = s
        let done = s.save(page)!
        #expect(s.tiles(in: m).last == page && s.spaces[m].active == page && !s.spaces[m].today.contains(page))
        #expect(s.savedPage(of: page) == page && s.savedPage(of: first) == nil)
        s.undoSave(done)
        #expect(s.spaces[m].today == before.spaces[m].today && s.tiles(in: m) == before.tiles(in: m) && s.tabs[page]?.pinnedURL == nil)
    }

    /// A tile's own tab can be on any page of its site; saving that page leaves the tile what it was.
    @Test func savingFromInsideATileMakesAnotherTile() {
        var (s, m, _) = phone()
        let tile = s.tiles(in: m)[4], home = s.tabs[tile]!.pinnedURL!
        s.activate(tile)
        #expect(s.savedPage(of: tile) == tile)
        s.tabs[tile]?.url = "https://www.reddit.com/r/swift/"
        s.tabs[tile]?.title = "Swift"
        #expect(s.savedPage(of: tile) == nil && s.savedPage(of: tile, atHome: true) == tile)
        let before = s, done = s.save(tile)!
        #expect(done.id != tile && s.tiles(in: m).last == done.id && s.tabs[done.id]?.pinnedURL == "https://www.reddit.com/r/swift/")
        #expect(s.tabs[tile]?.pinnedURL == home && s.spaces[m].active == tile && s.spaces[m].today.isEmpty)
        #expect(s.savedPage(of: tile) == done.id, "the page counts as saved, though its own tab is another tile")
        s.undoSave(done)
        #expect(s.tiles(in: m) == before.tiles(in: m) && s.closed == before.closed && s.tabs.count == before.tabs.count)
    }

    @Test func otherSpacesPinAsBefore() {
        var (s, _, shared) = phone(), t = phone().0
        let a = s.open("https://a.example.com/", in: shared), b = t.open("https://a.example.com/", in: shared)
        #expect(s.savedPage(of: a) == nil)
        let done = s.save(a)!
        t.move(b, to: .pinned, in: shared)
        #expect(s == t, "the same as Pin")
        s.tabs[a]?.url = "https://a.example.com/deeper"
        #expect(s.savedPage(of: a) == a)
        s.undoSave(done)
        #expect(s.spaces[shared].today == [a] && s.spaces[shared].pinned.isEmpty)
    }

    @Test func privateTabsAreNeverSaved() {
        var (s, _, _) = phone()
        s.spaces.append(Space(name: "Private", kind: .private))
        let id = s.open("https://a.example.com/", in: s.spaces.count - 1), before = s
        #expect(s.save(id) == nil && s == before)
    }

    @Test func samePageAndNames() {
        #expect(Routing.samePage("https://www.youtube.com", "https://m.youtube.com/") && Routing.samePage("https://a.com/b/#part", "http://a.com/b"))
        #expect(!Routing.samePage("https://a.com/b", "https://a.com/c") && !Routing.samePage("https://a.com/?q=1", "https://a.com/?q=2") && !Routing.samePage("https://mail.a.com", "https://a.com"))
        #expect(Routing.name("https://mail.google.com/x") == "Mail" && Routing.name("https://www.youtube.com") == "YouTube" && Routing.name("https://en.wikipedia.org/wiki/A") == "Wikipedia")
        #expect(Routing.name("http://10.0.0.1:80/") == "10.0.0.1" && Routing.name("about:blank") == "about:blank")
        #expect(Routing.place("https://mac.example.ts.net:8443/a") == "mac.example.ts.net:8443" && Routing.place("https://www.a.com:443/") == "a.com" && Routing.place("http://a.com:80") == "a.com" && Routing.place("about:blank") == "", "two apps on one computer have their own icons")
    }
}
