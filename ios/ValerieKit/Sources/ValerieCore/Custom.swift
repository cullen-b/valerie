import CryptoKit
import Foundation

/// One thing that a button of yours does (`do` in `mobile.buttons`).
public enum ButtonStep: Sendable, Equatable {
    public enum Place: String, Sendable { case newTab = "new_tab", thisTab = "this_tab", background }
    case command(Shortcut.Command), open(String, Place), space(String), copy(String), script(String)

    init?(_ y: YAMLValue) {
        if let name = y.string {
            guard let c = Shortcut.Command(named: name) else { return nil }
            self = .command(c)
        } else if let to = y["open"].string { self = .open(to, y["in"].string.flatMap(Place.init) ?? .newTab)
        } else if let name = y["space"].string { self = .space(name)
        } else if let text = y["copy"].string { self = .copy(text)
        } else if let js = y["script"].string { self = .script(js)
        } else { return nil }
    }
}

public struct CustomButton: Sendable, Equatable, Identifiable {
    public enum Place: String, Sendable { case bar, menu, start }
    public var name: String
    public var icon: String
    public var places: Set<Place>
    public var steps: [ButtonStep]
    public var id: String { name }

    init?(_ y: YAMLValue) {
        guard let name = y["name"].string, !name.isEmpty else { return nil }
        let steps = (y["do"].list ?? [y["do"]]).map(ButtonStep.init)
        // Half of what a button should do is worse than no button.
        guard !steps.isEmpty, !steps.contains(nil) else {
            Log.line("config", "a button does something this version doesn't know")
            return nil
        }
        (self.name, icon, self.steps) = (name, y["icon"].string ?? "", steps.compactMap(\.self))
        places = Set((y["in"].strings ?? y["in"].string.map { [$0] } ?? []).compactMap(Place.init))
    }

    init(name: String, steps: [ButtonStep]) { (self.name, icon, places, self.steps) = (name, "", [], steps) }

    /// `{url}`, `{title}` and `{site}` of the page. Behind a `?` they're written so that they stay one value.
    public static func fill(_ text: String, url: String, title: String, address: Bool) -> String {
        var out = "", rest = Substring(text)
        while let open = rest.firstIndex(of: "{"), let close = rest[open...].firstIndex(of: "}") {
            out += rest[..<open]
            let value: String? = switch rest[open...close] {
            case "{url}": url
            case "{title}": title
            case "{site}": Routing.site(url)
            default: nil
            }
            guard let value else {
                out.append("{")
                rest = rest[rest.index(after: open)...]
                continue
            }
            out += address && (out.contains("?") || rest[open...close] != "{url}") ? Routing.formEncode(value) : value
            rest = rest[rest.index(after: close)...]
        }
        return out + rest
    }
}

public enum PhoneGesture: String, CaseIterable, Sendable { case shake, threeFingerTap = "three_finger_tap", threeFingerSwipeUp = "three_finger_swipe_up", threeFingerSwipeDown = "three_finger_swipe_down" }

public struct CustomWidget: Sendable, Equatable {
    public struct Link: Sendable, Equatable { public var name, url: String }
    public enum Content: Sendable, Equatable { case text(String), links([Link]), html(String, height: Double) }
    public var name: String
    public var content: Content

    init?(_ y: YAMLValue) {
        name = y["name"].string ?? ""
        if let t = y["text"].string { content = .text(t)
        } else if let l = y["links"].list {
            content = .links(l.compactMap { i in i["url"].string.map { Link(name: i["name"].string ?? $0, url: $0) } })
        } else if let h = y["html"].string { content = .html(h, height: min(600, max(40, y["height"].double ?? 160)))
        } else { return nil }
    }

    /// `{weekday}`, `{date}`, `{time}` and `{days_until:2027-06-01}` as they are now.
    public static func fill(_ text: String, now: Date = .now, calendar: Calendar = .current, locale: Locale = .current) -> String {
        var style = Date.FormatStyle(locale: locale, calendar: calendar)
        style.timeZone = calendar.timeZone
        var out = text.replacingOccurrences(of: "{weekday}", with: now.formatted(style.weekday(.wide)))
            .replacingOccurrences(of: "{date}", with: now.formatted(style.day().month(.wide)))
            .replacingOccurrences(of: "{time}", with: now.formatted(style.hour().minute()))
        while let r = out.range(of: #"\{days_until:\d{4}-\d{2}-\d{2}\}"#, options: .regularExpression) {
            let n = out[r].dropFirst("{days_until:".count).dropLast().split(separator: "-").compactMap { Int($0) }
            let day = calendar.date(from: DateComponents(year: n[0], month: n[1], day: n[2]))
            let days = day.flatMap { calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: $0).day }
            out.replaceSubrange(r, with: days.map(String.init) ?? "?")
        }
        return out
    }
}

