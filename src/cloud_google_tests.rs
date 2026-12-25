//! A pretend Google Drive with the behaviour that sync relies on: IDs given out ahead, 409 for a used one (deleted files
//! too), lists in pages that may lag behind, and Google's ways to say no.
use super::*;
use crate::google::{Client, SignIn, Site};
use serde_json::{json, Value};
use std::io::{Read, Write};
use std::sync::Arc;

struct Item {
    name: String,
    bytes: Vec<u8>,
    made: u64,
}

type Hook = Box<dyn FnOnce() + Send>;

#[derive(Default)]
struct State {
    files: BTreeMap<String, Item>,
    used: HashSet<String>,
    /// IDs that lists don't show yet.
    hidden: HashSet<String>,
    lag: bool,
    clock: u64,
    given: u64,
    page: usize,
    /// Answers to give instead, for calls whose "METHOD path" holds the text: how many times, the code and the body.
    instead: Vec<(&'static str, u32, u16, String)>,
    /// Does the work for an index, then answers with this instead (0 = hangs up).
    lose: Vec<u16>,
    /// Runs right before an index is created.
    before_index: Vec<Hook>,
    access: String,
    revoked: bool,
    sessions: BTreeMap<String, (String, String)>,
    seen: Vec<String>,
}

#[derive(Clone)]
struct Fake {
    at: String,
    tag: String,
    state: Arc<Mutex<State>>,
    _open: Option<Arc<Open>>,
}

/// Closes a fake server when its test ends: `projects::servers` looks at a few open ports only, so leftovers would hide its own test's.
struct Open(std::net::SocketAddr, Arc<std::sync::atomic::AtomicBool>);

impl Drop for Open {
    fn drop(&mut self) {
        self.1.store(true, std::sync::atomic::Ordering::SeqCst);
        let _ = std::net::TcpStream::connect(self.0);
    }
}

/// Hands every connection to what `serve` makes of the address, until the `Open` is dropped.
fn listen<F: FnMut(std::net::TcpStream) + Send + 'static>(serve: impl FnOnce(&str) -> F) -> (String, Open) {
    let door = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
    let (to, closed) = (door.local_addr().unwrap(), Arc::new(std::sync::atomic::AtomicBool::new(false)));
    let (at, done) = (format!("http://{to}"), closed.clone());
    let mut serve = serve(&at);
    std::thread::spawn(move || {
        for s in door.incoming().flatten() {
            if done.load(std::sync::atomic::Ordering::SeqCst) {
                break;
            }
            serve(s);
        }
    });
    (at, Open(to, closed))
}

fn no(code: u16, reason: &str) -> (u16, String, Vec<u8>) {
    (code, String::new(), json!({ "error": { "code": code, "errors": [{ "reason": reason }] } }).to_string().into_bytes())
}

fn date(t: u64) -> String {
    let (d, time) = crate::log::stamp(t);
    let m = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"][d[5..7].parse::<usize>().unwrap() - 1];
    format!("Thu, {} {m} {} {time} GMT", &d[8..10], &d[..4])
}

impl Fake {
    fn new() -> Fake {
        let mut fake = Fake {
            at: String::new(),
            tag: crate::crypt::hex(&crate::crypt::random::<6>()),
            state: Arc::new(Mutex::new(State { clock: 1_800_000_000, page: 1000, access: "a0".into(), ..Default::default() })),
            _open: None,
        };
        let (at, open) = listen(|at| {
            let me = Fake { at: at.into(), ..fake.clone() };
            move |s| {
                let me = me.clone();
                std::thread::spawn(move || me.serve(s));
            }
        });
        (fake.at, fake._open) = (at, Some(Arc::new(open)));
        fake
    }

