use super::*;

fn tab(id: &str, space: &str, url: &str, more: Value) -> Value {
    let mut t = json!({ "zenSyncId": id, "zenWorkspace": space, "pinned": false, "userContextId": 0, "index": 1, "entries": [{ "url": url, "title": id }] });
    t.as_object_mut().unwrap().extend(more.as_object().unwrap().clone());
    t
}

/// The shape of a file that the real Zen 1.28b wrote, with some damage added.
fn made_up() -> Value {
    let pin = |home: &str, more: Value| {
        let mut m = json!({ "pinned": true, "_zenPinnedInitialState": { "entry": { "url": home } } });
        m.as_object_mut().unwrap().extend(more.as_object().unwrap().clone());
        m
    };
    let marker = |id: &str, space: &str, group: &str| tab(id, space, "about:blank", json!({ "pinned": true, "zenIsEmpty": true, "groupId": group }));
    json!({
        "spaces": [
            { "uuid": "{home}", "name": "Home", "icon": "chrome://browser/skin/zen-icons/selectable/star.svg", "containerTabId": 0, "theme": { "gradientColors": [] } },
            { "uuid": "{work}", "name": "Work", "icon": "🚀", "containerTabId": 2, "locked": true, "theme": { "gradientColors": [{ "c": [120, 40, 190] }, { "c": [30, 90, 200], "isPrimary": true }], "opacity": 0.5 } },
            { "uuid": "{old}", "name": "", "containerTabId": 77, "theme": null }],
        "tabs": [
            tab("mail", "", "https://mail.example/inbox/7", pin("https://mail.example/", json!({ "zenEssential": true }))),
            tab("jobs", "", "https://jobs.example/", pin("https://jobs.example/", json!({ "zenEssential": true, "userContextId": 2 }))),
            tab("hidden", "", "https://hidden.example/", pin("https://hidden.example/", json!({ "zenEssential": true, "userContextId": 3 }))),
            tab("w-pin", "{work}", "https://w.example/7", pin("https://w.example/", json!({ "userContextId": 2, "zenStaticLabel": "Board" }))),
            marker("m1", "{home}", "f1"),
            tab("a", "{home}", "https://a.example/", pin("https://a.example/", json!({ "groupId": "f1" }))),
            marker("m2", "{home}", "f2"),
            tab("b", "{home}", "about:config", pin("https://b.example/", json!({ "groupId": "f2" }))),
            tab("a2", "{home}", "https://a2.example/", pin("about:blank", json!({ "groupId": "f1" }))),
            marker("m3", "{home}", "f3"),
            tab("s1", "{home}", "https://s1.example/", pin("https://s1.example/", json!({ "groupId": "sp" }))),
            tab("s2", "{home}", "https://s2.example/", pin("https://s2.example/", json!({ "groupId": "sp" }))),
            tab("a", "{home}", "https://a.example/", json!({})),
            tab("o1", "{home}", "https://o1.example/", json!({ "entries": [{ "url": "https://o0.example/" }, { "url": "https://o1.example/", "title": "O1" }, { "url": "https://o2.example/" }], "index": 2 })),
            tab("new", "{home}", "about:newtab", json!({})),
            tab("conf", "{home}", "about:config", json!({})),
            tab("g1", "{work}", "https://g1.example/", json!({ "groupId": "plain", "userContextId": 2 })),
            tab("shop", "{work}", "https://shop.example/", json!({ "userContextId": 4 })),
            tab("lost", "{gone}", "https://lost.example/", json!({}))],
        "folders": [
            { "id": "f1", "name": "Trips", "parentId": null, "workspaceId": "{home}" }, { "id": "f2", "name": "Japan", "parentId": "f1", "workspaceId": "{home}" },
            { "id": "f3", "name": "Empty", "parentId": null, "workspaceId": "{home}" }, { "id": "sp", "name": "", "parentId": "f3", "splitViewGroup": true, "workspaceId": null },
            { "id": "x", "name": "No marker", "parentId": null, "workspaceId": "{work}" }, { "id": "l1", "name": "Loop", "parentId": "l2", "workspaceId": "{old}" }, { "id": "l2", "name": "Loop 2", "parentId": "l1", "workspaceId": "{old}" }],
        "groups": [{ "id": "f1", "name": "Trips" }, { "id": "sp", "splitView": true }, { "id": "plain", "name": "Research", "color": "blue" }, { "id": "nobody", "name": "Closed" }],
        "splitViewData": [{ "groupId": "sp", "tabs": ["s1", "s2"] }]
    })
}

