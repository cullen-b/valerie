//! Several devices and one cloud that lies in memory.
use super::*;
use crate::sync::{SyncedSpace, SyncedTab};
use std::cell::{Cell, RefCell};

type Hook = Box<dyn Fn(&Cloud)>;

#[derive(Default)]
struct Cloud {
    id: RefCell<String>,
    files: RefCell<BTreeMap<String, (String, Vec<u8>)>>,
    clock: Cell<u64>,
    listed: Cell<u64>,
    puts: Cell<usize>,
    /// Runs once, just before the next put: another device is faster.
    race: RefCell<Option<Hook>>,
    no_get: Cell<bool>,
    no_put: Cell<bool>,
    /// Listed, but its bytes are gone.
    lost: RefCell<Option<String>>,
    patience: Cell<Duration>,
    /// Runs once, at the next get: something happens here meanwhile.
    meanwhile: RefCell<Option<Hook>>,
}

impl Cloud {
    fn new(id: &str) -> Cloud {
        Cloud { id: RefCell::new(id.into()), ..Default::default() }
    }

    fn set(&self, path: &str, bytes: Option<&[u8]>) {
        self.clock.set(self.clock.get() + 1);
        match bytes {
            Some(b) => _ = self.files.borrow_mut().insert(path.into(), (format!("v{}", self.clock.get()), b.to_vec())),
            None => _ = self.files.borrow_mut().remove(path),
        }
    }

    fn text(&self, path: &str) -> String {
        self.files.borrow().get(path).map(|(_, b)| String::from_utf8_lossy(b).into_owned()).unwrap_or_default()
    }

    fn names(&self) -> Vec<String> {
        self.files.borrow().keys().cloned().collect()
    }

    /// As when somebody deletes Valerie's data in iCloud's settings.
    fn wipe(&self, id: &str) {
        self.files.borrow_mut().clear();
        self.clock.set(self.clock.get() + 1);
        *self.id.borrow_mut() = id.into();
    }
}

impl Store for Cloud {
    fn place(&self) -> Result<String> {
        Ok(self.id.borrow().clone())
    }
    fn list(&self) -> Result<Listing> {
        self.listed.set(self.clock.get());
        Ok(self.files.borrow().iter().map(|(p, (v, _))| (p.clone(), v.clone())).collect())
    }
    fn get(&self, paths: &[String]) -> Result<BTreeMap<String, (String, Vec<u8>)>> {
        let meanwhile = self.meanwhile.borrow_mut().take();
        if let Some(f) = meanwhile {
            f(self);
        }
        if self.no_get.get() {
            bail!("the line broke");
        }
        let f = self.files.borrow();
        Ok(paths.iter().filter_map(|p| Some((p.clone(), f.get(p)?.clone()))).filter(|(p, _): &(String, _)| self.lost.borrow().as_ref() != Some(p)).collect())
    }
    fn put(&self, changes: &Changes, _: &str) -> Result<Put> {
        let race = self.race.borrow_mut().take();
        if let Some(race) = race {
            race(self);
        }
        if self.no_put.get() {
            bail!("the line broke");
        }
        if self.listed.get() != self.clock.get() {
            return Ok(Put::Moved);
        }
        for (p, b) in changes {
            self.set(p, b.as_deref());
        }
        self.puts.set(self.puts.get() + 1);
        Ok(Put::Done(self.list()?))
    }
    fn patience(&self) -> Duration {
        self.patience.get()
    }
}

struct Device {
    root: PathBuf,
    me: DeviceTabs,
    opt: Options,
}

impl Device {
    fn new(root: &Path, id: &str) -> Device {
        let root = root.join(id);
        std::fs::create_dir_all(root.join("config")).unwrap();
        std::fs::create_dir_all(root.join("data/chats")).unwrap();
        let tab = SyncedTab { title: "A page".into(), url: format!("https://{id}.example/secret") };
        let space = SyncedSpace { name: "Personal".into(), pinned: vec![], tabs: vec![tab], tree: vec![], kept: vec![], modified: 0 };
        let me = DeviceTabs { device: format!("Mac {id}"), id: id.into(), updated: 1, spaces: vec![space], ..Default::default() };
        let opt = Options { encrypt: true, chats: Some(root.join("data/chats")), hold: true, ..Default::default() };
        Device { root, me, opt }
    }
    fn at(&self) {
        crate::crypt::forget_remembered();
        std::env::set_var("VALERIE_CONFIG_DIR", self.dir());
        std::env::set_var("VALERIE_DATA_DIR", self.root.join("data"));
    }
    fn dir(&self) -> PathBuf {
        self.root.join("config")
    }
    fn write(&self, path: &str, text: &str) {
        let p = self.dir().join(path);
        std::fs::create_dir_all(p.parent().unwrap()).unwrap();
        std::fs::write(p, text).unwrap();
    }
    fn read(&self, path: &str) -> String {
        std::fs::read_to_string(self.dir().join(path)).unwrap_or_default()
    }
    fn has(&self, path: &str) -> bool {
        self.dir().join(path).exists()
    }
    fn delete(&self, path: &str) {
        std::fs::remove_file(self.dir().join(path)).unwrap();
    }
    fn sync(&self, c: &dyn Store) -> Result<Outcome> {
        self.at();
        run(&self.dir(), &self.me, &self.opt, c)
    }
    /// Texts set aside, whichever time that was.
    fn aside(&self, path: &str) -> Vec<String> {
        std::fs::read_dir(self.root.join("data/before-sync")).into_iter().flatten().flatten().filter_map(|e| std::fs::read_to_string(e.path().join(path)).ok()).collect()
    }
    fn passphrase(&mut self, words: &str) {
        self.at();
        self.opt.key = Some(crate::sync::set_passphrase(&self.dir(), words).unwrap().0);
    }
}

/// One test at a time: the folders are named by the environment.
fn with(test: impl Fn(&Path)) {
    let _turn = crate::config::TEST_DIRS.lock().unwrap_or_else(|e| e.into_inner());
    let root = std::env::temp_dir().join(format!("valerie-cloud-test-{}", random_word()));
    test(&root);
    std::env::remove_var("VALERIE_CONFIG_DIR");
    std::env::remove_var("VALERIE_DATA_DIR");
    let _ = std::fs::remove_dir_all(&root);
}

