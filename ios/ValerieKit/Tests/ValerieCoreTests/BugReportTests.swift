import Foundation
import Testing
@testable import ValerieCore

struct BugReportTests {
    private let full = BugReport(what: "  The bar jumps\nwhen I scroll & stop  ", facts: ["Valerie 0.1.0 (1)"], page: "https://example.com/a?b=c",
                                 tabs: [.init(title: "[One]", url: "https://one.example"), .init(title: "", url: "https://two.example")], log: "a\n~~~~\nb")

    @Test func onlyHasWhatIsIncluded() {
        let bare = BugReport(what: "Broken").text(for: .post)
        #expect(bare == "Broken")
        let t = full.text(for: .post)
        #expect(full.title == "The bar jumps" && t.hasPrefix("The bar jumps\nwhen I scroll & stop\n\n**Page:** https://example.com/a?b=c"))
        #expect(t.contains("- One — https://one.example\n- https://two.example") && t.contains("- Valerie 0.1.0 (1)"))
        #expect(t.contains("~~~~\na\n~ ~ ~ ~\nb\n~~~~"), "the log can't end its own block")
        #expect(!full.text(for: .email).contains("<details>") && full.text(for: .email).contains("Valerie's log\na\n"))
        #expect(BugReport(what: String(repeating: "x", count: 200)).title.count == 80)
    }

    @Test func theLogGivesWayBeforeYourWords() {
        let lines = (0..<5000).map { "2026-12-24T10:00:00Z [speed] line \($0)" }.joined(separator: "\n")
        var r = full
        r.log = lines
        for way in [BugReport.Way.post, .page, .email] {
            let f = r.fitted(for: way)
            #expect(f.what == r.what && f.tabs == r.tabs && f.page == r.page)
            #expect(f.log?.hasSuffix("line 4999") == true && f.log!.count < lines.count, "the newest lines stay")
        }
        #expect(r.fitted(for: .page).fitsPage && full.fitted(for: .page) == full)
        r.tabs = (0..<900).map { .init(title: "Tab", url: "https://example.com/\($0)") }
        let f = r.fitted(for: .page)
        #expect(f.log == nil && !f.tabs.isEmpty && f.tabs.count < 900 && f.fitsPage)
        r.what = String(repeating: "long ", count: 3000)
        #expect(!r.fitted(for: .page).fitsPage && r.fitted(for: .page).what == r.what)
    }

    @Test func addressesKeepTheText() throws {
        let page = URLComponents(url: full.issuePage(in: "o/r"), resolvingAgainstBaseURL: false)!
        #expect(page.path == "/o/r/issues/new")
        let mail = try #require(full.mail(to: "a@b.example"))
        let items = URLComponents(url: mail, resolvingAgainstBaseURL: false)!.queryItems!
        #expect(mail.absoluteString.hasPrefix("mailto:a@b.example?") && !mail.absoluteString.contains("+"))
        #expect(items[0].value == "Valerie: The bar jumps" && items[1].value == full.text(for: .email).replacingOccurrences(of: "\n", with: "\r\n"))
    }

    @Test func gitHubWhenSignedInOtherwiseEmail() {
        let r = AppConfig.standard.reports
        #expect(r.repo == "cullen-b/valerie" && r.email == "cullen@bakerterminal.com" && r.logHours == 24)
        #expect(r.ways(token: nil) == [.email, .page])
        #expect(r.ways(token: "gho_x") == [.post, .email])
        #expect(r.ways(token: "gho_x", refused: true) == [.page, .email])
        #expect(r.ways(token: "github_pat_x") == [.page, .email], "this kind of token can't post to a repo of somebody else")
        #expect(AppConfig(yaml: "triage: { file_issues: false, email: \"\" }").reports.ways(token: "gho_x") == [.page])
        #expect(AppConfig(yaml: "triage: { repo: \"../x?\", log_hours: 0 }").reports.ways(token: "gho_x") == [.email])
    }

    @Test func shakingReports() {
        let shake = { (yaml: String) in AppConfig(yaml: yaml).mobile.action(for: .shake)?.steps }
        #expect(shake("") == [.command(.report)] && shake("mobile: { gestures: { shake: off } }") == nil)
        #expect(AppConfig.standard.mobile.reportButton && !AppConfig(yaml: "mobile: { report_button: false }").mobile.reportButton)
    }

    @Test(arguments: [("bug", true), ("Report a", true), ("ticket", true), ("issue", true), ("re", false), ("reddit", false), ("bugs bunny", false)])
    func foundInTheSearchField(typed: String, found: Bool) { #expect(CommandSearch.meansReport(typed) == found) }

    @Test func theLogOfTheLastHours() {
        let now = try! Date("2026-12-24T12:00:00Z", strategy: .iso8601)
        let text = "2026-12-24T09:00:00Z [a] old\nstill old\n2026-12-24T11:30:00Z [b] new\nstill new\n"
        #expect(Log.lines(text, since: now.addingTimeInterval(-3600)) == ["2026-12-24T11:30:00Z [b] new", "still new"])
    }
}
