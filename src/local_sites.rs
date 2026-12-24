//! What runs on this computer's ports: the project and branch beside a localhost tab (sidebar.local_site_label) and the
//! "Local Sites" list (`local_sites`). A child of app.rs (declared there) so it can use the App.
use super::{send, App, Command, Target, UserEvent};
use crate::projects;
use serde_json::{json, Value};
use std::collections::BTreeMap;
use std::path::{Path, PathBuf};
use std::process::Command as Program;

/// The program that answers on a port, and the project it was started in.
#[derive(Debug, Clone, PartialEq)]
pub struct Site {
    pub port: u16,
    pub program: String,
    /// Its repository's folder, else the folder it works in. None for what isn't a project's: a system service, an app.
    pub folder: Option<PathBuf>,
    pub branch: Option<String>,
}

impl Site {
    fn name(&self) -> &str {
        self.folder.as_deref().and_then(Path::file_name).and_then(|n| n.to_str()).unwrap_or(&self.program)
    }

    /// The branch, unless it's the one that every copy of a repository starts on.
    fn work(&self) -> Option<&str> {
        self.branch.as_deref().filter(|b| !["main", "master", "trunk", "develop"].contains(b))
    }

    /// sidebar.local_site_label
    fn label(&self, how: &str) -> Option<&str> {
        self.folder.as_ref()?;
        match how {
            "none" => None,
            "folder" => Some(self.name()),
            _ => Some(self.work().unwrap_or_else(|| self.name())),
        }
    }
}

/// The repository's folder around `at`, else `at` itself. None for the places that programs start in when nobody chose one.
fn project(at: &Path, home: &Path) -> Option<PathBuf> {
    if let Some(root) = at.ancestors().take_while(|p| *p != home).find(|p| p.join(".git").exists()) {
        return Some(root.to_path_buf());
    }
    let nowhere = home.starts_with(at) || at.starts_with(home.join("Library")) || ["/Applications", "/System", "/Library", "/usr", "/private/var"].iter().any(|p| at.starts_with(p));
    (!nowhere).then(|| at.to_path_buf())
}

/// The branch that a folder is on, or the start of its commit. Read from the files: it's asked often, and git is slow to start.
fn branch(folder: &Path) -> Option<String> {
    let git = folder.join(".git");
    // In a worktree, .git is a file that names the folder.
    let git = match std::fs::read_to_string(&git) {
        Ok(text) => folder.join(text.trim().strip_prefix("gitdir:")?.trim()),
        Err(_) => git,
    };
    let head = std::fs::read_to_string(git.join("HEAD")).ok()?;
    let head = head.trim();
    Some(head.strip_prefix("ref: refs/heads/").map(str::to_string).unwrap_or_else(|| head.chars().take(7).collect())).filter(|b| !b.is_empty())
}

/// lsof's `-F pcn` answer: (number, name, ports) of each program that listens.
fn listeners(lsof: &str) -> Vec<(u32, String, Vec<u16>)> {
    let mut out: Vec<(u32, String, Vec<u16>)> = Vec::new();
    for line in lsof.lines() {
        match (line.split_at_checked(1), out.last_mut()) {
            (Some(("p", pid)), _) => out.push((pid.parse().unwrap_or(0), String::new(), Vec::new())),
            (Some(("c", name)), Some(p)) => p.1 = name.to_string(),
            (Some(("n", at)), Some(p)) => p.2.extend(at.rsplit(':').next().and_then(|n| n.parse::<u16>().ok())),
            _ => {}
        }
    }
    out
}

/// Who answers on `ports` (all ports, if none are named). One program per port: the first that lsof names.
pub(super) fn look(ports: &[u16]) -> BTreeMap<u16, Site> {
    let mut ask = Program::new("/usr/sbin/lsof");
    ask.args(["-nP", "-sTCP:LISTEN", "-Fpcn"]);
    match ports {
        [] => ask.arg("-iTCP"),
        some => ask.arg(format!("-iTCP:{}", some.iter().map(u16::to_string).collect::<Vec<_>>().join(","))),
    };
    let me = std::process::id();
    let found: Vec<_> = listeners(&projects::output(&mut ask, 8).unwrap_or_default()).into_iter().filter(|(pid, ..)| *pid != me).collect();
    if found.is_empty() {
        return BTreeMap::new();
    }
    let pids: Vec<String> = found.iter().map(|(p, ..)| p.to_string()).collect();
    let folders = projects::output(Program::new("/usr/sbin/lsof").args(["-a", "-d", "cwd", "-Fpn", "-p", &pids.join(",")]), 8).unwrap_or_default();
    let folders: BTreeMap<u32, String> = projects::by_program(&folders).into_iter().filter_map(|(p, f)| Some((p, f.into_iter().next()?))).collect();
    let home = dirs::home_dir().unwrap_or_default();
    let mut out = BTreeMap::new();
    for (pid, program, on) in found {
        let folder = folders.get(&pid).and_then(|f| project(Path::new(f), &home));
        for port in on {
            out.entry(port).or_insert_with(|| Site { port, program: program.clone(), branch: folder.as_deref().and_then(branch), folder: folder.clone() });
        }
    }
    out
}

