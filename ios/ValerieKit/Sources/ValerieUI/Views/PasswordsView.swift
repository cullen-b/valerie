#if canImport(UIKit)
import SwiftUI
import ValerieCore

/// The saved logins, once you've shown that it's you.
struct PasswordsView: View {
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @State private var words = ""
    @State private var all: [Login] = []
    @State private var problem = false
    @State private var adding = false

    var body: some View {
        let found = words.isEmpty ? all : all.filter { $0.site.localizedCaseInsensitiveContains(words) || $0.username.localizedCaseInsensitiveContains(words) }
        List {
            Section {
                if found.isEmpty {
                    Text(problem ? "The Keychain didn’t answer. Close this and try again." : words.isEmpty ? "Passwords you save show up here." : "Nothing found").foregroundStyle(look.dim)
                }
                ForEach(found) { l in
                    NavigationLink { LoginView(login: l) } label: {
                        HStack(spacing: 12) {
                            SiteIcon(url: l.origin, title: l.site, size: 24, fetches: false)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: l.site).lineLimit(1).truncationMode(.middle).foregroundStyle(look.text)
                                (l.username.isEmpty ? Text("No name") : Text(verbatim: l.username)).font(.footnote).lineLimit(1).foregroundStyle(look.dim)
                            }
                        }
                    }
                }
            } footer: {
                if words.isEmpty {
                    if browser.config.logins.syncs, browser.sync.isOn, !browser.sync.needsPassphrase, !waits {
                        Text("Kept in this device’s Keychain, and synced with your other devices, encrypted with your passphrase.")
                    } else {
                        Text("Kept in this device’s Keychain only.")
                    }
                }
            }
            .listRowBackground(look.tile)

            if words.isEmpty, waits {
                Section { Button("Sync Passwords") { Task { await browser.sync.syncLogins() } }.accessibilityIdentifier("sync-passwords") } footer: {
                    Text("These passwords never went to \(browser.sync.repo ?? ""), so they stay on this device until you show that it’s you.")
                }
                .listRowBackground(look.tile)
            }
            if words.isEmpty, browser.logins.offersToStopAsking {
                Section { Button("Stop Asking on This Device") { Task { await browser.logins.stopAsking() } }.accessibilityIdentifier("stop-asking") } footer: {
                    Text("Your settings open passwords without Face ID, Touch ID or the passcode. Here that starts once you agree.")
                }
                .listRowBackground(look.tile)
            }
            if words.isEmpty, !browser.device.neverSave.isEmpty {
                Section("Never Saved For") {
                    ForEach(browser.device.neverSave, id: \.self) { origin in
                        HStack {
                            Text(verbatim: Login(vault: "", origin: origin, username: "").site).lineLimit(1).truncationMode(.middle).foregroundStyle(look.text)
                            Spacer()
                            Button("Remove") { browser.device.neverSave.removeAll { $0 == origin } }.foregroundStyle(look.accentText)
                        }
                    }
                }
                .listRowBackground(look.tile)
            }
        }
        .scrollContentBackground(.hidden).background(Backdrop().ignoresSafeArea())
        .searchable(text: $words, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search Passwords")
        .textInputAutocapitalization(.never).autocorrectionDisabled()
        .toolbar { ToolbarItem(placement: .primaryAction) { Button("Add Password", systemImage: "plus") { adding = true }.disabled(!browser.logins.open).accessibilityIdentifier("add-password") } }
        .sheet(isPresented: $adding) { LoginEditor(old: nil) { _ in }.environment(browser).environment(\.look, look).tint(look.accentText) }
        .onChange(of: browser.logins.changes, initial: true) { read() }
        .modifier(OnlyForYou())
        .navigationTitle("Passwords").navigationBarTitleDisplayMode(.inline)
    }

    private var waits: Bool { browser.config.logins.syncs && browser.sync.loginsWait != nil }

    private func read() {
        do { (all, problem) = (try browser.logins.logins.all(), false) } catch {
            LoginDesk.log("reading the list", error)
            (all, problem) = ([], true)
        }
    }
}

