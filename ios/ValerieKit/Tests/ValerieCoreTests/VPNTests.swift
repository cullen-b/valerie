import Foundation
import Testing
@testable import ValerieCore

struct VPNTests {
    private let work = VPNShortcuts(on: "Work VPN on", off: "Work VPN off")

    @Test func settings() {
        #expect(AppConfig.standard.vpn() == VPNConfig())
        let c = AppConfig(yaml: """
        spaces: [{name: Home}, {name: Work, settings: {mobile: {vpn: {shortcut_on: Work VPN on, shortcut_off: Work VPN off}}}}]
        mobile: {vpn: {shortcut_off_after: 5, tailscale: {connect: off, sites: [" nas.lan ", ""], stay_minutes: -3, name: phone, control_url: ftp://x}}}
        """)
        #expect(c.vpn(in: "Work").shortcuts == work && c.vpn(in: "Home").shortcuts == VPNShortcuts() && c.vpn(in: "Mobile").shortcuts == VPNShortcuts())
        let v = c.vpn()
        #expect(v.offAfter == 5 && v.connect == .off && v.sites == ["nas.lan"] && v.stayMinutes == 0 && v.name == "phone" && v.controlURL.isEmpty)
        #expect(AppConfig(yaml: "mobile: {vpn: {tailscale: {connect: sometimes}}}").vpn().connect == .links)
        var d = VPNDevice()
        #expect(d.shortcuts(in: "Work", c) == work)
        d.shortcuts["Work"] = VPNShortcuts()
        #expect(d.shortcuts(in: "Work", c) == VPNShortcuts())
    }

    /// Every step is where you are now: the shortcuts of that space, and whether a page is open.
    private func runs(_ steps: [(VPNShortcuts?, Bool)], when: VPNConfig.When = .open, tapped: VPNShortcuts? = nil) -> [String] {
        var s = VPNSwitch()
        if let tapped { s.turnedOn(tapped) }
        return steps.compactMap { want, page in
            defer { s.did(for: want, hasPage: page, when: when) }
            return s.next(for: want, hasPage: page, when: when)
        }
    }

    @Test func shortcutsRunOnce() {
        // Swiping past, then opening a page, another page, and leaving.
        #expect(runs([(nil, true), (work, false), (nil, true)]).isEmpty)
        #expect(runs([(work, false), (work, true), (work, true), (work, true), (nil, true), (nil, false)]) == ["Work VPN on", "Work VPN off"])
        // The start page of the space you're in keeps the VPN on.
        #expect(runs([(work, true), (work, false), (work, true)]) == ["Work VPN on"])
        // Two spaces with the same VPN are one; another VPN takes its place.
        let other = VPNShortcuts(on: "Lab on", off: "Lab off")
        #expect(runs([(work, true), (work, true), (other, true), (nil, true)]) == ["Work VPN on", "Lab on", "Lab off"])
        #expect(runs([(work, true), (other, false), (other, true)]) == ["Work VPN on", "Work VPN off", "Lab on"])
        // With only an "on", nothing turns it off, and it runs again the next time.
        let always = VPNShortcuts(on: "On")
        #expect(runs([(always, true), (nil, true), (always, true)]) == ["On", "On"])
        #expect(runs([(VPNShortcuts(on: "", off: "Off"), true), (nil, true)]).isEmpty)
    }

    @Test func theButtonTurnsItOn() {
        let c = AppConfig(yaml: "mobile: {vpn: {shortcut_when: open}}")
        #expect(AppConfig.standard.vpn().when == .button && c.vpn().when == .open)
        // Nothing runs by itself, and without the button there's nothing to turn off.
        #expect(runs([(work, false), (work, true), (nil, true), (work, true)], when: .button).isEmpty)
        // After the button it goes off once, when you leave.
        #expect(runs([(work, true), (work, false), (nil, true), (nil, true), (work, true)], when: .button, tapped: work) == ["Work VPN off"])
        // Another space's VPN doesn't come on in its place.
        #expect(runs([(work, true), (VPNShortcuts(on: "Lab on", off: "Lab off"), true), (nil, true)], when: .button, tapped: work) == ["Work VPN off"])
        #expect(runs([(nil, true)], when: .button, tapped: VPNShortcuts(on: "On")).isEmpty)
    }

