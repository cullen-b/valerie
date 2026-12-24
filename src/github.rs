//! GitHub sign-in and the private sync repo. Uses the GitHub CLI's sign-in when it's installed, or GitHub's device
//! flow with Valerie's own GitHub app (`sync.github_client_id`). Talks to the API with curl, so there's no HTTP library to ship.
use anyhow::{bail, Context, Result};
use serde_json::{json, Value};
use std::io::{BufRead, BufReader, Write};
use std::process::Stdio;
use std::sync::atomic::{AtomicU64, Ordering};

const KEYCHAIN: &str = "Valerie GitHub";

/// Progress of "Set Up Sync", shown to the user as it happens.
#[derive(Debug, Clone)]
pub enum Step {
    /// Enter this code on GitHub's device page to finish signing in.
    Code { code: String, url: String },
    Done { login: String, repo: String },
    Failed(String),
    /// A newer sign-in took over: nothing to show.
    Replaced,
}

// Opened from the Dock, Valerie's PATH has no Homebrew folders: look where Homebrew and friends put `gh` too.
fn gh(args: &[&str]) -> Option<String> {
    let o = crate::platform::command("gh").env("PATH", crate::ai::search_path()).args(args).output().ok()?;
    o.status.success().then(|| String::from_utf8_lossy(&o.stdout).trim().to_string()).filter(|s| !s.is_empty())
}

fn token_file() -> std::path::PathBuf {
    crate::config::data_dir().join("github-token")
}

/// Keep Valerie's own GitHub token in the Keychain (a private file where there's no Keychain support yet).
fn store_token(t: &str) -> Result<()> {
    *REMEMBERED.lock().unwrap_or_else(|e| e.into_inner()) = Some(t.to_string());
    if crate::passwords::keychain::save(KEYCHAIN, "token", "Valerie GitHub sync", t).is_ok() {
        return Ok(());
    }
    let path = token_file();
    std::fs::create_dir_all(path.parent().context("data dir")?)?;
    std::fs::write(&path, t)?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o600))?;
    }
    Ok(())
}

/// Valerie's own token once it's been read or stored this launch, so the Keychain is asked for it once, not on every sync.
static REMEMBERED: std::sync::Mutex<Option<String>> = std::sync::Mutex::new(None);

fn stored_token() -> Option<String> {
    let mut remembered = REMEMBERED.lock().unwrap_or_else(|e| e.into_inner());
    if remembered.is_none() {
        *remembered = crate::passwords::keychain::get(KEYCHAIN, "token").ok().flatten();
    }
    remembered.clone()
}

/// A token for GitHub: one Valerie stored after its own sign-in, else the GitHub CLI's.
pub fn token() -> Option<String> {
    stored_token()
        .or_else(|| std::fs::read_to_string(token_file()).ok().map(|s| s.trim().to_string()).filter(|s| !s.is_empty()))
        .or_else(|| gh(&["auth", "token"]))
}

/// Call the GitHub API. The token goes to curl on stdin, so it never shows up in the process list.
pub fn api(token: &str, method: &str, path: &str, body: Option<&Value>) -> Result<(u16, Value)> {
    let mut c = crate::platform::command("curl");
    c.args(["-sS", "-X", method, "-H", "@-", "-H", "Accept: application/vnd.github+json", "-H", "X-GitHub-Api-Version: 2022-11-28"]);
    c.args(["-w", "\n%{http_code}"]);
    if let Some(b) = body {
        c.args(["-H", "Content-Type: application/json", "-d", &b.to_string()]);
    }
    c.arg(format!("https://api.github.com{path}"));
    let mut child = c.stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::piped()).spawn().context("curl is needed for sync")?;
    child.stdin.take().context("curl stdin")?.write_all(format!("Authorization: Bearer {token}\n").as_bytes())?;
    let out = child.wait_with_output()?;
    let text = String::from_utf8_lossy(&out.stdout);
    let (body, code) = text.rsplit_once('\n').unwrap_or(("", &text));
    Ok((code.trim().parse().unwrap_or(0), serde_json::from_str(body).unwrap_or(Value::Null)))
}

