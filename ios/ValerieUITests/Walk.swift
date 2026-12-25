import XCTest

/// What every walk through the app needs: launching it with its own data, finding things, and keeping screenshots.
///
///     TEST_RUNNER_SHOTS=<folder> TEST_RUNNER_SYNC=<demo sync folder> xcodebuild test …
///
/// Without SYNC, the tests that need another device's tabs are skipped.
@MainActor class Walk: XCTestCase {
    var app: XCUIApplication!
    let env = ProcessInfo.processInfo.environment
    /// Settings for a Mobile space with tiles: a new phone has none.
    let withTiles = "mobile: {space: {sites: [https://mail.google.com, https://calendar.google.com, https://maps.google.com, https://www.youtube.com, https://www.reddit.com, https://en.wikipedia.org]}}"
    /// What else the app gets at launch.
    var more: [String: String] = [:]

    override func setUp() async throws {
        continueAfterFailure = false
        for f in phoneFiles { try? FileManager.default.removeItem(at: f) }
    }

    /// Through the first setup's steps, taking the shortest way past each, until `there` or until what comes next is a question of its own.
    func setUp(until there: XCUIElement? = nil, file: StaticString = #filePath, line: UInt = #line) {
        let clean = app.buttons["clean-up"], skip = app.buttons["setup-skip"], next = app.buttons["setup-next"]
        until("the setup never came", 40, file: file, line: line) { clean.exists || skip.exists || next.exists || there?.exists == true }
        for _ in 0..<12 {
            // One step fades out while the next one comes.
            settle(0.8)
            if there?.exists == true { return }
            guard let b = [clean, skip, next].first(where: \.exists) else { break }
            if b.isHittable { b.tap() } else { app.swipeUp() }
        }
        if let there { wait(there, file: file, line: line) }
    }

    /// From any step of the first setup to the tour, or into the app.
    func startWithoutSync(file: StaticString = #filePath, line: UInt = #line) { setUp(file: file, line: line) }

    /// What phones wrote to the demo sync folder (its computer's file starts with 0123).
    var phoneFiles: [URL] {
        let folder = (ownSync ?? env["SYNC"]).map { URL(filePath: $0).appending(path: "devices") }
        return folder.flatMap { try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil) }?.filter { !$0.lastPathComponent.hasPrefix("0123456789ab") } ?? []
    }

    /// The folder this test syncs with, when it isn't the demo folder that all tests share.
    private var ownSync: String?