/// Covers what's behind it until you show that it's you, and whenever the app isn't in front.
private struct OnlyForYou: ViewModifier {
    /// Asks by itself once, not again after a no.
    @State private var asked = false
    @State private var shown = false
    @State private var me = UUID()
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @Environment(\.scenePhase) private var phase

    func body(content: Content) -> some View {
        let desk: LoginDesk = browser.logins, covered = !desk.open || phase != .active
        ZStack {
            if desk.open || shown { content.disabled(!desk.open).accessibilityHidden(covered) } else { Color.clear }
            if covered {
                ZStack {
                    Backdrop().ignoresSafeArea()
                    if !desk.open {
                        VStack(spacing: 14) {
                            Image(systemName: "lock").font(.system(size: 34, weight: .medium)).foregroundStyle(look.dim).accessibilityHidden(true)
                            Text("Passwords are locked").font(.title3.weight(.semibold)).foregroundStyle(look.text)
                            if desk.needsPasscode { Text("Set a passcode on this device to see them.").font(.subheadline).foregroundStyle(look.dim) }
                            Button { Task { await desk.unlock() } } label: {
                                Text("Unlock").font(.body.weight(.semibold)).foregroundStyle(look.onAccent).padding(.horizontal, 26).frame(minHeight: 46).background(look.tint, in: Capsule())
                            }
                            .buttonStyle(.press).accessibilityIdentifier("unlock-passwords")
                        }
                    }
                }
                .contentShape(Rectangle()).transition(.identity)
            }
        }
        .onChange(of: desk.open, initial: true) { _, open in
            if open { shown = true } else { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }
        }
        .onAppear {
            desk.came(me)
            ask()
        }
        .onDisappear { desk.left(me) }
        .onChange(of: phase) { _, now in
            if now == .background { asked = false }
            ask()
        }
    }

    private func ask() {
        guard phase == .active, !browser.logins.open, !asked else { return }
        asked = true
        Task { await browser.logins.unlock() }
    }
}

/// One login: see it, copy it, change it.
private struct LoginView: View {
    @State var login: Login
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @Environment(\.dismiss) private var dismiss
    /// Read from the Keychain when you ask to see it.
    @State private var password: String?
    @State private var copied = ""
    @State private var editing = false
    @State private var deleting = false

    var body: some View {
        let desk: LoginDesk = browser.logins
        Form {
            Section {
                row("Name", login.username.isEmpty ? Text("No name") : Text(verbatim: login.username), copies: login.username.isEmpty ? nil : { UIPasteboard.general.string = login.username; browser.feel(.snap); return true })
                HStack {
                    row("Password", (password.map { Text(verbatim: $0).font(.body.monospaced()) } ?? Text(verbatim: "••••••••")), copies: { read().map(desk.copy) != nil })
                    Button { password = password == nil ? read() : nil } label: { Image(systemName: password == nil ? "eye" : "eye.slash").foregroundStyle(look.dim).target() }
                        .buttonStyle(.press).accessibilityLabel(password == nil ? "Show password" : "Hide password").accessibilityIdentifier("show-password")
                }
                LabeledContent("Site") { Text(verbatim: login.site).lineLimit(1).truncationMode(.middle) }
                if browser.config.logins.vaults.count > 1 { LabeledContent("Vault") { Text(verbatim: login.vault) } }
            } footer: {
                Text(copied == "Password" ? "Copied. In a minute it’s gone from the clipboard." : copied.isEmpty ? "Tap the name or the password to copy it." : "Copied")
            }
            .listRowBackground(look.tile)
            Section {
                Button("Open Site") { browser.sheet = nil; browser.open(login.origin) }
                Button("Edit") { editing = true }.accessibilityIdentifier("edit-login")
                Button("Delete", role: .destructive) { deleting = true }
            }
            .listRowBackground(look.tile)
        }
        .scrollContentBackground(.hidden).background(Backdrop().ignoresSafeArea())
        .confirmationDialog("Delete this password?", isPresented: $deleting, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { if desk.change({ try desk.logins.delete(login) }) != nil { dismiss() } }
        } message: { Text(browser.config.logins.syncs && browser.sync.isOn ? "It goes from your other devices too." : "You can’t undo this.") }
        .sheet(isPresented: $editing) {
            LoginEditor(old: login) { login = $0; password = nil }.environment(browser).environment(\.look, look).tint(look.accentText)
        }
        .onChange(of: desk.open) { (password, deleting) = (nil, false) }
        .modifier(OnlyForYou())
        // Not the site: the title stays while the app is covered.
        .navigationTitle("Password").navigationBarTitleDisplayMode(.inline)
    }

