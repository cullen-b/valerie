use super::*;

// Written by the real Zen 1.28b in a throwaway profile, without and with a primary password ("corn field"), and by Firefox
// (its own test files): an old key that is 3DES, and the key of logins.db (primary password "password").
const ZEN: [&str; 6] = ["PsSJc/Qzj6DC7j0ITI2swTC+GQ0=", "MIGBMG0GCSqGSIb3DQEFDTBgMEEGCSqGSIb3DQEFDDA0BCCFUDePlNXUnsnJ4MxvJ7b6hVsDvP/4a/W1BsvAv0B9XQIBAQIBIDAKBggqhkiG9w0CCTAbBglghkgBZQMEASoEDlIJ8NwbagxZt9oE0bucBBAa+HEk4ozsOeNbfVyz20ML", "AAAAHw==", "+AAAAAAAAAAAAAAAAAAAAQ==", "pQBa", "MIGhMG0GCSqGSIb3DQEFDTBgMEEGCSqGSIb3DQEFDDA0BCDsedJtT6aY0HV0pg+oyBXnxfm+ObIduz+jakazFUEhwwIBAQIBIDAKBggqhkiG9w0CCTAbBglghkgBZQMEASoEDkbEW5788ig6jjAZ80h2BDC13v18ZHGhEmS3tHHnJLALOcCMG8uRc7R4PB3mzz8khfesYXDBHYaaLakiV8sDSJ8="];
const ZEN_PRIMARY: [&str; 6] = ["7hM2JdE/HSpuC3nCRwbdbaxJhJRoNw3zJtbATwxNJ/mhumZrykAjk7MPeBZz6Rpf", "MIGCMG4GCSqGSIb3DQEFDTBhMEIGCSqGSIb3DQEFDDA1BCD0CFJN+EawvD/3AkXw2IagucASLfa5V1239894p59BlAICJxACASAwCgYIKoZIhvcNAgkwGwYJYIZIAWUDBAEqBA5QpkUpiHeiotGGcCWwGQQQZHke2CRboYtDeaBpb0HxAg==", "AAAAHw==", "+AAAAAAAAAAAAAAAAAAAAQ==", "pQBa", "MIGiMG4GCSqGSIb3DQEFDTBhMEIGCSqGSIb3DQEFDDA1BCBlMlEdkaDUC6JD/TmjMep3yUQLSzrhj4PGVR9cjzbc/QICJxACASAwCgYIKoZIhvcNAgkwGwYJYIZIAWUDBAEqBA4XC60XP4LQRbRxVPMysgQwvY9DrnYJVh7OTvGPvRp/Ot5gq8Gp+Qw8SfOCAaR+K15Ne4gCtszimwaRfbjVNAF9"];
const OLD: [&str; 6] = ["p5MEdz1HECI92KMzbqtQhEIL1NA=", "MDwwKAYLKoZIhvcNAQwFAQMwGQQUpFpO3fXG+xHG3bXfGxmsuUPqVjUCAQEEEEsxgH0S0Hyq7nbrGFJEfRQ=", "AAAAFQ==", "+AAAAAAAAAAAAAAAAAAAAQ==", "pQBa", "MEwwKAYLKoZIhvcNAQwFAQMwGQQU+X6nSvf65/aqeUIAposISS6KmR8CAQEEIF8OUFvAU2VJDd19OZj67GXmq6WZI+mlDpYlAK1aG5zl"];
const NEW_FILE: [&str; 6] = ["akJeTS91xlztgnVz3St1tkeALLc=", "MIGCMG4GCSqGSIb3DQEFDTBhMEIGCSqGSIb3DQEFDDA1BCDIDSqrBjVQL3eF8s1nu2NhctOobvwcAq8ncjfODJcN9gICJxACASAwCgYIKoZIhvcNAgkwGwYJYIZIAWUDBAEqBA7fbAsxIGZSLwFEtnzY5gQQnzfGQRUZZSyzZ5PfjIYb1w==", "AAAAHw==", "pQBa", "YXMtbG9naW5zLWtleQ==", "MIGiMG4GCSqGSIb3DQEFDTBhMEIGCSqGSIb3DQEFDDA1BCDnO/kYcFm0BRteVhP4y36BVfrW+T4q8Iqhzd/PBNHuLQICJxACASAwCgYIKoZIhvcNAgkwGwYJYIZIAWUDBAEqBA7jVwb18Ni4wqLttCczugQwMlce1dTrsDm+6M9Wdo8OiJ5RA43w/lwuV/7oWeOxcXwhdYhxk54A+qbuVgW66RO+"];
const ZEN_LOGINS: &[[&str; 3]] = &[
    ["https://one.example", "MEMEEPgAAAAAAAAAAAAAAAAAAAEwHQYJYIZIAWUDBAEqBBCgd66hc39IFT2vxhIg9MjyBBAU1h99qVV/T1xDS9dP5IUk", "MFMEEPgAAAAAAAAAAAAAAAAAAAEwHQYJYIZIAWUDBAEqBBAzYVPcwBqgddavqD/9YCbcBCB1N7AWsWFtPt29ZXxWMwMd3gNh9gibkjLqUgDiuBr++Q=="],
    ["https://two.example:8443", "MEMEEPgAAAAAAAAAAAAAAAAAAAEwHQYJYIZIAWUDBAEqBBALTMQ5xfvGdQJktoZxJwAEBBDk9q62/j+OVsR4mH3jwQV2", "MIIBBAQQ+AAAAAAAAAAAAAAAAAAAATAdBglghkgBZQMEASoEEG/bxtcs/iIxhDAgB0pn+jMEgdBeKsrY3GljCk03HjYM/anEoXMEFMO//c3bXt4p8MRyPXVz2cQx0P+QSRLnb/s3t/wqa+vgiePwfrgm9x1FTvS3+MSi3ws6T6n46ZOG2Cpjgpjkp54x+N/8TiSfu6ZgLed25ZxCXIPKukohs6ER6ggOU6RjlhHL+pUVRzuCbyTXoSTsa3Rgb9Ky/gBn3hj84cpiTj4cU6PWyMxhz/gjs+cbpMen4ssQk/BCEZl2C9I6PdfHnV6fDdFh1OY4rRENznD/jS9hP72wJhwYYzfGa3uc"],
    ["https://realm.example", "MEMEEPgAAAAAAAAAAAAAAAAAAAEwHQYJYIZIAWUDBAEqBBA1vTFU43jADsbqjWwWKYmfBBBpvQuhFQR8huCssP88NYIQ", "MEMEEPgAAAAAAAAAAAAAAAAAAAEwHQYJYIZIAWUDBAEqBBAa0a3aqg2zdN2HY0/NPdGHBBCIuV7yyWGKRCCs/NtTAUU0"],
    ["http://127.0.0.1:8947", "MEMEEPgAAAAAAAAAAAAAAAAAAAEwHQYJYIZIAWUDBAEqBBAPB6r/3QkukEPmbjqZMCnMBBDCZhC8UoqGXFCuqeYgjybf", "MEMEEPgAAAAAAAAAAAAAAAAAAAEwHQYJYIZIAWUDBAEqBBB0Jl3BaiOb+pO6TluK3kWhBBANv9AEqfaU0LEz1K5lIjv1"],
    ["chrome://FirefoxAccounts", "MEMEEPgAAAAAAAAAAAAAAAAAAAEwHQYJYIZIAWUDBAEqBBBgSAOYhHMx3tZqwtcZ4ZGKBBAS+8ACkKux9RXYG3Rwx0OE", "MEMEEPgAAAAAAAAAAAAAAAAAAAEwHQYJYIZIAWUDBAEqBBBS7SPB8nu1c2t5AXB/cZyVBBC+dszcVlxnYVRVX9LLr2i8"],
];
const LATE: &str = "MEMEEPgAAAAAAAAAAAAAAAAAAAEwHQYJYIZIAWUDBAEqBBDHaPKazfgzUQt4AgUpJnv+BBCBaSYzov+vVfUOAVBjVrAM";
const OLD_WORDS: &[(&str, &str)] = &[
    ("MDoEEPgAAAAAAAAAAAAAAAAAAAEwFAYIKoZIhvcNAwcECGeDHwVfyFqzBBAYvqMq/kDMsrARVNdC1C8d", "password"),
    ("MDIEEPgAAAAAAAAAAAAAAAAAAAEwFAYIKoZIhvcNAwcECCAzLDVmYG2/BAh3IoIsMmT8dQ==", "a"),
    ("MDIEEPgAAAAAAAAAAAAAAAAAAAEwFAYIKoZIhvcNAwcECPN8zlZzn8FdBAiu2acpT8UHsg==", "bb"),
    ("MDIEEPgAAAAAAAAAAAAAAAAAAAEwFAYIKoZIhvcNAwcECD5px1eMKkJQBAgUPp35GlrDvQ==", "!seven!"),
];

