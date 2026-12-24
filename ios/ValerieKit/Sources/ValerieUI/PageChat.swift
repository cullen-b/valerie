#if canImport(UIKit)
import Observation
import UIKit
import ValerieCore

/// Questions about one page, answered by the model on this device from the page's text as it was when you began. It lives as long as its
/// sheet: nothing of it is written down.
@Observable final class PageChat {
    struct Turn: Identifiable {
        enum State: Equatable { case reading(part: Int, of: Int), writing, done, stopped, failed(DeviceModel.Trouble) }
        /// What the answer didn't look at.
        enum Missed: Equatable { case parts, rest(percent: Int) }
        let id = UUID()
        /// What you see, and what the model is asked.
        let label, question: String
        let wholePage: Bool
        var answer = ""
        var state = State.writing
        var missed: Missed?
    }

    private(set) var turns: [Turn] = []
    /// Nil until the page is read.
    private(set) var parts: PageParts?
    private(set) var ideas: [String] = []
    var busy: Bool { work != nil }
    @ObservationIgnored private var size = (room: 4096, perCharacter: 0.3)
    private var work: Task<Void, Never>?

    /// Tokens kept free for an answer, and for the instructions around the page.
    private static let answer = 600, around = 450
    /// One question reads at most this many tokens of a long page: more takes seconds longer and rarely answers better.
    private static let reads = 3500
    /// A summary goes through at most this many pieces.
    private static let pieces = 10

    func read(_ page: Page) async {
        guard parts == nil else { return }
        let title = page.web.title.flatMap { $0.isEmpty ? nil : $0 } ?? page.site ?? "", article = await page.article()
        let said = await page.web.ask("const t = document.body?.innerText ?? ''; return [t.slice(0, 300000), String(Math.max(0, t.length - 300000))]")
        let made = await Self.made(title, article, said.first ?? "", beyond: said.last.flatMap(Int.init) ?? 0)
        size = await DeviceModel.measure(made.parts.sample)
        (parts, ideas) = made
    }

    @concurrent private nonisolated static func made(_ title: String, _ article: Article?, _ text: String, beyond: Int) async -> (parts: PageParts, ideas: [String]) {
        let p = PageParts(title: title, article: article, text: text, beyond: beyond)
        return (p, p.ideas)
    }

    func ask(_ question: String, label: String? = nil, wholePage: Bool = false) {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !busy, let parts, !q.isEmpty else { return }
        // Longer ones would leave no room for the page.
        turns.append(Turn(label: label ?? q, question: String(q.prefix(1000)), wholePage: wholePage))
        let i = turns.count - 1
        work = Task {
            await answer(i, from: parts)
            work = nil
        }
    }

    func stop() { work?.cancel() }

    private func answer(_ i: Int, from parts: PageParts) async {
        var end = Turn.State.done
        do {
            // Its count of tokens is a guess until the model has it all, so there's another try with less.
            var share = 1.0
            while true {
                do {
                    try await attempt(i, parts, share)
                    break
                } catch DeviceModel.Trouble.tooLong where share > 0.3 { share *= 0.6 }
            }
            if turns[i].answer.isEmpty { end = .failed(.other) }
        } catch { end = .failed(error as? DeviceModel.Trouble ?? .other) }
        turns[i].state = Task.isCancelled ? .stopped : end
        if turns[i].state == .done { UIAccessibility.post(notification: .announcement, argument: String(PagePrompt.styled(turns[i].answer).characters)) }
    }

