//! The short note that tells agents when and how to use Valerie (assets/SKILL.md), put where AI apps look for skills by
//! `valerie connect` and kept up to date with the app. The person's hand wins: a note they changed is theirs, and one
//! they deleted stays gone.
use anyhow::Result;
use serde_json::{json, Value};
use std::collections::BTreeMap;
use std::path::{Path, PathBuf};

/// Apps that read skills: (the app's id in connect.rs, its skills folder from the home folder, whether it reads Claude
/// Code's skills too, where a second copy would show up twice).
const PLACES: &[(&str, &str, bool)] = &[
    ("claude_code", ".claude/skills", false),
    ("codex", ".codex/skills", false),
    ("gemini", ".gemini/skills", false),
    ("opencode", ".config/opencode/skills", true),
    ("cursor", ".cursor/skills", true),
    ("copilot_cli", ".copilot/skills", true),
];

/// The note, with `command` as the way to run Valerie.
pub fn text(command: &str) -> String {
    include_str!("../assets/SKILL.md").replace("valerie ", &format!("{command} ")).replace(&format!("name: {command} "), "name: valerie ")
}

/// How agents here run Valerie: by name when it's on their PATH, else by where it is.
fn command() -> String {
    let named = std::env::split_paths(&crate::ai::search_path()).any(|d| d.join("valerie").is_file());
    match crate::connect::exe() {
        Ok(exe) if !named => if exe.contains(' ') { format!("\"{exe}\"") } else { exe },
        _ => "valerie".into(),
    }
}

fn hash(text: &str) -> String {
    use sha2::Digest;
    sha2::Sha256::digest(text.as_bytes()).iter().map(|b| format!("{b:02x}")).collect()
}

#[derive(Debug, PartialEq, Clone, Copy)]
enum Step {
    /// It isn't there: put it there.
    Add,
    /// It's as Valerie wrote it, for an older version.
    Update,
    Current,
    /// The person changed it.
    Theirs,
    /// The person deleted it.
    Deleted,
    /// Someone else's skill by this name.
    NotOurs,
}

/// `wrote`: the hash of what Valerie last put there; `there`: of the file now; `new`: of the note this version has.
fn step(wrote: Option<&str>, there: Option<&str>, new: &str) -> Step {
    match (wrote, there) {
        (None, None) => Step::Add,
        (_, Some(t)) if t == new => Step::Current,
        (None, Some(_)) => Step::NotOurs,
        (Some(_), None) => Step::Deleted,
        (Some(w), Some(t)) if w == t => Step::Update,
        (Some(_), Some(_)) => Step::Theirs,
    }
}

type Record = BTreeMap<String, String>;

struct Skills {
    home: PathBuf,
    record: PathBuf,
    new: String,
}

impl Skills {
    fn here() -> Self {
        Self { home: crate::connect::home(), record: crate::config::data_dir().join("skills.json"), new: text(&command()) }
    }

    fn record(&self) -> Record {
        std::fs::read_to_string(&self.record).ok().and_then(|t| serde_json::from_str(&t).ok()).unwrap_or_default()
    }

    fn keep(&self, r: &Record) -> Result<()> {
        if let Some(d) = self.record.parent() {
            std::fs::create_dir_all(d)?;
        }
        Ok(std::fs::write(&self.record, serde_json::to_string_pretty(r)?)?)
    }

    /// The apps that are here and should have the note, with its file.
    fn places(&self) -> Vec<(&'static str, PathBuf)> {
        let claude = self.home.join(".claude").is_dir();
        PLACES.iter().filter(|(_, dir, reads_claude)| !(*reads_claude && claude) && Path::new(dir).parent().is_some_and(|app| self.home.join(app).is_dir()))
            .map(|(id, dir, _)| (*id, self.home.join(dir).join("valerie/SKILL.md"))).collect()
    }

    fn at(&self, r: &Record, file: &Path) -> Step {
        let there = std::fs::read_to_string(file).ok().map(|t| hash(&t));
        step(r.get(&*file.to_string_lossy()).map(String::as_str), there.as_deref(), &hash(&self.new))
    }

