#if canImport(UIKit)
import SwiftUI
import ValerieCore

/// Connects this phone to the repo your computer syncs through: sign in, pick the repo, then the passphrase if its key
/// hasn't arrived through iCloud Keychain.
struct SyncForm: View {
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

    var body: some View {
        let sync = browser.sync!
        VStack(alignment: .leading, spacing: 14) {
            switch sync.status {
            case .off: signIn
            case .locked: unlock
            default: connected
            }
            if let problem { Text(verbatim: problem).font(.footnote.weight(.medium)).foregroundStyle(look.accentText).fixedSize(horizontal: false, vertical: true) }
        }
        .disabled(busy)
        .animation(Motion.fade, value: sync.status)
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
        WideButton("Make a Token on GitHub", prominent: browser.sync.githubClientID.isEmpty && !typed) {
            openURL(GitHubAPI.newTokenPage(name: "Valerie on \(UIDevice.current.localizedModel), \(Date.now.formatted(.dateTime.day().month().hour(.twoDigits(amPM: .omitted)).minute()))"))
        }
        Text("On that page, under Repository access, choose **Only select repositories** and pick your sync repo (Valerie names it valerie-sync). Then make the token, copy it and come back.")
            .font(.subheadline).foregroundStyle(look.dim).fixedSize(horizontal: false, vertical: true)
        HStack(spacing: 8) {
            SecureField("GitHub token", text: $token).textContentType(.password).submitLabel(.go).onSubmit { Task { await check() } }.frame(minHeight: 52)
            if busy {
                ProgressView().frame(width: 52)
            } else if !typed {
                PasteButton(payloadType: String.self) { found in
                    guard let first = found.first else { return }
                    Task { @MainActor in
                        token = first
                        await check(pasted: UIPasteboard.general.changeCount)
                    }
                }
                .buttonBorderShape(.capsule).controlSize(.large).tint(look.tint)
            }
        }
        .padding(.leading, 16).padding(.trailing, 5).background(look.tile, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        if typed {
            WideButton("Continue", prominent: true, busy: busy) { Task { await check() } }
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

    /// - Parameter pasted: the clipboard's counter when the token came from it; while it's the same, it still holds the token.
    private func check(pasted: Int? = nil) async {
        token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard GitHubAPI.looksLikeToken(token) else {
            token = ""
            return problem = String(localized: "That isn’t a GitHub token: copy the one GitHub shows you after you make it, which starts with github_pat_.")
        }
        busy = true
        defer { busy = false }
        do {
            let found = try await browser.sync.repos(token: token)
            problem = nil
            if found.isEmpty {
                token = ""
                problem = String(localized: "This token can’t open any private repo. Make one that can open your sync repo.")
                return
            }
            // By its counter, because reading the clipboard would make the system ask you about it.
            if let pasted, pasted == UIPasteboard.general.changeCount { UIPasteboard.general.items = [] }
            if found.count == 1 || found.filter({ $0.full_name.hasSuffix("/valerie-sync") }).count == 1 {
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
        busy = true
        defer { busy = false }
        await browser.sync.connect(token: token, repo: r.full_name)
        (token, repos) = ("", nil)
        if browser.sync.status == .idle { done() }
    }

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
            if await browser.sync.unlock(passphrase) { passphrase = ""; problem = nil; if browser.sync.status == .idle { done() } } else { problem = String(localized: "That’s not the passphrase. Check it on your computer, in Valerie’s sync settings.") }
        }
    }

    @ViewBuilder private var connected: some View {
        switch browser.sync.status {
        case .working:
            HStack(spacing: 12) { ProgressView(); Text("Getting your spaces and tabs…").font(.headline) }.frame(minHeight: 52)
        case .failed(let words):
            Text(verbatim: words).font(.headline).fixedSize(horizontal: false, vertical: true)
            WideButton("Try Again", prominent: true) { Task { await browser.sync.run(); if browser.sync.status == .idle { done() } } }
            WideButton("Use Another Token") { browser.sync.disconnect() }
        default:
            Label { Text(verbatim: browser.sync.repo ?? "") } icon: { Image(systemName: "checkmark.circle.fill").foregroundStyle(look.accentText) }.font(.headline)
            WideButton("Done", prominent: true) { done() }
        }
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

struct SyncSetup: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.look) private var look

    var body: some View {
        NavigationStack {
            ScrollView { SyncForm { dismiss() }.padding(22) }
                .foregroundStyle(look.text)
                .background(Backdrop().ignoresSafeArea())
                .navigationTitle("Sync").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }
}

/// First launch: hello, sync if you like, and you're in. Every step can be skipped.
struct Welcome: View {
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @State private var step = 0

    var body: some View {
        ZStack {
            Backdrop().ignoresSafeArea()
            VStack(alignment: .leading, spacing: 0) {
                Spacer(minLength: 20)
                switch step {
                case 0: hello
                case 1: sync
                default: ready
                }
            }
            .frame(maxWidth: 460).padding(.horizontal, 26).padding(.bottom, 18)
            .id(step)
            .transition(.opacity)
        }
        .foregroundStyle(look.text)
        .animation(Motion.move, value: step)
    }

    @ViewBuilder private var hello: some View {
        Mark(size: 190, ink: look.text, dot: look.tint, draws: true).padding(.leading, -54).padding(.bottom, -6)
        Wordmark()
        Text("Your spaces and tabs, now in your hand.").font(.title3).foregroundStyle(look.dim).padding(.top, 8).padding(.bottom, 34)
        WideButton("Sync With My Computer", prominent: true) { step = 1 }
        WideButton("Start Without Sync") { finish() }.padding(.top, 10)
    }

    @ViewBuilder private var sync: some View {
        Text("Sync with your computer").font(.title.weight(.bold)).accessibilityAddTraits(.isHeader)
        Text("Valerie keeps your spaces and tabs in a private GitHub repo that only you can open.").font(.body).foregroundStyle(look.dim).padding(.top, 8).padding(.bottom, 22)
            .fixedSize(horizontal: false, vertical: true)
        SyncForm { step = 2 }
        Button("Not now") { finish() }.font(.body.weight(.medium)).foregroundStyle(look.dim).frame(maxWidth: .infinity, minHeight: 48).buttonStyle(.press).padding(.top, 6)
    }

    @ViewBuilder private var ready: some View {
        HStack(spacing: 14) {
            ForEach(Array(browser.state.spaces.prefix(6).enumerated()), id: \.offset) { i, s in
                let t = browser.theme(at: i)
                SpaceIcon(icon: browser.icon(at: i), name: s.name, size: 20).foregroundStyle(t.accentText).frame(width: 46, height: 46)
                    .background(LinearGradient(colors: [Color(t.bg1), Color(t.bg2)], startPoint: .top, endPoint: .bottom), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(look.line))
            }
        }
        .padding(.bottom, 22).accessibilityHidden(true)
        Text("Your spaces are here").font(.title.weight(.bold)).accessibilityAddTraits(.isHeader)
        Text("Swipe the bar at the bottom to move between them. Pull it up to see your tabs.").font(.body).foregroundStyle(look.dim).padding(.top, 8).padding(.bottom, 30)
            .fixedSize(horizontal: false, vertical: true)
        WideButton("Start Browsing", prominent: true) { finish() }
    }

    private func finish() { withAnimation(Motion.move) { browser.device.welcomed = true } }
}
#endif
