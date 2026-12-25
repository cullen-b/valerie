//! Reads the session files that browsers built on Chromium keep of their windows and tabs. Such a file is a list of small
//! changes ("tab 5 is now at place 2"), so what's open is found by doing them all again.
use crate::moving_chromium::{locked_is_newer, Key};
use crate::moving_leveldb::Bytes;
use crate::moving_vivaldi::{beside, Beside};
use anyhow::{bail, Context, Result};
use std::collections::{BTreeMap, BTreeSet, HashMap, HashSet};
use std::path::{Path, PathBuf};

pub type Token = (u64, u64);

#[derive(Debug, Clone, Default)]
pub struct Tab {
    pub id: i32,
    pub url: String,
    pub title: String,
    /// What the person called it, in Vivaldi.
    pub name: String,
    pub pinned: bool,
    pub group: Option<Token>,
    pub split: Option<Token>,
    /// What Vivaldi knows about it, as JSON.
    pub extra: String,
    window: Option<i32>,
    place: i32,
    /// The pages it was on, by their number.
    pages: BTreeMap<i32, (String, String)>,
    at: i32,
}

impl Tab {
    /// One that wasn't read from such a file.
    pub fn new(url: String, title: String, pinned: bool) -> Self {
        Self { url, title, pinned, ..Default::default() }
    }
}

#[derive(Debug, Clone, Default)]
pub struct Group {
    pub title: String,
    pub color: u32,
    /// Its id in the list of saved groups.
    pub saved: String,
}

/// A space that some tabs are in: a workspace of Vivaldi's or a container of Firefox's.
#[derive(Debug, Clone, Default)]
pub struct Own {
    pub id: String,
    pub name: String,
    pub icon: Option<String>,
    /// The profile it's in, when that isn't the one of the window: a container of Firefox's.
    pub profile: Option<String>,
    pub theme: Option<crate::config::Theme>,
}

#[derive(Debug, Clone, Default)]
pub struct Window {
    /// 0 is an ordinary one; the others are pop-ups, web apps and tools.
    pub kind: i32,
    /// What the person called it.
    pub name: String,
    pub own: Option<Own>,
    pub tabs: Vec<Tab>,
}

#[derive(Debug, Default)]
pub struct Session {
    pub windows: Vec<Window>,
    pub groups: HashMap<Token, Group>,
    /// All its tabs, groups and splits (new tab pages too), counted another way.
    pub raw: (usize, usize, usize),
    /// The numbers of open tabs that no file has a page for. The browser itself would lose them, too.
    pub lost: Vec<i32>,
    /// Not the newest one, which had no page open.
    pub older: bool,
}

/// The numbers that a browser gives to the changes. Those below 21 are the same in all.
struct Ids {
    pruned: u8,
    group: u8,
    about_group: u8,
    name: u8,
    split: u8,
    extra: Option<u8>,
}

const CHROME: Ids = Ids { pruned: 24, group: 25, about_group: 27, name: 31, split: 36, extra: None };
const EDGE: Ids = Ids { split: 136, ..CHROME };
const VIVALDI: Ids = Ids { pruned: 26, group: 27, about_group: 29, name: 33, split: 38, extra: Some(21) };

fn ids(browser: &str) -> &'static Ids {
    match browser {
        "edge" => &EDGE,
        "vivaldi" => &VIVALDI,
        _ => &CHROME,
    }
}

/// Whether its tabs can only be read with the key.
pub fn locks_tabs(profile: &Path) -> bool {
    match (newest(&profile.join(OPEN)), newest(&profile.join(LOCKED))) {
        (Some(open), Some(locked)) => locked_is_newer(&open, &locked),
        (None, Some(_)) => true,
        _ => false,
    }
}

const OPEN: &str = "Sessions";
const LOCKED: &str = "Sessions_Encrypted";

fn files(folder: &Path) -> Vec<(u64, PathBuf)> {
    let mut all: Vec<(u64, PathBuf)> = std::fs::read_dir(folder).into_iter().flatten().flatten().filter_map(|e| Some((e.file_name().to_str()?.strip_prefix("Session_")?.parse().ok()?, e.path()))).collect();
    all.sort_by(|a, b| b.cmp(a));
    all
}

fn newest(folder: &Path) -> Option<PathBuf> {
    files(folder).into_iter().next().map(|f| f.1)
}

/// The windows in one session file, whichever it is.
pub fn read_file(file: &Path, browser: &str) -> Result<Session> {
    Ok(replay(&changes(&std::fs::read(file)?, None)?, ids(browser)))
}

