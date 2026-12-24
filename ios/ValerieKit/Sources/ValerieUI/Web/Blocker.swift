#if canImport(UIKit)
import Observation
import ValerieCore
import WebKit
import os

/// Ad blocking: the rules that pages use now, and the lists they come from (`content_blocking.lists` and your own). Rules are only ever
/// swapped for others that WebKit has compiled, so blocking never stops while the lists are refreshed.
@Observable final class Blocker {
    private(set) var rules: [WKContentRuleList] = []
    private(set) var state = AdState()
    private(set) var settings: AdSettings
    /// Lists are being fetched or compiled.
    private(set) var working = false
    /// Told when pages should get other rules.
    @ObservationIgnored var changed: () -> Void = {}
    @ObservationIgnored private let store: Store
    @ObservationIgnored private let folder: URL
    @ObservationIgnored private var job: Task<Void, Never>?
    @ObservationIgnored private var again = false
    @ObservationIgnored private var byHand = false
    @ObservationIgnored private let compiled = WKContentRuleListStore.default()

    /// Test runs with the standard lists don't fetch them.
    private static let test = ProcessInfo.processInfo.environment["VALERIE_PROFILE"] != nil

    init(store: Store, settings: AdSettings) {
        (self.store, self.settings) = (store, settings)
        folder = store.folder.appending(path: "blocklists")
    }

    /// Takes the rules from the last time, or those that came with the app, and looks at the lists once the app has started.
    func begin() {
        job = Task {
            let store = store
            state = await Task.detached { store.data("blocking.json").flatMap { try? JSONDecoder().decode(AdState.self, from: $0) } }.value ?? state
            if let ids = state.made?.ids, let l = await find(ids) { use(l) } else { use(await bundled()) }
            try? await Task.sleep(for: .seconds(Self.test ? 0.5 : 6))
            job = nil
            check()
        }
    }

    func update(_ s: AdSettings) {
        guard s != settings else { return }
        settings = s
        check()
    }

    /// Fetches the lists that are due and compiles what changed. One at a time; a call meanwhile has it look once more.
    func check(byHand: Bool = false) {
        if byHand { (self.byHand, working) = (true, true) }
        guard job == nil else { return again = true }
        job = Task {
            repeat {
                again = false
                let hand = self.byHand
                self.byHand = false
                await run(byHand: hand)
            } while again
            working = false
            job = nil
        }
    }

    private func save() { if let d = try? JSONEncoder().encode(state) { store.write(d, "blocking.json") } }

    private func use(_ l: [WKContentRuleList]) {
        rules = l
        changed()
    }

    private func run(byHand: Bool) async {
        let s = settings
        // In the background there's too little time for it, and memory.
        guard byHand || s.on && UIApplication.shared.applicationState != .background else { return }
        await fetch(s, byHand: byHand)
        guard s == settings else { return again = true }
        let lacks = s.lists.contains { state.lists[$0]?.at == nil }
        if state.made == nil, !s.lists.isEmpty, !s.hasOwn, s.lists.allSatisfy({ state.lists[$0]?.at == nil }) { return }
        let from = s.key(state) + (lacks ? " " + Self.bundleVersion : "")
        guard state.made?.from != from else { return }
        // WebKit's compiler took 420 MB for the standard lists. Zero: the system doesn't say (a simulator).
        let free = os_proc_available_memory()
        guard free == 0 || free > 700_000_000 else { return Log.line("blocking", "too little memory to compile the lists now") }
        guard state.begins(from) || byHand else { return }
        save()
        working = true
        let began = ContinuousClock.now
        do {
            var l: [WKContentRuleList]
            do { l = try await make(s, careful: false) } catch {
                Log.line("blocking", "WebKit refused the lists, trying only the plain filters: \(Self.why(error))")
                l = try await make(s, careful: true)
            }
            // A list that isn't here yet: what came with the app stands in for it.
            if lacks { l += await bundled() }
            let ids = l.compactMap(\.identifier)
            state.ended(.init(from: from, ids: ids))
            if state.bundle?.ids.allSatisfy(ids.contains) == false { state.bundle = nil }
            save()
            use(l)
            for old in await compiled?.availableIdentifiers() ?? [] where !ids.contains(old) { try? await compiled?.removeContentRuleList(forIdentifier: old) }
            Log.line("blocking", "compiled \(l.count) lists in \(ContinuousClock.now - began)")
        } catch {
            Log.line("blocking", "couldn't compile the lists, keeping the rules from before: \(Self.why(error))")
        }
    }

