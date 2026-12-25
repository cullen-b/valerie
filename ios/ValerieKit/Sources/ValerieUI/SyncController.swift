#if canImport(UIKit)
import Observation
import SwiftUI
import ValerieCore

/// Decides when to sync and tells the interface how it went. The work itself happens in `SyncEngine`, off the main thread.
@Observable final class SyncController {
    enum Status: Equatable {
        case off, idle, working, locked, failed(String)
        /// A cloud of your own that has no passphrase yet: you choose one here.
        case choosing
    }

    private(set) var status = Status.off
    private(set) var unlocking = false
    /// What was read last has no passphrase, so nothing in it can prove that it's from you.
    private(set) var needsPassphrase = false
    /// Where the saved logins would go, as `SyncReading.home`, while they wait for your yes.
    private(set) var loginsWait: String?
    @ObservationIgnored private weak var question: UIAlertController?
    @ObservationIgnored private var asking: Task<Void, Never>?
    let githubClientID: String
    /// Valerie's iPhone client at Google (`VALERIE_GOOGLE_CLIENT_ID` in Valerie.xcconfig). Empty: Google isn't offered.
    let googleClientID: String = {
        #if DEBUG
        if let id = ProcessInfo.processInfo.environment["VALERIE_GOOGLE_CLIENT_ID"] { return id }
        #endif
        return Bundle.main.object(forInfoDictionaryKey: "ValerieGoogleClientID") as? String ?? ""
    }()
    /// Whether this device is signed in to iCloud, as last looked.
    private(set) var hasICloud = false
    @ObservationIgnored private unowned let browser: Browser
    @ObservationIgnored private let keychain = Keychain()
    @ObservationIgnored private var engine: SyncEngine?
    @ObservationIgnored private var keyFile: Crypt.KeyFile?
    @ObservationIgnored private var waiting: Task<Void, Never>?
    @ObservationIgnored private var running: Task<Void, Never>?
    @ObservationIgnored private let folder: URL?
    @ObservationIgnored private var failures = 0

    private static let account = "github", googleAccount = "sign-in"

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

    /// What the state was merged with. GitHub's names ignore case.
    private func place(_ found: SyncReading) -> String { found.place ?? folder?.path ?? (route == .gitHub ? browser.device.repo?.lowercased() : route?.rawValue) ?? "" }
    var route: SyncRoute? { browser.device.route }
    /// What it syncs with, in words: the repo's name, or the cloud's.
    var home: String? { folder?.lastPathComponent ?? (route == .gitHub ? browser.device.repo : route?.service) }
    /// The ways that the setup offers here.
    var routes: [SyncRoute] {
        SyncRoute.allCases.filter {
            switch $0 {
            case .iCloud: hasICloud
            case .gitHub: true
            case .google: !googleClientID.isEmpty
            }
        }
    }

    /// Before the setup offers its ways: iCloud only shows where it works.
    func lookForWays() async {
        guard browser.config.offersICloud || Self.iCloudFolder != nil else { return hasICloud = false }
        hasICloud = Self.iCloudFolder != nil ? true : await ICloudShelf.status() == nil
    }

    #if DEBUG
    /// Tests can't sign in to iCloud, so a folder stands in for it.
    private static let iCloudFolder = ProcessInfo.processInfo.environment["VALERIE_ICLOUD_FOLDER"].map { URL(filePath: $0) }
    #else
    private static let iCloudFolder: URL? = nil
    #endif
    var isOn: Bool { engine != nil }
    var asksPassphrase: Bool { status == .locked || status == .choosing }
    var deviceName: String { browser.device.name.isEmpty ? UIDevice.current.name : browser.device.name }

    /// The sign-in that sync uses, if there is one.
    var gitHubToken: String? {
        #if DEBUG
        if let t = ProcessInfo.processInfo.environment["VALERIE_GITHUB_TOKEN"] { return t }
        #endif
        return route != .gitHub ? nil : keychain.get(Keychain.githubService, Self.account)
    }

    func connectIfPossible() {
        let cache = browser.store.folder.appending(path: "sync")
        let backend: (any SyncBackend)? = if let folder {
            FolderSyncBackend(folder: folder)
        } else if route == .iCloud {
            if let f = Self.iCloudFolder { FolderSyncBackend(folder: f) } else { ICloudSyncBackend(CloudFiles(ICloudShelf()), cache: cache) }
        } else if route == .gitHub, let repo = browser.device.repo, let token = keychain.get(Keychain.githubService, Self.account) {
            GitHubSyncBackend(api: GitHubAPI(token: token), repo: repo, cache: cache)
        } else if route == .google, !googleClientID.isEmpty, let refresh = keychain.get(Keychain.googleService, Self.googleAccount) {
            GoogleSyncBackend(clientID: googleClientID, refresh: refresh, cache: cache)
        } else {
            nil
        }
        keychain.keepOutOfBackups(Keychain.githubService, Self.account)
        // Signed out and not back in before the app closed: that's the same as having stopped.
        if folder == nil, route == nil, !browser.store.waitsForUnlock { browser.forgetSync() }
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
        (browser.device.repo, browser.device.syncsThrough) = (repo, .gitHub)
        await begin()
    }

