//! Password vaults in the system's own store (macOS Keychain, Windows Credential Manager, the Linux desktop's keyring):
//! one vault per profile plus shared vaults declared in config. Each credential is an item: service "Valerie — <vault>", account "<origin>\n<username>".
use anyhow::{bail, Result};

#[derive(Debug, Clone, PartialEq)]
pub struct Entry {
    pub vault: String,
    pub origin: String,
    pub username: String,
}

fn service(vault: &str) -> String {
    format!("Valerie — {vault}")
}

/// "https://accounts.example.com" for any URL on that origin.
pub fn origin_of(url: &str) -> Option<String> {
    let u = url::Url::parse(url).ok()?;
    matches!(u.scheme(), "https" | "http").then(|| u.origin().ascii_serialization())
}

/// The origin somebody means by "example.com", "example.com/login" or a whole address. None when it isn't a website's.
pub fn origin_typed(text: &str) -> Option<String> {
    let t = text.trim();
    if t.is_empty() || t.contains(char::is_whitespace) {
        return None;
    }
    if t.contains("://") {
        return origin_of(t);
    }
    let u = url::Url::parse(&format!("https://{t}")).ok()?;
    // Things on your own network rarely have https.
    let local = match u.host()? {
        url::Host::Domain(d) => d == "localhost" || d.ends_with(".local"),
        _ => true,
    };
    if !local && !u.host_str()?.contains('.') || !u.username().is_empty() {
        return None;
    }
    origin_of(&format!("{}://{t}", if local { "http" } else { "https" }))
}

/// Minimal CSV reader (quoted fields, doubled quotes, newlines inside quotes) for browser password exports.
pub fn parse_csv(text: &str) -> Vec<Vec<String>> {
    let (mut rows, mut row, mut field, mut quoted) = (Vec::new(), Vec::new(), String::new(), false);
    let mut chars = text.chars().peekable();
    while let Some(c) = chars.next() {
        match (c, quoted) {
            ('"', true) if chars.peek() == Some(&'"') => {
                field.push('"');
                chars.next();
            }
            ('"', _) => quoted = !quoted,
            (',', false) => row.push(std::mem::take(&mut field)),
            ('\n', false) => {
                row.push(std::mem::take(&mut field));
                rows.push(std::mem::take(&mut row));
            }
            ('\r', false) => {}
            (c, _) => field.push(c),
        }
    }
    if !field.is_empty() || !row.is_empty() {
        row.push(field);
        rows.push(row);
    }
    rows
}

/// Import a Chrome/Arc/Safari/1Password-style CSV export (needs url, username and password columns).
pub fn import_csv(path: &std::path::Path, vault: &str) -> Result<usize> {
    let rows = parse_csv(&std::fs::read_to_string(path)?);
    let Some(header) = rows.first() else { bail!("empty CSV") };
    let col = |names: &[&str]| header.iter().position(|h| names.contains(&h.trim().to_lowercase().as_str()));
    let (Some(u), Some(n), Some(p)) = (col(&["url", "website", "login_uri"]), col(&["username", "login_username", "user"]), col(&["password", "login_password"])) else {
        bail!("CSV needs url, username and password columns");
    };
    let mut count = 0;
    for r in rows.iter().skip(1) {
        let (Some(url), Some(user), Some(pw)) = (r.get(u), r.get(n), r.get(p)) else { continue };
        let Some(origin) = origin_of(url) else { continue };
        if pw.is_empty() {
            continue;
        }
        save(vault, &origin, user, pw)?;
        count += 1;
    }
    Ok(count)
}

#[cfg(target_os = "macos")]
pub(crate) mod keychain {
    //! Two stores. The modern one (the "data protection" keychain iPhone apps use) never asks for the Mac's password and
    //! can sync through iCloud Keychain, but only Developer ID builds carrying Apple's provisioning profile may use it.
    //! The classic login keychain asks again after every update of a build whose signer changed. Items are read from the
    //! modern store first; one found only in the classic store is moved over the first time it's read.
    use anyhow::{bail, Result};
    use objc2::runtime::AnyObject;
    use objc2::{class, msg_send};
    use objc2_foundation::NSString;
    use std::sync::atomic::{AtomicBool, AtomicU8, Ordering};

    #[link(name = "Security", kind = "framework")]
    extern "C" {
        static kSecClass: *const AnyObject;
        static kSecClassGenericPassword: *const AnyObject;
        static kSecAttrService: *const AnyObject;
        static kSecAttrAccount: *const AnyObject;
        static kSecAttrLabel: *const AnyObject;
        static kSecValueData: *const AnyObject;
        static kSecReturnData: *const AnyObject;
        static kSecReturnAttributes: *const AnyObject;
        static kSecMatchLimit: *const AnyObject;
        static kSecMatchLimitAll: *const AnyObject;
        static kSecMatchLimitOne: *const AnyObject;
        static kSecUseDataProtectionKeychain: *const AnyObject;
        static kSecAttrSynchronizable: *const AnyObject;
        static kSecAttrSynchronizableAny: *const AnyObject;
        static kSecAttrAccessible: *const AnyObject;
        static kSecAttrAccessibleAfterFirstUnlock: *const AnyObject;
        fn SecItemAdd(attributes: *const AnyObject, result: *mut *const AnyObject) -> i32;
        fn SecItemCopyMatching(query: *const AnyObject, result: *mut *const AnyObject) -> i32;
        fn SecItemUpdate(query: *const AnyObject, attributes: *const AnyObject) -> i32;
        fn SecItemDelete(query: *const AnyObject) -> i32;
        fn SecKeychainSetUserInteractionAllowed(state: u8) -> i32;
    }

    /// "Don't ask" is switched for the whole app, so a quiet read holds this alone and everything that may ask shares it.
    static ASKING: std::sync::RwLock<()> = std::sync::RwLock::new(());

