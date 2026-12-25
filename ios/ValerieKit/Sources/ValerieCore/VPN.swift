import Foundation

/// The `mobile.vpn` settings.
public struct VPNConfig: Sendable, Equatable {
    /// When Valerie's own Tailscale connects: as you open one of its addresses, while Valerie is open, or by hand.
    public enum Connect: String, Codable, Sendable, CaseIterable { case links, open, off }
    /// When a space's shortcut turns its VPN on: with a button on a page that doesn't load, or as you open any page there.
    public enum When: String, Codable, Sendable, CaseIterable { case button, open }
    public var shortcuts = VPNShortcuts()
    public var when = When.button
    /// Seconds in another space before the shortcut that turns the VPN off runs.
    public var offAfter = 2.0
    /// Pick shortcuts from a list; false = type their names.
    public var listsShortcuts = true
    public var connect = Connect.links
    /// More addresses that go through it, such as those behind a subnet router.
    public var sites: [String] = []
    /// Minutes without a Tailscale page on screen before it disconnects; 0 = never.
    public var stayMinutes = 10.0
    public var name = ""
    public var controlURL = ""
    public init() {}
}

/// Two shortcuts of the Shortcuts app by name: one turns a VPN on, the other off.
public struct VPNShortcuts: Codable, Sendable, Equatable {
    public var on = ""
    public var off = ""
    public init(on: String = "", off: String = "") { (self.on, self.off) = (on, off) }
}

extension AppConfig {
    /// As it is in the space of that name: `settings` of a space can hold its own `mobile.vpn`.
    public func vpn(in space: String? = nil) -> VPNConfig {
        let y = (space.map(forSpace) ?? self).raw["mobile"]["vpn"], t = y["tailscale"]
        var v = VPNConfig()
        v.shortcuts = VPNShortcuts(on: y["shortcut_on"].string ?? "", off: y["shortcut_off"].string ?? "")
        v.when = y["shortcut_when"].string.flatMap(VPNConfig.When.init) ?? v.when
        v.offAfter = min(600, max(0, y["shortcut_off_after"].double ?? v.offAfter))
        v.listsShortcuts = y["shortcut_list"].bool ?? v.listsShortcuts
        // YAML reads a bare `off` as false.
        v.connect = t["connect"].bool == false ? .off : t["connect"].string.flatMap(VPNConfig.Connect.init) ?? v.connect
        v.sites = (t["sites"].strings ?? []).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        v.stayMinutes = min(1440, max(0, t["stay_minutes"].double ?? v.stayMinutes))
        v.name = t["name"].string ?? ""
        v.controlURL = t["control_url"].string.flatMap { $0.hasPrefix("http") ? $0 : nil } ?? ""
        return v
    }
}

/// Decides when a space's VPN shortcuts run. iOS shows the Shortcuts app for a moment each time, so they run as rarely as they can.
public struct VPNSwitch: Codable, Sendable, Equatable {
    /// The shortcuts whose "on" ran last, with no "off" since.
    public private(set) var current: VPNShortcuts?
    public init() {}

    /// Which shortcut to run in a space that has `want`: "on" waits until a page is open there, or with `.button` until you tap it.
    public func next(for want: VPNShortcuts?, hasPage: Bool, when: VPNConfig.When) -> String? {
        let want = want.flatMap { $0.on.isEmpty ? nil : $0 }
        guard want != current else { return nil }
        if let want, hasPage, when == .open { return want.on }
        return current.flatMap { $0.off.isEmpty || $0 == want ? nil : $0.off }
    }

    /// After `next`, whether or not there was something to run.
    public mutating func did(for want: VPNShortcuts?, hasPage: Bool, when: VPNConfig.When) {
        let want = want.flatMap { $0.on.isEmpty ? nil : $0 }
        guard want != current else { return }
        current = hasPage && when == .open ? want : nil
    }

    /// You tapped the button that turns it on; nil when its shortcut didn't finish.
    public mutating func turnedOn(_ s: VPNShortcuts?) { current = s }

    /// The address that runs a shortcut and comes back to Valerie. `key` tells our own way back from a website's link.
    /// `listing` is for Valerie's own shortcut, which answers with the names of all the others.
    public static func address(running name: String, key: String, listing: Bool = false) -> URL? {
        func back(_ how: String) -> String { "valerie-app://vpn/\(how)?key=\(key)" }
        var c = URLComponents()
        (c.scheme, c.host, c.path) = ("shortcuts", "x-callback-url", "/run-shortcut")
        c.queryItems = [URLQueryItem(name: "name", value: name), URLQueryItem(name: "x-success", value: back(listing ? "names" : "done")),
                        URLQueryItem(name: "x-cancel", value: back(listing ? "nonames" : "stopped")), URLQueryItem(name: "x-error", value: back(listing ? "nonames" : "failed"))]
        // A plus would arrive as a space.
        c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return c.url
    }

