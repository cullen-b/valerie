use super::*;
use crate::moving_arc::tests::found;

fn here() -> Here {
    let sc = |n: &str| SpaceConfig { name: n.into(), profile: Some(n.into()), theme: None, icon: None, folder: None, settings: None };
    Here { profiles: vec!["Personal".into(), "School".into(), "Work".into()], spaces: vec![sc("Personal"), sc("School"), sc("Work")], split_max: 4, ..Default::default() }
}

/// As Valerie is right after it was installed.
fn new_state() -> State {
    let mut s = State::default();
    for n in ["Personal", "School", "Work"] {
        s.spaces.push(Space { name: n.into(), ..Default::default() });
    }
    s
}

fn own_tab(s: &mut State, space: usize, url: &str) -> TabId {
    let id = s.new_id();
    s.tabs.insert(id, Tab { id, url: url.into(), title: "Mine".into(), ..Default::default() });
    s.spaces[space].pinned.push(Node::Tab { id });
    id
}

fn picture(s: &State) -> Vec<(String, Vec<String>, usize)> {
    s.spaces
        .iter()
        .map(|sp| {
            let mut lines = Vec::new();
            shown(s, &sp.pinned, 0, &mut lines);
            lines.extend(sp.today.iter().map(|t| format!("open {}", s.tabs[t].url)));
            (sp.name.clone(), lines, sp.splits.len())
        })
        .collect()
}

fn pages(all: Vec<Visited>) -> Vec<(String, Vec<Visited>)> {
    vec![("Default".into(), all)]
}

fn all(s: &mut State, h: &Here, f: &Found, before: Option<Record>) -> Record {
    apply(s, h, f, &Choices::default(), before, 1000).unwrap()
}

#[test]
fn a_new_valerie_looks_like_arc() {
    let (mut s, h, f) = (new_state(), here(), found());
    let r = all(&mut s, &h, &f, None);
    let p = picture(&s);
    assert_eq!(p.iter().map(|x| x.0.as_str()).collect::<Vec<_>>(), ["Home", "Work", "Personal"]);
    assert_eq!(
        p[0].1,
        ["0 https://mail.example/ ", "0 https://a.example/ My A", "0 folder Docs", "1 https://b.example/ ", "1 folder Docs", "2 https://c.example/ ", "1 folder Folder", "0 https://left.example/ ", "0 https://right.example/ ", "0 https://a.example/ ", "open https://open.example/"]
    );
    assert_eq!((p[0].2, p[1].1.as_slice()), (1, ["0 https://mail.example/ ".to_string(), "0 https://work.example/ ".into()].as_slice()));
    assert_eq!((r.receipt.here, r.receipt.found), (f.sidebar(), f.sidebar()));
    // Each space signs in with the profile it had.
    assert_eq!(r.receipt.places, [("Home".into(), "Personal".into()), ("Work".into(), "Work".into()), ("Personal".to_string(), "Personal".to_string())]);
    assert!(r.overlay.replace && r.overlay.profiles.is_empty());
    assert_eq!(r.overlay.spaces[0].icon.as_deref(), Some("🪐"));
}

#[test]
fn importing_again_brings_only_what_is_new_and_never_what_was_removed() {
    let (mut s, h, mut f) = (new_state(), here(), found());
    let r = all(&mut s, &h, &f, None);
    let before = picture(&s);
    let r = all(&mut s, &h, &f, Some(r));
    assert_eq!(picture(&s), before);
    let gone = r.seen["b"];
    s.close_tab(gone, |_| false);
    f.spaces[0].pinned.push(Item::Tab { id: "new".into(), url: "https://new.example/".into(), title: "New".into(), name: None });
    if let Item::Folder { children, .. } = &mut f.spaces[0].pinned[1] {
        children.push(Item::Tab { id: "new2".into(), url: "https://new2.example/".into(), title: "".into(), name: None });
    }
    f.raw.tabs += 2;
    let r = all(&mut s, &h, &f, Some(r));
    let lines = &picture(&s)[0].1;
    assert!(!lines.iter().any(|l| l.contains("b.example")), "{lines:?}");
    assert!(lines.contains(&"0 https://new.example/ ".to_string()) && lines.contains(&"1 https://new2.example/ ".to_string()), "{lines:?}");
    assert_eq!(r.receipt.skipped, 1);
    assert!(!r.receipt.everything());
    // A whole space that was removed stays away too, until there's something new in it.
    let i = s.space_index("Work").unwrap();
    s.spaces.remove(i);
    let r = all(&mut s, &h, &f, Some(r));
    assert!(s.space_index("Work").is_none());
    f.spaces[1].pinned.push(Item::Tab { id: "new3".into(), url: "https://new3.example/".into(), title: "".into(), name: None });
    f.raw.tabs += 1;
    all(&mut s, &h, &f, Some(r));
    assert_eq!(picture(&s).into_iter().find(|p| p.0 == "Work").unwrap().1, ["0 https://new3.example/ "]);
}

