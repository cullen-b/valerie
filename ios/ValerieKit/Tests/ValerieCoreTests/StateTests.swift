import Foundation
import Testing
@testable import ValerieCore

struct ConfigTests {
    @Test func standardSettings() {
        let c = AppConfig.standard
        #expect(c.spaces.map(\.name) == ["Personal", "School", "Work"])
        #expect(c.spaces[0].icon == "✦")
        #expect(c.theme(forSpace: "School", at: 1).accent == RGB(hex: "#5fd39a"))
        #expect(c.mobile.spaceIcon == "●" && c.mobile.spaceSites.count == 6 && c.mobile.liveTabs == 4)
        #expect(c.mobile.opensInMobile && c.mobile.edgeToEdge && c.mobile.sidebarSide == .right && c.mobile.bar == .bottom && c.mobile.sidebar == .never && c.mobile.spaceSwipe == .blank)
        #expect(c.mobile.reloadButton && !c.mobile.spaceButton && c.mobile.tabListFromBottom && !c.mobile.todayLabels && c.mobile.spaceIcons == 3 && !c.mobile.privateButton)
        #expect(!c.mobile.sidebarSpaceName && !c.mobile.sidebarSaveButton && !c.mobile.hiddenSidebarOpensSheet)
        let old = AppConfig(yaml: "mobile: {tab_list_from: side, today_labels: true, space_icons: 0, private_button: true, sidebar_space_name: true, sidebar_save_button: true, hidden_sidebar_opens: sheet, tab_menu_after: 0}").mobile
        #expect(c.mobile.tabMenuAfter == 1.2 && old.tabMenuAfter == 0)
        #expect(c.mobile.dragChangesSpace && !AppConfig(yaml: "mobile: {tab_drag_changes_space: false}").mobile.dragChangesSpace)
        #expect(!old.tabListFromBottom && old.todayLabels && old.spaceIcons == 0 && old.privateButton && old.sidebarSpaceName && old.sidebarSaveButton && old.hiddenSidebarOpensSheet)
        for (word, want) in [("never", MobileConfig.Sidebar.never), ("shown", .shown), ("hidden", .hidden), ("sometimes", .never)] { #expect(AppConfig(yaml: "mobile: {sidebar: \(word)}").mobile.sidebar == want) }
        #expect(c.trackingParams.contains("utm_*"))
        #expect(c.searchEngine.contains("%s"))
    }

    @Test func liquidGlassPerSpace() {
        #expect(!AppConfig.standard.liquidGlass && AppConfig.standard.mobile.spaceGlass == nil && AppConfig.standard.mobile.sidebarCornerRadius == 24)
        let c = AppConfig(yaml: "liquid_glass: true\nmobile: {space: {liquid_glass: false}, sidebar_corner_radius: 900}\nspaces: [{name: A}, {name: B, settings: {liquid_glass: false}}]")
        #expect(c.liquidGlass(in: "A") && !c.liquidGlass(in: "B") && c.mobile.spaceGlass == false && c.mobile.sidebarCornerRadius == 60)
    }

    @Test func syncedSettingsWinAndOddOnesAreIgnored() {
        let c = AppConfig(yaml: """
        spaces: [{"name":"Home","icon":"⌂","theme":{"mode":"light","background":["#e8e8e8","#d6d6d6"],"accent":"#6b6b6b","foreground":"#1f1f1f"},
                  "settings":{"search_engine":"https://kagi.com/search?q=%s","tabs":{"archive_after_hours":2}}},
                 {"name":"Two","theme":"mine"},{"name":"Home"},{"icon":"?"},{"name":"on"}]
        themes: { mine: { background: ["#102030"], accent: "#fff" } }
        some_future_key: { deep: [1, 2] }
        tabs: { archive_after_hours: "soon" }
        mobile: { space: { name: "", position: middle, theme: mine }, live_tabs: 900, haptics: no thanks }
        routes: [{ match: "a.com", space: Home }, { nonsense: 1 }]
        """)
        #expect(c.spaces.map(\.name) == ["Home", "Two", "on"])
        #expect(c.theme(forSpace: "Home", at: 0).light)
        #expect(c.theme(forSpace: "Two", at: 1).bg2 == RGB(hex: "#102030"))
        #expect(c.archiveAfterHours == 24 && c.forSpace("Home").archiveAfterHours == 2)
        #expect(c.forSpace("Home").searchEngine.contains("kagi") && c.forSpace("Two").searchEngine.contains("google"))
        #expect(c.mobile.spaceName == "Mobile" && c.mobile.spacePosition == .first && c.mobile.liveTabs == 20 && c.mobile.haptics == .full)
        #expect(c.routes == [Route(pattern: "a.com", space: "Home")])
        #expect(AppConfig(yaml: "spaces: [oops").spaces.count == 3)
        #expect(AppConfig(yaml: "just words").spaces.count == 3)
    }
}

struct StateTests {
    @Test func theMobileSpaceComesFirst() {
        var s = BrowserState()
        s.reconcile(with: .standard)
        #expect(s.spaces.map(\.name) == ["Mobile", "Personal", "School", "Work"])
        // A phone that had it last gets it first with an update, unless you arranged the spaces yourself.
        var old = samplePhone()
        old.reconcile(with: .standard)
        #expect(old.spaces[0].kind == .mobile)
        var own = samplePhone()
        own.moveSpace(from: 0, to: 1)
        own.reconcile(with: .standard)
        #expect(own.spaces.map(\.name) == ["School", "Personal", "Work", "Mobile"])
    }

