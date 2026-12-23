//! Passkeys from your phone (passwords.phone_passkeys): a QR code to scan, Bluetooth to be sure the phone is next to this
//! Mac, and an encrypted connection for the answer (FIDO's "hybrid" way, which needs no permission from Apple).
//! A copy of Valerie without windows does it (`valerie phone-passkey`), so nothing of it is in memory until a site asks,
//! and Cancel simply ends it. passkeys_ui.rs is the app's side.
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::io::{BufRead, Write};

/// The argument that makes Valerie the helper.
pub const HELPER: &str = "phone-passkey";

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Ask {
    /// Save a new passkey, or else use one.
    pub create: bool,
    pub origin: String,
    /// The site's `publicKey` options, with bytes as base64url.
    pub options: Value,
}

/// What the helper says, one JSON line each.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Said {
    /// macOS is asking for permission to use Bluetooth.
    Bluetooth,
    /// The text of the QR code. It holds a key, so it's never logged.
    Code(String),
    Near,
    Confirm,
    Done(Value),
    Failed(Failure, String),
}

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Failure {
    BluetoothDenied,
    BluetoothOff,
    /// No phone scanned the code in time.
    NoPhone,
    /// The phone already has a passkey for this account.
    Exists,
    Declined,
    Other,
}

/// Dropping it ends the request.
pub struct Run(std::process::Child);

impl Drop for Run {
    fn drop(&mut self) {
        let _ = self.0.kill();
        let _ = self.0.wait();
    }
}

/// `heard` gets what the helper says, on another thread; the last is always Done or Failed.
pub fn start(ask: &Ask, heard: impl Fn(Said) + Send + 'static) -> std::io::Result<Run> {
    use std::process::Stdio;
    let mut c = match std::env::var_os("VALERIE_PASSKEY_HELPER") {
        Some(p) => crate::platform::command(p),
        None => crate::platform::command(std::env::current_exe()?),
    };
    let mut run = Run(c.arg(HELPER).stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::null()).spawn()?);
    let out = run.0.stdout.take().ok_or(std::io::ErrorKind::BrokenPipe)?;
    // Stays open: the helper ends when it closes, also when Valerie crashes.
    writeln!(run.0.stdin.as_mut().ok_or(std::io::ErrorKind::BrokenPipe)?, "{}", serde_json::to_string(ask)?)?;
    std::thread::spawn(move || {
        for said in std::io::BufReader::new(out).lines().map_while(Result::ok).filter_map(|l| serde_json::from_str(&l).ok()) {
            let last = matches!(said, Said::Done(_) | Said::Failed(..));
            heard(said);
            if last {
                return;
            }
        }
        heard(Said::Failed(Failure::Other, "the helper ended without an answer".into()));
    });
    Ok(run)
}

/// Whether a page of `origin` may use passkeys of `rp`: its own host, or a domain above it that is still one site.
/// `base`: the shortest such domain.
pub fn may_use(origin: &url::Url, rp: &str, base: impl Fn(&str) -> String) -> bool {
    let Some(host) = origin.domain() else { return false };
    if !(origin.scheme() == "https" || (origin.scheme() == "http" && host == "localhost")) {
        return false;
    }
    host == rp || (host.strip_suffix(rp).is_some_and(|h| h.ends_with('.')) && rp.len() >= base(host).len() && rp.contains('.'))
}

/// A QR code as a BMP picture, black on white with the border that cameras need.
pub fn picture(text: &str) -> Option<Vec<u8>> {
    const DOT: usize = 8;
    const BORDER: usize = 4;
    let code = qrcode::QrCode::with_error_correction_level(text, qrcode::EcLevel::L).ok()?;
    let (n, dark) = (code.width(), code.to_colors());
    let side = (n + 2 * BORDER) * DOT;
    let row = (side * 3).div_ceil(4) * 4;
    let size = row * side;
    let mut b = Vec::with_capacity(54 + size);
    b.extend(b"BM");
    for v in [54 + size as u32, 0, 54, 40, side as u32, side as u32, 1 | 24 << 16, 0, size as u32, 0, 0, 0, 0] {
        b.extend(v.to_le_bytes());
    }
    // BMP rows go from the bottom up.
    for y in (0..side).rev() {
        let from = b.len();
        for x in 0..side {
            let at = |p: usize| (p / DOT).checked_sub(BORDER).filter(|p| *p < n);
            let black = at(x).zip(at(y)).is_some_and(|(x, y)| dark[y * n + x] == qrcode::Color::Dark);
            b.extend([if black { 0 } else { 255 }; 3]);
        }
        b.resize(from + row, 0);
    }
    Some(b)
}

