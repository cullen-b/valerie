#if canImport(UIKit)
import Observation
import SwiftUI
import ValerieCore

/// Decides when to sync and tells the interface how it went. The work itself happens in `SyncEngine`, off the main thread.
@Observable final class SyncController {
    enum Status: Equatable { case off, idle, working, locked, failed(String) }

    private(set) var status = Status.off
    private(set) var unlocking = false
    /// The repo as last read has no passphrase, so nothing in it can prove that it's from you.
    private(set) var needsPassphrase = false
    /// Where the saved logins would go, as `SyncReading.home`, while they wait for your yes.
    private(set) var loginsWait: String?
    @ObservationIgnored private weak var question: UIAlertController?
    @ObservationIgnored private var asking: Task<Void, Never>?
    let githubClientID: String
    @ObservationIgnored private unowned let browser: Browser
    @ObservationIgnored private let keychain = Keychain()
    @ObservationIgnored private var engine: SyncEngine?
    @ObservationIgnored private var keyFile: Crypt.KeyFile?
    @ObservationIgnored private var waiting: Task<Void, Never>?
    @ObservationIgnored private var running: Task<Void, Never>?
    @ObservationIgnored private let folder: URL?
    @ObservationIgnored private var failures = 0

    private static let account = "github"

    /// The repo's key, once this device has the passphrase. The key file (which holds no secret) is remembered, so that a
    /// notification can be read before the first sync of the day.
    var key: Crypt.Key? {
        guard isOn, let kf = keyFile ?? browser.store.load(Crypt.KeyFile.self, "key-file.json") else { return nil }
        return keychain.get(Crypt.keyService, kf.salt).flatMap(Crypt.unhex).flatMap { Crypt.fits(kf, $0) ? $0 : nil }
    }

    init(browser: Browser, folder: URL?, githubClientID: String) {
        (self.browser, self.folder, self.githubClientID) = (browser, folder, githubClientID)
        connectIfPossible()
    }

    /// Which repo the state was merged with. GitHub's names ignore case.
    private var place: String { folder?.path ?? browser.device.repo?.lowercased() ?? "" }
    var repo: String? { folder?.lastPathComponent ?? browser.device.repo }
    var isOn: Bool { engine != nil }
    var deviceName: String { browser.device.name.isEmpty ? UIDevice.current.name : browser.device.name }

    func connectIfPossible() {
        let backend: (any SyncBackend)? = if let folder {
            FolderSyncBackend(folder: folder)
        } else if let repo = browser.device.repo, let token = keychain.get(Keychain.githubService, Self.account) {
            GitHubSyncBackend(api: GitHubAPI(token: token), repo: repo, cache: browser.store.folder.appending(path: "sync"))
        } else {
            nil
        }
        keychain.keepOutOfBackups(Keychain.githubService, Self.account)
        // Signed out and not back in before the app closed: that's the same as having stopped.
        if folder == nil, browser.device.repo == nil, !browser.store.waitsForUnlock { browser.forgetSync() }
        engine = backend.map { SyncEngine(backend: $0, secrets: keychain, deviceID: browser.device.id) }
        status = engine == nil ? .off : .idle
    }

    /// The token is checked by listing the repos it can reach, the one Valerie makes first.
    func repos(token: String) async throws -> [GitHubAPI.Repo] {
        try await GitHubAPI(token: token).repos().sorted { a, _ in a.full_name.hasSuffix("/valerie-sync") }
    }

    func look(at repo: String, token: String) async throws -> GitHubAPI.Look { try await GitHubAPI(token: token).look(at: repo) }

    func connect(token: String, repo: String) async {
        await running?.value
        keychain.set(Keychain.githubService, Self.account, token, synced: false)
        browser.device.repo = repo
        connectIfPossible()
        await run()
        feelResult(locked: .done)
    }

    /// Stops syncing. Connecting again, to the same repo too, is like the first time.
    func disconnect() {
        signOut()
        browser.forgetSync()
    }

    /// Makes room for another token. With the same repo, sync goes on where it was.
    func signOut() {
        keychain.set(Keychain.githubService, Self.account, nil, synced: false)
        browser.device.repo = nil
        waiting?.cancel()
        asking?.cancel()
        engine = nil
        status = .off
        loginsWait = nil
        browser.forgetDevices()
        keyFile = nil
        browser.store.write(nil, "key-file.json")
        browser.agents.stop()
        try? FileManager.default.removeItem(at: browser.store.folder.appending(path: "sync"))
    }

    func unlock(_ passphrase: String) async -> Bool {
        guard let engine, let keyFile else { return false }
        unlocking = true
        defer { unlocking = false }
        do { try await engine.unlock(keyFile, passphrase: passphrase, iCloud: browser.config.iCloudKeychain) } catch {
            Log.line("sync", "unlocking failed: \(error)")
            return false
        }
        await run()
        feelResult()
        return true
    }