/// The form goes to curl on stdin: a device code in the process list could be used to pick up the sign-in.
fn post_form(url: &str, form: &[(&str, &str)]) -> Result<Value> {
    let body = url::form_urlencoded::Serializer::new(String::new()).extend_pairs(form).finish();
    let mut c = crate::platform::command("curl");
    c.args(["-sS", "--max-time", "30", "-X", "POST", "-H", "Accept: application/json", "--data", "@-", url]);
    let mut child = c.stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::piped()).spawn().context("curl is needed for sync")?;
    child.stdin.take().context("curl stdin")?.write_all(body.as_bytes())?;
    Ok(serde_json::from_slice(&child.wait_with_output()?.stdout).unwrap_or(Value::Null))
}

/// Another sign-in started while this one waited, so this one's code no longer matters.
#[derive(Debug)]
struct Replaced;

impl std::fmt::Display for Replaced {
    fn fmt(&self, f: &mut std::fmt::Formatter) -> std::fmt::Result {
        f.write_str("you started another GitHub sign-in; use its code")
    }
}

impl std::error::Error for Replaced {}

/// Counts sign-ins, so only the newest one keeps waiting.
static SIGN_INS: AtomicU64 = AtomicU64::new(0);

/// GitHub's device flow: show a code, wait while the user approves Valerie in the browser.
fn device_flow(site: &str, client_id: &str, notify: &dyn Fn(Step)) -> Result<String> {
    let mine = SIGN_INS.fetch_add(1, Ordering::SeqCst) + 1;
    let start = post_form(&format!("{site}/login/device/code"), &[("client_id", client_id), ("scope", "repo")])?;
    if start.is_null() {
        bail!("couldn't reach GitHub; check your connection and try again");
    }
    let (Some(device), Some(code)) = (start["device_code"].as_str(), start["user_code"].as_str()) else {
        bail!("GitHub didn't start the sign-in: {}", start["error_description"].as_str().unwrap_or("check sync.github_client_id"));
    };
    notify(Step::Code { code: code.to_string(), url: start["verification_uri"].as_str().unwrap_or("https://github.com/login/device").to_string() });
    let mut wait = start["interval"].as_u64().unwrap_or(5);
    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(start["expires_in"].as_u64().unwrap_or(900));
    while std::time::Instant::now() < deadline {
        std::thread::sleep(std::time::Duration::from_secs(wait));
        if SIGN_INS.load(Ordering::SeqCst) != mine {
            return Err(Replaced.into());
        }
        let r = post_form(
            &format!("{site}/login/oauth/access_token"),
            &[("client_id", client_id), ("device_code", device), ("grant_type", "urn:ietf:params:oauth:grant-type:device_code")],
        )?;
        if let Some(t) = r["access_token"].as_str() {
            return Ok(t.to_string());
        }
        match r["error"].as_str() {
            // No answer at all is a lost connection: the code still works, so keep asking.
            Some("authorization_pending") | None => {}
            Some("slow_down") => wait += 5,
            Some("access_denied") => bail!("the sign-in was canceled on GitHub"),
            Some("expired_token") => break,
            Some(e) => bail!("GitHub sign-in failed: {}", r["error_description"].as_str().unwrap_or(e)),
        }
    }
    bail!("the GitHub code expired; try again")
}

/// `gh auth login` in the background: pass its one-time code to the user, wait for them to approve it.
fn gh_login(notify: &dyn Fn(Step)) -> Result<String> {
    let mut child = crate::platform::command("gh")
        .env("PATH", crate::ai::search_path())
        .args(["auth", "login", "--web", "--hostname", "github.com", "--git-protocol", "https", "--scopes", "repo"])
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()?;
    if let Some(mut stdin) = child.stdin.take() {
        let _ = stdin.write_all(b"\n");
    }
    if let Some(err) = child.stderr.take() {
        for line in BufReader::new(err).lines().map_while(Result::ok) {
            if let Some(code) = line.split("one-time code:").nth(1) {
                notify(Step::Code { code: code.trim().to_string(), url: "https://github.com/login/device".into() });
            }
        }
    }
    if !child.wait()?.success() {
        bail!("GitHub CLI sign-in didn't finish");
    }
    gh(&["auth", "token"]).context("the GitHub CLI signed in but gave no token")
}

/// Sign in to GitHub by whatever means is available, without asking for anything but approval in the browser.
pub fn sign_in(client_id: &str, notify: &dyn Fn(Step)) -> Result<String> {
    if let Some(t) = token().filter(|t| matches!(api(t, "GET", "/user", None), Ok((200, _)))) {
        return Ok(t);
    }
    if !client_id.is_empty() {
        let t = device_flow("https://github.com", client_id, notify)?;
        store_token(&t)?;
        return Ok(t);
    }
    if gh(&["--version"]).is_some() {
        return gh_login(notify);
    }
    bail!("install the GitHub CLI (brew install gh, or https://cli.github.com) or set sync.github_client_id, then try again")
}

