//! Agents on your other computers (`valerie remote add <ssh host>`): each one gets a token of its own and an SSH tunnel
//! that Valerie keeps up, so programs there reach this browser at 127.0.0.1 there. Nothing here listens beyond loopback.
//!
//! What a machine that was broken into could do: everything that the programs you allowed there may do, with your logins,
//! under any program's name, since names are only labels. It can't pass for a program on this computer, read files, run
//! commands or change settings here (`fit`), or reach servers on this computer (`out_of_reach`). Removing it cuts it off.
use anyhow::{bail, Context, Result};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::collections::BTreeMap;
use std::io::Write;
use std::path::PathBuf;
use std::process::Stdio;
use std::sync::atomic::{AtomicU16, AtomicU32, Ordering};
use std::sync::{Arc, Condvar, Mutex};
use std::time::{Duration, Instant};

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
struct Remote {
    /// What the machine is called here: the ssh host without the user.
    name: String,
    /// What ssh is given.
    host: String,
    /// The port on that machine that leads here.
    port: u16,
    /// Sha-256 of its token; the token itself is only on that machine.
    token_hash: String,
    added: u64,
}

/// Not 7777: a Valerie on that machine has that one.
const FIRST_PORT: u16 = 7787;

fn path() -> PathBuf {
    crate::config::data_dir().join("remotes.json")
}

fn load() -> Vec<Remote> {
    std::fs::read_to_string(path()).ok().and_then(|t| serde_json::from_str(&t).ok()).unwrap_or_default()
}

fn save(all: &[Remote]) -> Result<()> {
    let tmp = path().with_extension("tmp");
    std::fs::create_dir_all(crate::config::data_dir())?;
    std::fs::write(&tmp, serde_json::to_string_pretty(all)?)?;
    #[cfg(unix)]
    std::fs::set_permissions(&tmp, std::os::unix::fs::PermissionsExt::from_mode(0o600))?;
    std::fs::rename(&tmp, path())?;
    Ok(())
}

fn hash(token: &str) -> String {
    use sha2::Digest;
    sha2::Sha256::digest(token.as_bytes()).iter().map(|b| format!("{b:02x}")).collect()
}

/// The machine whose token this is. The file is read each time, so a removed machine is out at once.
pub fn machine_of(token: &str) -> Option<String> {
    let h = hash(token);
    load().into_iter().find(|r| !token.is_empty() && crate::mcp::same_secret(&r.token_hash, &h)).map(|r| r.name)
}

// ---------------------------------------------------------------- what a program elsewhere may use

/// Tools for programs on other machines: reading the web and driving pages. Everything else (files, terminals, settings,
/// chats, history, logs, Valerie's own windows) stays with this computer.
const TOOLS: &[&str] = &[
    "web_search", "fetch_page", "check_page", "map_site", "crawl", "extract", "read_page", "snapshot", "screenshot", "click", "type",
    "hover", "drag", "press_key", "scroll", "wait_for", "wait_for_tab", "open_tab", "close_tab", "activate_tab", "navigate", "history",
    "eval_js", "run_script", "list_tabs", "list_spaces", "read_console", "read_network", "mock_network", "page_tools",
    "use_page_tool", "ask_user",
];

pub fn offered(tool: &str) -> bool {
    TOOLS.contains(&tool)
}

/// Whether a program on another machine may make this call at all, whatever you allowed it.
pub fn fit(tool: &str, args: &Value) -> Result<(), String> {
    if !offered(tool) {
        return Err(format!("{tool} only works for programs on the user's own computer; from here you can read the web and use pages"));
    }
    if let Some(k) = ["save_to", "path", "paths", "file", "files", "folder"].iter().find(|k| !args[**k].is_null()) {
        return Err(format!("{k} names a file on the user's computer, which programs on other machines can't use; leave it out"));
    }
    let one = args["url"].as_str().into_iter();
    let many = args["urls"].as_array().into_iter().flatten().filter_map(Value::as_str);
    match one.chain(many).find_map(|u| out_of_reach(u).or_else(|| leads_here(u))) {
        Some(why) => Err(why),
        None => Ok(()),
    }
}