    @Test func keepingATab() {
        var s = samplePhone()
        let a = s.open("https://a.com", in: 0), b = s.open("https://b.com", in: 0, onTop: false), m = s.spaces.count - 1, c = s.open("https://c.com", in: m), before = s
        let kept = s.keep(b)!
        #expect(s.place(of: b)! == (0, .kept) && s.place(of: a)! == (0, .today) && !s.canKeep(b) && s.keep(b) == nil)
        s.undoSave(kept)
        #expect(s.spaces == before.spaces, "Undo puts it back where it was")
        #expect(s.keep(c) != nil && s.tiles(in: m).last == c, "in Mobile, what you keep is a tile")
        s.spaces.append(Space(name: "Private", kind: .private))
        #expect(!s.canKeep(s.open("https://d.com", in: m + 1)))
    }

    @Test func spacesFollowTheSettings() {
        var s = samplePhone()
        #expect(s.spaces.map(\.name) == ["Personal", "School", "Work", "Mobile"])
        #expect(s.spaces[3].pinned.count == 6)
        s.reconcile(with: AppConfig(yaml: "spaces: [{name: Work}, {name: New}]\nmobile: {space: {position: first, name: Pocket}}"))
        // School was empty and goes; Personal holds tabs and stays.
        #expect(s.spaces.map(\.name) == ["Pocket", "Work", "New", "Personal"])
        #expect(s.spaces[s.activeSpace].kind == .mobile)
        s.reconcile(with: AppConfig(yaml: "mobile: {space: {enabled: false}}"))
        #expect(!s.spaces.contains { $0.kind == .mobile })
        s.reconcile(with: mobileLast)
        #expect(s.spaces.last?.pinned.count == 6 && s.spaces.last?.today.count == 1)
    }

    @Test func movingAndFolders() {
        var s = samplePhone()
        let folder = s.newFolder("Reading", in: 0), a = s.open("https://a.com", in: 0), b = s.open("https://b.com", in: 0)
        s.move(a, to: .kept, in: 0, folder: folder)
        s.move(b, to: .kept, in: 0, at: 0, folder: folder)
        #expect(BrowserState.ids(in: s.spaces[0].kept) == [b, a])
        s.setFolder(folder, open: false)
        #expect(BrowserState.ids(in: s.spaces[0].kept, onlyOpen: true).isEmpty)
        s.move(folder, to: .pinned, in: 1)
        #expect(BrowserState.ids(in: s.spaces[1].pinned) == [b, a] && s.spaces[0].kept.isEmpty)
        s.move(folder, to: .today, in: 0)
        #expect(BrowserState.ids(in: s.spaces[1].pinned) == [b, a], "a folder can't be a Today tab")
        s.rename(a, to: " Alpha ")
        #expect(s.tabs[a]?.displayTitle == "Alpha")
        s.close(a)
        s.close(folder)
        #expect(BrowserState.ids(in: s.spaces[1].pinned) == [b, a], "closing never takes a saved tab or a folder away")
        s.deleteFolder(folder)
        #expect(s.spaces[1].pinned == [.tab(b), .tab(a)] && s.closed.isEmpty)
        s.remove(a)
        #expect(s.tabs[a] == nil && s.spaces[1].pinned == [.tab(b)] && s.closed.count == 1)
    }

