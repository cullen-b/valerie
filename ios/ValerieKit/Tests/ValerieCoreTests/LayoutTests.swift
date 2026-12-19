import CoreGraphics
import Testing
@testable import ValerieCore

struct LayoutTests {
    typealias W = StageLayout.Window

    /// Windows of many shapes: nothing may leave the screen, and nothing the person taps may overlap.
    @Test(arguments: [
        W(size: CGSize(width: 375, height: 667), safe: .init(top: 20)),
        W(size: CGSize(width: 440, height: 956), safe: .init(top: 62, bottom: 34)),
        W(size: CGSize(width: 874, height: 402), safe: .init(leading: 62, bottom: 20, trailing: 62)),
        W(size: CGSize(width: 466, height: 678), safe: .init(top: 20, bottom: 20, trailing: 40), barEdge: .trailing, covered: [CGRect(x: 420, y: 10, width: 40, height: 40)]),
        W(size: CGSize(width: 951, height: 669), safe: .init(top: 24, bottom: 20), regular: true, barEdge: .leading),
        W(size: CGSize(width: 951, height: 669), safe: .init(top: 24, bottom: 20), regular: true, barEdge: .trailing),
        W(size: CGSize(width: 1032, height: 1376), safe: .init(top: 24, bottom: 20), regular: true),
        W(size: CGSize(width: 669, height: 951), safe: .init(top: 24, bottom: 20), regular: true, sidebar: 1),
        W(size: CGSize(width: 951, height: 669), safe: .init(top: 24, bottom: 20), regular: true, sidebar: 1, fold: CGRect(x: 470, y: 0, width: 11, height: 669)),
        W(size: CGSize(width: 669, height: 951), safe: .init(top: 24, bottom: 20), regular: true, fold: CGRect(x: 0, y: 470, width: 669, height: 11)),
        W(size: CGSize(width: 1376, height: 1032), safe: .init(top: 24, bottom: 20), regular: true, sidebar: 1),
        W(size: CGSize(width: 320, height: 500), regular: false),
    ])
    func everythingFits(_ w: W) {
        let l = StageLayout(w), screen = CGRect(origin: .zero, size: w.size)
        #expect(screen.contains(l.page) && l.page.width > 200 && l.page.height > 200)
        #expect(l.page.minY >= w.safe.top && l.page.minX >= w.safe.leading && l.page.maxX <= w.size.width - w.safe.trailing)
        #expect(l.sidebarShows != (l.bar != nil), "one set of controls at a time")
        if let s = l.sidebar {
            #expect(s.width >= 236 && !s.intersects(l.page))
            #expect(l.sidebarShows ? screen.contains(s) : s.maxX <= 0, "hidden means all the way out")
        }
        if let t = l.toggle {
            #expect(screen.contains(t) && l.bar.map { !$0.intersects(t) } ?? true)
            #expect(!t.intersects(l.page) || l.covered >= l.page.maxY - t.minY)
        }
        if let b = l.bar {
            #expect(screen.contains(b) && !w.covered.contains { $0.intersects(b) })
            if l.barEdge == .bottom { #expect(l.covered >= l.page.maxY - b.minY) } else { #expect(!b.intersects(l.page) && (l.covered == 0 || l.toggle != nil)) }
        }
        if let f = w.fold { #expect(!f.intersects(l.page) && !f.intersects(l.sidebar!)) }
    }

    @Test func theSidebarButtonNeverMovesAndThePageResizesOnce() {
        for size in [CGSize(width: 1210, height: 834), CGSize(width: 951, height: 669), CGSize(width: 669, height: 951)] {
            func at(_ f: CGFloat, sliding: Bool = false) -> StageLayout { StageLayout(W(size: size, safe: .init(top: 24, bottom: 20), regular: true, sidebar: f, sliding: sliding)) }
            #expect(at(0).toggle == at(1).toggle && at(1).toggle == at(0.4, sliding: true).toggle)
            let widths = Set(stride(from: 0, through: 1, by: 0.1).map { at($0, sliding: true).page.width })
            #expect(widths == [at(0).page.width], "the page slides at full width under your finger")
            #expect(at(1).page.width < at(0).page.width && at(0.3, sliding: true).page.minX < at(0.6, sliding: true).page.minX)
            #expect(at(0.5, sliding: true).handle!.midX > at(0.2, sliding: true).handle!.midX && at(0).handle!.width >= 44)
        }
    }

    @Test func movingWithoutDragging() {
        var s = samplePhone()
        let a = s.open("https://a.com", in: 0), b = s.open("https://b.com", in: 0, onTop: false)
        let before = s.spaces[0].today
        #expect(before.first == a && before.last == b)
        let stuck = s.nudge(a, by: -1), moved = s.nudge(a, by: 1)
        #expect(!stuck && moved && s.spaces[0].today.firstIndex(of: a) == 1)
        let folder = s.newFolder("F", in: 0)
        s.move(a, to: .kept, in: 0, folder: folder)
        s.move(b, to: .kept, in: 0, folder: folder)
        let inside = s.nudge(b, by: -1)
        #expect(inside && BrowserState.ids(in: s.spaces[0].kept) == [b, a])
    }

    @Test func droppingATabBesideThePage() {
        var s = samplePhone()
        let a = s.open("https://a.com", in: 0), b = s.open("https://b.com", in: 0), c = s.open("https://c.com", in: 1)
        s.activate(a)
        s.place(a, leading: true)
        #expect(s.split(containing: a) == nil, "a page can't sit beside itself")
        s.place(b, leading: false)
        #expect(s.split(containing: a) == [a, b] && s.spaces[0].active == b)
        s.place(b, leading: true)
        #expect(s.split(containing: a) == [b, a], "dropping it on the other side swaps them")
        s.place(c, leading: false)
        #expect(s.split(containing: b) == [b, c] && s.split(containing: a) == nil && s.place(of: c)?.space == 0)
        s.move(c, to: .today, in: 1)
        #expect(s.split(containing: b) == nil, "moving one away ends the pair")
    }

    @Test func yourOwnOrderOfSpaces() {
        var s = samplePhone()
        s.activeSpace = 3
        s.moveSpace(from: 3, to: 0)
        #expect(s.spaces.map(\.name) == ["Mobile", "Personal", "School", "Work"] && s.activeSpace == 0)
        s.reconcile(with: AppConfig(yaml: "spaces: [{name: Work}, {name: Garden}, {name: Personal}, {name: School}]"))
        #expect(s.spaces.map(\.name) == ["Mobile", "Personal", "School", "Work", "Garden"], "a new space goes next to its neighbour")
        s.spaces.append(Space(name: "Private", kind: .private))
        s.moveSpace(from: 5, to: 0)
        #expect(s.spaces.last?.kind == .private)
    }

    @Test func shortcutsComeFromTheSettings() {
        let c = AppConfig(yaml: #"keybindings: { "CmdOrCtrl+S": null, "CmdOrCtrl+B": toggle_sidebar, "CmdOrCtrl+K CmdOrCtrl+S": sync, "Ctrl+9": {cmd: switch_space, index: 8} }"#)
        func find(_ r: Shortcut.Command) -> [String] { c.shortcuts.filter { $0.runs == r }.map(\.id) }
        #expect(find(.sidebar) == ["truefalsefalsefalseb"] && find(.space(8)).count == 1 && find(.sync).count == 1)
        #expect(find(.newTab) == ["truefalsefalsefalset"] && find(.address) == ["truefalsefalsefalsel"] && find(.lastTab).count == 1)
        #expect(find(.nextSpace).contains("truetruefalsefalseright"))
    }

    @Test func theSidebarButtonNeverMovesAndThePageResizesOnce() {
        for size in [CGSize(width: 1210, height: 834), CGSize(width: 951, height: 669), CGSize(width: 669, height: 951)] {
            func at(_ f: CGFloat, sliding: Bool = false) -> StageLayout { StageLayout(W(size: size, safe: .init(top: 24, bottom: 20), regular: true, sidebar: f, sliding: sliding)) }
            #expect(at(0).toggle == at(1).toggle && at(1).toggle == at(0.4, sliding: true).toggle)
            let widths = Set(stride(from: 0, through: 1, by: 0.1).map { at($0, sliding: true).page.width })
            #expect(widths == [at(0).page.width], "the page slides at full width under your finger")
            #expect(at(1).page.width < at(0).page.width && at(0.3, sliding: true).page.minX < at(0.6, sliding: true).page.minX)
            #expect(at(0.5, sliding: true).handle!.midX > at(0.2, sliding: true).handle!.midX && at(0).handle!.width >= 44)
        }
    }

    @Test func movingWithoutDragging() {
        var s = samplePhone()
        let a = s.open("https://a.com", in: 0), b = s.open("https://b.com", in: 0, onTop: false)
        let before = s.spaces[0].today
        #expect(before.first == a && before.last == b)
        let stuck = s.nudge(a, by: -1), moved = s.nudge(a, by: 1)
        #expect(!stuck && moved && s.spaces[0].today.firstIndex(of: a) == 1)
        let folder = s.newFolder("F", in: 0)
        s.move(a, to: .kept, in: 0, folder: folder)
        s.move(b, to: .kept, in: 0, folder: folder)
        let inside = s.nudge(b, by: -1)
        #expect(inside && BrowserState.ids(in: s.spaces[0].kept) == [b, a])
    }

    @Test func yourOwnOrderOfSpaces() {
        var s = samplePhone()
        s.activeSpace = 3
        s.moveSpace(from: 3, to: 0)
        #expect(s.spaces.map(\.name) == ["Mobile", "Personal", "School", "Work"] && s.activeSpace == 0)
        s.reconcile(with: AppConfig(yaml: "spaces: [{name: Work}, {name: Garden}, {name: Personal}, {name: School}]"))
        #expect(s.spaces.map(\.name) == ["Mobile", "Personal", "School", "Work", "Garden"], "a new space goes next to its neighbour")
        s.spaces.append(Space(name: "Private", kind: .private))
        s.moveSpace(from: 5, to: 0)
        #expect(s.spaces.last?.kind == .private)
    }

    @Test func shortcutsComeFromTheSettings() {
        let c = AppConfig(yaml: #"keybindings: { "CmdOrCtrl+S": null, "CmdOrCtrl+B": toggle_sidebar, "CmdOrCtrl+K CmdOrCtrl+S": sync, "Ctrl+9": {cmd: switch_space, index: 8} }"#)
        func find(_ r: Shortcut.Command) -> [String] { c.shortcuts.filter { $0.runs == r }.map(\.id) }
        #expect(find(.sidebar) == ["truefalsefalsefalseb"] && find(.space(8)).count == 1 && find(.sync).count == 1)
        #expect(find(.newTab) == ["truefalsefalsefalset"] && find(.address) == ["truefalsefalsefalsel"] && find(.lastTab).count == 1)
        #expect(find(.nextSpace).contains("truetruefalsefalseright"))
    }

    @Test func rowsAndDrops() {
        var s = samplePhone()
        let folder = s.newFolder("Trips", in: 0)
        let a = s.open("https://a.com", in: 0), b = s.open("https://b.com", in: 0), c = s.open("https://c.com", in: 0)
        s.move(a, before: nil, in: .kept, space: 0)
        s.move(b, to: .kept, in: 0, folder: folder)
        #expect(s.savedRows(in: 0).map(\.id) == [folder, b, a] && s.savedRows(in: 0).map(\.depth) == [0, 1, 0])
        s.move(c, before: b, in: .kept, space: 0)
        #expect(s.savedRows(in: 0).map(\.id) == [folder, c, b, a], "dropped beside a tab in a folder, it joins the folder")
        s.move(a, before: folder, in: .kept, space: 0)
        s.move(c, before: folder, in: .kept, space: 0)
        #expect(s.savedRows(in: 0).map(\.id) == [a, c, folder, b])
        s.move(a, before: folder, in: .kept, space: 0)
        #expect(s.savedRows(in: 0).map(\.id) == [c, a, folder, b], "moving down within a list")
        let tile = s.tiles(in: 0)[0]
        s.move(b, before: tile, in: .pinned, space: 0)
        #expect(s.tiles(in: 0) == [b, tile])
        s.move(b, before: nil, in: .favorites, space: 0)
        #expect(s.favorites == [b] && s.folderName(folder) == "Trips")
    }
}