/// Why a web address is off limits after all: its name leads to this computer, as localtest.me does. Looks the name up, so
/// never on the main thread. A name that can't be looked up leads nowhere.
pub fn leads_here(address: &str) -> Option<String> {
    use std::net::ToSocketAddrs;
    let a = address.trim();
    let u = url::Url::parse(&if a.contains("://") { a.to_string() } else { format!("https://{a}") }).ok()?;
    let found = (u.host_str()?.trim_matches(['[', ']']), u.port_or_known_default().unwrap_or(443)).to_socket_addrs().ok()?;
    found.into_iter().any(|s| this_computer(s.ip())).then(|| NOT_YOURS.to_string())
}

const NOT_YOURS: &str = "that address is the user's own computer, not yours: serve the page on an address that their computer can reach (its name on your network, say)";

fn this_computer(ip: std::net::IpAddr) -> bool {
    match ip.to_canonical() {
        std::net::IpAddr::V4(ip) => ip.is_loopback() || ip.is_unspecified() || ip.is_link_local(),
        std::net::IpAddr::V6(ip) => ip.is_loopback() || ip.is_unspecified(),
    }
}

/// Why an address is off limits to other machines: only websites are theirs, not files, Valerie's own pages or servers on
/// this computer.
pub fn out_of_reach(address: &str) -> Option<String> {
    let a = address.trim();
    let no = || Some(format!("{a} isn't a website, and programs on other machines can only open those"));
    let bare = a.split_once(':').map_or(a, |(host, _)| host);
    let full = if a.starts_with("http://") || a.starts_with("https://") {
        a.to_string()
    } else if !a.contains("://") && !a.starts_with(['/', '~', '.', '\\']) && (bare.contains('.') || bare == "localhost") {
        format!("https://{a}")
    } else {
        return no();
    };
    let Ok(u) = url::Url::parse(&full) else { return no() };
    let here = match u.host() {
        Some(url::Host::Domain(d)) => {
            let d = d.trim_end_matches('.');
            d == "localhost" || d.ends_with(".localhost")
        }
        Some(url::Host::Ipv4(ip)) => this_computer(ip.into()),
        Some(url::Host::Ipv6(ip)) => this_computer(ip.into()),
        None => return no(),
    };
    here.then(|| NOT_YOURS.to_string())
}

// ---------------------------------------------------------------- the tunnel

fn ssh_args(host: &str, port: u16, here: u16) -> Vec<String> {
    let mut a: Vec<String> = ["-T", "-a", "-x"].map(String::from).to_vec();
    // No question can be answered here, and a shared connection would outlive the tunnel.
    for o in ["BatchMode=yes", "ExitOnForwardFailure=yes", "ServerAliveInterval=30", "ServerAliveCountMax=3", "ConnectTimeout=15", "ControlMaster=no", "ControlPath=none"] {
        a.extend(["-o".into(), o.into()]);
    }
    a.extend(["-R".into(), format!("127.0.0.1:{port}:127.0.0.1:{here}"), "--".into(), host.into()]);
    // Ends when this end of the pipe closes, so a Valerie that crashes leaves no tunnel behind.
    a.push("cat >/dev/null".into());
    a
}

#[derive(Default)]
struct Tunnel {
    pid: AtomicU32,
    /// "" = up, else what's wrong.
    state: Mutex<String>,
    ended: Mutex<bool>,
    wake: Condvar,
}

impl Tunnel {
    fn end(&self) {
        *self.ended.lock().unwrap_or_else(|e| e.into_inner()) = true;
        self.wake.notify_all();
        let pid = self.pid.swap(0, Ordering::Relaxed);
        if pid != 0 {
            crate::platform::stop_process(pid as i32);
        }
    }

    /// Wait, unless it's ended first (true).
    fn rest(&self, secs: u64) -> bool {
        let ended = self.ended.lock().unwrap_or_else(|e| e.into_inner());
        *self.wake.wait_timeout_while(ended, Duration::from_secs(secs), |e| !*e).unwrap_or_else(|e| e.into_inner()).0
    }
}

static TUNNELS: Mutex<BTreeMap<String, Arc<Tunnel>>> = Mutex::new(BTreeMap::new());
static PORT: AtomicU16 = AtomicU16::new(0);

/// How long to wait before trying again: 5 seconds, then twice as long each time, up to 5 minutes.
fn next_wait(before: u64, lasted: Duration) -> u64 {
    if lasted > Duration::from_secs(60) || before == 0 { 5 } else { (before * 2).min(300) }
}