/// The tabs were loose the first time and are in a new group now.
#[test]
fn a_group_of_tabs_that_are_here_already_leaves_no_empty_folder() {
    let (mut s, h, mut f) = (new_state(), here(), found());
    let r = all(&mut s, &h, &f, None);
    let before = picture(&s);
    let open = std::mem::take(&mut f.spaces[0].open);
    f.spaces[0].open = vec![Item::Folder { id: "g".into(), name: "Group".into(), children: open }];
    f.raw.folders += 1;
    let r = all(&mut s, &h, &f, Some(r));
    assert_eq!((picture(&s), r.receipt.here.folders), (before, r.receipt.found.folders));
    // With something new in it, the folder is worth making.
    if let Item::Folder { children, .. } = &mut f.spaces[0].open[0] {
        children.push(Item::Tab { id: "late".into(), url: "https://late.example/".into(), title: String::new(), name: None });
    }
    f.raw.tabs += 1;
    all(&mut s, &h, &f, Some(r));
    assert!(picture(&s)[0].1.windows(2).any(|w| w == ["0 folder Group", "1 https://late.example/ "]));
}

/// Its passwords and bookmarks belong to it, so they stay away with its last space.
#[test]
fn a_profile_without_any_of_its_spaces_stays_out() {
    let (mut s, h, mut f) = (new_state(), here(), found());
    let work = f.spaces[1].profile.clone();
    f.bookmarks = vec![(work.clone(), vec![Item::Tab { id: "m".into(), url: "https://m.example/".into(), title: "M".into(), name: None }])];
    let skip: BTreeSet<String> = f.spaces.iter().filter(|x| x.profile == work).map(|x| x.id.clone()).collect();
    let r = apply(&mut s, &h, &f, &Choices { skip_spaces: skip, ..Default::default() }, None, 1).unwrap();
    assert!(!r.profiles.contains_key(&work) && r.receipt.bookmarks == 0);
    assert!(!picture(&s).iter().any(|p| p.1.iter().any(|l| l.contains("m.example"))));
}

#[test]
fn a_space_with_tabs_of_your_own_is_never_mixed_in() {
    let (mut s, mut h, f) = (new_state(), here(), found());
    own_tab(&mut s, 2, "https://mine.example/");
    h.used_profiles = ["Work".to_string()].into();
    let mine = picture(&s);
    let r = all(&mut s, &h, &f, None);
    let p = picture(&s);
    assert_eq!(&p[..3], &[("Personal".to_string(), vec!["0 https://x.example/ ".to_string()], 0), mine[1].clone(), mine[2].clone()]);
    assert_eq!(p[3..].iter().map(|x| x.0.as_str()).collect::<Vec<_>>(), ["Home", "Work (Arc)"]);
    // Two accounts never share a profile either.
    assert_eq!((r.profiles["Profile 1"].as_str(), r.overlay.profiles.as_slice()), ("Work (Arc)", ["Work (Arc)".to_string()].as_slice()));
}

#[test]
fn undo_puts_everything_back() {
    for busy in [false, true] {
        let (mut s, h, mut f) = (new_state(), here(), found());
        if busy {
            own_tab(&mut s, 0, "https://mine.example/");
        }
        s.history = vec![HistoryEntry { url: "https://a.example/".into(), title: "A".into(), visits: 1, last: 5 }];
        f.history = pages(vec![Visited { url: "https://z.example/".into(), title: "Z".into(), visits: 2, last: 9 }, Visited { url: "https://a.example/".into(), title: "A".into(), visits: 7, last: 8 }]);
        let was = (picture(&s), s.tabs.len(), serde_json::to_string(&s.history).unwrap(), serde_json::to_string(&s.spaces).unwrap());
        let mut r = all(&mut s, &h, &f, None);
        assert_eq!((s.history.len(), s.history[1].visits, r.receipt.history), (2, 7, 2));
        let (gone, profiles) = undo(&mut s, &mut r, &[], false);
        assert_eq!((gone.len(), profiles.len()), (11, 0));
        assert_eq!((picture(&s), s.tabs.len(), serde_json::to_string(&s.history).unwrap(), serde_json::to_string(&s.spaces).unwrap()), was, "busy: {busy}");
        assert!(r.seen.is_empty() && r.overlay.is_empty() && s.held_spaces.is_empty());
        // And it can come again.
        assert_eq!(all(&mut s, &h, &f, Some(r)).receipt.here, f.sidebar());
    }
}

#[test]
fn undo_leaves_your_own_tab_with_its_space_and_profile() {
    let (mut s, mut h, f) = (new_state(), here(), found());
    h.used_profiles = ["Work".to_string()].into();
    let mut r = all(&mut s, &h, &f, None);
    let i = s.space_index("Work").unwrap();
    own_tab(&mut s, i, "https://mine.example/");
    let open = s.spaces[0].today[0];
    let t = s.tabs.get_mut(&open).unwrap();
    (t.url, t.imported) = ("https://went-on.example/".into(), false);
    let (_, unused) = undo(&mut s, &mut r, &[], false);
    let p = picture(&s);
    assert!(p.contains(&("Work".to_string(), vec!["0 https://mine.example/ ".to_string()], 0)), "{p:?}");
    assert!(p.contains(&("Home".to_string(), vec!["open https://went-on.example/".to_string()], 0)), "{p:?}");
    assert!(unused.is_empty() && r.overlay.profiles == ["Work (Arc)"]);
    assert_eq!(r.overlay.spaces.iter().map(|s| s.name.as_str()).collect::<Vec<_>>(), ["Home", "Work"]);
}

