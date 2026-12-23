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