    /// What WebKit says is wrong with a list.
    private static func why(_ e: any Error) -> String { (e as NSError).userInfo[NSHelpAnchorErrorKey] as? String ?? e.localizedDescription }

    // MARK: fetching

    private func fetch(_ s: AdSettings, byHand: Bool) async {
        let now = BrowserState.now(), folder = folder, store = store
        let here = await Task.detached {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var v = URLResourceValues(), f = folder
            v.isExcludedFromBackup = true
            try? f.setResourceValues(v)
            let names = Set((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
            let used = Set(s.lists.map(AdLists.file))
            // After a restart nothing can be read before the first unlock, and then nothing goes either.
            if !store.waitsForUnlock { for n in names.subtracting(used) { try? FileManager.default.removeItem(at: folder.appending(path: n)) } }
            return names
        }.value
        state.lists = state.lists.filter { s.lists.contains($0.key) }
        for l in s.lists where !here.contains(AdLists.file(l)) { state.lists[l]?.at = nil }
        let due = s.lists.filter { byHand || state.isDue($0, days: s.days, now: now) }
        guard !due.isEmpty, byHand || s.downloads != .never && !ProcessInfo.processInfo.isLowPowerModeEnabled && !(Self.test && s.standard) else { return }
        working = true
        for l in due {
            var note = state.lists[l] ?? .init()
            note.asked = now
            do {
                note.title = try await ListDownload.fetch(l, to: folder.appending(path: AdLists.file(l)), quietly: !byHand, wifi: !byHand && s.downloads == .wifi)
                (note.at, note.problem) = (now, nil)
            } catch {
                note.problem = (error as? ListDownload.Problem)?.words ?? error.localizedDescription
                Log.line("blocking", "couldn't fetch a list from \(Routing.site(l)): \(error.localizedDescription)")
            }
            state.lists[l] = note
        }
        save()
    }

    // MARK: compiling

    /// The lists by these names, if WebKit still has them all.
    private func find(_ ids: [String]) async -> [WKContentRuleList]? {
        var out: [WKContentRuleList] = []
        for id in ids {
            guard let l = try? await compiled?.contentRuleList(forIdentifier: id) else { return nil }
            out.append(l)
        }
        return out
    }

    private func compile(_ files: [URL]) async throws -> [WKContentRuleList] {
        var out: [WKContentRuleList] = []
        for f in files {
            let id = f.lastPathComponent
            if let l = await find([id]) { out += l } else {
                let json = try await Task.detached(priority: .utility) { try String(contentsOf: f, encoding: .utf8) }.value
                guard let l = try await compiled?.compileContentRuleList(forIdentifier: id, encodedContentRuleList: json) else { throw CocoaError(.fileNoSuchFile) }
                out.append(l)
            }
            try? FileManager.default.removeItem(at: f)
        }
        return out
    }

    /// Reads the lists that are here and has WebKit compile them.
    private func make(_ s: AdSettings, careful: Bool) async throws -> [WKContentRuleList] {
        let files = s.lists.filter { state.lists[$0]?.at != nil }.map { folder.appending(path: AdLists.file($0)) }
        let work = FileManager.default.temporaryDirectory.appending(path: "ad-rules")
        defer { try? FileManager.default.removeItem(at: work) }
        let ids = try await Task.detached(priority: .utility) {
            try? FileManager.default.removeItem(at: work)
            return try AdLists.write(files, s, careful: careful, to: work)
        }.value
        return try await compile(ids.map { work.appending(path: $0) })
    }

    private static let bundle = Bundle.module.url(forResource: "blocklist.json", withExtension: "zlib")
    private static let bundleVersion = "\(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "") \((try? bundle?.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)"

    /// The rules that came with this version of the app.
    private func bundled() async -> [WKContentRuleList] {
        guard let url = Self.bundle else { return [] }
        if state.bundle?.from == Self.bundleVersion, let ids = state.bundle?.ids, let l = await find(ids) { return l }
        let began = ContinuousClock.now, work = FileManager.default.temporaryDirectory.appending(path: "ad-bundle")
        defer { try? FileManager.default.removeItem(at: work) }
        do {
            let files = try await Task.detached(priority: .utility) { try AdLists.unpack(Data(contentsOf: url), to: work) }.value
            let l = try await compile(files)
            state.bundle = .init(from: Self.bundleVersion, ids: l.compactMap(\.identifier))
            save()
            Log.line("blocking", "compiled the list that came with the app in \(ContinuousClock.now - began)")
            return l
        } catch {
            Log.line("blocking", "couldn't compile the list that came with the app: \(error.localizedDescription)")
            return []
        }
    }
}

/// One filter list on its way to a file. It never holds the whole list in memory, and stops at one that's too big.
private nonisolated final class ListDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    enum Problem: Error {
        case answer(Int), tooBig, notAList, unsafe
        var words: String {
            switch self {
            case .answer(let code): code == 404 ? "There’s no list at this address" : "The website answered with an error (\(code))"
            case .tooBig: "The list is too big for this device"
            case .notAList: "This address has no filter list"
            case .unsafe: "The address leads to one without encryption"
            }
        }
    }

    private let file: FileHandle
    private var size = 0
    private var problem: Problem?
    private var done: CheckedContinuation<Void, any Error>?

    private init(_ f: FileHandle) { file = f }

    /// Returns what the list calls itself.
    static func fetch(_ address: String, to place: URL, quietly: Bool, wifi: Bool) async throws -> String? {
        guard let url = URL(string: address) else { throw Problem.notAList }
        let new = place.appendingPathExtension("new")
        try Data().save(to: new)
        defer { try? FileManager.default.removeItem(at: new) }
        let d = ListDownload(try FileHandle(forWritingTo: new))
        let c = URLSessionConfiguration.ephemeral
        (c.timeoutIntervalForRequest, c.timeoutIntervalForResource) = (30, 180)
        (c.allowsConstrainedNetworkAccess, c.allowsExpensiveNetworkAccess) = (!quietly, !wifi)
        let session = URLSession(configuration: c, delegate: d, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        try await withCheckedThrowingContinuation { k in
            d.done = k
            session.dataTask(with: url).resume()
        }
        let start = try FileHandle(forReadingFrom: new).read(upToCount: 4000) ?? Data()
        guard AdLists.looksRight(start) else { throw Problem.notAList }
        // In one step, so there's always a whole copy.
        guard rename(new.path, place.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
        return AdLists.title(start)
    }

    func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive r: URLResponse, completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        let code = (r as? HTTPURLResponse)?.statusCode ?? 0
        if problem != nil { return completionHandler(.cancel) }
        if code != 200 { problem = .answer(code) } else if r.expectedContentLength > AdLists.most { problem = .tooBig }
        completionHandler(problem == nil ? .allow : .cancel)
    }

    func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        size += data.count
        guard size <= AdLists.most else {
            problem = .tooBig
            return dataTask.cancel()
        }
        do { try file.write(contentsOf: data) } catch { dataTask.cancel() }
    }

    func urlSession(_ s: URLSession, task: URLSessionTask, willPerformHTTPRedirection r: HTTPURLResponse, newRequest: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        if newRequest.url?.scheme == "https" || newRequest.url?.host().map(AdLists.isHere) == true { return completionHandler(newRequest) }
        problem = .unsafe
        completionHandler(nil)
    }

    func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        try? file.close()
        if let e = problem ?? error { done?.resume(throwing: e) } else { done?.resume() }
        done = nil
    }
}
#endif
#if canImport(UIKit)
import Observation
import ValerieCore
import WebKit
import os

