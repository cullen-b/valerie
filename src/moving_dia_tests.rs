use super::*;
use rusqlite::ffi;

const SCHEMA: &str = r#"
CREATE TABLE grdb_migrations(identifier TEXT NOT NULL PRIMARY KEY);
CREATE TABLE spaces(id TEXT PRIMARY KEY NOT NULL, title TEXT NOT NULL, creation_date DATE NOT NULL, last_updated_at DATE NOT NULL, theme TEXT NOT NULL DEFAULT 'neutral', theme_intensity DOUBLE);
CREATE TABLE nodes(id INTEGER PRIMARY KEY AUTOINCREMENT, kind TEXT NOT NULL, entity_id TEXT NOT NULL, parent_id INTEGER, "order" INTEGER NOT NULL, deleted_at DATETIME, space_id TEXT NOT NULL DEFAULT '');
CREATE TABLE tab_groups(id TEXT PRIMARY KEY NOT NULL, node_id INTEGER, title TEXT, theme TEXT, icon TEXT, last_closed_at DATETIME);
CREATE TABLE content_panes(id TEXT PRIMARY KEY NOT NULL, node_id INTEGER, custom_title TEXT, variant TEXT);
CREATE TABLE web_contents(id INTEGER PRIMARY KEY AUTOINCREMENT, content_pane_id TEXT NOT NULL, url TEXT NOT NULL, title TEXT);
CREATE TABLE supertabs(id INTEGER PRIMARY KEY, content_pane_id TEXT NOT NULL, title TEXT);
CREATE TABLE notepad_panes(content_pane_id TEXT NOT NULL, title TEXT);
CREATE TABLE live_folders(group_id TEXT);
INSERT INTO grdb_migrations VALUES('createInitialTables');
"#;

/// Makes a sidebar node by node.
struct Make(Connection);

impl Make {
    fn new() -> Self {
        let c = Connection::open_in_memory().unwrap();
        // The room that SQLCipher needs at the end of each page.
        let mut room = 80i32;
        unsafe { ffi::sqlite3_file_control(c.handle(), c"main".as_ptr(), ffi::SQLITE_FCNTL_RESERVE_BYTES, (&raw mut room).cast()) };
        c.execute_batch("PRAGMA page_size = 4096; VACUUM;").unwrap();
        c.execute_batch(SCHEMA).unwrap();
        Self(c)
    }

    fn node(&self, kind: &str, entity: &str, parent: i64, order: i64, space: &str) -> i64 {
        self.0.execute("INSERT INTO nodes(kind, entity_id, parent_id, \"order\", space_id) VALUES(?1, ?2, NULLIF(?3, 0), ?4, ?5)", (kind, entity, parent, order, space)).unwrap();
        self.0.last_insert_rowid()
    }

    fn space(&self, id: &str, title: &str, day: u32, theme: &str) {
        self.0.execute("INSERT INTO spaces VALUES(?1, ?2, ?3, '', ?4, 0.5)", (id, title, format!("2026-10-{day:02} 08:00:00.000"), theme)).unwrap();
    }

    fn group(&self, title: &str, icon: &str, parent: i64, order: i64) -> i64 {
        let id = format!("group {title}");
        self.0.execute("INSERT INTO tab_groups(id, title, icon) VALUES(?1, ?2, NULLIF(?3, ''))", (&id, title, icon)).unwrap();
        self.node("group", &id, parent, order, "")
    }

    /// A tab with one pane for each (variant, address, title, the person's name for it).
    fn tab(&self, id: &str, parent: i64, order: i64, panes: &[(&str, &str, &str, &str)]) -> i64 {
        let tab = self.node("tab", id, parent, order, "stale");
        for (i, (variant, url, title, name)) in panes.iter().enumerate() {
            let pane = format!("{id}-{i}");
            self.node("content_pane", &pane, tab, i as i64, "");
            self.0.execute("INSERT INTO content_panes(id, custom_title, variant) VALUES(?1, NULLIF(?2, ''), ?3)", (&pane, name, variant)).unwrap();
            if *variant == "web_content" {
                self.0.execute("INSERT INTO web_contents(content_pane_id, url, title) VALUES(?1, ?2, ?3)", (&pane, url, title)).unwrap();
            } else if *variant == "supertab" {
                self.0.execute("INSERT INTO supertabs(content_pane_id, title) VALUES(?1, ?2)", (&pane, title)).unwrap();
            }
        }
        tab
    }

