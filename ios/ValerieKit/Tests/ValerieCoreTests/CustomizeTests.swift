import Foundation
import Testing
@testable import ValerieCore

struct CustomizeTests {
    private func mac(_ answers: [Answer]) -> [DeviceTabs] {
        var d = DeviceTabs(device: "Mac", id: "m", updated: 1, spaces: [])
        d.answers = answers
        return [d]
    }

    @Test func aRequestFromSendingToUndone() {
        var a = Asks()
        let ask = a.add("  smaller bar\n", about: "the bar", now: 1000)
        #expect(ask.text == "smaller bar" && a.outgoing(now: 1001) == [ask])
        #expect(a.state(a.entries[0], now: 1001) == .sending && a.lookAgain(now: 1001) == 5)
        a.uploaded([ask])
        #expect(a.state(a.entries[0], now: 1002) == .waiting(long: false) && a.state(a.entries[0], now: 1300) == .waiting(long: true))
        #expect(a.heard(mac([Answer(id: ask.id, at: 1003, state: "claimed")])).isEmpty)
        #expect(a.state(a.entries[0]) == .working && a.outgoing(now: 1004) == [ask])
        // Another computer's older claim doesn't hide the answer.
        let done = Answer(id: ask.id, at: 1005, state: "done", text: "Smaller.", undo: true)
        #expect(a.heard(mac([done]) + mac([Answer(id: ask.id, at: 1009, state: "claimed")])).map(\.answer) == [done])
        #expect(a.outgoing(now: 1006).isEmpty && a.lookAgain(now: 1006) == nil)
        #expect(a.heard(mac([done])).isEmpty, "it's news once")
        #expect(a.heard(mac([Answer(id: ask.id, at: 1010, state: "claimed")])).isEmpty && a.state(a.entries[0]) == .done)

        a.undo(ask.id, now: 1010)
        a.undo(ask.id, now: 1011)
        #expect(a.outgoing(now: 1012).map(\.undo) == [ask.id] && a.shown.count == 1 && a.undoing(ask.id) != nil)
        var was = done
        was.undo = false
        #expect(a.heard(mac([was, Answer(id: a.entries[1].id, at: 1013, state: "done", text: "Changed back.")])).count == 1)
        #expect(a.undoing(ask.id) == nil && a.shown[0].answer?.undo == false)
    }

    @Test func calledOff() {
        var a = Asks()
        let ask = a.add("x", now: 1000)
        a.cancel(ask.id)
        #expect(a.state(a.entries[0]) == .cancelled && a.lookAgain(now: 1001) == nil)
        #expect(a.outgoing(now: 1001).first?.cancelled == true, "a computer that's on it has to hear of it")
        #expect(a.outgoing(now: 1000 + 25 * 3600).isEmpty)
        _ = a.heard(mac([Answer(id: ask.id, at: 1002, state: "done", undo: true)]) + mac([Answer(id: ask.id, at: 1005, state: "failed")]))
        #expect(a.state(a.entries[0]) == .done && a.shown[0].answer?.undo == true, "it was too late")
        let b = a.add("y", now: 1000)
        #expect(a.outgoing(now: 1000 + 8 * 24 * 3600).isEmpty && a.entries.last?.id == b.id)
    }

