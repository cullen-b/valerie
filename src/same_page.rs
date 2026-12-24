//! The page you're on, in the project's other places: its other copies on this computer, the previews of its branches and
//! production, asked from GitHub's gh command (`same_page`). A child of app.rs (declared there) so it can use the App.
use super::local_sites::{all, on_github, Site};
use super::{send, App, UserEvent};
use crate::projects;
use serde_json::{json, Value};
use std::collections::BTreeMap;
use std::path::PathBuf;
use std::process::Command as Program;

#[derive(Debug, Clone, PartialEq)]
pub struct Place {
    title: String,
    about: String,
    url: String,
}

/// What GitHub knows of a repository's sites.
#[derive(Debug, Default, PartialEq)]
struct Deployed {
    /// The address that its page on GitHub names.
    home: Option<String>,
    production: Vec<Deployment>,
    /// The branches asked about, in order.
    previews: Vec<(String, Vec<Deployment>)>,
}

/// One deployment: what it calls its place, its address, and how many commits it's behind its branch.
#[derive(Debug, Clone, PartialEq)]
struct Deployment {
    environment: String,
    url: String,
    behind: usize,
}

/// How many branches of a repository to ask about, and how far back in each.
const BRANCHES: usize = 6;
const COMMITS: usize = 10;

fn question(repository: &str, branches: &[String]) -> Option<String> {
    let mut parts = repository.strip_prefix("https://github.com/")?.split('/');
    let (owner, name) = (parts.next()?, parts.next()?);
    let commits = format!("target {{ ... on Commit {{ history(first: {COMMITS}) {{ nodes {{ deployments(last: 10) {{ nodes {{ environment latestStatus {{ state environmentUrl }} }} }} }} }} }} }}");
    let refs: String = branches.iter().enumerate().map(|(i, b)| format!("b{i}: ref(qualifiedName: {}) {{ {commits} }} ", json!(format!("refs/heads/{b}")))).collect();
    Some(format!("query {{ repository(owner: {}, name: {}) {{ homepageUrl defaultBranchRef {{ name {commits} }} {refs}}} }}", json!(owner), json!(name)))
}

fn origin(url: &str) -> Option<String> {
    let u = url::Url::parse(url).ok().filter(|u| matches!(u.scheme(), "http" | "https") && u.host().is_some())?;
    Some(u.origin().ascii_serialization())
}

/// The newest working deployment to each environment that `wanted` takes.
fn newest(branch: &Value, wanted: impl Fn(&str) -> bool) -> Vec<Deployment> {
    let mut out: Vec<Deployment> = Vec::new();
    for (behind, commit) in branch["target"]["history"]["nodes"].as_array().into_iter().flatten().enumerate() {
        for d in commit["deployments"]["nodes"].as_array().into_iter().flatten().rev() {
            let environment = d["environment"].as_str().unwrap_or_default();
            let Some(url) = d["latestStatus"]["environmentUrl"].as_str().filter(|_| d["latestStatus"]["state"] == "SUCCESS").and_then(origin) else { continue };
            if wanted(environment) && !out.iter().any(|s| s.environment == environment) {
                out.push(Deployment { environment: environment.into(), url, behind });
            }
        }
    }
    out
}

fn is_production(environment: &str) -> bool {
    environment.to_lowercase().starts_with("production")
}

fn read(answer: &str, branches: &[String]) -> Option<Deployed> {
    let v: Value = serde_json::from_str(answer).ok()?;
    let r = Some(&v["data"]["repository"]).filter(|r| r.is_object())?;
    // Some name their page on GitHub, or a package's.
    let home = r["homepageUrl"].as_str().and_then(origin).filter(|o| !["https://github.com", "https://www.npmjs.com", "https://crates.io"].contains(&o.as_str()));
    let main = r["defaultBranchRef"]["name"].as_str().unwrap_or_default();
    let previews = branches.iter().enumerate().filter(|(_, b)| *b != main).map(|(i, b)| (b.clone(), newest(&r[format!("b{i}")], |e| !is_production(e)))).collect();
    Some(Deployed { home, production: newest(&r["defaultBranchRef"], is_production), previews })
}

fn deployed(repository: &str, branches: &[String]) -> Option<Deployed> {
    let q = question(repository, branches)?;
    read(&projects::output(Program::new("gh").args(["api", "graphql", "-f", &format!("query={q}")]), 15)?, branches)
}

impl Deployed {
    fn has(&self, origin: &str) -> bool {
        self.home.as_deref() == Some(origin) || self.production.iter().chain(self.previews.iter().flat_map(|(_, p)| p)).any(|s| s.url == origin)
    }
}

/// A place's own name, when a branch goes to several: "Preview – docs" → "docs".
fn part(environment: &str) -> &str {
    environment.split_once(['–', '-', '/']).map_or(environment, |(_, rest)| rest).trim()
}

