//! What only Vivaldi has: workspaces, stacks, tiles, tabs with a name of their own, web panels, notes and saved sessions.
//! It keeps most of them as JSON beside each tab. Everything else is read as Chrome's is, in moving_chrome.rs.
use crate::moving_sessions::{Group, Own, Session, Tab, Token, Window};
use serde_json::Value;
use std::collections::{BTreeMap, HashMap, HashSet};
use std::path::{Path, PathBuf};

fn file(path: PathBuf) -> Value {
    std::fs::read(path).ok().and_then(|t| serde_json::from_slice(&t).ok()).unwrap_or_default()
}

fn settings(profile: &Path) -> Value {
    file(profile.join("Preferences")).get_mut("vivaldi").map(Value::take).unwrap_or_default()
}

/// Its numbers are times, and are written with a point ("1798121598873.0").
fn number(v: &Value) -> i64 {
    v.as_f64().unwrap_or(0.0) as i64
}

fn words(v: &Value) -> &str {
    v.as_str().map(str::trim).unwrap_or_default()
}

/// The workspaces of a profile in their order, the empty ones too.
pub fn workspaces(profile: &Path) -> Vec<(i64, Own)> {
    listed(&settings(profile)["workspaces"]["list"], &profile.file_name().unwrap_or_default().to_string_lossy())
}

fn listed(list: &Value, profile: &str) -> Vec<(i64, Own)> {
    let one = |w: &Value| {
        let (id, name, emoji) = (number(&w["id"]), words(&w["name"]), words(&w["emoji"]));
        let own = Own { id: format!("workspace:{profile}:{id}"), name: if name.is_empty() { "Workspace".into() } else { name.into() }, icon: (!emoji.is_empty()).then(|| emoji.into()), ..Default::default() };
        (id != 0).then_some((id, own))
    };
    list.as_array().into_iter().flatten().filter_map(one).collect()
}

/// What Vivaldi wrote beside a tab.
pub struct Beside {
    pub workspace: i64,
    /// A stack, when it isn't alone in it.
    pub stack: Option<String>,
    stack_name: String,
    name: String,
    /// The tabs it's next to, and its place there.
    pub tile: Option<String>,
    place: i64,
    /// It's a page in the side panel.
    pub panel: bool,
}

pub fn beside(json: &str) -> Beside {
    let v: Value = serde_json::from_str(json).unwrap_or_default();
    let id = |v: &Value| Some(words(v).to_string()).filter(|s| !s.is_empty());
    Beside {
        workspace: number(&v["workspaceId"]),
        stack: id(&v["group"]),
        stack_name: words(&v["fixedGroupTitle"]).into(),
        name: words(&v["fixedTitle"]).into(),
        tile: id(&v["tiling"]["id"]),
        place: number(&v["tiling"]["index"]),
        panel: id(&v["panelId"]).is_some(),
    }
}