    /// - Parameter copies: whether there was something to copy.
    private func row(_ name: String, _ text: Text, copies: (() -> Bool)?) -> some View {
        Button {
            if copies?() == true {
                copied = name
                UIAccessibility.post(notification: .announcement, argument: String(localized: "Copied"))
            }
        } label: {
            LabeledContent { text.foregroundStyle(look.text).lineLimit(3).multilineTextAlignment(.trailing) } label: { Text(LocalizedStringKey(name)).foregroundStyle(look.dim) }.contentShape(Rectangle())
        }
        .buttonStyle(.press).accessibilityHint(copies == nil ? "" : "Copies it").accessibilityIdentifier("login-\(name.lowercased())")
    }

    private func read() -> String? {
        do { return try browser.logins.logins.password(of: login) } catch {
            LoginDesk.log("reading a password", error)
            browser.feel(.failed)
            return nil
        }
    }
}

private struct LoginEditor: View {
    var old: Login?
    var saved: (Login) -> Void
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @Environment(\.dismiss) private var dismiss
    @State private var site = ""
    @State private var name = ""
    @State private var password = ""
    /// The saved one, as far as this editor has heard.
    @State private var seen = ""
    @State private var vault = ""
    @State private var shows = false
    @State private var problem: LocalizedStringKey?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Site") { TextField("example.com", text: $site).keyboardType(.URL).accessibilityIdentifier("login-site") }
                    LabeledContent("Name") { TextField("Name or email", text: $name).keyboardType(.emailAddress).accessibilityIdentifier("login-name") }
                    HStack {
                        LabeledContent("Password") {
                            // Never a SecureField: the system would ask to save the password in its own list too.
                            if shows {
                                TextField("Required", text: $password).font(.body.monospaced()).textContentType(.oneTimeCode).accessibilityIdentifier("login-secret")
                            } else {
                                Text(verbatim: password.isEmpty ? "" : "••••••••").foregroundStyle(look.dim).accessibilityLabel("Hidden")
                            }
                        }
                        Button { shows.toggle() } label: { Image(systemName: shows ? "eye.slash" : "eye").foregroundStyle(look.dim).target() }
                            .buttonStyle(.press).accessibilityLabel(shows ? "Hide password" : "Show password")
                    }
                    if browser.config.logins.vaults.count > 1 || !browser.config.logins.vaults.contains(vault) {
                        Picker("Vault", selection: $vault) { ForEach(vaults, id: \.self) { Text(verbatim: $0).tag($0) } }
                    }
                } footer: { if let problem { Text(problem).foregroundStyle(.red) } }
                .listRowBackground(look.tile)
                Section {
                    Button("Generate Strong Password") { (password, shows) = (Logins.strongPassword(), true) }.accessibilityIdentifier("generate-password")
                }
                .listRowBackground(look.tile)
            }
            .multilineTextAlignment(.trailing).textInputAutocapitalization(.never).autocorrectionDisabled()
            .scrollContentBackground(.hidden).background(Backdrop().ignoresSafeArea())
            .modifier(OnlyForYou())
            .navigationTitle(old == nil ? "New Password" : "Edit Password").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save", action: save).disabled(password.isEmpty || site.isEmpty || !browser.logins.open) }
            }
        }
        .presentationBackground { Backdrop().ignoresSafeArea() }
        .onAppear(perform: begin)
        .onChange(of: browser.logins.open) { shows = false }
    }

    private var vaults: [String] { browser.config.logins.vaults + (browser.config.logins.vaults.contains(vault) ? [] : [vault]) }

    private func begin() {
        guard vault.isEmpty else { return }
        vault = old?.vault ?? browser.config.logins.vaults(of: browser.profile(of: browser.space))[0]
        shows = old == nil
        guard let old else { return }
        (site, name) = (old.site, old.username)
        do {
            seen = try browser.logins.logins.password(of: old) ?? ""
            password = seen
        } catch {
            LoginDesk.log("reading a password", error)
            problem = "The Keychain didn’t answer. Close this and try again."
        }
    }

    private func save() {
        let desk: LoginDesk = browser.logins, text = site.trimmingCharacters(in: .whitespaces)
        guard let origin = text == old?.site ? old?.origin : Logins.origin(of: text.contains("://") ? text : "https://" + text), text == old?.site || origin.contains(".") || Logins.isSafe(origin) && origin.contains("localhost") else {
            return problem = "Type the site’s address, such as example.com"
        }
        let new = Login(vault: vault, origin: origin, username: name.trimmingCharacters(in: .whitespaces))
        let done = desk.change { () throws -> Logins.Edited in
            if let old { return try desk.logins.edit(old, to: new, password: password, seen: seen) }
            if try desk.logins.password(of: new) != nil { return .nameTaken }
            return try desk.logins.save(new, password: password) ? .saved : .nameTaken
        }
        guard let done else { return problem = "The Keychain didn’t answer. Try again." }
        switch done {
        case .saved: break
        case .nameTaken: return problem = "There’s already a password with this name for this site"
        case .changedMeanwhile:
            let now = old.flatMap { try? desk.logins.password(of: $0) }
            seen = now ?? ""
            return problem = now == nil ? "Meanwhile this password was deleted on another device. Save again to keep it here." : "Meanwhile this password was changed on another device. Save again to replace it with yours."
        }
        browser.feel(.done)
        saved(new)
        dismiss()
    }
}
#endif
#if canImport(UIKit)
import SwiftUI
import ValerieCore

