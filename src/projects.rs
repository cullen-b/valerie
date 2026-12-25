//! A space for a project: its folder's local servers, its pull request and its T3 Code thread as tabs, and localhost
//! pages with cookies of their own (`open_project`, `valerie project`, settings under `projects`).
use std::io::{Read, Write};
use std::net::{TcpStream, ToSocketAddrs};
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::time::{Duration, Instant};

/// What there is to open for a project.
#[derive(Debug, Default, Clone)]
pub struct Found {
    /// Addresses of its running local servers that answer with a page.
    pub servers: Vec<String>,
    /// Its branch's pull request, else its page on GitHub.
    pub github: Option<String>,
    /// Its newest T3 Code thread.
    pub thread: Option<String>,
}

/// `text` as a folder that exists: whole, without links and `~`.
pub fn folder(text: &str) -> Result<PathBuf, String> {
    let text = text.trim();
    let path = match text.strip_prefix('~') {
        Some(rest) => dirs::home_dir().unwrap_or_default().join(rest.trim_start_matches('/')),
        None => PathBuf::from(text),
    };
    let there = path.canonicalize().ok().filter(|p| p.is_dir()).ok_or_else(|| format!("There's no folder at {text}"))?;
    // Everything on the computer is inside these, so every local server would look like the project's.
    if there.parent().is_none() || dirs::home_dir().and_then(|h| h.canonicalize().ok()).is_some_and(|h| h.starts_with(&there)) {
        return Err(format!("{} holds more than one project: pick the project's own folder", there.display()));
    }
    Ok(there)
}

/// A page on this computer: localhost, *.localhost, 127.0.0.1 …
pub fn is_local(url: &str) -> bool {
    let Ok(u) = url::Url::parse(url) else { return false };
    matches!(u.scheme(), "http" | "https") && match u.host() {
        Some(url::Host::Domain(d)) => d == "localhost" || d.ends_with(".localhost"),
        Some(url::Host::Ipv4(ip)) => ip.is_loopback() || ip.is_unspecified(),
        Some(url::Host::Ipv6(ip)) => ip.is_loopback() || ip.is_unspecified(),
        None => false,
    }
}

/// The profile that keeps a project's localhost cookies: named after the folder, so renaming the space keeps them.
pub fn local_profile(folder: &str) -> String {
    use sha2::Digest;
    let hash: String = sha2::Sha256::digest(folder.as_bytes()).iter().take(4).map(|b| format!("{b:02x}")).collect();
    format!("{} on localhost {hash}", Path::new(folder).file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default())
}

/// A program's output, or None if it fails or takes longer than `secs`.
pub fn output(cmd: &mut Command, secs: u64) -> Option<String> {
    let mut child = cmd.env("PATH", crate::ai::search_path()).env("GH_PROMPT_DISABLED", "1").stdin(Stdio::null()).stdout(Stdio::piped()).stderr(Stdio::null()).spawn().ok()?;
    let mut out = child.stdout.take()?;
    let reader = std::thread::spawn(move || {
        let mut s = String::new();
        let _ = out.read_to_string(&mut s);
        s
    });
    let start = Instant::now();
    loop {
        match child.try_wait() {
            // lsof says 1 when it couldn't look at some programs, and still lists the others.
            Ok(Some(_)) => return reader.join().ok(),
            Ok(None) if start.elapsed() < Duration::from_secs(secs) => std::thread::sleep(Duration::from_millis(20)),
            _ => {
                let _ = child.kill();
                let _ = child.wait();
                return None;
            }
        }
    }
}

/// lsof's `-F pn` answer: each program's number with its names (ports, or its working folder).
pub fn by_program(lsof: &str) -> Vec<(u32, Vec<String>)> {
    let mut out: Vec<(u32, Vec<String>)> = Vec::new();
    for line in lsof.lines() {
        match line.split_at_checked(1) {
            Some(("p", pid)) => out.push((pid.parse().unwrap_or(0), Vec::new())),
            Some(("n", name)) => {
                if let Some(p) = out.last_mut() {
                    p.1.push(name.to_string());
                }
            }
            _ => {}
        }
    }
    out
}

/// The ports that programs working in `folder` (or a folder inside it) listen on.
fn ports(listening: &str, folders: &str, folder: &Path) -> Vec<u16> {
    let inside: Vec<u32> = by_program(folders).into_iter().filter(|(_, f)| f.iter().any(|f| Path::new(f).starts_with(folder))).map(|(p, _)| p).collect();
    let mut out: Vec<u16> = by_program(listening)
        .into_iter()
        .filter(|(p, _)| inside.contains(p))
        .flat_map(|(_, names)| names)
        .filter_map(|n| n.rsplit(':').next()?.parse().ok())
        .collect();
    out.sort_unstable();
    out.dedup();
    out
}

