use super::*;

// Safari's own tables, with the columns that count here; the rows are made up.
const TABLES: &str = "CREATE TABLE bookmarks (id INTEGER PRIMARY KEY AUTOINCREMENT, special_id INTEGER DEFAULT 0, parent INTEGER, type INTEGER, title TEXT, url TEXT COLLATE NOCASE, hidden INTEGER DEFAULT 0, order_index INTEGER NOT NULL, external_uuid TEXT UNIQUE, server_id TEXT, deleted INTEGER DEFAULT 0, extra_attributes BLOB DEFAULT NULL, local_attributes BLOB DEFAULT NULL, syncable BOOL DEFAULT 1, date_closed REAL DEFAULT NULL, subtype INTEGER DEFAULT 0);
CREATE TABLE windows (id INTEGER PRIMARY KEY, active_profile_id INTEGER, date_closed REAL, extra_attributes BLOB, is_last_session INTEGER DEFAULT 0, local_tab_group_id INTEGER, private_tab_group_id INTEGER, uuid TEXT);
CREATE TABLE windows_unnamed_tab_groups (id INTEGER PRIMARY KEY, tab_group_id INTEGER NOT NULL, window_id INTEGER NOT NULL);
CREATE TABLE settings (id INTEGER PRIMARY KEY, key TEXT NOT NULL, value NUMERIC NOT NULL, parent INTEGER, deleted INTEGER NOT NULL);
INSERT INTO windows (id, uuid, active_profile_id, local_tab_group_id, private_tab_group_id, is_last_session, date_closed) VALUES (1, 'W1', 1, 8, 9, 1, NULL), (2, 'W2', 2, 31, 32, 1, NULL), (3, 'W3', 1, 40, 9, 0, 783000000.0);
INSERT INTO windows_unnamed_tab_groups (window_id, tab_group_id) VALUES (2, 26);";

const WORK: &str = "6F1C2B9E-0A4D-4C55-9E21-3B7D8A1F0C42";

type R<'a> = (i64, i64, i64, i64, &'a str, &'a str, i64, &'a str, &'a str);

