#if canImport(UIKit)
import LocalAuthentication
import SwiftUI
import UniformTypeIdentifiers
import ValerieCore
import WebKit

/// Saved logins on the way to a page and back. A page never learns that any exist: its script, in a world of its own, only says that you
/// tapped a sign-in field, and gets one password after you picked it here and showed that it's you.
@Observable final class LoginDesk: NSObject, WKScriptMessageHandler {
    /// The logins for the sign-in field you're in.
    struct Offer {
        weak var page: Page?
        var frame: WKFrameInfo
        var origin: String
        /// Made for this one tap on this one field; the script fills nothing without it.
        var key: String
        var takesPassword: Bool
        var logins: [Login]
        let began = ContinuousClock.now
    }

    /// A sign-in that may be saved. Its password is only here, until you say what to do with it or the time is up.
    struct Saving {
        weak var page: Page?
        var login: Login
        var isNew: Bool
        var password: String
        var vaults: [String]
        let id = UUID()
    }

    private(set) var offer: Offer?
    private(set) var saving: Saving?
    /// You showed that it's you, for the list of passwords, until you leave it.
    private(set) var open = false
    /// The device has no passcode, so nobody can show that it's them.
    private(set) var needsPasscode = false
    /// Goes up when a login changes, here or by a sync.
    private(set) var changes = 0
    @ObservationIgnored let logins: Logins
    @ObservationIgnored private unowned let browser: Browser
    @ObservationIgnored private var filling: Offer?
    @ObservationIgnored private var asking = false
    /// The name you gave on the first of two pages of a sign-in.
    @ObservationIgnored private var names: [TabID: (origin: String, name: String, at: ContinuousClock.Instant)] = [:]
    /// Logins you said Not Now to, until Valerie closes.
    @ObservationIgnored private var declined: Set<String> = []
    @ObservationIgnored private var savingEnds: Task<Void, Never>?
    /// The screens with passwords that show now. Leaving the last one locks them.
    @ObservationIgnored private var screens: Set<UUID> = []
    #if DEBUG
    /// Test runs can't answer Face ID: "no" stands for a face that isn't yours. Of several, such as "yes,no", the last one stays.
    @ObservationIgnored private var answers = (ProcessInfo.processInfo.environment["VALERIE_LOCK"] ?? "").split(separator: ",").map { $0 != "no" }
    #endif

    init(_ browser: Browser) {
        self.browser = browser
        var box = KeychainLoginBox()
        #if DEBUG
        // Test runs have a folder of their own, and so a list of their own.
        let folder = browser.store.folder.lastPathComponent, env = ProcessInfo.processInfo.environment
        if folder.hasPrefix("Test-") {
            box = KeychainLoginBox(account: folder)
            if env["VALERIE_FRESH"] != nil { box.erase() }
        }
        #endif
        logins = Logins(box: box)
    }

    private var config: LoginConfig { browser.config.logins }

    // MARK: the page's script

    private static let name = "valerieLogins"
    private static let world = WKContentWorld.world(name: "valerie-logins")

