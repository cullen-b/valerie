import Testing
@testable import ValerieLinks

@Suite struct AutoFillTests {
    private func here(_ origins: [String], for asking: [String]) -> [String] {
        AutoFillLogin.sorted(origins.map { AutoFillLogin(id: $0, origin: $0, username: "me", password: "x") }, for: asking).here.map(\.origin)
    }

    @Test func putsTheSitesOwnLoginsFirst() {
        let all = ["https://example.com", "https://accounts.example.com:8443", "https://notexample.com", "https://example.com.evil.net", "http://localhost:3000"]
        #expect(here(all, for: ["example.com"]) == Array(all.prefix(2)) && here(all, for: ["https://www.example.com/login"]) == [all[0]])
        #expect(here(all, for: ["com"]) == [] && here(all, for: []) == [] && here(all, for: [""]) == [] && here(all, for: ["localhost"]) == [all[4]])
        let (first, others) = AutoFillLogin.sorted(all.map { AutoFillLogin(id: $0, origin: $0, username: "", password: "") }, for: ["example.com"])
        #expect(first.count + others.count == all.count)
    }
}