    @Test func closingASavedTabSendsItHome() {
        var s = samplePhone()
        let today = s.spaces[0].today[0], pinned = BrowserState.ids(in: s.spaces[0].pinned)[0]
        s.activate(pinned)
        s.tabs[pinned]?.url = "https://elsewhere.example.com/"
        s.makeSplit(pinned, today)
        s.close(pinned, homeTitle: "New")
        #expect(s.tabs[pinned]?.url == "https://new.example.com/" && s.tabs[pinned]?.title == "New")
        #expect(s.spaces[0].active == today && s.spaces[0].splits.isEmpty && s.closed.isEmpty)
        s.tabs[pinned]?.url = "https://elsewhere.example.com/"
        s.close(pinned, goesHome: false)
        #expect(s.tabs[pinned]?.url == "https://elsewhere.example.com/")
        s.move(pinned, to: .favorites, in: 0)
        s.close(pinned)
        #expect(s.favorites == [pinned])
    }

    @Test func closingReopeningAndArchiving() {
        var s = samplePhone()
        let a = s.open("https://a.com", title: "A", in: 0), b = s.open("https://b.com", title: "B", in: 0)
        s.tabs[a]?.lastActive = 100
        s.close(b)
        #expect(s.spaces[0].active != b && s.closed.first?.tab.title == "B")
        let again = s.reopenClosed()!
        #expect(s.tabs[again]?.url == "https://b.com" && s.spaces[0].active == again)
        let mobile = s.spaces.firstIndex { $0.kind == .mobile }!
        let m = s.spaces[mobile].today[0], now = BrowserState.now()
        s.tabs[m]?.lastActive = now - 7 * 3600
        s.tabs[a]?.lastActive = now - 7 * 3600
        var archived = s.archiveOldTabs(config: .standard, now: now)
        #expect(archived == [m], "Mobile tabs go sooner")
        s.activate(a)
        s.tabs[a]?.lastActive = 0
        archived = s.archiveOldTabs(config: .standard, now: now)
        #expect(!archived.contains(a), "never the one on screen")
        let beside = s.open("https://c.com", in: 0)
        s.makeSplit(a, beside)
        s.activate(a)
        s.tabs[beside]?.lastActive = 0
        archived = s.archiveOldTabs(config: .standard, now: now)
        #expect(!archived.contains(beside) && s.split(containing: a) != nil, "nor the one beside it")
    }

