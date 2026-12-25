//! Google sign-in for sync through Google Drive (`src/cloud_google.rs`), and the calls to Google. Only the scope
//! drive.appdata: a hidden folder that Valerie alone can open, and none of your own files. Like `src/github.rs` it uses
//! curl; whatever is secret goes to curl on stdin, so it's never on a command line.
//!
//! "Stop syncing" forgets the sign-in here and doesn't revoke it: Google takes a revoked app's access away on every
//! device at once and deletes the hidden folder with everybody's synced files
//! (https://developers.google.com/identity/protocols/oauth2/native-app#tokenrevoke, …/drive/api/guides/appdata).
use anyhow::{bail, Context, Result};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::io::{Read, Write};
use std::path::PathBuf;
use std::process::Stdio;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::Mutex;
use std::time::{Duration, Instant};

/// The client ID of Valerie's own "Desktop app" client. Empty: Google isn't offered anywhere on a computer.
const OWN_CLIENT_ID: &str = "";

const SCOPE: &str = "https://www.googleapis.com/auth/drive.appdata";
const KEYCHAIN: &str = "Valerie Google";

/// Where Google answers; tests put their own server here.
#[derive(Clone)]
pub struct Site {
    pub auth: String,
    pub token: String,
    pub api: String,
}

impl Default for Site {
    fn default() -> Self {
        Site {
            auth: "https://accounts.google.com/o/oauth2/v2/auth".into(),
            token: "https://oauth2.googleapis.com/token".into(),
            api: "https://www.googleapis.com".into(),
        }
    }
}

/// What went wrong, in words for people.
#[derive(Debug, Clone, PartialEq)]
pub enum Problem {
    SignedOut,
    Full,
    Busy,
    Offline,
    Other(String),
}

impl std::fmt::Display for Problem {
    fn fmt(&self, f: &mut std::fmt::Formatter) -> std::fmt::Result {
        match self {
            Problem::SignedOut => f.write_str("Sign in to Google again: it no longer accepts this computer's sign-in. Everything here is kept"),
            Problem::Full => f.write_str("Your Google storage is full, so Valerie can't save to Google Drive. Free some space there and it goes on by itself"),
            Problem::Busy => f.write_str("Google Drive asked Valerie to slow down. It tries again later"),
            Problem::Offline => f.write_str("Couldn't reach Google. Valerie tries again later"),
            Problem::Other(s) => f.write_str(s),
        }
    }
}

impl std::error::Error for Problem {}

// ---------------------------------------------------------------- the client and the sign-in

/// Which registered app Valerie is to Google.
#[derive(Clone, Debug, PartialEq)]
pub struct Client {
    pub id: String,
    /// Google gives desktop apps a "secret" that it says isn't one, and refuses the sign-in without it. It may not be
    /// in a public repo either, so releases carry it in a file (`scripts/bundle-macos.sh`).
    pub secret: String,
}

fn own_secret() -> String {
    let file = || Some(std::env::current_exe().ok()?.parent()?.parent()?.join("Resources/google-client-secret"));
    file().and_then(|f| std::fs::read_to_string(f).ok()).map(|s| s.trim().to_string()).unwrap_or_default()
}

fn pick(own: &str, own_secret: String, id: &str, secret: &str) -> Option<Client> {
    if !id.trim().is_empty() {
        return Some(Client { id: id.trim().into(), secret: secret.trim().into() });
    }
    (!own.is_empty() && !own_secret.is_empty()).then(|| Client { id: own.into(), secret: own_secret })
}

/// Your own client from the settings, else Valerie's; None while there is neither.
pub fn client(config: &crate::config::SyncConfig) -> Option<Client> {
    pick(OWN_CLIENT_ID, own_secret(), &config.google_client_id, &config.google_client_secret)
}

/// Whether setting up sync may offer Google Drive.
pub fn offered(config: &crate::config::SyncConfig) -> bool {
    client(config).is_some()
}

/// Kept in the Keychain, on this computer only.
#[derive(Clone, Serialize, Deserialize)]
pub struct SignIn {
    refresh: String,
    /// The client that it belongs to: another one can't use it.
    client: String,
}