    fn page(&self, name: &str, parent: i64, order: i64) -> i64 {
        self.tab(name, parent, order, &[("web_content", &format!("https://{name}.example/"), name, "")])
    }

    fn bytes(&mut self) -> Vec<u8> {
        self.0.serialize("main").unwrap().to_vec()
    }

    fn read(&self) -> (Found, Vec<Item>) {
        let mut f = Found { browser: "dia".into(), ..Default::default() };
        let closed = sidebar(&self.0, "Default", &mut f).unwrap();
        assert!(f.unread().is_empty(), "{:?} but {:?}", f.sidebar(), f.raw);
        (f, closed)
    }
}

fn lock_page(open: &[u8], n: u32, key: &[u8; 32], salt: &[u8; 16]) -> Vec<u8> {
    let prints = cc::pbkdf2_sha512(key, &salt.map(|b| b ^ 0x3a), 2).unwrap();
    let from = if n == 1 { 16 } else { 0 };
    let iv = [n as u8 + 7; 16];
    let mut out = [cc::blocks(0, key, &iv, &open[from..LOCKED]).unwrap(), iv.to_vec()].concat();
    let print = cc::hmac_sha512(&prints, &[&out[..], &n.to_le_bytes()].concat());
    out.extend(print);
    if n == 1 { [&salt[..], &out].concat() } else { out }
}

fn lock(open: &[u8], key: &[u8; 32], salt: &[u8; 16]) -> Vec<u8> {
    open.chunks(PAGE).enumerate().flat_map(|(i, p)| lock_page(p, i as u32 + 1, key, salt)).collect()
}

/// The file beside the database, with each change as a list of its pages.
fn wal(changes: &[&[u8]], key: &[u8; 32], salt: &[u8; 16]) -> Vec<u8> {
    fn sum(b: &[u8], at: &mut (u32, u32)) {
        for c in b.chunks(8) {
            at.0 = at.0.wrapping_add(be(c)).wrapping_add(at.1);
            at.1 = at.1.wrapping_add(be(&c[4..])).wrapping_add(at.0);
        }
    }
    let mut out: Vec<u8> = [0x377f_0683u32, 3_007_000, PAGE as u32, 0, 11, 22].iter().flat_map(|n| n.to_be_bytes()).collect();
    let mut at = (0, 0);
    sum(&out.clone(), &mut at);
    out.extend([at.0.to_be_bytes(), at.1.to_be_bytes()].concat());
    for open in changes {
        let count = open.len() / PAGE;
        for (i, p) in open.chunks(PAGE).enumerate() {
            let last = if i + 1 == count { count as u32 } else { 0 };
            let head = [(i as u32 + 1).to_be_bytes(), last.to_be_bytes()].concat();
            let page = lock_page(p, i as u32 + 1, key, salt);
            sum(&head, &mut at);
            sum(&page, &mut at);
            out.extend([&head[..], &11u32.to_be_bytes(), &22u32.to_be_bytes(), &at.0.to_be_bytes(), &at.1.to_be_bytes(), &page].concat());
        }
    }
    out
}

fn names(items: &[Item]) -> String {
    let one = |i: &Item| match i {
        Item::Tab { title, name, .. } => name.clone().unwrap_or_else(|| title.clone()),
        Item::Folder { name, children, .. } => format!("{name}[{}]", names(children)),
        Item::Split { children, .. } => format!("<{}>", names(children)),
    };
    items.iter().map(one).collect::<Vec<_>>().join(" ")
}

