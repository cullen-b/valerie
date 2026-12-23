#if canImport(UIKit)
import Observation
import UIKit
import ValerieCore
import WebKit

/// Hides what you didn't ask for in the list on a page, a few items ahead of where you read, until you leave that page.
@Observable final class PageFilter {
    enum State { case working, resting, paused, stuck }

    let typed: String
    let wish: PageWish
    private(set) var hidden = 0
    private(set) var state = State.working
    /// Hidden items are back, dimmed.
    private(set) var showing = false
    @ObservationIgnored private weak var page: Page?
    @ObservationIgnored private let place: String
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var judged = 0
    /// A feed without an end would keep the model busy for as long as you scroll.
    @ObservationIgnored private var allowance = 300

    init(_ typed: String, priced: Bool, on page: Page) {
        (self.typed, wish, self.page, place) = (typed, PageWish(typed, priced: priced), page, Self.place(page.web.url))
        goOn()
    }

    /// The list on a page: how many items it has, and whether they have prices.
    static func look(at page: Page) async -> (count: Int, priced: Bool) {
        let found = await page.web.ask(script + "\nreturn valerieList.look()")
        return (found.first.flatMap(Int.init) ?? 0, found.last == "priced")
    }

    private static let script = Bundle.module.url(forResource: "page-list", withExtension: "js").flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
    private static func place(_ u: URL?) -> String { (u?.host() ?? "") + (u?.path() ?? "") }

    /// The next page of the same results keeps the filter; any other page ends it.
    func moved() { if let page, Self.place(page.web.url) != place { end() } }

    func end() {
        work?.cancel()
        guard let page else { return }
        page.filter = nil
        Task { _ = await page.web.ask("globalThis.valerieList?.end(); return []") }
    }

    func show(_ on: Bool) {
        showing = on
        Task { [page] in _ = await page?.web.ask("globalThis.valerieList?.show(\(on)); return []") }
    }

    func goOn() {
        work?.cancel()
        (allowance, state) = (judged + 300, .working)
        work = Task { [weak self] in
            while !Task.isCancelled, let pause = await self?.step() {
                if pause > 0 { try? await Task.sleep(for: .seconds(pause)) }
            }
        }
    }

    @ObservationIgnored private var refusals = 0

    /// One batch. Returns the seconds until the next one, or nil when it stops.
    private func step() async -> Double? {
        guard let page else { return nil }
        guard page.web.window != nil, UIApplication.shared.applicationState == .active, !page.loading || page.painted else { return 1 }
        if judged >= allowance { state = .paused; return nil }
        let found = await page.web.ask("return globalThis.valerieList ? valerieList.take(\(wish.topic.isEmpty ? 40 : 10)) : ['gone']")
        if Task.isCancelled { return nil }
        if found == ["gone"] {
            // A new document: the next page of results, or the same one loaded again.
            _ = await Self.look(at: page)
            if showing { show(true) }
            hidden = 0
            return 0.3
        }
        let items = found.compactMap { f in f.firstIndex(of: "\n").map { (id: String(f[..<$0]), words: String(f[f.index(after: $0)...])) } }
        guard !items.isEmpty else {
            if state != .resting { state = .resting }
            return 1.5
        }
        if state != .working { state = .working }
        judged += items.count
        let ask = items.filter { wish.needsModel($0.words) }
        var answers: [String: Bool] = [:]
        if !ask.isEmpty {
            guard let said = try? await DeviceModel.fits(ask.map(\.words), topic: wish.topic), !Task.isCancelled else {
                if !Task.isCancelled { state = .stuck }
                return nil
            }
            for (i, a) in zip(ask, said) { answers[i.id] = a }
            // One odd item gets no answer; a whole batch without any means that the model isn't answering.
            refusals = ask.count > 2 && answers.isEmpty ? refusals + 1 : 0
            if refusals > 1 {
                (state, refusals) = (.stuck, 0)
                Log.line("model", "no answers for two batches of a page's list")
                return nil
            }
        }
        let go = items.filter { !wish.keeps($0.words, fits: answers[$0.id]) }.map(\.id)
        if !go.isEmpty {
            let count = await page.web.ask("return globalThis.valerieList ? await valerieList.hide([\(go.joined(separator: ","))]) : []")
            if !Task.isCancelled, let n = count.first.flatMap(Int.init) { hidden = n }
        }
        return 0
    }
}

extension Browser {
    /// Opens the small sheet, or starts at once with what you typed in the search field.
    func filterPage(_ typed: String = "") {
        guard offersModel else { return sayNoModel() }
        guard let page = activePage, page.web.url != nil, page.problem == nil else { return say("Open a page first") }
        filterText = typed.isEmpty ? page.filter?.typed ?? "" : typed
        guard !typed.isEmpty else { return sheet = .filter }
        Task {
            guard await modelState() == .ready else { return sheet = .filter }
            let list = await PageFilter.look(at: page)
            if list.count > 0 { startFilter(typed, priced: list.priced, on: page) } else { sheet = .filter }
        }
    }

    func startFilter(_ typed: String, priced: Bool, on page: Page) {
        page.filter?.end()
        page.filter = PageFilter(typed, priced: priced, on: page)
        page.barHidden = false
    }
}
#endif