    func launch(_ profile: String, fresh: Bool = true, welcomed: Bool = true, synced: Bool = true, open: [String] = [], undoStays: Int? = nil, space: String? = "Personal", settings: String? = nil, atTheSide: Bool = false, arguments: [String] = [], mobile: String? = nil, demo: ((inout [String: Any]) -> Void)? = nil) throws {
        app = XCUIApplication()
        app.launchEnvironment["VALERIE_PROFILE"] = profile
        if fresh { app.launchEnvironment["VALERIE_FRESH"] = "1" }
        if welcomed { app.launchEnvironment["VALERIE_WELCOMED"] = "1" }
        if !open.isEmpty { app.launchEnvironment["VALERIE_OPEN"] = open.joined(separator: " ") }
        app.launchEnvironment["VALERIE_SPACE"] = space
        // The sidebar, and the controls in an iPhone Duo's strip: off unless somebody turns them on.
        var settings = settings
        if atTheSide {
            let on = "mobile: {sidebar: shown, bar: {position: auto}, unfolded_sideways: as_upright"
            func added(_ own: String) -> String { own.contains("mobile: {") ? own.replacingOccurrences(of: "mobile: {", with: on + ", ") : own + "\n" + on + "}\n" }
            if synced, let demo = env["SYNC"] {
                // Settings that sync win over the phone's own, so these go into a copy of the demo folder.
                let copy = FileManager.default.temporaryDirectory.appending(path: "side-" + profile), config = copy.appending(path: "config.yaml")
                if fresh || !FileManager.default.fileExists(atPath: copy.path) {
                    try? FileManager.default.removeItem(at: copy)
                    try FileManager.default.copyItem(at: URL(filePath: demo), to: copy)
                    try Data(added(String(contentsOf: config, encoding: .utf8)).utf8).write(to: config)
                }
                ownSync = copy.path
            } else {
                settings = added(settings ?? "")
            }
        } else if fresh { ownSync = nil }
        // Other saved tabs than the demo's, and `mobile` settings on top of its own, in a copy of its folder.
        if demo != nil || mobile != nil, synced, let base = ownSync ?? env["SYNC"] {
            let copy = FileManager.default.temporaryDirectory.appending(path: "own-" + profile), file = copy.appending(path: "devices/0123456789ab.json")
            if base != copy.path {
                try? FileManager.default.removeItem(at: copy)
                try FileManager.default.copyItem(at: URL(filePath: base), to: copy)
            }
            if let mobile {
                let config = copy.appending(path: "config.yaml"), text = try String(contentsOf: config, encoding: .utf8)
                try Data((text.contains("mobile: {") ? text.replacingOccurrences(of: "mobile: {", with: "mobile: {\(mobile), ") : text + "\nmobile: {\(mobile)}\n").utf8).write(to: config)
            }
            var json = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! [String: Any]
            demo?(&json)
            try JSONSerialization.data(withJSONObject: json).write(to: file)
            ownSync = copy.path
        }
        app.launchEnvironment["VALERIE_SETTINGS"] = settings
        app.launchEnvironment.merge(more) { $1 }
        if let undoStays { app.launchEnvironment["VALERIE_UNDO_STAYS"] = String(undoStays) }
        if synced {
            guard let folder = ownSync ?? env["SYNC"] else { throw XCTSkip("no demo sync folder") }
            app.launchEnvironment["VALERIE_SYNC_FOLDER"] = folder
        }
        // A list that can never agree with itself on its sizes crashes here instead of hanging.
        app.launchArguments = ["-UICollectionViewFeedbackLoopDebuggingThreshold", "60"] + arguments
        app.launch()
        if atTheSide { stand(wide: true) }
    }

    /// A closed iPhone Duo's screenshots are black in here. With TEST_RUNNER_SNAP=<folder>, each stop leaves a `<name>.ask` file
    /// there instead and waits until whoever runs the tests has taken the picture (`simctl io … screenshot`) and moved it away.
    func shot(_ name: String) {
        if let folder = env["SNAP"] {
            let ask = URL(filePath: folder).appending(path: (env["DEVICE"].map { $0 + "-" } ?? "") + name + ".ask")
            try? Data().write(to: ask)
            for _ in 0..<80 where FileManager.default.fileExists(atPath: ask.path) { Thread.sleep(forTimeInterval: 0.1) }
            return
        }
        // An open iPhone Duo has two screens, and the outer one is dark.
        let s = XCUIScreen.screens.map { $0.screenshot() }.max { $0.image.size.width * $0.image.size.height < $1.image.size.width * $1.image.size.height }!
        let a = XCTAttachment(screenshot: s)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        if let folder = env["SHOTS"] { try? s.pngRepresentation.write(to: URL(filePath: folder).appending(path: (env["DEVICE"].map { $0 + "-" } ?? "") + name + ".png")) }
    }

    /// The same, about three seconds from now: in the middle of a drag, which XCTest waits for. Only with TEST_RUNNER_SNAP.
    func shotSoon(_ name: String) {
        guard let folder = env["SNAP"] else { return }
        try? Data().write(to: URL(filePath: folder).appending(path: (env["DEVICE"].map { $0 + "-" } ?? "") + name + ".later"))
    }

    /// Films the screen until `cut`, frame by frame. Only with TEST_RUNNER_SNAP.
    func film(_ name: String) { ask(name + ".film") }
    func cut(_ name: String) { ask(name + ".cut") }
    private func ask(_ file: String) {
        guard let folder = env["SNAP"] else { return }
        let ask = URL(filePath: folder).appending(path: (env["DEVICE"].map { $0 + "-" } ?? "") + file)
        try? Data().write(to: ask)
        for _ in 0..<100 where FileManager.default.fileExists(atPath: ask.path) { Thread.sleep(forTimeInterval: 0.1) }
    }