    fn lock(&self) -> std::sync::MutexGuard<'_, State> {
        self.state.lock().unwrap_or_else(|e| e.into_inner())
    }

    fn serve(&self, mut s: std::net::TcpStream) {
        let (mut got, mut buf) = (Vec::new(), vec![0u8; 65536]);
        let head = loop {
            let n = s.read(&mut buf).unwrap_or(0);
            got.extend_from_slice(&buf[..n]);
            if let Some(i) = got.windows(4).position(|w| w == b"\r\n\r\n") {
                break i;
            }
            if n == 0 {
                return;
            }
        };
        let text = String::from_utf8_lossy(&got[..head]).into_owned();
        let header = |k: &str| text.lines().find_map(|l| l.split_once(": ").filter(|(n, _)| n.eq_ignore_ascii_case(k)).map(|(_, v)| v.to_string())).unwrap_or_default();
        let length: usize = header("content-length").parse().unwrap_or(0);
        let mut body = got.split_off(head + 4);
        while body.len() < length {
            let n = s.read(&mut buf).unwrap_or(0);
            if n == 0 {
                return;
            }
            body.extend_from_slice(&buf[..n]);
        }
        let first = text.lines().next().unwrap_or_default().to_string();
        let call = first.rsplit_once(' ').map(|(c, _)| c.to_string()).unwrap_or_default();
        self.lock().seen.push(call.clone());
        let is_index = body.windows(7).take(2000).any(|w| w == b"\"index-");
        if call.contains("/upload/") && is_index {
            let hook = self.lock().before_index.pop();
            if let Some(h) = hook {
                h();
            }
        }
        let (code, location, out) = self.answer(&call, &header("authorization"), &body);
        let mut st = self.lock();
        let clock = date(st.clock);
        let lost = if is_index { st.lose.pop() } else { None };
        if lost == Some(0) {
            return;
        }
        let code = lost.unwrap_or(code);
        drop(st);
        let location = if location.is_empty() { location } else { format!("Location: {location}\r\n") };
        let _ = write!(s, "HTTP/1.1 {code} X\r\nDate: {clock}\r\n{location}Content-Length: {}\r\nConnection: close\r\n\r\n", out.len());
        let _ = s.write_all(&out);
    }

    fn answer(&self, call: &str, auth: &str, body: &[u8]) -> (u16, String, Vec<u8>) {
        let mut st = self.lock();
        if let Some(i) = st.instead.iter().position(|(w, n, ..)| *n > 0 && call.contains(w)) {
            st.instead[i].1 -= 1;
            return (st.instead[i].2, String::new(), st.instead[i].3.clone().into_bytes());
        }
        let ok = |v: Value| (200, String::new(), v.to_string().into_bytes());
        let (method, rest) = call.split_once(' ').unwrap();
        let u = url::Url::parse(&format!("http://x{rest}")).unwrap();
        let q: BTreeMap<String, String> = u.query_pairs().into_owned().collect();
        let of = |k: &str| q.get(k).cloned().unwrap_or_default();
        if u.path() == "/token" {
            let f: BTreeMap<String, String> = url::form_urlencoded::parse(body).into_owned().collect();
            assert_eq!((f["client_id"].as_str(), f["client_secret"].as_str()), ("id1", "s1"));
            if st.revoked {
                return (400, String::new(), json!({ "error": "invalid_grant" }).to_string().into_bytes());
            }
            return ok(json!({ "access_token": st.access, "expires_in": 3599 }));
        }
        if auth != format!("Bearer {}", st.access) {
            return no(401, "authError");
        }
        let make = |st: &mut State, about: &Value, bytes: Vec<u8>| -> (u16, String, Vec<u8>) {
            assert_eq!(about["parents"], json!(["appDataFolder"]));
            let id = about["id"].as_str().unwrap().to_string();
            if !st.used.insert(id.clone()) {
                return no(409, "fileIdInUse");
            }
            if st.lag {
                st.hidden.insert(id.clone());
            }
            let made = st.clock;
            st.files.insert(id, Item { name: about["name"].as_str().unwrap().into(), bytes, made });
            (200, String::new(), b"{}".to_vec())
        };
        match (method, u.path()) {
            ("GET", "/drive/v3/files/generateIds") => {
                assert_eq!(of("space"), "appDataFolder");
                let n: u64 = of("count").parse().unwrap();
                let from = st.given;
                st.given += n;
                ok(json!({ "ids": (from..from + n).map(|i| format!("{}{i:06}", self.tag)).collect::<Vec<_>>() }))
            }
            ("GET", "/drive/v3/files") => {
                assert_eq!(of("spaces"), "appDataFolder");
                let want = of("q").strip_prefix("name contains '").map(|x| x.trim_end_matches('\'').to_string()).unwrap_or_default();
                let all: Vec<Value> = st.files.iter().filter(|(i, f)| f.name.starts_with(&want) && !st.hidden.contains(*i)).map(|(i, f)| {
                    let (d, t) = crate::log::stamp(f.made);
                    json!({ "id": i, "name": f.name, "createdTime": format!("{d}T{t}.000Z") })
                }).collect();
                let from: usize = of("pageToken").parse().unwrap_or(0);
                let to = (from + st.page).min(all.len());
                let mut r = json!({ "files": all[from..to] });
                if to < all.len() {
                    r["nextPageToken"] = json!(to.to_string());
                }
                ok(r)
            }
            ("GET", p) => match st.files.get(p.trim_start_matches("/drive/v3/files/")) {
                Some(f) if of("alt") == "media" => (200, String::new(), f.bytes.clone()),
                Some(_) => ok(json!({})),
                None => no(404, "notFound"),
            },
            ("DELETE", p) => match st.files.remove(p.trim_start_matches("/drive/v3/files/")) {
                Some(_) => (204, String::new(), vec![]),
                None => no(404, "notFound"),
            },
            ("POST", "/upload/drive/v3/files") if of("uploadType") == "resumable" => {
                let about: Value = serde_json::from_slice(body).unwrap();
                let id = about["id"].as_str().unwrap().to_string();
                if st.used.contains(&id) {
                    return no(409, "fileIdInUse");
                }
                let key = format!("s{}", st.seen.len());
                st.sessions.insert(key.clone(), (id, about["name"].as_str().unwrap().into()));
                (200, format!("{}/upload/drive/v3/files?upload_id={key}", self.at), vec![])
            }
            ("PUT", "/upload/drive/v3/files") => {
                let (id, name) = st.sessions.remove(&of("upload_id")).unwrap();
                make(&mut st, &json!({ "id": id, "name": name, "parents": ["appDataFolder"] }), body.to_vec())
            }
            ("POST", "/upload/drive/v3/files") => {
                // The two parts of a multipart body, by its own first line.
                let end = body.windows(2).position(|w| w == b"\r\n").unwrap();
                let edge = body[..end].to_vec();
                let cut: Vec<usize> = (0..=body.len() - edge.len()).filter(|i| body[*i..].starts_with(&edge)).collect();
                let part = |a: usize, b: usize| {
                    let p = &body[a + edge.len() + 2..b - 2];
                    let at = p.windows(4).position(|w| w == b"\r\n\r\n").unwrap() + 4;
                    p[at..].to_vec()
                };
                let about: Value = serde_json::from_slice(&part(cut[0], cut[1])).unwrap();
                make(&mut st, &about, part(cut[1], cut[2]))
            }
            other => panic!("not Drive: {other:?}"),
        }
    }

    fn site(&self) -> Site {
        Site { auth: format!("{}/auth", self.at), token: format!("{}/token", self.at), api: self.at.clone() }
    }

    fn drive(&self) -> Drive {
        let s: SignIn = serde_json::from_value(json!({ "refresh": self.tag, "client": "id1" })).unwrap();
        Drive::new(self.site(), Client { id: "id1".into(), secret: "s1".into() }, &s, Duration::from_millis(1)).unwrap()
    }

    fn store(&self) -> GoogleStore {
        GoogleStore::new(self.drive())
    }

    fn names(&self, start: &str) -> usize {
        self.lock().files.values().filter(|f| f.name.starts_with(start)).count()
    }
}

