//! The "Pull Requests" list: yours and the ones that wait for your review, with their checks, asked from GitHub's gh
//! command (`pull_requests`, `projects.pull_requests`). A child of app.rs (declared there) so it can use the App.
use super::{local_sites::same_side, send, App, UserEvent};
use crate::projects;
use serde_json::{json, Value};
use std::process::Command as Program;

#[derive(Debug, Clone, PartialEq)]
pub struct PullRequest {
    url: String,
    title: String,
    /// What's worth knowing at a glance: "app #7 · Checks failed".
    about: String,
}

/// The lists in projects.pull_requests, as GitHub searches.
pub const LISTS: &[(&str, &str)] = &[("to_review", "review-requested:@me"), ("mine", "author:@me")];

fn question(lists: &[&(&str, &str)]) -> String {
    const PARTS: &str = "nodes { ... on PullRequest { url title number isDraft reviewDecision mergeable repository { name } commits(last: 1) { nodes { commit { statusCheckRollup { state } } } } } }";
    let parts: String = lists.iter().map(|(name, who)| format!("{name}: search(type: ISSUE, first: 40, query: \"is:pr is:open archived:false sort:updated {who}\") {{ {PARTS} }} ")).collect();
    format!("query {{ {parts}}}")
}

fn about(p: &Value, list: &str) -> String {
    let checks = match p["commits"]["nodes"][0]["commit"]["statusCheckRollup"]["state"].as_str() {
        Some("SUCCESS") => "Checks passed",
        Some("FAILURE" | "ERROR") => "Checks failed",
        Some("PENDING" | "EXPECTED") => "Checks running",
        _ => "",
    };
    let review = match p["reviewDecision"].as_str() {
        _ if list == "to_review" => "Waits for your review",
        _ if p["isDraft"] == true => "Draft",
        Some("APPROVED") => "Approved",
        Some("CHANGES_REQUESTED") => "Changes requested",
        Some("REVIEW_REQUIRED") => "Waits for a review",
        _ => "",
    };
    let conflicts = if p["mergeable"] == "CONFLICTING" { "Has conflicts" } else { "" };
    let place = format!("{} #{}", p["repository"]["name"].as_str().unwrap_or_default(), p["number"]);
    [place.as_str(), review, checks, conflicts].into_iter().filter(|s| !s.is_empty()).collect::<Vec<_>>().join(" · ")
}

/// GitHub's answer, one of each pull request, in the order of `lists`.
fn read(answer: &str, lists: &[&(&str, &str)]) -> Option<Vec<PullRequest>> {
    let v: Value = serde_json::from_str(answer).ok()?;
    let data = v["data"].as_object()?;
    let mut out: Vec<PullRequest> = Vec::new();
    for (name, _) in lists {
        for p in data.get(*name).and_then(|l| l["nodes"].as_array()).into_iter().flatten() {
            let Some(url) = p["url"].as_str().filter(|u| u.starts_with("https://")) else { continue };
            if !out.iter().any(|o| o.url == url) {
                out.push(PullRequest { url: url.into(), title: p["title"].as_str().unwrap_or(url).into(), about: about(p, name) });
            }
        }
    }
    Some(out)
}

impl App {
    /// The command `pull_requests`.
    pub(super) fn list_pull_requests(&mut self) {
        let lists: Vec<_> = self.config.projects.pull_requests.iter().filter_map(|w| LISTS.iter().find(|(n, _)| n == w)).collect();
        if lists.is_empty() {
            return self.toast("projects.pull_requests in config.yaml names no list");
        }
        let p = self.proxy.clone();
        std::thread::spawn(move || {
            let answer = projects::output(Program::new("gh").args(["api", "graphql", "-f", &format!("query={}", question(&lists))]), 15);
            let found = answer.as_deref().and_then(|a| read(a, &lists));
            if found.is_none() {
                crate::log::line("projects", format!("gh gave no list of pull requests ({})", if answer.is_some() { "it answered something else" } else { "it isn't there, or took too long" }));
            }
            send(&p, UserEvent::PullRequests(found))
        });
    }

    pub(super) fn show_pull_requests(&mut self, found: Option<Vec<PullRequest>>) {
        let Some(found) = found else {
            return self.toast("GitHub didn't answer. This asks its gh command: run “gh auth login” in a terminal once");
        };
        if found.is_empty() {
            return self.toast("No open pull requests");
        }
        let here = self.state.active_space;
        let items: Vec<Value> = found
            .iter()
            .map(|p| {
                let open = self.state.tabs.values().filter(|t| same_side(&t.url, &p.url)).max_by_key(|t| (self.state.space_of(t.id) == Some(here), t.last_active));
                let (kind, cmd) = match open {
                    Some(t) => ("tab", json!({ "cmd": "activate_tab", "tab": t.id })),
                    None => ("local", json!({ "cmd": "new_tab", "url": p.url })),
                };
                json!({ "kind": kind, "title": self.covered(&p.title), "sub": self.covered(&p.about), "cmd": cmd, "favicon": open.and_then(|t| t.favicon.clone()) })
            })
            .collect();
        self.open_list("Your pull requests", items);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_what_needs_you_first() {
        let pr = |n: u32, extra: Value| {
            let mut p = json!({ "url": format!("https://github.com/me/app/pull/{n}"), "title": format!("PR {n}"), "number": n, "isDraft": false, "reviewDecision": null, "mergeable": "MERGEABLE", "repository": { "name": "app" }, "commits": { "nodes": [{ "commit": { "statusCheckRollup": null } }] } });
            p.as_object_mut().unwrap().extend(extra.as_object().unwrap().clone());
            p
        };
        let checks = |s: &str| json!([{ "commit": { "statusCheckRollup": { "state": s } } }]);
        let answer = json!({ "data": {
            "mine": { "nodes": [pr(1, json!({ "reviewDecision": "APPROVED", "commits": { "nodes": checks("SUCCESS") } })), pr(2, json!({ "isDraft": true, "mergeable": "CONFLICTING", "commits": { "nodes": checks("FAILURE") } })), {}, pr(3, json!({}))] },
            "to_review": { "nodes": [pr(9, json!({ "reviewDecision": "REVIEW_REQUIRED", "commits": { "nodes": checks("PENDING") } })), pr(1, json!({}))] } } });
        let lists: Vec<_> = LISTS.iter().collect();
        let got = read(&answer.to_string(), &lists).unwrap();
        let rows: Vec<_> = got.iter().map(|p| (p.title.as_str(), p.about.as_str())).collect();
        assert_eq!(rows, [("PR 9", "app #9 · Waits for your review · Checks running"), ("PR 1", "app #1 · Waits for your review"), ("PR 2", "app #2 · Draft · Checks failed · Has conflicts"), ("PR 3", "app #3")]);
        assert!(read("", &lists).is_none() && read(r#"{"message":"Bad credentials"}"#, &lists).is_none());
        assert_eq!(read(&json!({ "data": { "mine": { "nodes": [] } } }).to_string(), &lists), Some(vec![]));
    }

    #[test]
    fn asks_only_for_the_lists_you_want() {
        let q = question(&[&LISTS[1]]);
        assert!(q.contains("author:@me") && !q.contains("review-requested") && q.matches('{').count() == q.matches('}').count());
    }
}
