//! Bangs: "!gh next.js" in the command bar searches GitHub at once, without a stop at a search engine
//! (`command_bar.bangs`, `bangs`). The built-in list is assets/bangs.zip, written by scripts/update-bangs.py.
use crate::config::Config;
use std::io::Read;
use std::sync::OnceLock;

/// Where a bang goes.
#[derive(Debug, Clone, PartialEq)]
pub struct Bang {
    pub name: String,
    /// The search address, with %s where the words go. "=site:x.org %s" is a search with your own engine.
    url: String,
    /// The page for a bang without words, if it isn't the site's start page.
    home: Option<String>,
}

/// The built-in list, unpacked the first time a bang is typed.
fn list() -> &'static str {
    static LIST: OnceLock<String> = OnceLock::new();
    LIST.get_or_init(|| {
        let mut text = String::new();
        let zip = zip::ZipArchive::new(std::io::Cursor::new(&include_bytes!("../assets/bangs.zip")[..]));
        if let Ok(mut zip) = zip {
            let _ = zip.by_name("bangs.txt").map(|mut f| f.read_to_string(&mut text));
        }
        text
    })
}

/// The bang called `word` (without its "!"): yours, a site from `site_search` by keyword, else a built-in one.
pub fn find(word: &str, config: &Config) -> Option<Bang> {
    let word = word.to_lowercase();
    if let Some((_, own)) = config.bangs.iter().find(|(name, _)| name.trim_start_matches('!').to_lowercase() == word) {
        let url = own.clone().filter(|u| u.starts_with("http"))?;
        return Some(Bang { name: crate::filters::host_of(&url).trim_start_matches("www.").to_string(), url, home: None });
    }
    let site = config.site_search.iter().filter_map(|(name, s)| Some((name, s.as_ref()?))).find(|(_, s)| s.keywords.iter().any(|k| k.to_lowercase() == word));
    if let Some((name, s)) = site {
        return Some(Bang { name: name.clone(), url: s.url.clone(), home: None });
    }
    list().lines().find_map(|line| {
        let mut parts = line.split('\t');
        parts.next()?.split(' ').any(|n| n == word).then_some(())?;
        Some(Bang { name: parts.next()?.into(), url: parts.next()?.into(), home: parts.next().map(str::to_string) })
    })
}

/// The bang in what was typed, at its start or its end, and the other words.
fn split(text: &str, config: &Config) -> Option<(Bang, String)> {
    let words: Vec<&str> = text.split_whitespace().collect();
    [0, words.len().checked_sub(1)?].into_iter().find_map(|i| {
        let bang = find(words[i].strip_prefix('!').filter(|w| !w.is_empty())?, config)?;
        let rest: Vec<&str> = words.iter().enumerate().filter(|(n, _)| *n != i).map(|(_, w)| *w).collect();
        Some((bang, rest.join(" ")))
    })
}

/// Where what was typed goes, if there's a bang in it.
pub fn address(text: &str, config: &Config) -> Option<String> {
    if !config.command_bar.bangs || !text.contains('!') {
        return None;
    }
    let (bang, words) = split(text, config)?;
    if words.is_empty() && bang.url.contains("%s") {
        let start = || url::Url::parse(&bang.url.replace("%s", "")).ok()?.join("/").ok().map(String::from);
        return bang.home.or_else(start);
    }
    // A plus is a space only after the question mark; names like t3dotgg/unduck keep their slash.
    let encoded = |after_question_mark: bool, words: &str| {
        let s: String = url::form_urlencoded::byte_serialize(words.as_bytes()).collect();
        if after_question_mark { s } else { s.replace('+', "%20").replace("%2F", "/") }
    };
    Some(match bang.url.strip_prefix('=') {
        Some(search) => config.search_engine.replace("%s", &encoded(true, &search.replace("%s", &words))),
        None => bang.url.replace("%s", &encoded(bang.url.split("%s").next().is_some_and(|before| before.contains('?')), &words)),
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn config(own: &str) -> Config {
        Config::parse(own).expect("a valid config")
    }

    #[test]
    fn the_phone_has_the_same_list() {
        let phones = include_bytes!("../ios/ValerieKit/Sources/ValerieUI/Resources/bangs.zip");
        assert!(phones[..] == include_bytes!("../assets/bangs.zip")[..], "run scripts/update-bangs.py, which writes both");
    }

    #[test]
    fn a_bang_goes_straight_to_its_site() {
        let c = config("search_engine: 'https://duckduckgo.com/?q=%s'");
        let to = |t: &str| address(t, &c);
        assert_eq!(to("!npm left pad").as_deref(), Some("https://www.npmjs.com/search?q=left+pad"));
        assert_eq!(to("left pad !NPM"), to("!npm left pad"));
        assert_eq!(to("!t3 why is the sky blue?").as_deref(), Some("https://www.t3.chat/new?q=why+is+the+sky+blue%3F"));
        assert_eq!(to("!ghr t3dotgg/unduck").as_deref(), Some("https://github.com/t3dotgg/unduck"));
        assert_eq!(to("!cws dark mode").as_deref(), Some("https://chromewebstore.google.com/search/dark%20mode"));
        assert_eq!(to("!gh").as_deref(), Some("https://github.com/"));
        assert_eq!(to("!4chan cats").as_deref(), Some("https://duckduckgo.com/?q=cats+site%3A4chan.org"));
    }

    #[test]
    fn other_exclamation_marks_are_words() {
        let c = config("");
        for t in ["hello world!", "css !important", "what does !g mean", "!", "! make the text bigger", "wow !!", "!= in rust", "next.js"] {
            assert_eq!(address(t, &c), None, "{t}");
        }
    }

    #[test]
    fn yours_come_first_and_can_be_turned_off() {
        let c = config("bangs: { gh: 'https://git.example.com/find?q=%s', mail: 'https://mail.example.com/', yt: null }\nsite_search: { Notes: { keywords: [notes], url: 'https://notes.example.com/%s' } }");
        assert_eq!(address("!gh a", &c).as_deref(), Some("https://git.example.com/find?q=a"));
        assert_eq!(address("!mail", &c).as_deref(), Some("https://mail.example.com/"));
        assert_eq!(address("!notes a b", &c).as_deref(), Some("https://notes.example.com/a%20b"));
        assert_eq!(address("!yt a", &c), None);
        assert_eq!(address("!gh a", &config("command_bar: { bangs: false }")), None);
    }

    #[test]
    fn the_list_is_whole() {
        assert!(list().lines().count() > 10_000);
        assert!(list().lines().all(|l| l.split('\t').nth(2).is_some_and(|u| u.contains("%s") && (u.starts_with("http") || u.starts_with('=')))));
    }
}