fn files(list: &[(&str, &str)]) -> Changes {
    list.iter().map(|(p, b)| (p.to_string(), (*b != "-").then(|| b.as_bytes().to_vec()))).collect()
}

fn put(s: &GoogleStore, list: &[(&str, &str)]) -> Put {
    s.list().unwrap();
    s.put(&files(list), "m").unwrap()
}

fn done(p: Put) -> Listing {
    match p {
        Put::Done(l) => l,
        Put::Moved => panic!("moved"),
    }
}

/// Everything in the cloud as another device reads it.
fn all(fake: &Fake) -> BTreeMap<String, String> {
    let s = fake.store();
    let l = s.list().unwrap();
    let got = s.get(&l.keys().cloned().collect::<Vec<_>>()).unwrap();
    assert_eq!(got.len(), l.len());
    got.into_iter().map(|(p, (v, b))| { assert_eq!(l[&p], v); (p, String::from_utf8(b).unwrap()) }).collect()
}

fn is(e: anyhow::Error, p: Problem) {
    assert_eq!(e.downcast_ref::<Problem>(), Some(&p), "{e:#}");
}

#[test]
fn writes_reads_changes_and_deletes() {
    let f = Fake::new();
    let a = f.store();
    assert!(a.list().unwrap().is_empty());
    let place = a.place().unwrap();
    let l = done(put(&a, &[("config.yaml", "one"), ("devices/a.json.enc", "\r\n--x\0\n\n")]));
    assert_eq!(l["config.yaml"], sha256(b"one"));
    assert_eq!((a.list().unwrap(), a.place().unwrap()), (l, place.clone()), "the place that an empty Drive named is the one it got");
    assert_eq!(f.store().place().unwrap(), place);
    assert_eq!(all(&f)["devices/a.json.enc"], "\r\n--x\0\n\n");
    let l = done(put(&a, &[("config.yaml", "two"), ("devices/a.json.enc", "-"), ("never there", "-")]));
    assert_eq!(l.len(), 1);
    assert_eq!(all(&f), BTreeMap::from([("config.yaml".into(), "two".into())]));
    let calls = f.lock().seen.len();
    done(put(&a, &[("config.yaml", "two")]));
    assert!(!f.lock().seen[calls..].iter().any(|c| c.starts_with("POST")), "the same bytes aren't sent again");
    assert!(a.get(&["not there".into()]).unwrap().is_empty());
}