    fn may_ask() -> std::sync::RwLockReadGuard<'static, ()> {
        ASKING.read().unwrap_or_else(|e| e.into_inner())
    }

    const NOT_FOUND: i32 = -25300;
    const DUPLICATE: i32 = -25299;
    const MISSING_ENTITLEMENT: i32 = -34018;

    /// Settings `passwords.mac_keychain` (modern unless "classic") and `passwords.icloud_keychain`.
    static WANT_MODERN: AtomicBool = AtomicBool::new(true);
    static ICLOUD: AtomicBool = AtomicBool::new(true);
    /// Whether this build may use the modern store: 0 not checked yet, 1 yes, 2 no.
    static ENTITLED: AtomicU8 = AtomicU8::new(0);
    /// Stays on this Mac even with iCloud Keychain on: each machine has a sign-in of its own for sync.
    const THIS_MAC_ONLY: &[&str] = &["Valerie GitHub", "Valerie Google"];

    pub fn configure(modern: bool, icloud: bool) {
        WANT_MODERN.store(modern, Ordering::Relaxed);
        ICLOUD.store(icloud, Ordering::Relaxed);
    }

    fn modern() -> bool {
        if !WANT_MODERN.load(Ordering::Relaxed) {
            return false;
        }
        match ENTITLED.load(Ordering::Relaxed) {
            1 => true,
            2 => false,
            _ => {
                let probe = ns("Valerie keychain check");
                // Reads say "not found" without the entitlement; only a write says it's missing.
                let status = unsafe {
                    let query = dict(&[
                        (kSecClass, kSecClassGenericPassword),
                        (kSecAttrService, &*probe as *const NSString as *const AnyObject),
                        (kSecUseDataProtectionKeychain, yes()),
                    ]);
                    SecItemUpdate(query, dict(&[(kSecAttrLabel, &*probe as *const NSString as *const AnyObject)]))
                };
                let ok = status != MISSING_ENTITLEMENT;
                crate::log::line("passwords", if !ok {
                    "this build can't use the modern keychain (not a Developer ID build with Apple's profile); using the login keychain"
                } else if ICLOUD.load(Ordering::Relaxed) {
                    "saved passwords are kept in the modern keychain and synced with iCloud Keychain"
                } else {
                    "saved passwords are kept in the modern keychain, on this Mac only"
                });
                ENTITLED.store(if ok { 1 } else { 2 }, Ordering::Relaxed);
                ok
            }
        }
    }

    fn syncs(service: &str) -> bool {
        ICLOUD.load(Ordering::Relaxed) && !THIS_MAC_ONLY.contains(&service)
    }

    /// An autoreleased NSMutableDictionary built from (key, value) object pairs.
    unsafe fn dict(pairs: &[(*const AnyObject, *const AnyObject)]) -> *mut AnyObject {
        let d: *mut AnyObject = msg_send![class!(NSMutableDictionary), dictionary];
        for (k, v) in pairs {
            let _: () = msg_send![d, setObject: *v, forKey: *k];
        }
        d
    }

    fn ns(s: &str) -> objc2::rc::Retained<NSString> {
        NSString::from_str(s)
    }

    unsafe fn yes() -> *const AnyObject {
        msg_send![class!(NSNumber), numberWithBool: true]
    }

    unsafe fn boolean(b: bool) -> *const AnyObject {
        msg_send![class!(NSNumber), numberWithBool: b]
    }

    unsafe fn data(bytes: &[u8]) -> *const AnyObject {
        msg_send![class!(NSData), dataWithBytes: bytes.as_ptr() as *const std::ffi::c_void, length: bytes.len()]
    }

    unsafe fn to_string(obj: *const AnyObject) -> Option<String> {
        if obj.is_null() {
            return None;
        }
        Some((*(obj as *const NSString)).to_string())
    }

    unsafe fn data_string(obj: *const AnyObject) -> String {
        let len: usize = msg_send![obj, length];
        let bytes: *const u8 = msg_send![obj, bytes];
        String::from_utf8_lossy(std::slice::from_raw_parts(bytes, len)).into_owned()
    }

    /// Pairs that pick an item in the login keychain only (without the flag, recent macOS looks in both stores).
    unsafe fn classic_item(s: &NSString, a: &NSString) -> Vec<(*const AnyObject, *const AnyObject)> {
        vec![
            (kSecClass, kSecClassGenericPassword),
            (kSecAttrService, s as *const NSString as *const AnyObject),
            (kSecAttrAccount, a as *const NSString as *const AnyObject),
            (kSecUseDataProtectionKeychain, boolean(false)),
        ]
    }

    /// Pairs that pick an item in the modern store, synced or not.
    unsafe fn modern_item(s: &NSString, a: &NSString) -> Vec<(*const AnyObject, *const AnyObject)> {
        vec![
            (kSecClass, kSecClassGenericPassword),
            (kSecAttrService, s as *const NSString as *const AnyObject),
            (kSecAttrAccount, a as *const NSString as *const AnyObject),
            (kSecUseDataProtectionKeychain, yes()),
            (kSecAttrSynchronizable, kSecAttrSynchronizableAny),
        ]
    }

    pub fn save(service: &str, account: &str, label: &str, password: &str) -> Result<()> {
        save_where(service, account, label, password, syncs(service))
    }

    /// `icloud`: also in iCloud Keychain, where the build and the settings allow it.
    pub fn save_where(service: &str, account: &str, label: &str, password: &str, icloud: bool) -> Result<()> {
        if modern() {
            return save_modern(service, account, label, password, icloud);
        }
        let (s, a, l) = (ns(service), ns(account), ns(label));
        let _asking = may_ask();
        unsafe {
            let sp = &*s as *const NSString as *const AnyObject;
            let ap = &*a as *const NSString as *const AnyObject;
            let lp = &*l as *const NSString as *const AnyObject;
            let pw = data(password.as_bytes());
            let no = boolean(false);
            let attrs = dict(&[(kSecClass, kSecClassGenericPassword), (kSecAttrService, sp), (kSecAttrAccount, ap), (kSecAttrLabel, lp), (kSecValueData, pw), (kSecUseDataProtectionKeychain, no)]);
            let status = SecItemAdd(attrs, std::ptr::null_mut());
            if status == DUPLICATE {
                let query = dict(&[(kSecClass, kSecClassGenericPassword), (kSecAttrService, sp), (kSecAttrAccount, ap), (kSecUseDataProtectionKeychain, no)]);
                let update = dict(&[(kSecValueData, pw), (kSecAttrLabel, lp)]);
                let status = SecItemUpdate(query, update);
                if status != 0 {
                    bail!("keychain update failed ({status})");
                }
            } else if status != 0 {
                bail!("keychain add failed ({status})");
            }
        }
        Ok(())
    }

    fn save_modern(service: &str, account: &str, label: &str, password: &str, sync: bool) -> Result<()> {
        let (s, a, l) = (ns(service), ns(account), ns(label));
        unsafe {
            let lp = &*l as *const NSString as *const AnyObject;
            let pw = data(password.as_bytes());
            // Update whichever copy exists (and move it into or out of iCloud Keychain), else add one.
            let query = dict(&modern_item(&s, &a));
            let update = dict(&[(kSecValueData, pw), (kSecAttrLabel, lp), (kSecAttrSynchronizable, boolean(sync))]);
            match SecItemUpdate(query, update) {
                0 => return Ok(()),
                NOT_FOUND => {}
                status => bail!("keychain update failed ({status})"),
            }
            let mut attrs = modern_item(&s, &a);
            attrs.pop();
            attrs.extend([(kSecAttrSynchronizable, boolean(sync)), (kSecAttrLabel, lp), (kSecValueData, pw), (kSecAttrAccessible, kSecAttrAccessibleAfterFirstUnlock)]);
            match SecItemAdd(dict(&attrs), std::ptr::null_mut()) {
                0 => Ok(()),
                status => bail!("keychain add failed ({status})"),
            }
        }
    }

    fn read_modern(service: &str, account: &str) -> Result<Option<String>> {
        if !modern() {
            return Ok(None);
        }
        let (s, a) = (ns(service), ns(account));
        unsafe {
            let mut pairs = modern_item(&s, &a);
            pairs.extend([(kSecReturnData, yes()), (kSecMatchLimit, kSecMatchLimitOne)]);
            let mut out: *const AnyObject = std::ptr::null();
            match SecItemCopyMatching(dict(&pairs), &mut out) {
                0 => {}
                NOT_FOUND => return Ok(None),
                status => bail!("keychain read failed ({status})"),
            }
            let pw = data_string(out);
            let _: () = msg_send![out, release]; // CopyMatching returns +1
            Ok(Some(pw))
        }
    }

    /// Moves an item just read from the login keychain into the modern store, and removes the old copy if the
    /// system lets that happen without asking.
    fn move_to_modern(service: &str, account: &str, found: &Option<(String, String)>) {
        let Some((password, label)) = found else { return };
        if !modern() {
            return;
        }
        if let Err(e) = save_modern(service, account, label, password, syncs(service)) {
            crate::log::line("passwords", &format!("couldn't move a saved item to the modern keychain: {e:#}"));
            return;
        }
        let Ok(_alone) = ASKING.try_write() else { return };
        unsafe {
            if SecKeychainSetUserInteractionAllowed(0) != 0 {
                return;
            }
            let (s, a) = (ns(service), ns(account));
            SecItemDelete(dict(&classic_item(&s, &a)));
            SecKeychainSetUserInteractionAllowed(1);
        }
    }

    pub fn get(service: &str, account: &str) -> Result<Option<String>> {
        if let Some(pw) = read_modern(service, account)? {
            return Ok(Some(pw));
        }
        let found = {
            let _asking = may_ask();
            read(Some(service), account)?
        };
        move_to_modern(service, account, &found);
        Ok(found.map(|(pw, _)| pw))
    }

    /// Another app's item, which stays exactly as it is (`get` moves what it finds into Valerie's own store).
    pub fn peek(service: &str, account: &str) -> Result<Option<String>> {
        let _asking = may_ask();
        Ok(read(Some(service), account)?.map(|(pw, _)| pw))
    }

    /// Like `get`, but fails where the Keychain would put up its window (after an update it asks again for every item).
    pub fn get_quiet(service: &str, account: &str) -> Result<Option<String>> {
        struct AskAgain;
        impl Drop for AskAgain {
            fn drop(&mut self) {
                unsafe { SecKeychainSetUserInteractionAllowed(1) };
            }
        }
        if let Some(pw) = read_modern(service, account)? {
            return Ok(Some(pw));
        }
        let found = {
            // Something else is using the Keychain (its window may be up): that counts as "would have to ask".
            let Ok(_alone) = ASKING.try_write() else { bail!("the Keychain is busy") };
            if unsafe { SecKeychainSetUserInteractionAllowed(0) } != 0 {
                bail!("couldn't keep the Keychain from asking");
            }
            let _again = AskAgain;
            read(Some(service), account)?
        };
        move_to_modern(service, account, &found);
        Ok(found.map(|(pw, _)| pw))
    }

    /// An item stored by account alone in the login keychain (WebKit's own items have no service). Asks, like `get`.
    pub fn get_by_account(account: &str) -> Result<Option<String>> {
        let _asking = may_ask();
        Ok(read(None, account)?.map(|(pw, _)| pw))
    }

    /// The login keychain's copy: (password, label).
    fn read(service: Option<&str>, account: &str) -> Result<Option<(String, String)>> {
        let (s, a) = (ns(service.unwrap_or_default()), ns(account));
        unsafe {
            let mut pairs = vec![
                (kSecClass, kSecClassGenericPassword),
                (kSecAttrAccount, &*a as *const NSString as *const AnyObject),
                (kSecUseDataProtectionKeychain, boolean(false)),
                (kSecReturnData, yes()),
                (kSecReturnAttributes, yes()),
                (kSecMatchLimit, kSecMatchLimitOne),
            ];
            if service.is_some() {
                pairs.push((kSecAttrService, &*s as *const NSString as *const AnyObject));
            }
            let query = dict(&pairs);
            let mut out: *const AnyObject = std::ptr::null();
            match SecItemCopyMatching(query, &mut out) {
                0 => {}
                NOT_FOUND => return Ok(None),
                status => bail!("keychain read failed ({status})"),
            }
            let value: *const AnyObject = msg_send![out, objectForKey: kSecValueData];
            let label: *const AnyObject = msg_send![out, objectForKey: kSecAttrLabel];
            let found = (if value.is_null() { String::new() } else { data_string(value) }, to_string(label).unwrap_or_default());
            let _: () = msg_send![out, release]; // CopyMatching returns +1
            Ok(Some(found))
        }
    }

    unsafe fn list(service: &NSString, modern: bool) -> Result<Vec<String>> {
        let mut pairs = vec![
            (kSecClass, kSecClassGenericPassword),
            (kSecAttrService, service as *const NSString as *const AnyObject),
            (kSecReturnAttributes, yes()),
            (kSecMatchLimit, kSecMatchLimitAll),
        ];
        pairs.push((kSecUseDataProtectionKeychain, boolean(modern)));
        if modern {
            pairs.push((kSecAttrSynchronizable, kSecAttrSynchronizableAny));
        }
        let mut out: *const AnyObject = std::ptr::null();
        match SecItemCopyMatching(dict(&pairs), &mut out) {
            0 => {}
            NOT_FOUND => return Ok(vec![]),
            status => bail!("keychain list failed ({status})"),
        }
        let n: usize = msg_send![out, count];
        let mut v = Vec::with_capacity(n);
        for i in 0..n {
            let item: *const AnyObject = msg_send![out, objectAtIndex: i];
            let acct: *const AnyObject = msg_send![item, objectForKey: kSecAttrAccount];
            v.extend(to_string(acct));
        }
        let _: () = msg_send![out, release];
        Ok(v)
    }

    /// Account names stored under a service, in either store.
    pub fn accounts(service: &str) -> Result<Vec<String>> {
        let s = ns(service);
        let mut v = if modern() { unsafe { list(&s, true)? } } else { vec![] };
        for a in unsafe { list(&s, false)? } {
            if !v.contains(&a) {
                v.push(a);
            }
        }
        Ok(v)
    }

    pub fn delete(service: &str, account: &str) -> Result<()> {
        delete_from(service, account, true)
    }

    /// Only this Mac's own copy, not one in iCloud Keychain.
    pub fn delete_here(service: &str, account: &str) -> Result<()> {
        delete_from(service, account, false)
    }

    fn delete_from(service: &str, account: &str, icloud: bool) -> Result<()> {
        let (s, a) = (ns(service), ns(account));
        if modern() {
            let mut item = unsafe { modern_item(&s, &a) };
            if !icloud {
                item.pop();
                item.push((unsafe { kSecAttrSynchronizable }, unsafe { boolean(false) }));
            }
            match unsafe { SecItemDelete(dict(&item)) } {
                0 | NOT_FOUND => {}
                status => bail!("keychain delete failed ({status})"),
            }
        }
        let _asking = may_ask();
        unsafe {
            match SecItemDelete(dict(&classic_item(&s, &a))) {
                0 | NOT_FOUND => Ok(()),
                status => bail!("keychain delete failed ({status})"),
            }
        }
    }

    /// The modern store, end to end: needs a Developer ID build with Apple's profile, so it runs only on request
    /// inside a signed test app (`cargo test -- --ignored modern_keychain`); elsewhere it says so and passes.
    #[cfg(test)]
    mod tests {
        use super::*;

        unsafe fn synced(service: &str, account: &str) -> Option<bool> {
            let (s, a) = (ns(service), ns(account));
            let mut pairs = modern_item(&s, &a);
            pairs.extend([(kSecReturnAttributes, yes()), (kSecMatchLimit, kSecMatchLimitOne)]);
            let mut out: *const AnyObject = std::ptr::null();
            if SecItemCopyMatching(dict(&pairs), &mut out) != 0 {
                return None;
            }
            let v: *const AnyObject = msg_send![out, objectForKey: kSecAttrSynchronizable];
            let b: bool = !v.is_null() && msg_send![v, boolValue];
            let _: () = msg_send![out, release];
            Some(b)
        }

        #[test]
        #[ignore]
        fn modern_keychain_moves_and_syncs() {
            let service = format!("Valerie test {}", crate::mcp::random_hex());
            configure(true, false);
            configure(false, false);
            save(&service, "me", "Valerie test", "old").unwrap();
            configure(true, false);
            if !modern() {
                eprintln!("not a Developer ID build with Apple's profile: modern keychain not tested");
                configure(false, false);
                delete(&service, "me").unwrap();
                return;
            }
            assert_eq!(unsafe { synced(&service, "me") }, None, "starts in the login keychain only");
            assert_eq!(get(&service, "me").unwrap().as_deref(), Some("old"));
            assert_eq!(unsafe { synced(&service, "me") }, Some(false), "moved to the modern store on first read");
            assert_eq!(unsafe { list(&ns(&service), false) }.unwrap(), Vec::<String>::new(), "login keychain copy removed");
            configure(true, true);
            save(&service, "me", "Valerie test", "new").unwrap();
            assert_eq!(unsafe { synced(&service, "me") }, Some(true), "iCloud Keychain on");
            assert_eq!(get_quiet(&service, "me").unwrap().as_deref(), Some("new"));
            assert_eq!(accounts(&service).unwrap(), vec!["me".to_string()]);
            configure(true, false);
            save(&service, "me", "Valerie test", "newer").unwrap();
            assert_eq!(unsafe { synced(&service, "me") }, Some(false), "back to this Mac only, one item");
            assert_eq!(accounts(&service).unwrap(), vec!["me".to_string()]);
            configure(true, true);
            assert!(!syncs("Valerie GitHub"), "the GitHub sign-in stays on this Mac");
            delete(&service, "me").unwrap();
            assert_eq!(get(&service, "me").unwrap(), None);
            assert!(accounts(&service).unwrap().is_empty());
        }
    }
}