#[test]
fn the_older_importers_spaces_are_filled_in_and_not_doubled() {
    let (mut s, mut h, f) = (new_state(), here(), found());
    h.own_spaces = true;
    s.spaces[1].name = "Home".into();
    h.spaces[1].name = "Home".into();
    for u in ["https://a.example/", "https://left.example/", "https://right.example/", "https://c.example/", "https://b.example/", "https://mine.example/"] {
        own_tab(&mut s, 1, u);
    }
    let r = all(&mut s, &h, &f, None);
    let lines = &picture(&s).into_iter().find(|p| p.0 == "Home").unwrap().1;
    let times = |u: &str| lines.iter().filter(|l| l.contains(u)).count();
    assert_eq!((times("//left."), times("//b."), times("//a."), times("//open."), times("//mine."), times("mail")), (1, 1, 2, 1, 1, 1), "{lines:?}");
    assert_eq!(r.profiles["Default"], "School", "the space keeps the profile it has");
}

#[test]
fn nothing_changes_when_the_check_fails() {
    let (mut s, h, mut f) = (new_state(), here(), found());
    own_tab(&mut s, 0, "https://mine.example/");
    let was = serde_json::to_string(&s).unwrap();
    // The same id twice: one of them can't be put anywhere.
    let again = f.spaces[1].pinned[0].clone();
    f.spaces[0].pinned.push(again);
    assert!(apply(&mut s, &h, &f, &Choices::default(), None, 1).is_err());
    assert_eq!(serde_json::to_string(&s).unwrap(), was);
}

#[test]
fn what_could_not_be_read_is_said_and_the_rest_comes() {
    let (mut s, h, mut f) = (new_state(), here(), found());
    (f.raw.tabs, f.raw.folders) = (f.raw.tabs + 2, f.raw.folders + 1);
    let r = all(&mut s, &h, &f, None);
    assert!(r.receipt.left.iter().any(|l| l.what == "2 tabs") && r.receipt.left.iter().any(|l| l.what == "1 folder"));
    assert!(r.receipt.here == f.sidebar() && !r.receipt.everything());
    // Nothing at all isn't an import.
    f.spaces.iter_mut().for_each(|s| (s.pinned, s.open) = Default::default());
    f.favorites.clear();
    assert!(apply(&mut new_state(), &h, &f, &Choices::default(), None, 1).is_err());
}

#[test]
fn groups_of_open_tabs_are_folders_and_a_row_of_favorites_has_none() {
    let folder = |id: &str, url: &str| Item::Folder { id: id.into(), name: id.into(), children: vec![Item::Tab { id: format!("{id}-t"), url: url.into(), title: "".into(), name: None }] };
    let (mut s, mut h, mut f) = (new_state(), here(), found());
    h.favorites_row = true;
    f.spaces[0].open.push(folder("G", "https://g.example/"));
    f.favorites[1].1.push(folder("T", "https://t.example/"));
    (f.raw.tabs, f.raw.folders) = (f.raw.tabs + 2, f.raw.folders + 2);
    let r = all(&mut s, &h, &f, None);
    let home = &picture(&s)[0].1;
    assert_eq!((&home[..2], &home[home.len() - 3..]), (["0 folder T".to_string(), "1 https://t.example/ ".into()].as_slice(), ["0 folder G".to_string(), "1 https://g.example/ ".into(), "open https://open.example/".into()].as_slice()));
    assert_eq!((s.favorites.len(), r.receipt.here), (1, f.sidebar()));
}

#[test]
fn what_you_leave_out_stays_out() {
    let (mut s, h, mut f) = (new_state(), here(), found());
    f.bookmarks = vec![("Default".into(), vec![Item::Tab { id: "m".into(), url: "https://m.example/".into(), title: "M".into(), name: None }])];
    let c = Choices { skip_spaces: ["S2".to_string()].into(), open_tabs: false, favorites: false, bookmarks: true, history: false, join: [("Default".to_string(), "School".to_string())].into(), ..Default::default() };
    let r = apply(&mut s, &h, &f, &c, None, 1).unwrap();
    assert_eq!(picture(&s).iter().map(|p| p.0.as_str()).collect::<Vec<_>>(), ["Home", "Personal"]);
    assert!(picture(&s)[0].1.ends_with(&["0 folder Arc Bookmarks".to_string(), "1 https://m.example/ ".into()]));
    assert_eq!((r.profiles["Default"].as_str(), r.receipt.bookmarks, r.receipt.everything()), ("School", 1, false));
}

#[test]
fn open_tabs_are_not_cleared_away_before_you_have_seen_them() {
    let (mut s, h, f) = (new_state(), here(), found());
    all(&mut s, &h, &f, None);
    let open = s.spaces[0].today[0];
    assert!(s.old_tabs(60, 1_000_000).is_empty());
    s.tabs.get_mut(&open).unwrap().imported = false;
    assert_eq!(s.old_tabs(60, 1_000_000), [open]);
}

#[test]
fn history_never_pushes_out_your_own() {
    let (mut s, h, mut f) = (new_state(), here(), found());
    s.limits.history = 3;
    let page = |n: u64| HistoryEntry { url: format!("https://{n}.mine/"), title: String::new(), visits: 1, last: n };
    s.history = vec![page(2), page(1)];
    f.history = pages((10..20).rev().map(|n| Visited { url: format!("https://{n}.arc/"), title: String::new(), visits: 1, last: n }).collect());
    let r = all(&mut s, &h, &f, None);
    assert_eq!(s.history.iter().map(|h| h.last).collect::<Vec<_>>(), [19, 2, 1]);
    assert_eq!((r.receipt.history, r.receipt.history_total), (1, 10));
}

