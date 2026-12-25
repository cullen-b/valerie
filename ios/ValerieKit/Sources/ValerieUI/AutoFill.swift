#if canImport(UIKit)
import AuthenticationServices
import CryptoKit
import SwiftUI
import ValerieCore
import ValerieLinks

/// Valerie's passwords in other apps: whether iOS has that turned on, and the copy of the logins that the extension reads.
@Observable final class AutoFillDesk {
    private(set) var isOn = false
    @ObservationIgnored private var working: Task<Void, Never>?
    private enum Left: Equatable { case unknown, nothing, logins(Data) }
    /// What the extension has, as far as this run of the app knows: only a fingerprint, so that no passwords stay in memory.
    @ObservationIgnored private var left = Left.unknown
    @ObservationIgnored private let key = SymmetricKey(size: .bits256)
    @ObservationIgnored private var askedAt: ContinuousClock.Instant?

    /// Brings the copy up to date, or takes it away when AutoFill is off, here or in iOS. One at a time, in order.
    func refresh(_ browser: Browser) {
        let before = working
        working = Task { [weak browser] in
            await before?.value
            guard let browser, !browser.store.waitsForUnlock else { return }
            await update(browser)
        }
    }

    private func update(_ browser: Browser) async {
        var on = await Self.answer { await ASCredentialIdentityStore.shared.state().isEnabled }
        #if DEBUG
        // A simulator doesn't tell the app what's on in its Settings. What it said goes into this file.
        if let note = ProcessInfo.processInfo.environment["VALERIE_AUTOFILL"] { try? Data("iOS says \(on.map { $0 ? "on" : "off" } ?? "nothing")\n".utf8).write(to: URL(filePath: note)); on = true }
        #endif
        guard let on else { return Log.line("passwords", "iOS didn't say whether AutoFill is on") }
        isOn = on
        do {
            guard isOn, browser.config.logins.autofills else {
                guard left != .nothing else { return }
                try AutoFillBox.erase()
                if isOn, await !Self.tell([]) { return }
                left = .nothing
                return
            }
            // When the list can't be read, what the extension has stays.
            let logins = browser.logins.logins, key = key, before = left
            let (all, now) = try await Task.detached(priority: .utility) {
                let all = try logins.allWithPasswords().filter { Logins.isSafe($0.login.origin) }
                    .map { AutoFillLogin(id: $0.login.id, origin: $0.login.origin, username: $0.login.username, password: $0.password) }
                let encoder = JSONEncoder()
                encoder.outputFormatting = .sortedKeys
                return (all, Left.logins(Data(HMAC<SHA256>.authenticationCode(for: try encoder.encode(all), using: key))))
            }.value
            guard now != before else { return }
            left = .unknown
            do { try AutoFillBox.replace(with: all) } catch {
                // The old copy may be gone already, and then iOS shouldn't suggest what's in it.
                _ = await Self.tell([])
                throw error
            }
            // Not told: the next refresh tries again.
            guard await Self.tell(all) else { return }
            left = now
        } catch let AutoFillBox.Trouble.failed(status) {
            Log.line("passwords", "getting AutoFill ready failed (\(status))")
        } catch { LoginDesk.log("getting AutoFill ready", error) }
    }

    /// What iOS says, or nil when it takes too long: some of these calls can stay without an answer, and the next refresh waits for this one.
    private static func answer<T: Sendable>(within limit: Duration = .seconds(5), _ ask: @escaping @Sendable () async -> T) async -> T? {
        let (answers, give) = AsyncStream<T?>.makeStream()
        let asking = Task.detached { give.yield(await ask()) }, clock = Task { try await Task.sleep(for: limit); give.yield(nil) }
        defer { asking.cancel(); clock.cancel(); give.finish() }
        for await a in answers { return a }
        return nil
    }