    /// The names Valerie's own shortcut answers with, one a line; none when it didn't run. nil when the address isn't its way back.
    public static func names(_ url: URL, key: String) -> [String]? {
        guard result(url, key: key) != nil, ["/names", "/nonames"].contains(url.path()) else { return nil }
        let text = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "result" }?.value
        return url.path() == "/names" ? text?.split(whereSeparator: \.isNewline).map(String.init) ?? [] : []
    }

    /// Everything to pick from: names with "VPN" first, then by the alphabet.
    public static func list(_ names: [String]) -> [String] {
        func vpn(_ s: String) -> Bool { s.localizedCaseInsensitiveContains("vpn") }
        let all = Set(names.map { $0.trimmingCharacters(in: .whitespaces) }).subtracting(["", helper])
        return all.sorted { vpn($0) == vpn($1) ? $0.localizedStandardCompare($1) == .orderedAscending : vpn($0) }
    }

    /// Valerie's own shortcut (`scripts/make-shortcut.sh`): its file has this name, and so does it once it's added.
    public static let helper = "Send Shortcuts to Valerie"

    /// How it went, from that way back; nil when the address isn't ours.
    public static func result(_ url: URL, key: String) -> Bool? {
        guard url.scheme == "valerie-app", url.host() == "vpn", let c = URLComponents(url: url, resolvingAgainstBaseURL: false),
              c.queryItems?.first(where: { $0.name == "key" })?.value == key else { return nil }
        return url.path() == "/done"
    }
}

/// What Tailscale inside Valerie says about itself (`State` in ios/vpn/vpn.go).
public struct TailnetState: Codable, Sendable, Equatable {
    public var state = "Stopped"
    public var login = ""
    public var name = ""
    public var tailnet = ""
    public var hosts: [String] = []
    public var domains: [String] = []
    public var routes: [String] = []
    public var error = ""
    public init() {}
}

/// Which addresses belong to your tailnet.
public struct TailnetPlaces: Codable, Sendable, Equatable {
    public var hosts: [String] = []
    public var domains: [String] = []
    public var routes: [String] = []
    public init(hosts: [String] = [], domains: [String] = [], routes: [String] = []) { (self.hosts, self.domains, self.routes) = (hosts, domains, routes) }

    /// Tailscale's own addresses, on any tailnet: names under ts.net, 100.64.0.0/10 and its IPv6 range.
    public static func isTailscale(_ host: String) -> Bool {
        host == "ts.net" || host.hasSuffix(".ts.net") || inside("100.64.0.0/10", host) || inside("fd7a:115c:a1e0::/48", host)
    }

    public func holds(_ host: String, sites: [String]) -> Bool {
        let h = Self.plain(host)
        guard !h.isEmpty else { return false }
        return Self.isTailscale(h) || hosts.contains(h) || (domains + sites.map(Self.domain)).contains { !$0.isEmpty && (h == $0 || h.hasSuffix("." + $0)) }
            || (routes + sites).contains { Self.inside($0, h) }
    }

    /// The names and addresses that WebKit sends through the proxy: each covers what's under it. WebKit knows no ranges, so
    /// `seen` holds the addresses in one that you've been to.
    public func proxied(sites: [String], seen: Set<String>) -> [String] {
        var out = Set(hosts + domains + ["ts.net"]).union(seen)
        out.formUnion(sites.map(Self.domain).filter { !$0.isEmpty && !$0.contains("/") })
        return out.sorted()
    }

    /// In lower case, without the brackets of an IPv6 address and the dot at the end of a full name.
    public static func plain(_ host: String) -> String {
        var h = host.lowercased()
        if h.hasPrefix("["), h.hasSuffix("]") { h = String(h.dropFirst().dropLast()) }
        if h.hasSuffix(".") { h.removeLast() }
        return h
    }

    private static func domain(_ site: String) -> String {
        let s = plain(site)
        return s.hasPrefix("*.") ? String(s.dropFirst(2)) : s
    }

    private static func bytes(_ s: String) -> [UInt8]? {
        var four = in_addr(), six = in6_addr()
        if inet_pton(AF_INET, s, &four) == 1 { return withUnsafeBytes(of: four) { Array($0) } }
        return inet_pton(AF_INET6, s, &six) == 1 ? withUnsafeBytes(of: six) { Array($0) } : nil
    }

    /// Whether an address is in a range such as 192.168.1.0/24.
    static func inside(_ range: String, _ host: String) -> Bool {
        let parts = range.split(separator: "/")
        guard parts.count == 2, let bits = Int(parts[1]), bits > 0, let net = bytes(String(parts[0])), let a = bytes(host), a.count == net.count, bits <= net.count * 8 else { return false }
        return (0..<bits).allSatisfy { (net[$0 / 8] ^ a[$0 / 8]) & (0x80 >> UInt8($0 % 8)) == 0 }
    }
}

/// What this device keeps about VPNs. Tailscale's keys aren't here but in the keychain.
public struct VPNDevice: Codable, Sendable, Equatable {
    /// You signed in to Tailscale on this device.
    public var signedIn = false
    /// Your choice here; nil = as the settings say.
    public var connect: VPNConfig.Connect?
    public var when: VPNConfig.When?
    /// Shortcuts you picked here, by space; they go before the ones in the settings.
    public var shortcuts: [String: VPNShortcuts] = [:]
    public var places = TailnetPlaces()
    public var switched = VPNSwitch()
    /// The names that Valerie's own shortcut last sent from this device.
    public var names: [String]?
    public init() {}

    public func shortcuts(in space: String, _ config: AppConfig) -> VPNShortcuts { shortcuts[space] ?? config.vpn(in: space).shortcuts }
}
