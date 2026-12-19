import Foundation
import Testing
@testable import ValerieCore

struct StoreTests {
    private func folder() -> URL { URL.temporaryDirectory.appending(path: "valerie-store-" + UUID().uuidString) }

    private func phone() -> BrowserState {
        var s = PhoneEdits.phone(after: PhoneEdits.mac([node("Mail"), .folder(name: "Reading", children: [node("News")])], kept: [node("Docs")], modified: 1_000, favorites: [node("Music")], favoritesModified: 900))
        s.close(s.open("https://closed.example.com/", in: 0))
        s.makeSplit(s.open("https://a.example.com/", in: 0), s.open("https://b.example.com/", in: 0))
        return s
    }

    @Test func comesBackAsItWas() throws {
        let store = Store(folder: folder()), s = phone()
        defer { try? FileManager.default.removeItem(at: store.folder) }
        store.save(s, "state.json")
        store.flush()
        #expect(store.load(BrowserState.self, "state.json") == s)
        // What a synthesized encoder wrote before this version.
        #expect(try JSONDecoder().decode([Node].self, from: Data(#"[{"tab":{"_0":4}},{"folder":{"id":5,"name":"F","open":false,"children":[{"tab":{"_0":6}}]}}]"#.utf8))
            == [.tab(4), .folder(id: 5, name: "F", open: false, children: [.tab(6)])])
    }

    /// Leaves each field out in turn, at every level, as if an older version had never written it.
    @Test func aMissingFieldCostsNothingElse() throws {
        let s = phone(), whole = try JSONSerialization.jsonObject(with: JSONEncoder().encode(s))
        func without(_ key: String, _ x: Any) -> Any {
            if let d = x as? [String: Any] { return d.filter { $0.key != key }.mapValues { without(key, $0) } }
            if let a = x as? [Any] { return a.map { without(key, $0) } }
            return x
        }
        let mac = PhoneEdits.mac([node("Mail"), .folder(name: "Reading", children: [node("News")])], kept: [node("Docs")], modified: 1_000, favorites: [node("Music")], favoritesModified: 900)
        let keys = ["tabs", "spaces", "activeSpace", "nextID", "favorites", "favoritesModified", "favoritesHash", "favoritesElsewhere", "syncedWith", "moved", "leaving", "closed", "order", "hiddenMobile",
                    "name", "kind", "pinned", "kept", "today", "active", "splits", "pinnedModified", "pinnedHash", "elsewhere", "inSettings", "synced", "sent", "seen", "from", "delivered", "url", "title", "customTitle", "pinnedURL", "lastActive", "desktopSite", "space", "closedAt", "open", "children", "modified"]
        for k in keys {
            // Inside a synced list "url", "title", "name" and "children" are the Mac's format, which hasn't changed.
            var back = try JSONDecoder().decode(BrowserState.self, from: JSONSerialization.data(withJSONObject: without(k, whole)))
            if !["tabs", "spaces", "pinned", "kept", "children", "name"].contains(k) {
                #expect(BrowserState.ids(in: back.spaces[0].pinned + back.spaces[0].kept).count == 3 && back.tabs.count == s.tabs.count, "\(k)")
            }
            // Whatever is missing, the Mac never loses a saved tab over it.
            back.reconcile(with: mobileLast)
            var m = PhoneEdits.Mac(mac)
            m.apply([PhoneEdits.sync(&back, [mac])])
            let left = Set(PhoneEdits.titles(m.file.spaces[0].tree + m.file.spaces[0].kept + m.file.favorites))
            #expect(left.isSuperset(of: ["Mail", "News", "Docs", "Music"]), "\(k): \(left)")
        }
    }

    @Test func aFileThatMakesNoSenseIsKept() throws {
        let store = Store(folder: folder()), file = store.folder.appending(path: "state.json")
        defer { try? FileManager.default.removeItem(at: store.folder) }
        for text in [#"{"spaces": "from the future"}"#, "half a fi"] {
            try Data(text.utf8).write(to: file)
            #expect(store.load(BrowserState.self, "state.json") == nil)
            store.save(BrowserState(), "state.json")
            store.flush()
        }
        let kept = try FileManager.default.contentsOfDirectory(at: store.folder, includingPropertiesForKeys: nil).filter { $0.lastPathComponent.contains(".unreadable-") }
        #expect(try Set(kept.map { try String(contentsOf: $0, encoding: .utf8) }) == [#"{"spaces": "from the future"}"#, "half a fi"])
    }

    @Test func aFileThatCantBeOpenedYetIsLeftAlone() throws {
        let store = Store(folder: folder()), file = store.folder.appending(path: "state.json"), s = phone()
        defer { try? FileManager.default.removeItem(at: store.folder) }
        store.save(s, "state.json")
        store.flush()
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        #expect(store.load(BrowserState.self, "state.json") == nil && store.waitsForUnlock)
        store.save(BrowserState(), "state.json")
        store.flush()
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        #expect(store.load(BrowserState.self, "state.json") == s && !store.waitsForUnlock)
    }

    @Test func otherDevicesTabsStayOutOfBackups() throws {
        let store = Store(folder: folder())
        defer { try? FileManager.default.removeItem(at: store.folder) }
        store.save([1], "state.json")
        for _ in 0..<2 { store.save([1], "devices.json", backedUp: false) }
        store.flush()
        func excluded(_ name: String) throws -> Bool? { try store.folder.appending(path: name).resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup }
        #expect(try excluded("devices.json") == true && excluded("state.json") == false)
    }
}