#[test]
fn pages_that_become_one_address_all_count_as_here() {
    let (mut s, h, mut f) = (new_state(), here(), found());
    s.limits.hide_codes = true;
    f.history = pages([5, 3].map(|n| Visited { url: format!("https://both.arc/back?code=4%2F0AbCdEfGhIjKlMnOpQrStUv{n}&state=x"), title: String::new(), visits: n, last: n as u64 }).into());
    let r = all(&mut s, &h, &f, None);
    assert_eq!((r.receipt.history, s.history.len()), (2, 1));
}

#[test]
fn held_spaces_stay_here_until_they_are_kept() {
    let (mut s, h, f) = (new_state(), here(), found());
    let r = all(&mut s, &h, &f, None);
    s.track_changes();
    assert_eq!(s.held_spaces.len(), 3);
    let other = crate::sync::DeviceTabs { spaces: vec![crate::sync::SyncedSpace { name: "Home".into(), pinned: vec![], tabs: vec![], tree: vec![], kept: vec![], modified: u64::MAX }], ..Default::default() };
    assert!(s.apply_remote(&[other]).is_empty());
    s.release(&r.added.spaces, &r.added.tabs.keys().chain(&r.added.folders).copied().collect());
    assert!(s.held_spaces.is_empty() && s.spaces.iter().all(|s| s.pinned_modified > 0));
}

#[test]
fn the_overlay_goes_over_the_settings() {
    let (mut s, h, f) = (new_state(), here(), found());
    let r = all(&mut s, &h, &f, None);
    let mut v = serde_yaml::from_str(crate::config::DEFAULT_YAML).unwrap();
    onto(std::slice::from_ref(&r.overlay), &mut v, false);
    let c: crate::config::Config = serde_yaml::from_value(v).unwrap();
    assert_eq!(c.spaces.iter().map(|s| s.name.as_str()).collect::<Vec<_>>(), ["Home", "Work", "Personal"]);
    s.reconcile_spaces(&c);
    assert_eq!(picture(&s).len(), 3);
}

#[test]
fn the_agents_brief_has_every_leftover_and_no_login() {
    let (mut s, h, mut f) = (new_state(), here(), found());
    f.left.push(Left::new("extension", "Dark Pages", "Extensions can't be copied"));
    let mut r = all(&mut s, &h, &f, None);
    r.added.logins.push(Login { vault: "Work".into(), origin: "https://bank.example".into(), username: "somebody@example.com".into(), modified: 1 });
    r.added.sites.insert(("Work".into(), "secret-site.example".into()));
    let brief = crate::ai::import_finish_brief(&r, std::path::Path::new("/arc"), std::path::Path::new("/receipt.txt"), std::path::Path::new("/valerie"));
    for l in &f.left {
        assert!(brief.contains(&format!("[{}] {}: {}", l.kind, l.what, l.why)), "{} is missing", l.what);
    }
    for (space, profile) in &r.receipt.places {
        assert!(brief.contains(&format!("- {space}: {profile}\n")));
    }
    assert!(brief.contains("Import from Arc") && brief.contains("never open its passwords"));
    assert!(!brief.contains("somebody@") && !brief.contains("bank.example") && !brief.contains("secret-site"));
}

#[test]
fn thousands_of_tabs_take_no_time() {
    let (mut s, h, mut f) = (new_state(), here(), found());
    let tabs = (0..6000).map(|n| Item::Tab { id: format!("n{n}"), url: format!("https://{n}.example/"), title: "T".into(), name: None });
    f.spaces[0].pinned.extend(tabs);
    f.raw.tabs += 6000;
    let t = std::time::Instant::now();
    let r = all(&mut s, &h, &f, None);
    assert_eq!(r.receipt.here.tabs, 6011);
    assert!(t.elapsed().as_secs_f64() < 3.0, "{:?}", t.elapsed());
}

fn remote(name: &str, urls: &[&str]) -> crate::sync::DeviceTabs {
    let tree = urls.iter().map(|u| crate::sync::SyncNode::Tab { title: String::new(), url: u.to_string(), custom_title: None }).collect();
    crate::sync::DeviceTabs { spaces: vec![crate::sync::SyncedSpace { name: name.into(), pinned: vec![], tabs: vec![], tree, kept: vec![], modified: u64::MAX / 4 }], ..Default::default() }
}

