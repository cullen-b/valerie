//! iCloud as a place to sync through (`sync.through: icloud`): the private CloudKit database of whoever is signed in to this Mac.
//! macOS lets only the small app inside Valerie.app reach it (mac/phone-helper, see src/phone_asks.rs), so this talks to a
//! copy of that app of its own, for one sync: agents' requests go through another one and never wait for this.
//!
//! How the files lie in iCloud is written down where the Mac's helper and the iPhone share the code for it:
//! ios/ValerieKit/Sources/ValerieCore/CloudFiles.swift.
//!
//! One JSON object a line. In:  {"op":"sync-look"}  {"op":"sync-get","paths":[…]}  {"op":"sync-put","files":{path:base64|null}}
//!                         Out: {"event":"sync","place":…,"files":{path:version}}  after a look and a put
//!                              {"event":"sync","data":{path:{"version":…,"data":base64}}}  after a get
//!                              {"event":"sync","moved":true}  {"event":"sync","error":signed-out|full|offline|busy|…,"words":…}
//!                              {"event":"sync-busy"}  each time iCloud took or gave something, before the answer
use crate::cloud::{Changes, Listing, Put, Store};
use anyhow::{bail, Context, Result};
use serde::Deserialize;
use serde_json::{json, Value};
use std::cell::RefCell;
use std::collections::BTreeMap;
use std::io::{BufRead, Write};
use std::path::PathBuf;
use std::sync::mpsc::Receiver;
use std::time::Duration;

/// A first sync may carry years of chats over a slow line and take as long as it needs, but silence for this long is no longer work.
const PATIENCE: Duration = Duration::from_secs(300);
/// A file that was just uploaded may need a moment, and whoever took it for lost would send an older copy up.
const LOST_AFTER: Duration = Duration::from_secs(15 * 60);

/// Whether this copy of Valerie could sync through iCloud at all. Who's signed in shows later.
pub fn possible() -> bool {
    cfg!(target_os = "macos") && crate::phone_asks::helper().is_some()
}

#[derive(Deserialize)]
struct Bytes {
    version: String,
    data: String,
}

#[derive(Default, Deserialize)]
#[serde(default)]
struct Said {
    event: String,
    place: String,
    files: Listing,
    data: BTreeMap<String, Bytes>,
    moved: bool,
    error: Option<String>,
    words: String,
}

pub struct ICloud {
    talk: RefCell<Talk>,
    /// What the last look or put said, until a list has used it.
    look: RefCell<Option<(String, Listing)>>,
}

struct Talk {
    child: std::process::Child,
    input: Option<std::process::ChildStdin>,
    said: Receiver<Said>,
    patience: Duration,
}

impl ICloud {
    pub fn open() -> Result<ICloud> {
        let helper = crate::phone_asks::helper().filter(|_| cfg!(target_os = "macos"));
        Self::with(helper.context("this copy of Valerie came without the part that reaches iCloud. The one from Valerie's website has it")?)
    }

    pub(crate) fn with(helper: PathBuf) -> Result<ICloud> {
        use std::process::Stdio;
        let mut child = crate::platform::command(helper).stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::null()).spawn().context("the part of Valerie that reaches iCloud didn't start")?;
        let out = child.stdout.take().context("no way to hear from the iCloud helper")?;
        let (tell, said) = std::sync::mpsc::channel();
        std::thread::spawn(move || {
            for l in std::io::BufReader::new(out).lines().map_while(Result::ok) {
                match serde_json::from_str::<Said>(&l) {
                    Ok(s) if s.event == "sync" || s.event == "sync-busy" => _ = tell.send(s),
                    _ => {}
                }
            }
        });
        let input = child.stdin.take();
        Ok(ICloud { talk: RefCell::new(Talk { child, input, said, patience: PATIENCE }), look: RefCell::new(None) })
    }

    fn ask(&self, line: Value) -> Result<Said> {
        let mut t = self.talk.borrow_mut();
        let sent = t.input.as_mut().map(|i| writeln!(i, "{line}").and_then(|()| i.flush()));
        let said = match sent {
            Some(Ok(())) => std::iter::from_fn(|| t.said.recv_timeout(t.patience).ok()).find(|s| s.event == "sync"),
            _ => None,
        };
        let Some(s) = said else {
            // Whatever is still on its way mustn't be taken for the next answer.
            let _ = t.child.kill();
            bail!("the part of Valerie that reaches iCloud stopped answering. Valerie tries again soon");
        };
        if let Some(e) = &s.error {
            crate::log::line("sync", format!("iCloud: {e} ({})", s.words));
            bail!("{}", words(e));
        }
        Ok(s)
    }

    /// Whether iCloud can be used here, before it's chosen.
    pub fn check(&self) -> Result<()> {
        self.place().map(|_| ())
    }
}

