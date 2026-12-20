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
}