    /// XCTest can't turn an open iPhone Duo. With TEST_RUNNER_SNAP, whoever runs the tests does it, and moves the `<pose>.turn` file away.
    func turn(_ pose: String) {
        guard let folder = env["SNAP"] else { return }
        let ask = URL(filePath: folder).appending(path: pose + ".turn")
        try? Data().write(to: ask)
        for _ in 0..<80 where FileManager.default.fileExists(atPath: ask.path) { Thread.sleep(forTimeInterval: 0.1) }
        // The window's size can come later than the picture.
        for _ in 0..<20 where env["DEVICE"]?.hasPrefix("closed") == true || env["DEVICE"]?.hasPrefix("open") == true {
            let s = app.windows.firstMatch.frame
            let sideways = (pose == "portrait") == (env["DEVICE"]?.hasPrefix("open") == true)
            if (s.width > s.height) == sideways { break }
            settle(0.3)
        }
        settle(2.5)
    }

    /// An open iPhone Duo starts sideways, where its list shows only a few tabs. That's its "portrait": as when it's closed and upright.
    func stand(wide: Bool) {
        guard env["DEVICE"]?.hasPrefix("open") == true else { return }
        let s = app.windows.firstMatch.frame
        if (s.width > s.height) != wide { turn(wide ? "portrait" : "landscape-left") }
    }

    func wait(_ e: XCUIElement, _ seconds: Double = 20, file: StaticString = #filePath, line: UInt = #line) {
        if !e.waitForExistence(timeout: seconds) {
            shot("failed-" + (name.split(separator: " ").last.map { String($0.dropLast()) } ?? ""))
            XCTFail("\(e) never showed up", file: file, line: line)
        }
    }

    func until(_ what: String, _ seconds: Double = 6, file: StaticString = #filePath, line: UInt = #line, _ ok: () -> Bool) {
        let end = Date(timeIntervalSinceNow: seconds)
        while !ok() {
            if Date() > end {
                shot("failed-" + (name.split(separator: " ").last.map { String($0.dropLast()) } ?? ""))
                return XCTFail(what, file: file, line: line)
            }
            Thread.sleep(forTimeInterval: 0.15)
        }
    }

    /// The app's own last log lines about something. Every app's folder on this simulator is beside the test's.
    func logged(_ area: String) -> String {
        let all = URL(filePath: NSHomeDirectory()).deletingLastPathComponent(), files = FileManager.default
        return ((try? files.contentsOfDirectory(at: all, includingPropertiesForKeys: nil)) ?? [])
            .flatMap { (try? files.contentsOfDirectory(at: $0.appending(path: "Library/Application Support/logs"), includingPropertiesForKeys: nil)) ?? [] }
            .compactMap { try? String(contentsOf: $0, encoding: .utf8) }.joined().split(separator: "\n").filter { $0.contains("[\(area)]") }.suffix(25).joined(separator: "\n")
    }

    func check(_ ok: Bool, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        if !ok { shot("failed-" + (name.split(separator: " ").last.map { String($0.dropLast()) } ?? "")) }
        XCTAssertTrue(ok, what, file: file, line: line)
    }

    func settle(_ seconds: Double = 1.2) { Thread.sleep(forTimeInterval: seconds) }

    /// There's room for the sidebar, shown or not.
    var wide: Bool { toggle.exists }
    var toggle: XCUIElement { app.buttons["sidebar-button"] }
    var sidebarShown: Bool { toggle.exists && toggle.label == "Hide sidebar" }
    var bar: XCUIElement { app.otherElements["bar"] }
    var sheetOpen: Bool { app.buttons["close-tabs"].exists }

    func openTabs() {
        if sidebarShown || sheetOpen { return }
        // The first setup ends in the search field.
        if app.buttons["close-search"].exists { app.buttons["close-search"].tap(); settle() }
        if toggle.exists {
            toggle.tap()
            until("the sidebar didn’t come") { self.sidebarShown }
            return settle()
        }
        wait(app.buttons["tabs"])
        app.buttons["tabs"].tap()
        until("the tabs didn’t open") { self.sheetOpen }
        settle(0.5)
    }

    /// The system's menus have a Settings of their own, which is nowhere on the screen.
    func openAllSettings() {
        openTabs()
        wait(app.buttons["Settings"].firstMatch)
        let screen = app.windows.firstMatch.frame
        app.buttons.matching(identifier: "Settings").allElementsBoundByIndex.last { $0.frame.width > 1 && screen.contains($0.frame) }?.tap()
        wait(app.navigationBars["Settings"])
        settle()
    }