/// What went wrong, for people.
fn words(error: &str) -> &'static str {
    match error {
        "signed-out" => "this Mac isn't signed in to iCloud. Sign in under System Settings, at the top of the sidebar, then try again",
        "restricted" => "this Mac isn't allowed to use iCloud here. Whoever manages it can change that",
        "full" => "your iCloud storage is full. Make room under System Settings, your name, iCloud, and Valerie goes on by itself",
        "offline" => "iCloud can't be reached. Valerie syncs when you're back online",
        "busy" => "iCloud asked Valerie to slow down. It tries again soon",
        "too-many" => "there are more files in Valerie's settings folder than iCloud sync can hold. Take some out, for example a plugin you don't use",
        "newer" => "a newer Valerie changed how your files are kept in iCloud. Update Valerie on this Mac",
        _ => "iCloud had a problem. Valerie tries again soon (the log says more)",
    }
}

impl Store for ICloud {
    fn place(&self) -> Result<String> {
        if self.look.borrow().is_none() {
            let s = self.ask(json!({ "op": "sync-look" }))?;
            *self.look.borrow_mut() = Some((s.place, s.files));
        }
        Ok(self.look.borrow().as_ref().map(|l| l.0.clone()).unwrap_or_default())
    }

    fn list(&self) -> Result<Listing> {
        // The one that `place` just saw, so the two always belong together.
        self.place()?;
        Ok(self.look.borrow_mut().take().map(|l| l.1).unwrap_or_default())
    }

    fn get(&self, paths: &[String]) -> Result<BTreeMap<String, (String, Vec<u8>)>> {
        let s = self.ask(json!({ "op": "sync-get", "paths": paths }))?;
        s.data.into_iter().map(|(p, b)| Ok((p, (b.version, crate::mcp::unbase64(&b.data).context("iCloud gave back a damaged file. Valerie tries again soon")?)))).collect()
    }

    fn put(&self, changes: &Changes, _message: &str) -> Result<Put> {
        *self.look.borrow_mut() = None;
        let files: BTreeMap<&String, Option<String>> = changes.iter().map(|(p, b)| (p, b.as_deref().map(crate::mcp::base64))).collect();
        let s = self.ask(json!({ "op": "sync-put", "files": files }))?;
        if s.moved {
            return Ok(Put::Moved);
        }
        *self.look.borrow_mut() = Some((s.place, s.files.clone()));
        Ok(Put::Done(s.files))
    }

    fn patience(&self) -> Duration {
        LOST_AFTER
    }
}