/// Find or create the user's private sync repo. Returns (login, clone URL).
pub fn ensure_repo(token: &str, name: &str) -> Result<(String, String)> {
    let (code, user) = api(token, "GET", "/user", None)?;
    let Some(login) = user["login"].as_str().filter(|_| code == 200) else { bail!("GitHub didn't accept the sign-in (HTTP {code})") };
    let (code, _) = api(token, "GET", &format!("/repos/{login}/{name}"), None)?;
    if code == 404 {
        let body = json!({ "name": name, "private": true, "description": "Valerie browser: settings, plugins and tabs, synced between machines" });
        let (code, r) = api(token, "POST", "/user/repos", Some(&body))?;
        if code != 201 {
            bail!("couldn't create the {name} repo: {}", r["message"].as_str().unwrap_or("unknown error"));
        }
    } else if code != 200 {
        bail!("couldn't look up the {name} repo (HTTP {code})");
    }
    Ok((login.to_string(), format!("https://github.com/{login}/{name}.git")))
}

/// The whole "Set Up Sync": sign in, find or create the repo, and (with `repo_key`) give this machine its own key
/// for that repo alone, after which Valerie keeps no GitHub sign-in of its own.
pub fn set_up(client_id: &str, repo_name: &str, repo_key: bool, device: &str, notify: &dyn Fn(Step)) -> Step {
    // Before asking anyone to sign in for something that can't work yet.
    if !crate::platform::command("git").arg("--version").env("PATH", crate::ai::search_path()).output().is_ok_and(|o| o.status.success()) {
        return Step::Failed("Sync uses Git, which isn't on this computer yet. Install it from git-scm.com/downloads, then try again.".into());
    }
    let done = sign_in(client_id, notify).and_then(|t| {
        let (login, repo) = ensure_repo(&t, repo_name)?;
        // Without ssh-keygen (or if GitHub says no) sync carries on with the sign-in, as before.
        if repo_key && add_repo_key(&t, &repo, device).is_ok() {
            forget_token();
        }
        Ok((login, repo))
    });
    match done {
        Ok((login, repo)) => Step::Done { login, repo },
        Err(e) if e.is::<Replaced>() => Step::Replaced,
        Err(e) => Step::Failed(format!("{e:#}")),
    }
}

// ---------------------------------------------------------------- this machine's key for the sync repo
// A GitHub deploy key: an SSH key that can read and write one repo and nothing else, one per machine (each shows in
// the repo's Settings › Deploy keys, so a lost machine can be cut off there).

pub fn repo_key_path() -> std::path::PathBuf {
    crate::config::data_dir().join("sync-repo-key")
}

/// GitHub's published SSH host keys (api.github.com/meta), pinned so sync never talks to an impostor.
const GITHUB_HOST_KEYS: &[&str] = &[
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl",
    "ecdsa-sha2-nistp256 AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBEmKSENjQEezOmxkZMy7opKgwFB9nkt5YRrYMjNuG5N87uRgg6CLrbo5wAdT/y6v0mKV0U2w0WZ2YB/++Tpockg=",
    "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABgQCj7ndNxQowgcQnjshcLrqPEiiphnt+VTTvDP6mHBL9j1aNUkY4Ue1gvwnGLVlOhGeYrnZaMgRK6+PKCUXaDbC7qtbW8gIkhL7aGCsOr/C56SJMy/BCZfxd1nWzAOxSDPgVsmerOBYfNqltV9/hWCqBywINIR+5dIg6JTJ72pcEpEjcYgXkE2YEFXV1JHnsKgbLWNlhScqb2UmyRkQyytRLtL+38TGxkxCflmO+5Z8CSSNY7GidjMIZ7Q4zMjA2n1nGrlTDkzwDCsw+wqFPGQA179cnfGWOWRVruj16z6XyvxvjJwbz0wQZ75XK5tKSb7FNyeIEs4TT4jk+S4dhPeAUC5y+bDYirYgM4GC7uEnztnZyaVWQ7B381AK4Qdrwt51ZqExKbQpTUNn+EjqoTwvqNj4kqx5QUCI0ThS/YkOxJCXmPUWZbhjpCg56i+2aB6CmK2JGhn57K5mj0MNdBXA4/WnwH6XoPWJzK5Nyu2zB3nAZp+S5hpQs+p1vN1/wsjk=",
];