    /// Page Tools begins at half height, with the switches for the site below what you see.
    func pageSwitch(_ e: XCUIElement) {
        let screen = app.windows.firstMatch
        for _ in 0..<4 where !(e.exists && e.isHittable) { screen.at(0.5, 0.8).press(forDuration: 0.05, thenDragTo: screen.at(0.5, 0.35)); settle() }
        wait(e)
    }

    /// The line above today's tabs, in the list you see: the other spaces' lists have one too.
    var todayLine: XCUIElement {
        let all = app.descendants(matching: .any).matching(identifier: "today-line"), screen = app.windows.firstMatch.frame
        return all.allElementsBoundByIndex.first { screen.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) } ?? all.firstMatch
    }

    /// Holds the line above today's tabs, which closes them all.
    func clearToday() {
        todayLine.press(forDuration: 0.9)
        wait(app.buttons["Close Today’s Tabs"])
        app.buttons["Close Today’s Tabs"].tap()
    }

    /// With the sidebar away, the controls are at the bottom.
    func showBar() { if sidebarShown { toggle.tap(); settle() } }

    /// A tab, tile or folder in the list (not the page's name in the bar).
    func row(_ name: String) -> XCUIElement { app.collectionViews.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@ AND NOT identifier IN {'close-tab', 'close-saved-tab', 'swipe-close', 'swipe-keep'}", name)).firstMatch }

    /// Scrolls down until the whole row is in view: the sheet of a folded iPhone Duo ends below the clock and shows only a part of the list.
    func reveal(_ name: String) {
        for _ in 0..<4 {
            let list = app.collectionViews.firstMatch.frame, r = row(name)
            if r.exists, r.frame.maxY <= list.maxY { return }
            print("REVEAL \(name): \(r.exists ? "\(r.frame)" : "not there") in a list that ends at \(list.maxY)")
            let x = app.windows.firstMatch.frame.intersection(app.descendants(matching: .any)[sheetOpen ? "sheet" : "sidebar"].firstMatch.frame).midX
            drag(point(x, list.maxY - 30), point(x, list.maxY - 150), speed: 300, hold: 0.3)
            settle(0.8)
        }
    }

    /// The space you're in, from whichever button says so.
    var currentSpace: String {
        let button = app.buttons.matching(NSPredicate(format: "label ENDSWITH ' space'")).firstMatch
        if button.exists { return String(button.label.dropLast(6)) }
        let count = app.buttons["tabs"].firstMatch
        if count.exists, let name = count.value as? String, !name.isEmpty { return name }
        return ["Mobile", "Personal", "Work", "Garden", "Reading", "School", "Private"].first { app.buttons.matching(NSPredicate(format: "label == %@ AND selected == true", $0)).firstMatch.exists } ?? ""
    }

    /// One finger along several points: out and back again, which a plain drag can't do.
    func stroke(_ points: [CGPoint], seconds: Double = 0.5) { TouchPath.play(points, seconds: seconds) }

    /// Quick taps in one place, which single taps can't be: each of those waits until the app is idle.
    func taps(_ p: CGPoint, times: Int, every: Double = 0.3) {
        for _ in 0..<times {
            TouchPath.play([p], seconds: 0.06)
            settle(every)
        }
    }

    /// Two quick taps in one place, about 0.2 seconds apart, as a finger does it: the second doesn't wait until the app is idle.
    func twoTaps(_ p: CGPoint) {
        TouchPath.play([p], seconds: 0)
        TouchPath.play([CGPoint(x: p.x + 2, y: p.y + 1)], seconds: 0)
    }

    /// Fingers that come down together and are each at a point at a time, in seconds. They lift at their last one.
    func fingers(_ paths: [[(CGPoint, Double)]]) { TouchPath.play(paths) }

    /// XCTest can't open another app while a finger is down. With TEST_RUNNER_SNAP, whoever runs the tests does it, about two seconds
    /// after the `now.away` file shows up.
    func callSoon() throws {
        guard let folder = env["SNAP"] else { throw XCTSkip("nobody here to open another app") }
        try Data().write(to: URL(filePath: folder).appending(path: "now.away"))
    }

    /// A tap with two fingers, side by side.
    func twoFingerTap(_ p: CGPoint) { TouchPath.play([[CGPoint(x: p.x - 18, y: p.y)], [CGPoint(x: p.x + 18, y: p.y)]], seconds: 0) }

    func go(_ text: String) {
        let field = app.textFields["address"]
        wait(field)
        field.typeText(text + "\n")
    }

    func point(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate { app.windows.firstMatch.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: y)) }

    func drag(_ a: XCUICoordinate, _ b: XCUICoordinate, press: Double = 0.02, speed: XCUIGestureVelocity = 700, hold: Double = 0.02) {
        a.press(forDuration: press, thenDragTo: b, withVelocity: speed, thenHoldForDuration: hold)
    }

    /// Picks something up with a short press, carries it, and lets go after `hold` seconds. Held longer, its menu opens.
    func carry(_ a: XCUIElement, to b: XCUICoordinate, hold: Double = 0.6) { drag(a.middle, b, press: 0.6, speed: 260, hold: hold) }
}