#[cfg(windows)]
pub(crate) mod keychain {
    use anyhow::{bail, Result};
    use windows::core::{PCWSTR, PWSTR};
    use windows::Win32::Foundation::ERROR_NOT_FOUND;
    use windows::Win32::Security::Credentials::{CredDeleteW, CredEnumerateW, CredFree, CredReadW, CredWriteW, CREDENTIALW, CRED_PERSIST_LOCAL_MACHINE, CRED_TYPE_GENERIC};

    /// Credential Manager's limit for one secret.
    const MOST_BYTES: usize = 2560;

    fn wide(s: &str) -> Vec<u16> {
        s.encode_utf16().chain(Some(0)).collect()
    }

    fn target(service: &str, account: &str) -> Vec<u16> {
        wide(&format!("{service}/{account}"))
    }

    fn missing(e: &windows::core::Error) -> bool {
        e.code() == ERROR_NOT_FOUND.to_hresult()
    }

    pub fn save(service: &str, account: &str, label: &str, password: &str) -> Result<()> {
        if password.len() > MOST_BYTES {
            bail!("that password is too long for Windows Credential Manager");
        }
        let (mut name, mut comment, mut secret) = (target(service, account), wide(label), password.as_bytes().to_vec());
        let credential = CREDENTIALW {
            Type: CRED_TYPE_GENERIC,
            TargetName: PWSTR(name.as_mut_ptr()),
            Comment: PWSTR(comment.as_mut_ptr()),
            CredentialBlobSize: secret.len() as u32,
            CredentialBlob: secret.as_mut_ptr(),
            Persist: CRED_PERSIST_LOCAL_MACHINE,
            ..Default::default()
        };
        unsafe { CredWriteW(&credential, 0) }.map_err(|e| anyhow::anyhow!("Windows Credential Manager refused it: {}", e.message()))
    }