    @Test func undoAfterClosingTodaysTabs() {
        var s = samplePhone()
        let mobile = s.spaces.firstIndex { $0.kind == .mobile }!, saved = BrowserState.ids(in: s.spaces[0].pinned)[0]
        let a = s.open("https://a.com", title: "A", in: 0), b = s.open("https://b.com", in: 0)
        s.open("https://b.com", in: 0)
        s.rename(a, to: "Mine")
        s.activate(a)
        let before = s
        func today(_ s: BrowserState) -> [String] { s.spaces[0].today.map { s.tabs[$0]!.url } }
        func check(_ s: BrowserState, _ what: Comment) { #expect(today(s) == today(before) && s.closed == before.closed, what) }

        var was = s.clearToday(in: 0)
        #expect(s.spaces[0].today.isEmpty && was.tabs.count == before.spaces[0].today.count)
        let cleared = s
        s.putBack(was)
        check(s, "two tabs have the same address")
        #expect(s.activeSpace == 0 && s.spaces[0].active.flatMap { s.tabs[$0] }.map { $0.url == "https://a.com" && $0.displayTitle == "Mine" } == true)

        s = cleared
        s.activate(saved)
        s.putBack(was)
        check(s, "you went to a saved tab")
        #expect(s.spaces[0].active == saved)

        s = cleared
        s.activeSpace = mobile
        s.putBack(was)
        check(s, "you went to another space")
        #expect(s.activeSpace == mobile && s.spaces[mobile].active == before.spaces[mobile].active)

        s = before
        s.spaces[0].active = nil
        was = s.clearToday(in: 0)
        s.putBack(was)
        check(s, "the start page was on screen")
        #expect(s.activeSpace == 0 && s.spaces[0].active == nil)

        s = before
        s.move(b, to: .favorites, in: 0)
        s.activeSpace = mobile
        s.spaces[mobile].active = b
        was = s.clearToday(in: 0)
        s.putBack(was)
        #expect(s.activeSpace == mobile && s.spaces[mobile].active == b, "a favorite is on screen while another space is cleared")

        var other = before
        let all = other.clearToday(in: 0)
        s = cleared
        s.spaces[0].name = "Another"
        s.spaces.append(Space(name: "Private", kind: .private))
        s.activeSpace = s.spaces.count - 1
        s.putBack(all)
        #expect(s.spaces.last!.today.isEmpty && s.spaces.last!.active == nil && s.activeSpace == s.spaces.count - 1, "nothing goes to a private space")
        #expect(today(s) == today(before))
    }

    /// Undo gives back the same tabs, saved with the address they had, in the same place.
    @Test func undoPutsSavedTabsBack() {
        var s = PhoneEdits.phone(after: PhoneEdits.mac([node("Mail"), .folder(name: "Reading", children: [node("News"), node("Blog")])], modified: 1_000, favorites: [node("Music"), node("Radio")], favoritesModified: 900))
        for t in ["News", "Music", "Mail"] { s.tabs[PhoneEdits.id(t, s)]?.url = "https://browsed-away.example.com/" }
        s.trackChanges()
        let before = s, folder = s.spaces[0].pinned[1].id
        for x in [PhoneEdits.id("News", s), PhoneEdits.id("Music", s), PhoneEdits.id("Mail", s), folder] {
            for toToday in [true, false] where !(toToday && x == folder) {
                s = before
                let was = s.saved(x)!
                if toToday { s.move(x, to: .today, in: 0) } else { s.remove(x) }
                s.trackChanges()
                #expect(!s.isSaved(x) && s.tabs[x]?.pinnedURL == nil)
                s.putBack(was)
                s.trackChanges()
                #expect(s.spaces.map(\.pinned) == before.spaces.map(\.pinned) && s.favorites == before.favorites && s.tabs == before.tabs && s.closed.isEmpty && s.spaces[0].today.isEmpty)
            }
        }
    }

    @Test func privateTabsAreNeverSavedOrSynced() {
        var s = samplePhone()
        s.spaces.append(Space(name: "Private", kind: .private))
        s.open("https://secret.example.com/", in: s.spaces.count - 1)
        let saved = String(decoding: try! JSONEncoder().encode(s.withoutPrivateTabs), as: UTF8.self)
        let sent = String(decoding: try! JSONEncoder().encode(s.deviceTabs(name: "x", id: "y")), as: UTF8.self)
        #expect(!saved.contains("secret.example.com") && !sent.contains("secret.example.com") && !sent.contains("Private"))
        s.close(s.spaces.last!.today[0])
        #expect(!s.closed.contains { $0.tab.url.contains("secret") })
    }

    @Test func onlyRealEditsCount() {
        var s = samplePhone()
        s.applyRemote([PhoneEdits.mac([node("New")], modified: 50)])
        #expect(s.spaces[0].pinnedModified == 50)
        let pinned = BrowserState.ids(in: s.spaces[0].pinned)[0]
        s.tabs[pinned]?.title = "Another title"
        s.tabs[pinned]?.url = "https://elsewhere.example.com/"
        var changed = s.trackChanges()
        #expect(!changed && s.spaces[0].pinnedModified == 50)
        s.rename(pinned, to: "Mine")
        changed = s.trackChanges()
        #expect(changed && s.spaces[0].pinnedModified == 52)
        // Another edit while the first is on its way up needs a number of its own, or the Mac would skip it.
        let sent = s.deviceTabs(name: "a", id: "a")
        s.sending(sent)
        s.rename(pinned, to: "Ours")
        s.trackChanges()
        #expect(s.spaces[0].pinnedModified == 54)
    }

    @Test func twoPhonesShareTheMobileSpace() {
        let a = samplePhone()
        var b = BrowserState()
        b.reconcile(with: mobileLast)
        b.trackChanges()
        var edited = a
        let site = edited.open("https://tile.example.com/", in: 3)
        edited.move(site, to: .pinned, in: 3, at: 0)
        edited.trackChanges()
        b.applyRemote([a.deviceTabs(name: "a", id: "a"), edited.deviceTabs(name: "c", id: "c")])
        #expect(b.syncTree(b.spaces[3].pinned) == edited.syncTree(edited.spaces[3].pinned) && b.spaces[3].pinned.count == 7)
    }

    @Test func aNewPhoneJoinsInsteadOfReplacing() {
        var phone = samplePhone()
        let mac = DeviceTabs(device: "Mac", id: "m", updated: 9, spaces: [SyncedSpace(name: "Personal", tree: [node("Mail"), node("New")], kept: [node("Docs")], modified: 50)])
        phone.applyRemote([mac])
        #expect(phone.syncTree(phone.spaces[0].pinned).count == 2, "the same site isn't added twice")
        var other = samplePhone()
        other.applyRemote([DeviceTabs(device: "Mac", id: "m", updated: 9, spaces: [SyncedSpace(name: "Personal", tree: [node("Mail")], modified: 50)])])
        #expect(BrowserState.ids(in: other.spaces[0].pinned).compactMap { other.tabs[$0]?.url } == ["https://mail.example.com/", "https://new.example.com/"])
        #expect(other.spaces[0].pinnedModified > 50, "and the Mac takes the joined list")
    }
}

struct CommandBarTests {
    @Test func bestMatchesFirst() {
        let items = [CommandItem(kind: .history, title: "GitHub", url: "https://github.com/", visits: 40), CommandItem(kind: .tab(1), title: "Pull requests", url: "https://github.com/pulls"),
                     CommandItem(kind: .synced(device: "Mac"), title: "GitHub", url: "https://github.com/"), CommandItem(kind: .saved(2), title: "Mail", url: "https://mail.example.com/")]
        let r = CommandSearch(items).results(for: "git")
        #expect(r.map(\.kind) == [.go(isAddress: false), .history, .tab(1)])
        #expect(CommandSearch(items).results(for: "github.com").first?.kind == .go(isAddress: true))
        #expect(CommandSearch(items).results(for: "").map(\.url) == ["https://github.com/", "https://github.com/pulls", "https://mail.example.com/"], "a site is listed once")
        let many = (0..<40).map { CommandItem(kind: .history, title: "", url: "https://\($0 / 2).example.com/") }
        #expect(CommandSearch(many).results(for: "").map(\.url) == (0..<8).map { "https://\($0).example.com/" })
    }

