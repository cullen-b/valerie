use super::*;
use crate::moving::Item;
use crate::moving_chrome::tests::names;
use crate::moving_sessions::tests::{beside as extra, file, page, put as at};
use serde_json::json;

/// A folder of Vivaldi's with these settings and tabs: place, JSON beside it, pinned.
fn folder(name: &str, settings: Value, tabs: &[(&str, Value, bool)]) -> PathBuf {
    let dir = std::env::temp_dir().join(format!("valerie-viv-{name}-{}", crate::crypt::hex(&crate::crypt::random::<6>())));
    let p = dir.join("Default");
    std::fs::create_dir_all(p.join("Sessions")).unwrap();
    std::fs::write(dir.join("Local State"), json!({ "profile": { "info_cache": { "Default": { "name": "Person 1" } } } }).to_string()).unwrap();
    std::fs::write(p.join("Preferences"), json!({ "vivaldi": settings }).to_string()).unwrap();
    std::fs::write(p.join("Sessions/Session_5"), session(tabs)).unwrap();
    dir
}

fn session(tabs: &[(&str, Value, bool)]) -> Vec<u8> {
    let mut c = Vec::new();
    for (i, (name, json, pinned)) in tabs.iter().enumerate() {
        let id = i as i32 + 1;
        c.extend(at(1, id, i as i32));
        let url = if name.contains("://") { name.to_string() } else { format!("https://{name}.example/") };
        c.extend([page(id, 0, &url, name), extra(id, &json.to_string())]);
        c.push((12, [id.to_le_bytes(), [u8::from(*pinned), 0, 0, 0]].concat()));
    }
    file(&c, None)
}

fn shown(dir: &Path) -> (Vec<String>, crate::moving::Found) {
    let f = crate::moving_chrome::read("vivaldi", dir, None).unwrap();
    let one = |s: &crate::moving::FoundSpace| format!("{}{}: {} | {}", s.name, s.icon.clone().unwrap_or_default(), names(&s.pinned), names(&s.open));
    (f.spaces.iter().map(one).collect(), f)
}

#[test]
fn workspaces_stacks_tiles_and_names() {
    let tile = |id: &str, n: i32| json!({ "id": id, "index": n, "layout": "row", "type": "selection" });
    let dir = folder("all", json!({ "workspaces": { "list": [{ "id": 1700000000002.0, "name": "Trip" }, { "id": 1700000000001.0, "name": "Work", "emoji": "💼" }, { "id": 1700000000003.0, "name": "Empty" }] } }), &[
        ("pin", json!({ "workspaceId": 1.700000000001e12 }), true),
        ("a", json!({}), false),
        ("b", json!({ "group": "g1", "fixedGroupTitle": "Mine ★", "workspaceId": 1.700000000001e12 }), false),
        ("t2", json!({ "tiling": tile("x", 1) }), false),
        ("c", json!({ "group": "g1", "fixedGroupTitle": "Mine ★", "workspaceId": 1.700000000001e12, "fixedTitle": "Called" }), false),
        ("between", json!({}), false),
        ("t1", json!({ "tiling": tile("x", 0) }), false),
        ("alone", json!({ "group": "g2", "tiling": tile("y", 0) }), false),
        ("d", json!({ "group": "g3", "workspaceId": 1.700000000002e12 }), false),
        ("e", json!({ "group": "g3", "workspaceId": 1.700000000002e12 }), false),
        ("gone", json!({ "workspaceId": 99 }), false),
        ("panel", json!({ "panelId": "WEBPANEL_1" }), false),
        ("chrome://vivaldi-webui/startpage?section=Speed-dials", json!({}), false),
    ]);
    let (spaces, f) = shown(&dir);
    assert_eq!(spaces, [":  | a (t1 t2) between alone gone", "Trip:  | Stack[d e]", "Work💼: pin | Mine ★[b Called]", "Empty:  | "]);
    assert_eq!((f.sidebar(), f.unread().len(), f.left.len()), (f.raw, 0, 0));
    std::fs::remove_dir_all(dir).unwrap();
}

#[test]
fn a_plain_window_with_nothing_in_it_is_no_space() {
    let dir = folder("only", json!({ "workspaces": { "list": [{ "id": 7, "name": "Work" }] } }), &[("chrome://vivaldi-webui/startpage", json!({}), false), ("a", json!({ "workspaceId": 7 }), false)]);
    let (spaces, f) = shown(&dir);
    assert_eq!((spaces, f.sidebar()), (vec!["Work:  | a".to_string()], f.raw));
    std::fs::remove_dir_all(dir).unwrap();
}

#[test]
fn panels_saved_sessions_and_notes() {
    let panels = json!([{ "title": "Help", "url": "https://help.vivaldi.com/" }, { "title": "Chat", "url": "https://chat.example/" }]);
    let dir = folder("rest", json!({ "panels": { "web": { "elements": panels } } }), &[("a", json!({}), false)]);
    let p = dir.join("Default");
    std::fs::write(p.join("Notes"), json!({ "children": [{ "type": "folder", "children": [{ "type": "note", "content": "x" }] }, { "type": "note", "content": "" , "subject": "" }, { "type": "trash", "children": [{ "type": "note", "content": "y" }] }] }).to_string()).unwrap();
    std::fs::write(p.join("Sessions/s1.bin"), session(&[("one", json!({ "group": "g", "workspaceId": 5 }), false), ("two", json!({ "group": "g", "workspaceId": 5 }), false), ("three", json!({}), true)])).unwrap();
    std::fs::write(p.join("Sessions/bad.bin"), "nothing").unwrap();
    let list = json!([{ "guid": "root", "type": 1, "children": [
        { "title": "Monday", "filename": "s1.bin", "workspaces": [{ "id": 5, "name": "Work" }] }, { "title": "Broken", "filename": "bad.bin" }, { "title": "Out", "filename": "../../x" }, { "title": "", "filename": "s1.bin" },
        { "guid": "00000000-0000-5000-a000-000000000003", "type": 1, "children": [{ "title": "Thrown away", "filename": "s1.bin" }] }] }]);
    std::fs::write(p.join("Sessions/sessions.json"), list.to_string()).unwrap();
    let (_, f) = shown(&dir);
    assert_eq!(names(&f.bookmarks[0].1), "Web Panels[Chat] Saved Sessions[Monday[three Work[Stack[one two]]]]");
    let mut ids = Vec::new();
    fn all(items: &[Item], out: &mut Vec<String>) {
        for i in items {
            match i {
                Item::Tab { id, .. } => out.push(id.clone()),
                Item::Folder { id, children, .. } | Item::Split { id, children } => {
                    out.push(id.clone());
                    all(children, out);
                }
            }
        }
    }
    all(&f.bookmarks[0].1, &mut ids);
    all(&f.spaces[0].open, &mut ids);
    assert_eq!(ids.iter().collect::<HashSet<_>>().len(), ids.len(), "{ids:?}");
    let left: Vec<&str> = f.left.iter().map(|l| l.what.as_str()).collect();
    assert_eq!(left, ["The saved session Broken", "1 note"]);
    std::fs::remove_dir_all(dir).unwrap();
}