    /// What a login field is, and which name goes with which password, is as in ui/content.js.
    private static func script(saves: Bool) -> String { """
    (() => {
      const here = location.origin, around = location.ancestorOrigins;
      if (!/^https?:$/.test(location.protocol) || self.origin !== here) return;
      if (self !== top && (!around?.length || [...around].some(o => o !== here))) return;
      const say = m => webkit.messageHandlers.\(name).postMessage(m);
      let shadows = false, touched = -1e9, offer = null, offered = -1e9, filling = false, sent = '', held = null, timer = 0;
      const now = () => performance.now(), recent = ms => now() - touched < ms;
      const visible = e => e.getClientRects().length > 0;
      const target = e => e.composedPath()[0];
      const active = () => { let a = document.activeElement; while (a?.shadowRoot?.activeElement) a = a.shadowRoot.activeElement; return a; };
      const inputs = () => {
        if (!shadows) return [...document.querySelectorAll('input')];
        const out = [], walk = root => { for (const e of root.querySelectorAll('*')) { if (e instanceof HTMLInputElement) out.push(e); if (e.shadowRoot) walk(e.shadowRoot); } };
        walk(document);
        return out;
      };
      // A box that shows its password for a moment is still one.
      const were = new WeakSet();
      const isPassword = i => i.type === 'password' || were.has(i);
      const passwords = () => inputs().filter(i => i.type === 'password' && visible(i));
      const passwordFor = f => f.type === 'password' ? f : passwords().find(p => p.form === f.form);
      const nameFor = pw => {
        const all = inputs().filter(i => i.form === pw.form);
        let best = null;
        for (const i of all) { if (i === pw) break; if (/^(text|email|tel)$/.test(i.type) && !were.has(i) && visible(i)) best = i; }
        return best || all.find(i => /username|email/.test(i.autocomplete) || i.type === 'email');
      };
      const isLogin = f => {
        if (isPassword(f) || f.type === 'email' || /username|email/.test(f.autocomplete)) return true;
        if (!/^(text|tel)$/.test(f.type)) return false;
        if (/user|email|login|account|identifier/i.test(f.name + ' ' + f.id)) return true;
        const pw = passwords()[0];
        return !!pw && f === nameFor(pw);
      };

      for (const kind of ['touchend', 'click', 'keydown']) addEventListener(kind, e => { if (e.isTrusted) touched = now(); }, { capture: true, passive: true });
      const show = f => {
        if (!(f instanceof HTMLInputElement) || f.readOnly || f.disabled) return;
        if (f.getRootNode() !== document) shadows = true;
        if (!isLogin(f)) return;
        offer = { field: f, key: [...crypto.getRandomValues(new Uint8Array(16))].join('.') };
        offered = now();
        say({ kind: 'field', key: offer.key, password: !!passwordFor(f) });
      };
      // The page can focus a field too, but not without a finger that was just there.
      addEventListener('focusin', e => {
        if (target(e).type === 'password') were.add(target(e));
        if (e.isTrusted && !filling && recent(1000)) show(target(e));
      }, true);
      addEventListener('click', e => { if (e.isTrusted && target(e) === active() && now() - offered > 600) show(target(e)); }, true);
      addEventListener('focusout', () => setTimeout(() => { if (offer && active() !== offer.field) say({ kind: 'gone', key: offer.key }); }, 150), true);

      const setter = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set;
      const put = (f, text) => {
        f.focus();
        setter.call(f, text);
        for (const kind of ['input', 'change']) f.dispatchEvent(new Event(kind, { bubbles: true, composed: true }));
      };
      globalThis.valerieFill = (key, name, password) => {
        const f = offer?.key === key ? offer.field : null;
        if (!f?.isConnected) return false;
        offer = null;
        filling = true;
        try {
          const user = isPassword(f) ? nameFor(f) : f;
          if (name && user && visible(user) && !user.readOnly && !user.disabled) put(user, name);
          const pw = password === null ? null : passwordFor(f);
          if (pw?.isConnected && pw.type === 'password' && visible(pw)) put(pw, password);
        } finally { filling = false; }
        return true;
      };
      if (!\(saves)) return;

      const read = form => {
        const all = inputs().filter(i => isPassword(i) && i.value && visible(i) && (form === undefined || i.form === form));
        // Current, new and the new one again: the new one is what to save.
        const field = all.find(p => /\\bnew-password\\b/.test(p.autocomplete)) || all.at(-1);
        return field && { field, name: nameFor(field)?.value || '', password: field.value };
      };
      const send = c => {
        clearInterval(timer);
        held = null;
        const what = c.name + '\\0' + c.password;
        if (what !== sent) say({ kind: 'sent', name: c.name, password: c.password });
        sent = what;
      };
      // The first of two pages: only a name.
      const only = () => { const u = inputs().find(i => i.value && visible(i) && isLogin(i)); if (u) say({ kind: 'name', name: u.value }); };
      addEventListener('submit', e => {
        if (!e.isTrusted || !recent(5000)) return;
        const c = read(target(e));
        c ? send(c) : only();
      }, true);
      // A button without a form counts once the password's box is gone, which it isn't after Show Password or a wrong one.
      const press = form => {
        const c = read(form);
        if (!c) return only();
        clearInterval(timer);
        held = c;
        const until = now() + 10000;
        timer = setInterval(() => {
          if (now() > until) { clearInterval(timer); held = null; } else if (!c.field.isConnected || !visible(c.field)) send(c);
        }, 400);
      };
      addEventListener('click', e => {
        const b = e.isTrusted && e.composedPath().find(n => n.matches?.('button, input[type=submit], [role=button]'));
        if (b) press(b.form ?? undefined);
      }, true);
      addEventListener('keydown', e => { if (e.isTrusted && e.key === 'Enter' && target(e) instanceof HTMLInputElement && isLogin(target(e))) press(target(e).form); }, true);
      addEventListener('pagehide', () => { if (held) send(held); });
    })();
    """ }