fn places(name: &str, copies: &[Site], found: &Deployed) -> Vec<Place> {
    let host = |url: &str| url.split_once("://").map_or(url, |(_, h)| h).to_string();
    let mut out: Vec<Place> = copies
        .iter()
        .map(|s| Place {
            title: s.branch.as_ref().map_or_else(|| name.to_string(), |b| format!("{name} on {b}")),
            about: format!("localhost:{} · {}", s.port, s.program),
            url: format!("http://localhost:{}", s.port),
        })
        .collect();
    let mut deployed = |title: &str, all: &[Deployment]| {
        for s in all {
            let title = if all.len() > 1 { format!("{title}: {}", part(&s.environment)) } else { title.to_string() };
            let behind = match s.behind {
                0 => String::new(),
                1 => " · 1 commit behind".into(),
                n => format!(" · {n} commits behind"),
            };
            out.push(Place { title, about: format!("{}{behind}", host(&s.url)), url: s.url.clone() });
        }
    };
    for (branch, all) in &found.previews {
        deployed(&format!("Preview of {branch}"), all);
    }
    match &found.home {
        // A deployment's own address is one that nobody visits.
        Some(home) => out.push(Place { title: "Production".into(), about: host(home), url: home.clone() }),
        None => deployed("Production", &found.production),
    }
    out
}

/// The same page there: everything after the host.
fn moved(url: &str, to: &str) -> String {
    let rest = url::Url::parse(url).ok().map(|u| u[url::Position::BeforePath..].to_string()).unwrap_or_default();
    format!("{to}{}", if rest.is_empty() { "/" } else { &rest })
}

/// Look for the page's other places. Slow: it asks other programs and GitHub.
fn look(url: &str, folders: Vec<PathBuf>) -> Result<Vec<Place>, String> {
    let here = origin(url).ok_or("Only a site's page has other places")?;
    let github = on_github(url);
    let running = all();
    // Each project folder's repository, asked for once.
    let mut repositories: BTreeMap<PathBuf, Option<String>> = BTreeMap::new();
    for f in running.iter().filter_map(|s| s.folder.clone()).chain(folders) {
        repositories.entry(f.clone()).or_insert_with(|| projects::repository(&f));
    }
    let copies = |r: &str| running.iter().filter(|s| s.folder.as_ref().and_then(|f| repositories.get(f)?.as_deref()).is_some_and(|x| x.eq_ignore_ascii_case(r))).cloned().collect::<Vec<_>>();
    let branches = |r: &str| {
        let mut b: Vec<String> = copies(r).into_iter().filter_map(|s| s.branch).collect();
        b.sort();
        b.dedup();
        b.truncate(BRANCHES);
        b
    };
    let name = |r: &str| r.rsplit('/').next().unwrap_or_default().to_string();
    let ask = |r: &str, b: &[String]| deployed(r, b).ok_or_else(|| format!("GitHub's gh command couldn't look at {} (run “gh auth login” in a terminal once)", name(r)));
    let (repository, found) = if let Some((r, pull)) = &github {
        let mut b = branches(r);
        if let Some(own) = pull.as_deref().and_then(projects::branch_of_pull_request).filter(|own| !b.contains(own)) {
            b.insert(0, own);
        }
        (r.clone(), ask(r, &b)?)
    } else if projects::is_local(url) {
        let port = url::Url::parse(url).ok().and_then(|u| u.port_or_known_default());
        let site = running.iter().find(|s| Some(s.port) == port).ok_or("No project runs this page")?;
        let folder = site.folder.as_ref().ok_or("No project runs this page")?;
        let r = repositories.get(folder).cloned().flatten().ok_or_else(|| format!("{} isn't on GitHub", folder.display()))?;
        // Without an answer, its other copies here are still worth something.
        let found = ask(&r, &branches(&r)).or_else(|e| if copies(&r).len() > 1 { Ok(Deployed::default()) } else { Err(e) })?;
        (r, found)
    } else {
        // A deployed page: whose is it?
        let mut known: Vec<String> = repositories.values().flatten().cloned().collect();
        known.sort();
        known.dedup();
        known.truncate(12);
        let asks: Vec<_> = known.into_iter().map(|r| (branches(&r), r)).map(|(b, r)| std::thread::spawn(move || deployed(&r, &b).map(|d| (r, d)))).collect();
        asks.into_iter().filter_map(|t| t.join().ok().flatten()).find(|(_, d)| d.has(&here)).ok_or("None of the projects that run here, or have a space, has this site")?
    };
    let out: Vec<Place> = places(&name(&repository), &copies(&repository), &found).into_iter().filter(|p| origin(&p.url).as_deref() != Some(&here)).collect();
    if out.is_empty() {
        return Err(format!("{} has no other place: nothing else runs it here, and GitHub knows of no deployment", name(&repository)));
    }
    let page = if github.is_some() { "" } else { url };
    Ok(out.into_iter().map(|p| Place { url: moved(page, &p.url), ..p }).collect())
}

impl App {
    /// The command `same_page`.
    pub(super) fn look_for_same_page(&mut self) {
        let Some(url) = self.state.active_tab().and_then(|t| self.state.tabs.get(&t)).map(|t| t.url.clone()) else { return };
        let folders = (0..self.state.spaces.len()).filter_map(|i| self.project_of(i)).map(PathBuf::from).collect();
        let p = self.proxy.clone();
        std::thread::spawn(move || send(&p, UserEvent::SamePage(look(&url, folders))));
    }

