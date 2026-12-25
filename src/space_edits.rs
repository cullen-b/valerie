//! Spaces that somebody makes, renames or removes on their phone (`mobile.space_editing`; SpaceEdits.swift has the phone's side). The
//! phone lists them in its sync file, a computer writes them into the settings (`take_phone_spaces` in space_colors.rs) and
//! says in its own file how far it got. They stay in the phone's file for a month, for computers that slept.
use crate::sync::{DeviceTabs, SyncNode, SyncedSpace};
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, BTreeSet};

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct SpaceEdit {
    /// add | rename | remove
    pub kind: String,
    pub name: String,
    /// Its new name.
    #[serde(skip_serializing_if = "String::is_empty")]
    pub to: String,
    /// Whose sign-ins a new space shares.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub profile: Option<String>,
    pub at: u64,
    /// Some computer has it in the settings, so only a computer's own list of spaces still has to follow.
    pub done: bool,
}

pub fn name_ok(name: &str) -> bool {
    !name.is_empty() && name.trim() == name && name.chars().count() <= 60 && !name.chars().any(char::is_control)
}

fn is(a: &str, b: &str) -> bool {
    a.eq_ignore_ascii_case(b)
}

fn has(names: &[String], name: &str) -> bool {
    names.iter().any(|n| is(n, name))
}

/// The spaces that a config.yaml has, as they're written there.
pub fn spaces_in(config: &str) -> Option<Vec<serde_yaml::Value>> {
    crate::config::Config::merged_shared(config).ok()?.get("spaces")?.as_sequence().cloned()
}

pub fn name_of(space: &serde_yaml::Value) -> String {
    space.get("name").and_then(|n| n.as_str()).unwrap_or_default().to_string()
}

/// Some computer has it in the settings that sync, also when the phone hasn't heard of that yet.
pub fn known(devices: &[DeviceTabs], phone: &str, e: &SpaceEdit) -> bool {
    e.done || devices.iter().any(|d| d.mobile.is_none() && d.took_space_edits.get(phone).is_some_and(|t| *t >= e.at))
}

/// Since when a list of that name can be another space's: when somebody made one with the name on a phone, or else `e` itself.
pub fn since(edits: &[(String, SpaceEdit)], e: &SpaceEdit) -> u64 {
    let gave = |x: &SpaceEdit| (x.kind == "add" && is(&x.name, &e.name)) || (x.kind == "rename" && is(&x.to, &e.name));
    edits.iter().filter(|(_, x)| x.at > e.at && gave(x)).map(|(_, x)| x.at).min().unwrap_or(e.at)
}

/// What a computer does with its own space.
#[derive(Debug, PartialEq)]
pub enum Here {
    Nothing,
    Rename,
    /// The settings came with the new name before the reason, so there's an empty space by that name.
    Replace,
    /// It has both: the one with the new name gets the tabs of both. `own`: that was another space until now.
    Join { own: bool },
    Remove,
}

/// What an edit needs on this computer: a change to the settings, and one to its own list of spaces.
pub struct Look<'a> {
    pub known: bool,
    /// The names in the settings, and in those the other computers had before this sync put this computer's changes on top.
    pub settings: &'a [String],
    pub before: Option<&'a [String]>,
    pub since: u64,
}

pub type Pages = BTreeSet<String>;

pub fn pages(s: &SyncedSpace) -> Pages {
    fn walk(nodes: &[SyncNode], out: &mut Pages) {
        for n in nodes {
            match n {
                SyncNode::Tab { url, .. } => drop(out.insert(url.clone())),
                SyncNode::Folder { children, .. } => walk(children, out),
            }
        }
    }
    let mut out = Pages::new();
    walk(&s.tree, &mut out);
    walk(&s.kept, &mut out);
    out
}

/// Whether a list by the new name is another space than the renamed one: they have nothing in common.
fn is_own(new: &Pages, old: &Pages, there: &Pages) -> bool {
    !new.is_empty() && !(old.is_empty() && there.is_empty()) && new.is_disjoint(old) && new.is_disjoint(there)
}

/// A space here: when its saved tabs last changed, their pages, and whether there's nothing in it at all.
#[derive(Clone, Default)]
pub struct Saved {
    pub at: u64,
    pub pages: Pages,
    pub bare: bool,
}