#[cfg(not(target_os = "macos"))]
pub fn helper() -> anyhow::Result<()> {
    anyhow::bail!("only on a Mac so far")
}

#[cfg(target_os = "macos")]
pub use mac::helper;

#[cfg(target_os = "macos")]
mod mac {
    use super::*;
    use btleplug::api::{Central, CentralState, Manager as _};
    use serde_json::json;
    use std::time::{Duration, Instant};
    use webauthn_authenticator_rs::{cable::connect_cable_authenticator, error::CtapError, prelude::*, types::{CableRequestType, CableState, EnrollSampleStatus}, ui::UiCallback};

    fn say(s: &Said) {
        if let Ok(l) = serde_json::to_string(s) {
            let mut out = std::io::stdout().lock();
            let _ = writeln!(out, "{l}").and_then(|_| out.flush());
        }
    }

    #[derive(Debug)]
    struct Teller;

    impl UiCallback for Teller {
        fn request_pin(&self) -> Option<String> {
            None
        }
        fn request_touch(&self) {
            say(&Said::Confirm)
        }
        fn processing(&self) {}
        fn fingerprint_enrollment_feedback(&self, _: u32, _: Option<EnrollSampleStatus>) {}
        fn cable_qr_code(&self, _: CableRequestType, url: String) {
            say(&Said::Code(url))
        }
        fn dismiss_qr_code(&self) {
            say(&Said::Near)
        }
        fn cable_status_update(&self, s: CableState) {
            if s == CableState::WaitingForAuthenticatorResponse {
                say(&Said::Confirm)
            }
        }
    }

    type Fails<T> = Result<T, (Failure, String)>;

    fn words(e: WebauthnCError) -> (Failure, String) {
        let what = match &e {
            WebauthnCError::Ctap(CtapError::Ctap2CredentialExcluded) => Failure::Exists,
            WebauthnCError::Ctap(CtapError::Ctap2OperationDenied | CtapError::Ctap2NoCredentials | CtapError::Ctap2UserActionTimeout) | WebauthnCError::Cancelled => Failure::Declined,
            WebauthnCError::PermissionDenied => Failure::BluetoothDenied,
            _ => Failure::Other,
        };
        (what, format!("{e:?}"))
    }

    #[link(name = "CoreBluetooth", kind = "framework")]
    extern "C" {}

    /// CBManagerAuthorization: 0 not asked yet, 1 restricted, 2 denied, 3 allowed.
    fn permission() -> isize {
        unsafe { objc2::msg_send![objc2::class!(CBManager), authorization] }
    }

    /// Bluetooth is allowed and on; macOS asks the first time. Before the code shows, so nobody scans it for nothing.
    async fn bluetooth() -> Fails<()> {
        let denied = || (Failure::BluetoothDenied, "no permission".to_string());
        let asked = match permission() {
            0 => true,
            3 => false,
            _ => return Err(denied()),
        };
        if asked {
            say(&Said::Bluetooth);
        }
        let broken = |e: btleplug::Error| if permission() == 3 { (Failure::Other, e.to_string()) } else { denied() };
        let wait = Duration::from_secs(if asked { 120 } else { 5 });
        let until = Instant::now() + wait;
        let radio = async { btleplug::platform::Manager::new().await?.adapters().await };
        let radio = tokio::time::timeout(wait, radio).await.map_err(|_| denied())?.map_err(broken)?.into_iter().next();
        let radio = radio.ok_or((Failure::BluetoothOff, "no Bluetooth".to_string()))?;
        loop {
            match (permission(), radio.adapter_state().await.map_err(broken)?) {
                (3, CentralState::PoweredOn) => return Ok(()),
                (3, CentralState::PoweredOff) => return Err((Failure::BluetoothOff, "turned off".into())),
                (1 | 2, _) => return Err(denied()),
                _ if Instant::now() > until => return Err((Failure::BluetoothOff, "not ready".into())),
                _ => tokio::time::sleep(Duration::from_millis(150)).await,
            }
        }
    }

