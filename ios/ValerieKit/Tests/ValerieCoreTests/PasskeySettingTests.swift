import Testing
@testable import ValerieCore

struct PasskeySettingTests {
    @Test(arguments: [("", nil), ("auto", nil), ("on", true), ("off", false), ("'on'", true), ("'off'", false)] as [(String, Bool?)])
    func offerPasskeys(written: String, means: Bool?) {
        #expect(AppConfig(yaml: "passwords: {offer_passkeys: \(written)}").offerPasskeys == means)
    }

    @Test func passkeyNote() {
        #expect(AppConfig.standard.passkeyNote)
        #expect(!AppConfig(yaml: "passwords: {passkey_note: false}").passkeyNote)
    }
}
