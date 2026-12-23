//! The regular expressions that ad-blocking lists use: read once, then matched here or written as the simpler expressions
//! that WebKit's content rules take (no choices, no counts, no \d). Look-arounds and back-references aren't read at all.

/// Characters an item takes, one bit each (ASCII only: addresses are).
type Set = u128;
const ANY: Set = !0;
const DIGIT: Set = range(b'0', b'9');
const WORD: Set = DIGIT | range(b'a', b'z') | range(b'A', b'Z') | bit(b'_');
const SPACE: Set = bit(b' ') | bit(b'\t') | bit(b'\n') | bit(b'\r');

const fn bit(c: u8) -> Set {
    1u128 << (c & 127)
}

const fn range(a: u8, b: u8) -> Set {
    let (mut s, mut c) = (0, a);
    while c <= b {
        s |= bit(c);
        c += 1;
    }
    s
}

#[derive(Clone, Debug, PartialEq)]
enum Item {
    One(Set),
    Group(Vec<Vec<Node>>),
    Start,
    End,
}

#[derive(Clone, Debug, PartialEq)]
struct Node {
    item: Item,
    min: u32,
    max: Option<u32>,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Regex {
    choices: Vec<Vec<Node>>,
}

impl Regex {
    /// None for anything beyond plain characters, sets, groups, choices, counts and anchors.
    pub fn parse(source: &str, match_case: bool) -> Option<Regex> {
        let mut p = Parser { s: source.as_bytes(), i: 0, fold: !match_case, depth: 0 };
        let choices = p.choices()?;
        (p.i == p.s.len()).then_some(Regex { choices })
    }

    /// Whether it fits anywhere in `text`. Gives up (false) on an expression that would take too long.
    pub fn is_match(&self, text: &str) -> bool {
        let mut budget = 200_000;
        let t = text.as_bytes();
        (0..=t.len()).any(|at| self.choices.iter().any(|c| run(c, 0, 0, t, at, &mut budget, &mut |_, _| true)))
    }

    /// The same expression in WebKit's words, as several when it holds choices. None if WebKit can't say it.
    pub fn for_webkit(&self) -> Option<Vec<String>> {
        let mut out = Vec::new();
        for c in &self.choices {
            for (parts, fixed) in write_all(c, 24)? {
                // WebKit takes "^" only first and "$" only last, and nothing that fits an empty address.
                let inner = parts.strip_prefix('^').unwrap_or(&parts);
                let inner = inner.strip_suffix('$').filter(|i| !i.ends_with('\\')).unwrap_or(inner);
                let bare = inner.replace("\\^", "").replace("\\$", "").replace("[^", "[");
                if !fixed || bare.contains(['^', '$']) || parts.len() > 600 {
                    return None;
                }
                out.push(parts);
            }
        }
        (out.len() <= 24).then_some(out)
    }
}

struct Parser<'a> {
    s: &'a [u8],
    i: usize,
    fold: bool,
    depth: u32,
}