#[test]
fn whoever_comes_second_writes_nothing() {
    let f = Fake::new();
    let (a, b) = (f.store(), f.store());
    done(put(&a, &[("x", "1")]));
    b.list().unwrap();
    done(put(&a, &[("y", "2")]));
    assert_eq!(b.put(&files(&[("z", "3")]), "m").unwrap(), Put::Moved, "even another file: its answer would name y");
    // Another device's index lands right before this one's.
    b.list().unwrap();
    let g = f.clone();
    f.lock().before_index.push(Box::new(move || { done(put(&g.store(), &[("x", "other")])); }));
    let before = f.names("file");
    assert_eq!(b.put(&files(&[("x", "mine")]), "m").unwrap(), Put::Moved);
    assert_eq!(all(&f)["x"], "other");
    assert_eq!(f.names("file"), before + 1, "what the loser sent is gone again");
    done(put(&b, &[("x", "mine")]));
    assert_eq!(all(&f), BTreeMap::from([("x".into(), "mine".into()), ("y".into(), "2".into())]));
}

#[test]
fn two_devices_begin_at_once() {
    let f = Fake::new();
    let (a, b) = (f.store(), f.store());
    let (pa, pb) = (a.place().unwrap(), b.place().unwrap());
    assert_ne!(pa, pb);
    let g = f.clone();
    // `a`'s first ID is the smaller one, so it wins although `b` sees an empty Drive until its own index is there.
    f.lock().before_index.push(Box::new(move || { drop(g); done(put(&a, &[("devices/a", "a")])); }));
    assert!(b.list().unwrap().is_empty());
    assert_eq!(b.put(&files(&[("devices/b", "b")]), "m").unwrap(), Put::Moved);
    assert_eq!(b.place().unwrap(), pa);
    done(put(&b, &[("devices/b", "b")]));
    assert_eq!(all(&f).len(), 2);
}

#[test]
fn a_chain_that_lost_unseen_gives_way() {
    let f = Fake::new();
    let (a, b) = (f.store(), f.store());
    let place = a.place().unwrap();
    f.lock().lag = true;
    done(put(&b, &[("devices/b", "b")]));
    // `a` is another computer, which can't know what `b` saw.
    LAST.lock().unwrap().remove(&f.drive().key());
    assert!(a.list().unwrap().is_empty());
    done(put(&a, &[("devices/a", "a")]));
    done(put(&a, &[("devices/a", "a2")]));
    // The list catches up: everybody goes to the longer chain, and `b` learns it from the place.
    { let mut s = f.lock(); s.lag = false; s.hidden.clear(); }
    let late = f.store();
    assert_eq!(late.place().unwrap(), place);
    done(put(&late, &[("devices/b", "b")]));
    assert_eq!(all(&f), BTreeMap::from([("devices/a".into(), "a2".into()), ("devices/b".into(), "b".into())]));
}

#[test]
fn a_list_that_lags_still_finds_the_newest() {
    let f = Fake::new();
    let a = f.store();
    done(put(&a, &[("x", "1")]));
    f.lock().lag = true;
    for n in 2..6 {
        done(put(&a, &[("x", &n.to_string())]));
    }
    assert_eq!(all(&f)["x"], "5");
    done(put(&f.store(), &[("y", "1")]));
    assert_eq!(all(&f).len(), 2);
}

#[test]
fn many_devices_lose_nothing() {
    let f = Fake::new();
    std::thread::scope(|s| {
        for d in 0..4 {
            let f = f.clone();
            s.spawn(move || {
                let store = f.store();
                for n in 0..6 {
                    // As sync does: look, write, and again when somebody was first.
                    loop {
                        store.list().unwrap();
                        let shared = store.get(&["count".into()]).ok().map(|g| g.get("count").map_or(0, |(_, b)| String::from_utf8_lossy(b).parse::<u32>().unwrap()));
                        let Some(shared) = shared else { continue };
                        if let Put::Done(_) = store.put(&files(&[(&format!("devices/{d}"), &n.to_string()), ("count", &(shared + 1).to_string())]), "m").unwrap() {
                            break;
                        }
                    }
                }
            });
        }
    });
    let end = all(&f);
    // Before the chains met, a device may have counted on the one that lost; nobody's own file is missing.
    assert_eq!(end.len(), 5, "{end:?}");
    assert!((0..4).all(|d| end[&format!("devices/{d}")] == "5"), "{end:?}");
}

