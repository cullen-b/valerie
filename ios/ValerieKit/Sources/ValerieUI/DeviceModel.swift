#if canImport(UIKit)
import UIKit
import ValerieCore

/// The methods of `Door` in ios/ValerieModel, which the app loads by hand and doesn't link.
@objc private nonisolated protocol ModelDoor: Sendable {
    func state() -> Int
    func warmUp()
    func fits(_ items: [String], topic: String) async throws -> [Int]
    func kind(of titles: [String], among kinds: [String]) async throws -> String
    func facts(_ names: [String], page: String) async throws -> [String]
    func room() async -> Int
    func tokens(in text: String) async throws -> Int
    func answer(_ prompt: String, instructions: String, before: [String], most: Int, stop: Progress, heard: @escaping @Sendable (String) -> Void) async throws -> String
}

/// Apple's model as the app sees it. `couldRun` is all that the app asks before somebody uses it; everything else loads the framework
/// behind it, off the main thread.
enum DeviceModel {
    enum State { case ready, off, downloading, never }
    nonisolated struct Missing: Error {}

    #if DEBUG
    /// For tests: "ready" answers from the words alone, "real" asks the model that's there, any other state is just said.
    private static let test = ProcessInfo.processInfo.environment["VALERIE_MODEL"]
    #else
    private static let test: String? = nil
    #endif
    private static var fake: String? { test == "real" ? nil : test }

    /// Loads the framework the first time, so not on the main thread.
    private nonisolated static let door: (any ModelDoor)? = {
        guard let url = Bundle.main.privateFrameworksURL?.appending(path: "ValerieModel.framework"), Bundle(url: url)?.load() == true,
              let made = NSClassFromString("ValerieModelDoor") as? NSObject.Type else {
            Log.line("model", "ValerieModel.framework couldn't be loaded")
            return nil
        }
        return unsafeBitCast(made.init(), to: (any ModelDoor).self)
    }()
    @concurrent private nonisolated static func open() async throws -> any ModelDoor { if let door { door } else { throw Missing() } }

    /// Apple Intelligence needs 8 GB of memory, which iOS reports as a little less.
    static let couldRun: Bool = {
        if test != nil { return true }
        if #available(iOS 27, *) { return ProcessInfo.processInfo.physicalMemory > 6_900_000_000 }
        return false
    }()

    static func state() async -> State {
        if let fake { return fake == "ready" ? .ready : fake == "off" ? .off : fake == "downloading" ? .downloading : .never }
        return switch await Task.detached(operation: { door?.state() }).value {
        case 0: .ready
        case 1: .off
        case 2: .downloading
        default: .never
        }
    }

    static func warmUp() { if fake == nil { Task.detached { door?.warmUp() } } }

    static func fits(_ items: [String], topic: String) async throws -> [Bool?] {
        if fake != nil {
            let word = topic.split(separator: " ").last?.lowercased() ?? ""
            return items.map { $0.lowercased().contains(word) }
        }
        return try await open().fits(items, topic: topic).map { $0 < 0 ? nil : $0 == 1 }
    }

    static func factNames(for titles: [String]) async throws -> [String] {
        if fake != nil { return PageFacts.kinds[0].facts }
        return PageFacts.kinds[PageFacts.kind(named: try await open().kind(of: titles, among: PageFacts.kinds.map(\.name)))].facts
    }

    static func facts(_ names: [String], page: String) async throws -> [String] {
        if fake != nil {
            let lines = page.split(separator: "\n")
            return names.map { n in lines.first { $0.hasPrefix(n + ": ") }.map { String($0.dropFirst(n.count + 2)) } ?? "not stated" }
        }
        return try await open().facts(names, page: page)
    }

    // MARK: answers. Nothing here knows which model it is or how much it can hold.

    /// Why there's no answer (`Door.answer`).
    enum Trouble: Int, Error { case other, tooLong, refused, language }

    /// Tokens that fit in one question with its answer, and how many each character of this text takes.
    static func measure(_ sample: String) async -> (room: Int, perCharacter: Double) {
        guard fake == nil, let door = try? await open() else { return (4096, 0.25) }
        let room = await door.room(), n = sample.count > 200 ? (try? await door.tokens(in: sample)) ?? 0 : 0
        return (room > 0 ? room : 4096, n > 0 ? Double(n) / Double(sample.count) : 0.3)
    }

    /// The answer so far, again and again until it's whole. Whoever stops listening stops the model.
    static func answer(_ prompt: String, instructions: String, before: [String] = [], most: Int) -> AsyncThrowingStream<String, any Error> {
        AsyncThrowingStream(bufferingPolicy: .bufferingNewest(1)) { out in
            let stop = Progress(), fake = fake != nil
            let work = Task.detached {
                do {
                    if fake { try await standIn(prompt, before) { _ = out.yield($0) } } else {
                        out.yield(try await open().answer(prompt, instructions: instructions, before: before, most: most, stop: stop) { _ = out.yield($0) })
                    }
                    out.finish()
                } catch {
                    let e = error as NSError
                    if !stop.isCancelled { Log.line("model", "no answer: \(e.domain) \(e.code) \(e.localizedDescription)") }
                    out.finish(throwing: e.domain == "ValerieModel" ? Trouble(rawValue: e.code) ?? .other : Trouble.other)
                }
            }
            out.onTermination = { _ in
                stop.cancel()
                work.cancel()
            }
        }
    }

