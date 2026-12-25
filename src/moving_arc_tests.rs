use super::*;
use serde_json::json;

fn tab(url: &str, title: &str, named: Option<&str>) -> (Value, Option<String>) {
    (json!({ "tab": { "savedURL": url, "savedTitle": title } }), named.map(str::to_string))
}

/// Arc's flat list from a tree. Each entry: id, data, title, children.
type Row<'a> = (&'a str, Value, Option<&'a str>, &'a [&'a str]);

fn items(rows: &[Row]) -> Value {
    let parent = |id: &str| rows.iter().find(|r| r.3.contains(&id)).map(|r| r.0);
    rows.iter().flat_map(|(id, data, title, kids)| [json!(id), json!({ "id": id, "data": data, "title": title, "childrenIds": kids, "parentID": parent(id) })]).collect::<Vec<_>>().into()
}

/// A made-up sidebar with the awkward things in it.
pub fn made_up() -> Value {
    let t = |u: &str, s: &str| tab(u, s, None).0;
    let (list, split, top) = (json!({ "list": {} }), json!({ "splitView": { "layoutOrientation": "horizontal" } }), json!({ "itemContainer": { "containerType": {} } }));
    let rows: Vec<Row> = vec![
        ("fav", top.clone(), None, &["f1"]),
        ("f1", t("https://mail.example/", "Mail"), None, &[]),
        ("favw", top.clone(), None, &["f2"]),
        ("f2", t("https://mail.example/", "Work mail"), None, &[]),
        ("p1", top.clone(), None, &["a", "docs", "e1", "s1", "a2"]),
        ("a", t("https://a.example/", "A page"), Some("My A"), &[]),
        ("docs", list.clone(), Some("Docs"), &["b", "deep", "none"]),
        ("b", t("https://b.example/", "B"), Some("B"), &[]),
        ("deep", list.clone(), Some("Docs"), &["c"]),
        ("c", t("https://c.example/", "C"), None, &[]),
        ("none", list.clone(), None, &[]),
        ("e1", json!({ "easel": {} }), Some("Moodboard"), &[]),
        ("s1", split, None, &["l", "r"]),
        ("l", t("https://left.example/", "L"), None, &[]),
        ("r", t("https://right.example/", "R"), None, &[]),
        ("a2", t("https://a.example/", "A page"), None, &[]),
        ("u1", top.clone(), None, &["o1", "own", "hello"]),
        ("o1", t("https://open.example/", "Open"), None, &[]),
        ("own", t("arc://settings", "Settings"), None, &[]),
        ("hello", json!({ "welcomeToArc": {} }), None, &[]),
        ("p2", top.clone(), None, &["w"]),
        ("w", t("https://work.example/", "W"), None, &[]),
        ("u2", top.clone(), None, &[]),
        ("p3", top.clone(), None, &["x"]),
        ("x", t("https://x.example/", "X"), None, &[]),
        ("lost", t("https://lost.example/", "Lost"), None, &[]),
    ];
    let work = json!({ "custom": { "_0": { "directoryBasename": "Profile 1", "machineID": "m" } } });
    let color = |r: f64, g: f64, b: f64| json!({ "red": r, "green": g, "blue": b, "alpha": 1, "colorSpace": "extendedSRGB" });
    json!({ "version": 1, "sidebar": { "containers": [{ "global": {} }, {
        "items": items(&rows),
        "topAppsContainerIDs": [work, "favw", { "default": true }, "fav"],
        "spaces": [
            "S1", { "id": "S1", "title": "Home", "profile": { "default": true }, "containerIDs": ["unpinned", "u1", "pinned", "p1"], "customInfo": { "iconType": { "icon": "planet" },
                "windowTheme": { "background": { "single": { "_0": { "contentOverBackgroundAppearance": "light", "style": { "color": { "_0": { "blendedGradient": { "_0": { "baseColors": [color(0.4, 0.7, 0.8), color(0.5, 0.4, 0.8)], "modifiers": { "intensityFactor": 0.9 } } } } } } } } },
                    "primaryColorPalette": { "midTone": color(0.4, 0.7, 0.8) } } } },
            "S2", { "id": "S2", "title": "Work", "profile": work, "containerIDs": ["unpinned", "u2", "pinned", "p2"], "customInfo": { "iconType": { "emoji_v2": "🧪" } } },
            "S3", { "id": "S3", "profile": { "default": true }, "containerIDs": ["pinned", "p3"], "customInfo": {} },
        ],
    }] } })
}

pub fn found() -> Found {
    let mut f = sidebar(&made_up()).unwrap();
    f.profiles = vec![("Default".into(), "Personal".into()), ("Profile 1".into(), "Work".into())];
    f
}

fn show(items: &[Item]) -> String {
    items
        .iter()
        .map(|i| match i {
            Item::Tab { url, name, .. } => format!("{}{}", url.trim_start_matches("https://").trim_end_matches("/").trim_end_matches(".example"), name.as_ref().map(|n| format!("={n}")).unwrap_or_default()),
            Item::Folder { name, children, .. } => format!("{name}({})", show(children)),
            Item::Split { children, .. } => format!("[{}]", show(children)),
        })
        .collect::<Vec<_>>()
        .join(" ")
}

#[test]
fn every_space_comes_out_as_arc_shows_it() {
    let f = found();
    assert_eq!(f.spaces.iter().map(|s| (s.name.as_str(), s.profile.as_str(), s.icon.as_deref())).collect::<Vec<_>>(), [("Home", "Default", Some("🪐")), ("Work", "Profile 1", Some("🧪")), ("", "Default", None)]);
    // A name that only repeats the page's title isn't one somebody gave it.
    assert_eq!(show(&f.spaces[0].pinned), "a=My A Docs(b Docs(c) Folder()) [left right] a");
    assert_eq!((show(&f.spaces[0].open), show(&f.spaces[1].pinned), show(&f.spaces[2].pinned)), ("open".into(), "work".into(), "x".into()));
    assert_eq!(f.favorites.iter().map(|(p, i)| (p.as_str(), show(i))).collect::<Vec<_>>(), [("Profile 1", "mail".to_string()), ("Default", "mail".into())]);
}

#[test]
fn what_cannot_come_is_named_and_the_counts_agree() {
    let mut f = found();
    assert_eq!(f.raw, Count { tabs: 13, folders: 3, splits: 1, spaces: 3 });
    assert_eq!(f.sidebar().tabs, 11);
    assert!(f.unread().is_empty());
    let mut left: Vec<_> = f.left.iter().map(|l| (l.kind.as_str(), l.what.as_str())).collect();
    left.sort();
    assert_eq!(left, [("other", "Moodboard"), ("tab", "Lost"), ("tab", "Settings")]);
    // A tab that reading lost would be noticed.
    f.spaces[1].pinned.clear();
    assert_eq!(f.unread().iter().map(|l| l.what.as_str()).collect::<Vec<_>>(), ["1 tab"]);
}

#[test]
fn a_file_that_is_not_a_sidebar_is_an_error_and_not_an_empty_import() {
    assert!(sidebar(&json!({})).is_err());
    assert!(sidebar(&json!({ "sidebar": { "containers": [{ "global": {} }] } })).is_err());
}

#[test]
fn a_space_keeps_its_colors_and_stays_readable() {
    let f = found();
    let t = f.spaces[0].theme.clone().unwrap();
    assert_eq!((t.mode.as_str(), t.background.len()), ("light", 2));
    let c = |h: &str| -> Rgb { [1, 3, 5].map(|i| u8::from_str_radix(&h[i..i + 2], 16).unwrap() as f64 / 255.0) };
    for g in &t.background {
        assert!(contrast(c(t.foreground.as_ref().unwrap()), c(g)) >= 6.9 && contrast(c(&t.accent), c(g)) >= 2.9, "{t:?}");
    }
    assert!(f.spaces[1].theme.is_none());
}