#[test]
fn on_one_chain_every_write_counts() {
    let f = Fake::new();
    done(put(&f.store(), &[("count", "0")]));
    std::thread::scope(|s| {
        for _ in 0..4 {
            let f = f.clone();
            s.spawn(move || {
                let store = f.store();
                let mut left = 8;
                while left > 0 {
                    store.list().unwrap();
                    let n: u32 = String::from_utf8_lossy(&store.get(&["count".into()]).unwrap()["count"].1).parse().unwrap();
                    if let Put::Done(_) = store.put(&files(&[("count", &(n + 1).to_string())]), "m").unwrap() {
                        left -= 1;
                    }
                }
            });
        }
    });
    assert_eq!(all(&f)["count"], "32");
}

#[test]
fn a_crash_before_the_index_changes_nothing() {
    let f = Fake::new();
    let a = f.store();
    done(put(&a, &[("x", "1")]));
    // The files go up, the index doesn't.
    f.lock().before_index.push(Box::new({ let f = f.clone(); move || f.lock().instead.push(("/upload/", 99, 400, "{}".into())) }));
    a.list().unwrap();
    assert!(a.put(&files(&[("x", "2")]), "m").is_err());
    f.lock().instead.clear();
    assert_eq!((all(&f)["x"].as_str(), f.names("file")), ("1", 2));
    // A week later the leftover goes, and what's in use stays.
    f.lock().clock += WEEK + DAY + 60;
    done(put(&a, &[("y", "1")]));
    assert_eq!((all(&f).len(), f.names("file"), f.names("index-")), (2, 2, 2));
}

const FULL: &str = r#"{"error":{"errors":[{"reason":"storageQuotaExceeded"}]}}"#;

#[test]
fn an_upload_that_fails_leaves_nothing_behind() {
    let f = Fake::new();
    let a = f.store();
    done(put(&a, &[("x", "1")]));
    f.lock().instead.push(("/upload/", 1, 403, FULL.into()));
    a.list().unwrap();
    is(a.put(&files(&[("x", "2"), ("y", "2"), ("z", "2")]), "m").unwrap_err(), Problem::Full);
    assert_eq!((f.names("file"), f.names("index-")), (1, 1));
    assert_eq!(all(&f), BTreeMap::from([("x".into(), "1".into())]));
}

#[test]
fn files_stay_when_nobody_knows_whether_their_index_got_through() {
    let f = Fake::new();
    let a = f.store();
    done(put(&a, &[("x", "1")]));
    a.list().unwrap();
    // It did, and every answer that would say so was lost.
    f.lock().lose = vec![503; 6];
    assert!(a.put(&files(&[("x", "2")]), "m").is_err());
    assert!(f.lock().lose.is_empty());
    assert_eq!((all(&f)["x"].as_str(), f.names("file")), ("2", 2));
}

#[test]
fn old_files_go_even_when_no_put_gets_through() {
    // Google is full, or refuses each index.
    for (full, left) in [(true, 1), (false, 2)] {
        let f = Fake::new();
        let a = f.store();
        let refuse = || f.lock().before_index.push(Box::new({ let f = f.clone(); move || f.lock().instead.push(("/upload/", 1, 400, "{}".into())) }));
        done(put(&a, &[("x", "1")]));
        refuse();
        a.list().unwrap();
        assert!(a.put(&files(&[("x", "lost")]), "m").is_err());
        done(put(&a, &[("x", "2")]));
        assert_eq!((f.names("file"), f.names("index-")), (3, 2));
        f.lock().clock += WEEK + DAY + 60;
        if full { f.lock().instead.push(("/upload/", 1, 403, FULL.into())) } else { refuse() }
        a.list().unwrap();
        assert!(a.put(&files(&[("x", "3")]), "m").is_err());
        // In the second case the new file stays for a week: that index may have got through.
        assert_eq!((f.names("file"), f.names("index-")), (left, 1));
        assert_eq!(all(&f)["x"], "2");
        done(put(&a, &[("x", "4")]));
        assert_eq!(all(&f)["x"], "4");
    }
}

#[test]
fn an_answer_that_got_lost() {
    let f = Fake::new();
    let a = f.store();
    done(put(&a, &[("x", "1")]));
    for (n, lost) in [("2", 0), ("3", 503)] {
        f.lock().lose.push(lost);
        // The second try finds the ID taken, by its own index.
        done(put(&a, &[("x", n)]));
        assert_eq!((all(&f)["x"].as_str(), f.names("file")), (n, n.parse().unwrap()));
    }
}