    /// A change here goes out after the delay in the settings, once you've stopped changing things.
    func changed() { if engine != nil { soon(after: browser.config.syncDelaySeconds) } }

    func soon(after seconds: Double) {
        guard engine != nil else { return }
        waiting?.cancel()
        waiting = Task {
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { await run() }
        }
    }

    /// One look at the repo, then this phone's own file if it changed. Calls that overlap share a run.
    func run(quietly: Bool = false) async {
        if let running { return await running.value }
        guard let engine else { return }
        let task = Task { await once(engine, quietly: quietly) }
        running = task
        await task.value
        running = nil
    }

    /// A sync you asked for, which also tells your hand how it went. The tries after it are Valerie's own.
    func runByHand() async {
        await run()
        feelResult()
    }

    /// `locked` is as far as it gets without the passphrase.
    private func feelResult(locked: Feel = .failed) {
        switch status {
        case .idle: browser.feel(.done)
        case .failed: browser.feel(.failed)
        case .locked: browser.feel(locked)
        case .off, .working: break
        }
    }

    /// While a computer has a request of yours, its answer can come any moment. Out of sight the system stops the app.
    private func lookForAnswers() {
        asking?.cancel()
        guard let wait = browser.asks.lookAgain(), UIApplication.shared.applicationState != .background else { return }
        asking = Task {
            try? await Task.sleep(for: .seconds(wait))
            if !Task.isCancelled, UIApplication.shared.applicationState != .background { await run(quietly: true) }
        }
    }

    // MARK: logins on their way to a repo that never had them

    /// In words first: somebody else may have set up this sync, and Face ID alone would only take your look at the screen.
    private func askAboutLogins(_ home: String) {
        guard browser.device.loginsStayFrom != home else { return }
        Task {
            // The sheet in which you set up sync goes away first.
            try? await Task.sleep(for: .seconds(1))
            guard loginsWait == home, ![browser.device.loginsStayFrom, browser.device.loginsGoTo].contains(home), question == nil, UIApplication.shared.applicationState == .active, let top = Downloads.top else { return }
            let a = UIAlertController(title: String(localized: "Sync your saved passwords?"),
                                      message: String(localized: "They would go to \(repo ?? ""), encrypted with its passphrase. Everybody who knows that passphrase and can open the repo could read them."), preferredStyle: .alert)
            // Asked once. After a no, or a face that isn't yours, the list of passwords has a button for it.
            a.addAction(UIAlertAction(title: String(localized: "Not Now"), style: .cancel) { [weak self] _ in self?.browser.device.loginsStayFrom = home })
            a.addAction(UIAlertAction(title: String(localized: "Sync Passwords"), style: .default) { [weak self] _ in
                self?.browser.device.loginsStayFrom = home
                Task { await self?.syncLogins() }
            })
            question = a
            top.present(a, animated: true)
        }
    }

    func syncLogins() async {
        guard let home = loginsWait, await browser.logins.isYou(String(localized: "Sync your saved passwords with \(repo ?? "")"), always: true), loginsWait == home else { return }
        (browser.device.loginsGoTo, browser.device.loginsStayFrom, loginsWait) = (home, nil, nil)
        await running?.value
        await run()
    }

    // MARK: logins on their way to a repo that never had them

    /// In words first: somebody else may have set up this sync, and Face ID alone would only take your look at the screen.
    private func askAboutLogins(_ home: String) {
        guard browser.device.loginsStayFrom != home else { return }
        Task {
            // The sheet in which you set up sync goes away first.
            try? await Task.sleep(for: .seconds(1))
            guard loginsWait == home, ![browser.device.loginsStayFrom, browser.device.loginsGoTo].contains(home), question == nil, UIApplication.shared.applicationState == .active, let top = Downloads.top else { return }
            let a = UIAlertController(title: String(localized: "Sync your saved passwords?"),
                                      message: String(localized: "They would go to \(repo ?? ""), encrypted with its passphrase. Everybody who knows that passphrase and can open the repo could read them."), preferredStyle: .alert)
            // Asked once. After a no, or a face that isn't yours, the list of passwords has a button for it.
            a.addAction(UIAlertAction(title: String(localized: "Not Now"), style: .cancel) { [weak self] _ in self?.browser.device.loginsStayFrom = home })
            a.addAction(UIAlertAction(title: String(localized: "Sync Passwords"), style: .default) { [weak self] _ in
                self?.browser.device.loginsStayFrom = home
                Task { await self?.syncLogins() }
            })
            question = a
            top.present(a, animated: true)
        }
    }

    func syncLogins() async {
        guard let home = loginsWait, await browser.logins.isYou(String(localized: "Sync your saved passwords with \(repo ?? "")"), always: true), loginsWait == home else { return }
        (browser.device.loginsGoTo, browser.device.loginsStayFrom, loginsWait) = (home, nil, nil)
        await running?.value
        await run()
    }

