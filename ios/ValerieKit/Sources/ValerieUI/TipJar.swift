#if canImport(UIKit)
import Observation
import StoreKit
import SwiftUI
import ValerieCore

/// Tips and supporters, sold by Apple. Valerie never sees a name or a card, only that something was bought on this Apple account.
@Observable final class TipJar {
    enum News: Equatable { case thanks, waiting, failed, nothingToRestore }

    /// What Apple has for sale here, by its ID; empty until `look()`, and where nothing is.
    private(set) var products: [String: Product] = [:]
    /// The monthly or yearly support that runs now.
    private(set) var running: Set<String> = []
    private(set) var busy: String?
    var news: News?
    /// TestFlight and development builds sell for nothing.
    private(set) var isTest = false
    @ObservationIgnored private unowned let browser: Browser
    @ObservationIgnored private var listening: Task<Void, Never>?

    init(_ browser: Browser) { self.browser = browser }

    var isOpen: Bool { Tip.once.contains { products[$0] != nil } }

    func amounts() -> [Tip.Amount] { Tip.amounts(Tip.once.compactMap { id in products[id].map { (id, $0.price) } }) }

    /// Hears about purchases that end later, such as one that a parent allows. Runs as long as Valerie does.
    func begin() {
        guard listening == nil else { return }
        listening = Task { [weak self] in for await r in StoreKit.Transaction.updates { await self?.take(r) } }
    }

    /// Asks Apple what there is, once.
    func look() async {
        begin()
        await checkRunning()
        guard products.isEmpty else { return }
        do {
            products = Dictionary(try await Product.products(for: Tip.once + Tip.again).map { ($0.id, $0) }) { $1 }
            if products.isEmpty { Log.line("tips", "the App Store has nothing for sale yet") }
        } catch { Log.line("tips", "asking the App Store failed: \(error)") }
        if case .verified(let t) = try? await AppTransaction.shared { isTest = t.environment != .production }
    }

    func buy(_ id: String, times: Int = 1, with purchase: PurchaseAction) async {
        guard busy == nil, let p = products[id] else { return }
        busy = id
        defer { busy = nil }
        do {
            switch try await purchase(p, options: times > 1 ? [.quantity(times)] : []) {
            case .success(let r):
                if await take(r) { (news, _) = (.thanks, browser.feel(.done)) } else { (news, _) = (.failed, browser.feel(.failed)) }
            case .pending: news = .waiting
            case .userCancelled: break
            @unknown default: break
            }
        } catch {
            Log.line("tips", "a purchase failed: \(error)")
            (news, _) = (.failed, browser.feel(.failed))
        }
    }

    /// For another device or a new install. Apple may ask for the account's password.
    func restore() async {
        busy = "restore"
        defer { busy = nil }
        do { try await AppStore.sync() } catch {
            if case StoreKitError.userCancelled = error { return }
            Log.line("tips", "restoring failed: \(error)")
            news = .failed
            return
        }
        await checkRunning()
        for await case .verified(let t) in StoreKit.Transaction.all where t.revocationDate == nil { if Self.ours(t.productID) { browser.device.supporter = true } }
        news = browser.device.supporter ? .thanks : .nothingToRestore
    }

    private static func ours(_ id: String) -> Bool { (Tip.once + Tip.again).contains(id) }

    @discardableResult private func take(_ r: VerificationResult<StoreKit.Transaction>) async -> Bool {
        guard case .verified(let t) = r else {
            Log.line("tips", "a purchase isn't signed by Apple")
            return false
        }
        if Self.ours(t.productID), t.revocationDate == nil { browser.device.supporter = true }
        await t.finish()
        await checkRunning()
        return true
    }

    private func checkRunning() async {
        var now = Set<String>()
        for await case .verified(let t) in StoreKit.Transaction.currentEntitlements where Tip.again.contains(t.productID) { now.insert(t.productID) }
        if now != running { running = now }
        if !now.isEmpty { browser.device.supporter = true }
    }
}
#endif