    private func attempt(_ i: Int, _ parts: PageParts, _ share: Double) async throws {
        let turn = turns[i], mark = PagePrompt.mark(), told = PagePrompt.instructions(mark)
        // The last three questions with what was answered. The page's text itself comes anew each time, with the parts that fit.
        let before = turns[..<i].filter { !$0.answer.isEmpty }.suffix(3).flatMap { [$0.question, String($0.answer.prefix(700))] }
        let taken = Double(before.reduce(turn.question.count) { $0 + $1.count }) * size.perCharacter
        let free = max(500, Double(size.room - Self.answer - Self.around) - taken) * 0.9 * share
        func characters(_ tokens: Double) -> Int { Int(tokens / size.perCharacter) }

        var wholePage = turn.wholePage
        if !wholePage { wholePage = await Self.wantsAll(turn.question, parts) }
        if wholePage {
            let all = parts.inTurn(room: characters(free), most: Self.pieces)
            if all.texts.count > 1 {
                var notes: [String] = [], read = all.share
                for (n, text) in all.texts.enumerated() {
                    turns[i].state = .reading(part: n + 1, of: all.texts.count)
                    do {
                        notes.append(try await say(PagePrompt.notes(on: text, title: parts.title, mark), told, most: min(200, Int(free) / all.texts.count)) { _ in })
                    } catch DeviceModel.Trouble.refused {
                        // One part that the model won't touch doesn't spoil the others, but you hear about it.
                        read -= all.share / Double(all.texts.count)
                    }
                }
                guard !notes.isEmpty else { throw DeviceModel.Trouble.refused }
                turns[i].state = .writing
                turns[i].missed = read < 0.99 ? .rest(percent: max(1, Int(read * 100))) : nil
                _ = try await say(PagePrompt.ask(turn.question, ofNotes: notes, title: parts.title, mark), told, before, most: Self.answer) { turns[i].answer = $0 }
                return
            }
        }
        let pick = await Self.fitting(turn.question, Array(before.suffix(2)), parts, room: characters(wholePage ? free : min(free, Double(Self.reads) * share)))
        turns[i].missed = pick.whole ? nil : .parts
        _ = try await say(PagePrompt.ask(turn.question, of: pick.texts[0], title: parts.title, whole: pick.whole, mark), told, before, most: Self.answer) { turns[i].answer = $0 }
    }

    private func say(_ prompt: String, _ told: String, _ before: [String] = [], most: Int, heard: (String) -> Void) async throws -> String {
        var all = ""
        for try await so in DeviceModel.answer(prompt, instructions: told, before: before, most: most) {
            all = so
            heard(so)
        }
        try Task.checkCancellation()
        return all
    }

    // Counting the words of a long page takes a moment, so not on the main thread.
    @concurrent private nonisolated static func wantsAll(_ q: String, _ p: PageParts) async -> Bool { p.wantsAll(q) }
    @concurrent private nonisolated static func fitting(_ q: String, _ earlier: [String], _ p: PageParts, room: Int) async -> PageParts.Pick { p.fitting(q, after: earlier, room: room) }
}

extension Browser {
    var canAskPage: Bool { config.mobile.asksPage && offersModel }

    func askPage() {
        guard config.mobile.asksPage else { return say("Asking about pages is off in Valerie’s settings") }
        guard offersModel else { return sayNoModel() }
        guard let page = activePage, page.web.url != nil, page.problem == nil, !page.isFile else { return say("Open a page first") }
        sheet = .askPage
    }
}
#endif
#if canImport(UIKit)
import Observation
import UIKit
import ValerieCore

/// Questions about one page, answered by the model on this device from the page's text as it was when you began. It lives as long as its
/// sheet: nothing of it is written down.
@Observable final class PageChat {
    struct Turn: Identifiable {
        enum State: Equatable { case reading(part: Int, of: Int), writing, done, stopped, failed(DeviceModel.Trouble) }
        /// What the answer didn't look at.
        enum Missed: Equatable { case parts, rest(percent: Int) }
        let id = UUID()
        /// What you see, and what the model is asked.
        let label, question: String
        let wholePage: Bool
        var answer = ""
        var state = State.writing
        var missed: Missed?
    }

    private(set) var turns: [Turn] = []
    /// Nil until the page is read.
    private(set) var parts: PageParts?
    private(set) var ideas: [String] = []
    var busy: Bool { work != nil }
    @ObservationIgnored private var size = (room: 4096, perCharacter: 0.3)
    private var work: Task<Void, Never>?

    /// Tokens kept free for an answer, and for the instructions around the page.
    private static let answer = 600, around = 450
    /// One question reads at most this many tokens of a long page: more takes seconds longer and rarely answers better.
    private static let reads = 3500
    /// A summary goes through at most this many pieces.
    private static let pieces = 10

    func read(_ page: Page) async {
        guard parts == nil else { return }
        let title = page.web.title.flatMap { $0.isEmpty ? nil : $0 } ?? page.site ?? "", article = await page.article()
        let said = await page.web.ask("const t = document.body?.innerText ?? ''; return [t.slice(0, 300000), String(Math.max(0, t.length - 300000))]")
        let made = await Self.made(title, article, said.first ?? "", beyond: said.last.flatMap(Int.init) ?? 0)
        size = await DeviceModel.measure(made.parts.sample)
        (parts, ideas) = made
    }

    @concurrent private nonisolated static func made(_ title: String, _ article: Article?, _ text: String, beyond: Int) async -> (parts: PageParts, ideas: [String]) {
        let p = PageParts(title: title, article: article, text: text, beyond: beyond)
        return (p, p.ideas)
    }