/// `there`: the list by the new name on the devices that have heard of it.
pub fn plan(e: &SpaceEdit, l: &Look, mine: impl Fn(&str) -> Option<Saved>, spaces: usize, there: &(u64, Pages)) -> (bool, Here) {
    let now = has(l.settings, &e.name);
    // This computer had changed the same lines, and that brought back what another one had written before.
    let undone = l.before.is_some_and(|b| has(b, &e.name) != now);
    // Somebody made another space with the name since.
    let another = |changed: u64| l.known && now && !undone && changed > l.since;
    match e.kind.as_str() {
        "add" => (!now && (!l.known || undone), Here::Nothing),
        "rename" if is(&e.name, &e.to) => (now && !l.known, if mine(&e.name).is_some() { Here::Rename } else { Here::Nothing }),
        "rename" => {
            let here = match (mine(&e.name), mine(&e.to)) {
                (None, _) => Here::Nothing,
                (_, None) => Here::Rename,
                (_, Some(new)) if new.at == 0 && new.bare => Here::Replace,
                _ if !l.known => Here::Join { own: false },
                (Some(old), _) if another(old.at) => Here::Nothing,
                (Some(old), Some(new)) if is_own(&new.pages, &old.pages, &there.1) => Here::Join { own: true },
                (Some(old), Some(new)) if old.at <= new.at.max(there.0) => Here::Remove,
                // Changed on a Valerie that hadn't heard: that comes along.
                _ => Here::Join { own: false },
            };
            // Or it threw out the space that got the name.
            let lost = !now && l.known && l.before.is_some_and(|b| has(b, &e.to)) && !has(l.settings, &e.to);
            ((now && (!l.known || undone)) || lost, here)
        }
        "remove" => {
            let settings = now && (!l.known || undone);
            if settings && l.settings.len() < 2 {
                return (false, Here::Nothing);
            }
            let here = mine(&e.name).is_some_and(|old| !another(old.at)) && spaces > 1;
            (settings, if here { Here::Remove } else { Here::Nothing })
        }
        _ => (false, Here::Nothing),
    }
}

/// The same change to the list of spaces in the settings. `new`: a space to add, as another computer wrote it.
pub fn change(list: &mut Vec<serde_yaml::Value>, e: &SpaceEdit, profile: Option<&str>, new: Option<&serde_yaml::Value>) {
    let name = name_of;
    let taken = list.iter().any(|s| is(&name(s), &e.to) && !is(&name(s), &e.name));
    if let Some(new) = new.filter(|_| e.kind != "remove" && !taken && !list.iter().any(|s| is(&name(s), &e.name))) {
        return list.push(new.clone());
    }
    match e.kind.as_str() {
        "add" => {
            let mut new = serde_yaml::Mapping::new();
            new.insert("name".into(), e.name.as_str().into());
            if let Some(p) = profile {
                new.insert("profile".into(), p.into());
            }
            list.push(new.into());
        }
        "rename" if !taken => {
            for s in list.iter_mut().filter(|s| is(&name(s), &e.name)) {
                s["name"] = e.to.as_str().into();
            }
        }
        _ => list.retain(|s| !is(&name(s), &e.name)),
    }
}

/// Whether a device has heard of `e`. A phone's own file has the old names until a computer has renamed them.
fn took(d: &DeviceTabs, phone: &str, e: &SpaceEdit) -> bool {
    if d.id == phone { e.done || e.kind != "rename" } else { d.took_space_edits.get(phone).is_some_and(|t| *t >= e.at) }
}

/// What a device that has heard of a rename calls the space by now: it can have had more names since.
fn called(d: &DeviceTabs, edits: &[(String, SpaceEdit)], phone: &str, e: &SpaceEdit) -> Option<String> {
    let mut name = e.to.clone();
    for (_, later) in edits.iter().filter(|(p, l)| l.at > e.at && took(d, p, l)) {
        match later.kind.as_str() {
            "rename" if is(&later.name, &name) => name = later.to.clone(),
            "remove" if is(&later.name, &name) => return None,
            _ => {}
        }
    }
    took(d, phone, e).then_some(name)
}