/// The windows of a profile as they were last. None: it has no session file.
pub fn read(profile: &Path, browser: &str, key: Option<&Key>) -> Result<Option<Session>> {
    let ids = ids(browser);
    let locked = locks_tabs(profile);
    if locked && key.is_none() {
        bail!("they're locked, and the permission to open them wasn't given");
    }
    let all = files(&profile.join(if locked { LOCKED } else { OPEN }));
    let (mut why, mut empty) = (None, None);
    for (i, (_, file)) in all.iter().enumerate() {
        match std::fs::read(file).map_err(Into::into).and_then(|data| changes(&data, key)) {
            Ok(mut list) => {
                let mut s = replay(&list, ids);
                // A browser that starts a new file while a tab moves between windows leaves its page out. The file before has it.
                for (_, before) in &all[i + 1..] {
                    if s.lost.is_empty() {
                        break;
                    }
                    let Ok(older) = std::fs::read(before).map_err(Into::into).and_then(|data| changes(&data, key)) else { continue };
                    let pages = |(id, d): &(u8, Vec<u8>)| ([5, 7, 11, ids.pruned].contains(id) || *id == 6) && int(d, if *id == 6 { 4 } else { 0 }).is_ok_and(|t| s.lost.contains(&t));
                    let pages: Vec<(u8, Vec<u8>)> = older.into_iter().filter(pages).collect();
                    list.splice(0..0, pages);
                    s = replay(&list, ids);
                }
                if s.windows.iter().flat_map(|w| &w.tabs).any(|t| !new_tab_page(&t.url)) {
                    s.older = i > 0;
                    return Ok(Some(s));
                }
                empty.get_or_insert(s);
            }
            // The browser itself goes back to the one before it, too.
            Err(e) => {
                crate::log::line("import", format!("{browser}: a session file can't be used: {e:#}"));
                why.get_or_insert(e);
            }
        }
    }
    match (empty, why) {
        (Some(s), _) => Ok(Some(s)),
        (None, Some(e)) => Err(e),
        _ => Ok(None),
    }
}

/// The changes in a file, each with its number. An unfinished one at the end is left out.
fn changes(data: &[u8], key: Option<&Key>) -> Result<Vec<(u8, Vec<u8>)>> {
    let mut b = Bytes(data);
    if b.take(4)? != b"SNSS" {
        bail!("it isn't a session file");
    }
    let version = i32::from_le_bytes(b.take(4)?.try_into()?);
    let mut out = Vec::new();
    let mut whole = false;
    loop {
        let body = match version {
            1 | 3 => b.take(2).and_then(|n| b.take(usize::from(u16::from_le_bytes([n[0], n[1]])))).map(<[u8]>::to_vec),
            5 => {
                let key = key.context("it's locked")?;
                let Ok(n) = b.take(4) else { break };
                let Ok(body) = b.take(u32::from_le_bytes(n.try_into()?) as usize) else { break };
                key.open_bytes(body)
            }
            v => bail!("its version ({v}) is new to Valerie"),
        };
        let Some((id, rest)) = (match &body {
            Ok(b) => b.split_first(),
            Err(_) if version != 5 => break,
            Err(_) => bail!("the key doesn't open it"),
        }) else {
            continue;
        };
        whole |= *id == 255;
        out.push((*id, rest.to_vec()));
    }
    if !whole && version != 1 {
        bail!("it was never finished");
    }
    Ok(out)
}

/// Chromium's own way to put values in a row: each starts at a multiple of 4.
struct Pickle<'a>(Bytes<'a>);

impl<'a> Pickle<'a> {
    fn new(data: &'a [u8]) -> Result<Self> {
        let mut b = Bytes(data);
        let n = u32::from_le_bytes(b.take(4)?.try_into()?) as usize;
        Ok(Self(Bytes(b.take(n.min(b.0.len()))?)))
    }

    fn bytes(&mut self, n: usize) -> Result<&'a [u8]> {
        let out = self.0.take(n)?;
        let _ = self.0.take((4 - n % 4) % 4);
        Ok(out)
    }

    fn int(&mut self) -> Result<i32> {
        Ok(i32::from_le_bytes(self.bytes(4)?.try_into()?))
    }

    fn text(&mut self) -> Result<String> {
        let n = usize::try_from(self.int()?)?;
        Ok(String::from_utf8_lossy(self.bytes(n)?).into_owned())
    }

    fn text16(&mut self) -> Result<String> {
        let n = usize::try_from(self.int()?)?;
        let units: Vec<u16> = self.bytes(n * 2)?.chunks(2).map(|c| u16::from_le_bytes([c[0], c[1]])).collect();
        Ok(String::from_utf16_lossy(&units))
    }

    fn token(&mut self) -> Result<Token> {
        let mut long = || -> Result<u64> { Ok(u64::from_le_bytes(self.bytes(8)?.try_into()?)) };
        Ok((long()?, long()?))
    }
}