/// id, parent, type, subtype, title, url, order, uuid, server
const ROWS: &[R] = &[
    (1, 0, 1, 2, "", "", 0, "DefaultProfile", "DefaultProfile"),
    (2, 0, 1, 2, "Movetest Work", "", 1, WORK, "SERVER-WORK"),
    (3, 0, 1, 0, "pinned", "", 2, "pinned", ""),
    (4, 2, 1, 0, "pinned", "", 0, "pinned-6F1C2B9E-0A4D-4C55-9E21-3B7D8A1F0C42", ""),
    (5, 0, 1, 0, "Research", "", 3, "G5", "TG-RESEARCH"),
    (6, 5, 1, 1, "TopScopedBookmarkList", "", 0, "G6", "TopScopedBookmarkList_TG-RESEARCH"),
    (7, 2, 1, 0, "Client X", "", 2, "G7", "TG-CLIENTX"),
    (8, 0, 1, 0, "Local", "", 4, "G8", ""),
    (9, 0, 1, 0, "Private", "", 5, "G9", ""),
    (23, 0, 1, 0, "recentlyClosed", "", 6, "recentlyClosed", ""),
    (25, 2, 1, 3, "Example MacBook", "", 3, "G25", "DEVICE-THIS-MAC"),
    (26, 25, 1, 0, "Unnamed", "", 0, "G26", "TG-UNNAMED-1"),
    (28, 0, 1, 0, "privatePinned", "", 7, "privatePinned", ""),
    (29, 0, 1, 0, "Old Trip", "", 8, "G29", "TG-OLD"),
    (31, 0, 1, 0, "Local", "", 9, "G31", ""),
    (32, 0, 1, 0, "Private", "", 10, "G32", ""),
    (40, 0, 1, 0, "Local", "", 11, "G40", ""),
    (41, 2, 1, 3, "Example iPhone", "", 4, "G41", "DEVICE-PHONE"),
    (42, 41, 1, 0, "Unnamed", "", 0, "G42", "TG-UNNAMED-2"),
    (10, 3, 0, 0, "Inbox (3)", "http://127.0.0.1:8941/mail/3", 0, "T10", ""),
    (11, 3, 0, 0, "Calendar", "http://127.0.0.1:8941/cal", 1, "T11", ""),
    (12, 4, 0, 0, "Work Chat", "http://127.0.0.1:8941/chat", 0, "T12", ""),
    (14, 5, 0, 0, "Article A", "http://127.0.0.1:8941/a", 0, "T14", ""),
    (13, 5, 0, 0, "Results", "http://127.0.0.1:8941/results", 1, "T13", ""),
    (15, 5, 0, 0, "Deleted tab", "http://127.0.0.1:8941/deleted", 2, "T15", ""),
    (16, 5, 0, 0, "Closed tab", "http://127.0.0.1:8941/closed", 3, "T16", ""),
    (17, 6, 0, 0, "Group favorite", "http://127.0.0.1:8941/wiki", 0, "T17", ""),
    (18, 7, 0, 0, "Dashboard", "http://127.0.0.1:8941/x", 0, "T18", ""),
    (19, 7, 0, 0, "Settings", "safari-resource:/settings.html", 1, "T19", ""),
    (20, 8, 0, 0, "Notes", "", 0, "T20", ""),
    (21, 8, 0, 0, "Start Page", "", 1, "T21", ""),
    (33, 8, 0, 0, "Weather", "http://127.0.0.1:8941/weather", 2, "T33", ""),
    (34, 8, 0, 0, "Weather", "http://127.0.0.1:8941/weather", 3, "T34", ""),
    (35, 8, 0, 0, "Went on", "", 4, "T35", ""),
    (22, 9, 0, 0, "Secret", "http://127.0.0.1:8941/private", 0, "T22", ""),
    (24, 23, 0, 0, "Recently closed", "http://127.0.0.1:8941/recent", 0, "T24", ""),
    (27, 26, 0, 0, "Loose tab", "http://127.0.0.1:8941/loose", 0, "T27", ""),
    (36, 31, 0, 0, "In the window's own folder", "http://127.0.0.1:8941/own", 0, "T36", ""),
    (30, 29, 0, 0, "Old booking", "http://127.0.0.1:8941/trip", 0, "T30", ""),
    (43, 40, 0, 0, "Of a closed window", "http://127.0.0.1:8941/shut", 0, "T43", ""),
    (44, 42, 0, 0, "On the phone", "http://127.0.0.1:8941/phone", 0, "T44", ""),
];

fn plist_of(v: Value) -> Vec<u8> {
    let mut out = Vec::new();
    v.to_writer_binary(&mut out).unwrap();
    out
}

fn d<const N: usize>(all: [(&str, Value); N]) -> Value {
    Value::Dictionary(all.into_iter().map(|(k, v)| (k.to_string(), v)).collect())
}

fn s(t: &str) -> Value {
    Value::String(t.into())
}

/// One page with these cookies: domain, name, value, flags, partition.
fn cookie_file(all: &[(&str, &str, &str, u32, Option<&str>)]) -> Vec<u8> {
    let mut records = Vec::new();
    for (domain, name, value, flags, part) in all {
        let tail = part.map(|p| plist_of(d([("StoragePartition", s(p))]))).unwrap_or_default();
        let (mut c, mut strings, mut at) = (vec![0u8; 56], Vec::new(), [0u32; 4]);
        for (i, t) in [*domain, *name, "/", *value].iter().enumerate() {
            at[i] = (56 + strings.len()) as u32;
            strings.extend_from_slice(t.as_bytes());
            strings.push(0);
        }
        c[8..12].copy_from_slice(&(flags | (tail.len() as u32) << 8).to_le_bytes());
        at.iter().enumerate().for_each(|(i, o)| c[16 + i * 4..20 + i * 4].copy_from_slice(&o.to_le_bytes()));
        c[40..48].copy_from_slice(&1.5e9f64.to_le_bytes());
        c.extend(strings);
        c.extend(tail);
        let size = c.len() as u32;
        c[..4].copy_from_slice(&size.to_le_bytes());
        records.push(c);
    }
    let mut page = vec![0, 0, 1, 0];
    page.extend((all.len() as u32).to_le_bytes());
    let mut at = 12 + 4 * all.len();
    for r in &records {
        page.extend((at as u32).to_le_bytes());
        at += r.len();
    }
    page.extend([0; 4]);
    records.iter().for_each(|r| page.extend(r));
    let mut out = b"cook".to_vec();
    out.extend(1u32.to_be_bytes());
    out.extend((page.len() as u32).to_be_bytes());
    out.extend(page);
    out
}