    /// Where the repo is encrypted, a readable file can be anybody's: nothing in it asks or answers.
    @Test func plainFilesDoNotAnswer() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        var fake = mac([Answer(id: "a", at: 1, state: "done")])[0]
        fake.asks = [Ask(at: 1, text: "x")]
        try JSONEncoder().encode(fake).write(to: folder.appending(path: "devices/m.json"))
        let engine = SyncEngine(backend: FolderSyncBackend(folder: folder), secrets: MemorySecrets(), deviceID: "me")
        #expect(try await engine.read().devices.first?.answers?.count == 1)
        try FileManager.default.copyItem(at: fixture("rust-key.json"), to: folder.appending(path: "sync-key.json"))
        let d = try await engine.read().devices.first
        #expect(d != nil && d?.answers == nil && d?.asks == nil)
    }

    @Test func readsButtonsGesturesWidgetsAndScripts() {
        let m = AppConfig(yaml: """
        mobile:
          customize: { hold_menu: false }
          buttons:
            - { name: Archive, icon: archivebox, in: [bar, start], do: { open: "https://archive.ph/{url}" } }
            - { name: Morning, in: menu, do: [{ open: a.com, in: background }, { space: Work }, scroll_top] }
            - { name: Wrong, do: fly }
            - { name: Dark, do: { script: "dark()" } }
          gestures: { shake: Archive, three_finger_tap: reload, three_finger_swipe_up: off, three_finger_swipe_down: Nothing }
          widgets: [{ name: Trip, text: "{days_until:2027-06-01} days" }, { links: [{ name: A, url: a.com }] }, { html: "<b>x</b>", height: 9000 }, { name: Empty }]
          scripts:
            - { name: Calm, sites: [Reddit.com], css: "a {}" }
            - { name: Off, sites: ["*"], js: "x()", enabled: false }
        """).mobile
        #expect(m.customizes && !m.customizeInMenus)
        #expect(m.buttons.map(\.name) == ["Archive", "Morning", "Dark"] && m.buttons[0].places == [.bar, .start])
        #expect(m.buttons[1].steps == [.open("a.com", .background), .space("Work"), .command(.scrollTop)] && m.buttons[1].places == [.menu])
        #expect(m.action(for: .shake) == m.buttons[0] && m.action(for: .threeFingerTap)?.steps == [.command(.reload)])
        #expect(m.action(for: .threeFingerSwipeUp) == nil && m.action(for: .threeFingerSwipeDown) == nil)
        #expect(m.widgets.count == 3 && m.widgets[2].content == .html("<b>x</b>", height: 600))
        #expect(m.scripts.map(\.name) == ["Calm"] && m.scripts[0].covers("old.reddit.com") && !m.scripts[0].covers("notreddit.com"))
        #expect(m.code.map(\.kind) == [.script, .button, .widget])
        var other = m.scripts[0]
        other.sites = ["*"]
        #expect(other.asCode.id != m.scripts[0].asCode.id, "more sites need another OK")
        #expect(AppConfig.standard.mobile.customizes && AppConfig.standard.mobile.gestures == [.shake: "submit_issue"])
    }

    @Test func fillsInThePageAndTheDay() {
        let u = "https://www.a.com/x?y=1&z=2"
        #expect(CustomButton.fill("https://archive.ph/{url}", url: u, title: "T", address: true) == "https://archive.ph/" + u)
        #expect(CustomButton.fill("https://t.com/?u={url}&t={title}", url: u, title: "a & b", address: true) == "https://t.com/?u=\(Routing.formEncode(u))&t=\(Routing.formEncode("a & b"))")
        #expect(CustomButton.fill("{title} ({site}) {other}", url: u, title: "{url}", address: false) == "{url} (a.com) {other}")
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Chicago")!
        let now = c.date(from: DateComponents(year: 2026, month: 12, day: 22, hour: 23))!
        #expect(CustomWidget.fill("{weekday}: {days_until:2026-12-25}, {days_until:2026-99-99x}", now: now, calendar: c, locale: Locale(identifier: "en_US")) == "Tuesday: 3, {days_until:2026-99-99x}")
    }

    @Test func aScriptChecksTheSiteItself() {
        let s = AppConfig(yaml: "mobile: {scripts: [{name: \"a'b\", sites: [a.com], css: \"p { content: '</style>' }\", js: \"go() // end\"}]}").mobile.scripts[0].sources
        #expect(s.count == 2 && s.allSatisfy { $0.code.hasPrefix(CustomScript.mark) && $0.code.contains("[\"a.com\"]") })
        #expect(s[1].code.contains("go() // end\n}"), "a comment at the end can't swallow the rest")
    }
}