    /// Put the note where it's missing (`add`) and bring Valerie's own copies up to date. `again` also brings back one
    /// that was deleted. Says what it did for each app.
    fn write(&self, only: &[String], add: bool, again: bool) -> Result<Vec<(&'static str, PathBuf, Step)>> {
        let mut r = self.record();
        let before = r.clone();
        let mut out = Vec::new();
        for (id, file) in self.places().into_iter().filter(|(id, _)| only.is_empty() || only.iter().any(|o| o == id)) {
            let s = self.at(&r, &file);
            let key = file.to_string_lossy().into_owned();
            if (s == Step::Add && add) || s == Step::Update || (s == Step::Deleted && again) {
                if let Some(d) = file.parent() {
                    std::fs::create_dir_all(d)?;
                }
                std::fs::write(&file, &self.new)?;
                r.insert(key, hash(&self.new));
            } else if s == Step::Current {
                r.insert(key, hash(&self.new));
            }
            out.push((id, file, s));
        }
        if r != before {
            self.keep(&r)?;
        }
        Ok(out)
    }

    /// Take away the copies that are as Valerie wrote them, and forget the rest. Returns what was removed.
    fn remove(&self, only: &[String]) -> Result<Vec<PathBuf>> {
        let mut r = self.record();
        let mut gone = Vec::new();
        for (_, dir, _) in PLACES.iter().filter(|(id, ..)| only.is_empty() || only.iter().any(|o| o == id)) {
            let file = self.home.join(dir).join("valerie/SKILL.md");
            let Some(wrote) = r.remove(&*file.to_string_lossy()) else { continue };
            if std::fs::read_to_string(&file).is_ok_and(|t| hash(&t) == wrote) {
                std::fs::remove_file(&file)?;
                // Only when it's empty: the person may keep files of their own beside it.
                let _ = file.parent().map(std::fs::remove_dir);
                gone.push(file);
            }
        }
        self.keep(&r)?;
        Ok(gone)
    }
}

/// `valerie connect`: the note for these apps (all of them with none named), unless mcp.install_skill is off.
pub fn connected(only: &[String]) -> Vec<String> {
    match Skills::here().write(only, true, false) {
        Ok(done) => done.into_iter().filter(|d| matches!(d.2, Step::Add | Step::Update)).map(|(_, f, _)| f.display().to_string()).collect(),
        Err(e) => {
            crate::log::line("skills", format!("couldn't write the note for AI apps: {e:#}"));
            Vec::new()
        }
    }
}

pub fn disconnected(only: &[String]) -> Vec<String> {
    Skills::here().remove(only).unwrap_or_default().into_iter().map(|f| f.display().to_string()).collect()
}

/// At start: Valerie's own copies follow this version. Nothing new is written.
pub fn update() {
    let s = Skills::here();
    if s.record.exists() {
        for (id, _, _) in s.write(&[], false, false).unwrap_or_default().into_iter().filter(|d| d.2 == Step::Update) {
            crate::log::line("skills", format!("updated the note for {id}"));
        }
    }
}

pub fn status() -> Vec<Value> {
    let s = Skills::here();
    let r = s.record();
    s.places().into_iter().map(|(id, file)| {
        let now = s.at(&r, &file);
        let words = match now {
            Step::Add => "not there",
            Step::Update => "from an older Valerie; the next start or `valerie connect` updates it",
            Step::Current => "up to date",
            Step::Theirs => "yours (you changed it, so Valerie leaves it alone)",
            Step::Deleted => "deleted by you (`valerie skills add` brings it back)",
            Step::NotOurs => "another skill called valerie, left alone",
        };
        json!({ "app": id, "file": file, "status": words })
    }).collect()
}

pub const HELP: &str = "valerie skills: the short note that tells AI apps when and how to use Valerie

  valerie skills            where the note is, and whether it's up to date
  valerie skills add        put it there (also one that you deleted)
  valerie skills remove     take it away, but for one that you changed
  valerie skills print      print it