    pub fn delete_here(service: &str, account: &str) -> Result<()> {
        delete(service, account)
    }

    pub fn get(service: &str, account: &str) -> Result<Option<String>> {
        let name = target(service, account);
        let mut found: *mut CREDENTIALW = std::ptr::null_mut();
        match unsafe { CredReadW(PCWSTR(name.as_ptr()), CRED_TYPE_GENERIC, None, &mut found) } {
            Ok(()) => {}
            Err(e) if missing(&e) => return Ok(None),
            Err(e) => bail!("couldn't read Windows Credential Manager: {}", e.message()),
        }
        unsafe {
            let bytes = std::slice::from_raw_parts((*found).CredentialBlob, (*found).CredentialBlobSize as usize);
            let password = String::from_utf8_lossy(bytes).into_owned();
            CredFree(found as *const _);
            Ok(Some(password))
        }
    }

    /// Account names stored under a service.
    pub fn accounts(service: &str) -> Result<Vec<String>> {
        let prefix = format!("{service}/");
        let filter = wide(&format!("{prefix}*"));
        let (mut count, mut found) = (0u32, std::ptr::null_mut());
        match unsafe { CredEnumerateW(PCWSTR(filter.as_ptr()), None, &mut count, &mut found) } {
            Ok(()) => {}
            Err(e) if missing(&e) => return Ok(vec![]),
            Err(e) => bail!("couldn't read Windows Credential Manager: {}", e.message()),
        }
        unsafe {
            let all = std::slice::from_raw_parts(found, count as usize);
            let names = all.iter().filter_map(|c| (**c).TargetName.to_string().ok()?.strip_prefix(&prefix).map(str::to_string)).collect();
            CredFree(found as *const _);
            Ok(names)
        }
    }

    pub fn delete(service: &str, account: &str) -> Result<()> {
        let name = target(service, account);
        match unsafe { CredDeleteW(PCWSTR(name.as_ptr()), CRED_TYPE_GENERIC, None) } {
            Ok(()) => Ok(()),
            Err(e) if missing(&e) => Ok(()),
            Err(e) => bail!("couldn't delete from Windows Credential Manager: {}", e.message()),
        }
    }
}

/// The desktop's keyring (GNOME Keyring, KWallet, ...) through the freedesktop Secret Service.
#[cfg(target_os = "linux")]
pub(crate) mod keychain {
    use anyhow::{anyhow, bail, Context, Result};
    use gtk::gio;
    use gtk::glib::variant::ObjectPath;
    use gtk::glib::{ToVariant, Variant};
    use std::collections::HashMap;
    use std::time::{Duration, Instant};

    const ROOT: &str = "/org/freedesktop/secrets";
    const SERVICE: &str = "org.freedesktop.Secret.Service";
    const COLLECTION: &str = "org.freedesktop.Secret.Collection";
    const ITEM: &str = "org.freedesktop.Secret.Item";
    const NO_STORE: &str = "this computer has no keyring running to keep passwords in (GNOME Keyring or KWallet, say)";
    /// How long to wait for someone to answer the keyring's own window.
    const PROMPT_WAIT: Duration = Duration::from_secs(90);

    struct Keyring {
        bus: gio::DBusConnection,
        session: ObjectPath,
    }

    impl Drop for Keyring {
        fn drop(&mut self) {
            let _ = self.call(&self.session.to_string(), "org.freedesktop.Secret.Session", "Close", ().to_variant());
        }
    }

    fn path(v: Variant) -> Result<ObjectPath> {
        v.get().context("the keyring sent something unexpected")
    }

    impl Keyring {
        fn open() -> Result<Self> {
            let bus = gio::bus_get_sync(gio::BusType::Session, gio::Cancellable::NONE).context(NO_STORE)?;
            let mut keyring = Self { bus, session: ObjectPath::try_from("/").map_err(|_| anyhow!("bad path"))? };
            // "plain": the secret crosses the desktop's own private bus, which only this user can reach.
            let opened = keyring.call(ROOT, SERVICE, "OpenSession", ("plain", "".to_variant()).to_variant()).context(NO_STORE)?;
            keyring.session = path(opened.child_value(1))?;
            Ok(keyring)
        }

        fn call(&self, object: &str, interface: &str, method: &str, args: Variant) -> Result<Variant> {
            self.bus
                .call_sync(Some("org.freedesktop.secrets"), object, interface, method, Some(&args), None, gio::DBusCallFlags::NONE, 10_000, gio::Cancellable::NONE)
                .map_err(|e| anyhow!("the keyring said: {}", e.message()))
        }

        fn property(&self, object: &str, interface: &str, name: &str) -> Result<Variant> {
            let reply = self.call(object, "org.freedesktop.DBus.Properties", "Get", (interface, name).to_variant())?;
            reply.child_value(0).as_variant().context("the keyring sent something unexpected")
        }

        /// The keyring draws its own window for this; there's nothing to wait on without a main loop, so `done` is polled.
        fn answer(&self, prompt: &ObjectPath, done: impl Fn() -> bool) -> Result<()> {
            if prompt.as_str() != "/" {
                self.call(prompt, "org.freedesktop.Secret.Prompt", "Prompt", ("",).to_variant())?;
            }
            let start = Instant::now();
            while !done() {
                if start.elapsed() > PROMPT_WAIT {
                    bail!("the keyring is still locked, so try again and unlock it when it asks");
                }
                std::thread::sleep(Duration::from_millis(200));
            }
            Ok(())
        }

        fn default_alias(&self) -> Result<ObjectPath> {
            path(self.call(ROOT, SERVICE, "ReadAlias", ("default",).to_variant())?.child_value(0))
        }

        /// The default keyring, unlocked; a new account may not have one yet, and this makes it.
        fn unlocked(&self) -> Result<String> {
            let mut collection = self.default_alias()?;
            if collection.as_str() == "/" {
                let label = HashMap::from([(format!("{COLLECTION}.Label"), "Login".to_variant())]);
                let made = self.call(ROOT, SERVICE, "CreateCollection", (label, "default").to_variant())?;
                self.answer(&path(made.child_value(1))?, || self.default_alias().is_ok_and(|a| a.as_str() != "/"))?;
                collection = self.default_alias()?;
            }
            let locked = || self.property(&collection, COLLECTION, "Locked").ok().and_then(|v| v.get::<bool>()).unwrap_or(true);
            if locked() {
                let reply = self.call(ROOT, SERVICE, "Unlock", (vec![collection.clone()],).to_variant())?;
                self.answer(&path(reply.child_value(1))?, || !locked())?;
            }
            Ok(collection.to_string())
        }

