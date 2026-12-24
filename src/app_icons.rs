//! Valerie's own app icons, the same ones the iPhone app has. `app.icon` takes one by name. `ios/scripts/make-icons.py` makes the pictures.
//!
//! macOS 26 and later can show every icon dark, clear or tinted (System Settings > Appearance). It does that for the icon in the app's
//! bundle, but shows one that's set while the app runs as it is, so that one is made to fit the style here.

use serde_json::{json, Value};

/// An icon's pictures: as usual, dark, and in grays for clear and tinted icons (light and dark).
#[derive(Clone, Copy)]
pub struct Icon {
    pub name: &'static str,
    pub usual: &'static [u8],
    dark: &'static [u8],
    clear: &'static [u8],
    clear_dark: &'static [u8],
}

macro_rules! picture {
    ($($part:expr),*) => { include_bytes!(concat!("../assets/icons/", $($part,)* ".png")) };
}
macro_rules! icons {
    ($($name:literal)* ; $grays:tt) => { &[$(icons!(@one $name $grays)),*] };
    (@one $name:literal shared) => { Icon { name: $name, usual: picture!($name), dark: picture!($name, "-dark"), clear: picture!("V-clear"), clear_dark: picture!("V-clear-dark") } };
    (@one $name:literal own) => { Icon { name: $name, usual: picture!($name), dark: picture!($name, "-dark"), clear: picture!($name, "-clear"), clear_dark: picture!($name, "-clear-dark") } };
}

/// The icon Valerie comes with (naming it is the same as leaving `app.icon` empty). It's in the app's bundle, so macOS styles it.
pub const USUAL: &str = "Night";
pub const USUAL_PICTURE: &[u8] = include_bytes!("../assets/icon-1024.png");
const COLORS: &[Icon] = icons!("Paper" "Ink" "Coral" "Moss" "Sky" "Butter" "Grape" "Cherry" "Bubblegum"; shared);
const FUN: &[Icon] = icons!("Compass" "Wheel" "Swoop" "Space" "Pixel" "Groovy"; own);

/// What `app.icon` asks for by name, in any case.
#[derive(Clone, Copy)]
pub enum Named {
    Usual,
    Other(&'static Icon),
}

impl Named {
    pub fn name(self) -> &'static str {
        match self {
            Named::Usual => USUAL,
            Named::Other(i) => i.name,
        }
    }
}

pub fn named(name: &str) -> Option<Named> {
    let name = name.trim();
    if name.eq_ignore_ascii_case(USUAL) {
        return Some(Named::Usual);
    }
    COLORS.iter().chain(FUN).find(|i| i.name.eq_ignore_ascii_case(name)).map(Named::Other)
}

/// A picture as a data: address for the welcome guide; None for a kind it can't show.
pub fn data_url(bytes: &[u8]) -> Option<String> {
    let mime = if bytes.starts_with(b"\x89PNG") {
        "image/png"
    } else if bytes.starts_with(&[0xff, 0xd8]) {
        "image/jpeg"
    } else {
        return None;
    };
    Some(format!("data:{mime};base64,{}", crate::mcp::base64(bytes)))
}

/// Every icon to pick from, for the welcome guide.
pub fn gallery() -> Value {
    let list = |icons: &[Icon]| icons.iter().map(|i| json!({ "name": i.name, "src": data_url(i.usual) })).collect::<Vec<_>>();
    json!({ "colors": list(COLORS), "fun": list(FUN) })
}

/// The Mac's icon style.
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub enum Style {
    #[default]
    Usual,
    Dark,
    Clear { dark: bool },
    Tinted { dark: bool, tint: [f32; 3] },
}

impl Style {
    /// From the Mac's settings: `get` reads one by its key. Macs before macOS 26 have none of the icon ones.
    pub fn read(get: impl Fn(&str) -> Option<String>) -> Style {
        let theme = get("AppleIconAppearanceTheme").unwrap_or_default();
        let dark = theme.ends_with("Dark") || (!theme.ends_with("Light") && get("AppleInterfaceStyle").is_some_and(|s| s == "Dark"));
        if theme.starts_with("Clear") {
            Style::Clear { dark }
        } else if theme.starts_with("Tinted") {
            Style::Tinted { dark, tint: tint(get) }
        } else if dark && matches!(theme.as_str(), "RegularDark" | "RegularAutomatic") {
            Style::Dark
        } else {
            Style::Usual
        }
    }
}