#[test]
fn imported_tabs_in_a_space_you_had_stay_here_until_they_are_kept() {
    let (mut s, mut h, f) = (new_state(), here(), found());
    h.favorites_row = true;
    own_tab(&mut s, 1, "https://mine.example/");
    s.track_changes();
    let mut r = all(&mut s, &h, &f, None);
    let i = s.space_index("Work").unwrap();
    assert!(!s.held_spaces.contains("Work") && !s.favorites.is_empty());
    assert!(s.sync_tree(&s.spaces[i].pinned).is_empty() && s.favorites_tree().is_empty());
    assert!(!s.track_changes(), "nothing to tell the other devices");
    // Another device changes the space meanwhile: the imported tabs stay in it.
    let had = s.spaces[i].pinned.len();
    assert!(s.apply_remote(&[remote("Work", &["https://theirs.example/"])]).is_empty());
    assert_eq!((s.spaces[i].pinned.len(), s.sync_tree(&s.spaces[i].pinned).len()), (had + 1, 1));
    let mut kept = s.clone();
    kept.release(&r.added.spaces, &r.added.tabs.keys().chain(&r.added.folders).copied().collect());
    assert!(kept.held_tabs.is_empty() && kept.sync_tree(&kept.spaces[i].pinned).len() == had + 1 && !kept.favorites_tree().is_empty() && kept.favorites_modified > 0);
    let ids = r.added.tabs.keys().chain(&r.added.folders).copied().collect();
    undo(&mut s, &mut r, &[], false);
    s.release(&[], &ids);
    let i = s.space_index("Work").unwrap();
    assert!(s.held_tabs.is_empty() && s.spaces[i].pinned.len() == 1);
}

#[test]
fn another_devices_space_never_goes_into_a_held_one() {
    let (mut s, h, f) = (new_state(), here(), found());
    all(&mut s, &h, &f, None);
    let was = picture(&s);
    assert!(s.apply_remote(&[remote("home", &["https://theirs.example/"])]).is_empty());
    assert_eq!(picture(&s), was);
}

#[test]
fn changing_spaces_never_writes_a_held_one_into_the_settings() {
    let (mut s, h, f) = (new_state(), here(), found());
    let r = all(&mut s, &h, &f, None);
    let v = |n: &str| serde_yaml::from_str::<serde_yaml::Value>(&format!("{{ name: {n}, profile: Mine }}")).unwrap();
    let names = |r: &[Record]| r[0].overlay.spaces.iter().map(|s| s.name.clone()).collect::<Vec<_>>();
    let mut recs = [r];
    // A new Valerie: the built-in list isn't shown, so nothing of it changes.
    let (list, changed) = edit(&mut recs, vec![v("Personal")], false, |l| l.iter_mut().filter(|s| name_of(s) == Some("Home")).for_each(|s| s["name"] = "House".into())).unwrap();
    assert!(!changed && list.is_empty());
    assert_eq!(names(&recs), ["House", "Work", "Personal"]);
    assert_eq!(recs[0].overlay.spaces[0].icon.as_deref(), Some("🪐"));
    // With a list of the person's own, moving one between theirs changes no more than the order that is shown.
    recs[0].overlay.replace = false;
    recs[0].overlay.spaces.retain(|s| s.name != "Personal");
    let (list, changed) = edit(&mut recs, vec![v("A"), v("B")], true, |l| l.sort_by_key(|s| ["A", "Work", "B", "House"].iter().position(|n| Some(*n) == name_of(s)))).unwrap();
    assert!(!changed);
    let mut merged = list.clone();
    recs[0].overlay.spaces_on(&mut merged);
    assert_eq!(merged.iter().filter_map(name_of).collect::<Vec<_>>(), ["A", "Work", "B", "House"]);
    let (list, changed) = edit(&mut recs, list, true, |l| l.retain(|s| !["B", "House"].contains(&name_of(s).unwrap()))).unwrap();
    assert!(changed && list == [v("A")]);
    assert_eq!(names(&recs), ["Work"]);
}

#[test]
fn a_space_in_the_settings_is_never_overwritten() {
    let (mut s, h, f) = (new_state(), here(), found());
    let mut r = all(&mut s, &h, &f, None);
    let mine: serde_yaml::Value = serde_yaml::from_str("{ name: work, profile: Mine }").unwrap();
    let mut list = vec![mine.clone()];
    r.overlay.spaces_on(&mut list);
    assert!(list.len() == 3 && list[0] == mine);
    // It isn't lost from the notes either.
    let mut recs = [std::mem::take(&mut r)];
    edit(&mut recs, vec![mine], true, |_| {}).unwrap();
    assert_eq!(recs[0].overlay.spaces.len(), 3);
}

#[test]
fn two_of_its_profiles_never_become_one() {
    let (mut s, mut h, f) = (new_state(), here(), found());
    h.own_spaces = true;
    s.spaces[1].name = "Home".into();
    // The older importer's spaces aren't in the settings, so both open with the first profile.
    h.spaces.clear();
    for u in ["https://a.example/", "https://left.example/", "https://right.example/", "https://c.example/", "https://b.example/"] {
        own_tab(&mut s, 1, u);
    }
    let mut f = f;
    f.spaces[1].pinned.push(Item::Tab { id: "w2".into(), url: "https://w2.example/".into(), title: "".into(), name: None });
    f.raw.tabs += 1;
    own_tab(&mut s, 2, "https://work.example/");
    own_tab(&mut s, 2, "https://w2.example/");
    let r = all(&mut s, &h, &f, None);
    assert_eq!(r.profiles["Default"], "Personal");
    assert_ne!(r.profiles["Profile 1"], "Personal");
}