/// The saved logins, once you've shown that it's you.
struct PasswordsView: View {
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @State private var words = ""
    @State private var all: [Login] = []
    @State private var problem = false
    @State private var adding = false

    var body: some View {
        let found = words.isEmpty ? all : all.filter { $0.site.localizedCaseInsensitiveContains(words) || $0.username.localizedCaseInsensitiveContains(words) }
        List {
            Section {
                if found.isEmpty {
                    Text(problem ? "The Keychain didn’t answer. Close this and try again." : words.isEmpty ? "Passwords you save show up here." : "Nothing found").foregroundStyle(look.dim)
                }
                ForEach(found) { l in
                    NavigationLink { LoginView(login: l) } label: {
                        HStack(spacing: 12) {
                            SiteIcon(url: l.origin, title: l.site, size: 24, fetches: false)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: l.site).lineLimit(1).truncationMode(.middle).foregroundStyle(look.text)
                                (l.username.isEmpty ? Text("No name") : Text(verbatim: l.username)).font(.footnote).lineLimit(1).foregroundStyle(look.dim)
                            }
                        }
                    }
                }
            } footer: {
                if words.isEmpty {
                    if browser.config.logins.syncs, browser.sync.isOn, !browser.sync.needsPassphrase, !waits {
                        Text("Kept in this device’s Keychain, and synced with your other devices, encrypted with your passphrase.")
                    } else {
                        Text("Kept in this device’s Keychain only.")
                    }
                }
            }
            .listRowBackground(look.tile)

