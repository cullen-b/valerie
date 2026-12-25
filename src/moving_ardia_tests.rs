use super::*;

fn t(id: &str, window: &str, profile: &str, url: &str) -> Value {
    json!({ "id": id, "windowId": window, "profileId": profile, "url": url, "title": id, "pin": null, "page": { "kind": "asleep" } })
}

fn with(mut v: Value, more: Value) -> Value {
    v.as_object_mut().unwrap().extend(more.as_object().unwrap().clone());
    v
}

/// Two windows that both show "Me", one of them also "Job"; "Away" is in no window.
fn made_up() -> Value {
    let pin = |v: Value, how: &str, home: &str| with(v, json!({ "pin": { "as": how }, "pinnedUrl": home }));
    json!({
        "version": 11, "profileOrder": ["me", "p-job", "p-away", "p-twin"], "focusedWindowId": "w2", "windowOrder": ["w1", "w2"],
        "profiles": {
            "me": { "id": "me", "name": "Me", "icon": "symbol:house.fill", "dataId": "default", "theme": { "stops": [{ "color": { "r": 0.2, "g": 0.4, "b": 0.9, "a": 1 }, "x": 0, "y": 0 }], "mode": "light", "intensity": 0.6 },
                "containers": [{ "id": "c1", "name": "Bank" }] },
            "p-job": { "id": "p-job", "name": "Job", "icon": "🧪" },
            "p-away": { "id": "p-away", "name": "Away", "icon": null },
            "p-twin": { "id": "p-twin", "name": "Twin", "dataId": "p-job" },
            "incognito:1": { "id": "incognito:1", "name": "Private" } },
        "windows": [
            { "id": "w1", "kind": "main", "tabIds": ["tile", "row", "deep", "in", "a1", "a2", "s1", "s2", "job", "new", "set"] },
            { "id": "w2", "kind": "main", "tabIds": ["tile-2", "extra", "row-2", "in-2", "b1"] }],
        "tabs": [
            pin(t("tile", "w1", "me", "https://mail.example/inbox/7"), "tile", "https://mail.example/"),
            with(pin(t("tilef", "w1", "me", "https://f.example/"), "tile", ""), json!({ "pin": { "as": "tile", "folder": { "id": "tf", "name": "Tools" } } })),
            with(pin(t("row", "w1", "me", "https://row.example/"), "row", "https://row.example/"), json!({ "customTitle": "My row" })),
            t("deep", "w1", "me", "https://deep.example/"), t("in", "w1", "me", "https://in.example/"),
            t("a1", "w1", "me", "https://a1.example/"), t("a2", "w1", "me", "https://a2.example/"),
            t("s1", "w1", "me", "https://s1.example/"), t("s2", "w1", "me", "https://s2.example/"),
            with(t("job", "w1", "p-job", "https://job.example/"), json!({ "containerId": "c1" })),
            t("new", "w1", "me", "ardia://newtab"), t("set", "w1", "me", "ardia://history?q=x"), t("lost", "gone", "me", "https://lost.example/"),
            // The other window's copies: empty titles, and an own pin between them.
            with(pin(t("tile-2", "w2", "me", "https://mail.example/"), "tile", "https://mail.example/"), json!({ "pinKey": "tile", "title": "" })),
            pin(t("extra", "w2", "me", "https://extra.example/"), "row", "https://extra.example/"),
            with(pin(t("row-2", "w2", "me", "https://row.example/"), "row", "https://row.example/"), json!({ "pinKey": "row" })),
            with(t("in-2", "w2", "me", "https://in.example/"), json!({ "pinKey": "in" })),
            with(t("deep-2", "w2", "me", "https://deep.example/"), json!({ "pinKey": "deep" })),
            t("b1", "w2", "me", "https://a1.example/")],
        "groups": [
            { "id": "g", "windowId": "w1", "profileId": "me", "name": "Docs", "pinned": true, "tabIds": ["deep", "in"] },
            { "id": "gg", "windowId": "w1", "profileId": "me", "name": "Deeper", "pinned": true, "parentId": "g", "tabIds": ["deep"] },
            { "id": "g-2", "pinKey": "g", "windowId": "w2", "profileId": "me", "name": "Docs", "pinned": true, "tabIds": ["in-2", "deep-2"] },
            { "id": "gg-2", "pinKey": "gg", "windowId": "w2", "profileId": "me", "name": "Deeper", "pinned": true, "parentId": "g-2", "tabIds": ["deep-2"] },
            { "id": "og", "windowId": "w1", "profileId": "me", "name": "", "pinned": false, "tabIds": ["a2"] }],
        "splits": [{ "id": "s", "windowId": "w1", "orientation": "horizontal", "slots": [{ "size": 0.5, "tabId": "s2" }, { "size": 0.5, "stack": ["s1"], "stackSizes": [1] }] }],
        "parkedPins": { "p-away": {
            "tabs": [with(t("k1", "", "p-away", "https://away.example/"), json!({ "groupId": null })), with(t("k2", "", "p-away", "https://away2.example/"), json!({ "groupId": "kg" }))],
            "groups": [{ "id": "kg", "name": "Trips" }], "splits": [] } },
        "closedWindows": [], "settings": {} })
}