#[test]
fn undo_keeps_the_pages_you_have_been_to_since() {
    let (mut s, h, mut f) = (new_state(), here(), found());
    let page = |n: &str, visits: u32, last: u64| Visited { url: format!("https://{n}.example/"), title: String::new(), visits, last };
    s.history = ["known", "known2"].map(|n| HistoryEntry { url: format!("https://{n}.example/"), title: String::new(), visits: 1, last: 5 }).into();
    f.history = pages(vec![page("known", 7, 8), page("known2", 7, 8), page("new", 1, 9), page("new2", 1, 9)]);
    let r = all(&mut s, &h, &f, None);
    // A second import doesn't change what "before" was.
    f.history[0].1[0].visits = 9;
    let mut r = all(&mut s, &h, &f, Some(r));
    for h in s.history.iter_mut().filter(|h| h.url.contains("known2") || h.url.contains("new2")) {
        (h.visits, h.last) = (h.visits + 1, 2000);
    }
    undo(&mut s, &mut r, &[], false);
    let mut left: Vec<(&str, u32, u64)> = s.history.iter().map(|h| (h.url.as_str(), h.visits, h.last)).collect();
    left.sort_unstable();
    assert_eq!(left, [("https://known.example/", 1, 5), ("https://known2.example/", 8, 2000), ("https://new2.example/", 2, 2000)]);
}

#[test]
fn an_older_state_file_gives_the_ids_to_your_own_tabs() {
    let (mut s, h, f) = (new_state(), here(), found());
    let older = s.clone();
    let mut r = all(&mut s, &h, &f, None);
    assert_eq!(r.upto, s.next_id);
    let mut s = older;
    r.forget_from(s.next_id);
    let mine = own_tab(&mut s, 0, "https://mine.example/");
    undo(&mut s, &mut r, &[], false);
    assert!(s.tabs.contains_key(&mine));
}

#[test]
fn a_state_file_from_between_two_imports_keeps_what_it_has() {
    let (mut s, h, f) = (new_state(), here(), found());
    let mut r = all(&mut s, &h, &f, None);
    let (seen, tabs, folders) = (r.seen.clone(), r.added.tabs.len(), r.added.folders.len());
    r.upto += 5;
    r.forget_from(s.next_id);
    assert_eq!((r.added.tabs.len(), r.added.folders.len()), (tabs, folders), "the last one counts too");
    let gone: Vec<TabId> = seen.iter().filter(|(k, _)| !r.seen.contains_key(*k)).map(|x| *x.1).collect();
    assert!(!gone.is_empty() && gone.iter().all(|t| *t == 0), "only splits are looked at again");
}

#[test]
fn an_empty_space_that_you_made_stays() {
    let (mut s, h, f) = (new_state(), here(), found());
    s.spaces.push(Space { name: "Garden".into(), ..Default::default() });
    let r = all(&mut s, &h, &f, None);
    assert!(!r.overlay.replace && s.space_index("Garden").is_some());
}

#[test]
fn a_page_you_went_to_between_two_imports_stays_in_your_history() {
    let (mut s, h, mut f) = (new_state(), here(), found());
    let page = |n: u64| Visited { url: "https://both.example/".into(), title: String::new(), visits: 1, last: n };
    f.history = pages(vec![page(10)]);
    let r = all(&mut s, &h, &f, None);
    // You go there yourself, then use the other browser again and import once more.
    let e = s.history.iter_mut().find(|h| h.url == "https://both.example/").unwrap();
    (e.visits, e.last) = (2, 20);
    f.history = pages(vec![page(30)]);
    let mut r = all(&mut s, &h, &f, Some(r));
    undo(&mut s, &mut r, &[], false);
    assert_eq!(s.history.iter().map(|h| (h.visits, h.last)).collect::<Vec<_>>(), [(2, 20)]);
}

#[test]
fn what_undo_could_not_take_away_goes_with_the_next_undo() {
    let (mut s, h, f) = (new_state(), here(), found());
    let mut r = all(&mut s, &h, &f, None);
    undo(&mut s, &mut r, &[], false);
    r.held = false;
    let l = Login { vault: "Me".into(), origin: "https://a.example".into(), username: "u".into(), modified: 1 };
    let sites = |s: &str| [("Me".to_string(), [s.to_string()].into())].into();
    r.unfinished = Unfinished { take_back: vec![l.clone()], release: vec![], sites: sites("a.example"), chromium: sites("b.example") };
    let r = all(&mut s, &h, &f, Some(r));
    assert_eq!((r.added.logins.len(), r.added.sites.len(), r.added.chromium.len()), (1, 2, 1));
    assert!(r.unfinished.take_back.is_empty() && r.unfinished.sites.is_empty() && r.unfinished.chromium.is_empty());
}

#[test]
fn everything_is_only_said_when_it_is_so() {
    let mut r = Receipt { secrets: "done".into(), history: 5, history_total: 5, ..Default::default() };
    assert!(r.everything());
    r.history_total = 6;
    assert!(!r.everything());
    r.history = 6;
    r.partly = true;
    assert!(!r.everything());
}

// ---------------------------------------------------------------- two browsers

/// Another browser with the same names of spaces and profiles, but other tabs.
fn chrome() -> Found {
    fn other(items: &mut [Item]) {
        for i in items {
            match i {
                Item::Tab { url, .. } => *url = url.replace(".example", ".chrome"),
                Item::Folder { children, .. } | Item::Split { children, .. } => other(children),
            }
        }
    }
    let mut f = found();
    f.browser = "chrome".into();
    f.spaces.iter_mut().for_each(|s| [&mut s.pinned, &mut s.open].into_iter().for_each(|i| other(i)));
    f.favorites.iter_mut().for_each(|x| other(&mut x.1));
    f
}