        /// Matching items, whether or not their keyring is locked (their names can be read either way).
        fn find(&self, attributes: HashMap<String, String>) -> Result<Vec<ObjectPath>> {
            let reply = self.call(ROOT, SERVICE, "SearchItems", (attributes,).to_variant())?;
            let list = |i| reply.child_value(i).get::<Vec<ObjectPath>>().unwrap_or_default();
            Ok(list(0).into_iter().chain(list(1)).collect())
        }
    }

    fn named(service: &str, account: Option<&str>) -> HashMap<String, String> {
        let mut attributes = HashMap::from([("service".to_string(), service.to_string())]);
        attributes.extend(account.map(|a| ("account".to_string(), a.to_string())));
        attributes
    }

    pub fn save(service: &str, account: &str, label: &str, password: &str) -> Result<()> {
        let keyring = Keyring::open()?;
        let collection = keyring.unlocked()?;
        let properties = HashMap::from([(format!("{ITEM}.Label"), label.to_variant()), (format!("{ITEM}.Attributes"), named(service, Some(account)).to_variant())]);
        let secret = (keyring.session.clone(), Vec::<u8>::new(), password.as_bytes().to_vec(), "text/plain");
        keyring.call(&collection, COLLECTION, "CreateItem", (properties, secret, true).to_variant())?;
        Ok(())
    }

    pub fn delete_here(service: &str, account: &str) -> Result<()> {
        delete(service, account)
    }

    pub fn get(service: &str, account: &str) -> Result<Option<String>> {
        let keyring = Keyring::open()?;
        let Some(item) = keyring.find(named(service, Some(account)))?.into_iter().next() else { return Ok(None) };
        keyring.unlocked()?;
        let reply = keyring.call(&item, ITEM, "GetSecret", (keyring.session.clone(),).to_variant())?;
        let value = reply.child_value(0).child_value(2).get::<Vec<u8>>().context("the keyring sent something unexpected")?;
        Ok(Some(String::from_utf8_lossy(&value).into_owned()))
    }

    /// Account names stored under a service.
    pub fn accounts(service: &str) -> Result<Vec<String>> {
        let keyring = Keyring::open()?;
        let items = keyring.find(named(service, None))?;
        Ok(items.iter().filter_map(|i| keyring.property(i, ITEM, "Attributes").ok()?.get::<HashMap<String, String>>()?.remove("account")).collect())
    }

    pub fn delete(service: &str, account: &str) -> Result<()> {
        let keyring = Keyring::open()?;
        let items = keyring.find(named(service, Some(account)))?;
        if !items.is_empty() {
            keyring.unlocked()?;
        }
        for item in items {
            keyring.call(&item, ITEM, "Delete", ().to_variant())?;
        }
        Ok(())
    }
}

fn account(origin: &str, username: &str) -> String {
    format!("{origin}\n{username}")
}

/// Runs `work`, calling `slow` if it's still going after `after`: the Mac's Keychain window holds a call open until it's answered.
pub fn noting_a_wait<T>(after: std::time::Duration, slow: impl FnOnce() + Send + 'static, work: impl FnOnce() -> T) -> T {
    let (finished, wait) = std::sync::mpsc::channel::<()>();
    std::thread::spawn(move || {
        if matches!(wait.recv_timeout(after), Err(std::sync::mpsc::RecvTimeoutError::Timeout)) {
            slow();
        }
    });
    let out = work();
    drop(finished);
    out
}

/// Passwords this launch has read or saved, kept in memory only: the system is asked at most once for each.
static KNOWN: std::sync::Mutex<std::collections::BTreeMap<String, String>> = std::sync::Mutex::new(std::collections::BTreeMap::new());

fn id(vault: &str, origin: &str, username: &str) -> String {
    format!("{vault}\n{origin}\n{username}")
}

fn known() -> std::sync::MutexGuard<'static, std::collections::BTreeMap<String, String>> {
    KNOWN.lock().unwrap_or_else(|e| e.into_inner())
}

/// What the store just said about a password: keep it for this launch, or drop one that's gone.
fn settle(e: &Entry, pw: Option<String>) -> Option<String> {
    let k = id(&e.vault, &e.origin, &e.username);
    match &pw {
        Some(p) => known().insert(k, p.clone()),
        None => known().remove(&k),
    };
    pw
}

/// Read without the system stopping to ask. Only the Mac's Keychain asks for one password at a time.
#[cfg(target_os = "macos")]
fn read_quietly(e: &Entry) -> Result<Option<String>> {
    keychain::get_quiet(&service(&e.vault), &account(&e.origin, &e.username))
}
#[cfg(not(target_os = "macos"))]
fn read_quietly(e: &Entry) -> Result<Option<String>> {
    keychain::get(&service(&e.vault), &account(&e.origin, &e.username))
}

/// Passwords from this machine's own synced copy (sync.rs opened it with the sync key), used when reading one from the
/// Keychain would make it ask. Only ones unchanged here since that copy was written.
pub fn seed(copy: &[Synced]) {
    let st = stamps();
    let mut known = known();
    for p in copy.iter().filter(|p| !p.deleted && !p.password.is_empty()) {
        let k = id(&p.vault, &p.origin, &p.username);
        if st.get(&k).map_or(0, |s| s.modified) == p.modified {
            known.entry(k).or_insert_with(|| p.password.clone());
        }
    }
}

/// Logins from another browser that aren't kept yet (moving.rs): they stay on this computer until they are, or until the
/// person changes one, which gives it a stamp.
/// Each with when the other browser last changed it.
static HELD: std::sync::Mutex<std::collections::BTreeMap<String, u64>> = std::sync::Mutex::new(std::collections::BTreeMap::new());

pub fn hold(logins: &[crate::moving::Login]) {
    HELD.lock().unwrap_or_else(|e| e.into_inner()).extend(logins.iter().map(|l| (id(&l.vault, &l.origin, &l.username), l.modified.max(1))));
}

fn let_go(logins: &[crate::moving::Login]) {
    let gone: std::collections::BTreeSet<String> = logins.iter().map(|l| id(&l.vault, &l.origin, &l.username)).collect();
    HELD.lock().unwrap_or_else(|e| e.into_inner()).retain(|k, _| !gone.contains(k));
}

fn held_since(k: &str) -> Option<u64> {
    HELD.lock().unwrap_or_else(|e| e.into_inner()).get(k).copied()
}

/// Held while a password and its date are changed together, so two changes to one never mix.
static WRITING: std::sync::Mutex<()> = std::sync::Mutex::new(());

fn writing() -> std::sync::MutexGuard<'static, ()> {
    WRITING.lock().unwrap_or_else(|e| e.into_inner())
}

/// The profiles among these with a login of the person's own in them, not one that's held.
pub fn with_own_logins(vaults: &[String]) -> std::collections::BTreeSet<String> {
    let st = stamps();
    list(vaults).into_iter().filter(|e| { let k = id(&e.vault, &e.origin, &e.username); st.contains_key(&k) || held_since(&k).is_none() }).map(|e| e.vault).collect()
}

/// What became of a login here: true when it was deleted, false when it was saved or changed, None when nobody touched it.
pub fn touched(l: &crate::moving::Login) -> Option<bool> {
    stamps().get(&id(&l.vault, &l.origin, &l.username)).map(|s| s.deleted)
}

/// Saves a login on this computer only, with no word to the others.
pub fn save_held(vault: &str, origin: &str, username: &str, password: &str) -> Result<()> {
    let host = url::Url::parse(origin).ok().and_then(|u| u.host_str().map(str::to_string)).unwrap_or_default();
    let label = format!("Valerie: {host} ({username})");
    #[cfg(target_os = "macos")]
    keychain::save_where(&service(vault), &account(origin, username), &label, password, false)?;
    #[cfg(not(target_os = "macos"))]
    keychain::save(&service(vault), &account(origin, username), &label, password)?;
    known().insert(id(vault, origin, username), password.to_string());
    Ok(())
}

