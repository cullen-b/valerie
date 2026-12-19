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
    DeviceTabs { device: id.into(), id: id.into(), updated: 1, spaces, favorites: vec![], favorites_modified: 0 }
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
    phone: DeviceTabs,
    expected: DeviceTabs,
}

/// The files the phone sends after edits made while it was offline, closed tabs, or a new sign-in (PhoneEditTests.swift
/// writes them): none of them may cost this Mac a saved tab that nobody removed.
#[test]
fn keeps_saved_tabs_when_the_phone_edits() {
    let cases: Vec<PhoneEdit> = json("phone-edits.json");
    assert!(cases.len() >= 14);
    for c in cases {
        // Every tree and time is put in through apply_remote, then set back to the time the Mac had (it skips 0).
        let mut seed = c.mac.clone();
        seed.spaces[0].modified = u64::MAX;
        seed.favorites_modified = u64::MAX;
        let mut s = State::default();
        s.spaces.push(Space { name: "Personal".into(), ..Default::default() });
        s.apply_remote(&[seed]);
        s.spaces[0].pinned_modified = c.mac.spaces[0].modified;
        s.favorites_modified = c.mac.favorites_modified;
        let trees = |s: &State| (s.sync_tree(&s.spaces[0].pinned), s.sync_tree(&s.spaces[0].kept), s.spaces[0].pinned_modified, s.favorites_tree(), s.favorites_modified);
        let want = |d: &DeviceTabs| (d.spaces[0].tree.clone(), d.spaces[0].kept.clone(), d.spaces[0].modified, d.favorites.clone(), d.favorites_modified);
        assert_eq!(trees(&s), want(&c.mac), "{}: before", c.name);
        s.apply_remote(std::slice::from_ref(&c.phone));
        assert_eq!(trees(&s), want(&c.expected), "{}", c.name);
        assert_eq!(s.spaces.len(), 1, "{}", c.name);
        assert!(!s.track_changes(), "{}: taking the phone's list isn't an edit of the Mac's own", c.name);
    }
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

/// ios/scripts/build-blocklist.sh runs this to compile the phone's bundled rules with the code the Mac uses.
#[test]
#[ignore]
fn write_ios_blocklist() {
    let (Ok(hosts), Ok(out)) = (std::env::var("BLOCKLIST_HOSTS"), std::env::var("BLOCKLIST_OUT")) else { return };
    let domains = crate::blocking::parse_hosts(&std::fs::read_to_string(hosts).unwrap());
    std::fs::write(out, crate::blocking::rules_json(&domains, &[], &[], &[])).unwrap();
}