/// What the app tells `apply` once these imports are there.
fn with(recs: &[&Record]) -> Here {
    let mut h = here();
    let overlays: Vec<Overlay> = recs.iter().map(|r| r.overlay.clone()).collect();
    let mut v = serde_yaml::to_value(serde_json::json!({ "profiles": h.profiles.iter().map(|p| serde_json::json!({ "name": p })).collect::<Vec<_>>(), "spaces": h.spaces })).unwrap();
    onto(&overlays, &mut v, false);
    h.profiles = v["profiles"].as_sequence().unwrap().iter().map(|p| name_of(p).unwrap().to_string()).collect();
    h.spaces = serde_yaml::from_value(v["spaces"].clone()).unwrap();
    h.others = recs.iter().map(|r| (*r).clone()).collect();
    h
}

/// Each space that is shown, with the profile that the settings give it.
fn signs_in(s: &State, h: &Here) -> Vec<(String, String)> {
    s.spaces.iter().map(|x| (x.name.clone(), h.spaces.iter().find(|c| c.name == x.name).and_then(|c| c.profile.clone()).unwrap_or_else(|| "none".into()))).collect()
}

#[test]
fn two_browsers_never_share_a_space_or_a_profile() {
    let (mut s, h) = (new_state(), here());
    let a = all(&mut s, &h, &found(), None);
    let c = all(&mut s, &with(&[&a]), &chrome(), None);
    // Nothing was signed in yet, so only the notes of the first one say that its profiles are taken.
    assert!(a.profiles.values().all(|p| !c.profiles.values().any(|x| x == p)), "{:?} {:?}", a.profiles, c.profiles);
    assert!(a.spaces.values().all(|n| !c.spaces.values().any(|x| x == n)));
    // Every space opens with the profile that its import gave it.
    let h = with(&[&a, &c]);
    let got = signs_in(&s, &h);
    assert_eq!(got.len(), 6);
    for (r, f) in [(&a, found()), (&c, chrome())] {
        for sp in &f.spaces {
            assert!(got.contains(&(r.spaces[&sp.id].clone(), r.profiles[&sp.profile].clone())), "{got:?}");
        }
    }
}

#[test]
fn undoing_the_first_browser_leaves_the_second_as_it_was() {
    let (mut s, h) = (new_state(), here());
    let was = serde_json::to_string(&s.spaces).unwrap();
    let mut a = all(&mut s, &h, &found(), None);
    // The second one has a space with the name of a built-in one, which the first doesn't have.
    let mut f = chrome();
    f.spaces[0].name = "School".into();
    let c = all(&mut s, &with(&[&a]), &f, None);
    let (before, places) = (picture(&s), signs_in(&s, &with(&[&a, &c])));
    let mut others = [c];
    assert_eq!(hand_over(&mut a, &mut others), ["chrome".to_string()].into());
    undo(&mut s, &mut a, &others, false);
    let [mut c] = others;
    let now = picture(&s);
    assert_eq!(now, before[3..].to_vec());
    assert_eq!(signs_in(&s, &with(&[&c])), places[3..].to_vec());
    // The built-in spaces come back when the last one goes.
    assert!(hand_over(&mut c, &mut []).is_empty());
    undo(&mut s, &mut c, &[], false);
    assert_eq!(serde_json::to_string(&s.spaces).unwrap(), was);
    assert!(s.tabs.is_empty() && a.overlay.is_empty() && c.overlay.is_empty() && a.profiles.is_empty() && c.profiles.is_empty());
}

#[test]
fn keeping_the_second_browser_leaves_the_first_as_it_was() {
    let (mut s, h) = (new_state(), here());
    let mut a = all(&mut s, &h, &found(), None);
    let c = all(&mut s, &with(&[&a]), &chrome(), None);
    let (names, places) = (s.spaces.iter().map(|x| x.name.clone()).collect::<Vec<_>>(), signs_in(&s, &with(&[&a, &c])));
    // As the app writes config.yaml.
    let mut list: Vec<serde_yaml::Value> = here().spaces.iter().map(|x| serde_yaml::to_value(x).unwrap()).collect();
    make_way(&mut list, [&a.overlay, &c.overlay].into_iter(), false);
    c.overlay.spaces_on(&mut list);
    assert_eq!(list.len(), 3, "no built-in space among them");
    assert!(kept(&c.added, &mut a, &names));
    // From now on the settings have a list of their own.
    make_way(&mut list, [&a.overlay].into_iter(), true);
    a.overlay.spaces_on(&mut list);
    let spaces: Vec<SpaceConfig> = serde_yaml::from_value(serde_yaml::Value::Sequence(list)).unwrap();
    assert_eq!(spaces.iter().map(|x| (x.name.clone(), x.profile.clone().unwrap())).collect::<Vec<_>>(), places);
    // And undoing the first doesn't bring the built-in spaces back.
    undo(&mut s, &mut a, &[c], true);
    assert_eq!(s.spaces.iter().map(|x| x.name.clone()).collect::<Vec<_>>(), names[3..]);
}