    /// With both settings off, pages don't get the script.
    func watch(_ page: Page) {
        guard config.fills || config.offersToSave else { return }
        let c = page.web.configuration.userContentController
        let saves = config.offersToSave && page.web.configuration.websiteDataStore.isPersistent
        c.addUserScript(WKUserScript(source: Self.script(saves: saves), injectionTime: .atDocumentStart, forMainFrameOnly: false, in: Self.world))
        c.add(self, contentWorld: Self.world, name: Self.name)
    }

    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let kind = body["kind"] as? String,
              let page = message.webView?.navigationDelegate as? Page, page.web === message.webView else { return }
        if kind == "gone" { return offer?.key == body["key"] as? String ? offer = nil : () }
        guard let origin = Self.origin(of: message.frameInfo, in: page) else { return }
        switch kind {
        case "field":
            offer = nil
            guard config.fills, let key = body["key"] as? String, let takes = body["password"] as? Bool else { return }
            do {
                let found = try logins.offered(for: origin, in: config.offered(for: page.profile))
                if !found.isEmpty { offer = Offer(page: page, frame: message.frameInfo, origin: origin, key: key, takesPassword: takes, logins: found) }
            } catch { Self.log("reading the saved logins", error) }
        case "name":
            guard mayOffer(page, origin), let name = body["name"] as? String else { return }
            names[page.id] = (origin, name, .now)
        case "sent":
            guard mayOffer(page, origin), let name = body["name"] as? String, let password = body["password"] as? String else { return }
            sent(name, password, origin, page)
        default: break
        }
    }

    /// The site that this frame shows, as WebKit knows it. nil where nothing is offered: a site without https, and a frame of another site.
    private static func origin(of frame: WKFrameInfo, in page: Page) -> String? {
        let s = frame.securityOrigin
        guard let site = Logins.origin(scheme: s.protocol, host: s.host, port: s.port), Logins.isSafe(site),
              frame.isMainFrame || Logins.origin(of: page.web.url?.absoluteString ?? "") == site else { return nil }
        return site
    }

    // MARK: filling

    func fill(_ login: Login) {
        // A finger that was on its way to something in the page doesn't count.
        guard let o = offer, let page = o.page, filling == nil, ContinuousClock.now - o.began > .milliseconds(350), o.logins.contains(login) else { return }
        filling = o
        Task {
            defer { filling = nil }
            guard await isYou(String(localized: "Fill in your password for \(login.site)")) else { return }
            // Meanwhile the page may have gone somewhere else, or been closed.
            guard filling != nil, o.page != nil else { return browser.say(String(localized: "The page changed. Tap the field again.")) }
            do {
                guard let password = try logins.password(of: login) else { return browser.say(String(localized: "That password isn’t saved any more")) }
                let about: [String: Any] = ["key": o.key, "name": login.username, "password": o.takesPassword ? password : NSNull()]
                let done = await withCheckedContinuation { c in
                    page.web.__callAsyncJavaScript("return globalThis.valerieFill?.(key, name, password) === true", arguments: about, inFrame: o.frame, in: Self.world) { found, _ in
                        c.resume(returning: found as? Bool ?? false)
                    }
                }
                guard done else { return browser.say(String(localized: "The page changed. Tap the field again.")) }
                if offer?.key == o.key { offer = nil }
                if !o.takesPassword { names[page.id] = (o.origin, login.username, .now) }
                browser.feel(.done)
            } catch { failed("reading a password", error) }
        }
    }

    func dismissOffer() { offer = nil }

    /// Another page has come in this tab, or it's gone.
    func left(_ page: Page) {
        if offer?.page == nil || offer?.page === page { offer = nil }
        if filling?.page === page { filling = nil }
    }

    // MARK: saving

    private func mayOffer(_ page: Page, _ origin: String) -> Bool {
        config.offersToSave && !browser.isPrivate(page.id) && page.web.configuration.websiteDataStore.isPersistent && !browser.device.neverSave.contains(origin)
    }

    private func sent(_ typed: String, _ password: String, _ origin: String, _ page: Page) {
        let before = names.removeValue(forKey: page.id).flatMap { $0.origin == origin && ContinuousClock.now - $0.at < .seconds(600) ? $0.name : nil }
        let vaults = config.vaults(of: page.profile)
        do {
            guard let o = try logins.offer(username: typed.isEmpty ? before ?? "" : typed, password: password, origin: origin, vaults: vaults), !declined.contains(o.login.id) else { return }
            let new = Saving(page: page, login: o.login, isNew: o.isNew, password: password, vaults: vaults)
            saving = new
            savingEnds?.cancel()
            savingEnds = Task {
                try? await Task.sleep(for: .seconds(config.offerSeconds))
                if !Task.isCancelled, saving?.id == new.id { saving = nil }
            }
        } catch { Self.log("looking for a saved login", error) }
    }

    enum Answer { case save(vault: String), notNow, never }

    func answer(_ a: Answer) {
        guard let s = saving else { return }
        saving = nil
        savingEnds?.cancel()
        switch a {
        case .notNow: declined.insert(s.login.id)
        case .never: browser.device.neverSave.append(s.login.origin)
        case .save(let vault):
            let login = Login(vault: vault, origin: s.login.origin, username: s.login.username)
            guard change({ try logins.save(login, password: s.password) }) != nil else { return }
            browser.feel(.done)
            browser.say(s.isNew ? String(localized: "Password saved") : String(localized: "Password updated"))
        }
    }

    // MARK: the list

    /// Changes the saved logins and sends them on; nil when the Keychain said no, which you're told.
    func change<T>(_ work: () throws -> T) -> T? {
        do {
            let out = try work()
            changes += 1
            browser.sync.changed()
            return out
        } catch {
            failed("saving", error)
            return nil
        }
    }

    func synced() { changes += 1 }

    /// This device only, and gone in a minute.
    func copy(_ password: String) {
        UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: password]], options: [.localOnly: true, .expirationDate: Date(timeIntervalSinceNow: 60)])
        browser.feel(.snap)
    }

    /// Only for a screen that's still there when you've answered.
    func unlock() async { if await isYou(String(localized: "See your saved passwords")), !screens.isEmpty { open = true } }

    func lock() { open = false }

    func came(_ screen: UUID) { screens.insert(screen) }

    func left(_ screen: UUID) {
        screens.remove(screen)
        if screens.isEmpty { lock() }
    }

    /// The settings turn Face ID off. Others can write those, so here it takes your yes, once.
    var offersToStopAsking: Bool { !config.needsFaceID && !agreedHere }
    private var agreedHere: Bool { browser.device.opensLoginsOn.map { $0 == UIDevice.current.identifierForVendor?.uuidString } ?? false }

    func stopAsking() async {
        if await isYou(String(localized: "Open passwords without asking from now on"), always: true), !config.needsFaceID { browser.device.opensLoginsOn = UIDevice.current.identifierForVendor?.uuidString }
    }

    /// Face ID, Touch ID or the passcode, each time. Without a passcode nobody can show that it's them, so then it stays shut.
    func isYou(_ why: String, always: Bool = false) async -> Bool {
        guard always || config.needsFaceID || !agreedHere else { return true }
        guard !asking else { return false }
        asking = true
        defer { asking = false }
        #if DEBUG
        if let answer = answers.first {
            if answers.count > 1 { answers.removeFirst() }
            return answer
        }
        #endif
        do {
            needsPasscode = false
            return try await LAContext().evaluatePolicy(.deviceOwnerAuthentication, localizedReason: why)
        } catch {
            needsPasscode = (error as? LAError)?.code == .passcodeNotSet
            if needsPasscode { browser.say(String(localized: "Set a passcode on this device to use saved passwords")) }
            return false
        }
    }

    private func failed(_ what: String, _ error: any Error) {
        Self.log(what, error)
        browser.feel(.failed)
        browser.say(String(localized: "The Keychain didn’t answer. Try again."))
    }

    /// Never what the error says about its contents, only which one it is.
    static func log(_ what: String, _ error: any Error) {
        Log.line("passwords", "\(what) failed (\((error as? KeychainLoginBox.Failure).map { "\($0.status)" } ?? "\(type(of: error))"))")
    }
}
#endif
#if canImport(UIKit)
import LocalAuthentication
import SwiftUI
import UniformTypeIdentifiers
import ValerieCore
import WebKit