impl Drop for Talk {
    fn drop(&mut self) {
        // The helper ends when its input does.
        self.input = None;
        for _ in 0..40 {
            if !matches!(self.child.try_wait(), Ok(None)) {
                return;
            }
            std::thread::sleep(Duration::from_millis(50));
        }
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

#[cfg(all(test, unix))]
mod tests {
    use super::*;

    /// A stand-in helper answers each line with the next of these.
    fn cloud(name: &str, answers: &[&str]) -> (ICloud, PathBuf) {
        use std::os::unix::fs::PermissionsExt;
        let dir = std::env::temp_dir().join(format!("valerie-icloud-{name}-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let mut sh = String::from("#!/bin/sh\n");
        for a in answers {
            sh.push_str(&format!("read -r l; printf '%s\\n' \"$l\" >> '{}/asked'\nprintf '%s\\n' '{a}'\n", dir.display()));
        }
        std::fs::write(dir.join("helper"), sh).unwrap();
        std::fs::set_permissions(dir.join("helper"), std::fs::Permissions::from_mode(0o755)).unwrap();
        (ICloud::with(dir.join("helper")).unwrap(), dir)
    }

    #[test]
    fn talks_to_the_helper() {
        let look = r#"{"event":"sync","place":"me:1","files":{"config.yaml":"v1"}}"#;
        let (c, dir) = cloud("talk", &[
            "not for sync",
            look,
            r#"{"event":"sync","data":{"config.yaml":{"version":"v1","data":"aGk="}}}"#,
            r#"{"event":"sync","moved":true}"#,
            look,
            r#"{"event":"sync","place":"me:1","files":{"config.yaml":"v1","a":"v2"}}"#,
        ]);
        // The first line has no answer that counts, so the look needs a second push.
        writeln!(c.talk.borrow_mut().input.as_mut().unwrap(), "x").unwrap();
        assert_eq!(c.place().unwrap(), "me:1");
        assert_eq!(c.list().unwrap()["config.yaml"], "v1");
        assert_eq!(c.get(&["config.yaml".into()]).unwrap()["config.yaml"], ("v1".to_string(), b"hi".to_vec()));
        let put = Changes::from([("a".into(), Some(b"hi".to_vec())), ("b".into(), None)]);
        assert_eq!(c.put(&put, "").unwrap(), Put::Moved);
        assert_eq!(c.list().unwrap().len(), 1, "it looks again after somebody else was first");
        assert!(matches!(c.put(&put, "").unwrap(), Put::Done(l) if l["a"] == "v2"));
        assert_eq!(c.place().unwrap(), "me:1");
        let asked = std::fs::read_to_string(dir.join("asked")).unwrap();
        assert!(asked.contains(r#"{"files":{"a":"aGk=","b":null},"op":"sync-put"}"#), "{asked}");
        assert_eq!(asked.matches("sync-look").count(), 2);
        // The helper has ended by now.
        assert!(c.get(&[]).unwrap_err().to_string().contains("stopped answering"));
        let _ = std::fs::remove_dir_all(dir);
    }

    /// The very lines that the helper's own tests make (ios/ValerieKit/Tests/ValerieCoreTests/CloudTests.swift).
    #[test]
    fn both_sides_speak_the_same() {
        let all: Vec<Value> = serde_json::from_str(include_str!("../ios/fixtures/icloud-lines.json")).unwrap();
        let answers: Vec<String> = all.iter().map(|l| l["out"].to_string()).collect();
        let (c, dir) = cloud("same", &answers.iter().map(String::as_str).collect::<Vec<_>>());
        assert_eq!(c.place().unwrap(), "me/");
        assert!(c.list().unwrap().is_empty());
        let two = b"a: 1\nb: 2\n".to_vec();
        let Put::Done(l) = c.put(&Changes::from([("config.yaml".into(), Some(two.clone())), ("never/there".into(), None)]), "").unwrap() else { panic!() };
        assert_eq!(c.get(&["config.yaml".into(), "not there".into()]).unwrap()["config.yaml"], (l["config.yaml"].clone(), two));
        assert_eq!(c.put(&Changes::from([("a".into(), Some(b"hi".to_vec()))]), "").unwrap(), Put::Moved);
        assert_eq!((c.place().unwrap().as_str(), c.list().unwrap().len()), ("me/r1", 2));
        assert!(c.place().unwrap_err().to_string().contains("storage is full"));
        let asked: Vec<Value> = std::fs::read_to_string(dir.join("asked")).unwrap().lines().map(|l| serde_json::from_str(l).unwrap()).collect();
        assert_eq!(asked, all.iter().map(|l| l["in"].clone()).collect::<Vec<_>>());
        let _ = std::fs::remove_dir_all(dir);
    }

    #[test]
    fn a_long_upload_isnt_silence() {
        let (c, dir) = cloud("long", &[r#"{"event":"sync-busy"}'; for i in 1 2 3 4 5; do sleep 0.4; echo '{"event":"sync-busy"}'; done; echo '{"event":"sync","place":"me/1","files":{}}"#, r#"{"event":"sync-busy"}'; sleep 5; echo '"#]);
        c.talk.borrow_mut().patience = Duration::from_millis(1500);
        assert_eq!(c.place().unwrap(), "me/1", "it took longer than the limit, with signs of life");
        assert!(c.get(&[]).unwrap_err().to_string().contains("stopped answering"), "one sign of life isn't an answer");
        assert_eq!(c.patience(), Duration::from_secs(900));
        let _ = std::fs::remove_dir_all(dir);
    }

    #[test]
    fn says_what_is_wrong() {
        for (code, says) in [("too-many", "more files"), ("signed-out", "isn't signed in to iCloud"), ("full", "storage is full"), ("offline", "back online"), ("CKError 1", "had a problem")] {
            let (c, dir) = cloud(code.split(' ').next().unwrap(), &[&format!(r#"{{"event":"sync","error":"{code}","words":"x"}}"#)]);
            let e = c.check().unwrap_err().to_string();
            assert!(e.contains(says), "{e}");
            let _ = std::fs::remove_dir_all(dir);
        }
    }
}