/// Every site on this computer that answers with a page.
pub(super) fn all() -> Vec<Site> {
    let asks: Vec<_> = look(&[]).into_values().map(|s| std::thread::spawn(move || projects::serves_pages(s.port).then_some(s))).collect();
    let mut out: Vec<Site> = asks.into_iter().filter_map(|t| t.join().ok().flatten()).collect();
    out.sort_by_key(|s| (s.folder.is_none(), s.name().to_lowercase(), s.port));
    out
}

/// `https://github.com/me/app/pull/7/files` → its repository's page, and the pull request's.
pub(super) fn on_github(url: &str) -> Option<(String, Option<String>)> {
    let u = url::Url::parse(url).ok().filter(|u| u.host_str() == Some("github.com"))?;
    let parts: Vec<&str> = u.path_segments()?.filter(|s| !s.is_empty()).collect();
    let [owner, name, rest @ ..] = parts.as_slice() else { return None };
    let repository = format!("https://github.com/{owner}/{name}");
    let pull = match rest {
        ["pull", n, ..] if n.parse::<u64>().is_ok() => Some(format!("{repository}/pull/{n}")),
        _ => None,
    };
    Some((repository, pull))
}

/// The localhost page that runs a repository, on the pull request's branch if it is one. Of two copies, one that has a
/// tab (`open`: the ports of those).
fn site_of(repository: &str, pull: Option<&str>, open: &[u16]) -> Result<String, String> {
    let name = repository.rsplit('/').next().unwrap_or_default();
    let branch = match pull {
        Some(p) => Some(projects::branch_of_pull_request(p).ok_or("GitHub's gh command couldn't say which branch this pull request is")?),
        None => None,
    };
    // A project's folder is asked for once, also when it listens on several ports.
    let mut known: BTreeMap<PathBuf, bool> = BTreeMap::new();
    let mut runs: Vec<Site> = look(&[]).into_values().filter(|s| branch.is_none() || s.branch == branch).filter(|s| {
        s.folder.as_ref().is_some_and(|f| *known.entry(f.clone()).or_insert_with(|| projects::repository(f).is_some_and(|r| r.eq_ignore_ascii_case(repository))))
    }).collect();
    runs.sort_by_key(|s| !open.contains(&s.port));
    match runs.into_iter().find(|s| projects::serves_pages(s.port)) {
        Some(s) => Ok(format!("http://localhost:{}/", s.port)),
        None => Err(match branch {
            Some(b) => format!("Nothing on this computer runs {name} on {b}"),
            None => format!("Nothing on this computer runs {name}"),
        }),
    }
}

/// The tab address `open` is on the page `wanted`: the same local server, or any part of the same pull request. A
/// repository's page is only itself: its pull requests are other pages.
pub(super) fn same_side(open: &str, wanted: &str) -> bool {
    match port_of(wanted) {
        Some(p) => port_of(open) == Some(p),
        None => open.strip_prefix(wanted).is_some_and(|rest| matches!(rest, "" | "/") || rest.starts_with(['?', '#']) || rest.starts_with('/') && wanted.contains("/pull/")),
    }
}

fn port_of(url: &str) -> Option<u16> {
    url::Url::parse(url).ok().filter(|_| projects::is_local(url)).and_then(|u| u.port_or_known_default())
}

/// `~/code/app` for a folder in the home folder.
fn short(folder: &Path) -> String {
    match dirs::home_dir().and_then(|h| folder.strip_prefix(h).ok().map(|r| r.display().to_string())) {
        Some(rest) => format!("~/{rest}"),
        None => folder.display().to_string(),
    }
}

impl App {
    /// The program behind a localhost page, once it's known.
    pub(super) fn local_site(&self, url: &str) -> Option<&Site> {
        self.local_sites.get(&port_of(url)?)
    }

    /// What the sidebar says beside a localhost tab, and its tooltip.
    pub(super) fn local_label(&self, url: &str) -> Option<(String, String)> {
        let s = self.local_site(url)?;
        let label = s.label(&self.config.sidebar.local_site_label)?;
        let on = s.branch.as_ref().map(|b| format!(" on {b}")).unwrap_or_default();
        Some((self.covered(label), self.covered(&format!("{}{on}", short(s.folder.as_deref()?)))))
    }