`valerie connect` adds it too, unless mcp.install_skill is false.";

pub fn cli(args: &[String]) -> Result<()> {
    match args.first().map(String::as_str) {
        None | Some("status") => {
            let all = status();
            if all.is_empty() {
                println!("No AI apps that read skills here.");
            }
            for s in all {
                println!("{:<12} {}\n             {}", s["app"].as_str().unwrap_or(""), s["file"].as_str().unwrap_or(""), s["status"].as_str().unwrap_or(""));
            }
        }
        Some("add") => {
            for (id, file, s) in Skills::here().write(&args[1..], true, true)? {
                let done = matches!(s, Step::Add | Step::Update | Step::Deleted);
                println!("{id}: {} {}", if done { "wrote" } else { "left" }, file.display());
            }
        }
        Some("remove") => {
            for f in disconnected(&args[1..]) {
                println!("removed {f}");
            }
        }
        Some("print") => print!("{}", text(&command())),
        _ => anyhow::bail!("{HELP}"),
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_persons_hand_wins() {
        assert_eq!(step(None, None, "n"), Step::Add);
        assert_eq!(step(None, Some("x"), "n"), Step::NotOurs);
        assert_eq!(step(None, Some("n"), "n"), Step::Current);
        assert_eq!(step(Some("o"), Some("o"), "n"), Step::Update);
        assert_eq!(step(Some("o"), Some("n"), "n"), Step::Current);
        assert_eq!(step(Some("o"), Some("x"), "n"), Step::Theirs);
        assert_eq!(step(Some("n"), None, "n"), Step::Deleted);
    }

    #[test]
    fn written_updated_left_alone_and_removed() {
        let home = std::env::temp_dir().join(format!("valerie-skills-{}", crate::mcp::random_hex()));
        for d in [".claude", ".codex", ".cursor"] {
            std::fs::create_dir_all(home.join(d)).unwrap();
        }
        let at = |v: &str| Skills { home: home.clone(), record: home.join("data/skills.json"), new: v.into() };
        let (claude, codex) = (home.join(".claude/skills/valerie/SKILL.md"), home.join(".codex/skills/valerie/SKILL.md"));
        let read = |f: &Path| std::fs::read_to_string(f).unwrap_or_default();
        // An app start writes nothing new; connecting does. Cursor reads Claude Code's, so it gets no second copy.
        at("one").write(&[], false, false).unwrap();
        assert!(!claude.exists());
        at("one").write(&[], true, false).unwrap();
        assert_eq!((read(&claude), read(&codex)), ("one".into(), "one".into()));
        assert!(!home.join(".cursor/skills").exists());
        // Changed by hand: it stays. Deleted: it stays gone, until they ask for it.
        std::fs::write(&claude, "mine").unwrap();
        std::fs::remove_file(&codex).unwrap();
        at("two").write(&[], true, false).unwrap();
        assert_eq!(read(&claude), "mine");
        assert!(!codex.exists());
        at("two").write(&[], true, true).unwrap();
        assert_eq!((read(&claude), read(&codex)), ("mine".into(), "two".into()));
        at("three").write(&[], false, false).unwrap();
        assert_eq!(read(&codex), "three");
        // Undo takes Valerie's copy and its folder, and leaves theirs.
        at("three").remove(&[]).unwrap();
        assert!(!codex.parent().unwrap().exists());
        assert_eq!(read(&claude), "mine");
        std::fs::remove_dir_all(&home).unwrap();
    }

    #[test]
    fn the_note_is_a_skill_and_stays_short() {
        let t = text("valerie");
        assert!(t.starts_with("---\nname: valerie\ndescription: ") && t.contains("\n---\n"));
        assert!(t.len() < 3000, "{} characters", t.len());
        let long = text("\"/Applications/My Apps/Valerie.app/Contents/MacOS/valerie\"");
        assert!(long.contains("\nname: valerie\n") && long.contains("Valerie.app/Contents/MacOS/valerie\" open <url>"));
    }
}