/// A home folder with everything that Safari keeps in one.
fn make(home: &Path) {
    let (lib, own) = (library(home), inside(home));
    let theirs = own.join("WebKit/WebsiteDataStore").join(WORK.to_lowercase()).join("Cookies");
    for p in [&lib, &own.join("Safari/Profiles/SERVER-WORK"), &own.join("Cookies"), &own.join("Safari/WebExtensions"), &theirs] {
        std::fs::create_dir_all(p).unwrap();
    }
    let c = rusqlite::Connection::open(own.join("Safari/SafariTabs.db")).unwrap();
    c.execute_batch(TABLES).unwrap();
    for (id, parent, kind, subtype, title, url, order, uuid, server) in ROWS {
        let hidden = ["Local", "Private"].contains(title);
        let url = Some(*url).filter(|u| !u.is_empty());
        c.execute("INSERT INTO bookmarks (id, parent, type, subtype, title, url, order_index, external_uuid, server_id, hidden) VALUES (?1,?2,?3,?4,?5,?6,?7,?8,?9,?10)", rusqlite::params![id, parent, kind, subtype, title, url, order, uuid, server, hidden]).unwrap();
    }
    let long_ago = Value::Date(plist::Date::from_xml_format("0001-01-01T00:00:00Z").unwrap());
    let past = plist_of(d([("SessionHistory", d([("SessionHistoryCurrentIndex", Value::Integer(1.into())), ("SessionHistoryEntries", Value::Array(vec![d([("SessionHistoryEntryURL", s("http://127.0.0.1:8941/first"))]), d([("SessionHistoryEntryURL", s("http://127.0.0.1:8941/second"))])]))]))]));
    let extra = [
        (10, "extra_attributes", d([("PinnedAddress", s("http://127.0.0.1:8941/mail")), ("PinnedTitle", s("Mail"))])),
        (11, "local_attributes", d([("PinnedPageURL", s("http://127.0.0.1:8941/calendar")), ("LastVisitTime", long_ago)])),
        (13, "extra_attributes", d([("IsPinned", Value::Boolean(true))])),
        (20, "extra_attributes", d([("LocalURL", s("file:///tmp/notes.html"))])),
        (26, "extra_attributes", d([("IsUnnamed", Value::Boolean(true))])),
        (42, "extra_attributes", d([("IsUnnamed", Value::Boolean(true))])),
        (2, "extra_attributes", d([("SymbolImageName", s("cart.fill")), ("CustomFavoritesFolderServerID", s("FAV-WORK"))])),
        (35, "local_attributes", d([("SessionState", Value::Data([vec![0, 0, 0, 2], past].concat()))])),
    ];
    for (id, column, v) in extra {
        c.execute(&format!("UPDATE bookmarks SET {column} = ?1 WHERE id = ?2"), rusqlite::params![plist_of(v), id]).unwrap();
    }
    c.execute_batch("UPDATE bookmarks SET deleted = 1 WHERE id IN (15, 29, 30); UPDATE bookmarks SET date_closed = 785000000.0 WHERE id IN (16, 24);").unwrap();
    let blue = d([("$objects", Value::Array(vec![s("$null"), d([("colorName", s("mayaBlue")), ("redComponent", Value::Real(0.25)), ("greenComponent", Value::Real(0.5)), ("blueComponent", Value::Real(1.0))])]))]);
    c.execute("INSERT INTO settings (key, value, parent, deleted) VALUES ('ProfileColor', ?1, 2, 0)", [plist_of(blue)]).unwrap();

    let leaf = |id: &str, title: &str, url: &str| d([("WebBookmarkType", s("WebBookmarkTypeLeaf")), ("WebBookmarkUUID", s(id)), ("URLString", s(url)), ("URIDictionary", d([("title", s(title))]))]);
    let list = |id: &str, title: &str, server: &str, all: Vec<Value>| d([("WebBookmarkType", s("WebBookmarkTypeList")), ("WebBookmarkUUID", s(id)), ("Title", s(title)), ("Sync", d([("ServerID", s(server))])), ("Children", Value::Array(all))]);
    let marks = list("ROOT", "", "", vec![
        d([("WebBookmarkType", s("WebBookmarkTypeProxy")), ("Title", s("History"))]),
        list("MENU", "BookmarksMenu", "", vec![leaf("M1", "In the menu", "http://127.0.0.1:8941/menu")]),
        list("BAR", "BookmarksBar", "", vec![leaf("B1", "Example", "http://127.0.0.1:8941/bar"), list("F1", "Reading", "", vec![leaf("B2", "Nested", "http://127.0.0.1:8941/nested"), leaf("B2", "Same id", "http://127.0.0.1:8941/same")])]),
        list("RL", "com.apple.ReadingList", "", vec![leaf("R1", "Saved", "http://127.0.0.1:8941/saved")]),
        list("WF", "Work favorites", "FAV-WORK", vec![leaf("W1", "Intranet", "http://127.0.0.1:8941/intranet")]),
        list("TOP", "Recipes", "", vec![leaf("T1", "Soup", "http://127.0.0.1:8941/soup")]),
    ]);
    std::fs::write(bookmarks_file(home), plist_of(marks)).unwrap();

    for (file, page) in [(lib.join("History.db"), "home"), (own.join("Safari/Profiles/SERVER-WORK/History.db"), "work")] {
        let c = rusqlite::Connection::open(file).unwrap();
        c.execute_batch(&format!("CREATE TABLE history_items (id INTEGER PRIMARY KEY, url TEXT NOT NULL UNIQUE, visit_count INTEGER NOT NULL);
            CREATE TABLE history_visits (id INTEGER PRIMARY KEY, history_item INTEGER NOT NULL, visit_time REAL NOT NULL, title TEXT NULL, load_successful BOOLEAN NOT NULL DEFAULT 1, redirect_destination INTEGER NULL);
            INSERT INTO history_items VALUES (1, 'http://127.0.0.1:8941/{page}/1', 7), (2, 'http://127.0.0.1:8941/{page}/hop', 1), (3, 'http://127.0.0.1:8941/{page}/2', 1), (4, 'http://127.0.0.1:8941/{page}/failed', 1);
            INSERT INTO history_visits VALUES (1, 1, 800000000.5, 'Old title', 1, NULL), (2, 1, 800000100.5, 'New title', 1, NULL), (3, 1, 800000200.5, NULL, 1, NULL), (4, 2, 800000300.0, NULL, 1, 5), (5, 3, 800000301.0, 'Two', 1, NULL), (6, 4, 800000400.0, NULL, 0, NULL);")).unwrap();
    }
    std::fs::write(own.join("Cookies/Cookies.binarycookies"), cookie_file(&[("127.0.0.1", "who", "home-SECRETCOOKIE", 0x34, None), (".one.example", "none", "1", 0x01, None), ("two.example", "lax", "1", 0x28, None), (".three.example", "strict", "1", 0x19, None), ("four.example", "apart", "1", 0x31, Some("https://top.example"))])).unwrap();
    std::fs::write(theirs.join("Cookies.binarycookies"), cookie_file(&[("127.0.0.1", "who", "work-SECRETCOOKIE", 0x34, None)])).unwrap();
    std::fs::write(own.join("Safari/WebExtensions/Extensions.plist"), plist_of(d([("com.example.blocker.ext (ABCDE12345)", d([("Enabled", Value::Boolean(true))])), ("com.example.off (ABCDE12345)", d([("Enabled", Value::Boolean(false))]))]))).unwrap();
}

struct Dir(PathBuf);

impl Drop for Dir {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

fn dir() -> Dir {
    let d = std::env::temp_dir().join(format!("valerie-safari-test-{}", crate::crypt::hex(&crate::crypt::random::<8>())));
    std::fs::create_dir_all(&d).unwrap();
    Dir(d)
}

fn show(items: &[Item]) -> String {
    let short = |u: &str| u.replace("http://127.0.0.1:8941/", "");
    items
        .iter()
        .map(|i| match i {
            Item::Tab { url, title, .. } => format!("{}={title}", short(url)),
            Item::Folder { name, children, .. } | Item::Split { id: name, children } => format!("{name}[{}]", show(children)),
        })
        .collect::<Vec<_>>()
        .join(" ")
}

#[test]
fn profiles_groups_pins_and_windows() {
    let d = dir();
    make(&d.0);
    let f = read(&d.0).unwrap();
    assert_eq!(f.profiles, [("DefaultProfile".to_string(), "Personal".to_string()), (WORK.to_string(), "Movetest Work".to_string())]);
    let sp: Vec<(String, String, String)> = f.spaces.iter().map(|s| (s.name.clone(), show(&s.pinned), show(&s.open))).collect();
    let want = [
        ("Personal", "mail=Mail calendar=Calendar Research[results=Results a=Article A]", "file:///tmp/notes.html=Notes weather=Weather weather=Weather second=Went on"),
        ("Movetest Work", "chat=Work Chat Client X[x=Dashboard]", "loose=Loose tab own=In the window's own folder"),
    ];
    assert_eq!(sp, want.map(|(a, b, c)| (a.to_string(), b.to_string(), c.to_string())));
    assert_eq!((f.spaces[1].icon.as_deref(), f.spaces[1].theme.is_some(), f.spaces[0].theme.is_some()), (Some("🛒"), true, false));
    // The page of Safari's own is on the list, and nothing else is missing.
    let tabs: Vec<&str> = f.left.iter().filter(|l| l.kind == "tab").map(|l| l.what.as_str()).collect();
    assert_eq!(tabs, ["Settings"]);
    assert_eq!(f.raw, Count { tabs: 13, folders: 2, splits: 0, spaces: 2 });
    assert_eq!(f.sidebar(), Count { tabs: 12, folders: 2, splits: 0, spaces: 2 });
    assert!(f.unread().is_empty());
    // Two tabs with one page are two tabs.
    let mut ids = std::collections::BTreeSet::new();
    f.spaces.iter().flat_map(|s| s.open.iter()).for_each(|i| assert!(matches!(i, Item::Tab { id, .. } if ids.insert(id.clone()))));
}

#[test]
fn bookmarks_history_and_extensions() {
    let d = dir();
    make(&d.0);
    let f = read(&d.0).unwrap();
    let marks: Vec<(String, String)> = f.bookmarks.iter().map(|(k, i)| (k.clone(), show(i))).collect();
    assert_eq!(marks[0], (WORK.to_string(), "intranet=Intranet".to_string()));
    assert_eq!(marks[1].1, "bar=Example Reading[nested=Nested same=Same id] Bookmarks Menu[menu=In the menu] Reading List[saved=Saved] Recipes[soup=Soup] Favorites of Tab Groups[Research[wiki=Group favorite]]");
    let pages: Vec<(String, u32, u64)> = f.history[0].1.iter().map(|v| (v.title.clone(), v.visits, v.last)).collect();
    assert_eq!(pages, [("Two".to_string(), 1, 1_778_307_501), ("New title".to_string(), 7, 1_778_307_400)]);
    assert!(f.history[1].1[0].url.contains("/work/"));
    let ext: Vec<&str> = f.left.iter().filter(|l| l.kind == "extension").map(|l| l.what.as_str()).collect();
    assert_eq!(ext, ["com.example.blocker.ext"]);
}

#[test]
fn the_windows_of_last_time_come_when_all_are_closed() {
    let d = dir();
    make(&d.0);
    let db = inside(&d.0).join("Safari/SafariTabs.db");
    rusqlite::Connection::open(&db).unwrap().execute_batch("UPDATE windows SET date_closed = 785000001.0").unwrap();
    let f = read(&d.0).unwrap();
    assert_eq!((f.spaces[0].open.len(), f.spaces[1].open.len()), (4, 2));
    assert!(f.unread().is_empty());
    assert!(!f.notes.iter().any(|n| n.contains("the time before")) || f.spaces[0].open.len() == 4);
    // An empty window that was opened since doesn't hide them.
    rusqlite::Connection::open(&db).unwrap().execute_batch("INSERT INTO bookmarks (id, parent, type, title, order_index, external_uuid, hidden) VALUES (80, 0, 1, 'Local', 20, 'G80', 1), (81, 80, 0, 'Start Page', 0, 'T81', 0); INSERT INTO windows (id, uuid, active_profile_id, local_tab_group_id) VALUES (9, 'W9', 1, 80);").unwrap();
    let f = read(&d.0).unwrap();
    assert_eq!((f.spaces[0].open.len(), f.spaces[1].open.len(), f.unread().len()), (4, 2, 0));
    // Without any file of tabs, the rest still comes.
    std::fs::remove_file(&db).unwrap();
    let f = read(&d.0).unwrap();
    assert_eq!((f.spaces.len(), f.bookmarks.len(), f.history.len()), (1, 1, 1));
    std::fs::write(&db, "nonsense").unwrap();
    let f = read(&d.0).unwrap();
    assert!(f.left.iter().any(|l| l.what.starts_with("Open tabs")));
}

#[test]
fn one_page_in_two_profiles_and_favorites_that_they_share() {
    let d = dir();
    make(&d.0);
    let c = rusqlite::Connection::open(inside(&d.0).join("Safari/SafariTabs.db")).unwrap();
    c.execute_batch("INSERT INTO bookmarks (id, parent, type, subtype, title, order_index, external_uuid, server_id, extra_attributes) SELECT 95, 0, 1, 2, 'School', 30, 'SCHOOL', 'SCHOOL', extra_attributes FROM bookmarks WHERE id = 2;
        UPDATE bookmarks SET url = 'http://127.0.0.1:8941/weather' WHERE id = 27;
        INSERT INTO bookmarks (id, parent, type, title, url, order_index, external_uuid) VALUES (96, 6, 0, 'Trick', 'blob:1', 9, 'T96')").unwrap();
    drop(c);
    let f = read(&d.0).unwrap();
    let mut ids = HashSet::new();
    fn all(items: &[Item], ids: &mut HashSet<String>) {
        for i in items {
            let (Item::Tab { id, .. } | Item::Folder { id, .. } | Item::Split { id, .. }) = i;
            assert!(ids.insert(id.clone()), "{id} twice");
            if let Item::Folder { children, .. } = i {
                all(children, ids);
            }
        }
    }
    f.spaces.iter().flat_map(|s| [&s.pinned, &s.open]).chain(f.bookmarks.iter().map(|b| &b.1)).for_each(|l| all(l, &mut ids));
    assert_eq!(f.bookmarks.iter().filter(|b| show(&b.1) == "intranet=Intranet").count(), 2);
    assert!(f.left.iter().any(|l| l.kind == "other" && l.what == "Trick") && f.unread().is_empty());
}

#[test]
fn a_tab_in_a_folder_that_nobody_knows_is_told() {
    let d = dir();
    make(&d.0);
    let c = rusqlite::Connection::open(inside(&d.0).join("Safari/SafariTabs.db")).unwrap();
    c.execute_batch("INSERT INTO bookmarks (id, parent, type, title, url, order_index, external_uuid, hidden) VALUES (90, 0, 1, 'New thing', NULL, 20, 'N90', 1), (91, 90, 0, 'Lost', 'http://127.0.0.1:8941/lost', 0, 'N91', 0)").unwrap();
    drop(c);
    let left = read(&d.0).unwrap().unread();
    assert_eq!(left.len(), 1);
    assert_eq!(left[0].what, "1 tab");
}

#[test]
fn sign_ins_stay_in_their_profile() {
    let d = dir();
    make(&d.0);
    let of = |p: &str| cookies(&d.0, p, 1.8e9).unwrap().into_iter().map(|c| (c.domain, c.name, c.value, c.same_site, c.secure, c.http_only)).collect::<Vec<_>>();
    let s = |t: &str| t.to_string();
    let home = of(DEFAULT);
    assert_eq!(home[0], (s("127.0.0.1"), s("who"), s("home-SECRETCOOKIE"), s(""), false, true));
    assert_eq!(home[1..].iter().map(|c| (c.1.as_str(), c.3.as_str(), c.4)).collect::<Vec<_>>(), [("none", "none", true), ("lax", "lax", false), ("strict", "strict", true)]);
    assert_eq!(of(WORK).iter().map(|c| c.2.as_str()).collect::<Vec<_>>(), ["work-SECRETCOOKIE"]);
    assert!(of("OTHER").is_empty() && cookies(&d.0, DEFAULT, 9e9).unwrap().is_empty());
}

#[test]
fn passwords_come_from_the_exported_file() {
    let d = dir();
    let file = d.0.join("Passwords.csv");
    std::fs::write(&file, "\u{feff}Title,URL,Username,Password,Notes,OTPAuth\r\none.example,https://one.example/login,ann,\"p,\"\"1\",\"two\nlines\",\r\ntwo,https://two.example:8443/,bob,p2,,otpauth://totp?secret=AAAA\r\nplain,three.example,cy,p3,,\r\nWi-Fi,,me,p4,,\r\nempty,https://four.example/,dee,,,\r\none.example,https://one.example/,ann,\"p,\"\"1\",,\r\n").unwrap();
    let got = exported(&file).unwrap();
    let all: Vec<(&str, &str, &str)> = got.all.iter().map(|p| (p.origin.as_str(), p.username.as_str(), p.password.as_str())).collect();
    assert_eq!(all, [("https://one.example", "ann", "p,\"1"), ("https://two.example:8443", "bob", "p2"), ("https://three.example", "cy", "p3")]);
    assert_eq!((got.rows, got.repeated), (6, 1));
    let left: Vec<&str> = got.left.iter().map(|l| l.what.as_str()).collect();
    assert_eq!(left, ["One without a site", "four.example", "1 note on a password", "1 verification code on a password"]);
    std::fs::write(&file, "a,b\n1,2\n").unwrap();
    assert!(exported(&file).is_err());
}

/// `VALERIE_SAFARI_BOX=<new folder> cargo test -- --ignored makes_a_safari_folder`: for trying the import in the app.
#[test]
#[ignore = "writes the folder in VALERIE_SAFARI_BOX"]
fn makes_a_safari_folder() {
    make(Path::new(&std::env::var_os("VALERIE_SAFARI_BOX").unwrap()));
}

/// `VALERIE_SAFARI_FOLDER=<home folder> cargo test -- --ignored a_real_safari_folder`: counts only.
#[test]
#[ignore = "reads the folder in VALERIE_SAFARI_FOLDER"]
fn a_real_safari_folder() {
    let home = home().unwrap();
    let f = read(&home).unwrap();
    println!("read {:?}\nraw  {:?}", f.sidebar(), f.raw);
    println!("profiles {}, bookmarks {}, pages {:?}", f.profiles.len(), f.bookmarks.iter().map(|b| crate::moving::count(&b.1).tabs).sum::<usize>(), f.history.iter().map(|h| h.1.len()).collect::<Vec<_>>());
    for (k, _) in &f.profiles {
        println!("cookies {:?}", cookies(&home, k, 1.8e9).map(|c| c.len()).map_err(|e| e.to_string()));
    }
    println!("left over {:?}", f.left.iter().fold(BTreeMap::<&str, usize>::new(), |mut m, l| { *m.entry(l.kind.as_str()).or_default() += 1; m }));
}
