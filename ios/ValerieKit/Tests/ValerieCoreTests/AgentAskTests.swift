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

    /// As the computer writes it (src/phone_asks.rs), and only from computers that still tell of it.
    @Test func work() throws {
        let words = #"{"id":"m1","from":"Mac","at":1,"until":20,"tabs":[{"tab":7,"who":"Codex","title":"T","url":"https://a.com/x"},{"tab":9,"who":"Claude Code","title":"","url":"https://id.b.com/"}]}"#
        let w = try JSONDecoder().decode(AgentWork.self, from: Data(words.utf8)), jobs = AgentWork.jobs([w], now: 20)
        #expect(jobs.map(\.id) == ["m1/7", "m1/9"] && AgentWork.jobs([w], now: 21).isEmpty)
        var a = AgentAsk(id: "a1")
        (a.from, a.who, a.url) = ("Mac", "Claude Code", "https://www.b.com/login")
        #expect(AgentWork.job(after: a, in: jobs)?.tab == 9)
        (a.who, a.url) = ("Someone", "https://a.com/")
        #expect(AgentWork.job(after: a, in: jobs)?.tab == 7)
        a.from = "Other"
        #expect(AgentWork.job(after: a, in: jobs) == nil)
    }

    /// Base64 in a string, which is how the computer sends it.
    @Test func picture() throws {
        let p = try JSONDecoder().decode(AgentPicture.self, from: Data(#"{"id":"m1","tab":7,"at":3,"title":"T","url":"https://a.com/","jpeg":"/9j/"}"#.utf8))
        #expect(p.jpeg == Data([0xFF, 0xD8, 0xFF]))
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
