use super::*;

fn text(s: &str) -> Vec<u8> {
    let mut out = [(s.len() as i32).to_le_bytes().to_vec(), s.as_bytes().to_vec()].concat();
    out.resize(out.len().next_multiple_of(4), 0);
    out
}

fn text16(s: &str) -> Vec<u8> {
    let units: Vec<u8> = s.encode_utf16().flat_map(u16::to_le_bytes).collect();
    let mut out = [(units.len() as i32 / 2).to_le_bytes().to_vec(), units].concat();
    out.resize(out.len().next_multiple_of(4), 0);
    out
}

fn ints(n: &[i32]) -> Vec<u8> {
    n.iter().flat_map(|n| n.to_le_bytes()).collect()
}

fn pickle(parts: &[Vec<u8>]) -> Vec<u8> {
    let body = parts.concat();
    [ints(&[body.len() as i32]), body].concat()
}

pub fn page(tab: i32, n: i32, url: &str, title: &str) -> (u8, Vec<u8>) {
    (6, pickle(&[ints(&[tab, n]), text(url), text16(title), text("state")]))
}

pub fn put(window: i32, tab: i32, place: i32) -> Vec<(u8, Vec<u8>)> {
    vec![(0, ints(&[window, tab])), (2, ints(&[tab, place]))]
}

/// Its group (25) or its split (36).
pub fn member_of(id: u8, tab: i32, token: Option<u64>) -> (u8, Vec<u8>) {
    let t = token.unwrap_or(0).to_le_bytes();
    (id, [ints(&[tab, 0]), t.to_vec(), t.to_vec(), ints(&[i32::from(token.is_some()), 0])].concat())
}

pub fn about(token: u64, title: &str, color: i32, saved: &str) -> (u8, Vec<u8>) {
    let t = token.to_le_bytes().to_vec();
    let mut parts = vec![t.clone(), t, text16(title), ints(&[color, 1, i32::from(!saved.is_empty())])];
    if !saved.is_empty() {
        parts.push(text(saved));
    }
    (27, pickle(&parts))
}

/// The JSON that Vivaldi keeps beside a tab.
pub fn beside(tab: i32, json: &str) -> (u8, Vec<u8>) {
    (21, pickle(&[ints(&[tab]), text(json)]))
}

/// A session file. With a key, each change is locked by itself.
pub fn file(changes: &[(u8, Vec<u8>)], key: Option<&Key>) -> Vec<u8> {
    let mut out = [b"SNSS".to_vec(), ints(&[if key.is_some() { 5 } else { 3 }])].concat();
    for (id, d) in [(255, Vec::new())].iter().chain(changes) {
        let body = [vec![*id], d.clone()].concat();
        match key {
            Some(k) => {
                let locked = k.lock_bytes(&body);
                out.extend([ints(&[locked.len() as i32]), locked].concat());
            }
            None => out.extend([(body.len() as u16).to_le_bytes().to_vec(), body].concat()),
        }
    }
    out
}

fn urls(s: &Session) -> Vec<Vec<&str>> {
    s.windows.iter().map(|w| w.tabs.iter().map(|t| t.url.as_str()).collect()).collect()
}

#[test]
fn doing_the_changes_again_gives_what_is_open() {
    let mut c = [put(1, 10, 1), put(1, 11, 0), put(2, 20, 0), put(3, 30, 0), put(1, 12, 2), put(1, 13, 3)].concat();
    c.extend([page(10, 0, "https://a.example/0", "A0"), page(10, 1, "https://a.example/1", "A1"), page(10, 2, "https://a.example/2", "A2"), (7, ints(&[10, 1]))]);
    c.extend([page(11, 0, "https://b.example/", "B – ü"), page(12, 0, "https://gone.example/", ""), page(20, 0, "https://c.example/", "C"), page(30, 0, "https://closed.example/", "")]);
    // A closed tab, a closed window, and a tab that moved to another window.
    c.extend([(16, ints(&[12, 0, 0, 0])), (17, ints(&[3, 0, 0, 0])), (0, ints(&[2, 11])), (2, ints(&[11, 1])), (12, vec![20, 0, 0, 0, 1, 0, 0, 0]), (9, ints(&[2, 1]))]);
    let s = replay(&c, &CHROME);
    assert_eq!(urls(&s), [vec!["https://a.example/1"], vec!["https://c.example/", "https://b.example/"]]);
    assert_eq!((s.windows[1].tabs[1].title.as_str(), s.windows[1].tabs[0].pinned, s.windows[1].kind), ("B – ü", true, 1));
    // The tab 13 never got a page.
    assert_eq!((s.raw, s.lost), ((3, 0, 0), vec![13]));
}

#[test]
fn pages_that_were_dropped_keep_the_place() {
    let base = |more: Vec<(u8, Vec<u8>)>| {
        let mut c = put(1, 1, 0);
        c.extend((0..5).map(|n| page(1, n, &format!("https://x.example/{n}"), "")));
        c.push((7, ints(&[1, 3])));
        c.extend(more);
        replay(&c, &CHROME).windows[0].tabs[0].url.clone()
    };
    assert_eq!(base(vec![]), "https://x.example/3");
    assert_eq!(base(vec![(11, ints(&[1, 2]))]), "https://x.example/3");
    assert_eq!(base(vec![(24, ints(&[1, 1, 2]))]), "https://x.example/3");
    assert_eq!(base(vec![(24, ints(&[1, 2, 2]))]), "https://x.example/1");
    assert_eq!(base(vec![(5, ints(&[1, 2]))]), "https://x.example/1");
    assert_eq!(base(vec![(5, ints(&[1, 2])), page(1, 2, "https://x.example/new", ""), (7, ints(&[1, 2]))]), "https://x.example/new");
}

