import CoreGraphics
import Foundation
import Testing
@testable import ValerieCore

struct FirstRunTests {
    @Test func stepsFollowGitHubsAddresses() {
        func at(_ path: String, _ now: TokenStep) -> TokenStep { .at(URL(string: "https://github.com" + path)!, after: now) }
        #expect(at("/login?return_to=%2Fsettings%2Fpersonal-access-tokens%2Fnew", .signIn) == .signIn)
        #expect(at("/sessions/two-factor/app", .signIn) == .signIn)
        #expect(at("/settings/personal-access-tokens/new?name=x&contents=write", .signIn) == .repo)
        #expect(at("/settings/personal-access-tokens/new", .generate) == .generate, "a step you went to yourself stays")
        #expect(at("/settings/personal-access-tokens", .generate) == .copy)
        #expect(at("/settings/personal-access-tokens", .repo) == .copy)
        #expect(at("/settings/personal-access-tokens/new", .copy) == .repo, "back for another one")
        #expect(at("/settings/profile", .repo) == .repo)
        #expect(at("/sessions/sudo", .generate) == .signIn)
    }

    @Test func theTokenPageIsFilledIn() {
        let c = URLComponents(url: GitHubAPI.newTokenPage(name: String(repeating: "n", count: 50)), resolvingAgainstBaseURL: false)!
        let q = Dictionary(uniqueKeysWithValues: c.queryItems!.map { ($0.name, $0.value!) })
        #expect(c.host == "github.com" && q["contents"] == "write" && q["expires_in"] == "366" && q["name"]?.count == 40)
    }

    @Test func tourFitsTheDevice() {
        func ids(_ p: TourPlace) -> [TourStep.ID] { TourStep.steps(in: p).map(\.id) }
        #expect(ids(TourPlace()) == [.search, .spaces, .save, .tabs])
        #expect(ids(TourPlace(device: "Test Mac")) == [.search, .spaces, .save, .tabs, .devices])
        #expect(ids(TourPlace(sidebar: true, device: "Test Mac")) == [.search, .spaces, .save, .tabs, .devices, .split, .sidebar])
        #expect(ids(TourPlace(saveButton: false, spaces: 1)) == [.search, .tabs])
        for synced in [true, false] {
            var p = TourPlace(sidebar: true, device: "Test Mac")
            (p.customizes, p.synced) = (true, synced)
            let last = TourStep.steps(in: p).last!
            #expect(last.id == .customize && last.text.count < 160 && last.text.contains("Sync with") != synced)
        }
        for c in [TourPlace.Controls.bottom, .left, .right, .inSidebar] {
            for side in [true, false] {
                let steps = TourStep.steps(in: TourPlace(controls: c, sidebar: side, device: "Test Mac"))
                #expect(Set(steps.map(\.id)).count == steps.count)
                #expect(steps.allSatisfy { !$0.title.isEmpty && $0.text.count < 160 }, "short enough to read in one go")
            }
        }
        #expect(TourStep.steps(in: TourPlace(controls: .inSidebar, sidebar: true)).first { $0.id == .spaces }?.spot == .spaces)
        // On the spaces' icons at the side a swipe changes space, so the one for the tabs starts below them.
        func duo(_ id: TourStep.ID, sideways: Bool) -> TourStep? {
            var p = TourPlace(controls: .right)
            p.iconsSideways = sideways
            return TourStep.steps(in: p).first { $0.id == id }
        }
        #expect(duo(.spaces, sideways: true)?.spot == .spaces && duo(.spaces, sideways: true)?.move == .sideways && duo(.spaces, sideways: false)?.move == .along)
        #expect(duo(.tabs, sideways: true)?.spot == .search && duo(.tabs, sideways: false)?.spot == .bar && duo(.tabs, sideways: true)?.move == .left)
    }

    @Test func theFirstTourIsShort() {
        func ids(synced: Bool, spaces: Int = 2) -> [TourStep.ID] {
            var p = TourPlace(sidebar: true, device: "Test Mac", spaces: spaces)
            (p.customizes, p.synced, p.short) = (true, synced, true)
            return TourStep.steps(in: p).map(\.id)
        }
        #expect(ids(synced: false) == [.spaces, .tabs] && ids(synced: false, spaces: 1) == [.tabs])
        #expect(ids(synced: true) == [.spaces, .tabs, .customize])
    }