    pub(super) fn show_same_page(&mut self, found: Result<Vec<Place>, String>) {
        let found = match found {
            Ok(f) => f,
            Err(why) => return self.toast(&why),
        };
        let here = self.state.active_space;
        let items: Vec<Value> = found
            .iter()
            .map(|p| {
                let open = self.state.tabs.values().filter(|t| t.url == p.url).max_by_key(|t| (self.state.space_of(t.id) == Some(here), t.last_active));
                let (kind, cmd, beside) = match open {
                    Some(t) => ("tab", json!({ "cmd": "activate_tab", "tab": t.id }), json!({ "cmd": "split_view", "with": t.id })),
                    None => ("local", json!({ "cmd": "new_tab", "url": p.url }), json!({ "cmd": "open_link", "url": p.url, "mode": "split" })),
                };
                json!({ "kind": kind, "title": self.covered(&p.title), "sub": self.covered(&p.about), "cmd": cmd, "shift_cmd": beside, "favicon": open.and_then(|t| t.favicon.clone()) })
            })
            .collect();
        self.open_list("This page on…", items);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn answered(environment: &str, state: &str, url: Value) -> Value {
        json!({ "environment": environment, "latestStatus": { "state": state, "environmentUrl": url } })
    }

    fn branch(commits: Vec<Vec<Value>>) -> Value {
        json!({ "name": "main", "target": { "history": { "nodes": commits.into_iter().map(|d| json!({ "deployments": { "nodes": d } })).collect::<Vec<_>>() } } })
    }

    #[test]
    fn finds_each_branchs_newest_working_preview() {
        let answer = json!({ "data": { "repository": { "homepageUrl": "https://app.example.com/start",
            "defaultBranchRef": branch(vec![vec![answered("Preview", "SUCCESS", json!("https://p0.vercel.app")), answered("Production", "SUCCESS", json!("https://x1.vercel.app/"))]]),
            "b0": branch(vec![vec![answered("Preview", "PENDING", json!("https://p2.vercel.app"))], vec![], vec![answered("Preview", "SUCCESS", json!("https://p1.vercel.app"))], vec![answered("Production", "SUCCESS", json!("https://x0.vercel.app"))]]),
            "b1": null } } }).to_string();
        let found = read(&answer, &["fix".into(), "gone".into(), "main".into()]).unwrap();
        assert_eq!(found.home.as_deref(), Some("https://app.example.com"));
        assert_eq!(found.previews, vec![("fix".into(), vec![Deployment { environment: "Preview".into(), url: "https://p1.vercel.app".into(), behind: 2 }]), ("gone".into(), vec![])]);
        assert!(found.has("https://x1.vercel.app") && found.has("https://p1.vercel.app") && found.has("https://app.example.com") && !found.has("https://p2.vercel.app"));
        assert!(read("", &[]).is_none() && read(r#"{"data":{"repository":null}}"#, &[]).is_none());
    }

    #[test]
    fn lists_copies_then_previews_then_production() {
        let site = Site { port: 3001, program: "node".into(), folder: Some("/code/app-2".into()), branch: Some("fix".into()) };
        let s = |e: &str, u: &str, behind| Deployment { environment: e.into(), url: u.into(), behind };
        let mut found = Deployed { home: Some("https://example.com".into()), production: vec![s("Production", "https://x1.vercel.app", 0)], previews: vec![("fix".into(), vec![s("Preview – web", "https://w.vercel.app", 1), s("Preview – docs", "https://d.vercel.app", 0)])] };
        let rows = |f: &Deployed| places("app", &[site.clone()], f).into_iter().map(|p| (p.title, p.about)).collect::<Vec<_>>();
        let row = |a: &str, b: &str| (a.to_string(), b.to_string());
        assert_eq!(rows(&found), [row("app on fix", "localhost:3001 · node"), row("Preview of fix: web", "w.vercel.app · 1 commit behind"), row("Preview of fix: docs", "d.vercel.app"), row("Production", "example.com")]);
        found.home = None;
        assert_eq!(rows(&found).last().unwrap(), &row("Production", "x1.vercel.app"));
    }

    #[test]
    fn keeps_the_page() {
        assert_eq!(moved("http://localhost:3000/cart/7?x=1#total", "https://example.com"), "https://example.com/cart/7?x=1#total");
        assert_eq!(moved("http://localhost:3000", "https://example.com"), "https://example.com/");
        assert_eq!(moved("", "http://localhost:3000"), "http://localhost:3000/");
    }

    #[test]
    fn asks_about_the_branches_that_are_here() {
        let q = question("https://github.com/me/app", &["fix/a\"b".into(), "main".into()]).unwrap();
        assert!(q.contains(r#"repository(owner: "me", name: "app")"#) && q.contains(r#"b0: ref(qualifiedName: "refs/heads/fix/a\"b")"#) && q.contains("b1: ref"));
        assert_eq!(q.matches('{').count(), q.matches('}').count());
        assert!(question("https://gitlab.com/me/app", &[]).is_none());
    }
}
