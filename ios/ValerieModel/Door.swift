import Foundation

/// The way in for the app, which loads this framework only when somebody uses the model and links nothing of it. That's what keeps the
/// hundreds of libraries behind Apple's model out of every launch. `ModelDoor` in ValerieUI/DeviceModel.swift has the same methods.
@objc(ValerieModelDoor) final class Door: NSObject {
    private struct Missing: Error {}

    /// 0 ready, 1 Apple Intelligence is off, 2 still downloading, 3 there's none here.
    @objc func state() -> Int {
        guard #available(iOS 27, *) else { return 3 }
        return switch LocalModel.state {
        case .ready: 0
        case .off: 1
        case .downloading: 2
        case .never: 3
        }
    }

    @objc func warmUp() { if #available(iOS 27, *) { LocalModel.warmUp() } }

    /// 1 fits, 0 doesn't, -1 no answer.
    @objc func fits(_ items: [String], topic: String) async throws -> [Int] {
        guard #available(iOS 27, *) else { throw Missing() }
        return try await LocalModel.fits(items, topic: topic).map { $0.map { $0 ? 1 : 0 } ?? -1 }
    }

    @objc func kind(of titles: [String], among kinds: [String]) async throws -> String {
        guard #available(iOS 27, *) else { throw Missing() }
        return try await LocalModel.kind(of: titles, among: kinds)
    }

    @objc func facts(_ names: [String], page: String) async throws -> [String] {
        guard #available(iOS 27, *) else { throw Missing() }
        return try await LocalModel.facts(names, page: page)
    }

    /// Tokens that fit in one question and its answer, 0 while there's no model.
    @objc func room() async -> Int { if #available(iOS 27, *) { LocalModel.room } else { 0 } }

    @objc func tokens(in text: String) async throws -> Int {
        guard #available(iOS 27, *) else { throw Missing() }
        return try await LocalModel.tokens(in: text)
    }

    /// One answer, told in pieces. A task's end doesn't come through this door, so `stop` is what ends it. Its errors have the domain
    /// "ValerieModel" and the codes of `LocalModel.code`, so that whatever model is in here says the same.
    @objc func answer(_ prompt: String, instructions: String, before: [String], most: Int, stop: Progress, heard: @escaping @Sendable (String) -> Void) async throws -> String {
        guard #available(iOS 27, *) else { throw Missing() }
        let work = Task {
            do { return try await LocalModel.answer(prompt, instructions: instructions, before: before, most: most, heard: heard) } catch let e where !(e is CancellationError) {
                throw NSError(domain: "ValerieModel", code: LocalModel.code(e), userInfo: [NSLocalizedDescriptionKey: String(describing: type(of: e))])
            }
        }
        stop.cancellationHandler = { work.cancel() }
        if stop.isCancelled { work.cancel() }
        defer { stop.cancellationHandler = nil }
        return try await work.value
    }
}
