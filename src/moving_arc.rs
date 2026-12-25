//! Reads Arc's sidebar (StorableSidebar.json) into the common form of moving.rs.
//!
//! The file is one tree cut into a flat list: each thing has an id, its parent's id and its children's ids. Spaces and
//! favorites name the containers at the top. Reading follows the children down; the count at the end follows the parents up,
//! so a mistake in one of them shows as a difference.
use crate::config::Theme;
use crate::moving::{Count, Found, FoundSpace, Item, Left};
use crate::moving_chromium as chromium;
use anyhow::{anyhow, Context, Result};
use serde_json::Value;
use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};

const MAX_DEPTH: usize = 200;
const MAIN: &str = "Default";

pub fn folder() -> Option<PathBuf> {
    if let Some(p) = crate::moving::test_folder("arc") {
        return Some(p);
    }
    Some(dirs::home_dir()?.join("Library/Application Support/Arc"))
}

pub fn user_data(root: &Path) -> PathBuf {
    root.join("User Data")
}

fn text(v: &Value, key: &str) -> String {
    v[key].as_str().unwrap_or_default().trim().to_string()
}

/// Swift writes a dictionary with other keys than strings as a list: key, value, key, value.
fn pairs(v: &Value) -> impl Iterator<Item = (&Value, &Value)> {
    v.as_array().map(Vec::as_slice).unwrap_or_default().chunks_exact(2).map(|c| (&c[0], &c[1]))
}

/// The folder of the profile that a space or a list of favorites uses.
fn profile_key(v: &Value) -> String {
    v.pointer("/custom/_0/directoryBasename").and_then(Value::as_str).unwrap_or(MAIN).to_string()
}

struct Reader<'a> {
    items: HashMap<&'a str, &'a Value>,
    seen: HashSet<&'a str>,
    left: Vec<Left>,
}

impl<'a> Reader<'a> {
    fn children(&mut self, id: &'a str, depth: usize) -> Vec<Item> {
        let kids: Vec<&'a str> = self.items.get(id).and_then(|i| i["childrenIds"].as_array()).into_iter().flatten().filter_map(Value::as_str).collect();
        kids.into_iter().flat_map(|k| self.item(k, depth + 1)).collect()
    }

    fn item(&mut self, id: &'a str, depth: usize) -> Vec<Item> {
        let Some(&item) = self.items.get(id) else { return Vec::new() };
        if depth > MAX_DEPTH || !self.seen.insert(id) {
            return Vec::new();
        }
        let data = &item["data"];
        let named = text(item, "title");
        if data["tab"].is_object() {
            let (url, title) = (text(&data["tab"], "savedURL"), text(&data["tab"], "savedTitle"));
            let shown = if named.is_empty() { title.clone() } else { named.clone() };
            if let Some(why) = chromium::no_page(&url, "arc") {
                self.left.push(Left::new("tab", if shown.is_empty() { url } else { shown }, why));
                return Vec::new();
            }
            let name = (!named.is_empty() && named != title).then_some(named);
            return vec![Item::Tab { id: id.into(), url, title: shown, name }];
        }
        if data["list"].is_object() {
            return vec![Item::Folder { id: id.into(), name: if named.is_empty() { "Folder".into() } else { named }, children: self.children(id, depth) }];
        }
        if data["splitView"].is_object() {
            return vec![Item::Split { id: id.into(), children: self.children(id, depth) }];
        }
        if data["itemContainer"].is_object() {
            return self.children(id, depth);
        }
        // Arc's own first-run page isn't anybody's.
        if !data["welcomeToArc"].is_object() {
            let kind = data.as_object().and_then(|d| d.keys().next()).map_or("item", String::as_str);
            let kind = if kind.to_lowercase().contains("easel") { "Easel".to_string() } else { format!("Arc's own kind of item ({kind})") };
            self.left.push(Left::new("other", if named.is_empty() { kind.clone() } else { named }, format!("{kind}: only Arc can open it")));
        }
        self.children(id, depth)
    }
}

