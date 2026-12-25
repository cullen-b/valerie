use super::*;
use serde_json::json;

fn outline(items: &[Item]) -> Value {
    items
        .iter()
        .map(|i| match i {
            Item::Tab { url, title, .. } => json!({ "url": url, "title": title }),
            Item::Folder { name, children, .. } => json!({ "folder": name, "in": outline(children) }),
            Item::Split { children, .. } => json!({ "split": outline(children) }),
        })
        .collect()
}

/// Reads folders that the real Firefox wrote (VALERIE_FOLDERS, with colons between them) and prints what's in them.
#[test]
#[ignore = "needs a folder of a real Firefox"]
fn what_firefox_has() {
    for f in std::env::var("VALERIE_FOLDERS").unwrap().split(':') {
        let one = Profile { name: "default-release".into(), folder: f.into() };
        let found = read(&[one], &[]).unwrap();
        let spaces: Vec<Value> = found.spaces.iter().map(|s| json!({ "name": s.name, "profile": s.profile, "icon": s.icon, "theme": s.theme.is_some(), "pinned": outline(&s.pinned), "open": outline(&s.open) })).collect();
        let marks: Vec<Value> = found.bookmarks.iter().map(|b| outline(&b.1)).collect();
        let (got, raw) = (found.sidebar(), found.raw);
        println!("==={f}\n{}", json!({ "spaces": spaces, "profiles": found.profiles, "bookmarks": marks, "history": found.pages(|_| true).len(), "notes": found.notes,
            "left": found.left.iter().map(|l| json!([l.kind, l.what, l.why])).collect::<Vec<_>>(), "read": [got.tabs, got.folders, got.splits, got.spaces], "raw": [raw.tabs, raw.folders, raw.splits, raw.spaces],
            "unread": found.unread().iter().map(|l| l.what.clone()).collect::<Vec<_>>(), "logins": firefox::passwords(f.as_ref(), "firefox").map(|p| p.all.len()).ok() }));
    }
}

struct Dir(PathBuf);

