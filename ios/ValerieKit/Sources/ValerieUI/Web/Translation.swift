#if canImport(UIKit)
import NaturalLanguage
import SwiftUI
import Translation
import ValerieCore

/// A page that's being translated by the system, on the phone.
struct TranslationJob: Equatable {
    var id = UUID()
    var page: TabID
    var words: [String]
    var from: Locale.Language
    var to: Locale.Language
    static func == (a: Self, b: Self) -> Bool { a.id == b.id }
}

extension Browser {
    /// Translates the page where it stands, or puts its own words back.
    func translatePage() {
        guard let page = activePage, page.problem == nil, let url = page.web.url?.absoluteString else { return say("Open a page first") }
        if page.translated { return showOriginal(page) }
        guard #available(iOS 18.0, *) else { return translateElsewhere(url) }
        Task {
            let words = await page.web.ask("return __valerie.texts()")
            let to = Locale.Language(identifier: config.web.translateTo), r = NLLanguageRecognizer()
            r.processString(words.prefix(200).joined(separator: "\n"))
            guard !words.isEmpty, let found = r.dominantLanguage, found != .undetermined else { return say("There’s nothing here to translate") }
            let from = Locale.Language(identifier: found.rawValue), name = Locale.current.localizedString(forIdentifier: config.web.translateTo) ?? config.web.translateTo
            guard from.languageCode != to.languageCode else { return say("This page is already in \(name)") }
            guard await LanguageAvailability().status(from: from, to: to) != .unsupported else { return translateElsewhere(url) }
            say("Translating to \(name)…")
            translating = TranslationJob(page: page.id, words: words, from: from, to: to)
        }
    }

    /// The system can't: the service from the settings does it on its own site.
    private func translateElsewhere(_ url: String) {
        guard let there = config.web.translated(url) else { return say("This language can’t be translated here") }
        open(there, after: activeTab)
    }

    private func showOriginal(_ page: Page) {
        page.translated = false
        translating = nil
        Task { _ = await page.web.ask("__valerie.original()") }
    }

    fileprivate func got(_ words: [String], at: Int, _ job: TranslationJob) async {
        guard translating == job, let page = activePage, page.id == job.page, let json = try? JSONEncoder().encode(words) else { return }
        page.translated = true
        _ = await page.web.ask("__valerie.translated(\(at), \(String(decoding: json, as: UTF8.self)))")
    }

    fileprivate func ended(_ job: TranslationJob, failed: Bool) {
        guard translating == job else { return }
        translating = nil
        if failed {
            feel(.failed)
            say("The page couldn’t be translated")
        } else if let page = activePage {
            feel(.done)
            say("Translated on this \(UIDevice.current.localizedModel)", action: ("Original", { [weak self, weak page] in if let page { self?.showOriginal(page) } }))
        }
    }
}

/// The system only translates for a view on screen, and asks there before it downloads a language.
struct Translates: ViewModifier {
    var browser: Browser

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) { content.modifier(Worker(browser: browser)) } else { content }
    }

    @available(iOS 18.0, *)
    private struct Worker: ViewModifier {
        var browser: Browser

        func body(content: Content) -> some View {
            let job = browser.translating
            content.background {
                if let job {
                    Color.clear.translationTask(TranslationSession.Configuration(source: job.from, target: job.to)) { session in
                        nonisolated(unsafe) let session = session
                        do {
                            // In parts, so that the top of the page changes first.
                            for at in stride(from: 0, to: job.words.count, by: 60) {
                                guard browser.translating == job else { return }
                                let done = try await Self.translate(Array(job.words[at..<min(at + 60, job.words.count)]), session)
                                await browser.got(done, at: at, job)
                            }
                            browser.ended(job, failed: false)
                        } catch {
                            Log.line("translate", "a page wasn't translated: \(error.localizedDescription)")
                            browser.ended(job, failed: true)
                        }
                    }
                    .id(job.id)
                }
            }
        }

        nonisolated private static func translate(_ words: [String], _ session: TranslationSession) async throws -> [String] {
            try await session.translations(from: words.map { TranslationSession.Request(sourceText: $0) }).map(\.targetText)
        }
    }
}
#endif
#if canImport(UIKit)
import NaturalLanguage
import SwiftUI
import Translation
import ValerieCore