/// Held logins become ordinary ones, dated when the other browser last changed them, so an old one never wins from a newer one
/// on another computer. Returns the ones that couldn't be: those stay held.
pub fn release(logins: &[crate::moving::Login]) -> Vec<crate::moving::Login> {
    let vaults: std::collections::BTreeSet<String> = logins.iter().map(|l| l.vault.clone()).collect();
    // An import that stopped halfway named logins that it never saved. Those get no date, or they could never come again.
    let here: std::collections::BTreeSet<String> = match try_list(&vaults.into_iter().collect::<Vec<_>>()) {
        Ok(all) => all.iter().map(|e| id(&e.vault, &e.origin, &e.username)).collect(),
        Err(e) => {
            crate::log::line("import", format!("couldn't list the brought logins: {e}"));
            return logins.to_vec();
        }
    };
    let (mut done, mut failed) = (Vec::new(), Vec::new());
    for l in logins {
        let _one = writing();
        let e = Entry { vault: l.vault.clone(), origin: l.origin.clone(), username: l.username.clone() };
        if touched(l).is_none() && here.contains(&id(&l.vault, &l.origin, &l.username)) {
            if let Some(Err(err)) = password_quiet(&e).map(|pw| store(&l.vault, &l.origin, &l.username, &pw)) {
                crate::log::line("import", format!("a brought login stays on this computer for now: {err}"));
                failed.push(l.clone());
                continue;
            }
        }
        done.push(l.clone());
    }
    {
        // Another change may have been noted meanwhile, so the list is read again.
        let _one = STAMPING.lock().unwrap_or_else(|e| e.into_inner());
        let mut all = stamps();
        for l in &done {
            let k = id(&l.vault, &l.origin, &l.username);
            if here.contains(&k) {
                all.entry(k).or_insert(Stamp { modified: l.modified.max(1), deleted: false });
            }
        }
        save_stamps(&all);
    }
    let_go(&done);
    failed
}

/// Takes held logins away again. One that the person has changed since is theirs and stays. Returns the ones that couldn't
/// be: those stay held.
pub fn take_back(logins: &[crate::moving::Login]) -> Vec<crate::moving::Login> {
    let (mut done, mut failed) = (Vec::new(), Vec::new());
    for l in logins {
        let _one = writing();
        if touched(l).is_none() {
            if let Err(e) = keychain::delete_here(&service(&l.vault), &account(&l.origin, &l.username)) {
                crate::log::line("import", format!("couldn't take a login back: {e}"));
                failed.push(l.clone());
                continue;
            }
            known().remove(&id(&l.vault, &l.origin, &l.username));
        }
        done.push(l.clone());
    }
    let_go(&done);
    failed
}

pub fn save(vault: &str, origin: &str, username: &str, password: &str) -> Result<()> {
    let _one = writing();
    store(vault, origin, username, password)?;
    stamp_now(vault, origin, username, false);
    Ok(())
}

fn store(vault: &str, origin: &str, username: &str, password: &str) -> Result<()> {
    let host = url::Url::parse(origin).ok().and_then(|u| u.host_str().map(str::to_string)).unwrap_or_default();
    keychain::save(&service(vault), &account(origin, username), &format!("Valerie: {host} ({username})"), password)?;
    known().insert(id(vault, origin, username), password.to_string());
    Ok(())
}

/// A saved password, for something the user asked for (fill, copy): the system may stop to ask permission.
pub fn password(e: &Entry) -> Result<Option<String>> {
    match read_quietly(e) {
        Ok(pw) => return Ok(settle(e, pw)),
        Err(err) if !cfg!(target_os = "macos") => return Err(err),
        Err(_) => {}
    }
    if let Some(pw) = known().get(&id(&e.vault, &e.origin, &e.username)) {
        return Ok(Some(pw.clone()));
    }
    Ok(settle(e, keychain::get(&service(&e.vault), &account(&e.origin, &e.username))?))
}

/// A saved password for background work (sync, "is this one saved already?"): never makes the system ask.
/// None when it would have to, or when nothing is saved.
pub fn password_quiet(e: &Entry) -> Option<String> {
    match read_quietly(e) {
        Ok(pw) => settle(e, pw),
        Err(_) => known().get(&id(&e.vault, &e.origin, &e.username)).cloned(),
    }
}

pub fn delete(e: &Entry) -> Result<()> {
    let _one = writing();
    keychain::delete(&service(&e.vault), &account(&e.origin, &e.username))?;
    known().remove(&id(&e.vault, &e.origin, &e.username));
    stamp_now(&e.vault, &e.origin, &e.username, true);
    forget_code_key(e);
    Ok(())
}

// ---------------------------------------------------------------- one-time-code keys (otp.rs makes the codes)

/// Each login's one-time-code key is its own item beside the password, with the same account name, so passwords saved
/// before this existed are untouched. Kept as `otp::Secret::to_stored`.
fn code_service(vault: &str) -> String {
    format!("Valerie one-time codes — {vault}")
}

/// Keys this launch has read or saved, in memory only (like KNOWN), so the countdown doesn't read the store each time.
static KNOWN_CODES: std::sync::Mutex<std::collections::BTreeMap<String, String>> = std::sync::Mutex::new(std::collections::BTreeMap::new());

fn known_codes() -> std::sync::MutexGuard<'static, std::collections::BTreeMap<String, String>> {
    KNOWN_CODES.lock().unwrap_or_else(|e| e.into_inner())
}

/// Logins in these vaults that have a one-time-code key (names only: no key is read).
pub fn with_code_keys(vaults: &[String]) -> Vec<Entry> {
    vaults
        .iter()
        .flat_map(|v| {
            keychain::accounts(&code_service(v)).unwrap_or_default().into_iter().filter_map(move |a| {
                let (origin, username) = a.split_once('\n')?;
                Some(Entry { vault: v.clone(), origin: origin.to_string(), username: username.to_string() })
            })
        })
        .collect()
}

pub fn save_code_key(e: &Entry, key: &crate::otp::Secret) -> Result<()> {
    let host = url::Url::parse(&e.origin).ok().and_then(|u| u.host_str().map(str::to_string)).unwrap_or_default();
    let stored = key.to_stored();
    keychain::save(&code_service(&e.vault), &account(&e.origin, &e.username), &format!("Valerie one-time code: {host} ({})", e.username), &stored)?;
    known_codes().insert(id(&e.vault, &e.origin, &e.username), stored);
    Ok(())
}

fn settle_code(e: &Entry, stored: Option<String>) -> Option<crate::otp::Secret> {
    let k = id(&e.vault, &e.origin, &e.username);
    match &stored {
        Some(s) => known_codes().insert(k, s.clone()),
        None => known_codes().remove(&k),
    };
    // Only Valerie writes these, so one that doesn't parse is treated as missing.
    stored.and_then(|s| crate::otp::Secret::parse(&s).ok())
}

/// A login's key, for something the user asked for (fill, copy): the system may stop to ask permission.
pub fn code_key(e: &Entry) -> Result<Option<crate::otp::Secret>> {
    let (svc, acct) = (code_service(&e.vault), account(&e.origin, &e.username));
    #[cfg(target_os = "macos")]
    let quiet = keychain::get_quiet(&svc, &acct);
    #[cfg(not(target_os = "macos"))]
    let quiet = keychain::get(&svc, &acct);
    match quiet {
        Ok(s) => return Ok(settle_code(e, s)),
        Err(err) if !cfg!(target_os = "macos") => return Err(err),
        Err(_) => {}
    }
    if let Some(s) = known_codes().get(&id(&e.vault, &e.origin, &e.username)) {
        return Ok(crate::otp::Secret::parse(s).ok());
    }
    Ok(settle_code(e, keychain::get(&svc, &acct)?))
}

