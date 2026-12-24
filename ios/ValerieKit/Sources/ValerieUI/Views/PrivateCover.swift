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
        privateLocked = Self.noCheck || LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)
        // Nothing of theirs may stay up over the cover.
        if privateLocked, space.kind == .private { (sheet, commandBar, drawerOpen) = (nil, nil, false) }
    }

    func unlockPrivate() {
        guard privateLocked, !unlocking else { return }
        unlocking = true
        Task {
            defer { unlocking = false }
            if Self.noCheck { return privateLocked = false }
            if (try? await LAContext().evaluatePolicy(.deviceOwnerAuthentication, localizedReason: String(localized: "Show your private tabs"))) == true { privateLocked = false }
        }
    }

    /// Test runs lock without Face ID, which a simulator can't answer.
    private static var noCheck: Bool {
        #if DEBUG
        ProcessInfo.processInfo.environment["VALERIE_LOCK"] != nil
        #else
        false
        #endif
    }
}

/// Over everything while a private tab is on screen: when you're in the app switcher, and until you show that it's you.
struct PrivateCover: View {
    var browser: Browser
    @Environment(\.scenePhase) private var phase

    var body: some View {
        let here = browser.space.kind == .private || (browser.between.map { b in browser.state.spaces.indices.contains(Int(b.rounded())) && browser.state.spaces[Int(b.rounded())].kind == .private } ?? false)
        let locked = here && browser.privateHidden, look = Theme.privateTabs
        if locked || here && phase != .active && browser.config.mobile.coversPrivate && !browser.unlocking {
            ZStack {
                Backdrop().ignoresSafeArea()
                VStack(spacing: 14) {
                    Image(systemName: "eye.slash").font(.system(size: 34, weight: .medium)).foregroundStyle(look.dim).accessibilityHidden(true)
                    Text("Private tabs").font(.title3.weight(.semibold)).foregroundStyle(look.text)
                    if locked {
                        Button { browser.unlockPrivate() } label: {
                            Text("Unlock").font(.body.weight(.semibold)).foregroundStyle(look.onAccent).padding(.horizontal, 26).frame(minHeight: 46).background(look.tint, in: Capsule())
                        }
                        .accessibilityIdentifier("unlock-private")
                        Button("Other Tabs") { browser.leavePrivate() }.foregroundStyle(look.accentText).frame(minHeight: 44)
                    }
                }
                .buttonStyle(.press)
            }
            .environment(\.look, look).environment(\.colorScheme, look.scheme)
            .contentShape(Rectangle())
            .accessibilityAddTraits(.isModal)
            .transition(.identity)
            .task(id: phase == .active && locked) { if phase == .active, locked { browser.unlockPrivate() } }
        }
    }
}
#endif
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
        privateLocked = Self.noCheck || LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)
    }

    func unlockPrivate() {
        guard privateLocked, !unlocking else { return }
        unlocking = true
        Task {
            defer { unlocking = false }
            if Self.noCheck { return privateLocked = false }
            if (try? await LAContext().evaluatePolicy(.deviceOwnerAuthentication, localizedReason: String(localized: "Show your private tabs"))) == true { privateLocked = false }
        }
    }

    /// Test runs lock without Face ID, which a simulator can't answer.
    private static var noCheck: Bool {
        #if DEBUG
        ProcessInfo.processInfo.environment["VALERIE_LOCK"] != nil
        #else
        false
        #endif
    }
}

/// Over everything while a private tab is on screen: when you're in the app switcher, and until you show that it's you.
struct PrivateCover: View {
    var browser: Browser
    @Environment(\.scenePhase) private var phase

    var body: some View {
        let here = browser.space.kind == .private || (browser.between.map { b in browser.state.spaces.indices.contains(Int(b.rounded())) && browser.state.spaces[Int(b.rounded())].kind == .private } ?? false)
        let locked = here && browser.privateHidden, look = Theme.privateTabs
        if locked || here && phase != .active && browser.config.mobile.coversPrivate && !browser.unlocking {
            ZStack {
                Backdrop().ignoresSafeArea()
                VStack(spacing: 14) {
                    Image(systemName: "eye.slash").font(.system(size: 34, weight: .medium)).foregroundStyle(look.dim).accessibilityHidden(true)
                    Text("Private tabs").font(.title3.weight(.semibold)).foregroundStyle(look.text)
                    if locked {
                        Button { browser.unlockPrivate() } label: {
                            Text("Unlock").font(.body.weight(.semibold)).foregroundStyle(look.onAccent).padding(.horizontal, 26).frame(minHeight: 46).background(look.tint, in: Capsule())
                        }
                        .accessibilityIdentifier("unlock-private")
                        Button("Other Tabs") { browser.leavePrivate() }.foregroundStyle(look.accentText).frame(minHeight: 44)
                    }
                }
                .buttonStyle(.press)
            }
            .environment(\.look, look).environment(\.colorScheme, look.scheme)
            .contentShape(Rectangle())
            .accessibilityAddTraits(.isModal)
            .transition(.identity)
            .task(id: phase == .active && locked) { if phase == .active, locked { browser.unlockPrivate() } }
        }
    }
}
#endif