/// Ad blocking: the rules that pages use now, and the lists they come from (`content_blocking.lists` and your own). Rules are only ever
/// swapped for others that WebKit has compiled, so blocking never stops while the lists are refreshed.
@Observable final class Blocker {
    private(set) var rules: [WKContentRuleList] = []
    private(set) var state = AdState()
    private(set) var settings: AdSettings
    /// Lists are being fetched or compiled.
    private(set) var working = false
    /// Told when pages should get other rules.
    @ObservationIgnored var changed: () -> Void = {}
    @ObservationIgnored private let store: Store
    @ObservationIgnored private let folder: URL
    @ObservationIgnored private var job: Task<Void, Never>?
    @ObservationIgnored private var again = false
    @ObservationIgnored private var byHand = false
    @ObservationIgnored private let compiled = WKContentRuleListStore.default()

    /// Test runs with the standard lists don't fetch them.
    private static let test = ProcessInfo.processInfo.environment["VALERIE_PROFILE"] != nil

    init(store: Store, settings: AdSettings) {
        (self.store, self.settings) = (store, settings)
        folder = store.folder.appending(path: "blocklists")
    }

    /// Takes the rules from the last time, or those that came with the app, and looks at the lists once the app has started.
    func begin() {
        job = Task {
            let store = store
            state = await Task.detached { store.data("blocking.json").flatMap { try? JSONDecoder().decode(AdState.self, from: $0) } }.value ?? state
            if let ids = state.made?.ids, let l = await find(ids) { use(l) } else { use(await bundled()) }
            try? await Task.sleep(for: .seconds(Self.test ? 0.5 : 6))
            job = nil
            check()
        }
    }