#[test]
fn a_page_that_two_browsers_brought_goes_with_the_last_one() {
    let page = |n: &str, last: u64| Visited { url: format!("https://{n}.example/"), title: String::new(), visits: last as u32, last };
    for (first, second) in [(10, 20), (20, 10)] {
        for other_way in [false, true] {
            let (mut s, h) = (new_state(), here());
            s.history = vec![HistoryEntry { url: "https://mine.example/".into(), title: String::new(), visits: 1, last: 5 }];
            let (mut f, mut g) = (found(), chrome());
            f.history = pages(vec![page("both", first), page("mine", first), page("arc", 7)]);
            g.history = pages(vec![page("both", second), page("mine", second), page("chrome", 8)]);
            let mut a = all(&mut s, &h, &f, None);
            let mut c = all(&mut s, &with(&[&a]), &g, None);
            assert_eq!((c.receipt.history, s.history.len()), (3, 4));
            let (one, two, gone, stays) = if other_way { (&mut c, &mut a, "chrome", "arc") } else { (&mut a, &mut c, "arc", "chrome") };
            undo(&mut s, one, &[two.clone()], false);
            let has = |s: &State, n: &str| s.history.iter().any(|h| h.url == format!("https://{n}.example/"));
            assert!(has(&s, "both") && has(&s, "mine") && has(&s, stays) && !has(&s, gone));
            undo(&mut s, two, &[], false);
            assert_eq!(s.history.iter().map(|h| (h.url.as_str(), h.visits, h.last)).collect::<Vec<_>>(), [("https://mine.example/", 1, 5)], "{first} {second} {other_way}");
        }
    }
}

#[test]
fn what_was_kept_stays_when_another_import_of_it_is_undone() {
    let login = Login { vault: "Me".into(), origin: "https://a.example".into(), username: "u".into(), modified: 1 };
    let site = |s: &str| ("Me".to_string(), s.to_string());
    let added = Added { logins: vec![login.clone()], sites: [site("a"), site("b")].into(), history: [("https://a/".to_string(), 5)].into(), ..Default::default() };
    let mut other = Record { held: true, added: added.clone(), ..Default::default() };
    other.added.sites.insert(site("c"));
    assert!(kept(&added, &mut other, &[]));
    assert_eq!((other.added.logins.len(), other.added.sites.clone(), other.added.history.len()), (0, [site("c")].into(), 0));
}

/// Joined to a profile by mistake, undone, and imported again: the mistake isn't remembered.
#[test]
fn after_undo_the_next_import_starts_from_the_beginning() {
    let (mut s, mut h, f) = (new_state(), here(), found());
    h.used_profiles = ["Personal".to_string(), "Work".to_string()].into();
    let join = Choices { join: [("Profile 1".to_string(), "Personal".to_string())].into(), ..Default::default() };
    let mut r = apply(&mut s, &h, &f, &join, None, 1).unwrap();
    assert_eq!(r.profiles["Profile 1"], "Personal");
    undo(&mut s, &mut r, &[], false);
    let r = all(&mut s, &h, &f, Some(r));
    assert_eq!(r.profiles["Profile 1"], "Work (Arc)");
}

#[test]
fn a_profile_that_was_left_out_brings_no_history_and_no_container() {
    let (mut s, h, mut f) = (new_state(), here(), found());
    let page = |n: &str| Visited { url: format!("https://{n}.example/"), title: String::new(), visits: 1, last: 1 };
    f.history = vec![("Default".into(), vec![page("home")]), ("Profile 1".into(), vec![page("work"), page("home")])];
    f.profiles.push(("Profile 1|3".into(), "Shop".into()));
    f.within.insert("Profile 1|3".into(), "Profile 1".into());
    let work = Choices { skip_spaces: f.spaces.iter().filter(|x| x.profile == "Profile 1").map(|x| x.id.clone()).collect(), ..Default::default() };
    let r = apply(&mut s, &h, &f, &work, None, 1).unwrap();
    assert_eq!((r.receipt.history, r.receipt.history_total, s.history.len()), (1, 1, 1));
    assert_eq!(r.brought, ["Default".to_string()].into());
    assert!(!r.profiles.contains_key("Profile 1|3"));
}

/// A space of the import that got a tab of the person's stays after Undo, signed in as before, beside the built-in ones.
#[test]
fn a_space_that_stays_after_undo_keeps_its_profile() {
    let (mut s, mut h, f) = (new_state(), here(), found());
    h.used_profiles = ["Work".to_string()].into();
    let mut r = all(&mut s, &h, &f, None);
    let i = s.space_index("Work").unwrap();
    own_tab(&mut s, i, "https://mine.example/");
    undo(&mut s, &mut r, &[], false);
    assert_eq!(signs_in(&s, &with(&[&r])).iter().find(|x| x.0 == "Work").unwrap().1, "Work (Arc)");
}

#[test]
fn a_new_name_is_told_from_other_changes() {
    let list = |names: &[&str]| names.iter().map(|n| serde_yaml::from_str(&format!("name: {n}")).unwrap()).collect::<Vec<serde_yaml::Value>>();
    let of = |a: &[&str], b: &[&str]| renaming(&list(a), &list(b));
    assert_eq!(of(&["Home", "Work"], &["Home", "Job"]), Some(("Work".into(), "Job".into())));
    assert_eq!(of(&["Home", "Work"], &["Work", "Home"]), None, "another order");
    assert_eq!(of(&["Home", "Work"], &["Work"]), None, "one is gone");
    assert_eq!(of(&["Home"], &["Home", "Work"]), None, "one is new");
}