    async fn ask_phone(ask: Ask) -> Fails<Value> {
        let odd = |e: String| (Failure::Other, e);
        let origin = Url::parse(&ask.origin).map_err(|e| odd(e.to_string()))?;
        let options = json!({ "publicKey": ask.options });
        enum Wanted {
            New(CreationChallengeResponse),
            Have(RequestChallengeResponse),
        }
        // Read before anything shows, so a site's mistake costs nobody a scan.
        let (kind, wanted) = if ask.create {
            (CableRequestType::DiscoverableMakeCredential, Wanted::New(serde_json::from_value(options).map_err(|e| odd(e.to_string()))?))
        } else {
            (CableRequestType::GetAssertion, Wanted::Have(serde_json::from_value(options).map_err(|e| odd(e.to_string()))?))
        };
        bluetooth().await?;
        let phone = connect_cable_authenticator(kind, &Teller);
        let mut phone = tokio::time::timeout(Duration::from_secs(180), phone).await.map_err(|_| (Failure::NoPhone, "no phone in 3 minutes".to_string()))?.map_err(words)?;
        match wanted {
            Wanted::New(o) => {
                let c = phone.do_registration(origin, o).map_err(words)?;
                let parts = parts(c.response.attestation_object.as_slice());
                let mut c = serde_json::to_value(c).map_err(|e| odd(e.to_string()))?;
                if let Some(p) = parts {
                    c["parts"] = p;
                }
                Ok(c)
            }
            Wanted::Have(o) => serde_json::to_value(phone.do_authentication(origin, o).map_err(words)?).map_err(|e| odd(e.to_string())),
        }
    }

    /// What a new passkey's getAuthenticatorData(), getPublicKeyAlgorithm() and getPublicKey() give: some sites want
    /// those instead of the whole attestation. Only ES256 keys (every phone's) get their public key.
    pub(super) fn parts(attestation: &[u8]) -> Option<Value> {
        use base64::Engine;
        use serde_cbor_2::Value as Cbor;
        let b64 = |b: &[u8]| base64::engine::general_purpose::URL_SAFE_NO_PAD.encode(b);
        let Cbor::Map(m) = serde_cbor_2::from_slice(attestation).ok()? else { return None };
        let Cbor::Bytes(data) = m.get(&Cbor::Text("authData".into()))? else { return None };
        // The site's hash, flags and counter (37 bytes), the maker (16), then the ID with its length, then the key.
        let id = u16::from_be_bytes([*data.get(53)?, *data.get(54)?]) as usize;
        let mut d = serde_cbor_2::Deserializer::from_slice(data.get(55 + id..)?);
        let Cbor::Map(key) = serde::Deserialize::deserialize(&mut d).ok()? else { return None };
        let get = |n: i128| key.get(&Cbor::Integer(n));
        let Some(Cbor::Integer(alg)) = get(3) else { return None };
        let spki = match (alg, get(-1), get(-2), get(-3)) {
            (-7, Some(Cbor::Integer(1)), Some(Cbor::Bytes(x)), Some(Cbor::Bytes(y))) if x.len() == 32 && y.len() == 32 => {
                const P256: [u8; 27] = [0x30, 0x59, 0x30, 0x13, 0x06, 0x07, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x02, 0x01, 0x06, 0x08, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x03, 0x01, 0x07, 0x03, 0x42, 0x00, 0x04];
                Some(b64(&[&P256, x.as_slice(), y].concat()))
            }
            _ => None,
        };
        Some(json!({ "data": b64(data), "alg": *alg as i64, "key": spki }))
    }