    /// For tests: the page's line with most of the question's words, word by word, after the question before. "Everything" gets the whole page.
    @concurrent private nonisolated static func standIn(_ prompt: String, _ before: [String], heard: (String) -> Void) async throws {
        let split = prompt.components(separatedBy: " QUESTION: "), lines = split[0].split(separator: "\n").map(String.init)
        let question = split.last?.components(separatedBy: "\n").first ?? ""
        let wanted = Set(question.lowercased().split { !$0.isLetter }.filter { $0.count > 3 }.map(String.init))
        let best = lines.max { a, b in
            func score(_ l: String) -> Int { wanted.count { l.lowercased().contains($0) } }
            return score(a) < score(b)
        }
        let said = wanted.contains("everything") ? split[0] : (before.isEmpty ? "" : "After “\(before[before.count - 2])”: ") + (best ?? "")
        var all = ""
        for w in said.split(separator: " ") {
            try await Task.sleep(for: .milliseconds(60))
            all += (all.isEmpty ? "" : " ") + w
            heard(all)
        }
    }

    // MARK: answers. Nothing here knows which model it is or how much it can hold.

    /// Why there's no answer (`Door.answer`).
    enum Trouble: Int, Error { case other, tooLong, refused, language }

    /// Tokens that fit in one question with its answer, and how many each character of this text takes.
    static func measure(_ sample: String) async -> (room: Int, perCharacter: Double) {
        guard fake == nil, let door = try? await open() else { return (4096, 0.25) }
        let room = await door.room(), n = sample.count > 200 ? (try? await door.tokens(in: sample)) ?? 0 : 0
        return (room > 0 ? room : 4096, n > 0 ? Double(n) / Double(sample.count) : 0.3)
    }

    /// The answer so far, again and again until it's whole. Whoever stops listening stops the model.
    static func answer(_ prompt: String, instructions: String, before: [String] = [], most: Int) -> AsyncThrowingStream<String, any Error> {
        AsyncThrowingStream(bufferingPolicy: .bufferingNewest(1)) { out in
            let stop = Progress(), fake = fake != nil
            let work = Task.detached {
                do {
                    if fake { try await standIn(prompt, before) { _ = out.yield($0) } } else {
                        out.yield(try await open().answer(prompt, instructions: instructions, before: before, most: most, stop: stop) { _ = out.yield($0) })
                    }
                    out.finish()
                } catch {
                    let e = error as NSError
                    if !stop.isCancelled { Log.line("model", "no answer: \(e.domain) \(e.code) \(e.localizedDescription)") }
                    out.finish(throwing: e.domain == "ValerieModel" ? Trouble(rawValue: e.code) ?? .other : Trouble.other)
                }
            }
            out.onTermination = { _ in
                stop.cancel()
                work.cancel()
            }
        }
    }

    /// For tests: the page's line with most of the question's words, word by word, after the question before. "Everything" gets the whole page.
    @concurrent private nonisolated static func standIn(_ prompt: String, _ before: [String], heard: (String) -> Void) async throws {
        let split = prompt.components(separatedBy: " QUESTION: "), lines = split[0].split(separator: "\n").map(String.init)
        let question = split.last?.components(separatedBy: "\n").first ?? ""
        let wanted = Set(question.lowercased().split { !$0.isLetter }.filter { $0.count > 3 }.map(String.init))
        let best = lines.max { a, b in
            func score(_ l: String) -> Int { wanted.count { l.lowercased().contains($0) } }
            return score(a) < score(b)
        }
        let said = wanted.contains("everything") ? split[0] : (before.isEmpty ? "" : "After “\(before[before.count - 2])”: ") + (best ?? "")
        var all = ""
        for w in said.split(separator: " ") {
            try await Task.sleep(for: .milliseconds(60))
            all += (all.isEmpty ? "" : " ") + w
            heard(all)
        }
    }
}

extension Browser {
    /// Whether the two jobs of the model on this phone are offered at all.
    var offersModel: Bool {
        config.mobile.onDeviceAI && !device.aiOff && DeviceModel.couldRun && device.noModelIn != UIDevice.current.systemVersion
    }

    /// The model's state, and no more offers when it says there's none for this phone.
    func modelState() async -> DeviceModel.State {
        let s = await DeviceModel.state()
        if s == .never { device.noModelIn = UIDevice.current.systemVersion }
        return s
    }

    /// Why a button or a gesture for the model does nothing here.
    func sayNoModel() {
        say(!config.mobile.onDeviceAI || device.aiOff ? "On-device AI is off in Valerie’s settings" : "This needs iOS 27 and a device with Apple Intelligence")
    }
}
#endif