public struct CustomScript: Sendable, Equatable {
    public var name, css, js: String
    public var sites: [String]

    init?(_ y: YAMLValue) {
        guard let name = y["name"].string, y["enabled"].bool != false, let sites = y["sites"].strings, !sites.isEmpty else { return nil }
        (self.name, self.sites, css, js) = (name, sites.map { $0.lowercased() }, y["css"].string ?? "", y["js"].string ?? "")
        if css.isEmpty, js.isEmpty { return nil }
    }

    public func covers(_ host: String) -> Bool { sites.contains { $0 == "*" || host == $0 || host.hasSuffix("." + $0) } }

    /// Marks the scripts that come from here among a page's others.
    public static let mark = "/* valerie-custom */"

    /// What goes into every page: each part looks at the site itself first. A mistake in the JavaScript doesn't take the CSS along.
    public var sources: [(code: String, atStart: Bool)] {
        func quoted(_ v: some Encodable) -> String { (try? JSONEncoder().encode(v)).map { String(decoding: $0, as: UTF8.self) } ?? "null" }
        let here = "const host = location.hostname.toLowerCase(); if (!\(quoted(sites)).some(s => s === '*' || host === s || host.endsWith('.' + s))) return;"
        var out: [(String, Bool)] = []
        if !css.isEmpty {
            out.append(("""
            \(Self.mark)(() => { \(here)
              const css = \(quoted(css));
              const put = () => {
                try {
                  const sheet = new CSSStyleSheet();
                  sheet.replaceSync(css);
                  document.adoptedStyleSheets = [...document.adoptedStyleSheets, sheet];
                } catch {
                  const s = document.createElement('style');
                  s.textContent = css;
                  (document.head ?? document.documentElement).append(s);
                }
              };
              put();
            })();
            """, true))
        }
        if !js.isEmpty { out.append(("\(Self.mark)(async () => { \(here)\n\(js)\n})().catch(e => console.error('Valerie script', \(quoted(name)), e));", false)) }
        return out
    }
}

/// Code from the settings that runs only after you allowed it on this phone: the settings file isn't encrypted in the sync repo.
public struct CustomCode: Sendable, Equatable, Identifiable {
    public enum Kind: String, Sendable { case script, button, widget }
    public var kind: Kind
    public var name: String
    public var sites: [String]
    public var code: String
    /// Changes with every letter of the code and with where it runs.
    public var id: String {
        let all = [[kind.rawValue, code], sites].map { $0.map { "\($0.utf8.count):\($0)" }.joined() }.joined(separator: "|")
        return SHA256.hash(data: Data(all.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

extension CustomScript {
    public var asCode: CustomCode { CustomCode(kind: .script, name: name, sites: sites, code: [css, js].filter { !$0.isEmpty }.joined(separator: "\n\n/* JavaScript */\n")) }
}

extension CustomButton {
    public var asCode: CustomCode? {
        guard steps.contains(where: { if case .script = $0 { true } else { false } }) else { return nil }
        // The other steps count too: they decide which page the script runs on.
        let all = steps.map { if case .script(let s) = $0 { s } else { "// \($0)" } }
        return CustomCode(kind: .button, name: name, sites: ["*"], code: all.joined(separator: "\n\n"))
    }
}

extension CustomWidget {
    public var asCode: CustomCode? { if case .html(let h, _) = content { CustomCode(kind: .widget, name: name, sites: [], code: h) } else { nil } }
}

extension MobileConfig {
    /// Everything of yours with code in it, in the order of the settings.
    public var code: [CustomCode] { scripts.map(\.asCode) + buttons.compactMap(\.asCode) + widgets.compactMap(\.asCode) }

    /// What a gesture does: one of your buttons, or a command as if it were one.
    public func action(for g: PhoneGesture) -> CustomButton? {
        guard let does = gestures[g] else { return nil }
        return buttons.first { $0.name == does } ?? Shortcut.Command(named: does).map { CustomButton(name: does, steps: [.command($0)]) }
    }
}