/// Once read or stored this launch, so that the Keychain isn't asked for it on every sync.
static REMEMBERED: Mutex<Option<SignIn>> = Mutex::new(None);

pub fn store(s: &SignIn) -> Result<()> {
    crate::passwords::keychain::save(KEYCHAIN, "sign-in", "Valerie Google Drive sync", &serde_json::to_string(s)?)?;
    *REMEMBERED.lock().unwrap_or_else(|e| e.into_inner()) = Some(s.clone());
    Ok(())
}

/// An error says that the Keychain didn't answer, which isn't the same as being signed out.
pub fn stored() -> Result<Option<SignIn>> {
    let mut kept = REMEMBERED.lock().unwrap_or_else(|e| e.into_inner());
    if kept.is_none() {
        *kept = crate::passwords::keychain::get(KEYCHAIN, "sign-in")?.and_then(|t| serde_json::from_str(&t).ok());
    }
    Ok(kept.clone())
}

/// Forgets the sign-in on this computer only (see the top of this file).
pub fn forget() {
    *REMEMBERED.lock().unwrap_or_else(|e| e.into_inner()) = None;
    let _ = crate::passwords::keychain::delete(KEYCHAIN, "sign-in");
}

fn base64url(b: &[u8]) -> String {
    crate::mcp::base64(b).replace('+', "-").replace('/', "_").trim_end_matches('=').to_string()
}

/// Counts sign-ins, so that only the newest one keeps waiting.
static SIGN_INS: AtomicU64 = AtomicU64::new(0);

/// Another sign-in started while this one waited, so there's nothing to say about this one.
#[derive(Debug)]
pub struct Replaced;

impl std::fmt::Display for Replaced {
    fn fmt(&self, f: &mut std::fmt::Formatter) -> std::fmt::Result {
        f.write_str("you started another Google sign-in; go on in its page")
    }
}

impl std::error::Error for Replaced {}

/// Stops waiting for a sign-in that is open, for example when its card is closed.
pub fn stop_waiting() {
    SIGN_INS.fetch_add(1, Ordering::SeqCst);
}

const DONE: &str = "You’re signed in. You can close this page and go back to Valerie.";
const NOT_DONE: &str = "Valerie wasn’t given access. You can close this page and try again in Valerie.";

/// Signs in on Google's own page in the browser (`open` shows it), which answers to this computer alone: an address on
/// 127.0.0.1 with a random port. Blocks until you're done or `patience` runs out.
pub fn sign_in(site: &Site, client: &Client, open: &dyn Fn(&str), patience: Duration) -> Result<SignIn> {
    let mine = SIGN_INS.fetch_add(1, Ordering::SeqCst) + 1;
    let door = std::net::TcpListener::bind("127.0.0.1:0").context("couldn't wait for Google's answer")?;
    door.set_nonblocking(true)?;
    let redirect = format!("http://127.0.0.1:{}", door.local_addr()?.port());
    let (verifier, state) = (base64url(&crate::crypt::random::<32>()), base64url(&crate::crypt::random::<32>()));
    let challenge = base64url(&<sha2::Sha256 as sha2::Digest>::digest(verifier.as_bytes()));
    let mut page = url::Url::parse(&site.auth)?;
    page.query_pairs_mut().extend_pairs([
        ("client_id", client.id.as_str()),
        ("redirect_uri", &redirect),
        ("response_type", "code"),
        ("scope", SCOPE),
        ("code_challenge", &challenge),
        ("code_challenge_method", "S256"),
        ("state", &state),
        ("prompt", "select_account"),
    ]);
    open(page.as_str());
    let end = Instant::now() + patience;
    let code = loop {
        if SIGN_INS.load(Ordering::SeqCst) != mine {
            return Err(Replaced.into());
        }
        if Instant::now() > end {
            bail!("the Google sign-in wasn't finished in time; try again");
        }
        match door.accept() {
            Ok((s, _)) => match answer(s, &state) {
                Some(Ok(code)) => break code,
                Some(Err(e)) if e == "access_denied" => bail!("the sign-in was canceled on Google's page"),
                Some(Err(e)) => bail!("Google sign-in failed: {e}"),
                None => {}
            },
            Err(_) => std::thread::sleep(Duration::from_millis(100)),
        }
    };
    let reply = ask_token(site, client, &[("grant_type", "authorization_code"), ("code", &code), ("code_verifier", &verifier), ("redirect_uri", &redirect)])?;
    let Some(refresh) = reply["refresh_token"].as_str() else {
        bail!("Google sign-in failed: {}", reply["error_description"].as_str().or(reply["error"].as_str()).unwrap_or("no answer that Valerie knows"));
    };
    if !reply["scope"].as_str().unwrap_or_default().split(' ').any(|s| s == SCOPE) {
        bail!("Google didn't give Valerie its folder in your Drive. Sign in again and leave that box ticked");
    }
    Ok(SignIn { refresh: refresh.into(), client: client.id.clone() })
}

