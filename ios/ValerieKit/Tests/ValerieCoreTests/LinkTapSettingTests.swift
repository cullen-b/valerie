import Testing
@testable import ValerieCore

struct LinkTapSettingTests {
    @Test func whatTwoTapsOnALinkDo() {
        let usual = AppConfig.standard.mobile
        #expect(usual.doubleTapLink == .backgroundTab && usual.twoFingerTapLink == .backgroundTab)
        let m = AppConfig(yaml: "mobile: {double_tap_link: new_tab, two_finger_tap_link: off}").mobile
        #expect(m.doubleTapLink == .newTab && m.twoFingerTapLink == .off)
        // A synced file may say it with quotes, and a word that isn't one of them changes nothing.
        let n = AppConfig(yaml: "mobile: {double_tap_link: \"off\", two_finger_tap_link: split}").mobile
        #expect(n.doubleTapLink == .off && n.twoFingerTapLink == .backgroundTab)
    }

    @Test func whatTwoTapsOnAPageDo() {
        func page(_ s: String) -> MobileConfig.PageTap { AppConfig(yaml: "mobile: {double_tap_page: \(s)}").mobile.doubleTapPage }
        #expect(AppConfig.standard.mobile.doubleTapPage == .commandBar)
        #expect(page("zoom") == .zoom && page("off") == .off && page("\"off\"") == .off && page("command_bar") == .commandBar && page("search") == .commandBar)
        func says(_ p: TourPlace) -> Bool { TourStep.steps(in: p)[0].text.contains("Two quick taps") }
        var without = TourPlace()
        without.doubleTap = false
        #expect(says(TourPlace()) && !says(without))
    }

    @Test func whatTwoTapsOnASavedTabDo() {
        func closes(_ s: String) -> Bool { AppConfig(yaml: "mobile: {\(s)}").mobile.doubleTapCloses }
        #expect(AppConfig.standard.mobile.doubleTapCloses && closes("double_tap_saved_tab: close") && closes("double_tap_saved_tab: shut"))
        #expect(!closes("double_tap_saved_tab: off") && !closes("double_tap_saved_tab: \"off\""))
        #expect(closes("double_tap_controls: off"))
    }
}