#[test]
fn an_index_that_cannot_be_read_yet_may_be_ours() {
    let f = Fake::new();
    let a = f.store();
    done(put(&a, &[("x", "1")]));
    a.list().unwrap();
    // It got through, the answer was lost, and Google doesn't show it yet.
    f.lock().lose.push(503);
    f.lock().before_index.push(Box::new({ let f = f.clone(); move || f.lock().instead.push(("alt=media", 1, 404, "{}".into())) }));
    assert_eq!(a.put(&files(&[("x", "2")]), "m").unwrap(), Put::Moved);
    assert_eq!((all(&f)["x"].as_str(), f.names("file")), ("2", 2), "its files stay");
    done(put(&a, &[("x", "3")]));
    assert_eq!(all(&f)["x"], "3");
}

#[test]
fn the_index_before_that_seems_gone_does_not_end_the_chain() {
    let f = Fake::new();
    let (a, b) = (f.store(), f.store());
    done(put(&a, &[("x", "1")]));
    let old = a.last().unwrap().0;
    a.list().unwrap();
    f.lock().before_index.push(Box::new({ let f = f.clone(); move || { f.lock().files.remove(&old); } }));
    done(put(&a, &[("x", "2")]));
    done(put(&b, &[("y", "1")]));
    assert_eq!(all(&f), BTreeMap::from([("x".into(), "2".into()), ("y".into(), "1".into())]));
}

#[test]
fn a_file_that_google_lost_goes_up_again() {
    let f = Fake::new();
    let a = f.store();
    done(put(&a, &[("x", "1"), ("y", "1")]));
    let id = a.last().unwrap().1.files["x"].id.clone();
    f.lock().files.remove(&id);
    let both = ["x".to_string(), "y".to_string()];
    // Not at once: it may only be late.
    a.list().unwrap();
    assert!(a.get(&both).is_err());
    let long_ago = Instant::now().checked_sub(LOST_AFTER).unwrap();
    MISSING.lock().unwrap().insert(id, long_ago);
    a.list().unwrap();
    assert_eq!(a.get(&both).unwrap().into_keys().collect::<Vec<_>>(), ["y"]);
    done(put(&a, &[("x", "1")]));
    assert_eq!(all(&f).len(), 2);
}

#[test]
fn a_list_that_lags_is_not_an_empty_cloud() {
    let f = Fake::new();
    f.lock().lag = true;
    let a = f.store();
    done(put(&a, &[("x", "1")]));
    let b = f.store();
    assert_eq!((b.place().unwrap(), b.list().unwrap().len()), (a.place().unwrap(), 1));
}

#[test]
fn old_files_stay_a_day() {
    let f = Fake::new();
    let (a, slow) = (f.store(), f.store());
    done(put(&a, &[("x", "1")]));
    slow.list().unwrap();
    done(put(&a, &[("x", "2")]));
    f.lock().clock += DAY - 60;
    done(put(&a, &[("x", "3")]));
    assert_eq!(slow.get(&["x".into()]).unwrap()["x"].1, b"1", "a device in the middle of reading still can");
    f.lock().clock += 120;
    done(put(&a, &[("x", "4")]));
    assert_eq!((f.names("file"), f.names("index-")), (3, 3));
    assert!(slow.get(&["x".into()]).is_err(), "gone is an error, never a deleted file");
}

#[test]
fn a_wiped_folder_is_a_new_place() {
    let f = Fake::new();
    let a = f.store();
    done(put(&a, &[("x", "1")]));
    let was = a.place().unwrap();
    let wipe = |f: &Fake| f.lock().files.clear();
    wipe(&f);
    let b = f.store();
    assert!(b.list().unwrap().is_empty());
    assert_ne!(b.place().unwrap(), was);
    // Wiped in the middle of a put: the files that its index names are missing, which is trouble at first, and go up again later.
    done(put(&b, &[("x", "1"), ("y", "1")]));
    b.list().unwrap();
    f.lock().before_index.push(Box::new({ let f = f.clone(); move || wipe(&f) }));
    done(put(&b, &[("x", "2")]));
    assert_eq!((b.list().unwrap().len(), f.names("index-"), f.names("file")), (2, 1, 0));
    let both = ["x".to_string(), "y".to_string()];
    assert!(b.get(&both).is_err());
    let long_ago = Instant::now().checked_sub(LOST_AFTER).unwrap();
    MISSING.lock().unwrap().extend(b.last().unwrap().1.files.into_values().map(|file| (file.id, long_ago)));
    b.list().unwrap();
    assert!(b.get(&both).unwrap().is_empty());
    done(put(&b, &[("x", "2"), ("y", "1")]));
    assert_eq!(all(&f), BTreeMap::from([("x".into(), "2".into()), ("y".into(), "1".into())]));
}