    #if DEBUG
    /// Test runs share a readable folder.
    private static let asksUnsealed = ProcessInfo.processInfo.environment["VALERIE_ASK_UNSEALED"] != nil
    #else
    private static let asksUnsealed = false
    #endif

    private func once(_ engine: SyncEngine, quietly: Bool) async {
        if !quietly || status != .idle { status = .working }
        do {
            let found = try await engine.read(passwords: browser.config.logins.syncs)
            // Turned off, or moved to another repo, while this was on its way.
            guard engine === self.engine else { return }
            let known = key != nil
            if found.keyFile != keyFile { found.keyFile.map { browser.store.save($0, "key-file.json", backedUp: false) } ?? browser.store.write(nil, "key-file.json") }
            keyFile = found.keyFile
            if !known, key != nil { browser.agents.cameBack() }
            browser.applied(config: found.config, devices: found.devices, own: found.own, from: place, locked: found.locked)
            guard !found.locked else { return status = .locked }
            let sealed = found.keyFile != nil && browser.config.syncEncrypted || Self.asksUnsealed
            needsPassphrase = !sealed
            let sends = sealed && browser.config.sendTabs
            if sealed { browser.heard(found.devices) }
            if sends { browser.receive(found.devices) }
            var me = browser.state.deviceTabs(name: deviceName, id: browser.device.id)
            let asks = sealed ? browser.asks.outgoing() : []
            if !asks.isEmpty { me.asks = asks }
            let sent = sends ? browser.state.mail.outgoing() : []
            if !sent.isEmpty { me.sent = sent }
            if sends { me.takes_tabs = true }
            browser.sending(me)
            let published = try await engine.publish(me, after: found, encrypted: browser.config.syncEncrypted)
            guard engine === self.engine else { return }
            if published != .withheld {
                browser.uploaded(me)
                browser.asks.uploaded(asks)
            }
            if browser.config.logins.syncs {
                do {
                    let done = try await engine.syncPasswords(browser.logins.logins, after: found, repo: place, agreed: browser.device.loginsGoTo, vaults: Set(browser.config.logins.vaults), device: deviceName)
                    guard engine === self.engine else { return }
                    loginsWait = done == .asks ? found.home(in: place) : nil
                    switch done {
                    case .asks: if let loginsWait { askAboutLogins(loginsWait) }
                    case .withheld: if !found.readPasswords { soon(after: 0.5) }
                    case .written, .unchanged:
                        browser.device.loginsGoTo = found.home(in: place)
                        browser.logins.synced()
                    }
                } catch let e as SyncProblem { throw e } catch is CancellationError { throw CancellationError() } catch {
                    // The tabs are in sync, and the passwords wait for a phone that's unlocked.
                    LoginDesk.log("syncing", error)
                }
                guard engine === self.engine else { return }
            }
            if browser.config.logins.syncs {
                do {
                    // Nothing saved here yet: agreed before others' logins come in, so that an upload that fails doesn't ask later.
                    if found.readPasswords, let home = found.home(in: place), (try? browser.logins.logins.isEmpty) == true { browser.device.loginsGoTo = home }
                    let done = try await engine.syncPasswords(browser.logins.logins, after: found, repo: place, agreed: browser.device.loginsGoTo, vaults: Set(browser.config.logins.vaults), device: deviceName)
                    guard engine === self.engine else { return }
                    loginsWait = done == .asks ? found.home(in: place) : nil
                    switch done {
                    case .asks: if let loginsWait { askAboutLogins(loginsWait) }
                    case .withheld: if !found.readPasswords { soon(after: 0.5) }
                    case .written, .unchanged:
                        browser.device.loginsGoTo = found.home(in: place)
                        browser.logins.synced()
                    }
                } catch let e as SyncProblem { throw e } catch is CancellationError { throw CancellationError() } catch {
                    // The tabs are in sync, and the passwords wait for a phone that's unlocked.
                    LoginDesk.log("syncing", error)
                }
                guard engine === self.engine else { return }
            }
            lookForAnswers()
            // Asked, called off or sent while this was on its way.
            if sealed && browser.asks.outgoing() != asks || sends && browser.state.mail.outgoing() != sent { soon(after: 0.5) }
            browser.device.lastSync = BrowserState.now()
            failures = 0
            status = .idle
        } catch is CancellationError {
            status = .idle
        } catch {
            guard engine === self.engine else { return }
            let words = (error as? SyncProblem)?.errorDescription ?? "Couldn’t sync. Valerie will try again."
            failures += 1
            let wait = SyncProblem.retry(after: error, failures: failures)
            Log.line("sync", "failed: \(error)\(wait.map { ", trying again in \(Int($0)) s" } ?? "")")
            status = .failed(words)
            // Out of sight the system stops the app, and coming back syncs anyway.
            if let wait, UIApplication.shared.applicationState != .background { soon(after: wait) }
        }
    }
}
#endif
