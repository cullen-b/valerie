#if canImport(UIKit)
import SwiftUI
import ValerieCore

/// How the setup names each way to sync.
extension SyncRoute {
    var title: LocalizedStringKey { switch self { case .gitHub: "Sync Through GitHub" } }
    var detail: LocalizedStringKey { switch self { case .gitHub: "Brings your spaces and tabs from Valerie on your computer. Needs a free GitHub account." } }
    var symbol: String { switch self { case .gitHub: "arrow.triangle.2.circlepath" } }
    @ViewBuilder func form(done: @escaping () -> Void) -> some View { switch self { case .gitHub: GitHubForm(done: done) } }
}

/// Setting up sync, the same on the first run and later from Settings: which way, when there's more than one, and then
/// that way's own steps.
struct SyncForm: View {
    var done: () -> Void
    @Environment(Browser.self) private var browser
    @State private var route = SyncRoute.available.count == 1 ? SyncRoute.available[0] : nil

    var body: some View {
        if let route = route ?? (browser.sync.isOn ? .gitHub : nil) {
            route.form(done: done)
        } else {
            Choices { ForEach(SyncRoute.available) { r in Choice(r.title, r.detail, symbol: r.symbol) { route = r } } }
        }
    }
}

/// Connects this phone to the repo your computer syncs through: a token, the repo if it opens more than one, then the
/// passphrase if its key hasn't arrived through iCloud Keychain.
private struct GitHubForm: View {
    var done: () -> Void
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @Environment(\.openURL) private var openURL
    @State private var token = ""
    @State private var repos: [GitHubAPI.Repo]?
    @State private var code: GitHubDeviceFlow.Code?
    @State private var passphrase = ""
    @State private var busy = false
    @State private var problem: String?
    @State private var guide = false
    @State private var pasted: Int?
    /// Waiting for the passphrase. A sync that runs by itself meanwhile doesn't take the field away while you type.
    @State private var asking = false

    var body: some View {
        let sync = browser.sync!
        VStack(alignment: .leading, spacing: 14) {
            switch sync.status {
            case .off: signIn
            case .locked: unlock
            case .working where asking && !sync.unlocking: unlock
            default: connected
            }
            if let problem {
                Label { Text(verbatim: problem).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: "exclamationmark.circle") }
                    .font(.subheadline.weight(.medium)).foregroundStyle(look.accentText).accessibilityElement(children: .combine)
            }
        }
        .disabled(busy)
        .animation(Motion.fade, value: sync.status)
        .onChange(of: sync.status, initial: true) { _, now in
            if now == .working || now == .locked && asking { return }
            (asking, problem) = (now == .locked, nil)
        }
        .onChange(of: problem) { if let problem { browser.feel(.failed); UIAccessibility.post(notification: .announcement, argument: problem) } }
        .sheet(isPresented: $guide, onDismiss: { if pasted != nil { Task { await check() } } }) {
            GitHubGuide { (token, pasted) = ($0, $1) }.environment(browser).environment(\.look, look).tint(look.tint)
        }
    }

    // MARK: sign in and pick a repo

    @ViewBuilder private var signIn: some View {
        if let repos {
            Text("Which repo does your computer sync with?").font(.headline)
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
            WideButton("Use Another Token", action: startOver)
        } else if let code {
            Text("Enter this code on GitHub").font(.headline)
            Text(verbatim: code.user_code).font(.system(.largeTitle, design: .monospaced, weight: .bold)).textSelection(.enabled)
            WideButton("Copy Code and Open GitHub", prominent: true) {
                UIPasteboard.general.string = code.user_code
                if let u = URL(string: code.verification_uri) { openURL(u) }
            }
            ProgressView("Waiting for GitHub…").font(.footnote)
        } else {
            if !browser.sync.githubClientID.isEmpty {
                WideButton("Sign In With GitHub", prominent: true, busy: busy) { Task { await deviceFlow() } }
                Text("Or paste a token").font(.footnote).foregroundStyle(look.dim)
            }
            tokenSteps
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
        WideButton("Open GitHub", prominent: browser.sync.githubClientID.isEmpty && !typed) {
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
        busy = true
        defer { busy = false; code = nil }
        let flow = GitHubDeviceFlow(clientID: browser.sync.githubClientID)
        do {
            let c = try await flow.start()
            (code, busy) = (c, false)
            token = try await flow.token(for: c)
            await check()
        } catch { say(error) }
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
                token = ""
                problem = String(localized: "This token can’t open any private repo. Make a new one: under “Repository access”, choose “Only select repositories” and pick valerie-sync.")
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
                if repos == nil { token = "" }
                return problem = String(localized: "\(r.full_name) isn’t a repo that Valerie syncs with. ") + (repos == nil ? String(localized: "Make a new token and pick valerie-sync. If it isn’t in GitHub’s list, choose Set Up Sync in Valerie’s command bar on your computer first.") : String(localized: "Pick another one."))
            case .closed:
                (token, repos) = ("", nil)
                return problem = String(localized: "This token may not read \(r.full_name). Make a new one, and under “Permissions” set “Contents” to “Read and write”.")
            }
        } catch { return say(error) }
        await browser.sync.connect(token: token, repo: r.full_name)
        (token, repos) = ("", nil)
        if browser.sync.status == .idle { done() }
    }

    private func startOver() { (token, repos, problem) = ("", nil, nil) }

    private func say(_ error: any Error) { problem = (error as? SyncProblem)?.errorDescription ?? String(localized: "GitHub didn’t accept that. Check the token and try again.") }

    // MARK: the passphrase

    @ViewBuilder private var unlock: some View {
        Text("Your tabs are encrypted").font(.headline)
        Text("Type the sync passphrase you chose on your computer. You only do this once.").font(.subheadline).foregroundStyle(look.dim).fixedSize(horizontal: false, vertical: true)
        SecureField("Passphrase", text: $passphrase).textContentType(.password).submitLabel(.go).onSubmit(tryPassphrase)
            .padding(.horizontal, 16).frame(minHeight: 50).background(look.tile, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        WideButton(browser.sync.unlocking ? "Unlocking…" : "Unlock", prominent: true, busy: browser.sync.unlocking, action: tryPassphrase).disabled(passphrase.isEmpty)
    }

    private func tryPassphrase() {
        Task {
            if await browser.sync.unlock(passphrase) { passphrase = ""; problem = nil; if browser.sync.status == .idle { done() } } else { problem = String(localized: "That’s not the passphrase. Forgot it? Choose Sync Passphrase in Valerie’s command bar on your computer to set a new one.") }
        }
    }

    @ViewBuilder private var connected: some View {
        switch browser.sync.status {
        case .working:
            HStack(spacing: 12) { ProgressView(); Text("Getting your spaces and tabs…").font(.headline) }.frame(minHeight: 52)
        case .failed(let words):
            Text(verbatim: words).font(.headline).fixedSize(horizontal: false, vertical: true)
            WideButton("Try Again", prominent: true) { Task { await browser.sync.runByHand(); if browser.sync.status == .idle { done() } } }
            WideButton("Use Another Token") { browser.sync.signOut() }
        default:
            Label { Text(verbatim: browser.sync.repo ?? "") } icon: { Image(systemName: "checkmark.circle.fill").foregroundStyle(look.accentText) }.font(.headline)
            WideButton("Done", prominent: true) { done() }
        }
    }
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