impl Parser<'_> {
    fn choices(&mut self) -> Option<Vec<Vec<Node>>> {
        self.depth += 1;
        if self.depth > 12 {
            return None;
        }
        let mut all = vec![Vec::new()];
        while let Some(&c) = self.s.get(self.i) {
            match c {
                b')' => break,
                b'|' => {
                    self.i += 1;
                    all.push(Vec::new());
                }
                _ => {
                    let item = self.item()?;
                    let (min, max) = self.count()?;
                    if matches!(item, Item::Start | Item::End) && (min, max) != (1, Some(1)) {
                        return None;
                    }
                    all.last_mut()?.push(Node { item, min, max });
                }
            }
        }
        self.depth -= 1;
        Some(all)
    }

    fn item(&mut self) -> Option<Item> {
        let c = self.s[self.i];
        self.i += 1;
        Some(match c {
            b'^' => Item::Start,
            b'$' => Item::End,
            b'.' => Item::One(ANY),
            b'(' => {
                if self.s.get(self.i) == Some(&b'?') {
                    if self.s.get(self.i + 1) != Some(&b':') {
                        return None;
                    }
                    self.i += 2;
                }
                let inner = self.choices()?;
                if self.s.get(self.i) != Some(&b')') {
                    return None;
                }
                self.i += 1;
                Item::Group(inner)
            }
            b'[' => Item::One(self.set()?),
            b'\\' => Item::One(self.escape()?),
            b'*' | b'+' | b'?' | b'{' => return None,
            c if c.is_ascii() => Item::One(self.letter(c)),
            _ => return None,
        })
    }

    fn letter(&self, c: u8) -> Set {
        if self.fold { bit(c.to_ascii_lowercase()) | bit(c.to_ascii_uppercase()) } else { bit(c) }
    }

    fn escape(&mut self) -> Option<Set> {
        let c = *self.s.get(self.i)?;
        self.i += 1;
        Some(match c {
            b'd' => DIGIT,
            b'D' => !DIGIT,
            b'w' => WORD,
            b'W' => !WORD,
            b's' => SPACE,
            b'S' => !SPACE,
            b'x' => {
                let hex = std::str::from_utf8(self.s.get(self.i..self.i + 2)?).ok()?;
                self.i += 2;
                self.letter(u8::from_str_radix(hex, 16).ok().filter(u8::is_ascii)?)
            }
            // \b, \1, \u… and the rest say something else.
            c if c.is_ascii_alphanumeric() || !c.is_ascii() => return None,
            c => bit(c),
        })
    }

    fn set(&mut self) -> Option<Set> {
        let not = self.s.get(self.i) == Some(&b'^');
        self.i += not as usize;
        let mut out: Set = 0;
        loop {
            let c = *self.s.get(self.i)?;
            self.i += 1;
            let one = match c {
                b']' => break,
                b'\\' => {
                    let s = self.escape()?;
                    out |= s;
                    if s.count_ones() > 2 { continue }
                    self.s[self.i - 1]
                }
                c if c.is_ascii() => c,
                _ => return None,
            };
            if self.s.get(self.i) == Some(&b'-') && self.s.get(self.i + 1).is_some_and(|n| *n != b']') {
                let mut end = *self.s.get(self.i + 1)?;
                self.i += 2;
                if end == b'\\' {
                    end = *self.s.get(self.i)?;
                    self.i += 1;
                }
                if end < one || !end.is_ascii() {
                    return None;
                }
                for x in one..=end {
                    out |= self.letter(x);
                }
            } else {
                out |= self.letter(one);
            }
        }
        Some(if not { !out } else { out })
    }

    fn count(&mut self) -> Option<(u32, Option<u32>)> {
        let c = match self.s.get(self.i) {
            Some(b'*') => (0, None),
            Some(b'+') => (1, None),
            Some(b'?') => (0, Some(1)),
            Some(b'{') => {
                let end = self.s[self.i..].iter().position(|c| *c == b'}')? + self.i;
                let text = std::str::from_utf8(&self.s[self.i + 1..end]).ok()?;
                self.i = end;
                match text.split_once(',') {
                    None => text.parse().ok().map(|n| (n, Some(n)))?,
                    Some((a, "")) => (a.parse().ok()?, None),
                    Some((a, b)) => (a.parse().ok()?, Some(b.parse().ok()?)),
                }
            }
            _ => return Some((1, Some(1))),
        };
        self.i += 1;
        // Lazy counts fit the same addresses.
        if self.s.get(self.i) == Some(&b'?') {
            self.i += 1;
        }
        Some(c)
    }
}

/// Matches `nodes[n..]`, whose first has already been taken `taken` times, from `at`, then what follows.
fn run(nodes: &[Node], n: usize, taken: u32, t: &[u8], at: usize, budget: &mut u32, then: &mut dyn FnMut(usize, &mut u32) -> bool) -> bool {
    if *budget == 0 {
        return false;
    }
    *budget -= 1;
    let Some(node) = nodes.get(n) else { return then(at, budget) };
    if node.max.is_none_or(|m| taken < m) {
        let hit = match &node.item {
            Item::Start => at == 0 && run(nodes, n + 1, 0, t, at, budget, then),
            Item::End => at == t.len() && run(nodes, n + 1, 0, t, at, budget, then),
            Item::One(set) => t.get(at).is_some_and(|c| c.is_ascii() && set & bit(*c) != 0) && run(nodes, n, taken + 1, t, at + 1, budget, then),
            Item::Group(choices) => choices.iter().any(|c| {
                run(c, 0, 0, t, at, budget, &mut |end, budget| {
                    // Going round without taking anything would never end.
                    if end == at { run(nodes, n + 1, 0, t, end, budget, then) } else { run(nodes, n, taken + 1, t, end, budget, then) }
                })
            }),
        };
        if hit {
            return true;
        }
    }
    taken >= node.min && !matches!(node.item, Item::Start | Item::End) && run(nodes, n + 1, 0, t, at, budget, then)
}

