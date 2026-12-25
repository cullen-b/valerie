#if canImport(UIKit)
import AuthenticationServices
import SwiftUI
import ValerieCore

/// How the setup names each way to sync.
extension SyncRoute {
    var title: LocalizedStringKey {
        switch self {
        case .iCloud: "Sync Through iCloud"
        case .gitHub: "Sync Through GitHub"
        case .google: "Sync Through Google Drive"
        }
    }
    var detail: LocalizedStringKey {
        switch self {
        case .iCloud: "With your Macs and your other iPhones and iPads. Uses the iCloud account that’s on this device."
        case .gitHub: "Brings your spaces and tabs from Valerie on your computer. Needs a free GitHub account."
        case .google: "With your computers, iPhones and iPads that use the same Google account."
        }
    }
    var symbol: String {
        switch self {
        case .iCloud: "icloud"
        case .gitHub: "arrow.triangle.2.circlepath"
        case .google: "externaldrive"
        }
    }
    @ViewBuilder func form(done: @escaping () -> Void) -> some View {
        switch self {
        case .iCloud: ICloudForm(done: done)
        case .gitHub: GitHubForm(done: done)
        case .google: GoogleForm(done: done)
        }
    }
}

/// Setting up sync, the same on the first run and later from Settings: which way, when there's more than one, and then
/// that way's own steps.
struct SyncForm: View {
    var done: () -> Void
    @Environment(Browser.self) private var browser
    @State private var route: SyncRoute?
    @State private var looked = false

    var body: some View {
        let ways = browser.sync.routes
        Group {
            if let route = browser.sync.route ?? route ?? (browser.sync.isOn || looked && ways.count == 1 ? ways.last : nil) {
                VStack(alignment: .leading, spacing: 14) {
                    route.form(done: done)
                    if !browser.sync.isOn, ways.count > 1 { WideButton("Sync Another Way") { self.route = nil } }
                }
            } else if looked {
                Choices { ForEach(ways) { r in Choice(r.title, r.detail, symbol: r.symbol) { route = r } } }
            } else {
                ProgressView().frame(maxWidth: .infinity, minHeight: 76)
            }
        }
        .task {
            await browser.sync.lookForWays()
            looked = true
        }
    }
}

/// What every way to sync has in common: its own first steps, then the passphrase, then how it went.
struct SyncSteps<Start: View>: View {
    @Binding var problem: String?
    var busy = false
    /// What the button beside Try Again says. It leaves this account, and nothing on the device is lost.
    var again: LocalizedStringKey
    var done: () -> Void
    /// Shown while sync is off.
    @ViewBuilder var start: Start
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @State private var passphrase = ""
    /// Waiting for the passphrase. A sync that runs by itself meanwhile doesn't take the field away while you type.
    @State private var asking: SyncController.Status?