/// Have a tunnel up for every machine on the list and none for the others, and forget the programs of machines that are
/// gone. At launch and whenever the list changes.
pub fn keep_up(here: u16) {
    PORT.store(here, Ordering::Relaxed);
    let all = load();
    for m in crate::programs::list().into_iter().map(|(_, e)| e.machine).filter(|m| !m.is_empty() && !all.iter().any(|r| r.name == *m)).collect::<std::collections::BTreeSet<_>>() {
        crate::programs::forget_machine(&m);
    }
    let mut up = TUNNELS.lock().unwrap_or_else(|e| e.into_inner());
    let key = |r: &Remote| format!("{} {}", r.host, r.port);
    up.retain(|k, t| {
        let stays = all.iter().any(|r| key(r) == *k);
        if !stays {
            t.end();
        }
        stays
    });
    for r in all {
        if up.contains_key(&key(&r)) {
            continue;
        }
        let t = Arc::new(Tunnel::default());
        *t.state.lock().unwrap_or_else(|e| e.into_inner()) = "connecting".into();
        up.insert(key(&r), t.clone());
        std::thread::spawn(move || run_tunnel(&r, here, &t));
    }
}

fn run_tunnel(r: &Remote, here: u16, t: &Tunnel) {
    let mut wait = 0;
    let mut said = String::new();
    loop {
        let started = Instant::now();
        let mut c = crate::platform::command("ssh");
        c.args(ssh_args(&r.host, r.port, here)).stdin(Stdio::piped()).stdout(Stdio::null()).stderr(Stdio::piped());
        let why = match c.spawn() {
            Err(e) => format!("couldn't start ssh: {e}"),
            Ok(mut child) => {
                t.pid.store(child.id(), Ordering::Relaxed);
                let pipe = child.stdin.take();
                let mut err = String::new();
                if let Some(mut e) = child.stderr.take() {
                    // ssh says nothing while all is well, so a connection that lasts this long counts as up.
                    let up = std::thread::scope(|s| {
                        let read = s.spawn(move || {
                            let mut text = String::new();
                            let _ = std::io::Read::read_to_string(&mut e, &mut text);
                            text
                        });
                        for _ in 0..20 {
                            if read.is_finished() || t.rest(1) {
                                break;
                            }
                            if started.elapsed() > Duration::from_secs(4) {
                                t.state.lock().unwrap_or_else(|e| e.into_inner()).clear();
                            }
                        }
                        read.join().unwrap_or_default()
                    });
                    err = up;
                }
                drop(pipe);
                let _ = child.wait();
                t.pid.store(0, Ordering::Relaxed);
                err.lines().rev().map(str::trim).find(|l| !l.is_empty()).unwrap_or("the connection ended").chars().take(200).collect()
            }
        };
        wait = next_wait(wait, started.elapsed());
        if *t.ended.lock().unwrap_or_else(|e| e.into_inner()) {
            return;
        }
        if why != said {
            crate::log::line("remote", format!("{}: {why}; trying again", r.name));
            said.clone_from(&why);
        }
        *t.state.lock().unwrap_or_else(|e| e.into_inner()) = why;
        if t.rest(wait) {
            return;
        }
    }
}

/// Valerie is quitting.
pub fn stop_tunnels() {
    std::mem::take(&mut *TUNNELS.lock().unwrap_or_else(|e| e.into_inner())).values().for_each(|t| t.end());
}

/// The machines, for `valerie remote list` and the Agents page. `state` is "" when its tunnel is up.
pub fn list() -> Vec<Value> {
    let up = TUNNELS.lock().unwrap_or_else(|e| e.into_inner());
    load().iter().map(|r| {
        let state = up.get(&format!("{} {}", r.host, r.port)).map_or_else(|| "off".to_string(), |t| t.state.lock().unwrap_or_else(|e| e.into_inner()).clone());
        json!({ "name": r.name, "host": r.host, "port": r.port, "added": r.added, "state": state })
    }).collect()
}

/// Take a machine off the list: its token stops working now, and its tunnel closes.
pub fn remove(name: &str) -> Result<bool, String> {
    let mut all = load();
    let before = all.len();
    all.retain(|r| r.name != name);
    if all.len() == before {
        return Ok(false);
    }
    save(&all).map_err(|e| format!("couldn't save the list: {e}"))?;
    crate::log::line("remote", format!("removed {name}"));
    let here = PORT.load(Ordering::Relaxed);
    if here != 0 {
        keep_up(here);
    }
    Ok(true)
}