/// The icons' tint: one of the Mac's colors, one of the user's own, or else the accent color.
fn tint(get: impl Fn(&str) -> Option<String>) -> [f32; 3] {
    let name = get("AppleIconAppearanceTintColor").unwrap_or_default();
    if name == "Other" {
        let own: Vec<f32> = get("AppleIconAppearanceCustomTintColor").unwrap_or_default().split_whitespace().filter_map(|n| n.parse().ok()).collect();
        if let [r, g, b, ..] = own[..] {
            return [r, g, b].map(|c| c.clamp(0.0, 1.0));
        }
    }
    let accent = get("AppleAccentColor").unwrap_or_default();
    let rgb: [u8; 3] = match (name.as_str(), accent.as_str()) {
        ("Graphite", _) | ("", "-1") => [162, 162, 167],
        ("Red", _) | ("", "0") => [255, 63, 79],
        ("Orange", _) | ("", "1") => [255, 148, 36],
        ("Yellow", _) | ("", "2") => [252, 215, 0],
        ("Green", _) | ("", "3") => [0, 217, 85],
        ("Purple", _) | ("", "5") => [239, 54, 244],
        ("Pink", _) | ("", "6") => [255, 50, 107],
        _ => [0, 159, 253],
    };
    rgb.map(|c| c as f32 / 255.0)
}

/// How to color a picture's grays: `from` where it's as dark as `lo`, `to` where it's as light as `hi`.
#[derive(Debug, PartialEq)]
pub struct Recolor {
    from: [f32; 3],
    to: [f32; 3],
    lo: f32,
    hi: f32,
    curve: f32,
}

impl Recolor {
    /// `pixels` are RGBA, with the colors already multiplied by the alpha.
    pub fn apply(&self, pixels: &mut [u8]) {
        for p in pixels.chunks_exact_mut(4).filter(|p| p[3] > 0) {
            let a = p[3] as f32;
            let gray = (0.299 * p[0] as f32 + 0.587 * p[1] as f32 + 0.114 * p[2] as f32) / a;
            let k = ((gray - self.lo) / (self.hi - self.lo)).clamp(0.0, 1.0).powf(self.curve);
            for (i, c) in p[..3].iter_mut().enumerate() {
                *c = ((self.from[i] + (self.to[i] - self.from[i]) * k) * a).round() as u8;
            }
        }
    }
}

const WHITE: [f32; 3] = [1.0; 3];
/// The darkest part of a dark tinted icon.
const NIGHT: [f32; 3] = [0.11; 3];

/// One of Valerie's icons in a style. The numbers follow what macOS draws for the same icon in an app's bundle.
pub fn styled(icon: &Icon, style: Style) -> (&'static [u8], Option<Recolor>) {
    match style {
        Style::Usual => (icon.usual, None),
        Style::Dark => (icon.dark, None),
        Style::Clear { dark: false } => (icon.clear, None),
        Style::Clear { dark: true } => (icon.clear_dark, None),
        Style::Tinted { dark: false, tint } => (icon.clear, Some(Recolor { from: tint, to: WHITE, lo: 0.5, hi: 1.0, curve: 1.4 })),
        Style::Tinted { dark: true, tint } => (icon.clear_dark, Some(Recolor { from: NIGHT, to: tint, lo: 0.13, hi: 0.92, curve: 1.0 })),
    }
}