/// Saved logins on the way to a page and back. A page never learns that any exist: its script, in a world of its own, only says that you
/// tapped a sign-in field, and gets one password after you picked it here and showed that it's you.
@Observable final class LoginDesk: NSObject, WKScriptMessageHandler {
    /// The logins for the sign-in field you're in.
    struct Offer {
        weak var page: Page?
        var frame: WKFrameInfo
        var origin: String
        /// Made for this one tap on this one field; the script fills nothing without it.
        var key: String
        var takesPassword: Bool
        var logins: [Login]
        let began = ContinuousClock.now
    }

    /// A sign-in that may be saved. Its password is only here, until you say what to do with it or the time is up.
    struct Saving {
        weak var page: Page?
        var login: Login
        var isNew: Bool
        var password: String
        var vaults: [String]
        let id = UUID()
    }

    private(set) var offer: Offer?
    private(set) var saving: Saving?
    /// You showed that it's you, for the list of passwords, until you leave it.
    private(set) var open = false
    /// The device has no passcode, so nobody can show that it's them.
    private(set) var needsPasscode = false
    /// Goes up when a login changes, here or by a sync.
    private(set) var changes = 0
    @ObservationIgnored let logins: Logins
    @ObservationIgnored private unowned let browser: Browser
    @ObservationIgnored private var filling: Offer?
    @ObservationIgnored private var asking = false
    /// The name you gave on the first of two pages of a sign-in.
    @ObservationIgnored private var names: [TabID: (origin: String, name: String, at: ContinuousClock.Instant)] = [:]
    /// Logins you said Not Now to, until Valerie closes.
    @ObservationIgnored private var declined: Set<String> = []
    @ObservationIgnored private var savingEnds: Task<Void, Never>?