    /// With what Google's sign-in gave. It stays on this device.
    func connect(google refresh: String) async {
        await running?.value
        keychain.set(Keychain.googleService, Self.googleAccount, refresh, synced: false)
        await connect(.google)
    }

    /// A way that needs nothing more from you here.
    func connect(_ way: SyncRoute) async {
        await running?.value
        browser.device.syncsThrough = way
        await begin()
    }

    private func begin() async {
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
        // Only forgotten here: revoking it would sign your other devices out too, and Google would delete the synced files.
        keychain.set(Keychain.googleService, Self.googleAccount, nil, synced: false)
        (browser.device.repo, browser.device.syncsThrough) = (nil, nil)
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

    /// Chooses the passphrase of a cloud that has none. nil: it worked; otherwise what's wrong.
    func create(_ passphrase: String) async -> String? {
        guard let engine, status == .choosing else { return nil }
        unlocking = true
        defer { unlocking = false }
        var problem: String?
        do { try await engine.create(passphrase: passphrase, iCloud: browser.config.iCloudKeychain) } catch {
            Log.line("sync", "saving the first passphrase failed: \(error)")
            problem = (error as? any LocalizedError)?.errorDescription ?? String(localized: "Couldn’t save the passphrase. Try again.")
        }
        // Another device may have chosen one meanwhile: then this one asks for that.
        await run()
        feelResult()
        return status == .choosing ? problem : nil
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
        case .locked, .choosing: browser.feel(locked)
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
                                      message: String(localized: "They would go to \(home ?? ""), encrypted with its passphrase. Everybody who knows that passphrase and can open what’s there could read them."), preferredStyle: .alert)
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
        guard let home = loginsWait, await browser.logins.isYou(String(localized: "Sync your saved passwords with \(home ?? "")"), always: true), loginsWait == home else { return }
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
            let known = key != nil, place = place(found)
            if found.keyFile != keyFile { found.keyFile.map { browser.store.save($0, "key-file.json", backedUp: false) } ?? browser.store.write(nil, "key-file.json") }
            keyFile = found.keyFile
            if !known, key != nil { browser.agents.cameBack() }
            browser.applied(config: found.config, devices: found.devices, own: found.own, from: place, locked: found.locked)
            guard !found.locked else { return status = .locked }
            let sealed = found.keyFile != nil && browser.config.syncEncrypted || Self.asksUnsealed
            needsPassphrase = !sealed
            // Nothing goes up without one, and here nobody else has to choose it.
            if found.keyFile == nil, browser.config.syncEncrypted, folder == nil, route?.startsHere == true { return status = .choosing }
            let sends = sealed && browser.config.sendTabs
            if sealed { browser.heard(found.devices) }
            if sends { browser.receive(found.devices) }
            var me = browser.state.deviceTabs(name: deviceName, id: browser.device.id)
            let asks = sealed ? browser.asks.outgoing() : []
            if !asks.isEmpty { me.asks = asks }
            let colors = browser.colors.outgoing(browser.base)
            if !colors.isEmpty { me.colors = colors }
            let sent = sends ? browser.state.mail.outgoing() : []
            if !sent.isEmpty { me.sent = sent }
            if sends { me.takes_tabs = true }
            if sealed { me.usage_id = browser.device.usage.idToSync }
            browser.colors.sending(colors)
            let file = browser.sending(me), edits = browser.edits.outgoing
            let published = try await engine.publish(file, after: found, encrypted: browser.config.syncEncrypted)
            guard engine === self.engine else { return }
            if published != .withheld {
                browser.uploaded(me)
                browser.asks.uploaded(asks)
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
                } catch let e as SyncProblem { throw e } catch let e as any SyncTrouble { throw e } catch is CancellationError { throw CancellationError() } catch {
                    // The tabs are in sync, and the passwords wait for a phone that's unlocked.
                    LoginDesk.log("syncing", error)
                }
                guard engine === self.engine else { return }
            }
            lookForAnswers()
            // Asked, called off, picked or sent while this was on its way.
            if sealed && browser.asks.outgoing() != asks || sends && browser.state.mail.outgoing() != sent || browser.colors.outgoing(browser.base) != colors || browser.edits.outgoing != edits { soon(after: 0.5) }
            browser.device.lastSync = BrowserState.now()
            failures = 0
            status = .idle
        } catch is CancellationError {
            status = .idle
        } catch {
            guard engine === self.engine else { return }
            let words = (error as? any LocalizedError)?.errorDescription ?? String(localized: "Couldn’t sync. Valerie will try again.")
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