/// The renamed space on the devices that have heard of it: when it last changed, and its pages.
pub fn shared(devices: &[DeviceTabs], edits: &[(String, SpaceEdit)], phone: &str, e: &SpaceEdit) -> (u64, Pages) {
    let list = |d: &DeviceTabs| called(d, edits, phone, e).and_then(|n| d.spaces.iter().find(|s| is(&s.name, &n)).cloned());
    let lists = || devices.iter().filter_map(list);
    (lists().map(|s| s.modified).max().unwrap_or(0), lists().flat_map(|s| pages(&s)).collect())
}

/// The lists that this computer still needs to look at before it joins two spaces. `own`: its space by the new name was another
/// one, so what the others have by that name belongs to the old one here.
pub fn to_join(devices: &[DeviceTabs], edits: &[(String, SpaceEdit)], phone: &str, e: &SpaceEdit, own: bool) -> Vec<DeviceTabs> {
    let one = |d: &DeviceTabs, s: &SyncedSpace| match called(d, edits, phone, e) {
        // Another space can have either name there by now.
        Some(n) => is(&s.name, &n).then(|| SyncedSpace { name: if own { &e.name } else { &e.to }.clone(), ..s.clone() }),
        None => (!took(d, phone, e) && (is(&s.name, &e.name) || (!own && is(&s.name, &e.to)))).then(|| s.clone()),
    };
    devices.iter().map(|d| DeviceTabs { id: d.id.clone(), spaces: d.spaces.iter().filter_map(|s| one(d, s)).collect(), ..Default::default() }).collect()
}

/// Makes the files say what they would if every device had heard of `e`, which this computer has taken. `mine`: its own list
/// by the new name. Once for each edit, in order.
pub fn follow(devices: &mut [DeviceTabs], (phone, e): &(String, SpaceEdit), edits: &[(String, SpaceEdit)], settings: &[String], mine: Pages) {
    let (_, mut there) = shared(devices, edits, phone, e);
    there.extend(mine);
    let since = since(edits, e);
    for d in devices {
        let Some(i) = d.spaces.iter().position(|s| is(&s.name, &e.name)).filter(|_| !took(d, phone, e)) else { continue };
        // A Valerie that can't follow takes a new space with the name for the old one.
        let another = has(settings, &e.name) && d.spaces[i].modified > since;
        match e.kind.as_str() {
            "remove" if !another => d.spaces.retain(|s| !is(&s.name, &e.name)),
            "rename" if name_ok(&e.to) => match d.spaces.iter().position(|s| is(&s.name, &e.to)).filter(|k| *k != i) {
                None => d.spaces[i].name = e.to.clone(),
                // Empty, or a space of its own that it joins with this one once it has heard.
                Some(k) if d.spaces[k].modified == 0 || (!another && is_own(&pages(&d.spaces[k]), &pages(&d.spaces[i]), &there)) => {
                    d.spaces[i].name = e.to.clone();
                    d.spaces.remove(k);
                }
                // A Valerie from before this has the old one next to the new one. What it changed there comes along once it's updated.
                Some(_) if !another => {
                    d.spaces.remove(i);
                }
                Some(_) => {}
            },
            _ => {}
        }
    }
}

/// All edits in phones' files, in the order they were done.
pub fn all(devices: &[DeviceTabs]) -> Vec<(String, SpaceEdit)> {
    let mut all: Vec<_> = devices.iter().filter(|d| d.mobile.is_some() && !d.id.is_empty()).flat_map(|d| d.space_edits.iter().map(|e| (d.id.clone(), e.clone()))).collect();
    all.sort_by_key(|(_, e)| e.at);
    all
}