    /// Find out what answers behind the localhost tabs. Asked when one loads or is picked and when you come back to
    /// Valerie (from switching a branch, say), so nothing runs while you don't use it.
    pub(super) fn look_at_local_sites(&mut self) {
        if self.config.sidebar.local_site_label == "none" {
            return;
        }
        let mut ports: Vec<u16> = self.state.tabs.values().filter_map(|t| port_of(&t.url)).collect();
        ports.sort_unstable();
        ports.dedup();
        if ports.is_empty() {
            return;
        }
        if self.local_look == Look::No {
            self.local_look = Look::Now;
            let p = self.proxy.clone();
            std::thread::spawn(move || {
                let sites = look(&ports);
                // A burst of asks (a window full of tabs that load) becomes two looks.
                std::thread::sleep(std::time::Duration::from_millis(400));
                send(&p, UserEvent::LocalSites { sites, asked: ports })
            });
        } else {
            self.local_look = Look::Again;
        }
    }

    pub(super) fn local_sites_found(&mut self, sites: BTreeMap<u16, Site>, asked: &[u16]) {
        let again = std::mem::replace(&mut self.local_look, Look::No) == Look::Again;
        // A server that stopped keeps its name: that's when you want to know which one it was.
        let mut all = self.local_sites.clone();
        all.extend(sites);
        all.retain(|port, _| asked.contains(port));
        if all != self.local_sites {
            self.local_sites = all;
            self.render();
        }
        if again {
            self.look_at_local_sites();
        }
    }

    /// The command `local_sites`.
    pub(super) fn list_local_sites(&mut self) {
        let p = self.proxy.clone();
        std::thread::spawn(move || send(&p, UserEvent::LocalSiteList(all())));
    }

    pub(super) fn show_local_sites(&mut self, sites: Vec<Site>) {
        if sites.is_empty() {
            return self.toast("No site is running on this computer");
        }
        let here = self.state.active_space;
        let items: Vec<Value> = sites
            .iter()
            .map(|s| {
                let title = match &s.branch {
                    Some(b) if s.folder.is_some() => format!("{} · {b}", s.name()),
                    _ => s.name().to_string(),
                };
                let place = s.folder.as_deref().map(|f| format!(" · {}", short(f))).unwrap_or_default();
                let sub = format!("localhost:{} · {}{place}", s.port, s.program);
                // The tab that shows it already, this space's first.
                let open = self.state.tabs.values().filter(|t| port_of(&t.url) == Some(s.port)).max_by_key(|t| (self.state.space_of(t.id) == Some(here), t.last_active));
                let (kind, cmd) = match open {
                    Some(t) => ("tab", json!({ "cmd": "activate_tab", "tab": t.id })),
                    None => ("local", json!({ "cmd": "new_tab", "url": format!("http://localhost:{}/", s.port) })),
                };
                json!({ "kind": kind, "title": self.covered(&title), "sub": self.covered(&sub), "cmd": cmd, "favicon": open.and_then(|t| t.favicon.clone()) })
            })
            .collect();
        self.open_list("Sites running on this computer", items);
    }

    /// The command `switch_site_and_pull_request`: ask for the address that goes with this tab.
    pub(super) fn look_for_other_side(&mut self) {
        let Some(url) = self.state.active_tab().and_then(|t| self.state.tabs.get(&t)).map(|t| t.url.clone()) else { return };
        let p = self.proxy.clone();
        if let Some(port) = port_of(&url) {
            std::thread::spawn(move || {
                let folder = look(&[port]).remove(&port).and_then(|s| s.folder);
                let found = match folder {
                    Some(f) => projects::github(&f).ok_or_else(|| format!("{} isn't on GitHub", short(&f))),
                    None => Err("No project runs this page".into()),
                };
                send(&p, UserEvent::OtherSide(found))
            });
        } else if let Some((repository, pull)) = on_github(&url) {
            let open: Vec<u16> = self.state.tabs.values().filter_map(|t| port_of(&t.url)).collect();
            std::thread::spawn(move || send(&p, UserEvent::OtherSide(site_of(&repository, pull.as_deref(), &open))));
        } else {
            self.toast("This goes from a localhost page to its pull request, and back");
        }
    }

    pub(super) fn go_to_other_side(&mut self, found: Result<String, String>, elwt: &super::EventLoopWindowTarget<UserEvent>) {
        let url = match found {
            Ok(url) => url,
            Err(why) => return self.toast(&why),
        };
        let here = self.state.active_space;
        let open = self.state.tabs.values().filter(|t| same_side(&t.url, &url)).max_by_key(|t| (self.state.space_of(t.id) == Some(here), t.last_active)).map(|t| t.id);
        self.dispatch(
            match open {
                Some(tab) => Command::ActivateTab { tab },
                None => Command::NewTab { url: Some(url), space: None, background: false },
            },
            elwt,
        );
    }