/// A page that's being translated by the system, on the phone.
struct TranslationJob: Equatable {
    var id = UUID()
    var page: TabID
    var words: [String]
    var from: Locale.Language
    var to: Locale.Language
    static func == (a: Self, b: Self) -> Bool { a.id == b.id }
}

extension Browser {
    /// Translates the page where it stands, or puts its own words back.
    func translatePage() {
        guard let page = activePage, page.problem == nil, let url = page.web.url?.absoluteString else { return say("Open a page first") }
        if page.translated { return showOriginal(page) }
        guard #available(iOS 18.0, *) else { return translateElsewhere(url) }
        Task {
            let words = await page.web.ask("return __valerie.texts()")
            let to = Locale.Language(identifier: config.web.translateTo), r = NLLanguageRecognizer()
            r.processString(words.prefix(200).joined(separator: "\n"))
            guard !words.isEmpty, let found = r.dominantLanguage, found != .undetermined else { return say("There’s nothing here to translate") }
            let from = Locale.Language(identifier: found.rawValue), name = Locale.current.localizedString(forIdentifier: config.web.translateTo) ?? config.web.translateTo
            guard from.languageCode != to.languageCode else { return say("This page is already in \(name)") }
            guard await LanguageAvailability().status(from: from, to: to) != .unsupported else { return translateElsewhere(url) }
            say("Translating to \(name)…")
            translating = TranslationJob(page: page.id, words: words, from: from, to: to)
        }
    }

    /// The system can't: the service from the settings does it on its own site.
    private func translateElsewhere(_ url: String) {
        guard let there = config.web.translated(url) else { return say("This language can’t be translated here") }
        open(there, after: activeTab)
    }

    private func showOriginal(_ page: Page) {
        page.translated = false
        translating = nil
        Task { _ = await page.web.ask("__valerie.original()") }
    }

    fileprivate func got(_ words: [String], at: Int, _ job: TranslationJob) async {
        guard translating == job, let page = activePage, page.id == job.page, let json = try? JSONEncoder().encode(words) else { return }
        page.translated = true
        _ = await page.web.ask("__valerie.translated(\(at), \(String(decoding: json, as: UTF8.self)))")
    }

    fileprivate func ended(_ job: TranslationJob, failed: Bool) {
        guard translating == job else { return }
        translating = nil
        if failed {
            feel(.failed)
            say("The page couldn’t be translated")
        } else if let page = activePage {
            feel(.done)
            say("Translated on this \(UIDevice.current.localizedModel)", action: ("Original", { [weak self, weak page] in if let page { self?.showOriginal(page) } }))
        }
    }
}

/// The system only translates for a view on screen, and asks there before it downloads a language.
struct Translates: ViewModifier {
    var browser: Browser

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) { content.modifier(Worker(browser: browser)) } else { content }
    }

    @available(iOS 18.0, *)
    private struct Worker: ViewModifier {
        var browser: Browser

        func body(content: Content) -> some View {
            let job = browser.translating
            content.background {
                if let job {
                    Color.clear.translationTask(TranslationSession.Configuration(source: job.from, target: job.to)) { session in
                        nonisolated(unsafe) let session = session
                        do {
                            // In parts, so that the top of the page changes first.
                            for at in stride(from: 0, to: job.words.count, by: 60) {
                                guard browser.translating == job else { return }
                                let done = try await Self.translate(Array(job.words[at..<min(at + 60, job.words.count)]), session)
                                await browser.got(done, at: at, job)
                            }
                            browser.ended(job, failed: false)
                        } catch {
                            Log.line("translate", "a page wasn't translated: \(error.localizedDescription)")
                            browser.ended(job, failed: true)
                        }
                    }
                    .id(job.id)
                }
            }
        }

        nonisolated private static func translate(_ words: [String], _ session: TranslationSession) async throws -> [String] {
            try await session.translations(from: words.map { TranslationSession.Request(sourceText: $0) }).map(\.targetText)
        }
    }
}
#endif