/// A login's key without the system stopping to ask (for showing codes): None when it would have to, or there's none.
pub fn code_key_quiet(e: &Entry) -> Option<crate::otp::Secret> {
    if let Some(s) = known_codes().get(&id(&e.vault, &e.origin, &e.username)) {
        return crate::otp::Secret::parse(s).ok();
    }
    let (svc, acct) = (code_service(&e.vault), account(&e.origin, &e.username));
    #[cfg(target_os = "macos")]
    let read = keychain::get_quiet(&svc, &acct);
    #[cfg(not(target_os = "macos"))]
    let read = keychain::get(&svc, &acct);
    read.ok().and_then(|s| settle_code(e, s))
}

pub fn delete_code_key(e: &Entry) -> Result<()> {
    keychain::delete(&code_service(&e.vault), &account(&e.origin, &e.username))?;
    known_codes().remove(&id(&e.vault, &e.origin, &e.username));
    Ok(())
}

/// A login you delete on this computer takes its key with it.
fn forget_code_key(e: &Entry) {
    if let Err(err) = delete_code_key(e) {
        crate::log::line("passwords", format!("couldn't remove a deleted login's one-time-code key: {err}"));
    }
}

/// Every entry in the given vaults (usernames only; passwords stay in the keychain until filled).
pub fn list(vaults: &[String]) -> Vec<Entry> {
    vaults
        .iter()
        .flat_map(|v| {
            keychain::accounts(&service(v)).unwrap_or_default().into_iter().filter_map(move |a| {
                let (origin, username) = a.split_once('\n')?;
                Some(Entry { vault: v.clone(), origin: origin.to_string(), username: username.to_string() })
            })
        })
        .collect()
}

/// The same, or why they couldn't be read: for work that would take "none" for an answer.
pub fn try_list(vaults: &[String]) -> Result<Vec<Entry>> {
    let mut out = Vec::new();
    for v in vaults {
        for a in keychain::accounts(&service(v))? {
            if let Some((origin, username)) = a.split_once('\n') {
                out.push(Entry { vault: v.clone(), origin: origin.to_string(), username: username.to_string() });
            }
        }
    }
    Ok(out)
}

// ---------------------------------------------------------------- sync (sync.rs encrypts these before they leave)

/// One saved password as it travels between machines; `deleted` marks one removed (so it goes everywhere).
#[derive(Debug, Clone, PartialEq, serde::Serialize, serde::Deserialize)]
pub struct Synced {
    pub vault: String,
    pub origin: String,
    pub username: String,
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub password: String,
    pub modified: u64,
    #[serde(default)]
    pub deleted: bool,
}

#[derive(Debug, Clone, Copy, Default, serde::Serialize, serde::Deserialize)]
struct Stamp {
    modified: u64,
    #[serde(default)]
    deleted: bool,
}

fn stamps_path() -> std::path::PathBuf {
    crate::config::data_dir().join("password-changes.json")
}

/// When each password was last saved or deleted on this machine (the Keychain doesn't say in a way that travels).
fn stamps() -> std::collections::BTreeMap<String, Stamp> {
    std::fs::read_to_string(stamps_path()).ok().and_then(|s| serde_json::from_str(&s).ok()).unwrap_or_default()
}

/// Only one at a time reads the list, changes it and writes it.
static STAMPING: std::sync::Mutex<()> = std::sync::Mutex::new(());

fn stamp(vault: &str, origin: &str, username: &str, modified: u64, deleted: bool) {
    let _one = STAMPING.lock().unwrap_or_else(|e| e.into_inner());
    let mut all = stamps();
    all.insert(format!("{vault}\n{origin}\n{username}"), Stamp { modified, deleted });
    save_stamps(&all);
}

fn save_stamps(all: &std::collections::BTreeMap<String, Stamp>) {
    let p = stamps_path();
    let _ = std::fs::create_dir_all(p.parent().unwrap_or(&p));
    if let Ok(s) = serde_json::to_string(all) {
        let _ = std::fs::write(p, s);
    }
}

/// The time of a change made here: later than the last one known, also when that came from a device whose clock runs ahead.
fn later_than(last: u64, now: u64) -> u64 {
    // The phone reads these as signed numbers.
    now.max(last.min(i64::MAX as u64 - 1) + 1)
}

fn stamp_now(vault: &str, origin: &str, username: &str, deleted: bool) {
    let last = stamps().get(&id(vault, origin, username)).map_or(0, |s| s.modified);
    stamp(vault, origin, username, later_than(last, crate::state::now()), deleted);
}

/// Something that changes whenever a password is added, changed or removed here, without reading any secret
/// (reading every password on each sync would be slow, and could make the Keychain ask).
pub fn signature(vaults: &[String]) -> String {
    let mut names: Vec<String> = list(vaults).iter().map(|e| format!("{}\n{}\n{}", e.vault, e.origin, e.username)).collect();
    names.sort();
    format!("{}|{}", names.join("\t"), std::fs::read_to_string(stamps_path()).unwrap_or_default())
}

/// Every password in these vaults, plus the ones deleted here, for the other machines. Passwords unchanged since
/// `previous` (this machine's last export) are reused, and the rest are read without asking. False when some couldn't be
/// read that way and were left out: they join once the user has used them.
pub fn export(vaults: &[String], previous: &[Synced]) -> (Vec<Synced>, bool) {
    let st = stamps();
    let before: std::collections::HashMap<String, &Synced> =
        previous.iter().filter(|p| !p.deleted && !p.password.is_empty()).map(|p| (format!("{}\n{}\n{}", p.vault, p.origin, p.username), p)).collect();
    let all: Vec<Entry> = list(vaults)
        .into_iter()
        .filter(|e| {
            let k = id(&e.vault, &e.origin, &e.username);
            st.contains_key(&k) || held_since(&k).is_none()
        })
        .collect();
    let total = all.len();
    let mut out: Vec<Synced> = all
        .into_iter()
        .filter_map(|e| {
            let k = format!("{}\n{}\n{}", e.vault, e.origin, e.username);
            let modified = st.get(&k).map_or(0, |s| s.modified);
            let pw = match before.get(&k).filter(|p| p.modified == modified) {
                Some(p) => p.password.clone(),
                None => password_quiet(&e)?,
            };
            Some(Synced { vault: e.vault, origin: e.origin, username: e.username, password: pw, modified, deleted: false })
        })
        .collect();
    let complete = out.len() == total;
    for (k, s) in st.iter().filter(|(_, s)| s.deleted) {
        let mut parts = k.splitn(3, '\n');
        if let (Some(v), Some(o), Some(u)) = (parts.next(), parts.next(), parts.next()) {
            if vaults.iter().any(|x| x == v) {
                out.push(Synced { vault: v.into(), origin: o.into(), username: u.into(), password: String::new(), modified: s.modified, deleted: true });
            }
        }
    }
    (out, complete)
}

/// The newest of each password across `lists` (other machines' exports).
pub fn newest(lists: Vec<Vec<Synced>>) -> Vec<Synced> {
    let mut best: std::collections::BTreeMap<String, Synced> = Default::default();
    for e in lists.into_iter().flatten() {
        let k = format!("{}\n{}\n{}", e.vault, e.origin, e.username);
        if best.get(&k).is_none_or(|b| e.modified > b.modified) {
            best.insert(k, e);
        }
    }
    best.into_values().collect()
}

