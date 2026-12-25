use super::*;

fn folder() -> Copy {
    let d = std::env::temp_dir().join(format!("valerie-chromium-{}", crate::crypt::hex(&crate::crypt::random::<8>())));
    std::fs::create_dir_all(&d).unwrap();
    Copy(d)
}

#[test]
fn names_that_the_browser_made_up() {
    for (n, stock) in [("Person 1", true), ("Default", true), ("Profile 12", true), ("Your Chrome", true), ("Work", false), ("Personal", false), ("Person of Interest", false)] {
        assert_eq!(is_stock_name(n), stock, "{n}");
    }
}

#[test]
fn bookmarks_keep_their_folders_and_repeats() {
    let d = folder();
    let b = serde_json::json!({ "roots": {
        "bookmark_bar": { "type": "folder", "name": "Bar", "children": [
            { "type": "url", "guid": "1", "name": "A", "url": "https://a.example/" },
            { "type": "folder", "guid": "2", "name": "F", "children": [{ "type": "url", "guid": "3", "name": "A", "url": "https://a.example/" }, { "type": "folder", "guid": "4", "name": "", "children": [] }] }] },
        "other": { "type": "folder", "name": "Other bookmarks", "children": [{ "type": "url", "guid": "5", "name": "", "url": "https://b.example/" }] }, "synced": { "children": [] } } });
    std::fs::write(d.0.join("Bookmarks"), b.to_string()).unwrap();
    std::fs::write(d.0.join("AccountBookmarks"), serde_json::json!({ "roots": { "bookmark_bar": { "children": [{ "type": "url", "guid": "1", "name": "C", "url": "https://c.example/" }] } } }).to_string()).unwrap();
    let got = bookmarks(&d.0, None, "Me", &mut Vec::new());
    let c = crate::moving::count(&got);
    assert_eq!((c.tabs, c.folders, got.len()), (4, 3, 4));
    assert!(matches!(&got[1], Item::Folder { name, children, .. } if name == "F" && children.len() == 2));
}

#[cfg(target_os = "macos")]
#[test]
fn passwords_open_with_the_right_key_only() {
    let d = folder();
    let key = Key::new("made up").unwrap();
    let c = rusqlite::Connection::open(d.0.join("Login Data")).unwrap();
    c.execute_batch("CREATE TABLE logins(origin_url TEXT, signon_realm TEXT, username_value TEXT, password_value BLOB, blacklisted_by_user INTEGER, date_password_modified INTEGER, date_created INTEGER);").unwrap();
    let at = |unix: i64| (unix + 11_644_473_600) * 1_000_000;
    let add = |url: &str, realm: &str, user: &str, pw: &[u8], never: bool, day: i64| {
        c.execute("INSERT INTO logins VALUES(?,?,?,?,?,?,0)", rusqlite::params![url, realm, user, pw, never, at(day)]).unwrap();
    };
    add("https://a.example/login", "https://a.example/", "me", &key.lock("old", None), false, 100);
    add("https://a.example/other", "https://a.example/", "me", &key.lock("n€w", None), false, 200);
    add("https://b.example/", "https://b.example/", "me", &key.lock("same", None), false, 100);
    add("https://b.example/2", "https://b.example/", "me", &key.lock("same", None), false, 90);
    add("https://never.example/", "https://never.example/", "", &[], true, 1);
    add("", "android://hash@com.example/", "me", &key.lock("x", None), false, 1);
    add("https://broken.example/", "https://broken.example/", "me", b"v10short", false, 1);
    let got = passwords(&d.0, &key).unwrap();
    assert_eq!(got.all.iter().map(|p| (p.origin.as_str(), p.password.as_str(), p.modified)).collect::<Vec<_>>(), [("https://a.example", "n€w", 200), ("https://b.example", "same", 100)]);
    // Each row is either here, said twice, or explained.
    assert_eq!((got.rows, got.all.len() + got.repeated + got.left.len()), (6, 6));
    let said = format!("{:?}", got.left);
    assert!(!said.contains("old") && !said.contains("n€w") && !said.contains("\"me\""), "{said}");

    let wrong = passwords(&d.0, &Key::new("another").unwrap()).unwrap();
    assert!(wrong.all.is_empty() && wrong.rows == 6);
    // On every system: a wrong length, wrong padding, and no padding at all.
    let whole = key.lock("a password", None);
    for bad in [&b"v10"[..], b"v10short", &whole[..whole.len() - 1], &key.lock("0123456789abcdef", None)[..19]] {
        assert!(key.open_bytes(bad).is_err());
    }
    assert!((0..40).filter(|i| Key::new(&format!("k{i}")).unwrap().open_bytes(&whole).is_ok()).count() < 5);
    assert_eq!((key.open_bytes(&whole).unwrap(), key.open_bytes(&key.lock("", None)).unwrap()), (b"a password".to_vec(), Vec::new()));
}

