import Foundation
import Testing
@testable import ValerieLinks

@Suite struct OutsideTests {
    private func ask(_ link: String) -> OutsideRequest? { URL(string: link).flatMap(OutsideRequest.init(link:)) }

    @Test func linksThatDoSomething() {
        #expect(ask("valerie://search") == .search() && ask("VALERIE://New-Tab/") == .newTab)
        #expect(ask("valerie://open?url=https%3A%2F%2Fa.com%2Fx%3Fy%3D1%26z%3D2%23end") == .open(URL(string: "https://a.com/x?y=1&z=2#end")!))
        #expect(ask("valerie://open?url=http://192.168.1.2:3000/") == .open(URL(string: "http://192.168.1.2:3000/")!))
        for r in [OutsideRequest.search(), .newTab, .privateTab, .readingList, .show] { #expect(r.link.flatMap(OutsideRequest.init(link:)) == r) }
        for r in [OutsideRequest.search("cats"), .space("Work"), .open(URL(string: "https://a.com")!)] { #expect(r.link == nil) }
    }

    @Test func linksThatDoNothing() {
        for url in ["javascript:alert(1)", "javascript://a.com/%250aalert(1)", "file:///etc/passwd", "data:text/html,x", "about:blank", "valerie://search", "shortcuts://run-shortcut?name=x",
                    "https://", "https:a.com", "//a.com", "a.com", "", "https%3A%2F%2Fa.com%2Fa%20b", "https%3A%2F%2Fa.com%0Ajavascript:1", "%20https://a.com"] {
            #expect(ask("valerie://open?url=\(url)") == nil, "\(url)")
        }
        for link in ["valerie://", "valerie:search", "valerie://settings", "valerie://run?cmd=reload", "valerie://open", "valerie://open?URL=https://a.com", "valerie://open?url=https://a.com&space=Work",
                     "valerie://open?url=https://a.com&url=https://b.com", "valerie://open/more?url=https://a.com", "valerie://open?url=https://a.com#x", "valerie://search?q=cats", "valerie://search/x",
                     "valerie://me@search", "valerie://search:80", "valerie://page/settings", "valerie-app://search", "https://search"] {
            #expect(ask(link) == nil, "\(link)")
        }
    }

    @Test func addressesInSharedText() {
        #expect(OutsideRequest.firstAddress(in: "Look at this: https://a.com/x?y=1 (it’s good)")?.absoluteString == "https://a.com/x?y=1")
        #expect(OutsideRequest.firstAddress(in: "Write to me@a.com or see https://b.com/z")?.absoluteString == "https://b.com/z")
        #expect(OutsideRequest.firstAddress(in: "No link here") == nil && OutsideRequest.firstAddress(in: "file:///etc/passwd") == nil)
    }

    @Test func sharedPagesComeInOrder() throws {
        var a = SharedLink(url: "https://a.com", title: "A", later: true), b = SharedLink(url: "https://b.com", title: "", later: false)
        (a.at, b.at) = (2, 1)
        #expect(try SharedLink.decoded([JSONEncoder().encode(a), Data("junk".utf8), JSONEncoder().encode(b)]) == [b, a])
    }

    @MainActor @Test func aRequestWaitsForTheBrowser() throws {
        var got: [OutsideRequest] = []
        try Outside.ask(.newTab)
        Outside.take = { got.append($0) }
        try Outside.ask(.show)
        Outside.take = nil
        #expect(got == [.newTab, .show])
    }
}
import Foundation
import Testing
@testable import ValerieLinks

@Suite struct OutsideTests {
    private func ask(_ link: String) -> OutsideRequest? { URL(string: link).flatMap(OutsideRequest.init(link:)) }

    @Test func linksThatDoSomething() {
        #expect(ask("valerie://search") == .search() && ask("VALERIE://New-Tab/") == .newTab)
        #expect(ask("valerie://open?url=https%3A%2F%2Fa.com%2Fx%3Fy%3D1%26z%3D2%23end") == .open(URL(string: "https://a.com/x?y=1&z=2#end")!))
        #expect(ask("valerie://open?url=http://192.168.1.2:3000/") == .open(URL(string: "http://192.168.1.2:3000/")!))
        for r in [OutsideRequest.search(), .newTab, .privateTab, .readingList, .show] { #expect(r.link.flatMap(OutsideRequest.init(link:)) == r) }
        for r in [OutsideRequest.search("cats"), .space("Work"), .open(URL(string: "https://a.com")!)] { #expect(r.link == nil) }
    }

    @Test func linksThatDoNothing() {
        for url in ["javascript:alert(1)", "javascript://a.com/%250aalert(1)", "file:///etc/passwd", "data:text/html,x", "about:blank", "valerie://search", "shortcuts://run-shortcut?name=x",
                    "https://", "https:a.com", "//a.com", "a.com", "", "https%3A%2F%2Fa.com%2Fa%20b", "https%3A%2F%2Fa.com%0Ajavascript:1", "%20https://a.com"] {
            #expect(ask("valerie://open?url=\(url)") == nil, "\(url)")
        }
        for link in ["valerie://", "valerie:search", "valerie://settings", "valerie://run?cmd=reload", "valerie://open", "valerie://open?URL=https://a.com", "valerie://open?url=https://a.com&space=Work",
                     "valerie://open?url=https://a.com&url=https://b.com", "valerie://open/more?url=https://a.com", "valerie://open?url=https://a.com#x", "valerie://search?q=cats", "valerie://search/x",
                     "valerie://me@search", "valerie://search:80", "valerie://page/settings", "valerie-app://search", "https://search"] {
            #expect(ask(link) == nil, "\(link)")
        }
    }

    @Test func addressesInSharedText() {
        #expect(OutsideRequest.firstAddress(in: "Look at this: https://a.com/x?y=1 (it’s good)")?.absoluteString == "https://a.com/x?y=1")
        #expect(OutsideRequest.firstAddress(in: "Write to me@a.com or see https://b.com/z")?.absoluteString == "https://b.com/z")
        #expect(OutsideRequest.firstAddress(in: "No link here") == nil && OutsideRequest.firstAddress(in: "file:///etc/passwd") == nil)
    }

    @Test func sharedPagesComeInOrder() throws {
        var a = SharedLink(url: "https://a.com", title: "A", later: true), b = SharedLink(url: "https://b.com", title: "", later: false)
        (a.at, b.at) = (2, 1)
        #expect(try SharedLink.decoded([JSONEncoder().encode(a), Data("junk".utf8), JSONEncoder().encode(b)]) == [b, a])
    }

    @MainActor @Test func aRequestWaitsForTheBrowser() throws {
        var got: [OutsideRequest] = []
        try Outside.ask(.newTab)
        Outside.take = { got.append($0) }
        try Outside.ask(.show)
        Outside.take = nil
        #expect(got == [.newTab, .show])
    }
}