fn profile() -> PathBuf {
    let d = std::env::temp_dir().join(format!("valerie-zen-{}", crate::crypt::hex(&crate::crypt::random::<8>())));
    std::fs::create_dir_all(&d).unwrap();
    std::fs::write(d.join("containers.json"), r#"{"identities":[{"userContextId":2,"public":true,"name":"Job"},{"userContextId":3,"public":true,"name":"Bank"},{"userContextId":4,"public":true}]}"#).unwrap();
    d
}

fn lines(items: &[Item]) -> Vec<String> {
    items
        .iter()
        .map(|i| match i {
            Item::Tab { url, name, .. } => format!("{}{}", url.trim_start_matches("https://").trim_end_matches('/'), name.as_ref().map(|n| format!("={n}")).unwrap_or_default()),
            Item::Folder { name, children, .. } => format!("{name}({})", lines(children).join(" ")),
            Item::Split { children, .. } => format!("[{}]", lines(children).join(" ")),
        })
        .collect()
}

#[test]
fn everything_is_where_zen_shows_it() {
    let d = profile();
    let (f, main) = sidebar(&made_up(), &json!({}), &d).unwrap();
    assert_eq!(f.spaces.iter().map(|s| (s.name.as_str(), s.profile.as_str(), s.icon.as_deref())).collect::<Vec<_>>(), [("Home", "0", Some("★")), ("Work", "2", Some("🚀")), ("Space", "0", None)]);
    assert_eq!(lines(&f.spaces[0].pinned), ["Trips(a.example Japan(b.example) a2.example)", "Empty([s1.example s2.example])"]);
    assert_eq!(lines(&f.spaces[0].open), ["o1.example"]);
    assert_eq!(lines(&f.spaces[1].pinned), ["w.example=Board", "No marker()"]);
    assert_eq!(lines(&f.spaces[1].open), ["Research(g1.example)", "shop.example"]);
    assert_eq!(lines(&f.spaces[2].pinned), ["Loop()", "Loop 2()"]);
    assert_eq!(f.favorites.iter().map(|(p, i)| (p.as_str(), lines(i).join(" "))).collect::<Vec<_>>(), [("0", "mail.example".to_string()), ("2", "jobs.example".into())]);
    assert_eq!((main.as_str(), f.profiles.clone()), ("0", vec![("0".into(), "Home".into()), ("2".into(), "Job".into()), ("4".into(), "Shopping".into())]));
    let theme = f.spaces[1].theme.clone().unwrap();
    assert!(f.spaces[0].theme.is_none() && theme.background.len() == 2);
    // What has no page elsewhere, and what Zen itself doesn't show.
    assert_eq!(f.left.iter().map(|l| (l.kind.as_str(), l.what.as_str())).collect::<Vec<_>>(), [("tab", "hidden"), ("tab", "conf"), ("tab", "lost")]);
    let mut got = f.sidebar();
    got.tabs += f.left.len();
    assert_eq!(got, f.raw);
    let notes = f.notes.join("\n");
    assert!(notes.contains("space Work.") && notes.contains("1 tab was in the container Shopping"), "{notes}");
    std::fs::remove_dir_all(d).unwrap();
}

/// Asleep since it was made, a tab names no space.
#[test]
fn a_tab_without_a_space_stays_with_its_neighbours() {
    let d = profile();
    let mut json = made_up();
    for t in json["tabs"].as_array_mut().unwrap() {
        if ["b", "s1", "s2", "o1", "a2"].contains(&t["zenSyncId"].as_str().unwrap()) {
            t["zenWorkspace"] = Value::Null;
        }
    }
    std::fs::write(d.join("prefs.js"), "user_pref(\"zen.workspaces.active\", \"{old}\");\n").unwrap();
    let (f, _) = sidebar(&json, &json!({}), &d).unwrap();
    let (g, _) = sidebar(&made_up(), &json!({}), &d).unwrap();
    let shown = |f: &Found| f.spaces.iter().map(|s| (lines(&s.pinned), lines(&s.open))).collect::<Vec<_>>();
    assert_eq!(shown(&f), shown(&g));
    std::fs::remove_dir_all(d).unwrap();
}

#[test]
fn windows_and_settings_that_change_it() {
    let d = profile();
    let windows = json!({ "windows": [
        { "tabs": [tab("a", "{home}", "https://a.example/", json!({})), tab("fresh", "{work}", "https://fresh.example/", json!({ "userContextId": 2 }))] },
        { "isZenUnsynced": true, "tabs": [tab("blank", "", "https://blank.example/", json!({}))] }] });
    std::fs::write(d.join("prefs.js"), "user_pref(\"zen.workspaces.active\", \"{work}\");\nuser_pref(\"zen.workspaces.separate-essentials\", false);\n").unwrap();
    let (f, _) = sidebar(&made_up(), &windows, &d).unwrap();
    // All essentials show in every space, and a blank window's tab goes to the space in use.
    assert_eq!(lines(&f.favorites[0].1), ["mail.example", "jobs.example", "hidden.example"]);
    assert_eq!(lines(&f.spaces[1].open).last().unwrap(), "blank.example");
    assert_eq!(f.unread(), []);
    std::fs::write(d.join("prefs.js"), "user_pref(\"zen.window-sync.sync-only-pinned-tabs\", true);\n").unwrap();
    let (f, _) = sidebar(&made_up(), &windows, &d).unwrap();
    assert_eq!(lines(&f.spaces[1].open), ["Research(g1.example)", "shop.example", "fresh.example"]);
    assert_eq!(f.unread(), []);
    std::fs::remove_dir_all(d).unwrap();
}

#[test]
fn a_broken_file_gives_way_to_zens_own_copy() {
    let d = profile();
    assert!(format!("{:#}", sidebar_file(&d, &json!({})).unwrap_err()).contains("older than 1.18"));
    // LZ4 may leave a file as it is: one run of plain bytes.
    let write = |name: &str, v: &Value| {
        let text = v.to_string().into_bytes();
        let mut head = vec![0xf0u8];
        let mut n = text.len() - 15;
        while n >= 255 {
            head.push(255);
            n -= 255;
        }
        head.push(n as u8);
        std::fs::write(d.join(name), [&b"mozLz40\0"[..], &(text.len() as u32).to_le_bytes(), &head, &text].concat()).unwrap();
    };
    std::fs::create_dir_all(d.join("zen-sessions-backup")).unwrap();
    std::fs::write(d.join("zen-sessions.jsonlz4"), "mozLz40\0rubbish").unwrap();
    write("zen-sessions-backup/clean.jsonlz4", &json!({ "spaces": [], "padding": "0123456789012345" }));
    write("zen-sessions-backup/zen-sessions-2026-12-20-03.jsonlz4", &json!({ "spaces": [{ "uuid": "older" }] }));
    write("zen-sessions-backup/zen-sessions-2026-12-23-21.jsonlz4", &json!({ "spaces": [{ "uuid": "newest" }] }));
    assert_eq!(sidebar_file(&d, &json!({})).unwrap()["spaces"][0]["uuid"], "newest");
    std::fs::remove_dir_all(d).unwrap();
}

/// `VALERIE_ZEN_FOLDER=<folder> cargo test -- --ignored a_real_zen_folder`: counts only.
#[test]
#[ignore = "reads the folder in VALERIE_ZEN_FOLDER"]
fn a_real_zen_folder() {
    let (profile, others) = folder().unwrap();
    let f = read(&profile, &others).unwrap();
    eprintln!("read {:?}, raw {:?}, bookmarks {}, history {}, left {}, others {}", f.sidebar(), f.raw, f.bookmarks.iter().map(|b| crate::moving::count(&b.1).tabs).sum::<usize>(), f.pages(|_| true).len(), f.left.len(), others.len());
    assert_eq!(f.unread(), []);
    // What Zen itself showed at that time, when it was asked.
    if let Ok(want) = std::fs::read(profile.join("want.json")) {
        let want: Value = serde_json::from_slice(&want).unwrap();
        for (s, w) in f.spaces.iter().zip(want["spaces"].as_array().unwrap()) {
            assert_eq!(json!([s.name, lines(&s.pinned), lines(&s.open)]), *w);
        }
        for (c, items) in &f.favorites {
            assert_eq!(json!(lines(items)), want["rows"][c].as_array().cloned().map(Value::from).unwrap_or(json!([])), "row {c}");
        }
        assert_eq!(f.spaces.len(), want["spaces"].as_array().unwrap().len());
    }
}