impl Drop for Dir {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

/// A profile with this session. The LZ4 block has nothing but plain bytes.
fn profile(session: &Value) -> (Dir, Profile) {
    let d = Dir(std::env::temp_dir().join(format!("valerie-fox-{}", crate::crypt::hex(&crate::crypt::random::<8>()))));
    let folder = d.0.join("x");
    std::fs::create_dir_all(&folder).unwrap();
    let text = session.to_string().into_bytes();
    let mut block = vec![0xf0];
    block.extend(vec![255; (text.len() - 15) / 255]);
    block.push(((text.len() - 15) % 255) as u8);
    block.extend(&text);
    std::fs::write(folder.join("sessionstore.jsonlz4"), [&b"mozLz40\0"[..], &(text.len() as u32).to_le_bytes(), &block].concat()).unwrap();
    let boxes = json!({ "identities": [
        { "userContextId": 1, "public": true, "icon": "fingerprint", "color": "blue", "l10nId": "user-context-personal" },
        { "userContextId": 6, "public": true, "icon": "cart", "color": "pink", "name": "Shop" },
        { "userContextId": 7, "public": true, "icon": "circle", "color": "red", "name": "tmp4" } ] });
    std::fs::write(folder.join("containers.json"), boxes.to_string()).unwrap();
    (d, Profile { name: "default-release".into(), folder })
}

fn tab(url: &str, more: Value) -> Value {
    let mut t = json!({ "entries": [{ "url": "https://before.example/", "title": "Before" }, { "url": url, "title": url }], "index": 2 });
    t.as_object_mut().unwrap().extend(more.as_object().unwrap().clone());
    t
}

fn lines(items: &[Item]) -> String {
    items
        .iter()
        .map(|i| match i {
            Item::Tab { url, .. } => url.trim_start_matches("https://").trim_end_matches(".example/").to_string(),
            Item::Folder { name, children, .. } => format!("{name}({})", lines(children)),
            Item::Split { children, .. } => format!("[{}]", lines(children)),
        })
        .collect::<Vec<_>>()
        .join(" ")
}

fn picture(f: &Found) -> Vec<(String, String, String)> {
    f.spaces.iter().map(|s| (s.name.clone(), lines(&s.pinned), lines(&s.open))).collect()
}

fn u(name: &str) -> String {
    format!("https://{name}.example/")
}

#[test]
fn containers_groups_splits_and_hidden_tabs() {
    let session = json!({ "windows": [
        { "groups": [{ "id": "g1", "name": "Trips", "color": "blue" }, { "id": "g2", "name": "", "color": "gray" }], "tabs": [
            tab(&u("pin"), json!({ "pinned": true })), tab(&u("shop-pin"), json!({ "pinned": true, "userContextId": 6 })),
            tab(&u("a"), json!({ "groupId": "g1" })), tab(&u("b"), json!({ "groupId": "g1", "userContextId": 6 })), tab(&u("c"), json!({ "groupId": "g1", "splitViewId": 3 })), tab(&u("d"), json!({ "groupId": "g1", "splitViewId": 3 })),
            tab(&u("away"), json!({ "hidden": true })),
            tab(&u("half"), json!({ "splitViewId": 4 })), tab(&u("other-half"), json!({ "splitViewId": 4, "userContextId": 6 })),
            tab(&u("passing"), json!({ "userContextId": 7 })), tab("about:newtab", json!({ "groupId": "g2" })), tab("about:config", json!({})), tab(&format!("about:reader?url={}", "https%3A%2F%2Fread.example%2F"), json!({})),
            json!({ "entries": [], "userTypedValue": u("loading"), "userTypedClear": 1 }), json!({ "entries": [], "userTypedValue": "a search" }) ] },
        { "isPrivate": true, "tabs": [tab(&u("secret"), json!({}))] },
        { "isPopup": true, "tabs": [tab(&u("popup"), json!({}))] },
        { "tabs": [tab(&u("second"), json!({}))] } ],
        "savedGroups": [{ "id": "g1", "name": "Trips", "tabs": [{ "state": tab(&u("a"), json!({})) }] }, { "id": "g9", "name": "", "color": "cyan", "tabs": [{ "state": tab(&u("put-away"), json!({})) }] }] });
    let (_d, p) = profile(&session);
    let f = read(&[p], &["Old one".into()]).unwrap();
    let want = [("", "pin", "Trips(a [c d]) half passing read loading Hidden Tabs(away) second"), ("Shop", "shop-pin", "Trips(b) other-half")];
    assert_eq!(picture(&f), want.map(|(a, b, c)| (a.to_string(), b.to_string(), c.to_string())));
    assert_eq!((f.spaces[1].icon.as_deref(), f.spaces[1].theme.is_some(), f.spaces[1].profile.as_str()), (Some("🛒"), true, "x|6"));
    assert_eq!(f.profiles, [("x|0".to_string(), "Personal".to_string()), ("x|6".into(), "Shop".into())]);
    assert_eq!(f.left.iter().map(|l| l.what.as_str()).collect::<Vec<_>>(), ["about:config", "https://popup.example/", "The Firefox profile Old one"]);
    assert_eq!((f.unread(), lines(&f.bookmarks[0].1)), (vec![], "Closed Groups(Cyan Group(put-away))".into()));
}

#[test]
fn the_tabs_from_before_firefox_was_started() {
    let last = json!({ "session": { "lastUpdate": 50 }, "windows": [{ "tabs": [tab(&u("one"), json!({})), tab(&u("two"), json!({}))] }] });
    let closed = |at: u64| json!([{ "closedAt": 9, "tabs": [tab(&u("older"), json!({}))] }, { "closedAt": at, "tabs": [tab(&u("closed"), json!({}))] }]);
    let look = |open: &str, closed: Value| {
        let (_d, p) = profile(&json!({ "windows": [{ "tabs": [tab(open, json!({}))] }], "_closedWindows": closed, "lastSessionState": last }));
        let f = read(&[p], &[]).unwrap();
        (lines(&f.spaces[0].open), lines(&f.bookmarks[0].1), f.notes.len())
    };
    // Nothing is open: whatever was there last.
    assert_eq!(look("about:home", closed(10)), ("one two".into(), String::new(), 1));
    assert_eq!(look("about:home", closed(60)), ("closed".into(), "Tabs From Last Time(one two)".into(), 1));
    // Something is: the others are put beside the bookmarks.
    assert_eq!(look(&u("two"), closed(60)), ("two".into(), "Tabs From Last Time(one)".into(), 0));
}

/// The page that says it couldn't open the windows again has them in a form on it.
#[test]
fn windows_that_firefox_could_not_open_again() {
    let inner = json!({ "windows": [{ "tabs": [tab(&u("lost"), json!({ "pinned": true })), tab(&u("found"), json!({}))] }] });
    let (_d, p) = profile(&json!({ "windows": [{ "tabs": [tab("about:sessionrestore", json!({ "formdata": { "id": { "sessionData": inner } } }))] }] }));
    let f = read(&[p], &[]).unwrap();
    assert_eq!((lines(&f.spaces[0].pinned), lines(&f.spaces[0].open)), ("lost".into(), "found".into()));
}

#[test]
fn a_file_that_cannot_be_read_is_said() {
    let (_d, p) = profile(&json!({ "windows": [], "more": "than fifteen bytes" }));
    std::fs::write(p.folder.join("sessionstore.jsonlz4"), "nonsense").unwrap();
    let f = read(&[p], &[]).unwrap();
    assert_eq!(f.left.iter().map(|l| l.what.as_str()).collect::<Vec<_>>(), ["Open tabs"]);
}