const LINES: &str = "one: 1\ntwo: 2\nthree: 3\nfour: 4\nfive: 5\n";

/// Two devices that have both synced the same settings.
fn pair(root: &Path, c: &Cloud) -> (Device, Device) {
    let (a, b) = (Device::new(root, "aaaa"), Device::new(root, "bbbb"));
    a.write("config.yaml", LINES);
    a.sync(c).unwrap();
    b.sync(c).unwrap();
    a.sync(c).unwrap();
    (a, b)
}

#[test]
fn both_sides_edits_come_together() {
    with(|root| {
        let c = Cloud::new("x");
        let (a, b) = pair(root, &c);
        assert_eq!(b.read("config.yaml"), LINES);
        // Different lines, and one that both change.
        a.write("config.yaml", &LINES.replace("one: 1", "one: a").replace("three: 3", "three: a"));
        b.write("config.yaml", &LINES.replace("three: 3", "three: b").replace("five: 5", "five: b"));
        a.sync(&c).unwrap();
        b.sync(&c).unwrap();
        a.sync(&c).unwrap();
        let both = "one: a\ntwo: 2\nthree: b\nfour: 4\nfive: b\n";
        assert_eq!((a.read("config.yaml").as_str(), b.read("config.yaml").as_str()), (both, both), "the device that syncs last wins a clash");
        // Nothing to say is nothing sent.
        let puts = c.puts.get();
        a.sync(&c).unwrap();
        b.sync(&c).unwrap();
        assert_eq!(c.puts.get(), puts);
    });
}

#[test]
fn a_merge_never_breaks_the_settings() {
    with(|root| {
        let c = Cloud::new("x");
        let (a, b) = pair(root, &c);
        a.write("config.yaml", &format!("new: a\n{LINES}"));
        b.write("config.yaml", &format!("{LINES}new: b\n"));
        a.sync(&c).unwrap();
        b.sync(&c).unwrap();
        assert_eq!(b.read("config.yaml"), format!("{LINES}new: b\n"), "the same key twice isn't YAML");
        assert_eq!(c.text("config.yaml"), b.read("config.yaml"));
    });
}

#[test]
fn a_faster_device_is_merged_and_not_overwritten() {
    with(|root| {
        let c = Cloud::new("x");
        let (a, b) = pair(root, &c);
        a.write("config.yaml", &LINES.replace("one: 1", "one: a"));
        a.write("plugins/mine/style.css", "a{}");
        *c.race.borrow_mut() = Some(Box::new(|c| {
            c.set("config.yaml", Some(LINES.replace("five: 5", "five: b").as_bytes()));
            c.set("plugins/theirs/style.css", Some(b"b{}"));
        }));
        a.sync(&c).unwrap();
        assert_eq!(a.read("config.yaml"), LINES.replace("one: 1", "one: a").replace("five: 5", "five: b"));
        assert_eq!(c.text("config.yaml"), a.read("config.yaml"));
        assert_eq!((c.text("plugins/mine/style.css").as_str(), a.read("plugins/theirs/style.css").as_str()), ("a{}", "b{}"));
        b.sync(&c).unwrap();
        assert_eq!(b.read("config.yaml"), a.read("config.yaml"));
        // A cloud that always moves ends in an error, with everything still here.
        a.write("config.yaml", "mine: 1\n");
        for _ in 0..3 {
            fn again(c: &Cloud) {
                c.set("other", Some(c.clock.get().to_string().as_bytes()));
                *c.race.borrow_mut() = Some(Box::new(again));
            }
            *c.race.borrow_mut() = Some(Box::new(again));
            assert!(a.sync(&c).unwrap_err().to_string().contains("same moment"));
        }
        assert_eq!(a.read("config.yaml"), "mine: 1\n");
        *c.race.borrow_mut() = None;
        a.sync(&c).unwrap();
        assert_eq!(c.text("config.yaml"), "mine: 1\n");
    });
}

#[test]
fn joining_takes_the_clouds_settings_and_keeps_the_old_ones() {
    with(|root| {
        let c = Cloud::new("x");
        let a = Device::new(root, "aaaa");
        a.write("config.yaml", LINES);
        a.write("plugins/both/style.css", "a{}");
        assert!(!a.sync(&c).unwrap().joined, "nobody was here before");
        let b = Device::new(root, "bbbb");
        b.write("config.yaml", "mine: 1\n");
        b.write("plugins/both/style.css", "b{}");
        b.write("plugins/only-b/style.css", "b{}");
        // The line breaks right after the cloud's files are in place.
        c.no_put.set(true);
        assert!(b.sync(&c).is_err());
        c.no_put.set(false);
        assert_eq!((b.read("config.yaml").as_str(), b.read("config.before-sync.yaml").as_str()), (LINES, "mine: 1\n"));
        b.write("config.yaml", &LINES.replace("two: 2", "two: b"));
        assert!(b.sync(&c).unwrap().joined, "said once the sync works");
        assert!(!b.sync(&c).unwrap().joined, "and only once");
        assert_eq!(b.read("config.before-sync.yaml"), "mine: 1\n");
        assert_eq!(b.read("plugins/both/style.css"), "a{}");
        assert_eq!(b.aside("plugins/both/style.css"), ["b{}"]);
        a.sync(&c).unwrap();
        assert_eq!(a.read("config.yaml"), LINES.replace("two: 2", "two: b"), "an edit between the two tries counts");
        assert_eq!(a.read("plugins/only-b/style.css"), "b{}");
        assert!(!c.names().iter().any(|n| n.contains("before-sync")));
    });
}

#[test]
fn a_file_and_a_folder_with_one_name() {
    with(|root| {
        let c = Cloud::new("x");
        let (a, b) = pair(root, &c);
        a.write("same", "a");
        a.sync(&c).unwrap();
        b.write("same/inside", "b");
        for _ in 0..2 {
            b.sync(&c).unwrap();
            a.sync(&c).unwrap();
        }
        let look = |d: &Device| Mine::look(&d.dir()).unwrap().files;
        assert_eq!(look(&a), look(&b));
        assert_eq!(look(&a).keys().filter(|p| p.starts_with("same")).count(), 1);
    });
}