fn show(items: &[Item]) -> String {
    let one = |i: &Item| match i {
        Item::Tab { url, name, .. } => format!("{}{}", url.trim_start_matches("https://").trim_end_matches('/').replace(".example", ""), name.as_ref().map(|n| format!("={n}")).unwrap_or_default()),
        Item::Folder { name, children, .. } => format!("{name}({})", show(children)),
        Item::Split { children, .. } => format!("[{}]", show(children)),
    };
    items.iter().map(one).collect::<Vec<_>>().join(" ")
}

fn favorites(f: &Found) -> Vec<(&str, String)> {
    f.favorites.iter().map(|(p, i)| (p.as_str(), show(i))).collect()
}

fn agrees(f: &Found) {
    assert!(f.unread().is_empty(), "{:?} but {:?}", f.sidebar(), f.raw);
}

#[test]
fn each_profile_is_a_space_and_its_pins_come_once() {
    let f = sidebar(&made_up()).unwrap();
    assert_eq!(f.spaces.iter().map(|s| (s.name.as_str(), s.profile.as_str(), s.icon.as_deref())).collect::<Vec<_>>(), [("Me", "Default", Some("🏠")), ("Job", "Profile p-job", Some("🧪")), ("Away", "Profile p-away", None), ("Twin", "Profile p-job", None)]);
    // Two spaces with the same logins share a profile, named after the one they are of.
    assert_eq!(f.profiles, [("Default", "Me"), ("Profile p-job", "Job"), ("Profile p-away", "Away")].map(|(a, b)| (a.to_string(), b.to_string())));
    assert_eq!(favorites(&f), [("Default", "mail Tools(f)".to_string()), ("Profile p-job", String::new()), ("Profile p-away", "away".into())]);
    // The window used last decides the order.
    assert_eq!(show(&f.spaces[0].pinned), "extra row=My row Docs(in Deeper(deep))");
    assert_eq!((show(&f.spaces[0].open), show(&f.spaces[1].open), show(&f.spaces[2].pinned)), ("a1 a1 Folder(a2) [s2 s1]".into(), "job".into(), "Trips(away2)".into()));
    assert_eq!(f.spaces[0].theme.as_ref().map(|t| t.mode.as_str()), Some("light"));
    // The title that the copy in the front window hasn't loaded yet.
    assert!(matches!(&f.favorites[0].1[0], Item::Tab { title, .. } if title == "tile"));
    let left: Vec<_> = f.left.iter().map(|l| (l.kind.as_str(), l.what.as_str())).collect();
    assert_eq!(left, [("tab", "lost"), ("tab", "set"), ("other", "Sign-ins of the container Bank")]);
    agrees(&f);
}

#[test]
fn an_older_file_reads_the_same() {
    // Before version 6 a pin was three fields, and before 7 a split had `tabIds`. Copies of tiles had no key.
    let old = |id: &str, w: &str, row: bool| with(t(id, w, "default", "https://mail.example/"), json!({ "pinned": true, "pinnedAsRow": row, "pinnedUrl": "https://mail.example/" }));
    let strip = |mut v: Value| {
        v.as_object_mut().unwrap().remove("pin");
        v
    };
    let j = json!({ "version": 2, "profiles": [{ "id": "default", "name": "Personal" }], "windows": { "w1": { "id": "w1", "tabIds": ["a", "r", "x", "y"] }, "w2": { "id": "w2", "tabIds": ["a2"] } },
        "tabs": [strip(old("a", "w1", false)), strip(old("r", "w1", true)), strip(t("x", "w1", "default", "https://x.example/")), strip(t("y", "w1", "default", "https://y.example/")), strip(old("a2", "w2", false))],
        "splits": [{ "id": "s", "windowId": "w1", "tabIds": ["x", "y"], "sizes": [0.5, 0.5] }] });
    let f = sidebar(&j).unwrap();
    assert_eq!((favorites(&f), show(&f.spaces[0].pinned), show(&f.spaces[0].open)), (vec![("Default", "mail".to_string())], "mail".into(), "[x y]".into()));
    agrees(&f);
    // The same tile twice in one window is two.
    let mut twice = j.clone();
    twice["tabs"][4]["windowId"] = json!("w1");
    let f = sidebar(&twice).unwrap();
    assert_eq!(favorites(&f)[0].1, "mail mail");
    agrees(&f);
}