/// The user's own picture has no other looks, so clear makes it gray and tinted colors its grays.
pub fn own_styled(style: Style) -> Option<Recolor> {
    let (from, to) = match style {
        Style::Usual | Style::Dark => return None,
        Style::Clear { .. } => ([0.0; 3], WHITE),
        Style::Tinted { dark: false, tint } => (tint.map(|c| c * 0.55), WHITE),
        Style::Tinted { dark: true, tint } => (NIGHT, tint),
    };
    Some(Recolor { from, to, lo: 0.0, hi: 1.0, curve: 1.0 })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn style(settings: &[(&str, &str)]) -> Style {
        Style::read(|k| settings.iter().find(|(n, _)| *n == k).map(|(_, v)| v.to_string()))
    }

    #[test]
    fn icons_are_found_by_name() {
        assert_eq!(named(" wheel ").map(|i| i.name()), Some("Wheel"));
        assert_eq!(named("night").map(|i| i.name()), Some("Night"));
        assert!(named("").is_none() && named("~/Pictures/wheel.png").is_none());
        let g = gallery();
        assert_eq!((g["colors"].as_array().unwrap().len(), g["fun"].as_array().unwrap().len()), (9, 6));
        assert!(g["fun"][0]["src"].as_str().unwrap().starts_with("data:image/png;base64,"));
    }

    #[test]
    fn the_phone_has_the_same_icons() {
        let phone = include_str!("../ios/ValerieKit/Sources/ValerieUI/Views/IconView.swift");
        for (line, icons) in [("static let colors", COLORS), ("static let fun", FUN)] {
            let list = phone.lines().find(|l| l.contains(line)).unwrap();
            let names: Vec<&str> = list.split('"').skip(1).step_by(2).filter(|n| *n != USUAL).collect();
            assert_eq!(names, icons.iter().map(|i| i.name).collect::<Vec<_>>());
        }
    }

    #[test]
    fn the_macs_icon_style_is_read() {
        let (theme, mode) = ("AppleIconAppearanceTheme", "AppleInterfaceStyle");
        assert_eq!(style(&[]), Style::Usual);
        assert_eq!(style(&[(mode, "Dark")]), Style::Usual, "without an icon style, dark mode leaves icons alone");
        assert_eq!(style(&[(theme, "RegularDark")]), Style::Dark);
        assert_eq!(style(&[(theme, "RegularAutomatic")]), Style::Usual);
        assert_eq!(style(&[(theme, "RegularAutomatic"), (mode, "Dark")]), Style::Dark);
        assert_eq!(style(&[(theme, "ClearLight"), (mode, "Dark")]), Style::Clear { dark: false });
        assert_eq!(style(&[(theme, "ClearAutomatic"), (mode, "Dark")]), Style::Clear { dark: true });
        let red = [255.0 / 255.0, 63.0 / 255.0, 79.0 / 255.0];
        assert_eq!(style(&[(theme, "TintedDark"), ("AppleAccentColor", "0")]), Style::Tinted { dark: true, tint: red });
        assert_eq!(style(&[(theme, "TintedLight"), ("AppleIconAppearanceTintColor", "Red"), ("AppleAccentColor", "3")]), Style::Tinted { dark: false, tint: red });
        let own = [(theme, "TintedLight"), ("AppleIconAppearanceTintColor", "Other"), ("AppleIconAppearanceCustomTintColor", "0.9 0.5 0.1 1")];
        assert_eq!(style(&own), Style::Tinted { dark: false, tint: [0.9, 0.5, 0.1] });
    }

    /// Against pixels of an icon that macOS 27 tinted itself: a gray in the clear icon, and what it became.
    #[test]
    fn tinting_matches_the_system() {
        let tint = [0.9, 0.5, 0.1];
        let cases: [(bool, u8, [i32; 3]); 6] =
            [(false, 140, [242, 133, 13]), (false, 164, [239, 159, 66]), (false, 183, [246, 180, 95]), (true, 50, [60, 44, 29]), (true, 135, [121, 78, 35]), (true, 235, [226, 137, 47])];
        for (dark, gray, want) in cases {
            let mut px = [gray, gray, gray, 255];
            styled(&FUN[0], Style::Tinted { dark, tint }).1.unwrap().apply(&mut px);
            assert!(px.iter().zip(want).all(|(a, b)| (*a as i32 - b).abs() <= 25), "{gray} became {px:?}, not {want:?}");
        }
        let mut half = [64, 64, 64, 128];
        own_styled(Style::Tinted { dark: false, tint }).unwrap().apply(&mut half);
        assert!(half[3] == 128 && half[..3].iter().all(|c| *c <= 128), "colors stay multiplied by the alpha");
    }
}