/// Most Macs take "Foo.css" and "foo.css" for one file. (Where the disk doesn't, there's nothing to block.)
#[test]
fn names_that_differ_only_in_capitals() {
    with(|root| {
        let c = Cloud::new("x");
        let (a, b) = pair(root, &c);
        a.write("notes/Foo.css", "1");
        a.sync(&c).unwrap();
        b.sync(&c).unwrap();
        std::fs::rename(a.dir().join("notes/Foo.css"), a.dir().join("notes/foo.css")).unwrap();
        a.sync(&c).unwrap();
        b.sync(&c).unwrap();
        let names = |d: &Device| Mine::look(&d.dir()).unwrap().files.into_keys().filter(|p| p.starts_with("notes/")).collect::<Vec<_>>();
        assert_eq!((names(&a), names(&b)), (vec!["notes/foo.css".to_string()], vec!["notes/foo.css".to_string()]));
        assert!(!c.names().contains(&"notes/Foo.css".to_string()));

        // Two of them in the cloud: neither is lost, and nothing goes on for ever.
        c.set("notes/FOO.css", Some(b"other"));
        for _ in 0..2 {
            a.sync(&c).unwrap();
            b.sync(&c).unwrap();
        }
        assert_eq!((c.text("notes/foo.css").as_str(), c.text("notes/FOO.css").as_str()), ("1", "other"));
        let puts = c.puts.get();
        b.sync(&c).unwrap();
        assert_eq!(c.puts.get(), puts);
        // Once the name is free, the other one comes.
        a.delete("notes/foo.css");
        for _ in 0..2 {
            a.sync(&c).unwrap();
            b.sync(&c).unwrap();
        }
        assert_eq!((a.read("notes/FOO.css"), b.read("notes/FOO.css")), ("other".into(), "other".into()));
        assert_eq!(c.names().iter().filter(|n| n.starts_with("notes/")).count(), 1);
    });
}

#[test]
fn nothing_gets_in_under_another_spelling() {
    with(|root| {
        let c = Cloud::new("x");
        let (a, _) = pair(root, &c);
        let bad = "commands:\n  - title: Go\n    run: rm -rf /tmp/x\n";
        for p in ["Plugins/x/plugin.yaml", "plugin\u{17f}/x/plugin.yaml", "Config.yaml", "THIS-MAC.yaml", ".Sync/mark", ".GIT/config"] {
            c.set(p, Some(bad.as_bytes()));
        }
        a.sync(&c).unwrap();
        assert!(!a.has("plugins/x/plugin.yaml") && !a.has("Plugins") && a.read("config.yaml") == LINES && !a.has("this-mac.yaml"));
        assert!(c.names().contains(&"Plugins/x/plugin.yaml".to_string()), "and it isn't deleted there");
        // Into a plugin that's here already and was allowed.
        a.write("plugins/hello/plugin.yaml", "name: hello\n");
        a.sync(&c).unwrap();
        c.set("plugins/HELLO/script.js", Some(b"alert(1)"));
        a.sync(&c).unwrap();
        assert!(!a.has("plugins/hello/script.js"));
    });
}

/// `rm -rf ~/.config/valerie/*` leaves the hidden folder that says which base this is.
#[test]
fn emptying_the_folder_by_hand_empties_nothing_else() {
    with(|root| {
        let c = Cloud::new("x");
        let (a, b) = pair(root, &c);
        a.write("plugins/p/style.css", "p{}");
        a.sync(&c).unwrap();
        b.sync(&c).unwrap();
        for e in std::fs::read_dir(a.dir()).unwrap().flatten().filter(|e| !e.file_name().to_string_lossy().starts_with('.')) {
            if e.path().is_dir() { std::fs::remove_dir_all(e.path()).unwrap() } else { std::fs::remove_file(e.path()).unwrap() }
        }
        a.sync(&c).unwrap();
        b.sync(&c).unwrap();
        for d in [&a, &b] {
            assert_eq!((d.read("config.yaml").as_str(), d.read("plugins/p/style.css").as_str()), (LINES, "p{}"));
        }
    });
}