#[test]
fn a_last_window_that_was_closed_still_has_its_tabs() {
    let snap = |url: &str| json!({ "url": url, "title": "", "pin": null, "profileId": "default" });
    let j = json!({ "version": 11, "profiles": { "default": { "id": "default", "name": "Personal" } }, "windows": [], "tabs": [], "groups": [], "splits": [],
        "closedWindows": [
            { "kind": "window", "id": "old", "tabs": [snap("https://old.example/")], "groups": [] },
            { "kind": "window", "id": "c", "lastWindow": true, "tabs": [snap("https://a.example/"), snap("https://b.example/"), snap("https://c.example/"), snap("")],
              "groups": [{ "id": "g", "name": "G", "tabIndexes": [0] }], "splits": [{ "slots": [{ "tabId": "1" }, { "tabId": "2" }] }] }],
        "parkedPins": { "default": { "tabs": [with(snap("https://pin.example/"), json!({ "id": "k", "pin": { "as": "row" }, "groupId": null }))], "groups": [] } } });
    let f = sidebar(&j).unwrap();
    assert_eq!((show(&f.spaces[0].pinned), show(&f.spaces[0].open)), ("pin".into(), "G(a) [b c]".into()));
    agrees(&f);
}

#[test]
fn tabs_shared_by_all_windows_come_once_only_when_they_are_shared() {
    let mut j = json!({ "version": 11, "profiles": { "default": { "id": "default", "name": "P" } }, "windows": [{ "id": "w1", "tabIds": ["a"] }, { "id": "w2", "tabIds": ["b"] }],
        "tabs": [t("a", "w1", "default", "https://a.example/"), with(t("b", "w2", "default", "https://a.example/"), json!({ "pinKey": "a" }))], "settings": { "shareTabsAcrossWindows": true } });
    let f = sidebar(&j).unwrap();
    assert_eq!(show(&f.spaces[0].open), "a");
    agrees(&f);
    j["settings"] = json!({});
    let f = sidebar(&j).unwrap();
    assert_eq!(show(&f.spaces[0].open), "a a");
    agrees(&f);
}

#[test]
fn a_damaged_session_gives_way_to_the_newest_copy() {
    let d = std::env::temp_dir().join(format!("valerie-ardia-{}", crate::crypt::hex(&crate::crypt::random::<8>())));
    std::fs::create_dir_all(&d).unwrap();
    let with_name = |n: &str| json!({ "version": 11, "profiles": { "default": { "id": "default", "name": n } }, "tabs": [] });
    std::fs::write(d.join("session.json"), "{ \"version\": 11, \"tabs").unwrap();
    std::fs::write(d.join("session-backup-1.json"), json!({ "backupAt": 20, "session": with_name("newer") }).to_string()).unwrap();
    std::fs::write(d.join("session-backup-2.json"), json!({ "backupAt": 10, "session": with_name("older") }).to_string()).unwrap();
    assert_eq!(read(&d, None).unwrap().spaces[0].name, "newer");
    std::fs::remove_file(d.join("session-backup-1.json")).unwrap();
    std::fs::remove_file(d.join("session-backup-2.json")).unwrap();
    assert!(read(&d, None).is_err());
    std::fs::remove_dir_all(d).unwrap();
}

/// `VALERIE_ARDIA_FOLDER=<folder> cargo test -- --ignored a_real_ardia_folder`: counts only.
#[test]
#[ignore = "reads the folder in VALERIE_ARDIA_FOLDER"]
fn a_real_ardia_folder() {
    let f = read(&folder().unwrap(), None).unwrap();
    eprintln!("read {:?}, raw {:?}, bookmarks {}, history {}, left {}", f.sidebar(), f.raw, f.bookmarks.iter().map(|b| crate::moving::count(&b.1).tabs).sum::<usize>(), f.pages(|_| true).len(), f.left.len());
    agrees(&f);
}