#[test]
fn the_sidebar_as_dia_shows_it() {
    let m = Make::new();
    m.space("s2", "Home", 9, "neutral");
    m.space("s1", "Work", 3, "purple");
    let fav = m.node("favorites", "f1", 0, 0, "s1");
    m.page("mail", fav, 0);
    let pins = m.node("pinned_container", "p1", 0, 1, "s1");
    m.page("second", pins, 5);
    m.page("first", pins, 2);
    let reading = m.group("Reading", r#"{"emoji":"📚"}"#, pins, 9);
    m.group("Empty", r#"{"symbol":"folder"}"#, pins, 10);
    let deep = m.group("Deep", "", reading, 0);
    m.tab("named", deep, 0, &[("web_content", "https://docs.example/", "Docs", "Team docs")]);
    m.tab("both", reading, 1, &[("web_content", "https://a.example/", "a", ""), ("web_content", "https://b.example/", "b", "")]);
    // A page beside a chat: only the page can come over.
    m.tab("beside", reading, 2, &[("supertab", "", "Trip ideas", ""), ("web_content", "https://c.example/", "c", "")]);
    let gone = m.group("Removed", "", pins, 11);
    m.page("lost", gone, 0);
    m.0.execute("UPDATE nodes SET deleted_at = '2026-11-01' WHERE id = ?1", [gone]).unwrap();
    let win = m.node("window", "w1", 0, 2, "s1");
    m.page("open", win, 1);
    m.tab("empty", win, 2, &[("new_tab_page", "", "", "")]);
    m.tab("settings", win, 3, &[("web_content", "dia://settings", "Settings", "")]);
    let g = m.group("Trip", "", win, 0);
    m.page("flights", g, 0);
    let fav = m.node("favorites", "f2", 0, 0, "s2");
    m.page("music", fav, 0);
    let win = m.node("window", "w2", 0, 3, "s2");
    m.page("news", win, 0);
    // A space that isn't there any more.
    let win = m.node("window", "w3", 0, 4, "old");
    m.page("stray", win, 0);
    let shut = m.group("Taxes", "", 0, 5);
    m.page("forms", shut, 0);

    let (f, closed) = m.read();
    let show: Vec<String> = f.spaces.iter().map(|s| format!("{}: {} | {}", s.name, names(&s.pinned), names(&s.open))).collect();
    assert_eq!(show, ["Work: first second 📚 Reading[Deep[Team docs] <a b> c] Empty[] | Trip[flights] open stray", "Home: music | news"]);
    assert_eq!(names(&f.favorites[0].1), "mail");
    assert_eq!(names(&closed), "Taxes[forms]");
    assert!(f.spaces[0].theme.is_some() && f.spaces[1].theme.is_none());
    assert_eq!(f.left.iter().map(|l| l.what.as_str()).collect::<Vec<_>>(), ["Trip ideas", "Settings"]);
    assert_eq!(f.sidebar(), Count { tabs: 12, folders: 4, splits: 1, spaces: 2 });
}

#[test]
fn a_database_that_isnt_dias() {
    let c = Connection::open_in_memory().unwrap();
    assert!(sidebar(&c, "Default", &mut Found::default()).is_err());
    assert_eq!(address("https://a.example/?q=1"), "https://a.example/?q=1");
    assert_eq!(address(r#""https:\/\/a.example\/""#), "https://a.example/");
    assert_eq!(address(r#"{"relative":"https://a.example/"}"#), "https://a.example/");
}

#[test]
fn locked_pages_and_the_file_beside_them() {
    let (key, salt) = ([5u8; 32], [9u8; 16]);
    let mut m = Make::new();
    let before = m.bytes();
    assert_eq!(before[20], 80);
    m.space("s1", "Work", 1, "red");
    let after = m.bytes();
    let spaces = |main: &[u8], beside: &[u8]| -> usize {
        let open = unlock(main, beside, &key).unwrap();
        let mut c = Connection::open_in_memory().unwrap();
        c.deserialize_read_exact("main", &open[..], open.len(), true).unwrap();
        assert_eq!(c.query_row("PRAGMA integrity_check", [], |r| r.get::<_, String>(0)).unwrap(), "ok");
        rows(&c, "spaces").unwrap().len()
    };
    let main = lock(&before, &key, &salt);
    assert_eq!(spaces(&main, &[]), 0);
    assert_eq!(spaces(&lock(&after, &key, &salt), &[]), 1);
    // The newest is beside it, also when the main file has only its first page.
    let beside = wal(&[&after], &key, &salt);
    assert_eq!(spaces(&main, &beside), 1);
    assert_eq!(spaces(&main[..PAGE], &beside), 1);
    // A change that wasn't wholly written doesn't count, and the one before it does.
    let two = wal(&[&before, &after], &key, &salt);
    assert_eq!(spaces(&main, &two), 1);
    assert_eq!(spaces(&main, &two[..two.len() - 1]), 0);
    let mut torn = two.clone();
    let at = two.len() - 3000;
    torn[at] ^= 1;
    assert_eq!(spaces(&main, &torn), 0);
    // Another key, a changed byte, a missing page.
    assert!(unlock(&main, &[], &[6; 32]).unwrap_err().to_string().contains("key"));
    let mut bad = main.clone();
    bad[PAGE + 100] ^= 1;
    assert_eq!(unlock(&bad, &[], &key).unwrap_err().to_string(), "page 2 is damaged");
    assert!(unlock(&[], &[], &key).is_err());
}

#[test]
fn the_whole_folder() {
    let key = Key::new("a secret").unwrap();
    let root = std::env::temp_dir().join(format!("valerie-dia-{}", crate::crypt::hex(&crate::crypt::random::<6>())));
    let data = user_data(&root);
    for (p, title) in [("Default", "Me"), ("Profile 2", "Work")] {
        let mut m = Make::new();
        m.space(p, title, 1, "blue");
        let win = m.node("window", "w", 0, 0, p);
        m.page(title, win, 0);
        let shut = m.group("Old", "", 0, 5);
        m.page("kept", shut, 0);
        std::fs::create_dir_all(data.join(p)).unwrap();
        std::fs::write(data.join(p).join("tabs.db"), lock(&m.bytes(), &key_of(&key, &format!("profile/{p}/tabs")), &[1; 16])).unwrap();
    }
    std::fs::write(data.join("Local State"), r#"{"profile":{"info_cache":{"Default":{"name":"Profile 1"},"Profile 2":{"name":"Office"}}}}"#).unwrap();
    let marks = |name: &str| format!(r#"{{"roots":{{"bookmark_bar":{{"children":[{{"type":"url","guid":"1","name":"{name}","url":"https://m.example/"}}]}}}}}}"#);
    std::fs::write(data.join("Default/EncryptedBookmarks2"), key.lock(&marks("locked"), None)).unwrap();

    let f = read(&root, &key).unwrap();
    assert_eq!(f.profiles, [("Default".to_string(), "Me".to_string()), ("Profile 2".to_string(), "Office".to_string())]);
    assert_eq!(f.sidebar(), Count { tabs: 2, spaces: 2, ..Default::default() });
    assert_eq!(names(&f.bookmarks[0].1), "locked Closed Groups[Old[kept]]");
    assert_eq!(names(&f.bookmarks[1].1), "Closed Groups[Old[kept]]");
    assert!(f.unread().is_empty() && f.left.is_empty(), "{:?}", f.left);

    // One profile that can't be read doesn't hold up the other, but nothing at all is an error.
    let file = data.join("Profile 2/tabs.db");
    let mut bytes = std::fs::read(&file).unwrap();
    bytes[200] ^= 1;
    std::fs::write(&file, bytes).unwrap();
    let f = read(&root, &key).unwrap();
    assert_eq!((f.spaces.len(), f.left.len()), (1, 1));
    assert!(read(&root, &Key::new("another").unwrap()).unwrap_err().to_string().contains("couldn't read"));
    std::fs::remove_dir_all(&root).unwrap();
}

/// Prints what is read of the folder VALERIE_DIA_FOLDER with the key in its file test-key.
#[test]
#[ignore = "needs a folder"]
fn what_dia_has() {
    let root = folder().unwrap();
    let key = Key::new(&std::fs::read_to_string(root.join("test-key")).unwrap()).unwrap();
    let f = read(&root, &key).unwrap();
    for s in &f.spaces {
        println!("{} ({}) {}: {} | {}", s.name, s.profile, s.theme.is_some(), names(&s.pinned), names(&s.open));
    }
    f.favorites.iter().chain(&f.bookmarks).for_each(|(p, i)| println!("{p}: {}", names(i)));
    println!("{:?}\n{:?}\n{:?}\n{:?}\n{:?}", f.sidebar(), f.raw, f.left, f.notes, f.profiles);
}