struct Dir(PathBuf);

impl Drop for Dir {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

fn dir() -> Dir {
    let d = std::env::temp_dir().join(format!("valerie-firefox-{}", crate::crypt::hex(&crate::crypt::random::<8>())));
    std::fs::create_dir_all(&d).unwrap();
    Dir(d)
}

fn key4(d: &Path, k: &[&str; 6]) {
    let v: Vec<Vec<u8>> = k.iter().map(|x| B64.decode(x).unwrap()).collect();
    let c = rusqlite::Connection::open(d.join("key4.db")).unwrap();
    c.execute_batch("CREATE TABLE metaData(id PRIMARY KEY, item1, item2); CREATE TABLE nssPrivate(id, a100, a102, a3, a11);").unwrap();
    c.execute("INSERT INTO metaData VALUES('password', ?, ?)", rusqlite::params![v[0], v[1]]).unwrap();
    c.execute("INSERT INTO nssPrivate VALUES(1, ?, ?, ?, ?)", rusqlite::params![v[2], v[3], v[4], v[5]]).unwrap();
}

fn logins(d: &Path, all: &[[&str; 3]]) {
    let mut all: Vec<Value> = all.iter().map(|l| serde_json::json!({ "hostname": l[0], "encryptedUsername": l[1], "encryptedPassword": l[2], "timePasswordChanged": 1_798_000_000_000u64 })).collect();
    all.push(serde_json::json!({ "hostname": "https://gone.example", "deleted": true }));
    std::fs::write(d.join("logins.json"), serde_json::json!({ "logins": all }).to_string()).unwrap();
}

#[cfg(target_os = "macos")]
#[test]
fn passwords_that_the_real_zen_locked() {
    let d = dir();
    key4(&d.0, &ZEN);
    logins(&d.0, ZEN_LOGINS);
    let got = passwords(&d.0, "zen").unwrap();
    let long = "x".repeat(200);
    let want = [("https://one.example", "ann@one.example", "pä$$ wörd 🔑"), ("https://two.example:8443", "bob", &long), ("https://realm.example", "carl", "secret3"), ("http://127.0.0.1:8947", "", "only-a-password")];
    assert_eq!(got.all.iter().map(|p| (p.origin.as_str(), p.username.as_str(), p.password.as_str())).collect::<Vec<_>>(), want);
    // Its own key for syncing isn't one of them.
    assert_eq!((got.rows, got.left.len(), got.all[0].modified), (4, 0, 1_798_000_000));
}

#[cfg(target_os = "macos")]
#[test]
fn a_primary_password_is_said_not_guessed() {
    let d = dir();
    key4(&d.0, &ZEN_PRIMARY);
    logins(&d.0, ZEN_LOGINS);
    let said = format!("{:#}", passwords(&d.0, "zen").err().unwrap());
    assert!(said.contains("primary password"), "{said}");
    let keys = Keys::read(&d.0, "corn field").ok().unwrap();
    assert_eq!(keys.field(LATE).unwrap(), "p4");
    assert!(matches!(Keys::read(&d.0, "corn"), Err(Locked::Primary)));
}

#[cfg(target_os = "macos")]
#[test]
fn older_keys_and_the_newer_file() {
    let d = dir();
    key4(&d.0, &OLD);
    let keys = Keys::read(&d.0, "").ok().unwrap();
    for (locked, words) in OLD_WORDS {
        assert_eq!(keys.field(locked).unwrap(), *words);
    }
    // An entry that this key doesn't open says so.
    assert!(keys.field(LATE).is_err() && keys.field("nonsense").is_err() && keys.field("MA==").is_err());

    let d = dir();
    key4(&d.0, &NEW_FILE);
    let keys = Keys::read(&d.0, "password").ok().unwrap();
    let jwe = "eyJhbGciOiJkaXIiLCJlbmMiOiJBMjU2R0NNIn0.._4jC4_1ZgkVLeCzZ._N-HAaCrpvjQYeEtYILBFrlRY7yp-6o.HhvuwNYzjmX2RHoJUVow_w";
    assert_eq!(keys.pair(jwe).unwrap(), ("test".into(), "test".into()));
    assert!(keys.pair(&jwe.replace("_N-HA", "_N-HB")).is_err());
}

/// A run that repeats itself, and files that are damaged.
#[test]
fn compressed_files() {
    let d = dir();
    let write = |name: &str, head: &[u8], size: u32, block: &[u8]| std::fs::write(d.0.join(name), [head, &size.to_le_bytes(), block].concat()).unwrap();
    // "[1,1,1,1,1,1,1,1]": 3 bytes as they are, 13 from 2 bytes back, and the end.
    let good = [0x39, b'[', b'1', b',', 2, 0, 0x10, b']'];
    write("good", b"mozLz40\0", 17, &good);
    assert_eq!(json(&d.0.join("good")).unwrap(), serde_json::json!([1, 1, 1, 1, 1, 1, 1, 1]));
    write("short", b"mozLz40\0", 17, &good[..5]);
    write("size", b"mozLz40\0", 16, &good);
    write("huge", b"mozLz40\0", u32::MAX, &good);
    write("back", b"mozLz40\0", 17, &[0x39, b'[', b'1', b',', 9, 0, 0x10, b']']);
    write("other", b"{\"a\":1}", 0, &[]);
    write("shut", b"mozEnc0\0", 17, &good);
    for bad in ["short", "size", "huge", "back", "other", "shut", "none"] {
        assert!(json(&d.0.join(bad)).is_err(), "{bad}");
    }
}

#[test]
fn the_profile_that_opens_comes_first() {
    let d = dir();
    std::fs::write(
        d.0.join("profiles.ini"),
        "[Install6ED3]\nDefault=Profiles/b.Default (release)\nLocked=1\n\n[Profile1]\nName=Older\nIsRelative=1\nPath=Profiles/a.default\nDefault=1\n[Profile0]\nName=Default (release)\nPath=Profiles/b.Default (release)\n[Profile2]\nName=Never used\nPath=Profiles/c\n[Profile3]\nName=Gone\nPath=/nowhere/d\n[General]\nVersion=2\n",
    )
    .unwrap();
    for p in ["a.default", "b.Default (release)", "c"] {
        std::fs::create_dir_all(d.0.join("Profiles").join(p)).unwrap();
    }
    for p in ["a.default", "b.Default (release)"] {
        std::fs::write(d.0.join("Profiles").join(p).join("places.sqlite"), "").unwrap();
    }
    assert_eq!(profiles(&d.0).into_iter().map(|p| p.0).collect::<Vec<_>>(), ["Default (release)", "Older"]);
    std::fs::write(d.0.join("prefs.js"), "// x\nuser_pref(\"a.b\", true);\nuser_pref(\"a.b\", false);\nuser_pref(\"c\", \"{u}\");\n").unwrap();
    assert_eq!((pref(&d.0, "a.b"), pref(&d.0, "c"), pref(&d.0, "a")), (Some(Value::Bool(false)), Some("{u}".into()), None));
}

/// Newer ones are only in a list of their own.
#[test]
fn profiles_of_a_group() {
    let d = dir();
    std::fs::write(d.0.join("profiles.ini"), "[Profile0]\nName=default-release\nPath=Profiles/b.Job\nStoreID=ab12\n[Profile1]\nName=Older\nPath=Profiles/z.old\n").unwrap();
    for p in ["a.default-release", "b.Job", "z.old"] {
        std::fs::create_dir_all(d.0.join("Profiles").join(p)).unwrap();
        std::fs::write(d.0.join("Profiles").join(p).join("places.sqlite"), "").unwrap();
    }
    std::fs::create_dir_all(d.0.join("Profile Groups")).unwrap();
    let c = rusqlite::Connection::open(d.0.join("Profile Groups/ab12.sqlite")).unwrap();
    c.execute_batch("CREATE TABLE Profiles(id INTEGER, path TEXT, name TEXT); INSERT INTO Profiles VALUES(1, 'Profiles/a.default-release', 'Original profile'), (2, 'Profiles/b.Job', 'Job'), (3, 'Profiles/gone', 'Gone');").unwrap();
    let mut got: Vec<String> = profiles(&d.0).into_iter().map(|p| p.0).collect();
    // The files were made at the same moment, so either entry of the list can be first.
    if got[0] == "Older" {
        got.rotate_left(1);
    }
    assert_eq!(got, ["Job", "Original profile", "Older"]);
}

#[test]
fn addresses() {
    let kind = |u: &str| match page(u, "zen") {
        Page::Blank => "blank".to_string(),
        Page::Real(u) => u,
        Page::No(_) => "no".into(),
    };
    for (url, want) in [
        ("about:reader?url=https%3A%2F%2Fa.example%2F%3Fx%3D1%26y", "https://a.example/?x=1&y"),
        ("view-source:https://a.example/", "https://a.example/"),
        ("https://a.example/#about:blank", "https://a.example/#about:blank"),
        ("file:///tmp/a.pdf", "file:///tmp/a.pdf"),
        ("about:newtab", "blank"),
        ("", "blank"),
        ("about:config", "no"),
        ("moz-extension://1/a.html", "no"),
        ("blob:https://a.example/1", "no"),
    ] {
        assert_eq!(kind(url), want, "{url}");
    }
}

#[test]
fn cookies_go_to_their_own_container() {
    let d = dir();
    let c = rusqlite::Connection::open(d.0.join("cookies.sqlite")).unwrap();
    c.execute_batch("PRAGMA user_version = 17; CREATE TABLE moz_cookies(originAttributes TEXT, name TEXT, value TEXT, host TEXT, path TEXT, expiry INTEGER, isSecure INTEGER, isHttpOnly INTEGER, sameSite INTEGER);").unwrap();
    let add = |a: &str, name: &str, expiry: i64, same: i64| c.execute("INSERT INTO moz_cookies VALUES(?, ?, 'v=1==', '.a.example', '/', ?, 1, 1, ?)", rusqlite::params![a, name, expiry, same]).unwrap();
    add("", "plain", 5_000_000, 256);
    add("^userContextId=2", "two", 5_000_000, 0);
    add("^partitionKey=%28https%2Cexample.com%29&userContextId=2", "apart", 5_000_000, 1);
    add("^firstPartyDomain=b.example", "fpi", 5_000_000, 1);
    add("", "old", 900_000, 1);
    let all = cookies(&d.0, 1000.0).unwrap();
    assert_eq!(all.iter().map(|(k, v)| (*k, v.iter().map(|c| (c.name.as_str(), c.same_site.as_str(), c.expires)).collect::<Vec<_>>())).collect::<Vec<_>>(), [(0, vec![("plain", "", 5000.0)]), (2, vec![("two", "none", 5000.0)])]);
    // Before version 16 the end was in seconds.
    c.execute_batch("PRAGMA user_version = 15").unwrap();
    assert_eq!(cookies(&d.0, 1000.0).unwrap()[&0].len(), 2);
}

#[test]
fn bookmarks_without_tags_and_searches() {
    let d = dir();
    let c = rusqlite::Connection::open(d.0.join("places.sqlite")).unwrap();
    c.execute_batch(
        "CREATE TABLE moz_places(id INTEGER, url TEXT, title TEXT, visit_count INTEGER, hidden INTEGER, last_visit_date INTEGER);
         CREATE TABLE moz_bookmarks(id INTEGER, type INTEGER, fk INTEGER, parent INTEGER, position INTEGER, title TEXT, guid TEXT);
         INSERT INTO moz_places VALUES(1, 'https://a.example/', 'A', 3, 0, 2000000), (2, 'https://b.example/', NULL, 1, 0, 5000000), (3, 'place:sort=8', '', 0, 0, NULL), (4, 'https://c.example/', 'C', 0, 0, NULL), (5, 'https://frame.example/', 'F', 9, 1, 9000000);
         INSERT INTO moz_bookmarks VALUES(1, 2, NULL, 0, 0, '', 'root________'), (2, 2, NULL, 1, 0, 'menu', 'menu________'), (3, 2, NULL, 1, 1, 'toolbar', 'toolbar_____'), (4, 2, NULL, 1, 2, 'tags', 'tags________'), (5, 2, NULL, 1, 3, 'unfiled', 'unfiled_____'),
          (10, 1, 2, 3, 1, 'Second', 'g2'), (11, 1, 1, 3, 0, 'First', 'g1'), (12, 2, NULL, 3, 2, 'Folder', 'g3'), (13, 1, 4, 12, 0, 'Deep', 'g4'), (14, 3, NULL, 3, 3, NULL, 'g5'), (15, 1, 3, 2, 0, 'Recent', 'g6'), (16, 1, 1, 5, 0, NULL, 'g7'),
          (20, 2, NULL, 4, 0, 'mytag', 'g8'), (21, 1, 1, 20, 0, NULL, 'g9');",
    )
    .unwrap();
    let got = bookmarks(&d.0).unwrap();
    let n = crate::moving::count(&got);
    assert_eq!((got.len(), n.tabs, n.folders), (4, 4, 2));
    assert!(matches!(&got[0], Item::Tab { title, .. } if title == "First") && matches!(&got[2], Item::Folder { name, children, .. } if name == "Folder" && children.len() == 1));
    assert!(matches!(&got[3], Item::Folder { name, .. } if name == "Other Bookmarks"));
    assert_eq!(history(&d.0).unwrap().iter().map(|v| (v.url.as_str(), v.last)).collect::<Vec<_>>(), [("https://b.example/", 5), ("https://a.example/", 2)]);
}

#[test]
fn containers_without_a_name_have_the_usual_one() {
    let d = dir();
    std::fs::write(d.0.join("containers.json"), r#"{"identities":[{"userContextId":1,"public":true,"icon":"fingerprint"},{"userContextId":2,"public":true,"l10nId":"user-context-work"},{"userContextId":5,"public":false,"name":"userContextIdInternal.thumbnail"},{"userContextId":6,"public":true,"name":"Mine"},{"userContextId":4294967295,"public":false}]}"#).unwrap();
    assert_eq!(containers(&d.0), [(1, "Personal".to_string()), (2, "Work".into()), (6, "Mine".into())]);
}