fn int(data: &[u8], at: usize) -> Result<i32> {
    Ok(i32::from_le_bytes(data.get(at..at + 4).context("it's too short")?.try_into()?))
}

/// A tab's id, and its group or split unless it left it.
fn member(data: &[u8]) -> Result<(i32, Option<Token>)> {
    let long = |at: usize| -> Result<u64> { Ok(u64::from_le_bytes(data.get(at..at + 8).context("it's too short")?.try_into()?)) };
    Ok((int(data, 0)?, (*data.get(24).context("it's too short")? != 0).then_some((long(8)?, long(16)?))))
}

/// A page the browser shows when nothing is open.
pub fn new_tab_page(url: &str) -> bool {
    let url = url.trim_end_matches('/');
    let own = url.split_once("://").is_some_and(|(_, page)| ["newtab", "new-tab-page", "new-tab-page-third-party", "vivaldi-webui/startpage", "startpage"].contains(&page.split(['?', '#']).next().unwrap_or_default().trim_end_matches('/'))) && !url.starts_with("http");
    own || url.is_empty() || url == "about:blank" || url.starts_with("chrome-search://local-ntp") || url.starts_with("https://ntp.msn.com/edge/ntp")
}

fn tab(tabs: &mut BTreeMap<i32, Tab>, id: i32) -> &mut Tab {
    tabs.entry(id).or_insert_with(|| Tab { id, place: -1, at: -1, ..Default::default() })
}

fn window(windows: &mut BTreeMap<i32, Window>, id: i32) -> &mut Window {
    windows.entry(id).or_default()
}

fn replay(list: &[(u8, Vec<u8>)], ids: &Ids) -> Session {
    let mut tabs: BTreeMap<i32, Tab> = BTreeMap::new();
    let mut windows: BTreeMap<i32, Window> = BTreeMap::new();
    let mut closed: HashSet<i32> = HashSet::new();
    let mut groups: HashMap<Token, Group> = HashMap::new();
    let mut bad = 0;
    for (id, d) in list {
        let mut one = || -> Result<()> {
            match *id {
                0 => tab(&mut tabs, int(d, 4)?).window = Some(int(d, 0)?),
                2 => tab(&mut tabs, int(d, 0)?).place = int(d, 4)?,
                5 => {
                    let from = int(d, 4)?;
                    tab(&mut tabs, int(d, 0)?).pages.retain(|n, _| *n < from);
                }
                6 => {
                    let mut p = Pickle::new(d)?;
                    let (id, n) = (p.int()?, p.int()?);
                    let page = (p.text()?, p.text16().unwrap_or_default());
                    tab(&mut tabs, id).pages.insert(n, page);
                }
                7 => tab(&mut tabs, int(d, 0)?).at = int(d, 4)?,
                9 => window(&mut windows, int(d, 0)?).kind = int(d, 4)?,
                11 => prune(tab(&mut tabs, int(d, 0)?), 0, int(d, 4)?),
                12 => tab(&mut tabs, int(d, 0)?).pinned = *d.get(4).context("it's too short")? != 0,
                16 => drop(tabs.remove(&int(d, 0)?)),
                17 => {
                    let id = int(d, 0)?;
                    windows.remove(&id);
                    closed.insert(id);
                }
                n if n == ids.pruned => prune(tab(&mut tabs, int(d, 0)?), int(d, 4)?, int(d, 8)?),
                n if n == ids.group => {
                    let (id, group) = member(d)?;
                    tab(&mut tabs, id).group = group;
                }
                n if n == ids.split => {
                    let (id, split) = member(d)?;
                    tab(&mut tabs, id).split = split;
                }
                n if n == ids.about_group => {
                    let mut p = Pickle::new(d)?;
                    let token = p.token()?;
                    let (title, color) = (p.text16()?, p.int()? as u32);
                    let (_folded, saved) = (p.int(), p.int().is_ok_and(|s| s & 0xff != 0));
                    groups.insert(token, Group { title, color, saved: if saved { p.text().unwrap_or_default() } else { String::new() } });
                }
                n if n == ids.name => {
                    let mut p = Pickle::new(d)?;
                    let (id, name) = (p.int()?, p.text()?);
                    window(&mut windows, id).name = name.trim().to_string();
                }
                n if ids.extra == Some(n) => {
                    let mut p = Pickle::new(d)?;
                    let (id, extra) = (p.int()?, p.text()?);
                    tab(&mut tabs, id).extra = extra;
                }
                _ => {}
            }
            Ok(())
        };
        bad += usize::from(one().is_err());
    }
    if bad > 0 {
        crate::log::line("import", format!("{bad} of {} changes in a session file can't be read", list.len()));
    }
    let mut lost = Vec::new();
    for mut t in tabs.into_values() {
        let Some(w) = t.window.filter(|w| !closed.contains(w)) else { continue };
        // The page with the number it's at, the next one, or the last.
        let Some((url, title)) = t.pages.range(t.at..).next().or_else(|| t.pages.last_key_value()).map(|p| p.1.clone()) else {
            lost.push(t.id);
            continue;
        };
        (t.url, t.title) = (url, title.trim().to_string());
        t.pages.clear();
        window(&mut windows, w).tabs.push(t);
    }
    let mut windows: Vec<Window> = windows.into_values().filter(|w| !w.tabs.is_empty()).collect();
    for w in &mut windows {
        w.tabs.sort_by_key(|t| (t.place, t.id));
    }
    Session { windows, groups, raw: raw(list, ids), lost, older: false }
}