    @Test func setupGoesThroughItsSteps() {
        func all(_ p: SetupPlace) -> [SetupStep] {
            var out: [SetupStep] = []
            while let next = SetupStep.after(out.last, in: p) { out.append(next) }
            return out
        }
        var p = SetupPlace()
        #expect(all(p) == [.cleanPage, .bookmarks, .colors, .sync])
        #expect(SetupStep.colors.progress(in: p) == (2, 4))
        (p.synced, p.notify, p.defaultBrowser, p.usage) = (true, true, true, true)
        #expect(all(p) == SetupStep.allCases)
        // Sync turned on during its own step, which is gone from the list then.
        p.sync = false
        #expect(SetupStep.after(.sync, in: p) == .spaces)
        (p.cleanPage, p.bookmarks, p.colors, p.synced, p.notify, p.defaultBrowser, p.usage) = (false, false, false, false, false, false, false)
        #expect(all(p).isEmpty)
    }

    @Test func setupAndTipsHaveSettings() {
        let m = AppConfig.standard.mobile
        #expect(m.setupCleanPage && m.setupBookmarks && m.setupSync && m.setupEndsInSearch && m.firstTourShort && m.tips && !m.tipMessages.isEmpty)
        let off = AppConfig(yaml: "mobile:\n  first_tour: full\n  setup: { clean_page: false, bookmarks: false, sync: false, ends_in_search: false }\n  tips: { enabled: false, messages: [Hi] }\n").mobile
        #expect(!off.setupCleanPage && !off.setupBookmarks && !off.setupSync && !off.setupEndsInSearch && !off.firstTourShort && !off.tips && off.tipMessages == ["Hi"])
    }

    @Test func yourOwnAmountIsAFewOfOneTip() {
        let all = Tip.amounts([(Tip.large, 25), (Tip.small, 1), (Tip.medium, 5)])
        #expect(all.map(\.total) == [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 15, 20, 25, 30, 35, 40, 45, 50, 75, 100, 125, 150, 175, 200, 225, 250])
        #expect(all.allSatisfy { (1...Tip.most).contains($0.times) } && all.first { $0.total == 15 }?.tip == Tip.medium)
        #expect(Tip.amounts([]).isEmpty && Tip.amounts([(Tip.small, 0)]).isEmpty)
    }

    @Test func supportersStaySupporters() throws {
        var d = DeviceSettings()
        d.supporter = true
        #expect(try JSONDecoder().decode(DeviceSettings.self, from: JSONEncoder().encode(d)).supporter)
        #expect(try !JSONDecoder().decode(DeviceSettings.self, from: Data(#"{"welcomed": true}"#.utf8)).supporter)
    }

    @Test func tourCardStaysClearOfWhatItShows() {
        let card = CGSize(width: 340, height: 170)
        func rect(_ spot: CGRect?, _ area: CGRect) -> CGRect { CGRect(origin: TourStep.card(card, beside: spot, in: area), size: card) }
        // An upright phone with the bar at the bottom, a closed Duo with the controls at the side, and an iPad's sidebar.
        for (spot, area) in [(CGRect(x: 12, y: 770, width: 366, height: 52), CGRect(x: 16, y: 59, width: 358, height: 740)),
                             (CGRect(x: 420, y: 60, width: 52, height: 560), CGRect(x: 16, y: 12, width: 450, height: 640)),
                             (CGRect(x: 880, y: 24, width: 300, height: 800), CGRect(x: 16, y: 24, width: 1180, height: 780))] {
            let r = rect(spot, area)
            #expect(area.contains(r) && !r.intersects(spot))
        }
        // No room beside it: the card covers the spot's far end and stays on screen.
        let area = CGRect(x: 16, y: 59, width: 358, height: 740)
        #expect(area.contains(rect(CGRect(x: 0, y: 100, width: 390, height: 744), area)))
        #expect(rect(nil, area).maxY == area.maxY)
    }

    @Test func defaultBrowserIsAskedAgainOnTheEighthOpen() throws {
        var d = DeviceSettings()
        d.welcomed = true
        for _ in 1..<DeviceSettings.askDefaultAgainOn { d.opened() }
        #expect(!d.asksDefaultLater, "not before the 8th time")
        d.opened()
        #expect(d.asksDefaultLater)
        d.askedDefaultLater = true
        d.opened()
        #expect(!d.asksDefaultLater, "only once")

        let old = try JSONDecoder().decode(DeviceSettings.self, from: Data(#"{"welcomed": true}"#.utf8))
        #expect(old.opens == 0 && !old.askedDefaultAtSetup && !old.askedDefaultLater, "a phone set up before this starts counting")
        let back = try JSONDecoder().decode(DeviceSettings.self, from: JSONEncoder().encode(d))
        #expect(back.opens == d.opens && back.askedDefaultLater)
    }
}