    func update(_ s: AdSettings) {
        guard s != settings else { return }
        settings = s
        check()
    }

    /// Fetches the lists that are due and compiles what changed. One at a time; a call meanwhile has it look once more.
    func check(byHand: Bool = false) {
        if byHand { (self.byHand, working) = (true, true) }
        guard job == nil else { return again = true }
        job = Task {
            repeat {
                again = false
                let hand = self.byHand
                self.byHand = false
                await run(byHand: hand)
            } while again
            working = false
            job = nil
        }
    }

    private func save() { if let d = try? JSONEncoder().encode(state) { store.write(d, "blocking.json") } }

    private func use(_ l: [WKContentRuleList]) {
        rules = l
        changed()
    }

    private func run(byHand: Bool) async {
        let s = settings
        // In the background there's too little time for it, and memory.
        guard byHand || s.on && UIApplication.shared.applicationState != .background else { return }
        await fetch(s, byHand: byHand)
        guard s == settings else { return again = true }
        let lacks = s.lists.contains { state.lists[$0]?.at == nil }
        if state.made == nil, !s.lists.isEmpty, !s.hasOwn, s.lists.allSatisfy({ state.lists[$0]?.at == nil }) { return }
        let from = s.key(state) + (lacks ? " " + Self.bundleVersion : "")
        guard state.made?.from != from else { return }
        // WebKit's compiler took 420 MB for the standard lists. Zero: the system doesn't say (a simulator).
        let free = os_proc_available_memory()
        guard free == 0 || free > 700_000_000 else { return Log.line("blocking", "too little memory to compile the lists now") }
        guard state.begins(from) || byHand else { return }
        save()
        working = true
        let began = ContinuousClock.now
        do {
            var l: [WKContentRuleList]
            do { l = try await make(s, careful: false) } catch {
                Log.line("blocking", "WebKit refused the lists, trying only the plain filters: \(Self.why(error))")
                l = try await make(s, careful: true)
            }
            // A list that isn't here yet: what came with the app stands in for it.
            if lacks { l += await bundled() }
            let ids = l.compactMap(\.identifier)
            state.ended(.init(from: from, ids: ids))
            if state.bundle?.ids.allSatisfy(ids.contains) == false { state.bundle = nil }
            save()
            use(l)
            for old in await compiled?.availableIdentifiers() ?? [] where !ids.contains(old) { try? await compiled?.removeContentRuleList(forIdentifier: old) }
            Log.line("blocking", "compiled \(l.count) lists in \(ContinuousClock.now - began)")
        } catch {
            Log.line("blocking", "couldn't compile the lists, keeping the rules from before: \(Self.why(error))")
        }
    }

