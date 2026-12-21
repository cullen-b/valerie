import XCTest

/// How the sidebar next to an open iPhone Duo's controls slides, with a long page and many tabs: a film of each slide, and what the app laid out
/// meanwhile, as SLIDE lines in the log.
@MainActor final class SlideTests: Walk {
    private let log = FileManager.default.temporaryDirectory.appending(path: "slides")
    private let long = "data:text/html," + ("<meta name=viewport content='width=device-width'><body style='font:17px system-ui;margin:0;padding:16px;background:#fff'><h1>A long page</h1>"
        + (1...400).map { "<p>\($0). The words on this page break in other places when it gets wider or narrower, so you see each new layout.</p>" }.joined()).addingPercentEncoding(withAllowedCharacters: .alphanumerics)!

    private func slide(_ name: String, shown: Bool, _ move: () -> Void) throws -> [(Int, String)] {
        try? FileManager.default.removeItem(at: log)
        film(name)
        move()
        until("\(name): the sidebar is \(sidebarShown ? "out" : "away")") { self.sidebarShown == shown }
        settle(1.5)
        cut(name)
        let lines = try String(contentsOf: log, encoding: .utf8).split(separator: "\n").map { l in
            let p = l.split(separator: " ", maxSplits: 1)
            return (Int(p[0]) ?? 0, String(p[1]))
        }
        for l in lines { print("SLIDE \(name) \(l.0) \(l.1)") }
        return lines
    }

    /// Moving is all that happens while it slides: the page, the list and the controls are worked out at its start and its end, however long it takes.
    private func calm(_ name: String, _ lines: [(Int, String)]) {
        let slide = lines.prefix { $0.1 != "rests" }.map { String($0.1.split(separator: " ")[0]) }
        for (part, most) in [("stage", 6), ("page", 5), ("sidebar", 5), ("controls", 5), ("lists", 4), ("web", 1)] {
            check(slide.count { $0 == part } <= most, "\(name): \(part) was worked out \(slide.count { $0 == part }) times")
        }
    }

    func testSidebarSlides() throws {
        guard let device = env["DEVICE"], device.hasPrefix("open") || device.hasPrefix("pad") else { throw XCTSkip("only where there is a sidebar") }
        let duo = device.hasPrefix("open")
        more["VALERIE_SLIDES"] = log.path
        for (name, settings) in [("plain", ""), ("glass", "liquid_glass: true\n")] {
            try launch("slides-" + name, synced: false, open: [long] + (1...30).map { "https://site\($0).example.com/" }, settings: settings + (duo ? "" : "mobile: {sidebar: shown, sidebar_side: left}\n"))
            stand(wide: true)
            wait(app.webViews.staticTexts["A long page"], 40)
            settle(3)
            if sidebarShown { calm("", try slide(name + "-first-close", shown: false) { toggle.tap() }) }
            calm(name, try slide(name + "-open-button", shown: true) { toggle.tap() })
            calm(name, try slide(name + "-close-button", shown: false) { toggle.tap() })
            guard duo else { continue }
            let y = window.height * 0.6
            calm(name, try slide(name + "-open-swipe", shown: true) { drag(point(window.width - 92, y), point(window.width - 250, y), speed: 500, hold: 0) })
            let edge = app.webViews.firstMatch.frame.maxX - 4
            calm(name, try slide(name + "-close-swipe", shown: false) { drag(point(edge, y), point(edge + 150, y), speed: 500, hold: 0) })
        }
    }

    private var window: CGRect { app.windows.firstMatch.frame }
}