/// Every way of writing a sequence without choices, each with whether it always takes at least one character.
fn write_all(nodes: &[Node], most: usize) -> Option<Vec<(String, bool)>> {
    let mut all = vec![(String::new(), false)];
    for node in nodes {
        // How it can be written once, and whether that takes a character.
        let once: Vec<(String, bool)> = match &node.item {
            Item::Start => vec![("^".into(), false)],
            Item::End => vec![("$".into(), false)],
            Item::One(s) => vec![(write_set(*s)?, true)],
            Item::Group(choices) => {
                let mut v = Vec::new();
                for c in choices {
                    v.extend(write_all(c, most)?.into_iter().map(|(s, f)| (if s.is_empty() { s } else { format!("({s})") }, f)));
                }
                v
            }
        };
        let ways: Vec<(String, bool)> = match (node.min, node.max) {
            (1, Some(1)) => once,
            (0, Some(1)) => once.into_iter().chain([(String::new(), false)]).collect(),
            (min, max) => {
                // A choice that repeats can't be written out.
                let [(one, takes)] = &once[..] else { return None };
                if one.is_empty() || max.is_some_and(|m| m > 40) || min > 40 {
                    return None;
                }
                let mut s = one.repeat(min as usize);
                match max {
                    None if min > 0 => {
                        s.truncate(one.len() * (min as usize - 1));
                        s.push_str(&format!("{one}+"));
                    }
                    None => s.push_str(&format!("{one}*")),
                    Some(max) => s.push_str(&format!("{one}?").repeat(max.checked_sub(min)? as usize)),
                }
                vec![(s, *takes && min > 0)]
            }
        };
        if all.len() * ways.len() > most {
            return None;
        }
        all = all.iter().flat_map(|(a, fa)| ways.iter().map(move |(b, fb)| (format!("{a}{b}"), *fa || *fb))).collect();
    }
    Some(all)
}

fn write_set(set: Set) -> Option<String> {
    if set == ANY {
        return Some(".".into());
    }
    // A letter in both cases is written once: WebKit folds the case itself unless told not to.
    let shown = |c: u8| if b"\\^$.*+?()[]{}|".contains(&c) { format!("\\{}", c as char) } else { (c as char).to_string() };
    let list: Vec<u8> = (0..128u8).filter(|c| set & bit(*c) != 0).collect();
    match list[..] {
        [] => return None,
        [c] if c.is_ascii_graphic() => return Some(shown(c)),
        [a, b] if a.is_ascii_uppercase() && a.to_ascii_lowercase() == b => return Some((b as char).to_string()),
        _ => {}
    }
    let not = list.len() > 64;
    let list: Vec<u8> = if not { (1..128u8).filter(|c| set & bit(*c) == 0).collect() } else { list };
    let mut out = String::from(if not { "[^" } else { "[" });
    let mut i = 0;
    while i < list.len() {
        let mut j = i;
        while j + 1 < list.len() && list[j + 1] == list[j] + 1 { j += 1 }
        for c in [list[i], list[j]] {
            if !c.is_ascii_graphic() { return None }
        }
        let show = |c: u8| if b"\\]^-[".contains(&c) { format!("\\{}", c as char) } else { (c as char).to_string() };
        out.push_str(&show(list[i]));
        if j > i + 1 { out.push('-') }
        if j > i { out.push_str(&show(list[j])) }
        i = j + 1;
    }
    out.push(']');
    Some(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn re(s: &str) -> Regex {
        Regex::parse(s, false).unwrap_or_else(|| panic!("{s}"))
    }

    #[test]
    fn matches_like_a_regular_expression() {
        let r = re(r"^https?:\/\/(?:[a-z]{2}\.)?ads[0-9]+\.(com|net)\/\w{3,5}$");
        assert!(r.is_match("https://ads12.com/abcd"));
        assert!(r.is_match("http://xy.ads1.net/abc"));
        assert!(!r.is_match("http://xyz.ads1.net/abc"));
        assert!(!r.is_match("https://ads.com/abcd"));
        assert!(!r.is_match("https://ads1.com/abcdef"));
        assert!(re("(ab)*c").is_match("xababc") && re("(a*)*b").is_match("aab") && !re("(a*)*b").is_match("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaac"));
        assert!(!Regex::parse("Ads", true).unwrap().is_match("ads"));
        for bad in [r"(?!x)a", r"\bads\b", r"(a)\1", "a**", "[a", "(a", "a)"] {
            assert!(Regex::parse(bad, false).is_none(), "{bad}");
        }
    }

    #[test]
    fn writes_what_webkit_reads() {
        assert_eq!(re(r"^https:\/\/a\d{2}\.(com|net)\/").for_webkit().unwrap(), [r"^https://a[0-9][0-9]\.(com)/", r"^https://a[0-9][0-9]\.(net)/"]);
        assert_eq!(re(r"x{2,3}[^\/]+$").for_webkit().unwrap(), ["xxx?[^/]+$"]);
        assert_eq!(re(r"ad(?:s|vert)?\.js").for_webkit().unwrap(), [r"ad(s)\.js", r"ad(vert)\.js", r"ad\.js"]);
        assert_eq!(re(r"ad(?:s|vert)+\.js").for_webkit(), None, "a choice that repeats");
        assert_eq!(re(r"[a-z]*").for_webkit(), None, "fits everything");
        assert_eq!(re(r"(?:ab)+c").for_webkit().unwrap(), ["(ab)+c"]);
    }
}