#[cfg(target_os = "macos")]
#[test]
fn one_profile_that_does_not_open_leaves_the_others_alone() {
    let d = folder();
    let key = Key::new("made up").unwrap();
    let add = |profile: &str, locked: &[u8]| {
        std::fs::create_dir_all(d.0.join(profile)).unwrap();
        let c = rusqlite::Connection::open(d.0.join(profile).join("Login Data")).unwrap();
        c.execute_batch("CREATE TABLE logins(origin_url TEXT, signon_realm TEXT, username_value TEXT, password_value BLOB, blacklisted_by_user INTEGER, date_password_modified INTEGER, date_created INTEGER);").unwrap();
        c.execute("INSERT INTO logins VALUES('https://a.example/','https://a.example/','me',?,0,0,0)", [locked]).unwrap();
    };
    add("Default", &Key::new("an older key").unwrap().lock("pw", None));
    add("Profile 1", &key.lock("pw", None));
    std::fs::create_dir_all(d.0.join("Profile 2")).unwrap();
    std::fs::write(d.0.join("Profile 2/Login Data"), "not a database at all, and long enough to be looked at").unwrap();
    let places: BTreeMap<String, String> = [("Default", "A"), ("Profile 1", "B"), ("Profile 2", "C"), ("Profile 3", "D")].map(|(a, b)| (a.to_string(), b.to_string())).into();
    let all = |key: &Key, places: &BTreeMap<String, String>| passwords_of_all(&d.0, places, key, 0.0);
    let got = all(&key, &places).ok().unwrap();
    assert_eq!(got.iter().map(|(n, p)| (n.as_str(), p.all.len(), p.left.len())).collect::<Vec<_>>(), [("A", 0, 1), ("B", 1, 0), ("C", 0, 1), ("D", 0, 0)]);
    assert!(matches!(all(&Key::new("wrong").unwrap(), &places), Err(None)));
    let only = |n: &str| places.clone().into_iter().filter(|(f, _)| f == n).collect::<BTreeMap<_, _>>();
    assert!(matches!(all(&key, &only("Default")), Err(None)));
    assert!(matches!(all(&key, &only("Profile 2")), Err(Some(_))));
    assert!(all(&key, &only("Profile 3")).is_ok());
}

/// Written by a real Chromium 159 on a Mac with `--use-mock-keychain`, whose secret is "mock_password".
#[cfg(target_os = "macos")]
#[test]
fn values_that_a_real_chromium_locked() {
    let key = Key::new("mock_password").unwrap();
    let bytes = |hex: &str| (0..hex.len()).step_by(2).map(|i| u8::from_str_radix(&hex[i..i + 2], 16).unwrap()).collect::<Vec<u8>>();
    for (site, locked, value) in [
        (Some("127.0.0.1"), "7631308A1FE243A02C094D82A292236A6B5DB26EA424B8680037A64A4DAD84CBFB565CBAF5A63776DCB6DE357B13753A3F1C54", "a=b=c=="),
        (Some(".shop.example"), "763130F6226271FF03C75CE82ED14277C4CB6EA5C638036771EEF11DEC8ADAFB883F52B74F62C59B22F1A03B11CA28FAF4FF67", "S3cret-ünï"),
        (None, "763130B6CA3D8B5009DF102AC286783EF50BBD6AFFA64EBDB46793CFA8D3ABAABB0B67", "pässwörd 🔑 "),
        (None, "76313009BA585E3735BF093177B9036964F7CFF11E67C127338357B4B04A96D933E12D", "0123456789abcdef"),
    ] {
        assert_eq!(key.open(&bytes(locked), site).unwrap(), value);
        assert!(Key::new("another").unwrap().open(&bytes(locked), site).map_or(true, |got| got != value));
    }
}