pub fn read(root: &Path, key: Option<&chromium::Key>) -> Result<Found> {
    let file = root.join("StorableSidebar.json");
    let json: Value = serde_json::from_slice(&std::fs::read(&file).context("Valerie couldn't open Arc's sidebar")?).context("Arc's sidebar file is damaged")?;
    let mut found = sidebar(&json)?;
    let data = user_data(root);
    let names = chromium::profile_names(&data);
    let mut keys: Vec<String> = vec![MAIN.into()];
    for k in found.spaces.iter().map(|s| &s.profile).chain(found.favorites.iter().map(|f| &f.0)) {
        if !keys.contains(k) {
            keys.push(k.clone());
        }
    }
    // A profile that no space uses can still have bookmarks and logins.
    for k in chromium::profile_folders(&data) {
        if !keys.contains(&k) && (data.join(&k).join("Login Data").is_file() || data.join(&k).join("Bookmarks").is_file()) {
            keys.push(k);
        }
    }
    for k in &keys {
        let named = names.get(k).filter(|n| !chromium::is_stock_name(n)).cloned();
        let space = found.spaces.iter().find(|s| s.profile == *k && !s.name.is_empty()).map(|s| s.name.clone());
        let name = named.or(space).unwrap_or_else(|| "Personal".into());
        found.profiles.push((k.clone(), name));
    }
    chromium::fill(&mut found, &data, key);
    let boosts = std::fs::read_dir(root.join("boosts")).into_iter().flatten().flatten().filter(|e| !e.file_name().to_string_lossy().starts_with('.')).count();
    if boosts > 0 {
        found.left.push(Left::new("boost", "Your Arc Boosts", "Boosts only work in Arc. Valerie has boosts of its own, so they can be made again"));
    }
    Ok(found)
}

fn sidebar(json: &Value) -> Result<Found> {
    let c = json
        .pointer("/sidebar/containers")
        .and_then(Value::as_array)
        .into_iter()
        .flatten()
        .find(|c| c["spaces"].is_array() && c["items"].is_array())
        .ok_or_else(|| anyhow!("Arc's sidebar file has no spaces in it"))?;
    let items: HashMap<&str, &Value> = pairs(&c["items"]).filter_map(|(k, v)| Some((k.as_str()?, v))).collect();
    let mut found = Found { browser: "arc".into(), ..Default::default() };
    let mut r = Reader { items, seen: HashSet::new(), left: Vec::new() };
    let mut tops: Vec<&str> = Vec::new();

    for (profile, id) in pairs(&c["topAppsContainerIDs"]) {
        if let Some(id) = id.as_str() {
            tops.push(id);
            found.favorites.push((profile_key(profile), r.item(id, 0)));
        }
    }
    let spaces: Vec<&Value> = pairs(&c["spaces"]).map(|(_, s)| s).collect();
    for s in &spaces {
        let mut lists = [Vec::new(), Vec::new()];
        for (which, id) in pairs(&s["containerIDs"]) {
            let (Some(which), Some(id)) = (which.as_str(), id.as_str()) else { continue };
            let Some(n) = ["pinned", "unpinned"].iter().position(|w| *w == which) else { continue };
            tops.push(id);
            lists[n].extend(r.item(id, 0));
        }
        let [pinned, open] = lists;
        let look = &s["customInfo"];
        found.spaces.push(FoundSpace { id: text(s, "id"), name: text(s, "title"), profile: profile_key(&s["profile"]), icon: icon(&look["iconType"]), theme: theme(&look["windowTheme"]), pinned, open });
    }

    // The other way: from each tab up to a container that something shows.
    let tops: HashSet<&str> = tops.into_iter().collect();
    let shown = |id: &str| {
        let mut at = id;
        for _ in 0..=MAX_DEPTH + 1 {
            if tops.contains(at) {
                return true;
            }
            match r.items.get(at).and_then(|i| i["parentID"].as_str()) {
                Some(p) => at = p,
                None => return false,
            }
        }
        false
    };
    let mut raw = Count { spaces: spaces.len(), ..Default::default() };
    for (id, i) in &r.items {
        let kind = if i["data"]["tab"].is_object() { &mut raw.tabs } else if i["data"]["list"].is_object() { &mut raw.folders } else if i["data"]["splitView"].is_object() { &mut raw.splits } else { continue };
        // An item says which folder it's in, and the folder says what's in it. Where they disagree, the folder decides, as in
        // Arc, and a tab that is in none of them is on the list of what's left.
        let read = r.seen.contains(id);
        if read {
            *kind += 1;
            if !shown(id) {
                crate::log::line("import", "arc: an item is in a folder that it doesn't name");
            }
        } else if i["data"]["tab"].is_object() {
            *kind += 1;
            r.left.push(Left::new("tab", { let t = text(&i["data"]["tab"], "savedTitle"); if t.is_empty() { text(&i["data"]["tab"], "savedURL") } else { t } }, "Arc keeps it in its files but shows it in no space"));
        } else if shown(id) {
            crate::log::line("import", "arc: a folder or split isn't in the folder that it names");
        }
    }
    found.raw = raw;
    found.left = r.left;
    Ok(found)
}