    func ask(_ question: String, label: String? = nil, wholePage: Bool = false) {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !busy, let parts, !q.isEmpty else { return }
        // Longer ones would leave no room for the page.
        turns.append(Turn(label: label ?? q, question: String(q.prefix(1000)), wholePage: wholePage))
        let i = turns.count - 1
        work = Task {
            await answer(i, from: parts)
            work = nil
        }
    }

    func stop() { work?.cancel() }

    private func answer(_ i: Int, from parts: PageParts) async {
        var end = Turn.State.done
        do {
            // Its count of tokens is a guess until the model has it all, so there's another try with less.
            var share = 1.0
            while true {
                do {
                    try await attempt(i, parts, share)
                    break
                } catch DeviceModel.Trouble.tooLong where share > 0.3 { share *= 0.6 }
            }
            if turns[i].answer.isEmpty { end = .failed(.other) }
        } catch { end = .failed(error as? DeviceModel.Trouble ?? .other) }
        turns[i].state = Task.isCancelled ? .stopped : end
        if turns[i].state == .done { UIAccessibility.post(notification: .announcement, argument: String(PagePrompt.styled(turns[i].answer).characters)) }
    }

    private func attempt(_ i: Int, _ parts: PageParts, _ share: Double) async throws {
        let turn = turns[i], mark = PagePrompt.mark(), told = PagePrompt.instructions(mark)
        // The last three questions with what was answered. The page's text itself comes anew each time, with the parts that fit.
        let before = turns[..<i].filter { !$0.answer.isEmpty }.suffix(3).flatMap { [$0.question, String($0.answer.prefix(700))] }
        let taken = Double(before.reduce(turn.question.count) { $0 + $1.count }) * size.perCharacter
        let free = max(500, Double(size.room - Self.answer - Self.around) - taken) * 0.9 * share
        func characters(_ tokens: Double) -> Int { Int(tokens / size.perCharacter) }

        var wholePage = turn.wholePage
        if !wholePage { wholePage = await Self.wantsAll(turn.question, parts) }
        if wholePage {
            let all = parts.inTurn(room: characters(free), most: Self.pieces)
            if all.texts.count > 1 {
                var notes: [String] = [], read = all.share
                for (n, text) in all.texts.enumerated() {
                    turns[i].state = .reading(part: n + 1, of: all.texts.count)
                    do {
                        notes.append(try await say(PagePrompt.notes(on: text, title: parts.title, mark), told, most: min(200, Int(free) / all.texts.count)) { _ in })
                    } catch DeviceModel.Trouble.refused {
                        // One part that the model won't touch doesn't spoil the others, but you hear about it.
                        read -= all.share / Double(all.texts.count)
                    }
                }
                guard !notes.isEmpty else { throw DeviceModel.Trouble.refused }
                turns[i].state = .writing
                turns[i].missed = read < 0.99 ? .rest(percent: max(1, Int(read * 100))) : nil
                _ = try await say(PagePrompt.ask(turn.question, ofNotes: notes, title: parts.title, mark), told, before, most: Self.answer) { turns[i].answer = $0 }
                return
            }
        }
        let pick = await Self.fitting(turn.question, Array(before.suffix(2)), parts, room: characters(wholePage ? free : min(free, Double(Self.reads) * share)))
        turns[i].missed = pick.whole ? nil : .parts
        _ = try await say(PagePrompt.ask(turn.question, of: pick.texts[0], title: parts.title, whole: pick.whole, mark), told, before, most: Self.answer) { turns[i].answer = $0 }
    }

    private func say(_ prompt: String, _ told: String, _ before: [String] = [], most: Int, heard: (String) -> Void) async throws -> String {
        var all = ""
        for try await so in DeviceModel.answer(prompt, instructions: told, before: before, most: most) {
            all = so
            heard(so)
        }
        try Task.checkCancellation()
        return all
    }

    // Counting the words of a long page takes a moment, so not on the main thread.
    @concurrent private nonisolated static func wantsAll(_ q: String, _ p: PageParts) async -> Bool { p.wantsAll(q) }
    @concurrent private nonisolated static func fitting(_ q: String, _ earlier: [String], _ p: PageParts, room: Int) async -> PageParts.Pick { p.fitting(q, after: earlier, room: room) }
}

extension Browser {
    var canAskPage: Bool { config.mobile.asksPage && offersModel }

    func askPage() {
        guard config.mobile.asksPage else { return say("Asking about pages is off in Valerie’s settings") }
        guard offersModel else { return sayNoModel() }
        guard let page = activePage, page.web.url != nil, page.problem == nil, !page.isFile else { return say("Open a page first") }
        sheet = .askPage
    }
}
#endif