/// One visit to the address on this computer. None: not Google's answer to this sign-in (an icon, or some other page
/// guessing the port), so keep waiting.
fn answer(mut s: std::net::TcpStream, state: &str) -> Option<Result<String, String>> {
    let _ = s.set_nonblocking(false);
    let _ = s.set_read_timeout(Some(Duration::from_secs(3)));
    let (mut got, mut buf) = (Vec::new(), [0u8; 2048]);
    while got.len() < 16384 && !got.windows(4).any(|w| w == b"\r\n\r\n") {
        match s.read(&mut buf) {
            Ok(n) if n > 0 => got.extend_from_slice(&buf[..n]),
            _ => break,
        }
    }
    let line = String::from_utf8_lossy(&got).lines().next().unwrap_or_default().to_string();
    let found = line.strip_prefix("GET /?").and_then(|r| r.split(' ').next()).map(|q| {
        let all: std::collections::HashMap<String, String> = url::form_urlencoded::parse(q.as_bytes()).into_owned().collect();
        let of = |k: &str| all.get(k).cloned().filter(|v| !v.is_empty());
        (of("state"), of("code"), of("error"))
    });
    let out = match found {
        Some((Some(st), code, error)) if st == state => code.filter(|_| error.is_none()).map(Ok).or(error.map(Err)),
        _ => None,
    };
    let (status, words) = match &out {
        Some(Ok(_)) => ("200 OK", DONE),
        Some(Err(_)) => ("200 OK", NOT_DONE),
        None => ("404 Not Found", ""),
    };
    let body = format!("<!doctype html><meta charset=utf-8><meta name=color-scheme content=\"dark light\"><title>Valerie</title><body style=\"font:20px/1.5 system-ui;display:grid;place-content:center;min-height:90vh;text-align:center;margin:0;padding:0 24px\"><p>{words}</p>");
    let _ = write!(s, "HTTP/1.1 {status}\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: {}\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\n\r\n{body}", body.len());
    out
}

fn ask_token(site: &Site, client: &Client, more: &[(&str, &str)]) -> Result<Value> {
    let mut form = url::form_urlencoded::Serializer::new(String::new());
    form.append_pair("client_id", &client.id);
    if !client.secret.is_empty() {
        form.append_pair("client_secret", &client.secret);
    }
    form.extend_pairs(more);
    let r = Request { method: "POST", url: site.token.clone(), form: form.finish(), ..Default::default() }.send()?;
    if r.code == 0 {
        return Err(Problem::Offline.into());
    }
    if r.code >= 500 || r.code == 429 {
        return Err(Problem::Busy.into());
    }
    Ok(r.json())
}