fn icon(v: &Value) -> Option<String> {
    if let Some(e) = v["emoji_v2"].as_str().or_else(|| v["emoji"].as_str()).filter(|e| !e.is_empty()) {
        return Some(e.to_string());
    }
    if let Some(e) = v["emoji"].as_u64().and_then(|n| char::from_u32(n as u32)) {
        return Some(e.to_string());
    }
    symbol(v["icon"].as_str()?)
}

/// A sign for one of the pictures that browsers offer for a space, by its name.
pub fn symbol(name: &str) -> Option<String> {
    const ICONS: &[(&str, &str)] = &[
        ("planet", "🪐"), ("bookmark", "🔖"), ("book", "📖"), ("flash", "⚡"), ("star", "★"), ("heart", "♥"), ("home", "🏠"), ("briefcase", "💼"), ("work", "💼"), ("school", "🎓"), ("bulb", "💡"), ("code", "⌨"), ("terminal", "⌨"),
        ("musical", "🎵"), ("music", "🎵"), ("game", "🎮"), ("card", "💳"), ("cart", "🛒"), ("bag", "🛍"), ("airplane", "✈"), ("car", "🚗"), ("camera", "📷"), ("film", "🎬"), ("video", "🎬"), ("mail", "✉"), ("chat", "💬"),
        ("calendar", "📅"), ("leaf", "🍃"), ("flower", "🌸"), ("moon", "🌙"), ("sun", "☀"), ("cloud", "☁"), ("rocket", "🚀"), ("flame", "🔥"), ("fire", "🔥"), ("water", "💧"), ("paw", "🐾"), ("fish", "🐟"),
        ("pizza", "🍕"), ("cafe", "☕"), ("beer", "🍺"), ("restaurant", "🍴"), ("fitness", "🏋"), ("football", "⚽"), ("basketball", "🏀"), ("medkit", "⚕"), ("people", "👥"), ("person", "👤"), ("cash", "💵"),
        ("card", "💳"), ("stats", "📈"), ("trending", "📈"), ("build", "🔧"), ("construct", "🔧"), ("hammer", "🔨"), ("palette", "🎨"), ("brush", "🖌"), ("pencil", "✎"), ("newspaper", "📰"), ("document", "📄"),
        ("folder", "📁"), ("globe", "🌐"), ("earth", "🌍"), ("map", "🗺"), ("key", "🔑"), ("lock", "🔒"), ("bug", "🐞"), ("skull", "💀"), ("triangle", "▲"), ("square", "■"), ("ellipse", "●"), ("circle", "●"),
        ("house", "🏠"), ("graduationcap", "🎓"), ("bolt", "⚡"), ("lightbulb", "💡"), ("envelope", "✉"), ("message", "💬"), ("bubble", "💬"), ("paintbrush", "🖌"), ("paintpalette", "🎨"), ("wrench", "🔧"), ("drop", "💧"),
        ("chart", "📈"), ("creditcard", "💳"), ("dollarsign", "💵"), ("photo", "📷"), ("play", "🎬"), ("tv", "🎬"), ("dumbbell", "🏋"), ("cup", "☕"), ("fork", "🍴"), ("tray", "📁"), ("ladybug", "🐞"), ("cross", "⚕"), ("sparkle", "✨"),
        ("doc", "📄"), ("tree", "🌳"), ("snowflake", "❄"), ("mountain", "⛰"), ("eye", "👁"), ("bell", "🔔"), ("tag", "🏷"), ("pin", "📌"), ("wand", "🪄"), ("puzzlepiece", "🧩"), ("shield", "🛡"),
        ("diamond", "◆"), ("infinite", "∞"), ("cube", "🧊"), ("gift", "🎁"), ("trophy", "🏆"), ("ribbon", "🎗"), ("flag", "⚑"), ("bed", "🛏"), ("baby", "🍼"),
        ("american", "🏈"), ("baseball", "⚾"), ("basket", "🧺"), ("call", "📞"), ("checkbox", "☑"), ("coins", "💵"), ("cutlery", "🍴"), ("egg", "🥚"), ("extension", "🧩"), ("fast", "🍔"), ("flask", "🧪"), ("ice", "🍦"),
        ("image", "🖼"), ("inbox", "📥"), ("lightning", "⚡"), ("location", "📍"), ("logo-rss", "📰"), ("logo-usd", "💵"), ("megaphone", "📣"), ("navigate", "🧭"), ("nuclear", "☢"), ("page", "📄"), ("present", "🎁"),
        ("shirt", "👕"), ("tada", "🎉"), ("ticket", "🎫"), ("time", "🕐"), ("trash", "🗑"), ("volume", "🔊"), ("wallet", "👛"), ("warning", "⚠"), ("weight", "🏋"), ("grid", "▦"), ("layers", "▤"),
    ];
    let name = name.to_lowercase();
    ICONS.iter().find(|(n, _)| name.starts_with(n)).map(|(_, i)| i.to_string())
}