    @Test func theListOfShortcuts() throws {
        let url = try #require(VPNSwitch.address(running: VPNSwitch.helper, key: "abc", listing: true))
        let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        func back(_ name: String, _ more: String = "", key: String = "abc") -> [String]? {
            items.first { $0.name == name }?.value.flatMap { URL(string: $0 + more) }.flatMap { VPNSwitch.names($0, key: key) }
        }
        #expect(back("x-success", "&result=Work%20VPN%20on%0AMake%20tea%20%26%20toast%0A") == ["Work VPN on", "Make tea & toast"])
        #expect(back("x-success") == [] && back("x-error", "&errorMessage=x") == [] && back("x-cancel") == [])
        #expect(back("x-success", key: "other") == nil && VPNSwitch.names(URL(string: "valerie-app://vpn/done?key=abc&result=x")!, key: "abc") == nil)
        #expect(VPNSwitch.list(["Tea", "work vpn on", "Alarm", "DLT VPN OFF", "Tea ", "", VPNSwitch.helper]) == ["DLT VPN OFF", "work vpn on", "Alarm", "Tea"])
        // What was kept before there was a list still opens.
        let old = try JSONSerialization.jsonObject(with: JSONEncoder().encode(VPNDevice())) as! [String: Any]
        #expect(old["names"] == nil)
        #expect(AppConfig.standard.vpn().listsShortcuts && !AppConfig(yaml: "mobile: {vpn: {shortcut_list: false}}").vpn().listsShortcuts)
        let mac = try JSONDecoder().decode(DeviceTabs.self, from: Data(#"{"device":"Mac","id":"a","updated":0,"spaces":[],"shortcuts":["Tea"]}"#.utf8))
        #expect(mac.shortcuts == ["Tea"])
    }

    @Test func theWayToAShortcutAndBack() throws {
        let url = try #require(VPNSwitch.address(running: "Work & play + 1", key: "abc"))
        let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(url.absoluteString.hasPrefix("shortcuts://x-callback-url/run-shortcut?") && !url.absoluteString.contains("+"))
        #expect(items.first { $0.name == "name" }?.value == "Work & play + 1")
        func back(_ name: String) -> Bool? { items.first { $0.name == name }?.value.flatMap(URL.init(string:)).flatMap { VPNSwitch.result($0, key: "abc") } }
        #expect(back("x-success") == true && back("x-error") == false && back("x-cancel") == false)
        #expect(VPNSwitch.result(URL(string: "valerie-app://vpn/done?key=other")!, key: "abc") == nil)
        #expect(VPNSwitch.result(URL(string: "https://vpn/done?key=abc")!, key: "abc") == nil)
        // What Shortcuts adds to it changes nothing.
        #expect(VPNSwitch.result(URL(string: "valerie-app://vpn/done?key=abc&result=x")!, key: "abc") == true)
    }

    @Test func whatBelongsToATailnet() {
        let none = TailnetPlaces()
        for h in ["desk.tail1234.ts.net", "DESK.Tail1234.ts.net.", "100.64.0.1", "100.127.255.254", "[fd7a:115c:a1e0::1]"] { #expect(none.holds(h, sites: []), "\(h)") }
        for h in ["", "example.com", "notts.net", "ts.net.example.com", "100.63.0.1", "100.128.0.1", "fd7a:115c:a1e1::1", "desk", "192.168.1.4", "login.tailscale.com"] { #expect(!none.holds(h, sites: []), "\(h)") }
        let own = TailnetPlaces(hosts: ["desk"], domains: ["corp.example"], routes: ["192.168.1.0/24", "0.0.0.0/0"])
        for h in ["desk", "a.corp.example", "corp.example", "192.168.1.4"] { #expect(own.holds(h, sites: []), "\(h)") }
        for h in ["desk.example.com", "badcorp.example", "192.168.2.4", "8.8.8.8"] { #expect(!own.holds(h, sites: []), "\(h)") }
        #expect(none.holds("a.nas.lan", sites: ["*.nas.lan"]) && none.holds("10.1.2.3", sites: ["10.0.0.0/8"]) && !none.holds("11.1.2.3", sites: ["10.0.0.0/8"]))
        #expect(own.proxied(sites: ["*.nas.lan", "10.0.0.0/8"], seen: ["192.168.1.4"]) == ["192.168.1.4", "corp.example", "desk", "nas.lan", "ts.net"])
    }
}