    /// A localhost page loaded: whose is it?
    pub(super) fn local_page_loaded(&mut self, target: Target, url: &str) {
        if matches!(target, Target::Tab(_)) && projects::is_local(url) {
            self.look_at_local_sites();
        }
    }
}

/// Whether look_at_local_sites is at it, and was asked again meanwhile.
#[derive(Debug, Clone, Copy, Default, PartialEq)]
pub(super) enum Look {
    #[default]
    No,
    Now,
    Again,
}

#[cfg(test)]
mod tests {
    use super::*;

    fn site(folder: Option<&str>, branch: Option<&str>) -> Site {
        Site { port: 3000, program: "node".into(), folder: folder.map(PathBuf::from), branch: branch.map(str::to_string) }
    }

    #[test]
    fn labels_say_what_tells_two_tabs_apart() {
        let work = site(Some("/code/app"), Some("fix/login"));
        assert_eq!((work.label("branch"), work.label("folder"), work.label("none")), (Some("fix/login"), Some("app"), None));
        assert_eq!(site(Some("/code/app"), Some("main")).label("branch"), Some("app"));
        assert_eq!(site(Some("/code/app"), None).label("branch"), Some("app"));
        assert_eq!(site(None, None).label("branch"), None);
    }

    #[test]
    fn reads_who_listens() {
        let got = listeners("p10\ncnode\nf12\nn*:3000\nf13\nn[::1]:3001\np11\ncpostgres\nf4\nn127.0.0.1:5432\n");
        assert_eq!(got, vec![(10, "node".into(), vec![3000, 3001]), (11, "postgres".into(), vec![5432])]);
        assert!(listeners("").is_empty());
    }

    #[test]
    fn finds_the_project_and_its_branch_in_a_worktree_too() {
        let home = std::env::temp_dir().join(format!("valerie-local-{}", std::process::id()));
        let (app, tree) = (home.join("app"), home.join("app-two"));
        std::fs::create_dir_all(app.join("web/src")).unwrap();
        std::fs::create_dir_all(app.join(".git/worktrees/app-two")).unwrap();
        std::fs::create_dir_all(&tree).unwrap();
        std::fs::create_dir_all(home.join("notes")).unwrap();
        std::fs::write(app.join(".git/HEAD"), "ref: refs/heads/main\n").unwrap();
        std::fs::write(tree.join(".git"), format!("gitdir: {}\n", app.join(".git/worktrees/app-two").display())).unwrap();
        std::fs::write(app.join(".git/worktrees/app-two/HEAD"), "ref: refs/heads/theo/new-ui\n").unwrap();
        assert_eq!(project(&app.join("web/src"), &home), Some(app.clone()));
        assert_eq!(project(&tree, &home), Some(tree.clone()));
        assert_eq!(project(&home, &home), None);
        assert_eq!(project(Path::new("/"), &home), None);
        assert_eq!(branch(&app).as_deref(), Some("main"));
        assert_eq!(branch(&tree).as_deref(), Some("theo/new-ui"));
        std::fs::write(app.join(".git/HEAD"), "0123456789abcdef\n").unwrap();
        assert_eq!(branch(&app).as_deref(), Some("0123456"));
        assert_eq!(branch(&home.join("notes")), None);
        std::fs::remove_dir_all(&home).unwrap();
    }

    #[test]
    fn a_pull_request_and_its_site_are_told_apart_from_the_rest() {
        let app = "https://github.com/me/app".to_string();
        assert_eq!(on_github("https://github.com/me/app/pull/7/files#diff"), Some((app.clone(), Some(format!("{app}/pull/7")))));
        assert_eq!(on_github("https://github.com/me/app/pulls"), Some((app, None)));
        assert!(on_github("https://github.com/me").is_none() && on_github("https://example.com/me/app/pull/7").is_none());
        assert!(same_side("https://github.com/me/app/pull/7/files", "https://github.com/me/app/pull/7") && !same_side("https://github.com/me/app/pull/70", "https://github.com/me/app/pull/7"));
        assert!(same_side("https://github.com/me/app?tab=readme", "https://github.com/me/app") && !same_side("https://github.com/me/app/pull/7", "https://github.com/me/app"));
        assert!(same_side("http://localhost:3000/cart?x=1", "http://localhost:3000/") && !same_side("http://localhost:3001/", "http://localhost:3000/"));
    }

    #[test]
    fn knows_a_localhost_port() {
        assert_eq!((port_of("http://localhost:5173/a"), port_of("http://app.localhost/")), (Some(5173), Some(80)));
        assert_eq!(port_of("https://example.com:3000/"), None);
    }
}
