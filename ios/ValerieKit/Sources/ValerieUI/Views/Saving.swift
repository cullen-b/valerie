#if canImport(UIKit)
import SwiftUI
import ValerieCore

extension Browser {
    /// The saved tab that stands for the page on screen; nil when the page isn't saved.
    private var savedPage: TabID? {
        // Sites often send you on from the address that was saved; until you go somewhere yourself, it's still that page.
        activeTab.flatMap { state.savedPage(of: $0, atHome: activePage.map { !$0.canGoBack } ?? true) }
    }

    var canSavePage: Bool { activeTab.map { !isPrivate($0) } ?? false }
    var pageSaved: Bool { savedPage != nil }

    /// Saves the page on screen, or takes it out again: a tile in the Mobile space, a pinned tab in the others.
    func savePage() {
        guard canSavePage, let id = activeTab else { return }
        let mobile = space.kind == .mobile
        if let saved = savedPage {
            // Your own tab stays open; a tile that only stands for this page goes.
            withAnimation(Motion.move) { if saved == id { move(id, to: .today) } else { remove(saved) } }
            return
        }
        var done: BrowserState.JustSaved?
        withAnimation(Motion.move) { edit { done = $0.save(id) } }
        guard let done else { return }
        feel(.done)
        say(mobile ? "Saved to \(space.name)" : "Pinned", action: ("Undo", { [weak self] in withAnimation(Motion.move) { self?.edit { $0.undoSave(done) } } }))
    }
}

/// One tap saves the page on screen, and the filled mark says that it is saved. Nothing without a page, or in private tabs.
struct SaveButton: View {
    var width: CGFloat = 44
    var height: CGFloat = 52
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look

    var body: some View {
        if browser.canSavePage {
            let saved = browser.pageSaved, mobile = browser.space.kind == .mobile
            Button { browser.savePage() } label: {
                Image(systemName: (mobile ? "bookmark" : "pin") + (saved ? ".fill" : "")).font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(saved ? look.accentText : look.text)
                    .contentTransition(.symbolEffect(.replace)).target(width, height)
            }
            .contextMenu { ChangeThis("the save button in the bar") }
            .accessibilityLabel(mobile ? (saved ? "Remove from \(browser.space.name)" : "Save to \(browser.space.name)") : (saved ? "Unpin (no longer saved)" : "Pin"))
            .accessibilityIdentifier("save-page")
            .accessibilityAddTraits(saved ? .isSelected : [])
        }
    }
}
#endif
