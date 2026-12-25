#if canImport(UIKit)
import Observation
import SwiftUI
import ValerieCore
import WebKit

/// GitHub's page for a new token, with what to do on it underneath, one step at a time. The steps follow the page's
/// address; what's on the page is never read, so the token comes back with Paste.
struct GitHubGuide: View {
    /// The token, and the clipboard's counter when it was pasted.
    var done: (String, Int) -> Void
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var page: GitHubPage?
    @State private var step = TokenStep.signIn
    @State private var problem: String?
    @AccessibilityFocusState private var reading: Bool

    static var address: URL {
        GitHubAPI.newTokenPage(name: "Valerie on \(UIDevice.current.localizedModel), \(Date.now.formatted(.dateTime.day().month().hour(.twoDigits(amPM: .omitted)).minute()))")
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            ZStack {
                Rectangle().fill(Color(uiColor: .systemBackground))
                if let page { WebViewHolder(web: page.web) }
                if page?.failed == true { offline }
            }
            .overlay(alignment: .top) { if page?.loading == true { ProgressView().controlSize(.small).padding(8).glass(Circle(), look: look).padding(.top, 10) } }
            strip
        }
        .foregroundStyle(look.text).background(Backdrop().ignoresSafeArea())
        // The keyboard covers the steps while you sign in, instead of pushing them up over the page.
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .interactiveDismissDisabled()
        .modifier(PageSized())
        .onAppear { if page == nil { page = GitHubPage(Self.address, browser: browser) } }
        .onChange(of: page?.url) { _, url in if let url { go(to: .at(url, after: step)) } }
    }

    private var header: some View {
        HStack(spacing: 0) {
            Button("Close", systemImage: "xmark") { dismiss() }.labelStyle(.iconOnly).font(.system(size: 16, weight: .semibold)).target(52, 52)
            Spacer(minLength: 0)
            // Where you're about to type a password.
            Label { Text(verbatim: page?.url?.host() ?? "github.com") } icon: { Image(systemName: page?.secure == true ? "lock.fill" : "lock.open.fill").font(.footnote) }
                .font(.subheadline.weight(.medium)).lineLimit(1)
            Spacer(minLength: 0)
            Button("Open in Another Browser", systemImage: "arrow.up.forward.app") {
                openURL(Self.address)
                dismiss()
            }
            .labelStyle(.iconOnly).font(.system(size: 17, weight: .medium)).target(52, 52)
        }
        .buttonStyle(.press).padding(.horizontal, 4)
    }

    private var strip: some View {
        let last = step == .copy
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                StepNumber(n: step.rawValue + 1)
                VStack(alignment: .leading, spacing: 3) {
                    Text(step.words).font(.subheadline)
                    if let problem {
                        Text(verbatim: problem).font(.footnote.weight(.medium)).foregroundStyle(look.accentText)
                    } else if let note = step.note {
                        Text(note).font(.footnote).foregroundStyle(look.dim)
                    }
                }
                .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine).accessibilityFocused($reading).accessibilityIdentifier("github-step")
            }
            HStack(spacing: 4) {
                Button("Previous step", systemImage: "chevron.backward") { go(to: TokenStep(rawValue: step.rawValue - 1) ?? step) }
                    .disabled(step.rawValue == 0).target()
                Text("Step \(step.rawValue + 1) of \(TokenStep.allCases.count)").font(.footnote).monospacedDigit().foregroundStyle(look.dim)
                Button("Next step", systemImage: "chevron.forward") { go(to: TokenStep(rawValue: step.rawValue + 1) ?? step) }
                    .disabled(last).target()
                Spacer(minLength: 0)
                if last {
                    PasteButton(payloadType: String.self) { found in
                        guard let text = found.first else { return }
                        Task { @MainActor in take(text) }
                    }
                    .labelStyle(.titleAndIcon).buttonBorderShape(.capsule).controlSize(.large).tint(look.pasteTint)
                }
            }
            .labelStyle(.iconOnly).font(.system(size: 15, weight: .semibold)).buttonStyle(.press).padding(.leading, -10)
        }
        .padding(.horizontal, 18).padding(.top, 14).padding(.bottom, 6)
        .frame(maxWidth: 560).frame(maxWidth: .infinity)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .animation(Motion.fade, value: step)
    }

    private var offline: some View {
        VStack(spacing: 14) {
            Text("GitHub didn’t open").font(.headline)
            Text("Check your connection, then try again.").font(.subheadline).foregroundStyle(.secondary)
            Button("Try Again") { page?.open(Self.address) }.buttonStyle(.bordered)
        }
        .foregroundStyle(Color(uiColor: .label)).frame(maxWidth: .infinity, maxHeight: .infinity).background(Color(uiColor: .systemBackground))
    }

    private func go(to next: TokenStep) {
        guard next != step else { return }
        (step, problem) = (next, nil)
        reading = true
    }

    private func take(_ text: String) {
        let token = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard GitHubAPI.looksLikeToken(token) else {
            problem = String(localized: "That isn’t a GitHub token. Tap the copy button beside the new token first: it starts with github_pat_.")
            return reading = true
        }
        done(token, UIPasteboard.general.changeCount)
        dismiss()
    }
}