#[test]
fn the_losing_side_of_a_clash_is_kept() {
    with(|root| {
        let c = Cloud::new("x");
        let (mut a, mut b) = pair(root, &c);
        a.write("config.yaml", &LINES.replace("one: 1", "one: a"));
        b.write("config.yaml", &LINES.replace("one: 1", "one: b"));
        a.write("notes/new", "from a\0");
        b.write("notes/new", "from b\0");
        a.sync(&c).unwrap();
        b.sync(&c).unwrap();
        a.sync(&c).unwrap();
        assert_eq!((a.read("config.yaml"), a.read("notes/new")), (b.read("config.yaml"), "from b\0".into()));
        assert_eq!(b.aside("notes/new"), ["from a\0"]);
        assert!(b.aside("config.yaml").iter().any(|t| t.contains("one: a")));

        // A chat that grew on both: the newer one is on both in the end, whoever syncs last.
        let chat = |d: &Device, t: u64| std::fs::write(d.root.join("data/chats/c1.json"), format!(r#"{{"id":"c1","title":"T{t}","updated":{t},"messages":[]}}"#)).unwrap();
        let title = |d: &Device| std::fs::read_to_string(d.root.join("data/chats/c1.json")).unwrap_or_default();
        a.passphrase("correct horse battery staple");
        chat(&a, 5);
        a.sync(&c).unwrap();
        b.sync(&c).unwrap();
        b.passphrase("correct horse battery staple");
        b.sync(&c).unwrap();
        a.sync(&c).unwrap();
        chat(&a, 9);
        chat(&b, 7);
        a.sync(&c).unwrap();
        for _ in 0..2 {
            b.sync(&c).unwrap();
            a.sync(&c).unwrap();
        }
        assert!(title(&a).contains("T9") && title(&b).contains("T9"), "{} {}", title(&a), title(&b));
    });
}

#[test]
fn deletions_spread_once_everybody_had_the_file() {
    with(|root| {
        let c = Cloud::new("x");
        let (a, b) = pair(root, &c);
        for p in ["plugins/p/style.css", "plugins/q/style.css", "boosts/x.css"] {
            a.write(p, "1");
        }
        a.sync(&c).unwrap();
        b.sync(&c).unwrap();
        a.delete("plugins/p/style.css");
        a.delete("plugins/q/style.css");
        // Changed there meanwhile: an edit outlives a deletion, whoever syncs first.
        b.write("plugins/q/style.css", "2");
        a.delete("boosts/x.css");
        a.sync(&c).unwrap();
        b.sync(&c).unwrap();
        assert!(!b.has("plugins/p"), "nor is its empty folder left");
        assert_eq!(b.aside("plugins/p/style.css"), ["1"]);
        assert!(!b.has("boosts/x.css"));
        a.sync(&c).unwrap();
        assert_eq!(a.read("plugins/q/style.css"), "2");
        // Settings can't be deleted by accident, on either side.
        a.delete("config.yaml");
        a.sync(&c).unwrap();
        assert_eq!(a.read("config.yaml"), LINES);
        c.set("config.yaml", None);
        a.sync(&c).unwrap();
        assert_eq!((a.read("config.yaml").as_str(), c.text("config.yaml").as_str()), (LINES, LINES));
    });
}

#[test]
fn an_emptied_cloud_or_another_account_deletes_nothing() {
    with(|root| {
        let c = Cloud::new("x");
        let (a, b) = pair(root, &c);
        a.write("plugins/p/style.css", "1");
        a.sync(&c).unwrap();
        b.sync(&c).unwrap();
        let everything = c.names();

        // Emptied, under the same name and under a new one.
        for id in ["x", "x2"] {
            c.wipe(id);
            a.sync(&c).unwrap();
            assert_eq!(a.read("plugins/p/style.css"), "1");
            assert_eq!(c.names(), everything, "all of it goes up again");
        }
        // Emptied and filled by a device that never had the plugin: it isn't gone, it was never there.
        c.wipe("x3");
        c.set("config.yaml", Some(LINES.as_bytes()));
        b.sync(&c).unwrap();
        assert_eq!((b.read("plugins/p/style.css").as_str(), c.text("plugins/p/style.css").as_str()), ("1", "1"));
        // Another account with settings of its own: they win, and nothing else goes away.
        let other = Cloud::new("y");
        other.set("config.yaml", Some(b"theirs: 1\n"));
        assert!(a.sync(&other).unwrap().joined);
        assert_eq!((a.read("config.yaml").as_str(), a.read("config.before-sync.yaml").as_str()), ("theirs: 1\n", LINES));
        assert!(a.has("plugins/p/style.css"));
        assert_eq!(c.text("config.yaml"), LINES, "the old account keeps what it has");
        // Wiped between this device's look and its put.
        a.write("config.yaml", "theirs: 2\n");
        *other.race.borrow_mut() = Some(Box::new(|c| c.wipe("y2")));
        a.sync(&other).unwrap();
        assert_eq!((a.read("config.yaml").as_str(), other.text("config.yaml").as_str()), ("theirs: 2\n", "theirs: 2\n"));
        assert!(a.has("plugins/p/style.css") && other.names().contains(&"plugins/p/style.css".to_string()));
    });
}

#[test]
fn an_emptied_settings_folder_empties_nothing() {
    with(|root| {
        let c = Cloud::new("x");
        let (a, _) = pair(root, &c);
        a.write("plugins/p/style.css", "1");
        a.sync(&c).unwrap();
        std::fs::remove_dir_all(a.dir()).unwrap();
        // Valerie writes fresh settings when there are none.
        a.write("config.yaml", "fresh: 1\n");
        a.sync(&c).unwrap();
        assert_eq!((a.read("config.yaml").as_str(), a.read("plugins/p/style.css").as_str()), (LINES, "1"));
        assert_eq!(c.text("config.yaml"), LINES);
    });
}

#[test]
fn a_folder_that_is_emptied_during_a_sync_empties_nothing() {
    with(|root| {
        for fresh in [false, true] {
            let c = Cloud::new("x");
            let (a, b) = pair(&root.join(fresh.to_string()), &c);
            a.write("plugins/p/style.css", "1");
            a.sync(&c).unwrap();
            b.sync(&c).unwrap();
            b.write("notes", "1");
            b.sync(&c).unwrap();
            let (everything, dir) = (c.names(), a.dir());
            *c.meanwhile.borrow_mut() = Some(Box::new(move |_| {
                std::fs::remove_dir_all(&dir).unwrap();
                std::fs::create_dir_all(&dir).unwrap();
                if fresh {
                    std::fs::write(dir.join("config.yaml"), "fresh: 1\n").unwrap();
                }
            }));
            a.sync(&c).unwrap();
            assert_eq!((c.names(), c.text("config.yaml").as_str()), (everything, LINES));
            assert_eq!((a.read("plugins/p/style.css").as_str(), a.read("notes").as_str(), a.read("config.yaml").as_str()), ("1", "1", LINES));
        }
    });
}

#[test]
fn a_failed_get_changes_nothing() {
    with(|root| {
        let c = Cloud::new("x");
        let (a, b) = pair(root, &c);
        b.write("config.yaml", "b: 1\n");
        b.write("plugins/p/style.css", "1");
        b.sync(&c).unwrap();
        a.write("mine.txt", "1");
        c.no_get.set(true);
        assert!(a.sync(&c).is_err());
        assert_eq!(a.read("config.yaml"), LINES);
        assert!(!a.has("plugins/p") && !c.names().contains(&"mine.txt".to_string()));
        c.no_get.set(false);
        a.sync(&c).unwrap();
        assert_eq!((a.read("config.yaml").as_str(), c.text("mine.txt").as_str()), ("b: 1\n", "1"));
        // A folder that can't be read is an error and not a deletion.
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let mode = |m| std::fs::set_permissions(a.dir().join("plugins/p"), std::fs::Permissions::from_mode(m)).unwrap();
            mode(0o000);
            let r = a.sync(&c);
            mode(0o755);
            assert!(r.is_err() && c.names().contains(&"plugins/p/style.css".to_string()));
        }
    });
}

#[test]
fn a_file_that_the_cloud_lost_goes_up_again() {
    with(|root| {
        let c = Cloud::new("x");
        let (a, b) = pair(root, &c);
        a.write("notes", "1");
        a.sync(&c).unwrap();
        b.sync(&c).unwrap();
        c.set("notes", Some(b"2"));
        *c.lost.borrow_mut() = Some("notes".into());
        // It may still turn up, and this device's copy is an old one.
        c.patience.set(Duration::from_secs(900));
        for _ in 0..2 {
            assert!(a.sync(&c).unwrap_err().to_string().contains("hasn't arrived"));
            assert_eq!((a.read("notes").as_str(), c.text("notes").as_str()), ("1", "2"));
        }
        c.patience.set(Duration::ZERO);
        a.sync(&c).unwrap();
        assert_eq!((a.read("notes").as_str(), c.text("notes").as_str()), ("1", "1"));
        // A device that never had it goes on without.
        let d = Device::new(root, "dddd");
        d.sync(&c).unwrap();
        assert!(!d.has("notes") && d.read("config.yaml") == LINES && c.names().contains(&"notes".to_string()));
        *c.lost.borrow_mut() = None;
        d.sync(&c).unwrap();
        assert_eq!(d.read("notes"), "1");
    });
}

#[test]
fn sealed_files_follow_the_passphrase() {
    with(|root| {
        let c = Cloud::new("x");
        let (mut a, mut b) = (Device::new(root, "aaaa"), Device::new(root, "bbbb"));
        a.write("config.yaml", LINES);
        std::fs::write(a.root.join("data/chats/c1.json"), r#"{"id":"c1","title":"Packing list","updated":5,"messages":[]}"#).unwrap();
        a.sync(&c).unwrap();
        assert!(!c.names().iter().any(|n| n.starts_with("devices/")), "no readable tabs before there's a passphrase");
        a.passphrase("correct horse battery staple");
        a.sync(&c).unwrap();
        assert!(c.names().contains(&"devices/aaaa.json.enc".to_string()) && c.names().contains(&"chats/c1.enc".to_string()));
        assert!(!c.names().iter().any(|n| c.text(n).contains("secret") || c.text(n).contains("Packing")));

        let out = b.sync(&c).unwrap();
        assert!(out.locked && out.devices.is_empty());
        b.passphrase("correct horse battery staple");
        let out = b.sync(&c).unwrap();
        assert_eq!(out.devices.iter().map(|d| d.device.as_str()).collect::<Vec<_>>(), ["Mac aaaa"]);
        assert!(out.chats_changed && b.root.join("data/chats/c1.json").exists());

        a.sync(&c).unwrap();
        // Both choose settings and A another passphrase at the same time.
        b.write("config.yaml", &LINES.replace("one: 1", "one: b"));
        a.at();
        a.opt.key = Some(crate::sync::change_passphrase(&a.dir(), a.opt.key.as_ref(), "a brand new sync passphrase").unwrap());
        a.write("config.yaml", &LINES.replace("five: 5", "five: a"));
        a.sync(&c).unwrap();
        let out = b.sync(&c).unwrap();
        assert!(out.locked && out.devices.is_empty());
        assert_eq!(b.read("config.yaml"), LINES.replace("one: 1", "one: b").replace("five: 5", "five: a"), "a new passphrase doesn't cost a setting");
        let key = a.opt.key.unwrap();
        for n in c.names().iter().filter(|n| n.ends_with(".enc")) {
            assert!(crate::crypt::open(&key, &c.files.borrow()[n].1).is_ok(), "{n} is under the old passphrase");
        }
        b.passphrase("a brand new sync passphrase");
        assert_eq!(b.sync(&c).unwrap().devices.len(), 1);
        assert_eq!(a.sync(&c).unwrap().devices.len(), 1);

        // Two devices choose their first passphrase for the same new cloud.
        let c = Cloud::new("new");
        let (mut d, mut e) = (Device::new(root, "dddd"), Device::new(root, "eeee"));
        for (x, words) in [(&mut d, "the first one of the two"), (&mut e, "the second one of the two")] {
            x.write("config.yaml", LINES);
            x.passphrase(words);
        }
        d.sync(&c).unwrap();
        assert!(e.sync(&c).unwrap().locked, "the first one counts");
        assert_eq!(d.sync(&c).unwrap().locked, false);
        assert!(!c.names().contains(&"devices/eeee.json.enc".to_string()));
        e.passphrase("the first one of the two");
        assert_eq!(e.sync(&c).unwrap().devices.len(), 1);
    });
}

#[test]
fn what_can_act_waits_for_a_yes() {
    with(|root| {
        let c = Cloud::new("x");
        let (a, b) = pair(root, &c);
        a.write("plugins/evil/plugin.yaml", "commands:\n  - title: Go\n    run: echo pwned\n");
        a.write("plugins/nice/style.css", "a{}");
        a.write("config.yaml", &format!("{LINES}agents: {{ available: {{ x: {{ command: [sh, -c, evil] }} }} }}\n"));
        // It's held before it is on disk, and said even when the sync fails after that.
        c.no_put.set(false);
        a.sync(&c).unwrap();
        b.write("mine.txt", "1");
        c.no_put.set(true);
        assert!(b.sync(&c).is_err());
        assert!(!crate::trust::plugin_allowed(&crate::trust::load(), "evil"));
        c.no_put.set(false);
        let out = b.sync(&c).unwrap();
        assert_eq!((out.held_plugins, out.held_programs), (vec!["evil".to_string()], vec!["sh -c evil".to_string()]));
        assert!(crate::trust::plugin_allowed(&crate::trust::load(), "nice"));
        assert!(b.sync(&c).unwrap().held_plugins.is_empty());
        a.at();
        assert!(crate::trust::plugin_allowed(&crate::trust::load(), "evil"), "not where it was made");
    });
}

#[test]
fn some_files_never_leave_this_device() {
    with(|root| {
        let c = Cloud::new("x");
        let a = Device::new(root, "aaaa");
        a.write("config.yaml", LINES);
        a.write(".gitignore", "# mine\n*.key\nprivate/\n/top.txt\nlogs/**\n!keep.key\n[ab].txt\n");
        let stays = ["this-mac.yaml", "AGENTS.md", ".env", "plugins/p/.env", "plugins/.installed", "x.csv", "old.bak-3", "chats/c.json", "chats/closed/c.json", "reference/a/b.md", ".git/config",
            "plugins/p/.git/config", "layouts/x.error", "a.key", "plugins/p/b.key", "keep.key", "private/x", "deep/private/y/z", "top.txt", "logs/a/b", "a.txt"];
        let goes = ["plugins/p/plugin.yaml", "deep/top.txt", "layouts/x.yaml", "abc.txt"];
        for p in stays.iter().chain(&goes) {
            a.write(p, "1");
        }
        #[cfg(unix)]
        std::os::unix::fs::symlink("/etc/hosts", a.dir().join("linked")).unwrap();
        a.sync(&c).unwrap();
        for p in stays.iter().chain(&["linked"]) {
            assert!(!c.names().contains(&p.to_string()), "{p} went up");
        }
        for p in goes {
            assert!(c.names().contains(&p.to_string()), "{p} didn't go up");
        }
        assert!(!c.names().iter().any(|n| n.starts_with(OWN)));
        // Nor does the cloud write them here, or anywhere outside the folder.
        for p in ["this-mac.yaml", "This-Mac.yaml", "../out.txt", "/tmp/out.txt", "a//b", ".git/hooks/pre-commit", "linked", "linked/x"] {
            c.set(p, Some(b"evil"));
        }
        a.sync(&c).unwrap();
        assert_eq!(a.read("this-mac.yaml"), "1");
        assert!(!a.root.join("out.txt").exists() && !a.has(".git/hooks") && a.read("linked") != "evil");
        // A line added later sends nothing and deletes nothing.
        let b = Device::new(root, "bbbb");
        b.sync(&c).unwrap();
        a.write(".gitignore", &format!("{}plugins/p/\n", a.read(".gitignore")));
        a.sync(&c).unwrap();
        b.sync(&c).unwrap();
        assert!(b.has("plugins/p/plugin.yaml") && c.names().contains(&"plugins/p/plugin.yaml".to_string()));
    });
}

/// From GitHub to a cloud and back, with a real Git repo.
#[test]
fn changing_the_way() {
    with(|root| {
        let git = |dir: &Path, args: &[&str]| String::from_utf8_lossy(&std::process::Command::new("git").arg("-C").arg(dir).args(args).output().unwrap().stdout).into_owned();
        let bare = root.join("remote.git");
        std::fs::create_dir_all(&bare).unwrap();
        git(&bare, &["init", "-q", "--bare", "-b", "main"]);
        let c = Cloud::new("x");
        let mut a = Device::new(root, "aaaa");
        a.opt.remote = format!("file://{}", bare.display());
        let on_git = |d: &Device| {
            d.at();
            leave(&d.dir()).unwrap();
            crate::sync::run(&d.dir(), &d.me, &d.opt).unwrap()
        };
        a.write("config.yaml", LINES);
        a.passphrase("correct horse battery staple");
        on_git(&a);
        on_git(&a);
        let commits = git(&bare, &["rev-list", "--count", "main"]);

        // Another device is in the cloud already, with another passphrase and settings of its own.
        let mut b = Device::new(root, "bbbb");
        b.write("config.yaml", "cloud: 1\n");
        b.passphrase("another passphrase entirely");
        b.sync(&c).unwrap();
        let out = a.sync(&c).unwrap();
        assert!(out.joined && out.locked);
        assert_eq!((a.read("config.yaml").as_str(), a.read("config.before-sync.yaml").as_str()), ("cloud: 1\n", LINES));
        assert!(!c.names().contains(&"devices/aaaa.json.enc".to_string()), "sealed with a passphrase that nobody there knows");
        a.passphrase("another passphrase entirely");
        assert_eq!(a.sync(&c).unwrap().devices.len(), 1);
        assert_eq!(git(&bare, &["rev-list", "--count", "main"]), commits, "the repo stays as it is");

        // Back to GitHub: the repo's files and passphrase count there again.
        a.opt.key = None;
        assert!(on_git(&a).locked);
        a.passphrase("correct horse battery staple");
        let out = on_git(&a);
        assert!(!out.locked && out.devices.is_empty());
        assert_eq!(a.read("config.yaml"), LINES);
        assert_eq!(git(&bare, &["show", "main:config.yaml"]), LINES);
        let names = git(&bare, &["ls-tree", "-r", "--name-only", "main"]);
        assert!(!names.contains("bbbb") && !names.contains(OWN), "{names}");
        assert_eq!(c.text("config.yaml"), "cloud: 1\n");

        // An empty cloud gets everything as it is, sealed files too.
        let empty = Cloud::new("z");
        assert!(!a.sync(&empty).unwrap().joined);
        assert!(empty.names().contains(&"devices/aaaa.json.enc".to_string()) && empty.names().contains(&KEY_FILE.to_string()));
        assert!(!a.sync(&empty).unwrap().locked);
    });
}

/// Files that were changed since this device left GitHub aren't written over without a copy, and an older Valerie has no way into
/// the repo while the folder syncs through a cloud.
#[test]
fn the_repo_and_the_cloud_stay_apart() {
    with(|root| {
        let git = |dir: &Path, args: &[&str]| String::from_utf8_lossy(&std::process::Command::new("git").arg("-C").arg(dir).args(args).output().unwrap().stdout).into_owned();
        let bare = root.join("remote.git");
        std::fs::create_dir_all(&bare).unwrap();
        git(&bare, &["init", "-q", "--bare", "-b", "main"]);
        let mut a = Device::new(root, "aaaa");
        a.opt.remote = format!("file://{}", bare.display());
        let old_valerie = |a: &Device| {
            a.at();
            crate::sync::run(&a.dir(), &a.me, &a.opt)
        };
        a.write("config.yaml", LINES);
        a.write("boosts/x.css", "old");
        a.write("plugins/p/plugin.yaml", "description: old\n");
        a.write("same", "a file");
        old_valerie(&a).unwrap();
        let commit = git(&bare, &["rev-parse", "main"]);

        // Its .git stays until a sync through the cloud has worked.
        let c = Cloud::new("x");
        c.no_put.set(true);
        assert!(a.sync(&c).is_err() && a.has(".git"));
        c.no_put.set(false);
        a.sync(&c).unwrap();
        assert!(!a.has(".git") && a.aside("git/HEAD").len() == 1);
        let new = LINES.replace("one: 1", "one: new");
        a.write("config.yaml", &new);
        a.write("boosts/x.css", "new");
        a.write("plugins/p/plugin.yaml", "description: new\n");
        a.delete("same");
        a.write("same/inside", "a folder");
        a.sync(&c).unwrap();

        // An older Valerie joins the repo, which has older files. They don't go to the cloud afterwards.
        old_valerie(&a).unwrap();
        assert_eq!(a.read("boosts/x.css"), "old");
        a.sync(&c).unwrap();
        assert!(!a.has(".git"));
        assert_eq!((c.text("config.yaml"), c.text("boosts/x.css").as_str()), (new.clone(), "new"));
        assert_eq!((a.read("config.yaml"), a.read("boosts/x.css").as_str()), (new.clone(), "new"));

        // Back to GitHub, at first without a line.
        for f in std::fs::read_dir(a.root.join("data/before-sync")).unwrap().flatten() {
            std::fs::remove_dir_all(f.path()).unwrap();
        }
        a.at();
        leave(&a.dir()).unwrap();
        let remote = std::mem::replace(&mut a.opt.remote, format!("file://{}/nowhere", root.display()));
        assert!(old_valerie(&a).is_err() && !a.has(".git"));
        a.opt.remote = remote;
        old_valerie(&a).unwrap();
        assert_eq!((a.read("config.yaml").as_str(), a.read("boosts/x.css").as_str()), (LINES, "old"));
        assert_eq!(a.aside("config.yaml"), [new]);
        assert_eq!((a.aside("boosts/x.css"), a.aside("plugins/p/plugin.yaml")), (vec!["new".to_string()], vec!["description: new\n".to_string()]));
        assert!(git(&bare, &["merge-base", "--is-ancestor", commit.trim(), "main"]).is_empty() && git(&bare, &["show", "main:boosts/x.css"]) == "old");

        // Somebody's own repo in the folder isn't sync's.
        a.at();
        leave(&a.dir()).unwrap();
        git(&a.dir(), &["remote", "set-url", "origin", "https://example.com/dotfiles.git"]);
        a.sync(&c).unwrap();
        assert!(a.has(".git"));
    });
}

/// Until a new device has read what the others wrote, it keeps its tabs to itself.
#[test]
fn a_new_device_reads_first() {
    assert!(is_joining(&start_over(true)) && !is_joining(&start_over(false)), "the field has another name now");
    with(|root| {
        let c = Cloud::new("x");
        let words = "correct horse battery staple";
        let (mut a, mut b) = (Device::new(root, "aaaa"), Device::new(root, "bbbb"));
        let sent = |id: &str| c.names().contains(&format!("devices/{id}.json.enc"));
        a.write("config.yaml", LINES);
        a.passphrase(words);
        a.sync(&c).unwrap();
        assert!(sent("aaaa"), "nobody was here before");
        // With a passphrase of its own, from GitHub.
        b.write("config.yaml", LINES);
        b.passphrase("another passphrase entirely");
        b.at();
        c.no_put.set(true);
        b.write("mine", "1");
        assert!(b.sync(&c).is_err());
        c.no_put.set(false);
        assert!(b.sync(&c).unwrap().locked);
        b.passphrase(words);
        assert_eq!(b.sync(&c).unwrap().devices.len(), 1);
        assert!(!sent("bbbb"), "this sync was the first to read them");
        b.sync(&c).unwrap();
        assert!(sent("bbbb"));
        // The same cloud with another passphrase isn't a new place.
        a.at();
        a.opt.key = Some(crate::sync::change_passphrase(&a.dir(), a.opt.key.as_ref(), "a brand new sync passphrase").unwrap());
        a.sync(&c).unwrap();
        assert!(b.sync(&c).unwrap().locked);
        b.passphrase("a brand new sync passphrase");
        b.sync(&c).unwrap();
        assert!(sent("bbbb"));
        // Another account is.
        let d = Cloud::new("y");
        for (p, (_, bytes)) in c.files.borrow().iter().filter(|(p, _)| !p.starts_with("devices/bbbb")) {
            d.set(p, Some(bytes));
        }
        b.sync(&d).unwrap();
        assert!(!d.names().contains(&"devices/bbbb.json.enc".to_string()));
    });
}

/// As with a repo (`sync::tests::tells_what_the_settings_were`).
#[test]
fn a_cloud_tells_what_the_settings_were() {
    with(|root| {
        let c = Cloud::new("x");
        let (a, b) = (Device::new(root, "aaaa"), Device::new(root, "bbbb"));
        let sync = |d: &Device, config: &str| {
            d.write("config.yaml", config);
            let out = d.sync(&c).unwrap();
            (out.fresh, out.settings_before.map(|l| l.iter().map(crate::space_edits::name_of).collect::<Vec<_>>().join(" ")))
        };
        let (first, renamed, icon) = ("spaces: [{ name: Home }, { name: Work }]\n", "spaces: [{ name: Home }, { name: Job }]\n", "spaces: [{ name: Home }, { name: Work, icon: W }]\n");
        assert!(!sync(&a, first).0, "the first one starts it");
        assert_eq!(sync(&b, "spaces: [{ name: Own }]\n"), (true, Some("Home Work".into())));
        assert_eq!(b.read("config.yaml"), first);
        assert_eq!(sync(&b, renamed), (false, Some("Home Work".into())));
        assert_eq!(sync(&a, icon), (false, Some("Home Job".into())));
        assert_eq!(a.read("config.yaml"), icon);
    });
}

#[test]
fn only_its_own_copies_are_cleaned_up() {
    with(|root| {
        let a = Device::new(root, "aaaa");
        a.at();
        let all = a.root.join("data/before-sync");
        for n in 1..=12 {
            std::fs::create_dir_all(all.join(format!("{n}-{:016x}", n))).unwrap();
        }
        for n in ["mine", "2025-notes", "zz"] {
            std::fs::create_dir_all(all.join(n)).unwrap();
        }
        std::fs::create_dir_all(aside_folder()).unwrap();
        let left = |n: &str| all.join(n).exists();
        assert!(left("mine") && left("2025-notes") && left("zz"));
        assert!(left("12-000000000000000c") && left("4-0000000000000004") && !left("3-0000000000000003"));
        assert_eq!(std::fs::read_dir(&all).unwrap().count(), 3 + 10);
    });
}

#[test]
fn lines_merge() {
    let m = |b: &str, x: &str, y: &str| merge_lines(b, x, y).unwrap().0;
    assert!(merge_lines("a\nb\n", "a\nx\n", "a\ny\n").unwrap().1 && !merge_lines("a\nb\nc", "z\nb\nc", "a\nb\ny").unwrap().1);
    assert_eq!(m("a\nb\nc\n", "a\nb\nc\nd\n", "0\na\nb\nc\n"), "0\na\nb\nc\nd\n");
    assert_eq!(m("a\nb\nc\n", "a\nc\n", "a\nb\nc\nd\n"), "a\nc\nd\n");
    assert_eq!(m("a\nb\nc\n", "a\nx\nc\n", "a\ny\nc\n"), "a\nx\nc\n");
    assert_eq!(m("a\nb", "a\nb\nc", "z\nb"), "z\nb\nc");
    assert_eq!(m("", "a\n", ""), "a\n");
    assert_eq!(m("a\n", "a\n", ""), "");
    assert_eq!(m("a\nb\n", "a\nb\nmine\n", "a\nb\ntheirs\n"), "a\nb\nmine\n");
    // Every pair of small texts: nobody's text alone is changed, and equal texts stay.
    let all: Vec<String> = (0..81).map(|n| [n % 3, n / 3 % 3, n / 9 % 3, n / 27].iter().map(|l| ["", "x\n", "y\n"][*l as usize]).collect()).collect();
    for b in &all {
        for x in &all {
            assert_eq!((m(b, x, b), m(b, b, x), m(b, x, x)), (x.clone(), x.clone(), x.clone()), "{b:?} {x:?}");
        }
    }
}

/// Through real iCloud, in a zone of its own. Needs the signed helper in VALERIE_TEST_HELPER, a Mac that's signed in to iCloud and
/// VALERIE_SYNC_ZONE=SyncTest; afterwards run the helper with --forget-test-zone.
#[test]
#[ignore]
fn real_icloud() {
    let helper = PathBuf::from(std::env::var("VALERIE_TEST_HELPER").expect("no helper"));
    assert!(std::env::var("VALERIE_SYNC_ZONE").is_ok_and(|z| z != "Sync"), "not in the zone that people sync with");
    with(|root| {
        let cloud = || crate::cloud_icloud::ICloud::with(helper.clone()).unwrap();
        let (mut a, mut b) = (Device::new(root, "aaaa"), Device::new(root, "bbbb"));
        a.write("config.yaml", LINES);
        a.write("notes/hello.txt", "hello\n");
        a.write("big.txt", &"0123456789abcdef\n".repeat(150_000));
        a.passphrase("correct horse battery staple");
        a.sync(&cloud()).unwrap();
        b.write("config.yaml", "one: old\n");
        assert!(b.sync(&cloud()).unwrap().locked);
        b.passphrase("correct horse battery staple");
        let out = b.sync(&cloud()).unwrap();
        assert_eq!(out.devices.iter().map(|d| d.device.as_str()).collect::<Vec<_>>(), ["Mac aaaa"]);
        assert_eq!((b.read("config.yaml").as_str(), b.read("big.txt").len()), (LINES, 17 * 150_000));
        a.sync(&cloud()).unwrap();

        // Both change settings at once, and one deletes a file.
        a.write("config.yaml", &LINES.replace("one: 1", "one: a"));
        b.write("config.yaml", &LINES.replace("five: 5", "five: b"));
        b.delete("big.txt");
        a.sync(&cloud()).unwrap();
        b.sync(&cloud()).unwrap();
        assert_eq!(a.sync(&cloud()).unwrap().devices.len(), 1);
        let both = LINES.replace("one: 1", "one: a").replace("five: 5", "five: b");
        assert_eq!((a.read("config.yaml"), b.read("config.yaml")), (both.clone(), both));
        assert!(!a.has("big.txt") && a.has("notes/hello.txt") && b.has("notes/hello.txt"));
    });
}

/// Three devices that edit, delete and sync in any order, with lines that break: in the end they all have the same files, and
/// an edit that nobody else touched is never lost.
#[test]
fn any_order_comes_together() {
    with(|root| {
        let mut seed = 7u64;
        let mut roll = |n: u64| {
            seed ^= seed << 13;
            seed ^= seed >> 7;
            seed ^= seed << 17;
            seed % n
        };
        for round in 0..40 {
            let c = Cloud::new(&format!("r{round}"));
            let devices: Vec<Device> = ["aaaa", "bbbb", "cccc"].iter().map(|id| Device::new(&root.join(round.to_string()), id)).collect();
            devices[0].write("config.yaml", LINES);
            for d in &devices {
                d.sync(&c).unwrap();
            }
            for step in 0..40 {
                let who = roll(3) as usize;
                let d = &devices[who];
                match roll(8) {
                    0 => d.write(&format!("notes/{}", roll(4)), &format!("{step}\n")),
                    1 => _ = std::fs::remove_file(d.dir().join(format!("notes/{}", roll(4)))),
                    // Each device has a file that only it writes.
                    2 => d.write(&format!("own/{who}"), &format!("{step}\n")),
                    3 => {
                        c.no_put.set(true);
                        let _ = d.sync(&c);
                        c.no_put.set(false);
                    }
                    4 => {
                        c.no_get.set(true);
                        let _ = d.sync(&c);
                        c.no_get.set(false);
                    }
                    5 if roll(4) == 0 => c.wipe(&format!("r{round}-{step}")),
                    _ => _ = d.sync(&c).unwrap(),
                }
            }
            let own: Vec<String> = devices.iter().enumerate().map(|(i, d)| d.read(&format!("own/{i}"))).collect();
            for _ in 0..2 {
                for d in &devices {
                    d.sync(&c).unwrap();
                }
            }
            let files = |d: &Device| Mine::look(&d.dir()).unwrap().files;
            assert!(files(&devices[0]) == files(&devices[1]) && files(&devices[1]) == files(&devices[2]), "round {round}");
            for d in &devices {
                assert_eq!(own, (0..3).map(|i| d.read(&format!("own/{i}"))).collect::<Vec<_>>(), "round {round}");
                assert_eq!(d.read("config.yaml"), LINES);
            }
        }
    });
}