#[cfg(target_os = "macos")]
#[test]
fn cookies_open_and_keep_what_the_site_said() {
    let d = folder();
    let key = Key::new("made up").unwrap();
    let c = rusqlite::Connection::open(d.0.join("Cookies")).unwrap();
    c.execute_batch("CREATE TABLE meta(key TEXT, value TEXT); INSERT INTO meta VALUES('version','24');
        CREATE TABLE cookies(host_key TEXT, top_frame_site_key TEXT, name TEXT, value TEXT, encrypted_value BLOB, path TEXT, expires_utc INTEGER, has_expires INTEGER, is_secure INTEGER, is_httponly INTEGER, samesite INTEGER);").unwrap();
    let at = |unix: i64| (unix + 11_644_473_600) * 1_000_000;
    let add = |host: &str, frame: &str, name: &str, locked: &[u8], ends: i64, same: i64| {
        c.execute("INSERT INTO cookies VALUES(?,?,?,'',?,'/',?,?,1,1,?)", rusqlite::params![host, frame, name, locked, if ends > 0 { at(ends) } else { 0 }, ends > 0, same]).unwrap();
    };
    let v = |h: &str| key.lock("value", Some(h));
    add(".a.example", "", "sid", &v(".a.example"), 2000, 1);
    add("b.example", "", "tab", &v("b.example"), 0, 0);
    add("b.example", "", "old", &v("b.example"), 500, 0);
    add("b.example", "https://a.example", "inside", &v("b.example"), 2000, 0);
    add("c.example", "", "moved", &v("other.example"), 2000, -1);
    // Some versions keep the bytes as text.
    c.execute("INSERT INTO cookies SELECT 'd.example','','plain','kept',CAST('' AS TEXT),'/',0,0,0,0,-1", []).unwrap();
    let (got, bad) = cookies(&d.0, &key, 1000.0).unwrap();
    assert_eq!(got.iter().map(|c| (c.domain.as_str(), c.value.as_str(), c.expires, c.same_site.as_str())).collect::<Vec<_>>(), [(".a.example", "value", 2000.0, "lax"), ("b.example", "value", 0.0, "none"), ("d.example", "kept", 0.0, "")]);
    assert_eq!(bad, 1);
}

#[test]
fn history_counts_every_profile_and_reads_what_a_running_browser_wrote_last() {
    let d = folder();
    for (p, url, day) in [("Default", "https://a.example/", 100i64), ("Profile 1", "https://a.example/", 200)] {
        std::fs::create_dir_all(d.0.join(p)).unwrap();
        let c = rusqlite::Connection::open(d.0.join(p).join("History")).unwrap();
        c.pragma_update(None, "journal_mode", "wal").unwrap();
        c.execute_batch("CREATE TABLE urls(url TEXT, title TEXT, visit_count INTEGER, last_visit_time INTEGER, hidden INTEGER);").unwrap();
        c.execute("INSERT INTO urls VALUES(?, 'T', 3, ?, 0), ('chrome://x', '', 1, 1, 0), ('https://h.example/', '', 1, 1, 1)", rusqlite::params![url, (day + 11_644_473_600) * 1_000_000]).unwrap();
        // Still open, with its writes only in the -wal file.
        std::mem::forget(c);
    }
    let (got, unread) = history(&d.0, &[("Default".into(), "Me".into()), ("Profile 1".into(), "Work".into())]);
    let total = got.len();
    assert!(unread.is_empty());
    let found = Found { history: got, ..Default::default() };
    let all = found.pages(|_| true);
    assert_eq!((all.len(), total, all[0].last, all[0].visits), (1, 2, 200, 3));
    // Without the second profile, only what the first one says counts.
    assert_eq!(found.pages(|p| p == "Default").len(), 1);
}