/// Google's page in the default browser. When that is Valerie, Safari: Google refuses sign-ins in pages that the app itself
/// controls (https://developers.google.com/identity/protocols/oauth2/policies#browsers).
pub fn open_page(url: &str) {
    #[cfg(target_os = "macos")]
    unsafe {
        use objc2::rc::Retained;
        use objc2::runtime::AnyObject;
        use objc2::{class, msg_send};
        use objc2_foundation::NSString;
        let ws: Retained<AnyObject> = msg_send![class!(NSWorkspace), sharedWorkspace];
        let address: Option<Retained<AnyObject>> = msg_send![class!(NSURL), URLWithString: &*NSString::from_str(url)];
        let Some(address) = address else { return };
        let app: Option<Retained<AnyObject>> = msg_send![&*ws, URLForApplicationToOpenURL: &*address];
        let id: Option<Retained<NSString>> = app.as_ref().and_then(|a| {
            let bundle: Option<Retained<AnyObject>> = msg_send![class!(NSBundle), bundleWithURL: &**a];
            bundle.and_then(|b| msg_send![&*b, bundleIdentifier])
        });
        if id.is_some_and(|i| i.to_string().starts_with("dev.valerie")) {
            let safari: Option<Retained<AnyObject>> = msg_send![&*ws, URLForApplicationWithBundleIdentifier: &*NSString::from_str("com.apple.Safari")];
            if let Some(safari) = safari {
                let list: Retained<AnyObject> = msg_send![class!(NSArray), arrayWithObject: &*address];
                let how: Retained<AnyObject> = msg_send![class!(NSWorkspaceOpenConfiguration), configuration];
                let none: *const AnyObject = std::ptr::null();
                let _: () = msg_send![&*ws, openURLs: &*list, withApplicationAtURL: &*safari, configuration: &*how, completionHandler: none];
                return;
            }
        }
        let _: bool = msg_send![&*ws, openURL: &*address];
    }
    #[cfg(not(target_os = "macos"))]
    crate::platform::open_external(url);
}

// ---------------------------------------------------------------- calls

#[derive(Default)]
struct Request {
    method: &'static str,
    url: String,
    /// The access token; empty for the calls that need none.
    access: String,
    headers: Vec<String>,
    /// A form for the token calls, sent on stdin with the rest.
    form: String,
    body: Option<Vec<u8>>,
}

pub struct Reply {
    /// 0: the connection broke before there was an answer.
    pub code: u16,
    pub body: Vec<u8>,
    /// Google's clock, in seconds since 1970; 0 if it didn't say.
    pub date: u64,
    location: String,
}

impl Reply {
    pub fn json(&self) -> Value {
        serde_json::from_slice(&self.body).unwrap_or(Value::Null)
    }

    fn reason(&self) -> String {
        self.json()["error"]["errors"][0]["reason"].as_str().unwrap_or_default().to_string()
    }
}

/// "Thu, 24 Dec 2026 10:00:00 GMT" → seconds since 1970.
fn http_date(s: &str) -> u64 {
    let p: Vec<&str> = s.split_whitespace().collect();
    let [_, day, month, year, time, ..] = p[..] else { return 0 };
    let Some(m) = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"].iter().position(|x| *x == month) else { return 0 };
    crate::other_chats::iso_secs(&format!("{year}-{:02}-{day:0>2}T{time}Z", m + 1))
}

/// What curl reads on stdin quotes values like C does.
fn quoted(s: &str) -> String {
    format!("\"{}\"", s.replace('\\', "\\\\").replace('"', "\\\"").replace(['\n', '\r'], ""))
}

/// A body on its way to curl, for you alone and deleted afterwards. It's what sync keeps in the settings folder, never a token.
struct Outbox(PathBuf);

impl Outbox {
    fn new(b: &[u8]) -> Result<Self> {
        let f = std::env::temp_dir().join(format!("valerie-upload-{}", crate::crypt::hex(&crate::crypt::random::<8>())));
        let mut o = std::fs::OpenOptions::new();
        o.write(true).create_new(true);
        #[cfg(unix)]
        std::os::unix::fs::OpenOptionsExt::mode(&mut o, 0o600);
        let out = Outbox(f);
        o.open(&out.0)?.write_all(b)?;
        Ok(out)
    }
}

impl Drop for Outbox {
    fn drop(&mut self) {
        let _ = std::fs::remove_file(&self.0);
    }
}

