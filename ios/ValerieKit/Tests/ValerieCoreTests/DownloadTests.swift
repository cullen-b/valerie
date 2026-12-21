import Foundation
import Testing
@testable import ValerieCore

struct DownloadTests {
    @Test func namesThatAFolderTakes() {
        #expect(DownloadList.fileName("report.pdf") == "report.pdf")
        #expect(DownloadList.fileName("a/b:c\\d.txt") == "a-b-c-d.txt")
        #expect(DownloadList.fileName(".hidden") == "hidden" && DownloadList.fileName("../../up.txt") == "-..-up.txt")
        #expect(DownloadList.fileName("") == "Download" && DownloadList.fileName(" . ") == "Download")
        let long = DownloadList.fileName(String(repeating: "é", count: 300) + ".pdf")
        #expect(long.utf8.count <= 240 && long.hasSuffix("é.pdf"))
    }

    @Test func aTakenNameGetsANumber() {
        let there: Set = ["a.txt", "a 2.txt", "b"]
        #expect(DownloadList.free("a.txt") { there.contains($0) } == "a 3.txt")
        #expect(DownloadList.free("b") { there.contains($0) } == "b 2")
        #expect(DownloadList.free("c.txt") { there.contains($0) } == "c.txt")
    }

    @Test func privateOnesAreNeverWrittenDown() throws {
        var l = DownloadList()
        l.items = [Download(name: "secret", url: "https://a.example.com/", profile: nil), Download(name: "plain", url: "https://b.example.com/", profile: "Personal")]
        #expect(l.saved.items.map(\.name) == ["plain"])
        var back = try JSONDecoder().decode(DownloadList.self, from: JSONEncoder().encode(l.saved))
        #expect(back == l.saved)
        back.startOver()
        #expect(back.items[0].state == .failed && back.items[0].canRetry)
    }

    @Test func onlyAnAddressIsAskedForAgain() {
        var d = Download(name: "x", url: "blob:https://a.example.com/1", profile: "Personal")
        d.state = .failed
        #expect(!d.canRetry)
        d.url = "https://a.example.com/x"
        #expect(d.canRetry)
        d.state = .done
        #expect(!d.canRetry)
    }

    @Test func whereTheyGo() {
        func m(_ s: String) -> MobileConfig { AppConfig(yaml: "mobile: {downloads: {\(s)}}").mobile }
        #expect(AppConfig.standard.mobile.downloadsFolder && AppConfig.standard.mobile.downloadsMenu)
        #expect(!m("folder: valerie").downloadsFolder && m("folder: desktop").downloadsFolder && !m("menu: false").downloadsMenu)
    }
}