            if words.isEmpty, waits {
                Section { Button("Sync Passwords") { Task { await browser.sync.syncLogins() } }.accessibilityIdentifier("sync-passwords") } footer: {
                    Text("These passwords never went to \(browser.sync.repo ?? ""), so they stay on this device until you show that it’s you.")
                }
                .listRowBackground(look.tile)
            }
            if words.isEmpty, browser.logins.offersToStopAsking {
                Section { Button("Stop Asking on This Device") { Task { await browser.logins.stopAsking() } }.accessibilityIdentifier("stop-asking") } footer: {
                    Text("Your settings open passwords without Face ID, Touch ID or the passcode. Here that starts once you agree.")
                }
                .listRowBackground(look.tile)
            }
            if words.isEmpty, !browser.device.neverSave.isEmpty {
                Section("Never Saved For") {
                    ForEach(browser.device.neverSave, id: \.self) { origin in
                        HStack {
                            Text(verbatim: Login(vault: "", origin: origin, username: "").site).lineLimit(1).truncationMode(.middle).foregroundStyle(look.text)
                            Spacer()
                            Button("Remove") { browser.device.neverSave.removeAll { $0 == origin } }.foregroundStyle(look.accentText)
                        }
                    }
                }
                .listRowBackground(look.tile)
            }
        }
        .scrollContentBackground(.hidden).background(Backdrop().ignoresSafeArea())
        .searchable(text: $words, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search Passwords")
        .textInputAutocapitalization(.never).autocorrectionDisabled()
        .toolbar { ToolbarItem(placement: .primaryAction) { Button("Add Password", systemImage: "plus") { adding = true }.disabled(!browser.logins.open).accessibilityIdentifier("add-password") } }
        .sheet(isPresented: $adding) { LoginEditor(old: nil) { _ in }.environment(browser).environment(\.look, look).tint(look.accentText) }
        .onChange(of: browser.logins.changes, initial: true) { read() }
        .modifier(OnlyForYou())
        .navigationTitle("Passwords").navigationBarTitleDisplayMode(.inline)
    }

    private var waits: Bool { browser.config.logins.syncs && browser.sync.loginsWait != nil }

    private func read() {
        do { (all, problem) = (try browser.logins.logins.all(), false) } catch {
            LoginDesk.log("reading the list", error)
            (all, problem) = ([], true)
        }
    }
}

/// Covers what's behind it until you show that it's you, and whenever the app isn't in front.
private struct OnlyForYou: ViewModifier {
    /// Asks by itself once, not again after a no.
    @State private var asked = false
    @State private var shown = false
    @State private var me = UUID()
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @Environment(\.scenePhase) private var phase

    func body(content: Content) -> some View {
        let desk: LoginDesk = browser.logins, covered = !desk.open || phase != .active
        ZStack {
            if desk.open || shown { content.disabled(!desk.open).accessibilityHidden(covered) } else { Color.clear }
            if covered {
                ZStack {
                    Backdrop().ignoresSafeArea()
                    if !desk.open {
                        VStack(spacing: 14) {
                            Image(systemName: "lock").font(.system(size: 34, weight: .medium)).foregroundStyle(look.dim).accessibilityHidden(true)
                            Text("Passwords are locked").font(.title3.weight(.semibold)).foregroundStyle(look.text)
                            if desk.needsPasscode { Text("Set a passcode on this device to see them.").font(.subheadline).foregroundStyle(look.dim) }
                            Button { Task { await desk.unlock() } } label: {
                                Text("Unlock").font(.body.weight(.semibold)).foregroundStyle(look.onAccent).padding(.horizontal, 26).frame(minHeight: 46).background(look.tint, in: Capsule())
                            }
                            .buttonStyle(.press).accessibilityIdentifier("unlock-passwords")
                        }
                    }
                }
                .contentShape(Rectangle()).transition(.identity)
            }
        }
        .onChange(of: desk.open, initial: true) { _, open in
            if open { shown = true } else { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }
        }
        .onAppear {
            desk.came(me)
            ask()
        }
        .onDisappear { desk.left(me) }
        .onChange(of: phase) { _, now in
            if now == .background { asked = false }
            ask()
        }
    }

    private func ask() {
        guard phase == .active, !browser.logins.open, !asked else { return }
        asked = true
        Task { await browser.logins.unlock() }
    }
}