pub type Rgb = [f64; 3];

fn rgb(v: &Value) -> Option<Rgb> {
    let c = |k: &str| v[k].as_f64().map(|n| n.clamp(0.0, 1.0));
    Some([c("red")?, c("green")?, c("blue")?])
}

fn hex(c: Rgb) -> String {
    format!("#{:02x}{:02x}{:02x}", (c[0] * 255.0).round() as u8, (c[1] * 255.0).round() as u8, (c[2] * 255.0).round() as u8)
}

fn mix(a: Rgb, b: Rgb, t: f64) -> Rgb {
    [0, 1, 2].map(|i| a[i] + (b[i] - a[i]) * t)
}

fn light(c: Rgb) -> f64 {
    let l = c.map(|v| if v <= 0.04045 { v / 12.92 } else { ((v + 0.055) / 1.055).powf(2.4) });
    0.2126 * l[0] + 0.7152 * l[1] + 0.0722 * l[2]
}

fn contrast(a: Rgb, b: Rgb) -> f64 {
    let (x, y) = (light(a), light(b));
    (x.max(y) + 0.05) / (x.min(y) + 0.05)
}

/// The first value named `key`, however deep.
fn deep<'a>(v: &'a Value, key: &str) -> Option<&'a Value> {
    match v {
        Value::Object(m) => m.get(key).or_else(|| m.values().find_map(|x| deep(x, key))),
        Value::Array(a) => a.iter().find_map(|x| deep(x, key)),
        _ => None,
    }
}

/// Arc's colors for a space, with text that can be read on them.
fn theme(v: &Value) -> Option<Theme> {
    let background = v.get("background")?;
    let base: Vec<Rgb> = match deep(background, "baseColors").and_then(Value::as_array) {
        Some(all) => all.iter().filter_map(rgb).collect(),
        None => deep(background, "color").and_then(|c| rgb(c).or_else(|| deep(c, "color").and_then(rgb))).or_else(|| deep(background, "blendedSingleColor").and_then(|c| deep(c, "color")).and_then(rgb)).into_iter().collect(),
    };
    let first = *base.first()?;
    let is_light = match deep(background, "contentOverBackgroundAppearance").and_then(Value::as_str) {
        Some("dark") => false,
        Some("light") => true,
        _ => light(first) > 0.3,
    };
    let accent = v.pointer("/primaryColorPalette/midTone").and_then(rgb).unwrap_or(first);
    let words = v.pointer(if is_light { "/semanticColorPalette/appearanceBased/light/title" } else { "/semanticColorPalette/appearanceBased/dark/title" }).and_then(rgb);
    Some(look(&base, is_light, deep(background, "intensityFactor").and_then(Value::as_f64), accent, words))
}

/// A theme from another browser's colors for a space, with text that can be read on it. `is_light` None: as the color is.
pub fn colors(base: &[Rgb], is_light: Option<bool>, strength: Option<f64>) -> Option<Theme> {
    let first = *base.first()?;
    Some(look(base, is_light.unwrap_or(light(first) > 0.3), strength, first, None))
}

fn look(base: &[Rgb], is_light: bool, strength: Option<f64>, accent: Rgb, words: Option<Rgb>) -> Theme {
    let (paper, ink): (Rgb, Rgb) = if is_light { ([1.0; 3], [0.0; 3]) } else { ([0.05, 0.045, 0.065], [1.0; 3]) };
    let strength = strength.unwrap_or(0.6).clamp(0.0, 1.0);
    let ground: Vec<Rgb> = base.iter().take(3).map(|c| mix(paper, *c, if is_light { 0.2 + 0.45 * strength } else { 0.15 + 0.25 * strength })).collect();
    let reads = |mut c: Rgb, least: f64| {
        for _ in 0..40 {
            if ground.iter().all(|g| contrast(c, *g) >= least) {
                break;
            }
            c = mix(c, ink, 0.12);
        }
        c
    };
    let mut background: Vec<String> = ground.iter().map(|c| hex(*c)).collect();
    if background.len() == 1 {
        background.push(background[0].clone());
    }
    Theme { mode: if is_light { "light" } else { "dark" }.into(), background, accent: hex(reads(accent, 3.0)), foreground: Some(hex(reads(words.unwrap_or(ink), 7.0))) }
}

#[cfg(test)]
#[path = "moving_arc_tests.rs"]
pub mod tests;
