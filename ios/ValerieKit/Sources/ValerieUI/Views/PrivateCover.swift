#if canImport(UIKit)
import LocalAuthentication
import SwiftUI
import ValerieCore

extension Browser {
    /// Private tabs are open, and you have to show that it's you to see them again.
    var privateHidden: Bool { privateLocked && state.spaces.contains { $0.kind == .private } }

    /// Without a passcode nobody could prove anything, so nothing is locked.
    func lockPrivate() {
        guard config.mobile.locksPrivate, state.spaces.contains(where: { $0.kind == .private }) else { return }
        privateLocked = Self.standIn != nil || Self.canProve
        // Nothing of theirs may stay up over the cover.
        if privateLocked, space.kind == .private { clearOver() }
    }

    func unlockPrivate() {
        guard privateLocked else { return }
        prove(String(localized: "Show your private tabs")) { self.privateLocked = false }
    }

    // MARK: spaces with a lock

    /// You locked it on this phone, and that counts.
    func isLocked(_ i: Int) -> Bool { config.mobile.spaceLock && state.spaces.indices.contains(i) && state.spaces[i].locked == true && state.spaces[i].kind != .private }

    /// It's locked, and you haven't shown that it's you since you came back to Valerie.
    func hides(_ i: Int) -> Bool { spacesLocked && isLocked(i) }

    /// The tabs you closed, without those of a space that's hidden now.
    var closedShown: [ClosedTab] {
        let hidden = state.spaces.indices.filter(hides).map { state.spaces[$0].name }
        return hidden.isEmpty ? state.closed : state.closed.filter { !hidden.contains($0.space) }
    }

    func lockSpaces() {
        spacesLocked = true
        if hides(state.activeSpace) { clearOver() }
    }

    /// Shows all locked spaces until you leave Valerie. One look is enough for them together.
    func unlockSpaces(then: @escaping () -> Void = {}) {
        guard spacesLocked, state.spaces.indices.contains(where: isLocked) else { return then() }
        prove(String(localized: "Open your locked spaces")) {
            self.spacesLocked = false
            then()
        }
    }

    /// Asks who you are first, both ways: the lock mustn't open the other locked spaces, nor go away by itself.
    func setLock(_ on: Bool, for i: Int) {
        guard Self.standIn != nil || Self.canProve else { return say("Set a passcode for this \(UIDevice.current.localizedModel) first") }
        let name = state.spaces[i].name
        prove(on ? String(localized: "Lock this space") : String(localized: "Take the lock off this space")) { [self] in
            guard let i = editable(name) else { return }
            spacesLocked = false
            edit { $0.spaces[i].locked = on ? true : nil }
            feel(.snap)
        }
    }

    /// To a space that you can see, if there is one.
    func leaveHidden() { go(toSpace: state.spaces.indices.first { state.spaces[$0].kind != .private && !hides($0) } ?? state.spaces.firstIndex { $0.kind != .private } ?? 0) }
    var hasOpenSpace: Bool { state.spaces.indices.contains { state.spaces[$0].kind != .private && !hides($0) } }

    /// What this device checks: "Face ID", "Touch ID" or its passcode.
    static var proof: String {
        let c = LAContext()
        _ = c.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        return switch c.biometryType {
        case .faceID: String(localized: "Face ID")
        case .touchID: String(localized: "Touch ID")
        case .opticID: String(localized: "Optic ID")
        default: String(localized: "Passcode")
        }
    }

    private func clearOver() { (sheet, commandBar, drawerOpen, gridOpen) = (nil, nil, false, false) }

    private static var canProve: Bool { LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) }

    private func prove(_ why: String, then: @escaping () -> Void) {
        guard !unlocking else { return }
        unlocking = true
        Task {
            defer { unlocking = false }
            if let wait = Self.standIn {
                try? await Task.sleep(for: .seconds(wait))
                return then()
            }
            // The passcode went away since: iOS has nothing to ask for any more.
            if !Self.canProve { return then() }
            if (try? await LAContext().evaluatePolicy(.deviceOwnerAuthentication, localizedReason: why)) == true { then() }
        }
    }

    /// Test runs lock without Face ID, which a simulator can't answer: `VALERIE_LOCK` says yes after that many seconds.
    private static var standIn: Double? {
        #if DEBUG
        ProcessInfo.processInfo.environment["VALERIE_LOCK"].map { $0 == "1" ? 0 : Double($0) ?? 0 }
        #else
        nil
        #endif
    }
}

/// Over everything while a private tab or a locked space is on screen: when you're in the app switcher, and until you show that it's you.
struct PrivateCover: View {
    var browser: Browser
    @Environment(\.scenePhase) private var phase

    var body: some View {
        if isPrivate { privateTabs } else if let i = lockedSpace { space(i) }
    }

    private var isPrivate: Bool {
        if browser.space.kind == .private { return true }
        guard let b = browser.between else { return false }
        let i = Int(b.rounded())
        return browser.state.spaces.indices.contains(i) && browser.state.spaces[i].kind == .private
    }

    @ViewBuilder private var privateTabs: some View {
        let locked = browser.privateHidden, away = phase != .active && browser.config.mobile.coversPrivate && !browser.unlocking
        if locked || away {
            cover("eye.slash", Text("Private tabs"), Theme.privateTabs, locked: locked, id: "unlock-private", unlock: { browser.unlockPrivate() }, leave: { browser.leavePrivate() })
        }
    }

    @ViewBuilder private func space(_ i: Int) -> some View {
        let locked = browser.hides(i), away = phase != .active && !browser.unlocking
        let leave: (() -> Void)? = browser.hasOpenSpace && browser.between == nil ? { browser.leaveHidden() } : nil
        if locked || away {
            cover("lock.fill", Text(verbatim: browser.state.spaces[i].name), browser.theme(at: i), locked: locked, id: "unlock-space", unlock: { browser.unlockSpaces() }, leave: leave)
        }
    }

    /// The locked space on screen. A swipe shows a strip of the next one from its first moment on.
    private var lockedSpace: Int? {
        let at = browser.between.map { [Int($0.rounded(.down)), Int($0.rounded(.up))] } ?? [browser.state.activeSpace]
        return at.first { browser.hides($0) } ?? at.first { browser.isLocked($0) }
    }

    private func cover(_ symbol: String, _ title: Text, _ look: Theme, locked: Bool, id: String, unlock: @escaping () -> Void, leave: (() -> Void)?) -> some View {
        ZStack {
            Backdrop().ignoresSafeArea()
            VStack(spacing: 14) {
                Image(systemName: symbol).font(.system(size: 34, weight: .medium)).foregroundStyle(look.dim).accessibilityHidden(true)
                title.font(.title3.weight(.semibold)).foregroundStyle(look.text).multilineTextAlignment(.center)
                if locked {
                    Button(action: unlock) {
                        Text("Unlock").font(.body.weight(.semibold)).foregroundStyle(look.onAccent).padding(.horizontal, 26).frame(minHeight: 46).background(look.tint, in: Capsule())
                    }
                    .accessibilityIdentifier(id)
                    if let leave { Button("Other Tabs", action: leave).foregroundStyle(look.accentText).frame(minHeight: 44) }
                }
            }
            .padding(.horizontal, 32).buttonStyle(.press)
        }
        .environment(\.look, look).environment(\.colorScheme, look.scheme)
        .contentShape(Rectangle())
        .accessibilityAddTraits(.isModal)
        .transition(.identity)
        .task(id: phase == .active && locked && browser.between == nil) { if phase == .active, locked, browser.between == nil { unlock() } }
    }
}
#endif