impl Request {
    fn send(&self) -> Result<Reply> {
        let mut lines = format!("url = {}\nrequest = {}\nheader = \"Expect:\"\n", quoted(&self.url), quoted(self.method));
        if !self.access.is_empty() {
            lines += &format!("header = {}\n", quoted(&format!("Authorization: Bearer {}", self.access)));
        }
        for h in &self.headers {
            lines += &format!("header = {}\n", quoted(h));
        }
        if !self.form.is_empty() {
            lines += &format!("data = {}\n", quoted(&self.form));
        }
        let outbox = self.body.as_deref().map(Outbox::new).transpose()?;
        if let Some(o) = &outbox {
            lines += &format!("data-binary = {}\n", quoted(&format!("@{}", o.0.display())));
        }
        let mut child = crate::platform::command("curl")
            .args(["-sS", "--connect-timeout", "20", "--max-time", "300", "-w", "\n%{http_code}\t%header{date}\t%header{location}", "-K", "-"])
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .spawn()
            .context("curl is needed for sync")?;
        child.stdin.take().context("curl stdin")?.write_all(lines.as_bytes())?;
        let out = child.wait_with_output()?;
        if !out.status.success() {
            // Its message can name the address of an upload, so only the number is kept.
            let exit = out.status.code().unwrap_or(-1);
            crate::log::line("sync", format!("a call to Google failed: curl exit {exit}"));
            // No such host or no connection: offline. Anything else broke on the way, and may have done its work.
            if [5, 6, 7].contains(&exit) {
                return Err(Problem::Offline.into());
            }
            return Ok(Reply { code: 0, body: vec![], date: 0, location: String::new() });
        }
        let cut = out.stdout.iter().rposition(|b| *b == b'\n').context("curl gave no status")?;
        let end = String::from_utf8_lossy(&out.stdout[cut + 1..]).into_owned();
        let mut end = end.split('\t');
        let code = end.next().and_then(|c| c.parse().ok()).unwrap_or(0);
        let date = http_date(end.next().unwrap_or_default());
        Ok(Reply { code, date, location: end.next().unwrap_or_default().trim().to_string(), body: out.stdout[..cut].to_vec() })
    }
}

/// Access tokens last an hour: kept in memory, by the sign-in that they came from.
static ACCESS: Mutex<Vec<(String, String, Instant)>> = Mutex::new(Vec::new());

/// The files in Valerie's hidden folder of one Google account.
pub struct Drive {
    site: Site,
    client: Client,
    refresh: String,
    /// The first wait before another try; each one after it is twice as long.
    pause: Duration,
}

/// How often a call is tried when Google is busy.
const TRIES: u32 = 6;

/// Google wants files over 5 MB in two steps.
const ONE_STEP: usize = 5_000_000;

impl Drive {
    pub fn new(site: Site, client: Client, sign_in: &SignIn, pause: Duration) -> Result<Drive> {
        if sign_in.client != client.id {
            return Err(Problem::SignedOut.into());
        }
        Ok(Drive { site, client, refresh: sign_in.refresh.clone(), pause })
    }

    /// The account that this computer is signed in to.
    pub fn open(config: &crate::config::SyncConfig) -> Result<Drive> {
        let client = client(config).context("sync through Google Drive needs a Google client ID (sync.google_client_id)")?;
        let s = stored().context("the Keychain didn't give Valerie its Google sign-in")?.ok_or(Problem::SignedOut)?;
        Drive::new(Site::default(), client, &s, Duration::from_secs(1))
    }

    fn access(&self) -> Result<String> {
        let mut all = ACCESS.lock().unwrap_or_else(|e| e.into_inner());
        all.retain(|(_, _, until)| Instant::now() < *until);
        if let Some((_, a, _)) = all.iter().find(|(r, ..)| *r == self.refresh) {
            return Ok(a.clone());
        }
        let r = ask_token(&self.site, &self.client, &[("grant_type", "refresh_token"), ("refresh_token", &self.refresh)])?;
        if let Some(a) = r["access_token"].as_str() {
            let life = r["expires_in"].as_u64().unwrap_or(3600).saturating_sub(120);
            all.push((self.refresh.clone(), a.into(), Instant::now() + Duration::from_secs(life)));
            return Ok(a.into());
        }
        let e = r["error"].as_str().unwrap_or_default();
        crate::log::line("sync", format!("Google gave no access: {e}"));
        // `invalid_grant` is a sign-in that was taken back or ran out. Anything else may pass.
        Err(if e == "invalid_grant" { Problem::SignedOut } else { Problem::Other(format!("Google didn't let Valerie in: {}", r["error_description"].as_str().unwrap_or("no reason given"))) }.into())
    }

