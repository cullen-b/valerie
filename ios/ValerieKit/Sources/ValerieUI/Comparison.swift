#if canImport(UIKit)
import Observation
import UIKit
import ValerieCore
import WebKit

/// The same facts from a few tabs, read off their pages one after another by the model on this device.
@Observable final class Comparison {
    static let most = 5

    let tabs: [TabID]
    /// What's compared: what you typed, or what suits this kind of page.
    private(set) var names: [String]
    /// Each tab's facts in the order of `names`, nil where its page doesn't say.
    private(set) var facts: [TabID: [String?]] = [:]
    /// The tab being read; nil when it's done.
    private(set) var reading: TabID?
    private(set) var failed = false
    @ObservationIgnored private var work: Task<Void, Never>?

    init(_ tabs: [TabID], names: [String], in browser: Browser) {
        (self.tabs, self.names, reading) = (tabs, names, tabs.first)
        work = Task { [weak self, weak browser] in
            do {
                if names.isEmpty {
                    let titles = tabs.compactMap { browser?.state.tabs[$0]?.displayTitle }
                    let found = try await DeviceModel.factNames(for: titles)
                    self?.names = found
                }
                for id in tabs {
                    guard let self, let browser, !Task.isCancelled else { return }
                    reading = id
                    guard browser.state.tabs[id] != nil else { continue }
                    let text = PageFacts.relevant(await Self.text(of: browser.page(id)), names: self.names)
                    guard !Task.isCancelled else { return }
                    guard text.count > 40 else { continue }
                    let said = try await DeviceModel.facts(self.names, page: text)
                    facts[id] = said.map { PageFacts.checked($0, on: text) }
                }
            } catch {
                guard !Task.isCancelled else { return }
                self?.failed = true
                Log.line("model", "comparing tabs stopped: \((error as NSError).domain) \((error as NSError).code)")
            }
            self?.reading = nil
        }
    }

    func stop() { work?.cancel() }

    /// Facts that at least one page states.
    var rows: [Int] { names.indices.filter { i in facts.values.contains { $0.indices.contains(i) && $0[i] != nil } } }

    func fact(_ i: Int, of id: TabID) -> String? { facts[id].flatMap { $0.indices.contains(i) ? $0[i] : nil } }

    /// What a page says from its heading on, once it's loaded: 20 seconds at most.
    private static func text(of page: Page) async -> String {
        if page.web.bounds.width < 1 { page.web.frame.size = page.browser?.activePage?.web.bounds.size ?? UIScreen.main.bounds.size }
        let end = ContinuousClock.now + .seconds(20)
        while ContinuousClock.now < end, !Task.isCancelled, page.problem == nil, page.web.url == nil || page.web.isLoading { try? await Task.sleep(for: .milliseconds(200)) }
        // Shops often fill in the price a moment after the page.
        try? await Task.sleep(for: .milliseconds(600))
        return await page.web.ask("""
        const all = document.body?.innerText ?? '', head = document.querySelector('h1')?.innerText.trim() ?? '';
        const at = head.length > 3 ? all.indexOf(head) : -1;
        return [document.title + '\\n' + (at > 0 && at < all.length / 2 ? all.slice(at) : all).slice(0, 200000)];
        """).first ?? ""
    }

    /// For notes or a message, and it stays a table in a spreadsheet.
    func copied(in state: BrowserState) -> String {
        let head = [""] + rows.map { names[$0] }
        let lines = tabs.compactMap { id in state.tabs[id].map { t in [t.displayTitle] + rows.map { fact($0, of: id) ?? "" } + [t.url] } }
        return ([head] + lines).map { $0.joined(separator: "\t") }.joined(separator: "\n")
    }
}

extension Browser {
    /// Tabs that can be compared: the page you're on, then the others in this space.
    var comparable: [TabID] {
        var seen = Set<TabID>()
        return ((activeTab.map { [$0] } ?? []) + listed).filter { state.tabs[$0]?.url.hasPrefix("http") == true && seen.insert($0).inserted }
    }

    func compareTabs() {
        guard offersModel else { return sayNoModel() }
        guard comparable.count > 1 || comparison != nil else { return say("Open two or more pages to compare them") }
        sheet = .compare
    }

    /// Shows where a page says something.
    func showFact(_ words: String, in id: TabID) {
        sheet = nil
        showTabs(false)
        go(to: id)
        let web = page(id).web
        Task {
            try? await Task.sleep(for: .milliseconds(450))
            for _ in 0..<50 where web.isLoading || web.url == nil { try? await Task.sleep(for: .milliseconds(200)) }
            guard activeTab == id else { return }
            web.find(words, configuration: WKFindConfiguration()) { _ in }
        }
    }
}
#endif