// ---------------------------------------------------------------- setting a machine up

/// An ssh host as you'd type it (box, me@box, an address). It goes on ssh's command line, so nothing that reads as an option.
fn host_ok(host: &str) -> bool {
    !host.is_empty() && host.len() <= 200 && !host.starts_with('-') && host.chars().all(|c| c.is_ascii_alphanumeric() || "._@-:%".contains(c))
}

const FOLDER: &str = ".valerie-remote";

/// The `valerie` command for a machine without Valerie: sh and curl are all it takes.
fn remote_script(port: u16) -> String {
    include_str!("../assets/remote-valerie.sh").replace("@PORT@", &port.to_string())
}

/// Tells this computer's setup over there from another one's.
fn owner() -> String {
    hash(&crate::config::device_id())[..16].to_string()
}

/// What the setup prints, and stops at, when another computer's Valerie set that machine up.
const TAKEN: &str = "taken by another computer's Valerie";

/// What `add` runs over there, on ssh's standard input so that the token is on no command line. `ours`: write over what's
/// there whoever put it there.
fn setup_script(token: &str, port: u16, owner: &str, ours: bool) -> String {
    let skill = crate::skills::text("valerie");
    format!(
        r#"set -e
umask 077
d="$HOME/{FOLDER}"
if [ -e "$d/token" ] && [ "$(cat "$d/owner" 2>/dev/null)" != '{owner}' ] && [ {ours} != true ]; then echo "{TAKEN}"; exit 0; fi
mkdir -p "$d/skill"
printf '%s\n' '{owner}' > "$d/owner"
printf '%s\n' '{token}' > "$d/token"
cat > "$d/valerie" <<'VALERIE_END_OF_FILE'
{script}
VALERIE_END_OF_FILE
chmod 700 "$d/valerie"
cat > "$d/skill/SKILL.md" <<'VALERIE_END_OF_FILE'
{skill}
VALERIE_END_OF_FILE
command -v curl >/dev/null 2>&1 || echo "note: curl isn't installed there, and the valerie command needs it"
mkdir -p "$HOME/.local/bin"
[ -e "$HOME/.local/bin/valerie" ] || [ -L "$HOME/.local/bin/valerie" ] || ln -s "$d/valerie" "$HOME/.local/bin/valerie"
for a in .claude .codex; do
  if [ -d "$HOME/$a" ]; then
    mkdir -p "$HOME/$a/skills"
    [ -e "$HOME/$a/skills/valerie" ] || [ -L "$HOME/$a/skills/valerie" ] || ln -s "$d/skill" "$HOME/$a/skills/valerie"
  fi
done
if [ "$(command -v valerie 2>/dev/null)" ]; then echo "command: valerie"; else echo "command: ~/{FOLDER}/valerie (or add ~/.local/bin to PATH)"; fi
"#,
        script = remote_script(port).trim_end(),
        skill = skill.trim_end(),
    )
}

/// Leaves what another computer's Valerie has put there since.
fn clean_up(owner: &str) -> String {
    CLEAN_UP.replace("@OWNER@", owner)
}