    /// Tells iOS which logins there are, without their passwords. False when it didn't take them.
    private static func tell(_ all: [AutoFillLogin]) async -> Bool {
        await answer {
            // Without a name there's nothing to suggest; those are in the extension's list.
            let names: [any ASCredentialIdentity] = all.filter { !$0.username.isEmpty }.map {
                ASPasswordCredentialIdentity(serviceIdentifier: ASCredentialServiceIdentifier(identifier: $0.origin, type: .URL), user: $0.username, recordIdentifier: $0.id)
            }
            do {
                if names.isEmpty { try await ASCredentialIdentityStore.shared.removeAllCredentialIdentities() } else { try await ASCredentialIdentityStore.shared.replaceCredentialIdentities(names) }
                return true
            } catch {
                Log.line("passwords", "telling iOS about the logins failed (\((error as NSError).code))")
                return false
            }
        } ?? false
    }

    /// iOS asks you whether it may. Before iOS 18 an app can only open the page in Settings.
    func turnOn(_ browser: Browser) async {
        // iOS answers a second question within 10 seconds with a silent no.
        if #available(iOS 18, *), askedAt.map({ ContinuousClock.now - $0 > .seconds(11) }) ?? true {
            askedAt = .now
            // Faster than anybody can answer: it didn't ask at all.
            if await !ASSettingsHelper.requestToTurnOnCredentialProviderExtension(), let askedAt, ContinuousClock.now - askedAt < .milliseconds(700) { await openSettings() }
        } else { await openSettings() }
        refresh(browser)
    }

    func openSettings() async { try? await ASSettingsHelper.openCredentialProviderAppSettings() }
}

/// Settings, Passwords: Valerie's passwords in other apps.
struct AutoFillSection: View {
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look

    var body: some View {
        let desk = browser.autofill
        Section {
            if desk.isOn {
                Button { Task { await desk.openSettings() } } label: { LabeledContent("Fill In Other Apps") { Text("On") }.foregroundStyle(look.text) }.accessibilityIdentifier("autofill-on")
            } else {
                Button("Fill In Other Apps…") { Task { await desk.turnOn(browser) } }.accessibilityIdentifier("autofill-turn-on")
            }
        } footer: {
            Text(desk.isOn ? "Pick Valerie above the keyboard when an app asks you to sign in." : "Use these passwords when another app asks you to sign in. Apple’s Passwords keeps working next to it.")
        }
        .listRowBackground(look.tile)
    }
}

// MARK: passwords from another app

/// Apple's Passwords, Chrome and others send their passwords here with "Export Data to Another App" (iOS 26). iOS opens Valerie with a token
/// for them. Nothing is saved until you say so in the import screen.
struct TakesExports: ViewModifier {
    @Environment(Browser.self) private var browser

    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content
                .onContinueUserActivity(ASCredentialExchangeActivity) { activity in
                    guard let token = activity.userInfo?[ASCredentialImportToken] as? UUID else { return Log.line("import", "another app's export came without a token") }
                    Task { await take(token) }
                }
                // In the middle of the setup it waits until that is done.
                .onChange(of: browser.device.welcomed) { _, now in if now, browser.handedOver != nil { browser.sheet = .importing } }
        } else { content }
    }

    @available(iOS 26, *) private func take(_ token: UUID) async {
        do {
            let data = try await ASCredentialImportManager().importCredentials(token: token)
            browser.handedOver = BrowserExport(from: data.exporterDisplayName, data.accounts.flatMap(\.items).flatMap(\.handed))
            if browser.device.welcomed { browser.sheet = .importing }
        } catch {
            Log.line("import", "another app's export failed (\(type(of: error)))")
            browser.feel(.failed)
            browser.say(String(localized: "The passwords didn’t arrive. Export them again."))
        }
    }
}

