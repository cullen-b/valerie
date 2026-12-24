//! The iPhone app (ios/) reads and writes the same sync files. These tests run this app's real code on the fixtures
//! that the phone's tests use (ios/fixtures), so neither side can change the format alone.
use crate::crypt::{self, KeyFile};
use crate::state::{Space, State};
use crate::sync::{DeviceTabs, SyncNode, SyncedSpace, SyncedTab};
use serde::Deserialize;
use std::path::PathBuf;

const PASSPHRASE: &str = "correct horse battery staple";

fn fixture(name: &str) -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("ios/fixtures").join(name)
}

fn json<T: for<'a> Deserialize<'a>>(name: &str) -> T {
    serde_json::from_slice(&std::fs::read(fixture(name)).unwrap()).unwrap()
}

fn tab(title: &str, url: &str) -> SyncNode {
    SyncNode::Tab { title: title.into(), url: url.into(), custom_title: None }
}

fn device(id: &str, spaces: Vec<SyncedSpace>) -> DeviceTabs {
    DeviceTabs { device: id.into(), id: id.into(), updated: 1, spaces, favorites: vec![], favorites_modified: 0, asks: vec![], answers: vec![], shortcuts: vec![], ..Default::default() }
}

/// A state whose spaces hold `spaces` as they are.
fn state(spaces: &[SyncedSpace]) -> State {
    let mut s = State::default();
    for sp in spaces {
        s.spaces.push(Space { name: sp.name.clone(), ..Default::default() });
    }
    s.apply_remote(&[device("seed", spaces.to_vec())]);
    s
}

/// `cargo test -- --ignored write_ios_fixtures` writes what this app seals, for the phone's tests to open.
#[test]
#[ignore]
fn write_ios_fixtures() {
    let (kf, key) = crypt::new_key_file(PASSPHRASE).unwrap();
    let mut d = device("0123456789ab", vec![SyncedSpace {
        name: "Personal".into(),
        pinned: vec![SyncedTab { title: "Mail".into(), url: "https://mail.example.com/".into() }],
        tabs: vec![SyncedTab { title: "Ünïcode — ☕".into(), url: "https://example.com/?q=a+b#c".into() }],
        tree: vec![tab("Mail", "https://mail.example.com/"), SyncNode::Folder { name: "Reading".into(), children: vec![tab("News", "https://news.example.com/")] }],
        kept: vec![SyncNode::Tab { title: "Docs".into(), url: "https://docs.example.com/".into(), custom_title: Some("My docs".into()) }],
        modified: 1_765_000_000,
    }]);
    d.device = "Test Mac".into();
    d.favorites = vec![tab("Fav", "https://fav.example.com/")];
    d.favorites_modified = 1_765_000_001;
    let plain = serde_json::to_vec(&d).unwrap();
    std::fs::write(fixture("rust-key.json"), serde_json::to_string_pretty(&kf).unwrap()).unwrap();
    std::fs::write(fixture("rust-device.json"), serde_json::to_string_pretty(&d).unwrap()).unwrap();
    std::fs::write(fixture("rust-device.json.enc"), crypt::seal(&key, &plain)).unwrap();
}