    /// What WebKit says is wrong with a list.
    private static func why(_ e: any Error) -> String { (e as NSError).userInfo[NSHelpAnchorErrorKey] as? String ?? e.localizedDescription }

    // MARK: fetching

    private func fetch(_ s: AdSettings, byHand: Bool) async {
        let now = BrowserState.now(), folder = folder, store = store
        let here = await Task.detached {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var v = URLResourceValues(), f = folder
            v.isExcludedFromBackup = true
            try? f.setResourceValues(v)
            let names = Set((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
            let used = Set(s.lists.map(AdLists.file))
            // After a restart nothing can be read before the first unlock, and then nothing goes either.
            if !store.waitsForUnlock { for n in names.subtracting(used) { try? FileManager.default.removeItem(at: folder.appending(path: n)) } }
            return names
        }.value
        state.lists = state.lists.filter { s.lists.contains($0.key) }
        for l in s.lists where !here.contains(AdLists.file(l)) { state.lists[l]?.at = nil }
        let due = s.lists.filter { byHand || state.isDue($0, days: s.days, now: now) }
        guard !due.isEmpty, byHand || s.downloads != .never && !ProcessInfo.processInfo.isLowPowerModeEnabled && !(Self.test && s.standard) else { return }
        working = true
        for l in due {
            var note = state.lists[l] ?? .init()
            note.asked = now
            do {
                note.title = try await ListDownload.fetch(l, to: folder.appending(path: AdLists.file(l)), quietly: !byHand, wifi: !byHand && s.downloads == .wifi)
                (note.at, note.problem) = (now, nil)
            } catch {
                note.problem = (error as? ListDownload.Problem)?.words ?? error.localizedDescription
                Log.line("blocking", "couldn't fetch a list from \(Routing.site(l)): \(error.localizedDescription)")
            }
            state.lists[l] = note
        }
        save()
    }

    // MARK: compiling

    /// The lists by these names, if WebKit still has them all.
    private func find(_ ids: [String]) async -> [WKContentRuleList]? {
        var out: [WKContentRuleList] = []
        for id in ids {
            guard let l = try? await compiled?.contentRuleList(forIdentifier: id) else { return nil }
            out.append(l)
        }
        return out
    }

    private func compile(_ files: [URL]) async throws -> [WKContentRuleList] {
        var out: [WKContentRuleList] = []
        for f in files {
            let id = f.lastPathComponent
            if let l = await find([id]) { out += l } else {
                let json = try await Task.detached(priority: .utility) { try String(contentsOf: f, encoding: .utf8) }.value
                guard let l = try await compiled?.compileContentRuleList(forIdentifier: id, encodedContentRuleList: json) else { throw CocoaError(.fileNoSuchFile) }
                out.append(l)
            }
            try? FileManager.default.removeItem(at: f)
        }
        return out
    }

    /// Reads the lists that are here and has WebKit compile them.
    private func make(_ s: AdSettings, careful: Bool) async throws -> [WKContentRuleList] {
        let files = s.lists.filter { state.lists[$0]?.at != nil }.map { folder.appending(path: AdLists.file($0)) }
        let work = FileManager.default.temporaryDirectory.appending(path: "ad-rules")
        defer { try? FileManager.default.removeItem(at: work) }
        let ids = try await Task.detached(priority: .utility) {
            try? FileManager.default.removeItem(at: work)
            return try AdLists.write(files, s, careful: careful, to: work)
        }.value
        return try await compile(ids.map { work.appending(path: $0) })
    }

    private static let bundle = Bundle.module.url(forResource: "blocklist.json", withExtension: "zlib")
    private static let bundleVersion = "\(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "") \((try? bundle?.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)"

    /// The rules that came with this version of the app.
    private func bundled() async -> [WKContentRuleList] {
        guard let url = Self.bundle else { return [] }
        if state.bundle?.from == Self.bundleVersion, let ids = state.bundle?.ids, let l = await find(ids) { return l }
        let began = ContinuousClock.now, work = FileManager.default.temporaryDirectory.appending(path: "ad-bundle")
        defer { try? FileManager.default.removeItem(at: work) }
        do {
            let files = try await Task.detached(priority: .utility) { try AdLists.unpack(Data(contentsOf: url), to: work) }.value
            let l = try await compile(files)
            state.bundle = .init(from: Self.bundleVersion, ids: l.compactMap(\.identifier))
            save()
            Log.line("blocking", "compiled the list that came with the app in \(ContinuousClock.now - began)")
            return l
        } catch {
            Log.line("blocking", "couldn't compile the list that came with the app: \(error.localizedDescription)")
            return []
        }
    }
}

/// One filter list on its way to a file. It never holds the whole list in memory, and stops at one that's too big.
private nonisolated final class ListDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    enum Problem: Error {
        case answer(Int), tooBig, notAList, unsafe
        var words: String {
            switch self {
            case .answer(let code): code == 404 ? "There’s no list at this address" : "The website answered with an error (\(code))"
            case .tooBig: "The list is too big for this device"
            case .notAList: "This address has no filter list"
            case .unsafe: "The address leads to one without encryption"
            }
        }
    }

    private let file: FileHandle
    private var size = 0
    private var problem: Problem?
    private var done: CheckedContinuation<Void, any Error>?

    private init(_ f: FileHandle) { file = f }

    /// Returns what the list calls itself.
    static func fetch(_ address: String, to place: URL, quietly: Bool, wifi: Bool) async throws -> String? {
        guard let url = URL(string: address) else { throw Problem.notAList }
        let new = place.appendingPathExtension("new")
        try Data().save(to: new)
        defer { try? FileManager.default.removeItem(at: new) }
        let d = ListDownload(try FileHandle(forWritingTo: new))
        let c = URLSessionConfiguration.ephemeral
        (c.timeoutIntervalForRequest, c.timeoutIntervalForResource) = (30, 180)
        (c.allowsConstrainedNetworkAccess, c.allowsExpensiveNetworkAccess) = (!quietly, !wifi)
        let session = URLSession(configuration: c, delegate: d, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        try await withCheckedThrowingContinuation { k in
            d.done = k
            session.dataTask(with: url).resume()
        }
        let start = try FileHandle(forReadingFrom: new).read(upToCount: 4000) ?? Data()
        guard AdLists.looksRight(start) else { throw Problem.notAList }
        // In one step, so there's always a whole copy.
        guard rename(new.path, place.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
        return AdLists.title(start)
    }

    func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive r: URLResponse, completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        let code = (r as? HTTPURLResponse)?.statusCode ?? 0
        if problem != nil { return completionHandler(.cancel) }
        if code != 200 { problem = .answer(code) } else if r.expectedContentLength > AdLists.most { problem = .tooBig }
        completionHandler(problem == nil ? .allow : .cancel)
    }

    func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        size += data.count
        guard size <= AdLists.most else {
            problem = .tooBig
            return dataTask.cancel()
        }
        do { try file.write(contentsOf: data) } catch { dataTask.cancel() }
    }

    func urlSession(_ s: URLSession, task: URLSessionTask, willPerformHTTPRedirection r: HTTPURLResponse, newRequest: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        if newRequest.url?.scheme == "https" || newRequest.url?.host().map(AdLists.isHere) == true { return completionHandler(newRequest) }
        problem = .unsafe
        completionHandler(nil)
    }

    func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        try? file.close()
        if let e = problem ?? error { done?.resume(throwing: e) } else { done?.resume() }
        done = nil
    }
}
#endif