/// Whether what listens on `port` answers a browser with a page (and not a database, or an API).
pub fn serves_pages(port: u16) -> bool {
    // Some servers listen on ::1 only, others on 127.0.0.1 only.
    ("localhost", port).to_socket_addrs().into_iter().flatten().any(|at| {
        let ask = || -> std::io::Result<String> {
            let mut s = TcpStream::connect_timeout(&at, Duration::from_millis(500))?;
            // A server that builds the page when it's first asked takes a while.
            s.set_read_timeout(Some(Duration::from_secs(6)))?;
            s.set_write_timeout(Some(Duration::from_secs(1)))?;
            write!(s, "GET / HTTP/1.1\r\nHost: localhost:{port}\r\nAccept: text/html\r\nConnection: close\r\n\r\n")?;
            let (mut head, mut buf) = (Vec::new(), [0u8; 2048]);
            while head.len() < 16_384 && !head.windows(4).any(|w| w == b"\r\n\r\n") {
                match s.read(&mut buf)? {
                    0 => break,
                    n => head.extend_from_slice(&buf[..n]),
                }
            }
            Ok(String::from_utf8_lossy(&head).into_owned())
        };
        ask().is_ok_and(|head| is_page(&head))
    })
}

fn is_page(head: &str) -> bool {
    let mut lines = head.split("\r\n");
    let status = lines.next().and_then(|l| l.strip_prefix("HTTP/1.")).and_then(|l| l.split(' ').nth(1)).and_then(|s| s.parse::<u16>().ok()).unwrap_or(0);
    let html = lines.take_while(|l| !l.is_empty()).any(|l| {
        let l = l.to_ascii_lowercase();
        l.starts_with("content-type:") && l.contains("text/html")
    });
    // A redirect is a site's way to its sign-in page.
    (300..400).contains(&status) || html && status != 0
}

/// The addresses of the project's local servers.
pub fn servers(folder: &Path) -> Vec<String> {
    let Some(listening) = output(crate::platform::command("/usr/sbin/lsof").args(["-nP", "-iTCP", "-sTCP:LISTEN", "-Fpn"]), 8) else { return Vec::new() };
    let pids: Vec<String> = by_program(&listening).iter().map(|(p, _)| p.to_string()).collect();
    if pids.is_empty() {
        return Vec::new();
    }
    let folders = output(crate::platform::command("/usr/sbin/lsof").args(["-a", "-d", "cwd", "-Fpn", "-p", &pids.join(",")]), 8).unwrap_or_default();
    // Asked at the same time: one that's slow to answer doesn't hold up the others.
    let asks: Vec<_> = ports(&listening, &folders, folder).into_iter().take(12).map(|p| (p, std::thread::spawn(move || serves_pages(p)))).collect();
    asks.into_iter().filter_map(|(p, t)| t.join().unwrap_or(false).then(|| format!("http://localhost:{p}/"))).take(4).collect()
}

/// A git remote's page on GitHub: `git@github.com:me/app.git` → `https://github.com/me/app`.
fn github_page(remote: &str) -> Option<String> {
    let r = remote.trim();
    let rest = ["git@github.com:", "ssh://git@github.com/", "https://github.com/", "http://github.com/", "git://github.com/"].iter().find_map(|p| r.strip_prefix(p))?;
    let rest = rest.trim_end_matches('/').trim_end_matches(".git");
    (rest.split('/').count() == 2 && rest.split('/').all(|s| !s.is_empty())).then(|| format!("https://github.com/{rest}"))
}

/// The page of a folder's repository.
pub fn repository(folder: &Path) -> Option<String> {
    github_page(&output(crate::platform::command("git").args(["remote", "get-url", "origin"]).current_dir(folder), 5)?)
}