#[test]
fn opens_what_the_phone_sealed() {
    let kf: KeyFile = json("swift-key.json");
    let key = crypt::unlock(&kf, PASSPHRASE).unwrap();
    assert!(crypt::unlock(&kf, "another passphrase").is_err());
    let plain = crypt::open(&key, &std::fs::read(fixture("swift-device.json.enc")).unwrap()).unwrap();
    assert!(String::from_utf8_lossy(&plain).contains("\"mobile\""), "the phone's file carries its Mobile space");
    let phone: DeviceTabs = serde_json::from_slice(&plain).unwrap();
    assert_eq!((phone.device.as_str(), phone.id.as_str()), ("Test iPhone", "ba9876543210"));
    assert!(phone.mobile.is_some(), "a computer sends its shortcuts' names only when it sees a phone");

    // The Mac takes the phone's pinned edit, lists its open tabs, and never makes a Mobile space.
    let mut s = state(&[SyncedSpace { name: "Personal".into(), pinned: vec![], tabs: vec![], tree: vec![tab("Old", "https://old.example.com/")], kept: vec![], modified: 5 }]);
    s.apply_remote(std::slice::from_ref(&phone));
    assert_eq!(s.spaces.iter().map(|s| s.name.as_str()).collect::<Vec<_>>(), ["Personal"]);
    assert_eq!(s.sync_tree(&s.spaces[0].pinned), phone.spaces[0].tree);
    assert!(!phone.spaces[0].tree.is_empty());
    let mobile = phone.spaces.iter().find(|s| s.name == "Mobile").expect("its open tabs are listed for the command bar");
    assert!(mobile.modified == 0 && mobile.tree.is_empty() && !mobile.tabs.is_empty());
}

#[derive(Deserialize)]
struct MergeCase {
    name: String,
    local: Vec<SyncedSpace>,
    devices: Vec<DeviceTabs>,
    expected: Vec<SyncedSpace>,
    #[serde(default)]
    expected_favorites: Vec<SyncNode>,
}

#[test]
fn merges_like_the_phone() {
    for c in json::<Vec<MergeCase>>("merge.json") {
        let mut s = state(&c.local);
        s.apply_remote(&c.devices);
        assert_eq!(s.spaces.iter().map(|s| &s.name).collect::<Vec<_>>(), c.expected.iter().map(|s| &s.name).collect::<Vec<_>>(), "{}", c.name);
        for (got, want) in s.spaces.iter().zip(&c.expected) {
            assert_eq!((s.sync_tree(&got.pinned), s.sync_tree(&got.kept), got.pinned_modified), (want.tree.clone(), want.kept.clone(), want.modified), "{}", c.name);
        }
        assert_eq!(s.favorites_tree(), c.expected_favorites, "{}", c.name);
    }
}

#[derive(Deserialize)]
struct PhoneEdit {
    name: String,
    mac: DeviceTabs,
    /// What other computers have in the repo beside the phone's file.
    #[serde(default)]
    others: Vec<DeviceTabs>,
    phone: DeviceTabs,
    expected: DeviceTabs,
}

/// What `s` would send, as far as merging looks at it.
fn lists(s: &State) -> Vec<(String, Vec<SyncNode>, Vec<SyncNode>, u64)> {
    let mut v: Vec<_> = s.spaces.iter().map(|x| (x.name.clone(), s.sync_tree(&x.pinned), s.sync_tree(&x.kept), x.pinned_modified)).collect();
    v.push(("favorites".into(), s.favorites_tree(), vec![], s.favorites_modified));
    v
}

fn lists_of(d: &DeviceTabs) -> Vec<(String, Vec<SyncNode>, Vec<SyncNode>, u64)> {
    let mut v: Vec<_> = d.spaces.iter().map(|x| (x.name.clone(), x.tree.clone(), x.kept.clone(), x.modified)).collect();
    v.push(("favorites".into(), d.favorites.clone(), vec![], d.favorites_modified));
    v
}

/// This Mac with the lists in `d`: put in through apply_remote, then set back to the times the Mac had (it skips 0).
fn mac(d: &DeviceTabs) -> State {
    let mut seed = d.clone();
    seed.favorites_modified = u64::MAX;
    let mut s = State::default();
    // Numbers for names while they go in: two names may differ only in case.
    for (i, x) in seed.spaces.iter_mut().enumerate() {
        (x.name, x.modified) = (i.to_string(), u64::MAX);
        s.spaces.push(Space { name: x.name.clone(), ..Default::default() });
    }
    s.apply_remote(&[seed]);
    for (x, was) in s.spaces.iter_mut().zip(&d.spaces) {
        (x.name, x.pinned_modified) = (was.name.clone(), was.modified);
    }
    s.favorites_modified = d.favorites_modified;
    assert_eq!(lists(&s), lists_of(d));
    s
}