@available(iOS 26, *) private extension ASImportableItem {
    /// One for each name and password in it: hardly ever more than one.
    var handed: [BrowserExport.Handed] {
        var h = BrowserExport.Handed(sites: scope?.urls.map(\.absoluteString) ?? []), more: [BrowserExport.Handed] = []
        for c in credentials {
            switch c {
            case .basicAuthentication(let b):
                if !h.password.isEmpty { more.append(h); (h.hasCode, h.hasNote, h.hasPasskey, h.others) = (false, false, false, 0) }
                (h.username, h.password) = (b.userName?.value ?? "", b.password?.value ?? "")
            case .totp: h.hasCode = true
            case .note: h.hasNote = true
            case .passkey: h.hasPasskey = true
            default: h.others += 1
            }
        }
        return more + [h]
    }
}

// MARK: Apple's own passwords, by hand

/// Two real sign-in fields: iOS shows its Passwords key above their keyboard, also where it doesn't for the page. What you pick goes into the
/// page's fields and is not saved here.
struct PickPassword: View {
    var offer: LoginDesk.Offer
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @Environment(\.dismiss) private var dismiss
    @State private var box = SignInFields.Box()
    @State private var ready = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Site") { Text(verbatim: Login(vault: "", origin: offer.origin, username: "").site).lineLimit(1).truncationMode(.middle) }
                    SignInFields(box: box) { ready = $0 }.frame(height: 89)
                        .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
                } footer: { Text("Tap Passwords or the key above the keyboard, then pick your login for this site.") }
                .listRowBackground(look.tile)
            }
            .scrollContentBackground(.hidden)
            .navigationTitle("Apple Passwords").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fill In") { browser.logins.fill(name: box.name.text ?? "", password: box.password.text ?? "") }.disabled(!ready).accessibilityIdentifier("pick-fill")
                }
            }
        }
        .presentationDetents([.medium, .large]).presentationBackground { Backdrop().ignoresSafeArea() }
    }
}

/// UIKit's own fields: iOS fills in the name and the password at once, and SwiftUI's fields forget the one without the caret.
private struct SignInFields: UIViewRepresentable {
    final class Box { let name = UITextField(), password = UITextField() }
    var box: Box
    var changed: (Bool) -> Void

    final class Watch: NSObject {
        var box: Box?
        var changed: (Bool) -> Void = { _ in }
        @objc func look() { changed(box?.name.hasText == true || box?.password.hasText == true) }
    }

    func makeCoordinator() -> Watch { Watch() }

    func makeUIView(context: Context) -> UIStackView {
        let watch = context.coordinator, line = UIView()
        watch.box = box
        line.backgroundColor = .separator
        for (f, words, kind, id) in [(box.name, String(localized: "Name or email"), UITextContentType.username, "pick-name"), (box.password, String(localized: "Password"), .password, "pick-password")] {
            (f.placeholder, f.textContentType, f.accessibilityIdentifier, f.accessibilityLabel) = (words, kind, id, words)
            (f.autocapitalizationType, f.autocorrectionType, f.adjustsFontForContentSizeCategory) = (.none, .no, true)
            f.font = .preferredFont(forTextStyle: .body)
            f.addTarget(watch, action: #selector(Watch.look), for: .editingChanged)
            // The one without the caret says it only this way.
            NotificationCenter.default.addObserver(watch, selector: #selector(Watch.look), name: UITextField.textDidChangeNotification, object: f)
        }
        box.name.keyboardType = .emailAddress
        box.password.isSecureTextEntry = true
        let all = UIStackView(arrangedSubviews: [box.name, line, box.password])
        all.axis = .vertical
        NSLayoutConstraint.activate([line.heightAnchor.constraint(equalToConstant: 1), box.name.heightAnchor.constraint(equalTo: box.password.heightAnchor)])
        // Once the sheet is up.
        Task { @MainActor [box] in
            try? await Task.sleep(for: .milliseconds(350))
            box.password.becomeFirstResponder()
        }
        return all
    }

    func updateUIView(_ v: UIStackView, context: Context) { context.coordinator.changed = changed }
}
#endif
