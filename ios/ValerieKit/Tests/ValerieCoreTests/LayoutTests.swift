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
        W(size: CGSize(width: 669, height: 951), safe: .init(top: 24, bottom: 20), regular: true, sidebar: true),
        W(size: CGSize(width: 951, height: 669), safe: .init(top: 24, bottom: 20), regular: true, sidebar: true, fold: CGRect(x: 470, y: 0, width: 11, height: 669)),
        W(size: CGSize(width: 669, height: 951), safe: .init(top: 24, bottom: 20), regular: true, fold: CGRect(x: 0, y: 470, width: 669, height: 11)),
        W(size: CGSize(width: 1376, height: 1032), safe: .init(top: 24, bottom: 20), regular: true, sidebar: true),
        W(size: CGSize(width: 320, height: 500), regular: false),
    ])
    func everythingFits(_ w: W) {
        let l = StageLayout(w), screen = CGRect(origin: .zero, size: w.size)
        #expect(screen.contains(l.page) && l.page.width > 200 && l.page.height > 200)
        #expect(l.page.minY >= w.safe.top && l.page.minX >= w.safe.leading && l.page.maxX <= w.size.width - w.safe.trailing)
        #expect((l.sidebar == nil) != (l.bar == nil), "one set of controls at a time")
        if let s = l.sidebar { #expect(screen.contains(s) && !s.intersects(l.page) && s.width >= 236) }
        if let b = l.bar {
            #expect(screen.contains(b) && !w.covered.contains { $0.intersects(b) })
            if l.barEdge == .bottom { #expect(l.covered >= l.page.maxY - b.minY) } else { #expect(!b.intersects(l.page) && l.covered == 0) }
        }
        if let f = w.fold { #expect(!f.intersects(l.page) && !f.intersects(l.sidebar!)) }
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