/// Takes `count` pages away from `from` on, and gives those after them the numbers that follow.
fn prune(t: &mut Tab, from: i32, count: i32) {
    if from < 0 || count <= 0 {
        return;
    }
    let end = from.saturating_add(count);
    if t.at >= end {
        t.at -= count;
    } else if t.at >= from {
        t.at = from - 1;
    }
    t.pages = std::mem::take(&mut t.pages).into_iter().filter(|(n, _)| *n < from || *n >= end).map(|(n, p)| (if n >= end { n - count } else { n }, p)).collect();
}

/// Counts every open tab, group and split from the end of the file to its start, where the last word on everything comes first.
fn raw(list: &[(u8, Vec<u8>)], ids: &Ids) -> (usize, usize, usize) {
    let mut gone: HashSet<(u8, i32)> = HashSet::new();
    let (mut window, mut group, mut split) = (HashMap::new(), HashMap::new(), HashMap::new());
    let mut pages: HashSet<i32> = HashSet::new();
    let mut extra: HashMap<i32, String> = HashMap::new();
    for (id, d) in list.iter().rev() {
        let Ok(first) = int(d, 0) else { continue };
        match *id {
            16 | 17 => drop(gone.insert((*id, first))),
            0 => drop(int(d, 4).map(|t| window.entry(t).or_insert(first))),
            6 => drop(int(d, 4).map(|t| pages.insert(t))),
            n if n == ids.group => drop(member(d).map(|(t, g)| group.entry(t).or_insert(g))),
            n if n == ids.split => drop(member(d).map(|(t, s)| split.entry(t).or_insert(s))),
            n if ids.extra == Some(n) => drop(Pickle::new(d).and_then(|mut p| Ok((p.int()?, p.text()?))).map(|(t, e)| extra.entry(t).or_insert(e))),
            _ => {}
        }
    }
    let live: Vec<i32> = pages.into_iter().filter(|t| !gone.contains(&(16, *t)) && window.get(t).is_some_and(|w| !gone.contains(&(17, *w)))).collect();
    if ids.extra.is_some() {
        let beside: Vec<Beside> = live.iter().map(|t| beside(extra.get(t).map_or("", String::as_str))).filter(|b| !b.panel).collect();
        let several = |of: fn(&Beside) -> Option<&String>| {
            let all: Vec<(&String, i64)> = beside.iter().filter_map(|b| Some((of(b)?, b.workspace))).collect();
            all.iter().filter(|x| all.iter().filter(|y| y == x).count() > 1).collect::<BTreeSet<_>>().len()
        };
        return (beside.len(), several(|b| b.stack.as_ref()), several(|b| b.tile.as_ref()));
    }
    let mut splits: HashMap<Token, usize> = HashMap::new();
    live.iter().filter_map(|t| split.get(t).copied().flatten()).for_each(|s| *splits.entry(s).or_default() += 1);
    let groups: BTreeSet<Token> = live.iter().filter_map(|t| group.get(t).copied().flatten()).collect();
    (live.len(), groups.len(), splits.values().filter(|n| **n > 1).count())
}

#[cfg(test)]
#[path = "moving_sessions_tests.rs"]
pub mod tests;