/// A computer that sync is new to joins what's there now. What the phones did before isn't about its own spaces.
pub fn join(devices: &[DeviceTabs], took: &mut BTreeMap<String, u64>) {
    for (phone, e) in all(devices) {
        if known(devices, &phone, &e) {
            let t = took.entry(phone).or_default();
            *t = e.at.max(*t);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::state::{Space, State};

    const PHONE: &str = r#"{"device":"iPhone","id":"p","updated":5,"mobile":{"name":"Mobile"},"spaces":[
        {"name":"Work","pinned":[],"tabs":[],"tree":[{"type":"tab","title":"Wiki","url":"https://wiki.example.com/","custom_title":null}],"modified":7}],
        "space_edits":[{"kind":"rename","name":"Work","to":"Job","at":10},{"kind":"remove","name":"Yard","at":11},{"kind":"add","name":"Trips","profile":"Work","at":12},7]}"#;

    fn file(id: &str, names: &[&str]) -> DeviceTabs {
        let spaces = names.iter().map(|n| serde_json::from_value(serde_json::json!({ "name": n, "pinned": [], "tabs": [], "modified": 3 })).unwrap()).collect();
        DeviceTabs { id: id.into(), spaces, ..Default::default() }
    }

    fn names(d: &DeviceTabs) -> Vec<&str> {
        d.spaces.iter().map(|s| s.name.as_str()).collect()
    }

    fn edit(kind: &str, name: &str, to: &str, at: u64, done: bool) -> SpaceEdit {
        SpaceEdit { kind: kind.into(), name: name.into(), to: to.into(), at, done, ..Default::default() }
    }

    fn list(names: &[&str]) -> Vec<String> {
        names.iter().map(|n| n.to_string()).collect()
    }

    #[test]
    fn only_phones_ask_and_in_order() {
        let phone: DeviceTabs = serde_json::from_str(PHONE).unwrap();
        assert_eq!(all(&[phone.clone()]).iter().map(|(_, e)| e.kind.as_str()).collect::<Vec<_>>(), ["rename", "remove", "add"]);
        assert!(all(&[DeviceTabs { space_edits: phone.space_edits.clone(), ..file("m", &[]) }]).is_empty());
        // A computer that joins counts what another one took as its own, and the rest as new.
        let took = DeviceTabs { took_space_edits: [("p".to_string(), 11)].into(), ..file("m", &[]) };
        let mut mine = BTreeMap::new();
        join(&[phone, took], &mut mine);
        assert_eq!(mine, [("p".to_string(), 11)].into());
    }

    fn page(name: &str) -> Pages {
        [format!("https://{name}.example.com/")].into()
    }

    #[test]
    fn what_a_computer_does() {
        // The names in the settings, those before this sync, and this computer's own spaces with when they changed.
        let ask = |e: &SpaceEdit, settings: &[&str], before: &[&str], mine: &[(&str, u64)], best: u64| {
            let (s, b) = (list(settings), list(before));
            let look = Look { known: e.done, settings: &s, before: Some(&b), since: e.at };
            let saved = |n: &str| mine.iter().find(|m| is(m.0, n)).map(|m| Saved { at: m.1, pages: page("wiki"), bare: m.1 == 0 });
            plan(e, &look, saved, mine.len(), &(best, page("wiki")))
        };
        let (new, old) = (edit("rename", "Work", "Job", 10, false), edit("rename", "Work", "Job", 10, true));
        assert_eq!(ask(&new, &["Home", "Work"], &["Home", "Work"], &[("Home", 1), ("Work", 5)], 0), (true, Here::Rename));
        // A Job of its own keeps its tabs.
        assert_eq!(ask(&new, &["Work", "Job"], &["Work"], &[("Work", 5), ("Job", 3)], 0), (true, Here::Join { own: false }));
        // Another computer did it: only the list here follows, also when there's a new Work by now.
        assert_eq!(ask(&old, &["Home", "Job"], &["Home", "Job"], &[("Work", 5), ("Job", 0)], 5), (false, Here::Replace));
        assert_eq!(ask(&old, &["Job", "Work"], &["Job", "Work"], &[("Work", 5)], 5), (false, Here::Rename));
        // This computer's own lines won and brought the old name back.
        assert_eq!(ask(&old, &["Home", "Work"], &["Home", "Job"], &[("Work", 5)], 5), (true, Here::Rename));
        assert_eq!(ask(&old, &["Home"], &["Home", "Job"], &[("Work", 5)], 5), (true, Here::Rename));
        assert_eq!(ask(&old, &["Home"], &["Home"], &[("Work", 5)], 5), (false, Here::Rename), "removed since");
        // A Valerie from before this kept the old space next to the new one.
        assert_eq!(ask(&old, &["Home", "Job"], &["Home", "Job"], &[("Work", 5), ("Job", 7)], 7), (false, Here::Remove));
        assert_eq!(ask(&old, &["Home", "Job"], &["Home", "Job"], &[("Work", 9), ("Job", 7)], 7), (false, Here::Join { own: false }), "with what changed there since");
        // This one slept, and has a Job of its own that has nothing to do with it, whichever is newer.
        for job in [3, 9] {
            let mine = |n: &str| Some(if n == "Work" { Saved { at: 5, pages: page("wiki"), bare: false } } else { Saved { at: job, pages: page("own"), bare: false } });
            let s = list(&["Home", "Job"]);
            assert_eq!(plan(&old, &Look { known: true, settings: &s, before: Some(&s), since: 10 }, mine, 3, &(7, page("wiki"))), (false, Here::Join { own: true }));
        }
        assert_eq!(ask(&edit("rename", "work", "Work", 10, false), &["work"], &["work"], &[("work", 9)], 0), (true, Here::Rename));

        let (new, old) = (edit("remove", "Work", "", 10, false), edit("remove", "Work", "", 10, true));
        assert_eq!(ask(&new, &["Home", "Work"], &["Home", "Work"], &[("Home", 1), ("Work", 5)], 0), (true, Here::Remove));
        assert_eq!(ask(&new, &["Work"], &["Work"], &[("Home", 1), ("Work", 5)], 0), (false, Here::Nothing), "the last one stays");
        assert_eq!(ask(&old, &["Home", "Work"], &["Home", "Work"], &[("Home", 1), ("Work", 5)], 0), (false, Here::Remove));
        assert_eq!(ask(&old, &["Home", "Work"], &["Home", "Work"], &[("Home", 1), ("Work", 12)], 0), (false, Here::Nothing), "that's another one");
        assert_eq!(ask(&old, &["Home", "Work"], &["Home"], &[("Home", 1), ("Work", 12)], 0), (true, Here::Remove));

        let (new, old) = (edit("add", "Trips", "", 10, false), edit("add", "Trips", "", 10, true));
        assert_eq!(ask(&new, &["Home"], &["Home"], &[], 0), (true, Here::Nothing));
        assert_eq!(ask(&old, &["Home"], &["Home"], &[], 0), (false, Here::Nothing), "removed since");
        assert_eq!(ask(&old, &["Home"], &["Home", "Trips"], &[], 0), (true, Here::Nothing), "lost in the merge");
    }

    #[test]
    fn the_settings_follow() {
        let after = |e: &SpaceEdit| {
            let mut l = serde_yaml::from_str::<Vec<serde_yaml::Value>>("[{name: Home}, {name: Work, icon: W}, {name: Yard}]").unwrap();
            change(&mut l, e, Some("Home"), None);
            serde_json::to_string(&l).unwrap()
        };
        assert_eq!(after(&edit("add", "Trips", "", 1, false)), r#"[{"name":"Home"},{"name":"Work","icon":"W"},{"name":"Yard"},{"name":"Trips","profile":"Home"}]"#);
        assert_eq!(after(&edit("rename", "Work", "Job", 1, false)), r#"[{"name":"Home"},{"name":"Job","icon":"W"},{"name":"Yard"}]"#);
        assert_eq!(after(&edit("rename", "Work", "yard", 1, false)), r#"[{"name":"Home"},{"name":"Yard"}]"#);
        assert_eq!(after(&edit("remove", "Work", "", 1, false)), r#"[{"name":"Home"},{"name":"Yard"}]"#);
        let theirs = spaces_in("spaces: [{ name: A }, { name: Job, icon: J }]").unwrap();
        let mut mine = theirs[..1].to_vec();
        change(&mut mine, &edit("rename", "Work", "Job", 1, true), None, Some(&theirs[1]));
        assert_eq!(mine, theirs, "it comes back with its icon");
        assert!(spaces_in("").is_some_and(|l| !l.is_empty()), "settings without spaces have the standard ones");
    }

    #[test]
    fn old_files_dont_bring_spaces_back() {
        let phone: DeviceTabs = serde_json::from_str(PHONE).unwrap();
        let took = DeviceTabs { took_space_edits: [("p".to_string(), 12)].into(), ..file("awake", &["Job", "Yard"]) };
        let mut older = file("older", &["Work", "Yard", "Job"]);
        older.spaces[2].modified = 9;
        let mut all_files = [phone, file("asleep", &["Work", "Yard", "Home"]), took, older];
        // This computer followed the changes.
        let mut s = State::default();
        s.spaces = vec![Space { name: "Job".into(), ..Default::default() }];
        let edits = all(&all_files);
        for e in &edits {
            follow(&mut all_files, e, &edits, &list(&["Home", "Job", "Trips"]), Pages::new());
        }
        assert_eq!((names(&all_files[0]), names(&all_files[1])), (vec!["Job"], vec!["Job", "Home"]));
        // Somebody made a new Yard on the one that had heard of it.
        assert_eq!(names(&all_files[2]), ["Job", "Yard"]);
        // A Valerie from before this has the old space and the new one.
        assert_eq!(names(&all_files[3]), ["Job"]);
        s.apply_remote(&all_files[..3]);
        assert_eq!(s.spaces.iter().map(|s| (s.name.as_str(), s.pinned.len())).collect::<Vec<_>>(), [("Job", 1)]);
    }

    #[test]
    fn a_space_of_its_own_waits_until_it_has_heard() {
        let phone: DeviceTabs = serde_json::from_str(PHONE).unwrap();
        let edits = all(&[phone]);
        let tab = |n: &str| SyncNode::Tab { title: n.into(), url: format!("https://{n}.example.com/"), custom_title: None };
        let mut asleep = file("asleep", &["Work", "Job"]);
        (asleep.spaces[0].tree, asleep.spaces[1].tree, asleep.spaces[1].modified) = (vec![tab("wiki")], vec![tab("own")], 99);
        let mut files = [asleep];
        follow(&mut files, &edits[0], &edits, &list(&["Home", "Job"]), page("wiki"));
        assert_eq!(files[0].spaces.iter().map(|s| (s.name.as_str(), pages(s))).collect::<Vec<_>>(), [("Job", page("wiki"))]);
    }

    #[test]
    fn a_space_is_found_by_the_name_it_has_now() {
        let edits: Vec<_> = [edit("rename", "Work", "Job", 10, true), edit("rename", "Job", "Client", 11, true), edit("add", "Work", "", 12, true)].map(|e| ("p".to_string(), e)).into();
        let took = |at: u64, names: &[&str]| DeviceTabs { took_space_edits: [("p".to_string(), at)].into(), ..file("m", names) };
        let found = |d: DeviceTabs, own: bool| to_join(&[d], &edits, "p", &edits[0].1, own)[0].spaces.iter().map(|s| s.name.clone()).collect::<Vec<_>>();
        assert_eq!(found(took(12, &["Home", "Client", "Work", "Job"]), true), ["Work"]);
        assert_eq!(found(took(12, &["Client"]), false), ["Job"]);
        assert_eq!(found(took(10, &["Job", "Work"]), true), ["Work"]);
        assert_eq!((found(file("old", &["Work", "Job"]), true), found(file("old", &["Work", "Job"]), false)), (vec!["Work".to_string()], vec!["Work".to_string(), "Job".to_string()]));
        assert_eq!(shared(&[took(12, &["Client", "Job"])], &edits, "p", &edits[0].1).0, 3);
        assert_eq!(shared(&[took(12, &["Job"])], &edits, "p", &edits[0].1).0, 0);
    }

    #[test]
    fn two_spaces_become_one() {
        let mut s = State::default();
        s.spaces = vec![Space { name: "Work".into(), today: vec![1], pinned_modified: 5, ..Default::default() }, Space { name: "Job".into(), today: vec![2], pinned_modified: u64::MAX - 9, ..Default::default() }];
        s.join_spaces(0, 1);
        assert_eq!((s.spaces[1].today.clone(), s.spaces[1].pinned_modified), (vec![2, 1], u64::MAX - 8));
    }

    #[test]
    fn names_are_one_plain_line() {
        assert!(name_ok("Côte d’Azur 🏖"));
        assert!(["", " a", "a\nb", &"x".repeat(61)].iter().all(|n| !name_ok(n)));
    }
}