    init(_ browser: Browser) {
        self.browser = browser
        var box = KeychainLoginBox()
        #if DEBUG
        // Test runs have a folder of their own, and so a list of their own.
        let folder = browser.store.folder.lastPathComponent, env = ProcessInfo.processInfo.environment
        if folder.hasPrefix("Test-") {
            box = KeychainLoginBox(account: folder)
            if env["VALERIE_FRESH"] != nil { box.erase() }
        }
        #endif
        logins = Logins(box: box)
    }

    private var config: LoginConfig { browser.config.logins }

    // MARK: the page's script

    private static let name = "valerieLogins"
    private static let world = WKContentWorld.world(name: "valerie-logins")

    /// What a login field is, and which name goes with which password, is as in ui/content.js.
    private static func script(saves: Bool) -> String { """
    (() => {
      const here = location.origin, around = location.ancestorOrigins;
      if (!/^https?:$/.test(location.protocol) || self.origin !== here) return;
      if (self !== top && (!around?.length || [...around].some(o => o !== here))) return;
      const say = m => webkit.messageHandlers.\(name).postMessage(m);
      let shadows = false, touched = -1e9, offer = null, offered = -1e9, filling = false, sent = '', held = null, timer = 0;
      const now = () => performance.now(), recent = ms => now() - touched < ms;
      const visible = e => e.getClientRects().length > 0;
      const target = e => e.composedPath()[0];
      const active = () => { let a = document.activeElement; while (a?.shadowRoot?.activeElement) a = a.shadowRoot.activeElement; return a; };
      const inputs = () => {
        if (!shadows) return [...document.querySelectorAll('input')];
        const out = [], walk = root => { for (const e of root.querySelectorAll('*')) { if (e instanceof HTMLInputElement) out.push(e); if (e.shadowRoot) walk(e.shadowRoot); } };
        walk(document);
        return out;
      };
      // A box that shows its password for a moment is still one.
      const were = new WeakSet();
      const isPassword = i => i.type === 'password' || were.has(i);
      const passwords = () => inputs().filter(i => i.type === 'password' && visible(i));
      const passwordFor = f => f.type === 'password' ? f : passwords().find(p => p.form === f.form);
      const nameFor = pw => {
        const all = inputs().filter(i => i.form === pw.form);
        let best = null;
        for (const i of all) { if (i === pw) break; if (/^(text|email|tel)$/.test(i.type) && !were.has(i) && visible(i)) best = i; }
        return best || all.find(i => /username|email/.test(i.autocomplete) || i.type === 'email');
      };
      const isLogin = f => {
        if (isPassword(f) || f.type === 'email' || /username|email/.test(f.autocomplete)) return true;
        if (!/^(text|tel)$/.test(f.type)) return false;
        if (/user|email|login|account|identifier/i.test(f.name + ' ' + f.id)) return true;
        const pw = passwords()[0];
        return !!pw && f === nameFor(pw);
      };

      for (const kind of ['touchend', 'click', 'keydown']) addEventListener(kind, e => { if (e.isTrusted) touched = now(); }, { capture: true, passive: true });
      const show = f => {
        if (!(f instanceof HTMLInputElement) || f.readOnly || f.disabled) return;
        if (f.getRootNode() !== document) shadows = true;
        if (!isLogin(f)) return;
        offer = { field: f, key: [...crypto.getRandomValues(new Uint8Array(16))].join('.') };
        offered = now();
        say({ kind: 'field', key: offer.key, password: !!passwordFor(f) });
      };
      // The page can focus a field too, but not without a finger that was just there.
      addEventListener('focusin', e => {
        if (target(e).type === 'password') were.add(target(e));
        if (e.isTrusted && !filling && recent(1000)) show(target(e));
      }, true);
      addEventListener('click', e => { if (e.isTrusted && target(e) === active() && now() - offered > 600) show(target(e)); }, true);
      addEventListener('focusout', () => setTimeout(() => { if (offer && active() !== offer.field) say({ kind: 'gone', key: offer.key }); }, 150), true);

      const setter = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set;
      const put = (f, text) => {
        f.focus();
        setter.call(f, text);
        for (const kind of ['input', 'change']) f.dispatchEvent(new Event(kind, { bubbles: true, composed: true }));
      };
      globalThis.valerieFill = (key, name, password) => {
        const f = offer?.key === key ? offer.field : null;
        if (!f?.isConnected) return false;
        offer = null;
        filling = true;
        try {
          const user = isPassword(f) ? nameFor(f) : f;
          if (name && user && visible(user) && !user.readOnly && !user.disabled) put(user, name);
          const pw = password === null ? null : passwordFor(f);
          if (pw?.isConnected && pw.type === 'password' && visible(pw)) put(pw, password);
        } finally { filling = false; }
        return true;
      };
      if (!\(saves)) return;

      const read = form => {
        const all = inputs().filter(i => isPassword(i) && i.value && visible(i) && (form === undefined || i.form === form));
        // Current, new and the new one again: the new one is what to save.
        const field = all.find(p => /\\bnew-password\\b/.test(p.autocomplete)) || all.at(-1);
        return field && { field, name: nameFor(field)?.value || '', password: field.value };
      };
      const send = c => {
        clearInterval(timer);
        held = null;
        const what = c.name + '\\0' + c.password;
        if (what !== sent) say({ kind: 'sent', name: c.name, password: c.password });
        sent = what;
      };
      // The first of two pages: only a name.
      const only = () => { const u = inputs().find(i => i.value && visible(i) && isLogin(i)); if (u) say({ kind: 'name', name: u.value }); };
      addEventListener('submit', e => {
        if (!e.isTrusted || !recent(5000)) return;
        const c = read(target(e));
        c ? send(c) : only();
      }, true);
      // A button without a form counts once the password's box is gone, which it isn't after Show Password or a wrong one.
      const press = form => {
        const c = read(form);
        if (!c) return only();
        clearInterval(timer);
        held = c;
        const until = now() + 10000;
        timer = setInterval(() => {
          if (now() > until) { clearInterval(timer); held = null; } else if (!c.field.isConnected || !visible(c.field)) send(c);
        }, 400);
      };
      addEventListener('click', e => {
        const b = e.isTrusted && e.composedPath().find(n => n.matches?.('button, input[type=submit], [role=button]'));
        if (b) press(b.form ?? undefined);
      }, true);
      addEventListener('keydown', e => { if (e.isTrusted && e.key === 'Enter' && target(e) instanceof HTMLInputElement && isLogin(target(e))) press(target(e).form); }, true);
      addEventListener('pagehide', () => { if (held) send(held); });
    })();
    """ }