extension TokenStep {
    /// The names in bold are the ones on GitHub's page.
    var words: LocalizedStringKey {
        switch self {
        case .signIn: "Sign in with the GitHub account that your computer syncs with."
        case .repo: "Under **Repository access**, choose **Only select repositories**, then pick **valerie-sync**."
        case .generate: "At the end of the page, tap **Generate token**, and again to confirm."
        case .copy: "Copy the new token with the button beside it, then tap **Paste**."
        }
    }

    var note: LocalizedStringKey? {
        switch self {
        case .signIn: nil
        case .repo: "Not in the list? Turn on sync in Valerie on your computer first."
        case .generate: "The name, the expiration and the permission (Contents: Read and write) are filled in."
        case .copy: "GitHub shows it only this once."
        }
    }
}

struct StepNumber: View {
    var n: Int
    @Environment(\.look) private var look
    @ScaledMetric(relativeTo: .subheadline) private var size = 24

    var body: some View {
        Text(verbatim: "\(n)").font(.system(.footnote, design: .rounded, weight: .bold)).monospacedDigit().foregroundStyle(look.text)
            .frame(width: size, height: size).background(look.active, in: Circle()).accessibilityHidden(true)
    }
}

/// A sheet as large as a page on an iPad, instead of a small form.
private struct PageSized: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 18, *) { content.presentationSizing(.page) } else { content }
    }
}

private struct WebViewHolder: UIViewRepresentable {
    var web: WKWebView
    func makeUIView(context: Context) -> WKWebView { web }
    func updateUIView(_ view: WKWebView, context: Context) {}
}

/// One page that isn't a tab. It shares the sign-ins of the first space, so you're signed in to GitHub there afterwards.
@Observable private final class GitHubPage: NSObject, WKNavigationDelegate, WKUIDelegate {
    @ObservationIgnored let web: WKWebView
    @ObservationIgnored private var watching: [NSKeyValueObservation] = []
    private(set) var url: URL?
    private(set) var loading = true
    private(set) var secure = false
    private(set) var failed = false

    init(_ address: URL, browser: Browser) {
        let first = browser.config.spaces.first
        web = WKWebView(frame: .zero, configuration: browser.engine.configuration(store: browser.engine.store(profile: first?.profile ?? first?.name ?? "Personal"), passkeys: browser.offersPasskeys))
        super.init()
        web.navigationDelegate = self
        web.uiDelegate = self
        web.allowsBackForwardNavigationGestures = true
        // GitHub changes its address without loading a new page, so the address itself is watched.
        watching = [
            web.observe(\.url) { [weak self] w, _ in MainActor.assumeIsolated { if let u = w.url { self?.url = u } } },
            web.observe(\.isLoading) { [weak self] w, _ in MainActor.assumeIsolated { self?.loading = w.isLoading } },
            web.observe(\.hasOnlySecureContent) { [weak self] w, _ in MainActor.assumeIsolated { self?.secure = w.hasOnlySecureContent } },
        ]
        open(address)
    }

    func open(_ address: URL) {
        failed = false
        web.load(URLRequest(url: address))
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        if (error as? URLError)?.code == .cancelled { return }
        Log.line("sync", "GitHub's token page didn't open: \((error as NSError).domain) \((error as NSError).code)")
        failed = true
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { webView.reload() }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        webView.load(action.request)
        return nil
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async -> Bool {
        guard var top = webView.window?.rootViewController else { return false }
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        return await withCheckedContinuation { answer in
            let a = UIAlertController(title: frame.securityOrigin.host, message: message, preferredStyle: .alert)
            a.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel) { _ in answer.resume(returning: false) })
            a.addAction(UIAlertAction(title: "OK", style: .default) { _ in answer.resume(returning: true) })
            top.present(a, animated: true)
        }
    }
}
#endif