const CLEAN_UP: &str = r#"d="$HOME/.valerie-remote"
o="$(cat "$d/owner" 2>/dev/null || true)"
if [ -n "$o" ] && [ "$o" != '@OWNER@' ]; then exit 0; fi
for l in "$HOME/.local/bin/valerie" "$HOME/.claude/skills/valerie" "$HOME/.codex/skills/valerie"; do
  case "$(readlink "$l" 2>/dev/null)" in "$d"/*) rm -f "$l" ;; esac
done
rm -rf "$d"
"#;

/// Run a script over there, with your terminal for any password ssh wants.
fn over_there(host: &str, script: &str) -> Result<String> {
    let mut child = crate::platform::command("ssh").args(["-T", "-a", "-x", "-o", "ConnectTimeout=15", "--", host, "sh -s"])
        .stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::inherit()).spawn().context("couldn't start ssh")?;
    if let Some(mut i) = child.stdin.take() {
        i.write_all(script.as_bytes())?;
    }
    let out = child.wait_with_output()?;
    if !out.status.success() {
        bail!("ssh {host} failed (see above); check that `ssh {host}` works first");
    }
    Ok(String::from_utf8_lossy(&out.stdout).into_owned())
}

pub const HELP: &str = "valerie remote: let agents on another computer use this browser, over SSH

  valerie remote                      the computers you added, and whether each is connected
  valerie remote add <ssh host> [--name NAME] [--port N] [--take-over]
                                      give it a token of its own, a `valerie` command, and a tunnel that Valerie
                                      keeps up while it runs. Its programs ask you before they get in. A computer
                                      leads to one Valerie at a time; --take-over makes that this one
  valerie remote remove <name>        cut it off, and clean up over there

Agents there can read the web and use pages, with the logins you allow; not your files, terminals or settings.";

pub fn cli(args: &[String], here: u16) -> Result<()> {
    let tell = || crate::mcp::ask_app(here, "remotes_changed", json!({}));
    match (args.first().map(String::as_str), args.get(1)) {
        (None | Some("list"), _) => {
            let live = crate::mcp::ask_app(here, "programs", json!({})).ok().map(|v| v["machines"].as_array().cloned().unwrap_or_default());
            let all = live.clone().unwrap_or_else(list);
            if all.is_empty() {
                println!("No other computers yet. Add one: valerie remote add <ssh host>");
            }
            for r in all {
                let state = match (live.is_some(), r["state"].as_str().unwrap_or("")) {
                    (false, _) => "Valerie isn't running",
                    (_, "") => "connected",
                    (_, s) => s,
                };
                println!("{:<20} {:<28} port {} there  {state}", r["name"].as_str().unwrap_or(""), r["host"].as_str().unwrap_or(""), r["port"]);
            }
            Ok(())
        }
        (Some("add"), Some(host)) => {
            if !host_ok(host) {
                bail!("{host:?} isn't an ssh host (use what you'd type after ssh, such as box or me@box)");
            }
            let flag = |f: &str| args.iter().position(|a| a == f).and_then(|i| args.get(i + 1)).cloned();
            let name = flag("--name").unwrap_or_else(|| host.rsplit('@').next().unwrap_or(host).to_string());
            if name.is_empty() || name.len() > 40 || !name.chars().all(|c| c.is_ascii_alphanumeric() || "._-".contains(c)) {
                bail!("give it a short name of letters, numbers, dots and dashes: --name my-server");
            }
            let mut all = load();
            let ours = all.iter().any(|r| r.host == *host) || args.iter().any(|a| a == "--take-over");
            all.retain(|r| r.name != name);
            let port = match flag("--port") {
                Some(p) => p.parse().ok().filter(|p| *p >= 1024).context("--port needs a number from 1024 to 65535")?,
                None => FIRST_PORT,
            };
            let token = crate::mcp::random_hex();
            let said = over_there(host, &setup_script(&token, port, &owner(), ours))?;
            if said.trim() == TAKEN {
                bail!("{host} already leads to the Valerie on another computer. To make it lead here instead: valerie remote add {host} --take-over");
            }
            all.push(Remote { name: name.clone(), host: host.clone(), port, token_hash: hash(&token), added: crate::state::now() });
            save(&all)?;
            print!("{said}");
            println!("Added {name}. Agents there run `valerie open <url>`; the first time, Valerie asks you here.");
            println!("For an MCP app there: http://127.0.0.1:{port}/mcp with the header Authorization: Bearer <what ~/{FOLDER}/token holds>");
            match tell() {
                Ok(_) => println!("Connecting now; `valerie remote` says how it's going."),
                Err(_) => println!("Valerie connects to it when it next starts."),
            }
            Ok(())
        }
        (Some("remove"), Some(name)) => {
            let host = load().into_iter().find(|r| r.name == *name).map(|r| r.host).with_context(|| format!("no computer called {name} (see `valerie remote`)"))?;
            remove(name).map_err(anyhow::Error::msg)?;
            let _ = tell();
            println!("Removed {name}: its token no longer works.");
            if over_there(&host, &clean_up(&owner())).is_err() {
                println!("Couldn't clean up over there; to do it yourself, delete ~/{FOLDER} on {name}.");
            }
            Ok(())
        }
        _ => bail!("{HELP}"),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn programs_elsewhere_get_websites_and_nothing_else() {
        for ok in ["https://example.com/a", "example.com", "example.com:8443/x", "http://192.168.1.4:3000", "box.tail1234.ts.net:5173"] {
            assert_eq!(out_of_reach(ok), None, "{ok}");
        }
        for no in ["file:///etc/passwd", "/etc/passwd", "~/notes.md", "./x", "valerie://page/agents", "localhost:3000", "http://localhost/", "http://127.1/",
            "http://2130706433/", "http://0x7f.0.0.1", "http://0.0.0.0:7777", "http://[::1]:7777/", "http://[::ffff:127.0.0.1]/", "http://a.localhost", "http://localhost.:3000", "http://a.localhost./", "http://169.254.169.254/", "javascript:alert(1)", "data:text/html,x", ""] {
            assert!(out_of_reach(no).is_some(), "{no}");
        }
    }

    #[test]
    fn programs_elsewhere_get_page_tools_only() {
        assert!(fit("click", &json!({ "tab": 1 })).is_ok());
        assert!(fit("fetch_page", &json!({ "urls": ["example.com", "https://b.example"] })).is_ok());
        for tool in ["run_in_terminal", "read_terminal", "set_setting", "get_settings", "run_command", "upload_file", "read_logs", "read_chat", "search_history", "save_pdf", "programs_cli", "made_up"] {
            assert!(fit(tool, &json!({})).is_err(), "{tool}");
        }
        assert!(fit("crawl", &json!({ "url": "example.com", "save_to": "/tmp/x" })).is_err());
        assert!(fit("fetch_page", &json!({ "urls": ["example.com", "/etc/passwd"] })).is_err());
        assert!(leads_here("http://localhost:3000").is_some() && leads_here("http://192.168.1.4:3000").is_none());
        // Each tool listed is one that exists, so a renamed tool doesn't stay on the list.
        let real = crate::mcp::tools();
        for t in TOOLS {
            assert!(real.iter().any(|r| r["name"] == *t), "{t}");
        }
    }

    #[test]
    fn an_ssh_host_cant_be_an_option() {
        assert!(host_ok("box") && host_ok("me@box.example") && host_ok("fe80::1%en0"));
        assert!(!host_ok("-oProxyCommand=x") && !host_ok("a b") && !host_ok("a;b") && !host_ok("") && !host_ok("$(x)"));
        let a = ssh_args("me@box", 7787, 7777);
        assert_eq!(a[a.iter().position(|x| x == "--").unwrap() + 1], "me@box");
        assert!(a.contains(&"127.0.0.1:7787:127.0.0.1:7777".to_string()) && a.contains(&"BatchMode=yes".to_string()));
    }

    #[test]
    fn tries_again_later_and_later() {
        let short = Duration::from_secs(1);
        assert_eq!([next_wait(0, short), next_wait(5, short), next_wait(200, short), next_wait(300, short)], [5, 10, 300, 300]);
        assert_eq!(next_wait(300, Duration::from_secs(600)), 5);
    }

    #[cfg(unix)]
    #[test]
    fn a_machine_that_another_computer_set_up_is_left_alone() {
        let home = std::env::temp_dir().join(format!("valerie-remote-{}", &crate::mcp::random_hex()[..12]));
        std::fs::create_dir_all(&home).unwrap();
        let run = |script: String| {
            let out = std::process::Command::new("sh").args(["-c", &script]).env("HOME", &home).output().unwrap();
            assert!(out.status.success(), "{}", String::from_utf8_lossy(&out.stderr));
            String::from_utf8_lossy(&out.stdout).trim().to_string()
        };
        let token = || std::fs::read_to_string(home.join(FOLDER).join("token")).unwrap_or_default().trim().to_string();
        assert_ne!(run(setup_script("one", 7787, "a", false)), TAKEN);
        assert_eq!((run(setup_script("two", 7787, "b", false)).as_str(), token().as_str()), (TAKEN, "one"));
        assert_ne!(run(setup_script("three", 7787, "a", false)), TAKEN);
        assert_ne!(run(setup_script("four", 7787, "b", true)), TAKEN);
        run(clean_up("a"));
        assert_eq!(token(), "four");
        run(clean_up("b"));
        assert_eq!(token(), "");
        std::fs::remove_dir_all(home).unwrap();
    }

    #[test]
    fn the_token_goes_over_standard_input_and_is_kept_as_a_hash() {
        let s = setup_script("abc123", 7790, "me", false);
        assert!(s.contains("'abc123'") && s.contains("umask 077") && s.contains("127.0.0.1:7790"));
        assert!(!s.contains("@PORT@"));
        assert_eq!(hash("abc123").len(), 64);
        assert!(!ssh_args("box", 1, 2).join(" ").contains("abc123"));
    }
}