/// Puts what's beside the tabs in the places where Chrome has it: a window for each workspace, stacks as groups, tiles as splits.
pub fn arrange(s: &mut Session, spaces: &[(i64, Own)]) {
    let mut tokens: HashMap<String, Token> = HashMap::new();
    let mut token = |of: String| {
        let n = tokens.len() as u64 + 1;
        *tokens.entry(of).or_insert((n, 0))
    };
    let mut plain: Vec<Window> = Vec::new();
    let mut inside: BTreeMap<usize, Vec<Window>> = spaces.iter().enumerate().map(|(i, w)| (i, vec![Window { own: Some(w.1.clone()), ..Default::default() }])).collect();
    let mut known: HashSet<String> = HashSet::new();
    s.groups.clear();
    for mut w in std::mem::take(&mut s.windows) {
        let mut parts: BTreeMap<Option<usize>, Vec<(Tab, Beside)>> = BTreeMap::new();
        for t in std::mem::take(&mut w.tabs) {
            let b = beside(&t.extra);
            if !b.panel {
                parts.entry(spaces.iter().position(|x| x.0 == b.workspace)).or_default().push((t, b));
            }
        }
        for (space, tabs) in parts {
            let mut stacks: HashMap<(String, bool), (usize, String)> = HashMap::new();
            for (t, b) in &tabs {
                if let Some(g) = &b.stack {
                    let have = stacks.entry((g.clone(), t.pinned)).or_default();
                    have.0 += 1;
                    if have.1.is_empty() {
                        have.1.clone_from(&b.stack_name);
                    }
                }
            }
            // Stacks and tiles that are open in two places are two.
            let place = format!("{}:{space:?}", plain.len());
            let mut put: Vec<(Tab, Option<Token>, i64)> = Vec::new();
            for (mut t, b) in tabs {
                let stack = b.stack.and_then(|g| Some((stacks.get(&(g.clone(), t.pinned)).filter(|x| x.0 > 1)?, g)));
                t.group = stack.map(|((_, name), g)| {
                    let id = token(format!("stack:{place}:{}:{g}", t.pinned));
                    s.groups.entry(id).or_insert_with(|| {
                        let saved = if known.insert(g.clone()) { g } else { String::new() };
                        Group { title: if name.is_empty() { "Stack".into() } else { name.clone() }, saved, ..Default::default() }
                    });
                    id
                });
                t.split = None;
                t.name = b.name;
                let tile = b.tile.map(|id| token(format!("tile:{place}:{}:{:?}:{id}", t.pinned, t.group)));
                put.push((t, tile, b.place));
            }
            // The tabs of a tile needn't be next to each other in the row.
            let mut out: Vec<Tab> = Vec::new();
            let mut done: HashSet<Token> = HashSet::new();
            for i in 0..put.len() {
                let Some(tile) = put[i].1 else {
                    out.push(put[i].0.clone());
                    continue;
                };
                if !done.insert(tile) {
                    continue;
                }
                let mut all: Vec<&(Tab, Option<Token>, i64)> = put.iter().filter(|p| p.1 == Some(tile)).collect();
                all.sort_by_key(|p| p.2);
                let several = all.len() > 1;
                out.extend(all.into_iter().map(|p| {
                    let mut t = p.0.clone();
                    t.split = several.then_some(tile);
                    t
                }));
            }
            let part = Window { tabs: out, own: space.map(|i| spaces[i].1.clone()), ..w.clone() };
            match space {
                Some(i) => inside.entry(i).or_default().push(part),
                None => plain.push(part),
            }
        }
    }
    s.windows = plain.into_iter().chain(inside.into_values().flatten()).collect();
}

/// The person's own web panels: name and address.
pub fn panels(profile: &Path) -> Vec<(String, String)> {
    let own = |url: &str| {
        let host = crate::filters::host_of(url);
        ["vivaldi.com", "vivaldi.net"].iter().any(|h| host == *h || host.ends_with(&format!(".{h}")))
    };
    let one = |p: &Value| Some((words(&p["title"]).to_string(), words(&p["url"]).to_string())).filter(|p| p.1.starts_with("http") && !own(&p.1));
    settings(profile)["panels"]["web"]["elements"].as_array().into_iter().flatten().filter_map(one).collect()
}

/// How many notes there are, but for the ones in the trash.
pub fn notes(profile: &Path) -> usize {
    fn all(n: &Value) -> usize {
        let here = usize::from(n["type"] == "note" && !(words(&n["content"]).is_empty() && words(&n["subject"]).is_empty()));
        here + if n["type"] == "trash" { 0 } else { n["children"].as_array().into_iter().flatten().map(all).sum() }
    }
    all(&file(profile.join("Notes")))
}

/// A session that the person saved: its name, its file, and the workspaces that were there.
pub struct Saved {
    pub name: String,
    pub file: PathBuf,
    pub spaces: Vec<(i64, Own)>,
}

pub fn saved(profile: &Path) -> Vec<Saved> {
    const TRASH: &str = "00000000-0000-5000-a000-000000000003";
    fn all(n: &Value, folder: &Path, out: &mut Vec<Saved>, depth: usize) {
        if words(&n["guid"]) == TRASH || depth > 50 {
            return;
        }
        // Vivaldi saves some by itself, without a name.
        let (name, file) = (words(&n["title"]), words(&n["filename"]));
        if !name.is_empty() && !file.is_empty() && !file.contains(['/', '\\']) {
            out.push(Saved { name: name.into(), file: folder.join(file), spaces: listed(&n["workspaces"], "") });
        }
        n["children"].as_array().into_iter().flatten().for_each(|c| all(c, folder, out, depth + 1));
    }
    let folder = profile.join("Sessions");
    let mut out = Vec::new();
    file(folder.join("sessions.json")).as_array().into_iter().flatten().for_each(|n| all(n, &folder, &mut out, 0));
    out
}

#[cfg(test)]
#[path = "moving_vivaldi_tests.rs"]
mod tests;