/// "https://github.com/me/valerie-sync.git" → ("me", "valerie-sync").
pub fn owner_repo(url: &str) -> Option<(String, String)> {
    let rest = url.strip_prefix("https://github.com/")?.trim_end_matches('/').trim_end_matches(".git");
    let (o, r) = rest.split_once('/')?;
    (!o.is_empty() && !r.is_empty() && !r.contains('/')).then(|| (o.to_string(), r.to_string()))
}

/// The address git uses with this machine's repo key: SSH over port 443, which works on networks that block 22.
pub fn ssh_url(url: &str) -> Option<String> {
    owner_repo(url).map(|(o, r)| format!("ssh://git@ssh.github.com:443/{o}/{r}.git"))
}

/// How git should run ssh for the sync repo: only this key, only GitHub's real host keys, never a prompt.
pub fn ssh_command() -> Option<String> {
    let key = repo_key_path();
    if !key.exists() {
        return None;
    }
    let hosts = crate::config::data_dir().join("github-host-keys");
    let lines: String = GITHUB_HOST_KEYS.iter().map(|k| format!("[ssh.github.com]:443 {k}\ngithub.com {k}\n")).collect();
    if std::fs::read_to_string(&hosts).ok().as_deref() != Some(lines.as_str()) {
        std::fs::write(&hosts, &lines).ok()?;
    }
    let q = |s: &str| format!("'{}'", s.replace('\'', "'\\''"));
    // ssh splits UserKnownHostsFile at spaces ("Application Support"), so the path is double-quoted inside the option.
    Some(format!(
        "ssh -i {} -o IdentitiesOnly=yes -o IdentityAgent=none -o {} -o StrictHostKeyChecking=yes -o BatchMode=yes",
        q(&key.to_string_lossy()),
        q(&format!("UserKnownHostsFile=\"{}\"", hosts.to_string_lossy()))
    ))
}

/// Make this machine's key (once) and add it to the repo with write access.
pub fn add_repo_key(token: &str, repo: &str, device: &str) -> Result<()> {
    let (owner, name) = owner_repo(repo).context("the sync repo isn't on github.com")?;
    let key = repo_key_path();
    if !key.exists() {
        std::fs::create_dir_all(key.parent().context("data dir")?)?;
        let out = crate::platform::command("ssh-keygen")
            .args(["-q", "-t", "ed25519", "-N", "", "-C", &format!("Valerie on {device}"), "-f"])
            .arg(&key)
            .output()
            .context("ssh-keygen isn't installed")?;
        if !out.status.success() {
            bail!("couldn't make a key: {}", String::from_utf8_lossy(&out.stderr).trim());
        }
    }
    let public = std::fs::read_to_string(key.with_extension("pub")).context("the key's public half is missing")?;
    let public = public.split_whitespace().take(2).collect::<Vec<_>>().join(" ");
    let (code, list) = api(token, "GET", &format!("/repos/{owner}/{name}/keys"), None)?;
    if code == 200 && list.as_array().into_iter().flatten().any(|k| k["key"].as_str() == Some(public.as_str()) && k["read_only"] == false) {
        return Ok(());
    }
    let body = json!({ "title": format!("Valerie on {device}"), "key": public, "read_only": false });
    let (code, r) = api(token, "POST", &format!("/repos/{owner}/{name}/keys"), Some(&body))?;
    if code != 201 {
        bail!("couldn't give this machine a key for {name}: {}", r["message"].as_str().unwrap_or("unknown error"));
    }
    Ok(())
}

/// Drop the GitHub sign-in Valerie stored itself (the GitHub CLI keeps its own, which is the CLI's business).
pub fn forget_token() {
    *REMEMBERED.lock().unwrap_or_else(|e| e.into_inner()) = None;
    let _ = crate::passwords::keychain::delete(KEYCHAIN, "token");
    let _ = std::fs::remove_file(token_file());
}