extension XCUIElement {
    @MainActor var middle: XCUICoordinate { at(0.5, 0.5) }
    @MainActor func at(_ x: Double, _ y: Double) -> XCUICoordinate { coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)) }
}

/// XCTest has this inside but no public name for it.
@MainActor private enum TouchPath {
    static func play(_ points: [CGPoint], seconds: Double) { play([points], seconds: seconds) }

    /// Fingers that come down together. XCTest makes one jumping finger of paths that start at different times.
    static func play(_ fingers: [[CGPoint]], seconds: Double) {
        play(fingers.map { points in
            var t = 0.05, path = [(points[0], t)]
            for p in points.dropFirst() {
                path += [(p, t + seconds), (p, t + seconds + 0.15)]
                t += seconds + 0.15
            }
            return path
        })
    }

    static func play(_ fingers: [[(CGPoint, Double)]]) {
        typealias Begin = @convention(c) (AnyObject, Selector, CGPoint, Double) -> Unmanaged<AnyObject>
        typealias Move = @convention(c) (AnyObject, Selector, CGPoint, Double) -> Void
        typealias Lift = @convention(c) (AnyObject, Selector, Double) -> Void
        typealias Named = @convention(c) (AnyObject, Selector, NSString) -> Unmanaged<AnyObject>
        typealias Run = @convention(c) (AnyObject, Selector, UnsafeMutablePointer<NSError?>?) -> Bool
        let alloc = NSSelectorFromString("alloc")
        guard let pathClass = NSClassFromString("XCPointerEventPath"), let recordClass = NSClassFromString("XCSynthesizedEventRecord"), let rawRecord = (recordClass as AnyObject).perform(alloc)?.takeUnretainedValue() else { return XCTFail("no touch paths in this Xcode") }
        func call<T>(_ o: AnyObject, _ s: String, as: T.Type) -> (T, Selector) {
            let sel = NSSelectorFromString(s)
            return (unsafeBitCast(o.method(for: sel), to: T.self), sel)
        }
        let named = call(rawRecord, "initWithName:", as: Named.self), record = named.0(rawRecord, named.1, "stroke").takeUnretainedValue()
        for points in fingers {
            guard let rawPath = (pathClass as AnyObject).perform(alloc)?.takeUnretainedValue() else { return XCTFail("no touch paths in this Xcode") }
            let begin = call(rawPath, "initForTouchAtPoint:offset:", as: Begin.self), path = begin.0(rawPath, begin.1, points[0].0, 0).takeUnretainedValue()
            let move = call(path, "moveToPoint:atOffset:", as: Move.self), lift = call(path, "liftUpAtOffset:", as: Lift.self)
            for ((a, from), (b, to)) in zip(points, points.dropFirst()) where a != b {
                for i in 1...20 {
                    let f = CGFloat(i) / 20
                    move.0(path, move.1, CGPoint(x: a.x + (b.x - a.x) * f, y: a.y + (b.y - a.y) * f), from + (to - from) * Double(f))
                }
            }
            lift.0(path, lift.1, points.last!.1)
            _ = record.perform(NSSelectorFromString("addPointerEventPath:"), with: path)
        }
        let run = call(record, "synthesizeWithError:", as: Run.self)
        var error: NSError?
        XCTAssertTrue(run.0(record, run.1, &error), "the touch wasn't played: \(error as Any)")
    }
}