/// The open pull request of the branch that a folder is on, else its repository's page.
pub fn github(folder: &Path) -> Option<String> {
    let page = repository(folder)?;
    let pr = output(crate::platform::command("gh").args(["pr", "view", "--json", "url,state", "-q", r#"select(.state == "OPEN") | .url"#]).current_dir(folder), 10);
    pr.map(|p| p.trim().to_string()).filter(|p| p.starts_with("https://")).or(Some(page))
}

/// The branch that a pull request brings.
pub fn branch_of_pull_request(url: &str) -> Option<String> {
    output(crate::platform::command("gh").args(["pr", "view", url, "--json", "headRefName", "-q", ".headRefName"]), 10).map(|b| b.trim().to_string()).filter(|b| !b.is_empty())
}

/// Look for everything in `open` (projects.open). Slow: it asks other programs and GitHub.
pub fn find(folder: &Path, open: &[String], t3: bool) -> Found {
    let wants = |w: &str| open.iter().any(|o| o == w);
    let at = folder.to_string_lossy().into_owned();
    std::thread::scope(|s| {
        let servers = s.spawn(|| if wants("localhost") { servers(folder) } else { Vec::new() });
        let github = s.spawn(|| wants("github").then(|| github(folder)).flatten());
        let thread = (t3 && wants("t3") && crate::other_chats::t3_bin().is_some())
            .then(|| crate::other_chats::recent("t3", 100, &[]).into_iter().find(|f| Path::new(&f.folder) == folder || f.folder == at).map(|f| f.id))
            .flatten();
        Found { servers: servers.join().unwrap_or_default(), github: github.join().ok().flatten(), thread }
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn local_pages_are_told_from_the_web() {
        for u in ["http://localhost:3000/a", "http://app.localhost:5173", "https://127.0.0.1", "http://[::1]:8080/", "http://0.0.0.0:8000"] {
            assert!(is_local(u), "{u}");
        }
        for u in ["https://localhost.example.com", "https://example.com/?u=http://localhost", "file:///tmp/a.html", "http://192.168.1.4:3000"] {
            assert!(!is_local(u), "{u}");
        }
    }

    #[test]
    fn projects_keep_apart_by_folder() {
        assert_eq!(local_profile("/code/app"), local_profile("/code/app"));
        assert_ne!(local_profile("/code/app"), local_profile("/work/app"));
        assert!(local_profile("/code/app").starts_with("app on localhost "));
    }

    #[test]
    fn ports_belong_to_the_folder_their_program_runs_in() {
        let listening = "p10\nf12\nn*:3000\nf13\nn[::1]:3000\np11\nf4\nn127.0.0.1:5432\np12\nf4\nn127.0.0.1:4000\n";
        let folders = "p10\nfcwd\nn/code/app/web\np11\nfcwd\nn/opt/homebrew/var/postgres\np12\nfcwd\nn/code/app-two\n";
        assert_eq!(ports(listening, folders, Path::new("/code/app")), vec![3000]);
        assert_eq!(ports(listening, folders, Path::new("/code/app-two")), vec![4000]);
    }

    #[test]
    fn only_pages_count_as_a_site() {
        assert!(is_page("HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\n\r\n"));
        assert!(is_page("HTTP/1.1 307 Temporary Redirect\r\nLocation: /login\r\n\r\n"));
        assert!(is_page("HTTP/1.1 500 Internal Server Error\r\ncontent-type: text/html\r\n\r\n"));
        assert!(!is_page("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n\r\ntext/html"));
        assert!(!is_page("SSH-2.0-OpenSSH_9.9\r\n") && !is_page(""));
    }

    #[test]
    fn a_remote_has_a_page_on_github() {
        for r in ["git@github.com:me/app.git\n", "https://github.com/me/app", "ssh://git@github.com/me/app.git", "https://github.com/me/app/"] {
            assert_eq!(github_page(r).as_deref(), Some("https://github.com/me/app"), "{r}");
        }
        assert!(github_page("git@gitlab.com:me/app.git").is_none() && github_page("https://github.com/me").is_none());
    }

    #[test]
    fn the_home_folder_is_no_project() {
        assert!(folder("~").is_err() && folder("/").is_err() && folder("/no/such/folder").is_err());
        let here = std::env::temp_dir().join(format!("valerie-project-{}", std::process::id()));
        std::fs::create_dir_all(&here).unwrap();
        assert!(folder(&here.to_string_lossy()).unwrap().is_absolute());
        let _ = std::fs::remove_dir(&here);
    }

    #[test]
    fn finds_a_server_that_runs_in_the_folder() {
        let l = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let port = l.local_addr().unwrap().port();
        std::thread::spawn(move || for s in l.incoming().flatten() {
            let mut s = s;
            let _ = s.read(&mut [0u8; 1024]);
            let _ = s.write_all(b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: 2\r\n\r\nhi");
        });
        assert!(serves_pages(port));
        if cfg!(target_os = "macos") {
            let here = std::env::current_dir().unwrap().canonicalize().unwrap();
            assert!(servers(&here).contains(&format!("http://localhost:{port}/")));
        }
    }
}