    /// With both settings off, pages don't get the script.
    func watch(_ page: Page) {
        guard config.fills || config.offersToSave else { return }
        let c = page.web.configuration.userContentController
        let saves = config.offersToSave && page.web.configuration.websiteDataStore.isPersistent
        c.addUserScript(WKUserScript(source: Self.script(saves: saves), injectionTime: .atDocumentStart, forMainFrameOnly: false, in: Self.world))
        c.add(self, contentWorld: Self.world, name: Self.name)
    }

    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let kind = body["kind"] as? String,
              let page = message.webView?.navigationDelegate as? Page, page.web === message.webView else { return }
        if kind == "gone" { return offer?.key == body["key"] as? String ? offer = nil : () }
        guard let origin = Self.origin(of: message.frameInfo, in: page) else { return }
        switch kind {
        case "field":
            offer = nil
            guard config.fills, let key = body["key"] as? String, let takes = body["password"] as? Bool else { return }
            do {
                let found = try logins.offered(for: origin, in: config.offered(for: page.profile))
                if !found.isEmpty { offer = Offer(page: page, frame: message.frameInfo, origin: origin, key: key, takesPassword: takes, logins: found) }
            } catch { Self.log("reading the saved logins", error) }
        case "name":
            guard mayOffer(page, origin), let name = body["name"] as? String else { return }
            names[page.id] = (origin, name, .now)
        case "sent":
            guard mayOffer(page, origin), let name = body["name"] as? String, let password = body["password"] as? String else { return }
            sent(name, password, origin, page)
        default: break
        }
    }

    /// The site that this frame shows, as WebKit knows it. nil where nothing is offered: a site without https, and a frame of another site.
    private static func origin(of frame: WKFrameInfo, in page: Page) -> String? {
        let s = frame.securityOrigin
        guard let site = Logins.origin(scheme: s.protocol, host: s.host, port: s.port), Logins.isSafe(site),
              frame.isMainFrame || Logins.origin(of: page.web.url?.absoluteString ?? "") == site else { return nil }
        return site
    }

    // MARK: filling

    func fill(_ login: Login) {
        // A finger that was on its way to something in the page doesn't count.
        guard let o = offer, let page = o.page, filling == nil, ContinuousClock.now - o.began > .milliseconds(350), o.logins.contains(login) else { return }
        filling = o
        Task {
            defer { filling = nil }
            guard await isYou(String(localized: "Fill in your password for \(login.site)")) else { return }
            // Meanwhile the page may have gone somewhere else, or been closed.
            guard filling != nil, o.page != nil else { return browser.say(String(localized: "The page changed. Tap the field again.")) }
            do {
                guard let password = try logins.password(of: login) else { return browser.say(String(localized: "That password isn’t saved any more")) }
                let about: [String: Any] = ["key": o.key, "name": login.username, "password": o.takesPassword ? password : NSNull()]
                let done = await withCheckedContinuation { c in
                    page.web.__callAsyncJavaScript("return globalThis.valerieFill?.(key, name, password) === true", arguments: about, inFrame: o.frame, in: Self.world) { found, _ in
                        c.resume(returning: found as? Bool ?? false)
                    }
                }
                guard done else { return browser.say(String(localized: "The page changed. Tap the field again.")) }
                if offer?.key == o.key { offer = nil }
                if !o.takesPassword { names[page.id] = (o.origin, login.username, .now) }
                browser.feel(.done)
            } catch { failed("reading a password", error) }
        }
    }

    func dismissOffer() { offer = nil }

    /// Another page has come in this tab, or it's gone.
    func left(_ page: Page) {
        if offer?.page == nil || offer?.page === page { offer = nil }
        if filling?.page === page { filling = nil }
    }

    // MARK: saving

    private func mayOffer(_ page: Page, _ origin: String) -> Bool {
        config.offersToSave && !browser.isPrivate(page.id) && page.web.configuration.websiteDataStore.isPersistent && !browser.device.neverSave.contains(origin)
    }

    private func sent(_ typed: String, _ password: String, _ origin: String, _ page: Page) {
        let before = names.removeValue(forKey: page.id).flatMap { $0.origin == origin && ContinuousClock.now - $0.at < .seconds(600) ? $0.name : nil }
        let vaults = config.vaults(of: page.profile)
        do {
            guard let o = try logins.offer(username: typed.isEmpty ? before ?? "" : typed, password: password, origin: origin, vaults: vaults), !declined.contains(o.login.id) else { return }
            let new = Saving(page: page, login: o.login, isNew: o.isNew, password: password, vaults: vaults)
            saving = new
            savingEnds?.cancel()
            savingEnds = Task {
                try? await Task.sleep(for: .seconds(config.offerSeconds))
                if !Task.isCancelled, saving?.id == new.id { saving = nil }
            }
        } catch { Self.log("looking for a saved login", error) }
    }

    enum Answer { case save(vault: String), notNow, never }

    func answer(_ a: Answer) {
        guard let s = saving else { return }
        saving = nil
        savingEnds?.cancel()
        switch a {
        case .notNow: declined.insert(s.login.id)
        case .never: browser.device.neverSave.append(s.login.origin)
        case .save(let vault):
            let login = Login(vault: vault, origin: s.login.origin, username: s.login.username)
            guard change({ try logins.save(login, password: s.password) }) != nil else { return }
            browser.feel(.done)
            browser.say(s.isNew ? String(localized: "Password saved") : String(localized: "Password updated"))
        }
    }

    // MARK: the list

    /// Changes the saved logins and sends them on; nil when the Keychain said no, which you're told.
    func change<T>(_ work: () throws -> T) -> T? {
        do {
            let out = try work()
            changes += 1
            browser.sync.changed()
            return out
        } catch {
            failed("saving", error)
            return nil
        }
    }

    func synced() { changes += 1 }

    /// This device only, and gone in a minute.
    func copy(_ password: String) {
        UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: password]], options: [.localOnly: true, .expirationDate: Date(timeIntervalSinceNow: 60)])
        browser.feel(.snap)
    }

    /// Only for a screen that's still there when you've answered.
    func unlock() async { if await isYou(String(localized: "See your saved passwords")), !screens.isEmpty { open = true } }

    func lock() { open = false }

    func came(_ screen: UUID) { screens.insert(screen) }

    func left(_ screen: UUID) {
        screens.remove(screen)
        if screens.isEmpty { lock() }
    }

    /// The settings turn Face ID off. Others can write those, so here it takes your yes, once.
    var offersToStopAsking: Bool { !config.needsFaceID && !agreedHere }
    private var agreedHere: Bool { browser.device.opensLoginsOn.map { $0 == UIDevice.current.identifierForVendor?.uuidString } ?? false }

    func stopAsking() async {
        if await isYou(String(localized: "Open passwords without asking from now on"), always: true), !config.needsFaceID { browser.device.opensLoginsOn = UIDevice.current.identifierForVendor?.uuidString }
    }

    /// Face ID, Touch ID or the passcode, each time. Without a passcode nobody can show that it's them, so then it stays shut.
    func isYou(_ why: String, always: Bool = false) async -> Bool {
        guard always || config.needsFaceID || !agreedHere else { return true }
        guard !asking else { return false }
        asking = true
        defer { asking = false }
        #if DEBUG
        if let answer = answers.first {
            if answers.count > 1 { answers.removeFirst() }
            return answer
        }
        #endif
        do {
            needsPasscode = false
            return try await LAContext().evaluatePolicy(.deviceOwnerAuthentication, localizedReason: why)
        } catch {
            needsPasscode = (error as? LAError)?.code == .passcodeNotSet
            if needsPasscode { browser.say(String(localized: "Set a passcode on this device to use saved passwords")) }
            return false
        }
    }

    private func failed(_ what: String, _ error: any Error) {
        Self.log(what, error)
        browser.feel(.failed)
        browser.say(String(localized: "The Keychain didn’t answer. Try again."))
    }

    /// Never what the error says about its contents, only which one it is.
    static func log(_ what: String, _ error: any Error) {
        Log.line("passwords", "\(what) failed (\((error as? KeychainLoginBox.Failure).map { "\($0.status)" } ?? "\(type(of: error))"))")
    }
}
#endif