    fn forget_access(&self) {
        ACCESS.lock().unwrap_or_else(|e| e.into_inner()).retain(|(r, ..)| *r != self.refresh);
    }

    /// One call, again after a wait when Google is busy. Every call here may safely happen twice: a new file has an ID that was
    /// given out for it alone. The codes in `fine` come back; any other is an error in words.
    fn call(&self, method: &'static str, url: &str, headers: &[String], body: Option<Vec<u8>>, fine: &[u16]) -> Result<Reply> {
        self.call_times(TRIES, method, url, headers, body, fine)
    }

    fn call_times(&self, tries: u32, method: &'static str, url: &str, headers: &[String], body: Option<Vec<u8>>, fine: &[u16]) -> Result<Reply> {
        let mut fresh = false;
        let mut r = Request { method, url: url.into(), headers: headers.to_vec(), body, ..Default::default() };
        let mut last = Problem::Offline;
        for n in 0..tries {
            if n > 0 {
                let jitter = u32::from(crate::crypt::random::<1>()[0]);
                let wait = self.pause * (1 << (n - 1));
                std::thread::sleep(wait + wait * jitter / 512);
            }
            r.access = self.access()?;
            let mut got = r.send()?;
            if got.code == 401 && !fresh {
                fresh = true;
                self.forget_access();
                r.access = self.access()?;
                got = r.send()?;
            }
            if fine.contains(&got.code) {
                return Ok(got);
            }
            let reason = got.reason();
            last = match (got.code, reason.as_str()) {
                (401, _) | (403, "insufficientPermissions" | "authError") => return Err(Problem::SignedOut.into()),
                (403, "storageQuotaExceeded") => return Err(Problem::Full.into()),
                (0, _) => Problem::Offline,
                (429, _) | (403, "userRateLimitExceeded" | "rateLimitExceeded") => Problem::Busy,
                (500..=599, _) => Problem::Other(format!("Google Drive had a problem ({}). Valerie tries again later", got.code)),
                _ => return Err(Problem::Other(format!("Google Drive refused a request ({}{}{reason})", got.code, if reason.is_empty() { "" } else { ", " })).into()),
            };
        }
        Err(last.into())
    }

    /// `n` IDs that no other file has or will have, and Google's clock.
    pub fn ids(&self, n: usize) -> Result<(Vec<String>, u64)> {
        let mut ids = Vec::new();
        let mut date = 0;
        while ids.len() < n {
            let r = self.call("GET", &format!("{}/drive/v3/files/generateIds?space=appDataFolder&count={}", self.site.api, (n - ids.len()).min(1000)), &[], None, &[200])?;
            let more: Vec<String> = r.json()["ids"].as_array().into_iter().flatten().filter_map(|i| i.as_str().map(str::to_string)).collect();
            if more.is_empty() {
                bail!(Problem::Other("Google Drive gave no IDs for new files".into()));
            }
            ids.extend(more);
            date = r.date;
        }
        Ok((ids, date))
    }

