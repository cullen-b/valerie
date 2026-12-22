import Foundation
import Testing
@testable import ValerieCore

struct AgentAskTests {
    @Test(arguments: [("accounts.google.com", "google.com"), ("www.bbc.co.uk", "bbc.co.uk"), ("example.com", "example.com"), ("localhost", "localhost"), ("127.0.0.1", "127.0.0.1")])
    func site(host: String, is site: String) { #expect(AgentAsk.site(ofHost: host) == site) }

    /// As the computer writes it, and with fields missing that an older one doesn't know.
    @Test func reads() throws {
        let full = #"{"id":"a1","at":5,"until":9,"from":"Mac","who":"Claude","note":"Sign in","choices":["A"],"url":"https://a.example.com/login","title":"T","profile":"Work","later":1}"#
        let a = try JSONDecoder().decode(AgentAsk.self, from: Data(full.utf8))
        #expect((a.who, a.choices, a.site, a.profile, a.isOver) == ("Claude", ["A"], "example.com", "Work", true))
        #expect(try JSONDecoder().decode(AgentAsk.self, from: Data(#"{"id":"a1"}"#.utf8)) == AgentAsk(id: "a1"))
    }

    @Test func cookiesOfTheSiteOnly() {
        func has(_ domain: String) -> Bool {
            AgentAnswer.Cookie(HTTPCookie(properties: [.domain: domain, .name: "sid", .path: "/", .value: "v"])!).belongs(to: "example.com")
        }
        #expect(has("example.com") && has(".example.com") && has("login.example.com"))
        #expect(!has("notexample.com") && !has("example.com.evil.net"))
    }

    @Test func cookieKeepsWhatCounts() {
        let day = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded() + 86400) // The system cuts anything past 400 days.
        let kept = AgentAnswer.Cookie(HTTPCookie(properties: [.domain: ".a.com", .name: "n", .path: "/p", .value: "v", .expires: day, .secure: "TRUE"])!)
        #expect((kept.expires, kept.secure, kept.path) == (day.timeIntervalSince1970, true, "/p"))
        #expect(AgentAnswer.Cookie(HTTPCookie(properties: [.domain: "a.com", .name: "n", .path: "/", .value: "v"])!).expires == 0)
    }
}
