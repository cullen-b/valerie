#if canImport(UIKit)
import AuthenticationServices
import SwiftUI
import ValerieCore

/// Google's own page in the system's sign-in sheet. It has Safari's sign-ins, and Google refuses pages that an app controls.
private final class GoogleSheet: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?

    /// nil: you closed the sheet.
    func answer(_ page: URL, scheme: String) async throws -> URL? {
        defer { session = nil }
        do {
            return try await withCheckedThrowingContinuation { (c: CheckedContinuation<URL, any Error>) in
                let s = ASWebAuthenticationSession(url: page, callbackURLScheme: scheme) { @Sendable url, error in
                    if let url { c.resume(returning: url) } else { c.resume(throwing: error ?? CancellationError()) }
                }
                s.presentationContextProvider = self
                session = s
                s.start()
            }
        } catch let e as ASWebAuthenticationSessionError where e.code == .canceledLogin { return nil }
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return (windows.first { $0.activationState == .foregroundActive } ?? windows.first)?.keyWindow ?? ASPresentationAnchor()
    }
}

struct GoogleForm: View {
    var done: () -> Void
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @State private var sheet = GoogleSheet()
    @State private var problem: String?
    @State private var busy = false

    var body: some View {
        SyncSteps(problem: $problem, busy: busy, again: "Sign In Again", done: done) {
            Text("Valerie keeps its files in a hidden folder of its own in your Google Drive, and can’t see anything else there. Your tabs and passwords are encrypted with a passphrase that only you know. Google can read your settings.")
                .font(.body).foregroundStyle(look.dim).fixedSize(horizontal: false, vertical: true)
            WideButton("Sign In With Google", prominent: true, busy: busy) { Task { await signIn() } }
            Text("Use the same Google account on your other devices. On a computer, choose **Set Up Sync** in Valerie’s command bar.")
                .font(.footnote).foregroundStyle(look.dim).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func signIn() async {
        (busy, problem) = (true, nil)
        defer { busy = false }
        let google = GoogleSignIn(clientID: browser.sync.googleClientID)
        do {
            guard let answer = try await sheet.answer(google.page, scheme: google.scheme), let refresh = try await google.finish(answer) else { return }
            await browser.sync.connect(google: refresh)
        } catch {
            Log.line("sync", "the Google sign-in failed: \(error)")
            return problem = (error as? GoogleProblem)?.errorDescription ?? String(localized: "The Google sign-in didn’t finish. Try again.")
        }
        if browser.sync.status == .idle { done() }
    }
}
#endif