    var body: some View {
        let sync = browser.sync!
        VStack(alignment: .leading, spacing: 14) {
            switch sync.status {
            case .off: start
            case .locked: unlock
            case .choosing: choose
            case .working where asking == .locked && !sync.unlocking: unlock
            case .working where asking == .choosing: choose
            default: connected
            }
            if let problem {
                Label { Text(verbatim: problem).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: "exclamationmark.circle") }
                    .font(.subheadline.weight(.medium)).foregroundStyle(look.accentText).accessibilityElement(children: .combine)
            }
        }
        .disabled(busy)
        .animation(Motion.fade, value: sync.status)
        .onChange(of: sync.status, initial: true) { was, now in
            if now == .working || now == asking { return }
            // What was typed for a new one doesn't go into the field that asks for another device's.
            if asking != nil { passphrase = "" }
            (asking, problem) = (now == .locked || now == .choosing ? now : nil, nil)
        }
        .onChange(of: problem) { if let problem { browser.feel(.failed); UIAccessibility.post(notification: .announcement, argument: problem) } }
    }

    private func field(_ go: @escaping () -> Void) -> some View {
        SecureField("Passphrase", text: $passphrase).textContentType(.password).submitLabel(.go).onSubmit(go)
            .padding(.horizontal, 16).frame(minHeight: 50).background(look.tile, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    @ViewBuilder private var unlock: some View {
        Text("Your tabs are encrypted").font(.headline)
        Text(browser.sync.route?.startsHere == true ? "Type the sync passphrase you chose on your other device. You only do this once." : "Type the sync passphrase you chose on your computer. You only do this once.")
            .font(.subheadline).foregroundStyle(look.dim).fixedSize(horizontal: false, vertical: true)
        field(tryPassphrase)
        WideButton(browser.sync.unlocking ? "Unlocking…" : "Unlock", prominent: true, busy: browser.sync.unlocking, action: tryPassphrase).disabled(passphrase.isEmpty)
    }

    private func tryPassphrase() {
        Task {
            if await browser.sync.unlock(passphrase) { passphrase = ""; problem = nil; if browser.sync.status == .idle { done() } } else { problem = String(localized: "That’s not the passphrase. Forgot it? Choose Sync Passphrase in Valerie’s command bar on your computer to set a new one.") }
        }
    }

    @ViewBuilder private var choose: some View {
        Text("Choose a sync passphrase").font(.headline)
        Text("It encrypts your tabs and passwords before they reach \(browser.sync.home ?? ""). You’ll type it once on each device. Nobody can recover it, so keep it somewhere safe, like your password manager.")
            .font(.subheadline).foregroundStyle(look.dim).fixedSize(horizontal: false, vertical: true)
        // Readable while you choose it: a typo here would lock out every other device.
        TextField("At least 12 characters", text: $passphrase).textContentType(.newPassword).textInputAutocapitalization(.never).autocorrectionDisabled()
            .submitLabel(.go).onSubmit(create).accessibilityLabel("New passphrase").accessibilityIdentifier("new-passphrase")
            .padding(.horizontal, 16).frame(minHeight: 50).background(look.tile, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        WideButton("Use This Passphrase", prominent: true, busy: browser.sync.unlocking, action: create).disabled(!isPassphraseLongEnough(passphrase) || browser.sync.unlocking)
    }

    private func create() {
        guard isPassphraseLongEnough(passphrase), !browser.sync.unlocking else { return }
        Task {
            problem = nil
            problem = await browser.sync.create(passphrase)
            if browser.sync.status == .idle { passphrase = ""; done() }
        }
    }

    @ViewBuilder private var connected: some View {
        switch browser.sync.status {
        case .working:
            HStack(spacing: 12) { ProgressView(); Text("Getting your spaces and tabs…").font(.headline) }.frame(minHeight: 52)
        case .failed(let words):
            Text(verbatim: words).font(.headline).fixedSize(horizontal: false, vertical: true)
            WideButton("Try Again", prominent: true) { Task { await browser.sync.runByHand(); if browser.sync.status == .idle { done() } } }
            WideButton(again) { browser.sync.signOut() }
        default:
            Label { Text(verbatim: browser.sync.home ?? "") } icon: { Image(systemName: "checkmark.circle.fill").foregroundStyle(look.accentText) }.font(.headline)
            WideButton("Done", prominent: true) { done() }
        }
    }
}

private struct ICloudForm: View {
    var done: () -> Void
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @State private var problem: String?
    @State private var busy = false

    var body: some View {
        SyncSteps(problem: $problem, busy: busy, again: "Sync Another Way", done: done) {
            Text("Your spaces, tabs and passwords go into the private part of your iCloud, encrypted with a passphrase that only you know. On a Mac, choose **Set Up Sync** in Valerie’s command bar and pick iCloud there too.")
                .font(.body).foregroundStyle(look.dim).fixedSize(horizontal: false, vertical: true)
            WideButton("Use iCloud", prominent: true, busy: busy) {
                Task {
                    busy = true
                    await browser.sync.connect(.iCloud)
                    busy = false
                    if browser.sync.status == .idle { done() }
                }
            }
        }
    }
}

/// GitHub's page for the code, in the system's sign-in sheet: it has Safari's sign-ins and passkeys, and Valerie stays awake
/// behind it to hear that you're done.
private final class GitHubSheet: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?

    func open(_ url: URL) {
        close()
        // GitHub never calls back here, so the sheet ends when you close it or when the code has worked.
        let s = ASWebAuthenticationSession(url: url, callbackURLScheme: "valerie") { @Sendable _, _ in }
        s.presentationContextProvider = self
        s.start()
        session = s
    }

    func close() {
        session?.cancel()
        session = nil
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return (windows.first { $0.activationState == .foregroundActive } ?? windows.first)?.keyWindow ?? ASPresentationAnchor()
    }
}

/// Connects this phone to the repo your computer syncs through: GitHub's sign-in or a token, the repo if it opens more than one, then the
/// passphrase if its key hasn't arrived through iCloud Keychain.
private struct GitHubForm: View {
    var done: () -> Void
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @State private var token = ""
    @State private var repos: [GitHubAPI.Repo]?
    @State private var code: GitHubDeviceFlow.Code?
    @State private var signingIn: Task<Void, Never>?
    @State private var sheet = GitHubSheet()
    /// The steps for a token, for people who'd rather not let Valerie reach all their repos.
    @State private var byToken = false
    @State private var busy = false
    @State private var problem: String?
    @State private var guide = false
    @State private var pasted: Int?

    var body: some View {
        SyncSteps(problem: $problem, busy: busy, again: browser.sync.gitHubToken.map(GitHubAPI.isAppSignIn) == true ? "Sign In Again" : "Use Another Token", done: done) { signIn }
        .onDisappear(perform: stopSigningIn)
        .sheet(isPresented: $guide, onDismiss: { if pasted != nil { Task { await check() } } }) {
            GitHubGuide { (token, pasted) = ($0, $1) }.environment(browser).environment(\.look, look).tint(look.tint)
        }
    }

    // MARK: sign in and pick a repo

    @ViewBuilder private var signIn: some View {
        if let repos {
            Text("Which repo does your computer sync with?").font(.headline)
            if GitHubAPI.isAppSignIn(token) {
                Text("Usually it’s called valerie-sync. If it isn’t here, open Valerie on your computer, choose **Set Up Sync** in its command bar, then sign in again.")
                    .font(.footnote).foregroundStyle(look.dim).fixedSize(horizontal: false, vertical: true)
            }
            ScrollView {
                VStack(spacing: 8) {
                    ForEach(repos) { r in
                        Button { Task { await connect(r) } } label: {
                            HStack {
                                Image(systemName: r.private ? "lock" : "book.closed").frame(width: 24)
                                Text(verbatim: r.full_name).lineLimit(1).truncationMode(.middle)
                                Spacer(minLength: 0)
                                if busy { ProgressView() }
                            }
                            .padding(.horizontal, 16).frame(minHeight: 50).background(look.tile, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                        .buttonStyle(.press)
                    }
                }
            }
            .frame(maxHeight: 260).scrollBounceBehavior(.basedOnSize)
            WideButton(GitHubAPI.isAppSignIn(token) ? "Sign In Again" : "Use Another Token", action: startOver)
        } else if let code {
            Text("Enter this code on GitHub").font(.headline)
            Text(verbatim: code.user_code).font(.system(.largeTitle, design: .monospaced, weight: .bold)).textSelection(.enabled).speechSpellsOutCharacters()
            WideButton("Copy Code and Open GitHub", prominent: true) {
                UIPasteboard.general.string = code.user_code
                if let u = URL(string: code.verification_uri) { sheet.open(u) }
            }
            HStack(spacing: 10) { ProgressView(); Text("Waiting for GitHub…") }.font(.footnote).foregroundStyle(look.dim).accessibilityElement(children: .combine)
            WideButton("Cancel", action: stopSigningIn)
        } else if browser.sync.githubClientID.isEmpty {
            tokenSteps
        } else if byToken {
            tokenSteps
            WideButton("Sign In With GitHub Instead") { (byToken, token, problem) = (false, "", nil) }
        } else {
            WideButton("Sign In With GitHub", prominent: true, busy: busy) { signingIn = Task { await deviceFlow() } }
            Text("GitHub will say that Valerie can reach all your repos, because it has no smaller sign-in. Valerie only uses the one your computer syncs through, and posts bug reports that you send.")
                .font(.footnote).foregroundStyle(look.dim).fixedSize(horizontal: false, vertical: true)
            WideButton("Use a Token Instead") { (byToken, token, problem) = (true, "", nil) }
            Text("A token opens only the repo that you pick, and takes a few more steps.")
                .font(.footnote).foregroundStyle(look.dim).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var tokenSteps: some View {
        let typed = !token.isEmpty
        Text("A GitHub token is a key that lets this \(UIDevice.current.localizedModel) open the private repo your computer syncs through, and nothing else.")
            .font(.body).foregroundStyle(look.dim).fixedSize(horizontal: false, vertical: true)
        VStack(alignment: .leading, spacing: 12) {
            ForEach(TokenStep.allCases, id: \.self) { s in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    StepNumber(n: s.rawValue + 1)
                    Text(s.words).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.vertical, 4)
        WideButton("Open GitHub", prominent: !typed) {
            problem = nil
            guide = true
        }
        HStack(spacing: 8) {
            SecureField("GitHub token", text: $token).textContentType(.password).submitLabel(.go).onSubmit { Task { await check() } }.frame(minHeight: 52)
            if busy {
                ProgressView().frame(width: 52)
            } else if !typed {
                PasteButton(payloadType: String.self) { found in
                    guard let first = found.first else { return }
                    Task { @MainActor in
                        (token, pasted) = (first, UIPasteboard.general.changeCount)
                        await check()
                    }
                }
                .buttonBorderShape(.capsule).controlSize(.large).tint(look.pasteTint)
            }
        }
        .padding(.leading, 16).padding(.trailing, 5).background(look.tile, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        if typed {
            WideButton("Continue", prominent: true, busy: busy) { Task { await check() } }
        } else if problem == nil {
            Text("The steps stay on screen while GitHub is open. No valerie-sync there yet? Open Valerie on your computer and choose **Set Up Sync** in its command bar: that makes the repo.")
                .font(.footnote).foregroundStyle(look.dim).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func deviceFlow() async {
        (busy, problem) = (true, nil)
        defer { busy = false; code = nil }
        let flow = GitHubDeviceFlow(clientID: browser.sync.githubClientID)
        do {
            let c = try await flow.start()
            (code, busy) = (c, false)
            token = try await flow.token(for: c)
            code = nil
            sheet.close()
            await check()
        } catch {
            guard !Task.isCancelled else { return }
            sheet.close()
            say(error)
        }
    }

    private func stopSigningIn() {
        signingIn?.cancel()
        signingIn = nil
        sheet.close()
    }

    private func check() async {
        // While the clipboard's counter is the same as when you pasted, it still holds the token.
        let from = pasted
        pasted = nil
        token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard GitHubAPI.looksLikeToken(token) else {
            token = ""
            return problem = String(localized: "That isn’t a GitHub token: copy the one GitHub shows you after you make it, which starts with github_pat_.")
        }
        (busy, problem) = (true, nil)
        defer { busy = false }
        do {
            let found = try await browser.sync.repos(token: token)
            // By its counter, because reading the clipboard would make the system ask you about it.
            if let from, !found.isEmpty, from == UIPasteboard.general.changeCount { UIPasteboard.general.items = [] }
            if found.isEmpty {
                let signedIn = GitHubAPI.isAppSignIn(token)
                token = ""
                problem = signedIn ? noRepoYet : String(localized: "This token can’t open any private repo. Make a new one: under “Repository access”, choose “Only select repositories” and pick valerie-sync.")
            } else if found.count == 1 || found.filter({ $0.full_name.hasSuffix("/valerie-sync") }).count == 1 {
                await connect(found[0])
            } else {
                repos = found
            }
        } catch {
            token = ""
            say(error)
        }
    }

    private func connect(_ r: GitHubAPI.Repo) async {
        (busy, problem) = (true, nil)
        defer { busy = false }
        do {
            switch try await browser.sync.look(at: r.full_name, token: token) {
            case .valerie: break
            case .empty:
                return problem = String(localized: "\(r.full_name) is still empty. Open Valerie on your computer, let it sync once, then continue here.")
            case .other:
                let signedIn = GitHubAPI.isAppSignIn(token)
                if repos == nil { token = "" }
                if signedIn, repos == nil { return problem = noRepoYet }
                let next = repos == nil ? String(localized: "Make a new token and pick valerie-sync. If it isn’t in GitHub’s list, choose Set Up Sync in Valerie’s command bar on your computer first.") : String(localized: "Pick another one.")
                return problem = String(localized: "\(r.full_name) isn’t a repo that Valerie syncs with. \(next)")
            case .closed:
                let signedIn = GitHubAPI.isAppSignIn(token)
                (token, repos) = ("", nil)
                if signedIn { return problem = String(localized: "GitHub doesn’t let this sign-in read \(r.full_name). If it belongs to an organization, somebody there has to allow Valerie first.") }
                return problem = String(localized: "This token may not read \(r.full_name). Make a new one, and under “Permissions” set “Contents” to “Read and write”.")
            }
        } catch { return say(error) }
        await browser.sync.connect(token: token, repo: r.full_name)
        (token, repos) = ("", nil)
        if browser.sync.status == .idle { done() }
    }

    private var noRepoYet: String {
        String(localized: "This GitHub account has no repo that Valerie syncs with yet. Open Valerie on your computer, choose Set Up Sync in its command bar, then sign in here again.")
    }

    private func startOver() { (token, repos, problem) = ("", nil, nil) }

    private func say(_ error: any Error) { problem = (error as? any LocalizedError)?.errorDescription ?? String(localized: "GitHub’s answer made no sense to Valerie. Try again in a moment.") }
}

extension Theme {
    /// The accent, dark enough under white words: iOS ignores taps on a Paste button that's hard to read.
    var pasteTint: Color {
        let c = stride(from: 0.0, through: 1, by: 0.05).lazy.map { accent.mixed(with: RGB(r: 0, g: 0, b: 0), $0) }.first { $0.contrast(with: RGB(r: 1, g: 1, b: 1)) >= 4.5 }
        return Color(c ?? accent)
    }
}

struct WideButton: View {
    var title: LocalizedStringKey
    var prominent: Bool
    var busy: Bool
    var action: () -> Void
    @Environment(\.look) private var look
    @Environment(\.isEnabled) private var enabled

    init(_ title: LocalizedStringKey, prominent: Bool = false, busy: Bool = false, action: @escaping () -> Void) {
        (self.title, self.prominent, self.busy, self.action) = (title, prominent, busy, action)
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if busy { ProgressView().tint(prominent ? look.onAccent : look.text) }
                Text(title).font(.body.weight(.semibold))
            }
            .foregroundStyle(prominent ? look.onAccent : look.text)
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(prominent ? look.tint : look.tile, in: Capsule())
            .opacity(enabled || busy ? 1 : 0.45)
        }
        .buttonStyle(.press)
    }
}

/// Setting up sync on its own, from a notice that sync needs you.
struct SyncSetup: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            SyncPage { dismiss() }.toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }
}

/// The setup as a page of Settings.
struct SyncPage: View {
    var done: () -> Void
    @Environment(\.look) private var look

    var body: some View {
        ScrollView { SyncForm(done: done).padding(22).frame(maxWidth: 560).frame(maxWidth: .infinity) }
            .foregroundStyle(look.text).background(Backdrop().ignoresSafeArea())
            .navigationTitle("Sync").navigationBarTitleDisplayMode(.inline)
    }
}
#endif