/// One login: see it, copy it, change it.
private struct LoginView: View {
    @State var login: Login
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @Environment(\.dismiss) private var dismiss
    /// Read from the Keychain when you ask to see it.
    @State private var password: String?
    @State private var copied = ""
    @State private var editing = false
    @State private var deleting = false

    var body: some View {
        let desk: LoginDesk = browser.logins
        Form {
            Section {
                row("Name", login.username.isEmpty ? Text("No name") : Text(verbatim: login.username), copies: login.username.isEmpty ? nil : { UIPasteboard.general.string = login.username; browser.feel(.snap); return true })
                HStack {
                    row("Password", (password.map { Text(verbatim: $0).font(.body.monospaced()) } ?? Text(verbatim: "••••••••")), copies: { read().map(desk.copy) != nil })
                    Button { password = password == nil ? read() : nil } label: { Image(systemName: password == nil ? "eye" : "eye.slash").foregroundStyle(look.dim).target() }
                        .buttonStyle(.press).accessibilityLabel(password == nil ? "Show password" : "Hide password").accessibilityIdentifier("show-password")
                }
                LabeledContent("Site") { Text(verbatim: login.site).lineLimit(1).truncationMode(.middle) }
                if browser.config.logins.vaults.count > 1 { LabeledContent("Vault") { Text(verbatim: login.vault) } }
            } footer: {
                Text(copied == "Password" ? "Copied. In a minute it’s gone from the clipboard." : copied.isEmpty ? "Tap the name or the password to copy it." : "Copied")
            }
            .listRowBackground(look.tile)
            Section {
                Button("Open Site") { browser.sheet = nil; browser.open(login.origin) }
                Button("Edit") { editing = true }.accessibilityIdentifier("edit-login")
                Button("Delete", role: .destructive) { deleting = true }
            }
            .listRowBackground(look.tile)
        }
        .scrollContentBackground(.hidden).background(Backdrop().ignoresSafeArea())
        .confirmationDialog("Delete this password?", isPresented: $deleting, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { if desk.change({ try desk.logins.delete(login) }) != nil { dismiss() } }
        } message: { Text(browser.config.logins.syncs && browser.sync.isOn ? "It goes from your other devices too." : "You can’t undo this.") }
        .sheet(isPresented: $editing) {
            LoginEditor(old: login) { login = $0; password = nil }.environment(browser).environment(\.look, look).tint(look.accentText)
        }
        .onChange(of: desk.open) { (password, deleting) = (nil, false) }
        .modifier(OnlyForYou())
        // Not the site: the title stays while the app is covered.
        .navigationTitle("Password").navigationBarTitleDisplayMode(.inline)
    }

    /// - Parameter copies: whether there was something to copy.
    private func row(_ name: String, _ text: Text, copies: (() -> Bool)?) -> some View {
        Button {
            if copies?() == true {
                copied = name
                UIAccessibility.post(notification: .announcement, argument: String(localized: "Copied"))
            }
        } label: {
            LabeledContent { text.foregroundStyle(look.text).lineLimit(3).multilineTextAlignment(.trailing) } label: { Text(LocalizedStringKey(name)).foregroundStyle(look.dim) }.contentShape(Rectangle())
        }
        .buttonStyle(.press).accessibilityHint(copies == nil ? "" : "Copies it").accessibilityIdentifier("login-\(name.lowercased())")
    }

    private func read() -> String? {
        do { return try browser.logins.logins.password(of: login) } catch {
            LoginDesk.log("reading a password", error)
            browser.feel(.failed)
            return nil
        }
    }
}