    @Test func suggestionsComeFromYourEngine() {
        #expect(Suggestions.endpoint(for: "https://www.google.com/search?q=%s", query: "a b")?.absoluteString == "https://suggestqueries.google.com/complete/search?client=firefox&q=a+b")
        #expect(Suggestions.endpoint(for: "https://example.com/?q=%s", query: "a") == nil)
        #expect(Suggestions.parse(Data(#"["a",["a one","a two"],[]]"#.utf8)) == ["a one", "a two"])
    }

    @Test func aTabFromAnotherSpace() {
        var s = samplePhone()
        let a = s.open("https://a.com", in: 0), b = s.open("https://b.com", in: 0)
        s.move(b, to: .kept, in: 0)
        s.activeSpace = 1
        #expect(s.bring(a) == a && s.spaces[1].today.contains(a) && !s.spaces[0].today.contains(a), "one from Today moves")
        let new = s.bring(b)
        #expect(new != b && s.place(of: b)?.space == 0 && s.spaces[1].today.contains(new) && s.tabs[new]?.url == "https://b.com", "a saved one stays")
        #expect(s.bring(new) == new, "it's here already")
    }

    @Test func historyCountsVisits() {
        var h = History()
        h.visit("https://a.com", title: "", now: 100)
        h.visit("https://a.com", title: "A", now: 101)
        h.visit("https://b.com", title: "B", now: 200)
        h.visit("https://a.com", title: "", now: 900)
        #expect(h.entries.map(\.url) == ["https://a.com", "https://b.com"] && h.entries[0].visits == 2 && h.entries[0].title == "A")
        h.visit("about:blank", title: "", now: 1)
        #expect(h.entries.count == 2)
    }
}
