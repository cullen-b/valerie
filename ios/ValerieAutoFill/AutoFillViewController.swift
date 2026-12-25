import AuthenticationServices
import LocalAuthentication
import SwiftUI
import ValerieLinks

/// Valerie's saved passwords in other apps. iOS shows this after you pick Valerie above the keyboard, and only when you turned that on in Settings.
@objc(AutoFillViewController)
final class AutoFillViewController: ASCredentialProviderViewController {
    private let desk = AutoFillDesk()

    override func viewDidLoad() {
        super.viewDidLoad()
        desk.done = { [weak self] l in
            self?.extensionContext.completeRequest(withSelectedCredential: ASPasswordCredential(user: l.username, password: l.password), completionHandler: nil)
        }
        desk.cancel = { [weak self] in self?.end(.userCanceled) }
        let host = UIHostingController(rootView: AutoFillList(desk: desk))
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
    }

    private func end(_ code: ASExtensionError.Code) { extensionContext.cancelRequest(withError: ASExtensionError(code)) }

    /// The whole list, those for the app or site that asks first.
    override func prepareCredentialList(for serviceIdentifiers: [ASCredentialServiceIdentifier]) { desk.asking = serviceIdentifiers.map(\.identifier) }

    /// You tapped one login above the keyboard. Never without showing that it's you, so iOS brings up the screen below.
    override func provideCredentialWithoutUserInteraction(for request: any ASCredentialRequest) { end(.userInteractionRequired) }

    override func prepareInterfaceToProvideCredential(for request: any ASCredentialRequest) {
        guard request.type == .password, let id = request.credentialIdentity.recordIdentifier else { return end(.credentialIdentityNotFound) }
        (desk.asking, desk.only) = ([request.credentialIdentity.serviceIdentifier.identifier], id)
    }
}

@Observable final class AutoFillDesk {
    enum Step: Equatable { case locked, open, nothingYet, failed }
    /// Why they stay shut: the device has no passcode.
    private(set) var needsPasscode = false
    var asking: [String] = []
    /// The one login that you picked already.
    @ObservationIgnored var only: String?
    private(set) var step = Step.locked
    private(set) var logins: [AutoFillLogin] = []
    @ObservationIgnored private var reading = false
    @ObservationIgnored var done: (AutoFillLogin) -> Void = { _ in }
    @ObservationIgnored var cancel: () -> Void = {}

    func unlock() async {
        guard !reading, step != .open else { return }
        reading = true
        defer { reading = false }
        let why = String(localized: "Fill in a password that you saved in Valerie")
        // The Keychain waits for your face, so not here.
        let found = await Task.detached { () -> Result<[AutoFillLogin], AutoFillBox.Trouble> in
            do throws(AutoFillBox.Trouble) { return .success(try AutoFillBox.read(why)) } catch { return .failure(error) }
        }.value
        switch found {
        case .success(let all):
            // One that changed or went since iOS last heard of it: then you pick from the list.
            if let only, let l = all.first(where: { $0.id == only }) { return done(l) }
            (logins, step) = (all, .open)
        case .failure(.nothingYet): step = .nothingYet
        case .failure(.canceled): step = .locked
        case .failure:
            needsPasscode = !LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)
            step = .failed
        }
    }
}

private struct AutoFillList: View {
    var desk: AutoFillDesk
    @State private var words = ""

    var body: some View {
        NavigationStack {
            Group { if desk.step == .open { list } else { note } }
                .navigationTitle("Valerie Passwords").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { desk.cancel() } } }
        }
        .tint(Color(.brand))
        .task { await desk.unlock() }
    }

    private var list: some View {
        let found = words.isEmpty ? desk.logins : desk.logins.filter { $0.site.localizedCaseInsensitiveContains(words) || $0.username.localizedCaseInsensitiveContains(words) }
        let (here, others) = AutoFillLogin.sorted(found, for: desk.asking)
        return List {
            if !here.isEmpty { Section("Suggested") { rows(here) } }
            if !others.isEmpty { Section(here.isEmpty ? "All Passwords" : "Other Passwords") { rows(others) } }
        }
        .overlay { if found.isEmpty { Text(words.isEmpty ? "No passwords saved in Valerie yet." : "Nothing found").foregroundStyle(.secondary) } }
        .searchable(text: $words, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search Passwords")
        .textInputAutocapitalization(.never).autocorrectionDisabled()
    }

    private func rows(_ logins: [AutoFillLogin]) -> some View {
        ForEach(logins) { l in
            Button { desk.done(l) } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: l.site).foregroundStyle(Color.primary).lineLimit(1).truncationMode(.middle)
                    (l.username.isEmpty ? Text("No name") : Text(verbatim: l.username)).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .accessibilityIdentifier("autofill-choice")
        }
    }

    private var note: some View {
        VStack(spacing: 14) {
            Image(systemName: desk.step == .nothingYet ? "key" : "lock").font(.system(size: 34, weight: .medium)).foregroundStyle(.secondary).accessibilityHidden(true)
            Text(desk.step == .nothingYet ? "Open Valerie once" : "Passwords are locked").font(.title3.weight(.semibold))
            if desk.step == .nothingYet { Text("Then your saved passwords show up here.").font(.subheadline).foregroundStyle(.secondary) }
            if desk.step == .failed { Text(desk.needsPasscode ? "Set a passcode on this device to use them." : "They couldn’t be opened. Try again.").font(.subheadline).foregroundStyle(.secondary) }
            if desk.step != .nothingYet { Button("Unlock") { Task { await desk.unlock() } }.buttonStyle(.borderedProminent).buttonBorderShape(.capsule).controlSize(.large) }
        }
        .multilineTextAlignment(.center).padding(32)
    }
}

private extension UIColor {
    /// The accent of Valerie's icon, as in the share sheet.
    static let brand = UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 0.50, green: 0.42, blue: 0.93, alpha: 1) : UIColor(red: 0.40, green: 0.31, blue: 0.83, alpha: 1) }
}