private struct LoginEditor: View {
    var old: Login?
    var saved: (Login) -> Void
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @Environment(\.dismiss) private var dismiss
    @State private var site = ""
    @State private var name = ""
    @State private var password = ""
    /// The saved one, as far as this editor has heard.
    @State private var seen = ""
    @State private var vault = ""
    @State private var shows = false
    @State private var problem: LocalizedStringKey?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Site") { TextField("example.com", text: $site).keyboardType(.URL).accessibilityIdentifier("login-site") }
                    LabeledContent("Name") { TextField("Name or email", text: $name).keyboardType(.emailAddress).accessibilityIdentifier("login-name") }
                    HStack {
                        LabeledContent("Password") {
                            // Never a SecureField: the system would ask to save the password in its own list too.
                            if shows {
                                TextField("Required", text: $password).font(.body.monospaced()).textContentType(.oneTimeCode).accessibilityIdentifier("login-secret")
                            } else {
                                Text(verbatim: password.isEmpty ? "" : "••••••••").foregroundStyle(look.dim).accessibilityLabel("Hidden")
                            }
                        }
                        Button { shows.toggle() } label: { Image(systemName: shows ? "eye.slash" : "eye").foregroundStyle(look.dim).target() }
                            .buttonStyle(.press).accessibilityLabel(shows ? "Hide password" : "Show password")
                    }
                    if browser.config.logins.vaults.count > 1 || !browser.config.logins.vaults.contains(vault) {
                        Picker("Vault", selection: $vault) { ForEach(vaults, id: \.self) { Text(verbatim: $0).tag($0) } }
                    }
                } footer: { if let problem { Text(problem).foregroundStyle(.red) } }
                .listRowBackground(look.tile)
                Section {
                    Button("Generate Strong Password") { (password, shows) = (Logins.strongPassword(), true) }.accessibilityIdentifier("generate-password")
                }
                .listRowBackground(look.tile)
            }
            .multilineTextAlignment(.trailing).textInputAutocapitalization(.never).autocorrectionDisabled()
            .scrollContentBackground(.hidden).background(Backdrop().ignoresSafeArea())
            .modifier(OnlyForYou())
            .navigationTitle(old == nil ? "New Password" : "Edit Password").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save", action: save).disabled(password.isEmpty || site.isEmpty || !browser.logins.open) }
            }
        }
        .presentationBackground { Backdrop().ignoresSafeArea() }
        .onAppear(perform: begin)
        .onChange(of: browser.logins.open) { shows = false }
    }

    private var vaults: [String] { browser.config.logins.vaults + (browser.config.logins.vaults.contains(vault) ? [] : [vault]) }

    private func begin() {
        guard vault.isEmpty else { return }
        vault = old?.vault ?? browser.config.logins.vaults(of: browser.profile(of: browser.space))[0]
        shows = old == nil
        guard let old else { return }
        (site, name) = (old.site, old.username)
        do {
            seen = try browser.logins.logins.password(of: old) ?? ""
            password = seen
        } catch {
            LoginDesk.log("reading a password", error)
            problem = "The Keychain didn’t answer. Close this and try again."
        }
    }

    private func save() {
        let desk: LoginDesk = browser.logins, text = site.trimmingCharacters(in: .whitespaces)
        guard let origin = text == old?.site ? old?.origin : Logins.origin(of: text.contains("://") ? text : "https://" + text), text == old?.site || origin.contains(".") || Logins.isSafe(origin) && origin.contains("localhost") else {
            return problem = "Type the site’s address, such as example.com"
        }
        let new = Login(vault: vault, origin: origin, username: name.trimmingCharacters(in: .whitespaces))
        let done = desk.change { () throws -> Logins.Edited in
            if let old { return try desk.logins.edit(old, to: new, password: password, seen: seen) }
            if try desk.logins.password(of: new) != nil { return .nameTaken }
            return try desk.logins.save(new, password: password) ? .saved : .nameTaken
        }
        guard let done else { return problem = "The Keychain didn’t answer. Try again." }
        switch done {
        case .saved: break
        case .nameTaken: return problem = "There’s already a password with this name for this site"
        case .changedMeanwhile:
            let now = old.flatMap { try? desk.logins.password(of: $0) }
            seen = now ?? ""
            return problem = now == nil ? "Meanwhile this password was deleted on another device. Save again to keep it here." : "Meanwhile this password was changed on another device. Save again to replace it with yours."
        }
        browser.feel(.done)
        saved(new)
        dismiss()
    }
}
#endif