    pub fn helper() -> anyhow::Result<()> {
        let mut line = String::new();
        std::io::stdin().read_line(&mut line)?;
        let ask: Ask = serde_json::from_str(&line)?;
        std::thread::spawn(|| {
            let _ = std::io::copy(&mut std::io::stdin(), &mut std::io::sink());
            std::process::exit(0);
        });
        // On this thread, never on one of the runtime's: the library blocks its thread while it waits for the phone, and
        // blocking the one that reads the network means that the answer never comes in.
        let rt = tokio::runtime::Builder::new_multi_thread().worker_threads(2).enable_all().build()?;
        say(&match rt.block_on(ask_phone(ask)) {
            Ok(v) => Said::Done(v),
            Err((what, why)) => Said::Failed(what, why),
        });
        std::process::exit(0)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_site_gets_only_its_own_passkeys() {
        let base = |h: &str| if h.ends_with(".github.io") { h.to_string() } else { h.rsplitn(3, '.').take(2).collect::<Vec<_>>().into_iter().rev().collect::<Vec<_>>().join(".") };
        let may = |o: &str, rp: &str| may_use(&url::Url::parse(o).unwrap(), rp, base);
        assert!(may("https://accounts.google.com", "google.com"));
        assert!(may("https://accounts.google.com", "accounts.google.com"));
        assert!(may("http://localhost:8080", "localhost"));
        for (o, rp) in [("https://evil.com", "google.com"), ("https://evilgoogle.com", "google.com"), ("https://google.com", "accounts.google.com"), ("https://a.com", "com"),
            ("https://alice.github.io", "github.io"), ("http://google.com", "google.com"), ("https://127.0.0.1", "127.0.0.1"), ("https://a.com", ""), ("file:///x", "x")] {
            assert!(!may(o, rp), "{o} {rp}");
        }
    }

    #[test]
    fn the_code_is_a_whole_picture() {
        let p = picture("FIDO:/0123456789").unwrap();
        let n = |at: usize| u32::from_le_bytes(p[at..at + 4].try_into().unwrap()) as usize;
        assert_eq!((&p[..2], n(2)), (&b"BM"[..], p.len()));
        assert!(p[54..54 + 3 * 8].iter().all(|b| *b == 255), "a white border");
        assert!(p[54..].contains(&0));
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn a_new_passkeys_public_key() {
        use serde_cbor_2::Value as Cbor;
        let int = Cbor::Integer;
        let key = Cbor::Map([(int(1), int(2)), (int(3), int(-7)), (int(-1), int(1)), (int(-2), Cbor::Bytes(vec![7; 32])), (int(-3), Cbor::Bytes(vec![9; 32]))].into_iter().collect());
        let mut data = vec![0; 53];
        data.extend([0, 2, 1, 1]);
        data.extend(serde_cbor_2::to_vec(&key).unwrap());
        let whole = Cbor::Map([(Cbor::Text("authData".into()), Cbor::Bytes(data))].into_iter().collect());
        let p = mac::parts(&serde_cbor_2::to_vec(&whole).unwrap()).unwrap();
        assert_eq!(p["alg"], -7);
        assert_eq!(p["key"].as_str().unwrap().len(), 122); // 91 bytes
    }

    /// The site compares these bytes: no slash after the origin.
    #[cfg(target_os = "macos")]
    #[test]
    fn what_the_phone_signs() {
        let c = |origin: &str| {
            let c = serde_json::json!({ "type": "webauthn.create", "challenge": "-_8", "origin": origin, "tokenBinding": null });
            webauthn_authenticator_rs::authenticator_hashed::client_data_json(&serde_json::from_value(c).unwrap()).unwrap()
        };
        assert_eq!(c("https://webauthn.io/"), r#"{"type":"webauthn.create","challenge":"-_8","origin":"https://webauthn.io","crossOrigin":false}"#);
    }

    #[cfg(unix)]
    #[test]
    fn the_helper_always_ends_with_an_answer() {
        use std::os::unix::fs::PermissionsExt;
        let f = std::env::temp_dir().join(format!("valerie-passkey-helper-{}", std::process::id()));
        std::fs::write(&f, "#!/bin/sh\nread x\necho '\"near\"'\necho noise\n").unwrap();
        std::fs::set_permissions(&f, std::fs::Permissions::from_mode(0o755)).unwrap();
        std::env::set_var("VALERIE_PASSKEY_HELPER", &f);
        let (tx, rx) = std::sync::mpsc::channel();
        let run = start(&Ask { create: false, origin: "https://a.com".into(), options: Value::Null }, move |s| drop(tx.send(s)));
        std::env::remove_var("VALERIE_PASSKEY_HELPER");
        let _run = run.unwrap();
        let said: Vec<Said> = rx.iter().collect();
        let _ = std::fs::remove_file(&f);
        assert!(matches!(said.as_slice(), [Said::Near, Said::Failed(Failure::Other, _)]), "{said:?}");
    }
}