#[cfg(test)]
mod tests {
    /// Real GitHub: a repo key reaches the sync repo (VALERIE_TEST_SYNC_REPO) and can't push anywhere else; the key
    /// is removed afterwards. `VALERIE_TEST_SYNC_REPO=https://github.com/you/valerie-sync.git cargo test -- --ignored repo_key`
    #[test]
    #[ignore]
    fn repo_key_reaches_only_the_sync_repo() {
        let _g = crate::config::TEST_DIRS.lock().unwrap_or_else(|e| e.into_inner());
        let data = std::env::temp_dir().join(format!("valerie-key-test-{}", crate::crypt::hex(&crate::crypt::random::<4>())));
        std::env::set_var("VALERIE_DATA_DIR", &data);
        let repo = std::env::var("VALERIE_TEST_SYNC_REPO").expect("VALERIE_TEST_SYNC_REPO");
        let token = super::gh(&["auth", "token"]).expect("gh auth token");
        super::add_repo_key(&token, &repo, "key test").unwrap();
        let ssh = super::ssh_command().unwrap();
        let git = |args: &[&str]| std::process::Command::new("git").env("GIT_SSH_COMMAND", &ssh).env("GIT_TERMINAL_PROMPT", "0").args(args).output().unwrap();
        let url = super::ssh_url(&repo).unwrap();
        let reach = git(&["ls-remote", "--heads", &url]);
        let work = data.join("work");
        std::fs::create_dir_all(&work).unwrap();
        let w = work.to_string_lossy().to_string();
        let local = |args: &[&str]| git(&[&["-C", &w][..], args].concat());
        local(&["init", "-q"]);
        local(&["-c", "user.name=t", "-c", "user.email=t@t", "commit", "-q", "--allow-empty", "-m", "key test"]);
        let push = local(&["push", "-q", &url, "HEAD:refs/heads/valerie-key-test"]);
        let delete = local(&["push", "-q", &url, ":refs/heads/valerie-key-test"]);
        let elsewhere = local(&["push", "-q", "--dry-run", "ssh://git@ssh.github.com:443/cullen-b/valerie.git", "HEAD:refs/heads/valerie-key-test"]);
        // Remove the test key from the repo whatever happened.
        let public = std::fs::read_to_string(super::repo_key_path().with_extension("pub")).unwrap();
        let public = public.split_whitespace().take(2).collect::<Vec<_>>().join(" ");
        let (o, r) = super::owner_repo(&repo).unwrap();
        let (_, keys) = super::api(&token, "GET", &format!("/repos/{o}/{r}/keys"), None).unwrap();
        for k in keys.as_array().into_iter().flatten().filter(|k| k["key"].as_str() == Some(public.as_str())) {
            let (code, _) = super::api(&token, "DELETE", &format!("/repos/{o}/{r}/keys/{}", k["id"]), None).unwrap();
            eprintln!("removed the test key: HTTP {code}");
        }
        std::env::remove_var("VALERIE_DATA_DIR");
        let _ = std::fs::remove_dir_all(&data);
        assert!(reach.status.success(), "couldn't reach the sync repo: {}", String::from_utf8_lossy(&reach.stderr));
        assert!(push.status.success() && delete.status.success(), "couldn't push: {}{}", String::from_utf8_lossy(&push.stderr), String::from_utf8_lossy(&delete.stderr));
        assert!(!elsewhere.status.success(), "the repo key could push to another repo");
        eprintln!("refused elsewhere: {}", String::from_utf8_lossy(&elsewhere.stderr).trim());
    }
}

#[cfg(test)]
mod sign_in_tests {
    use super::*;