#[test]
fn groups_splits_and_window_names() {
    let mut c = [put(1, 1, 0), put(1, 2, 1), put(1, 3, 2)].concat();
    c.extend((1..4).map(|t| page(t, 0, &format!("https://{t}.example/"), "")));
    c.extend([member_of(25, 1, Some(7)), member_of(25, 2, Some(7)), member_of(25, 3, Some(8)), member_of(25, 3, None), member_of(36, 1, Some(9)), member_of(36, 2, Some(9)), about(7, "Old", 1, "guid-1"), about(7, "Ünd 🗂", 3, "guid-2")]);
    c.push((31, pickle(&[ints(&[1]), text(" Trip ")])));
    // One that's too short is passed over.
    c.push((25, vec![1, 0]));
    let s = replay(&c, &CHROME);
    let t = &s.windows[0].tabs;
    assert_eq!((t[0].group, t[1].split, t[2].group), (Some((7, 7)), Some((9, 9)), None));
    let g = &s.groups[&(7, 7)];
    assert_eq!((g.title.as_str(), g.color, g.saved.as_str(), s.windows[0].name.as_str()), ("Ünd 🗂", 3, "guid-2", "Trip"));
    assert_eq!(s.raw, (3, 1, 1));
}

#[test]
fn the_right_file_is_used() {
    let dir = std::env::temp_dir().join(format!("valerie-sessions-{}", crate::crypt::hex(&crate::crypt::random::<6>())));
    let (open, locked) = (dir.join(OPEN), dir.join(LOCKED));
    std::fs::create_dir_all(&open).unwrap();
    std::fs::create_dir_all(&locked).unwrap();
    let key = Key::new("mock_password").unwrap();
    let tab = |url: &str| [put(1, 1, 0), vec![page(1, 0, url, "")]].concat();
    let first = |key: Option<&Key>| read(&dir, "chrome", key).map(|s| s.map(|s| (urls(&s)[0][0].to_string(), s.older)));
    assert!(first(None).unwrap().is_none());
    std::fs::write(open.join("Session_5"), file(&tab("https://five.example/"), None)).unwrap();
    std::fs::write(open.join("Tabs_99"), "x").unwrap();
    assert_eq!(first(None).unwrap().unwrap(), ("https://five.example/".into(), false));
    // The newest has nothing open, or was cut off: the one before it counts. An end that's missing doesn't matter.
    std::fs::write(open.join("Session_60"), file(&tab("chrome://newtab/"), None)).unwrap();
    assert_eq!(first(None).unwrap().unwrap(), ("https://five.example/".into(), true));
    let mut cut = file(&tab("https://six.example/"), None);
    cut.extend([90, 0, 6, 1]);
    std::fs::write(open.join("Session_60"), &cut).unwrap();
    assert_eq!(first(None).unwrap().unwrap(), ("https://six.example/".into(), false));
    std::fs::write(open.join("Session_70"), &cut[..12]).unwrap();
    std::fs::write(open.join("Session_80"), b"SNSS\x09\0\0\0").unwrap();
    assert_eq!(first(None).unwrap().unwrap().0, "https://six.example/");
    // A tab whose page is only in the file before.
    let moved = [tab("https://six.example/"), put(1, 7, 1)].concat();
    std::fs::write(open.join("Session_61"), file(&moved, None)).unwrap();
    std::fs::write(open.join("Session_60"), file(&[tab("https://old.example/"), put(1, 7, 1), vec![page(7, 0, "https://seven.example/", ""), page(7, 1, "https://seven.example/1", ""), (7, ints(&[7, 0]))]].concat(), None)).unwrap();
    let s = read(&dir, "chrome", None).unwrap().unwrap();
    assert_eq!((urls(&s), s.lost.len(), s.raw.0), (vec![vec!["https://six.example/", "https://seven.example/"]], 0, 2));
    std::fs::remove_file(open.join("Session_61")).unwrap();
    std::fs::write(open.join("Session_60"), &cut).unwrap();
    // Written at the same time: the open one does. Written long after: only the locked one is right.
    std::fs::write(locked.join("Session_61"), file(&tab("https://locked.example/"), Some(&key))).unwrap();
    assert!(!locks_tabs(&dir));
    for e in std::fs::read_dir(&open).unwrap().flatten() {
        std::fs::File::options().write(true).open(e.path()).unwrap().set_modified(std::time::SystemTime::now() - std::time::Duration::from_secs(600)).unwrap();
    }
    assert!(locks_tabs(&dir));
    assert!(first(None).unwrap_err().to_string().contains("permission"));
    assert_eq!(first(Some(&key)).unwrap().unwrap().0, "https://locked.example/");
    assert!(first(Some(&Key::new("other").unwrap())).is_err());
    std::fs::remove_dir_all(&dir).unwrap();
}