/// The files the phone sends after edits made while it was offline, closed tabs, moves between spaces, spaces renamed or
/// deleted here, a new sign-in or an old backup, also with a second computer (PhoneEditTests.swift writes them): none of them may cost this Mac a saved tab that
/// nobody removed.
#[test]
fn keeps_saved_tabs_when_the_phone_edits() {
    let cases: Vec<PhoneEdit> = json("phone-edits.json");
    assert!(cases.len() >= 20);
    for c in cases {
        let mut s = mac(&c.mac);
        s.apply_remote(&[c.others, vec![c.phone]].concat());
        assert_eq!(lists(&s), lists_of(&c.expected), "{}", c.name);
        assert!(!s.track_changes(), "{}: taking the phone's list isn't an edit of the Mac's own", c.name);
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct PhoneMove {
    start: DeviceTabs,
    phone_moves: DeviceTabs,
    mac_edits: DeviceTabs,
    mac_after: DeviceTabs,
    phone_repeats: DeviceTabs,
    mac_takes: DeviceTabs,
    phone_settles: DeviceTabs,
    end: DeviceTabs,
}

/// The phone moves a tab from Work to Personal while this Mac sleeps. The Mac wakes and pins something in Personal before its
/// first sync, so it keeps its own Personal. The tab stays in Work until the phone has seen it in this Mac's Personal.
#[test]
fn a_move_on_the_phone_survives_a_mac_that_slept() {
    let mut m: PhoneMove = json("phone-move.json");
    let mut s = mac(&m.start);
    let quick = s.add_tab(0, "https://quick.example.com/", false);
    s.tabs.get_mut(&quick).unwrap().title = "Quick".into();
    s.pin(quick);
    assert!(s.track_changes());
    // The Mac stamps its edit with its own clock; the phone's files were made for the time in the fixture.
    let (stamp, then) = (s.spaces[0].pinned_modified, m.mac_edits.spaces[0].modified);
    assert!(stamp > then);
    for d in [&mut m.mac_edits, &mut m.mac_after, &mut m.phone_repeats, &mut m.mac_takes, &mut m.phone_settles, &mut m.end] {
        for x in d.spaces.iter_mut().filter(|x| x.modified >= then) {
            x.modified = x.modified - then + stamp;
        }
    }
    assert_eq!(lists(&s), lists_of(&m.mac_edits));
    s.apply_remote(std::slice::from_ref(&m.phone_moves));
    assert_eq!(lists(&s), lists_of(&m.mac_after), "the tab is still in Work");
    s.apply_remote(std::slice::from_ref(&m.phone_repeats));
    assert_eq!(lists(&s), lists_of(&m.mac_takes), "now it's in both");
    s.apply_remote(std::slice::from_ref(&m.phone_settles));
    assert_eq!(lists(&s), lists_of(&m.end));
}

#[derive(Deserialize)]
struct Inputs {
    search_engine: String,
    resolve: Vec<(String, String)>,
    routes: Vec<(String, String)>,
    routed: Vec<(String, Option<String>)>,
    tracking_params: Vec<String>,
    stripped: Vec<(String, String)>,
}

#[test]
fn reads_addresses_like_the_phone() {
    let i: Inputs = json("inputs.json");
    for (typed, want) in &i.resolve {
        assert_eq!(&crate::routing::resolve_input(typed, &i.search_engine), want, "{typed}");
    }
    let routes: Vec<crate::config::Route> = i.routes.iter().map(|(p, s)| crate::config::Route { pattern: p.clone(), space: s.clone() }).collect();
    for (url, want) in &i.routed {
        assert_eq!(crate::routing::route(&routes, url), want.as_deref(), "{url}");
    }
    for (url, want) in &i.stripped {
        assert_eq!(&crate::routing::strip_tracking(url, &i.tracking_params), want, "{url}");
    }
}

#[derive(Deserialize, serde::Serialize)]
struct Lists {
    filters: Vec<String>,
    hosts: Vec<String>,
    rules: Vec<Rule>,
    /// `rules` as Adblock filters, the selector for common ad boxes, and what WebKit gets from `filters` with `rules`, and from `hosts`.
    mine: String,
    boxes: String,
    lists: Vec<String>,
    host_lists: Vec<String>,
}

#[derive(Default, Deserialize, serde::Serialize)]
#[serde(default)]
struct Rule {
    block: String,
    hide: String,
    site: String,
}

fn webkit_lists(texts: &[&str]) -> Vec<String> {
    let mut f = crate::filters::Filters::default();
    texts.iter().for_each(|t| f.add(t));
    f.finish();
    crate::blocking::webkit_rules(&f)
}

fn ad_boxes() -> String {
    let rules: Vec<serde_json::Value> = serde_json::from_str(&crate::blocking::rules_json(&[], &[])).unwrap();
    rules[0]["action"]["selector"].as_str().unwrap().into()
}

/// The fixture with what this app makes of its filters now.
fn made(mut l: Lists) -> Lists {
    let rules: Vec<_> = l.rules.iter().map(|r| crate::config::NetRule { block: r.block.clone(), site: r.site.clone(), ..Default::default() }).collect();
    l.mine = crate::blocking::user_rules(&rules);
    l.boxes = ad_boxes();
    l.lists = webkit_lists(&[&l.filters.join("\n"), &l.mine]);
    l.host_lists = webkit_lists(&[&l.hosts.join("\n")]);
    l
}

/// The phone makes its blocking rules itself (ValerieCore/AdRules.swift). Both turn the same filters into the same rules, letter for
/// letter. After a change here, `cargo test -- --ignored write_ios_filters` writes them again, and then the phone's test says what to port.
#[test]
fn blocks_like_the_phone() {
    let (was, now): (Lists, Lists) = (json("filters.json"), made(json("filters.json")));
    let rules = |l: &[String]| l.iter().map(|s| serde_json::from_str::<Vec<serde_json::Value>>(s).unwrap()).collect::<Vec<_>>();
    assert_eq!(rules(&now.lists), rules(&was.lists));
    assert_eq!((now.lists, now.host_lists, now.mine, now.boxes), (was.lists, was.host_lists, was.mine, was.boxes));
}

#[test]
#[ignore]
fn write_ios_filters() {
    std::fs::write(fixture("filters.json"), serde_json::to_string_pretty(&made(json("filters.json"))).unwrap() + "\n").unwrap();
}

/// ios/scripts/build-blocklist.sh runs this to make the phone's bundled rules with the code the Mac uses, one list per line.
#[test]
#[ignore]
fn write_ios_blocklist() {
    let (Ok(hosts), Ok(out)) = (std::env::var("BLOCKLIST_HOSTS"), std::env::var("BLOCKLIST_OUT")) else { return };
    let boxes = format!("[Adblock]\n##{}\n", ad_boxes());
    let lists = webkit_lists(&[&std::fs::read_to_string(hosts).unwrap(), &boxes, include_str!("../config/fraud-checks.txt")]);
    std::fs::write(out, lists.join("\n")).unwrap();
}

/// `cargo test -- --ignored write_ios_logins` seals ios/fixtures/passwords.json as this app does, for the phone's tests to open.
#[test]
#[ignore]
fn write_ios_logins() {
    let key = crypt::unlock(&json("rust-key.json"), PASSPHRASE).unwrap();
    let all: Vec<crate::passwords::Synced> = json("passwords.json");
    std::fs::write(fixture("rust-passwords.json.enc"), crypt::seal(&key, &serde_json::to_vec(&all).unwrap())).unwrap();
}

#[test]
fn opens_the_logins_the_phone_sealed() {
    let want: Vec<crate::passwords::Synced> = json("passwords.json");
    for (key, file) in [("swift-key.json", "swift-passwords.json.enc"), ("rust-key.json", "rust-passwords.json.enc")] {
        let key = crypt::unlock(&json(key), PASSPHRASE).unwrap();
        let plain = crypt::open(&key, &std::fs::read(fixture(file)).unwrap()).unwrap();
        assert_eq!(serde_json::from_slice::<Vec<crate::passwords::Synced>>(&plain).unwrap(), want, "{file}");
    }
    assert!(want.iter().any(|e| e.deleted && e.password.is_empty()) && want.iter().any(|e| e.password.contains('☕')));
}

/// Tabs sent between a phone and a computer: this app writes such a file letter for letter, and opens the same ones.
#[test]
fn sends_tabs_like_the_phone() {
    #[derive(Deserialize)]
    struct Sent {
        phone: serde_json::Value,
        mac: serde_json::Value,
        later: serde_json::Value,
        came: std::collections::HashMap<String, Vec<[String; 3]>>,
        opens: Vec<String>,
        refused: Vec<String>,
    }
    let f: Sent = json("sent-tabs.json");
    let mac = DeviceTabs {
        device: "Test Mac".into(),
        id: "0123456789ab".into(),
        updated: 1_766_300_100,
        spaces: vec![SyncedSpace { name: "Personal".into(), pinned: vec![], tabs: vec![], tree: vec![], kept: vec![], modified: 0 }],
        sent: vec![crate::sent_tabs::SentTab { id: "b1b1b1b1b1b1b1b1".into(), to: "ba9876543210".into(), url: "http://192.168.1.4:8080/".into(), title: "".into(), at: 1_766_300_050 }],
        takes_tabs: true,
        ..Default::default()
    };
    assert_eq!(serde_json::to_value(&mac).unwrap(), f.mac);
    let all: Vec<DeviceTabs> = [f.phone, f.mac, f.later].into_iter().map(|d| serde_json::from_value(d).unwrap()).collect();
    for (me, want) in &f.came {
        let mut s = State::default();
        s.spaces.push(Space { name: "Personal".into(), ..Default::default() });
        let came: Vec<[String; 3]> = s.receive_tabs(&all, me, &[], true).into_iter().map(|(from, id)| [from, s.tabs[&id].title.clone(), s.tabs[&id].url.clone()]).collect();
        assert_eq!(came, *want);
        assert!(s.receive_tabs(&all, me, &[], true).is_empty());
    }
    for u in f.opens {
        assert!(crate::sent_tabs::opens(&u), "{u}");
    }
    for u in f.refused {
        assert!(!crate::sent_tabs::opens(&u), "{u}");
    }
}

/// `cargo test -- --ignored write_ios_logins` seals ios/fixtures/passwords.json as this app does, for the phone's tests to open.
#[test]
#[ignore]
fn write_ios_logins() {
    let key = crypt::unlock(&json("rust-key.json"), PASSPHRASE).unwrap();
    let all: Vec<crate::passwords::Synced> = json("passwords.json");
    std::fs::write(fixture("rust-passwords.json.enc"), crypt::seal(&key, &serde_json::to_vec(&all).unwrap())).unwrap();
}

#[test]
fn opens_the_logins_the_phone_sealed() {
    let want: Vec<crate::passwords::Synced> = json("passwords.json");
    for (key, file) in [("swift-key.json", "swift-passwords.json.enc"), ("rust-key.json", "rust-passwords.json.enc")] {
        let key = crypt::unlock(&json(key), PASSPHRASE).unwrap();
        let plain = crypt::open(&key, &std::fs::read(fixture(file)).unwrap()).unwrap();
        assert_eq!(serde_json::from_slice::<Vec<crate::passwords::Synced>>(&plain).unwrap(), want, "{file}");
    }
    assert!(want.iter().any(|e| e.deleted && e.password.is_empty()) && want.iter().any(|e| e.password.contains('☕')));
}