    /// A pretend GitHub that gives these answers in order ("" hangs up without one), and what it was asked.
    fn github(answers: &'static [&'static str]) -> (String, std::thread::JoinHandle<Vec<String>>) {
        use std::io::Read;
        let l = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let site = format!("http://{}", l.local_addr().unwrap());
        let asked = std::thread::spawn(move || {
            answers.iter().map(|a| {
                let (mut s, _) = l.accept().unwrap();
                let mut got = String::new();
                let mut buf = [0; 2048];
                loop {
                    let n = s.read(&mut buf).unwrap();
                    got.push_str(&String::from_utf8_lossy(&buf[..n]));
                    if n == 0 || got.split_once("\r\n\r\n").is_some_and(|(_, body)| body.starts_with("client_id=") && (body.contains("scope=") || body.contains("grant_type=urn"))) {
                        break;
                    }
                }
                if !a.is_empty() {
                    write!(s, "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{a}", a.len()).unwrap();
                }
                got
            }).collect()
        });
        (site, asked)
    }

    const START: &str = r#"{"device_code":"dev1","user_code":"ABCD-1234","verification_uri":"https://github.com/login/device","expires_in":60,"interval":0}"#;
    // SIGN_INS is shared, so these can't run side by side.
    static ONE: std::sync::Mutex<()> = std::sync::Mutex::new(());

    #[test]
    fn waits_for_approval_through_a_lost_connection() {
        let _g = ONE.lock().unwrap_or_else(|e| e.into_inner());
        let (site, asked) = github(&[START, r#"{"error":"authorization_pending"}"#, "", r#"{"access_token":"gho_test"}"#]);
        let shown = std::cell::RefCell::new(vec![]);
        let t = device_flow(&site, "id1", &|s| shown.borrow_mut().push(format!("{s:?}"))).unwrap();
        assert_eq!(t, "gho_test");
        assert!(shown.borrow().len() == 1 && shown.borrow()[0].contains("ABCD-1234"));
        let asked = asked.join().unwrap();
        assert!(asked[0].contains("client_id=id1&scope=repo"), "{}", asked[0]);
        assert!(asked[3].contains("device_code=dev1"), "{}", asked[3]);
    }

    #[test]
    fn says_why_it_ended() {
        let _g = ONE.lock().unwrap_or_else(|e| e.into_inner());
        let end = |answers| device_flow(&github(answers).0, "id1", &|_| {}).unwrap_err();
        assert!(end(&[START, r#"{"error":"access_denied"}"#]).to_string().contains("canceled"));
        assert!(end(&[START, r#"{"error":"expired_token"}"#]).to_string().contains("expired"));
        assert!(end(&[""]).to_string().contains("couldn't reach GitHub"));
        // A second sign-in begins while the first waits.
        let e = device_flow(&github(&[START]).0, "id1", &|_| { SIGN_INS.fetch_add(1, Ordering::SeqCst); }).unwrap_err();
        assert!(e.is::<Replaced>());
    }

    /// The real GitHub gives out a code for the client ID that ships; nobody approves it.
    #[test]
    #[ignore]
    fn github_knows_valerie() {
        let id = crate::config::Config::defaults().sync.github_client_id;
        let r = post_form("https://github.com/login/device/code", &[("client_id", &id), ("scope", "repo")]).unwrap();
        assert!(r["user_code"].is_string(), "{r}");
    }
}

#[cfg(test)]
mod ssh_tests {
    /// macOS keeps the data folder in "Application Support": ssh must still trust GitHub with the pinned host keys
    /// from there (the host key is checked before any login, so an empty key file is enough). Offline, it can't fail.
    #[test]
    fn host_keys_path_with_a_space() {
        let _g = crate::config::TEST_DIRS.lock().unwrap_or_else(|e| e.into_inner());
        let data = std::env::temp_dir().join(format!("valerie ssh test {}", crate::crypt::hex(&crate::crypt::random::<4>())));
        std::fs::create_dir_all(&data).unwrap();
        std::env::set_var("VALERIE_DATA_DIR", &data);
        std::fs::write(super::repo_key_path(), "").unwrap();
        let ssh = super::ssh_command().unwrap();
        let out = std::process::Command::new("sh").arg("-c").arg(format!("{ssh} -p 443 git@ssh.github.com")).output().unwrap();
        std::env::remove_var("VALERIE_DATA_DIR");
        let _ = std::fs::remove_dir_all(&data);
        let err = String::from_utf8_lossy(&out.stderr);
        assert!(!err.contains("Host key verification failed"), "ssh didn't find the pinned host keys: {err}");
    }
}

#[cfg(test)]
mod path_tests {
    /// Opened from the Dock, Valerie's PATH is only the system folders; `gh` from Homebrew is still found.
    #[test]
    fn finds_gh_without_homebrew_on_path() {
        if !["/opt/homebrew/bin/gh", "/usr/local/bin/gh"].iter().any(|p| std::path::Path::new(p).exists()) {
            return;
        }
        let _g = crate::config::TEST_DIRS.lock().unwrap_or_else(|e| e.into_inner());
        let old = std::env::var_os("PATH");
        std::env::set_var("PATH", "/usr/bin:/bin:/usr/sbin:/sbin");
        let found = super::gh(&["--version"]);
        if let Some(p) = old {
            std::env::set_var("PATH", p);
        }
        assert!(found.is_some_and(|v| v.starts_with("gh version")));
    }
}
