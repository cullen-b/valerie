#if canImport(UIKit)
import MessageUI
import SwiftUI
import ValerieCore

extension Browser {
    /// From Settings, the search field, a shake, or a button of your own.
    func reportBug() {
        guard !config.reports.ways(token: nil).isEmpty else { return say("Reports are off in Valerie’s settings") }
        commandBar = nil
        sheet = .report
    }

    var shakeReports: Bool { config.mobile.action(for: .shake)?.steps == [.command(.report)] }

    /// The page you're on, never one in a private tab.
    fileprivate var pageToReport: String? {
        guard space.kind != .private, !isLocked(state.activeSpace), let url = activeTab.flatMap({ state.tabs[$0]?.url }), url.hasPrefix("http") else { return nil }
        return url
    }

    /// Every open tab, without the private ones and those of a locked space.
    fileprivate var tabsToReport: [BugReport.Tab] {
        state.spaces.indices.filter { state.spaces[$0].kind != .private && !isLocked($0) }.flatMap { state.spaces[$0].today }.compactMap { state.tabs[$0] }.filter { $0.url.hasPrefix("http") }.map { .init(title: $0.displayTitle, url: $0.url) }
    }

    /// Nothing in here says who you are: not the phone's name, and not your repo.
    fileprivate var factsToReport: [String] {
        let info = Bundle.main.infoDictionary, d = UIDevice.current
        var name = utsname()
        uname(&name)
        let model = withUnsafeBytes(of: &name.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        let syncs = switch sync.status {
        case .off: "off"
        case .idle, .working: "on"
        case .locked, .choosing: "waits for the passphrase"
        case .failed(let why): "failed (\(why))"
        }
        return ["Valerie \(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?"))", "\(d.model) (\(model)), \(d.systemName) \(d.systemVersion)", "Sync: \(syncs)"]
    }
}

/// "Report a Bug": what went wrong, what goes along with it, and where it goes. Nothing leaves the phone before you send it.
struct ReportSheet: View {
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @Environment(\.dismiss) private var dismiss
    @State private var withPage = true
    @State private var withTabs = false
    @State private var withLog = true
    @State private var log = ""
    @State private var token: String?
    /// GitHub didn't let this sign-in post, so its own page does it.
    @State private var refused = false
    @State private var byMail: Bool?
    @State private var busy = false
    @State private var problem: String?
    @State private var writing = false
    @FocusState private var typing: Bool