/// Bring in other machines' changes that are newer than this machine's. Returns how many changed here.
pub fn import(remote: &[Synced], vaults: &[String]) -> usize {
    let st = stamps();
    let here: std::collections::BTreeSet<String> = list(vaults).iter().map(|e| format!("{}\n{}\n{}", e.vault, e.origin, e.username)).collect();
    let mut n = 0;
    for e in remote.iter().filter(|e| vaults.contains(&e.vault)) {
        let k = format!("{}\n{}\n{}", e.vault, e.origin, e.username);
        let have = here.contains(&k);
        let newer = |st: &std::collections::BTreeMap<String, Stamp>| match st.get(&k).map(|s| s.modified).or_else(|| held_since(&k)) {
            Some(modified) => e.modified > modified,
            None => !have || e.modified > 0,
        };
        if !newer(&st) {
            continue;
        }
        // It may have changed here since the list was read.
        let _one = writing();
        if !newer(&stamps()) {
            continue;
        }
        let (ok, changed) = if e.deleted {
            // Its one-time-code key stays: it isn't synced, so nothing could bring it back, and a phone renames a login by deleting
            // the old name. Its codes still show, and "Remove One-Time Code" takes it away.
            let gone = !have || keychain::delete(&service(&e.vault), &account(&e.origin, &e.username)).is_ok();
            if gone {
                known().remove(&k);
            }
            (gone, have)
        } else {
            let same = have && password_quiet(&Entry { vault: e.vault.clone(), origin: e.origin.clone(), username: e.username.clone() }).as_deref() == Some(e.password.as_str());
            (same || store(&e.vault, &e.origin, &e.username, &e.password).is_ok(), !same)
        };
        if ok {
            stamp(&e.vault, &e.origin, &e.username, e.modified, e.deleted);
            n += usize::from(changed);
        }
    }
    n
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_typed_site_becomes_its_origin() {
        let o = |t: &str| super::origin_typed(t);
        assert_eq!(o(" idmsa.apple.com/signin ").as_deref(), Some("https://idmsa.apple.com"));
        assert_eq!(o("https://example.com:8443/x").as_deref(), Some("https://example.com:8443"));
        assert_eq!(o("localhost:3000").as_deref(), Some("http://localhost:3000"));
        assert_eq!(o("192.168.1.1").as_deref(), Some("http://192.168.1.1"));
        for no in ["", "my bank", "bank", "me@example.com", "ftp://example.com"] {
            assert_eq!(o(no), None, "{no}");
        }
    }

    #[test]
    fn the_newest_change_wins() {
        let e = |pw: &str, modified: u64, deleted: bool| Synced { vault: "Me".into(), origin: "https://a.com".into(), username: "u".into(), password: pw.into(), modified, deleted };
        let n = newest(vec![vec![e("old", 5, false)], vec![e("new", 9, false)], vec![e("", 7, true)]]);
        assert_eq!(n, vec![e("new", 9, false)]);
        let n = newest(vec![vec![e("old", 5, false)], vec![e("", 7, true)]]);
        assert!(n[0].deleted);
    }

    #[test]
    fn a_fast_clock_elsewhere_doesnt_undo_what_you_do_here() {
        assert_eq!(later_than(0, 100), 100);
        assert_eq!(later_than(100, 100), 101);
        assert_eq!(later_than(9000, 100), 9001);
        assert_eq!(later_than(u64::MAX, 100), i64::MAX as u64);
    }

    #[test]
    fn csv_handles_quotes_and_newlines() {
        let rows = parse_csv("name,url,username,password\n\"a, b\",https://x.com,me,\"p\"\"w\nd\"\n");
        assert_eq!(rows[1], vec!["a, b", "https://x.com", "me", "p\"w\nd"]);
    }

    #[test]
    fn a_wait_is_noted_only_when_the_work_runs_long() {
        use std::sync::mpsc::channel;
        use std::time::Duration;
        let (tx, rx) = channel();
        assert_eq!(noting_a_wait(Duration::from_millis(300), move || tx.send(()).unwrap(), || 1), 1);
        assert!(rx.recv_timeout(Duration::from_millis(500)).is_err());
        let (tx, rx) = channel();
        noting_a_wait(Duration::from_millis(10), move || tx.send(()).unwrap(), || std::thread::sleep(Duration::from_millis(200)));
        assert!(rx.try_recv().is_ok());
    }

    /// Touches the real login keychain, so it only runs on request: `cargo test -- --ignored keychain`.
    #[test]
    #[ignore]
    fn keychain_roundtrip() {
        let vault = format!("Test {}", crate::mcp::random_hex());
        let e = Entry { vault: vault.clone(), origin: "https://example.test".into(), username: "me@example.test".into() };
        save(&vault, &e.origin, &e.username, "first").unwrap();
        save(&vault, &e.origin, &e.username, "second").unwrap(); // update, not duplicate
        assert_eq!(list(&[vault.clone()]), vec![e.clone()]);
        assert_eq!(password(&e).unwrap().as_deref(), Some("second"));
        assert_eq!(password_quiet(&e).as_deref(), Some("second"));
        let (all, complete) = export(&[vault.clone()], &[]);
        assert!(complete && all.iter().any(|s| s.password == "second"));
        delete(&e).unwrap();
        assert_eq!(password_quiet(&e), None);
        assert!(list(&[vault]).is_empty());
        assert_eq!(password(&e).unwrap(), None);
    }

    /// A login's one-time-code key sits beside its password and goes when the login does. Opt-in like the one above.
    #[test]
    #[ignore]
    fn keychain_code_key_roundtrip() {
        let vault = format!("Test {}", crate::mcp::random_hex());
        let e = Entry { vault: vault.clone(), origin: "https://example.test".into(), username: "me".into() };
        save(&vault, &e.origin, &e.username, "pw").unwrap();
        let key = crate::otp::Secret::parse("GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ").unwrap();
        save_code_key(&e, &key).unwrap();
        assert_eq!(with_code_keys(&[vault.clone()]), vec![e.clone()]);
        assert_eq!(list(&[vault.clone()]), vec![e.clone()], "the key isn't listed as a login");
        known_codes().clear();
        assert_eq!(code_key(&e).unwrap(), Some(key.clone()));
        assert_eq!(code_key_quiet(&e), Some(key));
        // Renamed on a phone: the old name's deletion arrives, and the only copy of the key stays.
        let ahead = crate::state::now() + 9000;
        let gone = Synced { vault: vault.clone(), origin: e.origin.clone(), username: "me".into(), password: String::new(), modified: ahead, deleted: true };
        assert_eq!(import(&[gone], &[vault.clone()]), 1);
        assert!(list(&[vault.clone()]).is_empty());
        assert_eq!(code_key(&e).unwrap(), Some(crate::otp::Secret::parse("GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ").unwrap()));
        // Saved and deleted here, both later than what came from that fast clock.
        save(&vault, &e.origin, &e.username, "again").unwrap();
        assert_eq!(export(&[vault.clone()], &[]).0[0].modified, ahead + 1);
        delete(&e).unwrap();
        assert_eq!(export(&[vault.clone()], &[]).0[0].modified, ahead + 2);
        assert!(with_code_keys(&[vault]).is_empty());
        assert_eq!(code_key(&e).unwrap(), None);
    }

    /// A password the Keychain would ask about (as after an update) reads as "can't" in the background, and comes from
    /// the synced copy instead. Opt-in like the one above; if it regresses, a Keychain window appears: click Deny.
    #[cfg(target_os = "macos")]
    #[test]
    #[ignore]
    fn keychain_quiet_reads_never_ask() {
        let vault = format!("Test {}", crate::mcp::random_hex());
        let e = Entry { vault: vault.clone(), origin: "https://example.test".into(), username: "me".into() };
        let (svc, acct) = (service(&vault), account(&e.origin, &e.username));
        // Only /usr/bin/true may read this one, so for this test it's another build's item.
        let made = std::process::Command::new("security").args(["add-generic-password", "-s", &svc, "-a", &acct, "-w", "theirs", "-T", "/usr/bin/true"]).status().unwrap();
        assert!(made.success());
        assert!(keychain::get_quiet(&svc, &acct).is_err());
        assert_eq!(password_quiet(&e), None);
        assert_eq!(export(&[vault.clone()], &[]), (vec![], false));
        seed(&[Synced { vault: vault.clone(), origin: e.origin.clone(), username: e.username.clone(), password: "copy".into(), modified: 0, deleted: false }]);
        assert_eq!(password_quiet(&e).as_deref(), Some("copy"));
        assert_eq!(password(&e).unwrap().as_deref(), Some("copy"));
        let _ = std::process::Command::new("security").args(["delete-generic-password", "-s", &svc, "-a", &acct]).output();
    }

    #[test]
    fn origins() {
        assert_eq!(origin_of("https://accounts.example.com/login?x=1").as_deref(), Some("https://accounts.example.com"));
        assert_eq!(origin_of("http://localhost:3000/a").as_deref(), Some("http://localhost:3000"));
        assert_eq!(origin_of("file:///etc/passwd"), None);
    }
}
