use super::*;
use crate::moving_chromium::Key;

pub fn names(items: &[Item]) -> String {
    let one = |i: &Item| match i {
        Item::Tab { title, url, name, .. } => name.clone().unwrap_or(if title.is_empty() { url.clone() } else { title.clone() }),
        Item::Folder { name, children, .. } => format!("{name}[{}]", names(children)),
        Item::Split { children, .. } => format!("({})", names(children)),
    };
    items.iter().map(one).collect::<Vec<_>>().join(" ")
}

/// Prints what is read of the folder VALERIE_CHROME_FOLDER (or of the browser in VALERIE_LIKE), with the key in its file
/// test-key, and writes it as JSON beside it to be compared with what the browser says itself.
#[test]
#[ignore = "needs a folder"]
fn what_chrome_has() {
    let browser = std::env::var("VALERIE_LIKE").unwrap_or("chrome".into());
    for root in std::env::var("VALERIE_FOLDERS").unwrap().split(':').map(PathBuf::from) {
        let key = std::fs::read_to_string(root.join("test-key")).ok().map(|k| Key::new(&k).unwrap());
        let f = read(&browser, &root, key.as_ref()).unwrap();
        fn json(items: &[Item]) -> Value {
            items.iter().map(|i| match i {
                Item::Tab { url, title, name, .. } => serde_json::json!({ "url": url, "title": title, "name": name }),
                Item::Folder { name, children, .. } => serde_json::json!({ "folder": name, "in": json(children) }),
                Item::Split { children, .. } => serde_json::json!({ "split": json(children) }),
            }).collect()
        }
        let c = |c: Count| serde_json::json!([c.tabs, c.folders, c.splits, c.spaces]);
        let out = serde_json::json!({
            "spaces": f.spaces.iter().map(|s| serde_json::json!({ "name": s.name, "profile": s.profile, "icon": s.icon, "theme": s.theme.is_some(), "pinned": json(&s.pinned), "open": json(&s.open) })).collect::<Vec<_>>(),
            "bookmarks": f.bookmarks.iter().map(|(p, b)| serde_json::json!([p, json(b)])).collect::<Vec<_>>(),
            "profiles": f.profiles, "notes": f.notes, "left": f.left, "read": c(f.sidebar()), "raw": c(f.raw), "unread": f.unread().len(), "history": f.pages(|_| true).len(),
        });
        println!("==={}\n{out}", root.display());
    }
}
