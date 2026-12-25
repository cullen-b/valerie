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
        func closes(_ s: String) -> Bool { AppConfig(yaml: "mobile: {\(s)}").mobile.doubleTapSavedTab == .close }
        #expect(AppConfig.standard.mobile.doubleTapSavedTab == .menu && closes("double_tap_saved_tab: close") && !closes("double_tap_saved_tab: shut"))
        #expect(AppConfig.standard.mobile.savedTabMinus && !AppConfig(yaml: "mobile: {minus_for_saved_tabs: false}").mobile.savedTabMinus)
        #expect(!closes("double_tap_saved_tab: off") && !closes("double_tap_saved_tab: \"off\""))
        func other(_ s: String) -> MobileConfig.TabTap { AppConfig(yaml: "mobile: {double_tap_tab: \(s)}").mobile.doubleTapTab }
        #expect(AppConfig.standard.mobile.doubleTapTab == .menu && other("off") == .off && other("close") == .menu)
        func wait(_ s: String) -> Double { AppConfig(yaml: "mobile: {double_tap_wait: \(s)}").mobile.doubleTapWait }
        #expect(AppConfig.standard.mobile.doubleTapWait == 0.3 && wait("0.5") == 0.5 && wait("0") == 0.1 && wait("9") == 2)
    }

    @Test func whereASavedTabsAddressGoes() {
        func opens(_ s: String) -> Bool { AppConfig(yaml: "mobile: {address_on_saved_tab: \(s)}").mobile.savedAddressOpensTab }
        #expect(AppConfig.standard.mobile.savedAddressOpensTab && opens("new_tab") && !opens("this_tab") && opens("elsewhere"))
    }

    @Test func whatCanBeShared() {
        for a in ["https://example.com/a?b=c", "http://8.8.8.8/", "https://xn--bcher-kva.example/"] { #expect(Routing.shareable(a) != nil, "\(a)") }
        for a in ["about:blank", "file:///a", "http://localhost:3000", "http://mac.local/", "http://nas/", "http://192.168.1.4/", "http://127.0.0.1:80/",
                  "http://172.20.0.1/", "http://[::1]/", "https://me:secret@example.com/"] { #expect(Routing.shareable(a) == nil, "\(a)") }
    }
}