#[test]
fn trouble_is_never_an_empty_cloud() {
    let f = Fake::new();
    let a = f.store();
    done(put(&a, &[("x", "1")]));
    f.lock().instead.push(("GET /drive/v3/files?", 1, 200, r#"{"files":[],"incompleteSearch":true}"#.into()));
    assert!(f.store().list().is_err());
    f.lock().instead.push(("GET /drive/v3/files?", 1, 200, "<html>".into()));
    assert!(f.store().list().is_err());
    // An index that a later Valerie wrote, or that is broken.
    for (bytes, says) in [(r#"{"valerie":2,"chunks":[]}"#, "newer Valerie"), ("{", "can't be read")] {
        let f = Fake::new();
        f.drive().create("one", &name_of(1, "one"), bytes.as_bytes()).unwrap();
        let e = f.store().list().unwrap_err().to_string();
        assert!(e.contains(says), "{e}");
        assert!(f.store().put(&files(&[("x", "1")]), "m").is_err());
    }
}

#[test]
fn a_busy_google_is_asked_again() {
    let f = Fake::new();
    let a = f.store();
    f.lock().instead.push(("/drive/v3/files", 2, 429, "{}".into()));
    f.lock().instead.push(("/upload/", 2, 403, r#"{"error":{"errors":[{"reason":"userRateLimitExceeded"}]}}"#.into()));
    f.lock().instead.push(("/upload/", 1, 503, "{}".into()));
    done(put(&a, &[("x", "1")]));
    f.lock().instead.push(("/drive/v3/files", 99, 429, "{}".into()));
    is(f.store().list().unwrap_err(), Problem::Busy);
    let calls = f.lock().seen.len();
    f.lock().instead.clear();
    f.lock().instead.push(("/upload/", 1, 403, r#"{"error":{"errors":[{"reason":"storageQuotaExceeded"}]}}"#.into()));
    is(a.put(&files(&[("x", "2")]), "m").unwrap_err(), Problem::Full);
    assert!(f.lock().seen.len() < calls + 10);
    assert_eq!(all(&f)["x"], "1");
}

#[test]
fn tokens_run_out_and_sign_ins_are_taken_back() {
    let f = Fake::new();
    let a = f.store();
    done(put(&a, &[("x", "1")]));
    f.lock().access = "a1".into();
    done(put(&a, &[("x", "2")]));
    { let mut s = f.lock(); s.access = "a2".into(); s.revoked = true; }
    is(f.store().list().unwrap_err(), Problem::SignedOut);
    let other: SignIn = serde_json::from_value(json!({ "refresh": "r", "client": "another" })).unwrap();
    is(Drive::new(f.site(), Client { id: "id1".into(), secret: String::new() }, &other, Duration::ZERO).err().unwrap(), Problem::SignedOut);
}

#[test]
fn long_lists_and_large_files() {
    let f = Fake::new();
    f.lock().page = 3;
    let a = f.store();
    for n in 0..8 {
        done(put(&a, &[("x", &n.to_string())]));
    }
    let big = vec![7u8; 6_000_000];
    f.lock().instead.push(("PUT /upload/", 1, 503, "{}".into()));
    a.list().unwrap();
    done(a.put(&BTreeMap::from([("chats/big.enc".to_string(), Some(big.clone()))]), "m").unwrap());
    let b = f.store();
    b.list().unwrap();
    assert!(b.get(&["chats/big.enc".into()]).unwrap()["chats/big.enc"].1 == big);
}

/// The phone's tests read the same file (`GoogleSyncTests.swift`).
#[test]
fn the_layout_that_the_phone_shares() {
    let f: Value = serde_json::from_str(include_str!("../ios/fixtures/google-index.json")).unwrap();
    let i: Index = serde_json::from_value(f["index"].clone()).unwrap();
    assert_eq!(serde_json::to_value(&i).unwrap(), f["index"], "every field, and no other");
    assert_eq!(f["name"], json!(name_of(i.seq, &i.first)));
    assert_eq!(i.files["config.yaml"].sha256, sha256(f["config"].as_str().unwrap().as_bytes()));
    let order: Vec<(String, String, u64)> = f["names"].as_array().unwrap().iter().map(|n| (n.as_str().unwrap().into(), n.as_str().unwrap().into(), 0)).collect();
    assert_eq!(json!(best_first(order).iter().map(|b| b.2.clone()).collect::<Vec<_>>()), f["best_first"]);
}

// ---------------------------------------------------------------- signing in

use crate::google::{sign_in, stop_waiting, Replaced};

/// One at a time: a new sign-in ends the one before.
static ONE: Mutex<()> = Mutex::new(());

fn visit(address: &str, path: &str) -> String {
    let mut s = std::net::TcpStream::connect(address.trim_start_matches("http://")).unwrap();
    write!(s, "GET {path} HTTP/1.1\r\nHost: x\r\n\r\n").unwrap();
    let mut out = String::new();
    let _ = s.read_to_string(&mut out);
    out
}

/// Signs in with a browser that does `act` with the page's address.
fn try_sign_in(token: &'static str, act: impl FnOnce(BTreeMap<String, String>) + Send + 'static) -> (Result<SignIn>, String) {
    let asked = Arc::new(Mutex::new(String::new()));
    let kept = asked.clone();
    let (at, _open) = listen(|_| move |mut s| {
        let (mut got, mut buf) = (String::new(), [0u8; 4096]);
        loop {
            let n = s.read(&mut buf).unwrap_or(0);
            got.push_str(&String::from_utf8_lossy(&buf[..n]));
            if n == 0 || got.starts_with("GET") || got.contains("redirect_uri=") {
                break;
            }
        }
        let body = { *kept.lock().unwrap() = got; token };
        let _ = write!(s, "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}", body.len());
    });
    let act = RefCell::new(Some(act));
    let r = sign_in(&Site { auth: format!("{at}/auth"), token: format!("{at}/token"), api: at }, &Client { id: "id1".into(), secret: "s1".into() }, &|page| {
        let q: BTreeMap<String, String> = url::Url::parse(page).unwrap().query_pairs().into_owned().collect();
        let act = act.borrow_mut().take().unwrap();
        std::thread::spawn(move || act(q));
    }, Duration::from_secs(5));
    let asked = asked.lock().unwrap().clone();
    (r, asked)
}

const GOOD: &str = r#"{"access_token":"a","refresh_token":"r1","scope":"https://www.googleapis.com/auth/drive.appdata","expires_in":3599}"#;

#[test]
fn signs_in_with_pkce_and_a_checked_state() {
    let _g = ONE.lock().unwrap_or_else(|e| e.into_inner());
    let challenge = Arc::new(Mutex::new(String::new()));
    let kept = challenge.clone();
    let (r, asked) = try_sign_in(GOOD, move |q| {
        assert_eq!((q["scope"].as_str(), q["code_challenge_method"].as_str(), q["response_type"].as_str()), ("https://www.googleapis.com/auth/drive.appdata", "S256", "code"));
        assert!(q["redirect_uri"].starts_with("http://127.0.0.1:") && q["state"].len() == 43);
        *kept.lock().unwrap() = q["code_challenge"].clone();
        let at = &q["redirect_uri"];
        // Others who find the port change nothing.
        assert!(visit(at, "/favicon.ico").starts_with("HTTP/1.1 404"));
        assert!(visit(at, "/?state=guess&code=evil").starts_with("HTTP/1.1 404"));
        assert!(visit(at, "/?error=access_denied&state=guess").starts_with("HTTP/1.1 404"));
        assert!(visit(at, &format!("/?state={}&code=c%2F1&scope=x", q["state"])).contains("signed in"));
    });
    r.unwrap();
    let form: BTreeMap<String, String> = url::form_urlencoded::parse(asked.split("\r\n\r\n").nth(1).unwrap().as_bytes()).into_owned().collect();
    assert_eq!((form["code"].as_str(), form["client_secret"].as_str(), form["grant_type"].as_str()), ("c/1", "s1", "authorization_code"));
    use base64::Engine;
    let hashed = base64::engine::general_purpose::URL_SAFE_NO_PAD.encode(<sha2::Sha256 as sha2::Digest>::digest(form["code_verifier"].as_bytes()));
    assert_eq!(hashed, *challenge.lock().unwrap());
}

#[test]
fn says_why_a_sign_in_ended() {
    let _g = ONE.lock().unwrap_or_else(|e| e.into_inner());
    let say = |q: BTreeMap<String, String>, more: &str| { visit(&q["redirect_uri"], &format!("/?state={}&{more}", q["state"])); };
    let end = |r: Result<SignIn>| r.err().unwrap();
    assert!(end(try_sign_in(GOOD, move |q| say(q, "error=access_denied")).0).to_string().contains("canceled"));
    assert!(end(try_sign_in(r#"{"error":"invalid_request","error_description":"client_secret is missing."}"#, move |q| say(q, "code=c")).0).to_string().contains("client_secret is missing"));
    assert!(end(try_sign_in(r#"{"access_token":"a","refresh_token":"r","scope":"openid"}"#, move |q| say(q, "code=c")).0).to_string().contains("box ticked"));
    assert!(end(try_sign_in(GOOD, |_| stop_waiting()).0).is::<Replaced>());
}