    /// False: a file with this ID is already there, or was.
    pub fn create(&self, id: &str, name: &str, bytes: &[u8]) -> Result<bool> {
        let about = json!({ "id": id, "name": name, "parents": ["appDataFolder"], "mimeType": "application/octet-stream" }).to_string();
        let up = format!("{}/upload/drive/v3/files?fields=id&uploadType=", self.site.api);
        if bytes.len() <= ONE_STEP {
            let edge = format!("valerie-{}", crate::crypt::hex(&crate::crypt::random::<16>()));
            let mut body = format!("--{edge}\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n{about}\r\n--{edge}\r\nContent-Type: application/octet-stream\r\n\r\n").into_bytes();
            body.extend_from_slice(bytes);
            body.extend_from_slice(format!("\r\n--{edge}--\r\n").as_bytes());
            let r = self.call("POST", &format!("{up}multipart"), &[format!("Content-Type: multipart/related; boundary={edge}")], Some(body), &[200, 201, 409])?;
            return Ok(r.code != 409);
        }
        let headers = ["Content-Type: application/json; charset=UTF-8".to_string(), format!("X-Upload-Content-Length: {}", bytes.len())];
        let mut last = Ok(false);
        for n in 0..3 {
            let start = self.call("POST", &format!("{up}resumable"), &headers, Some(about.clone().into_bytes()), &[200, 409])?;
            if start.code == 409 {
                // An earlier try got through after all, or somebody else has this ID.
                return Ok(n > 0);
            }
            if !start.location.starts_with(&self.site.api) {
                bail!(Problem::Other("Google Drive gave no address for a large file".into()));
            }
            // A broken upload begins again with an address of its own.
            match self.call_times(1, "PUT", &start.location, &["Content-Type: application/octet-stream".into()], Some(bytes.to_vec()), &[200, 201, 409]) {
                Ok(r) => return Ok(r.code != 409),
                Err(e) if e.downcast_ref::<Problem>().is_some_and(|p| matches!(p, Problem::SignedOut | Problem::Full)) => return Err(e),
                Err(e) => last = Err(e),
            }
        }
        last
    }

    /// None: no file with this ID.
    pub fn read(&self, id: &str) -> Result<Option<Vec<u8>>> {
        let r = self.call("GET", &format!("{}/drive/v3/files/{id}?alt=media", self.site.api), &[], None, &[200, 404])?;
        Ok((r.code == 200).then_some(r.body))
    }

    pub fn exists(&self, id: &str) -> Result<bool> {
        Ok(self.call("GET", &format!("{}/drive/v3/files/{id}?fields=id", self.site.api), &[], None, &[200, 404])?.code == 200)
    }

    /// Two tries: what's left is swept up later, and a sync that failed shouldn't take twice as long.
    pub fn delete(&self, id: &str) -> Result<()> {
        self.call_times(2, "DELETE", &format!("{}/drive/v3/files/{id}", self.site.api), &[], None, &[200, 204, 404]).map(|_| ())
    }

    /// Every file whose name starts with `name`, as (ID, name, seconds since 1970 when it was made).
    pub fn list(&self, name: &str) -> Result<Vec<(String, String, u64)>> {
        let (mut all, mut page) = (Vec::new(), String::new());
        loop {
            let mut u = url::Url::parse(&format!("{}/drive/v3/files", self.site.api))?;
            u.query_pairs_mut().extend_pairs([("spaces", "appDataFolder"), ("pageSize", "1000"), ("fields", "nextPageToken,incompleteSearch,files(id,name,createdTime)")]);
            if !name.is_empty() {
                u.query_pairs_mut().append_pair("q", &format!("name contains '{name}'"));
            }
            if !page.is_empty() {
                u.query_pairs_mut().append_pair("pageToken", &page);
            }
            let r = self.call("GET", u.as_str(), &[], None, &[200])?.json();
            // Half a list looks like files that are gone.
            let Some(files) = r["files"].as_array().filter(|_| r["incompleteSearch"] != true) else { bail!(Problem::Other("Google Drive didn't list all its files. Valerie tries again later".into())) };
            for f in files {
                let (Some(id), Some(n)) = (f["id"].as_str(), f["name"].as_str()) else { continue };
                if n.starts_with(name) {
                    all.push((id.into(), n.into(), crate::other_chats::iso_secs(f["createdTime"].as_str().unwrap_or_default())));
                }
            }
            match r["nextPageToken"].as_str().filter(|p| !p.is_empty()) {
                Some(p) => page = p.into(),
                None => return Ok(all),
            }
        }
    }

    /// Tells sign-ins apart without saying anything about them.
    pub fn key(&self) -> String {
        crate::crypt::hex(&<sha2::Sha256 as sha2::Digest>::digest(self.refresh.as_bytes())[..8])
    }

    pub fn wait_a_little(&self) {
        std::thread::sleep(self.pause * 2);
    }
}