    var body: some View {
        @Bindable var browser = browser
        let page = browser.pageToReport, tabs = browser.tabsToReport, report = report, hours = Int(browser.config.reports.logHours)
        NavigationStack {
            Form {
                Section {
                    TextField("What went wrong?", text: $browser.reportDraft, prompt: Text("What you did, what happened, and what you expected"), axis: .vertical)
                        .lineLimit(4...10).focused($typing).accessibilityIdentifier("report-text")
                } header: { Text("What went wrong?") } footer: {
                    // Up here the keyboard can't cover that an issue is public.
                    Text(verbatim: destination)
                }
                .listRowBackground(look.tile)

                if page != nil || !tabs.isEmpty || !log.isEmpty {
                    Section {
                        if let page { extra("This page’s address", page, $withPage).accessibilityIdentifier("report-page") }
                        if !tabs.isEmpty { extra("The addresses of all open tabs", String(localized: "\(tabs.count) open, without private ones"), $withTabs).accessibilityIdentifier("report-tabs") }
                        if !log.isEmpty { extra("Valerie’s log", String(localized: "The last \(hours) hours: errors and what Valerie did"), $withLog).accessibilityIdentifier("report-log") }
                    } header: { Text("Include") }
                    .listRowBackground(look.tile)
                }

                Section {
                    if ways.count > 1 {
                        Picker("Send with", selection: Binding(get: { way == .email }, set: { byMail = $0 })) {
                            Text(verbatim: "GitHub").tag(false)
                            Text("Email").tag(true)
                        }
                    }
                    DisclosureGroup("What will be sent") {
                        Text(verbatim: report.text(for: way)).font(.caption.monospaced()).foregroundStyle(look.dim).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading).accessibilityIdentifier("report-preview")
                    }
                }
                .listRowBackground(look.tile)
            }
            .scrollContentBackground(.hidden).background(Backdrop().ignoresSafeArea())
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Report a Bug").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if busy { ProgressView() } else {
                        Button(way == .post ? "Send" : "Continue") { send(report) }.disabled(report.what.isEmpty).accessibilityIdentifier("report-send")
                    }
                }
            }
        }
        .presentationDetents([.large]).presentationDragIndicator(.visible)
        .presentationBackground { Backdrop().ignoresSafeArea() }
        .interactiveDismissDisabled(busy)
        .onAppear {
            token = browser.sync.gitHubToken
            typing = true
        }
        .task {
            let hours = browser.config.reports.logHours
            if hours > 0 { log = await Task.detached { Log.recent(hours: hours) }.value }
        }
        .sheet(isPresented: $writing) {
            MailComposer(to: browser.config.reports.email, title: "Valerie: " + report.title, text: report.text(for: .email)) { sent in
                writing = false
                if sent { done() }
            }
            .ignoresSafeArea()
        }
        .alert("The report wasn’t sent", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {} message: { Text(verbatim: problem ?? "") }
    }

    private var ways: [BugReport.Way] { browser.config.reports.ways(token: token, refused: refused) }
    private var way: BugReport.Way { byMail.flatMap { mail in ways.first { ($0 == .email) == mail } } ?? ways.first ?? .email }

    private var report: BugReport {
        BugReport(what: browser.reportDraft, facts: browser.factsToReport, page: withPage ? browser.pageToReport : nil, tabs: withTabs ? browser.tabsToReport : [], log: withLog ? log : nil).fitted(for: way)
    }

    private var destination: String {
        let r = browser.config.reports
        return switch way {
        case .post: String(localized: "Posted from your GitHub account as an issue on \(r.repo), where everybody can read it.")
        case .page: String(localized: "Opens GitHub with the report filled in, and you submit it there. It’s an issue on \(r.repo), where everybody can read it.")
        case .email: String(localized: "Opens an email to \(r.email) with the report in it, and you send it.")
        }
    }

    private func extra(_ title: LocalizedStringKey, _ detail: String, _ on: Binding<Bool>) -> some View {
        Toggle(isOn: on) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(verbatim: detail).font(.footnote).foregroundStyle(look.dim).lineLimit(2)
            }
        }
    }

    private func send(_ r: BugReport) {
        typing = false
        switch way {
        case .post: post(r)
        case .page:
            let whole = r.fitsPage
            // More than an address holds: the text comes along on the clipboard.
            if !whole { UIPasteboard.general.string = r.text(for: .page) }
            finish()
            browser.open(r.issuePage(in: browser.config.reports.repo, withText: whole).absoluteString)
            if !whole { browser.say("The report is copied. Paste it into the issue") }
        case .email:
            if MFMailComposeViewController.canSendMail() { return writing = true }
            guard let url = r.mail(to: browser.config.reports.email) else { return }
            UIApplication.shared.open(url) { ok in
                if ok { return finish() }
                UIPasteboard.general.string = r.text(for: .email)
                problem = String(localized: "There’s no email app on this \(UIDevice.current.localizedModel). The report is copied, so you can paste it into an email to \(browser.config.reports.email).")
            }
        }
    }

    private func post(_ r: BugReport) {
        guard let token else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                let url = try await GitHubAPI(token: token).openIssue(in: browser.config.reports.repo, title: r.title, body: r.text(for: .post))
                done(("Show", { [weak browser] in _ = browser?.open(url) }))
            } catch {
                Log.line("report", "GitHub didn't take it: \(error)")
                browser.feel(.failed)
                switch error as? SyncProblem {
                case .notFound, .signedOut:
                    refused = true
                    problem = String(localized: "GitHub doesn’t let this sign-in post there. Tap Continue to finish it on GitHub’s own page, or send an email.")
                case .offline: problem = String(localized: "You’re offline. Your report is still here for when you’re back.")
                default: problem = String(localized: "GitHub didn’t take it. Try again, or send an email.")
                }
            }
        }
    }

    private func done(_ action: (label: LocalizedStringResource, run: () -> Void)? = nil) {
        browser.feel(.done)
        finish()
        browser.say("Report sent. Thank you!", action: action)
    }

    private func finish() {
        browser.reportDraft = ""
        dismiss()
    }
}

/// Apple Mail's own window for a new email.
private struct MailComposer: UIViewControllerRepresentable {
    var to, title, text: String
    var done: (Bool) -> Void

    final class Coordinator: NSObject, MFMailComposeViewControllerDelegate {
        var done: (Bool) -> Void
        init(_ done: @escaping (Bool) -> Void) { self.done = done }
        func mailComposeController(_ c: MFMailComposeViewController, didFinishWith result: MFMailComposeResult, error: (any Error)?) {
            if let error { Log.line("report", "the email wasn't sent: \(error)") }
            done(result == .sent)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(done) }

    func makeUIViewController(context: Context) -> MFMailComposeViewController {
        let c = MFMailComposeViewController()
        c.mailComposeDelegate = context.coordinator
        c.setToRecipients([to])
        c.setSubject(title)
        c.setMessageBody(text, isHTML: false)
        return c
    }

    func updateUIViewController(_ c: MFMailComposeViewController, context: Context) {}
}
#endif
