//! Word, Excel and PowerPoint files (and their OpenDocument cousins) as Markdown, for `fetch_page`.

use std::borrow::Cow;
use std::collections::HashMap;
use std::io::{Cursor, Read};

use zip::result::ZipError;
use zip::ZipArchive;

/// The extensions to_markdown reads.
pub const KINDS: &[&str] = &["docx", "xlsx", "pptx", "odt", "ods", "odp"];

const MAX_PART: u64 = 100 << 20;
const MAX_READ: u64 = 400 << 20;
const MAX_TEXT: usize = 20 << 20;
const MAX_ROWS: usize = 2000;
const MAX_COLS: usize = 1000;
const MAX_REPEAT: usize = 50;

/// Markdown text of an Office file, by its extension (docx, xlsx, pptx, odt, ods, odp). Err says why in plain words.
pub fn to_markdown(bytes: &[u8], ext: &str) -> Result<String, String> {
    let ext = ext.trim_start_matches('.').to_ascii_lowercase();
    if !KINDS.contains(&ext.as_str()) {
        return Err(format!("Can't read .{ext} files as Office documents (readable: {})", KINDS.join(", ")));
    }
    if bytes.starts_with(&[0xD0, 0xCF, 0x11, 0xE0]) {
        return Err(format!("This .{ext} file is password-protected or in the old binary format, so it can't be read"));
    }
    let zip = ZipArchive::new(Cursor::new(bytes))
        .map_err(|_| format!("This isn't a valid .{ext} file (it isn't a zip archive)"))?;
    let mut pkg = Package { zip, ext: ext.clone(), read: 0 };
    let blocks = match ext.as_str() {
        "docx" => docx(&mut pkg)?,
        "xlsx" => xlsx(&mut pkg)?,
        "pptx" => pptx(&mut pkg)?,
        _ => odf(&mut pkg)?,
    };
    Ok(finish(&blocks.join("\n\n")))
}

struct Package<'a> {
    zip: ZipArchive<Cursor<&'a [u8]>>,
    ext: String,
    read: u64,
}

impl Package<'_> {
    /// A part's text, or None when the archive doesn't have it.
    fn part(&mut self, name: &str) -> Result<Option<String>, String> {
        let too_big = || format!("This .{} file has a part ({name}) over 100 MB once unpacked, so it wasn't read", self.ext);
        let mut file = match self.zip.by_name(name) {
            Ok(file) => file,
            Err(ZipError::FileNotFound) => return Ok(None),
            Err(e) => return Err(format!("Couldn't read {name} in this .{} file: {e}", self.ext)),
        };
        if file.size() > MAX_PART {
            return Err(too_big());
        }
        let mut buf = Vec::new();
        // The declared size can lie, so cap the actual read too.
        file.by_ref()
            .take(MAX_PART + 1)
            .read_to_end(&mut buf)
            .map_err(|e| format!("Couldn't unpack {name} in this .{} file: {e}", self.ext))?;
        drop(file);
        if buf.len() as u64 > MAX_PART {
            return Err(too_big());
        }
        self.read += buf.len() as u64;
        if self.read > MAX_READ {
            return Err(format!("This .{} file unpacks to over 400 MB, so it wasn't read", self.ext));
        }
        let text = String::from_utf8_lossy(&buf);
        Ok(Some(text.trim_start_matches('\u{feff}').to_string()))
    }

    fn required(&mut self, name: &str) -> Result<String, String> {
        let kind = match self.ext.as_str() {
            "docx" => "a Word",
            "xlsx" => "an Excel",
            "pptx" => "a PowerPoint",
            _ => "an OpenDocument",
        };
        self.part(name)?
            .ok_or_else(|| format!("This .{} file has no {name}, so it isn't {kind} document", self.ext))
    }

    fn rels(&mut self, part: &str) -> Result<HashMap<String, Rel>, String> {
        let (dir, file) = part.rsplit_once('/').unwrap_or(("", part));
        let path = if dir.is_empty() { format!("_rels/{file}.rels") } else { format!("{dir}/_rels/{file}.rels") };
        Ok(rels(&self.part(&path)?.unwrap_or_default()))
    }
}

struct Rel {
    kind: String,
    target: String,
}

fn rels(xml: &str) -> HashMap<String, Rel> {
    let mut out = HashMap::new();
    for tok in Xml::new(xml) {
        if let Tok::Open { name, attrs, .. } = tok {
            if local(name) == "Relationship" {
                if let (Some(id), Some(target)) = (attr(attrs, "Id"), attr(attrs, "Target")) {
                    out.insert(id, Rel { kind: attr(attrs, "Type").unwrap_or_default(), target });
                }
            }
        }
    }
    out
}

/// A relationship target as an archive path, relative to the folder of the part that points at it.
fn resolve(dir: &str, target: &str) -> String {
    if let Some(absolute) = target.strip_prefix('/') {
        return absolute.to_string();
    }
    let mut parts: Vec<&str> = dir.split('/').filter(|p| !p.is_empty()).collect();
    for part in target.split('/') {
        match part {
            ".." => {
                parts.pop();
            }
            "." | "" => {}
            p => parts.push(p),
        }
    }
    parts.join("/")
}

fn folder(part: &str) -> &str {
    part.rsplit_once('/').map_or("", |(dir, _)| dir)
}

// ---- Word ----

fn docx(pkg: &mut Package) -> Result<Vec<String>, String> {
    let body = pkg.required("word/document.xml")?;
    let links = pkg.rels("word/document.xml")?;
    let mut blocks = word_blocks(&body, &links);
    if let Some(notes) = pkg.part("word/footnotes.xml")? {
        let links = pkg.rels("word/footnotes.xml")?;
        let notes = word_blocks(&notes, &links);
        if !notes.is_empty() {
            blocks.push("## Footnotes".into());
            blocks.extend(notes);
        }
    }
    Ok(blocks)
}

fn word_blocks(xml: &str, links: &HashMap<String, Rel>) -> Vec<String> {
    let mut out = Out::default();
    let (mut in_t, mut runs, mut skip) = (false, 0usize, 0usize);
    for tok in Xml::new(xml) {
        match tok {
            Tok::Open { name, attrs, empty } => {
                if skip > 0 {
                    skip += usize::from(!empty);
                    continue;
                }
                match local(name) {
                    // Fallback repeats the Choice's text box in old-Word form.
                    "Fallback" if !empty => skip = 1,
                    // Separator footnotes carry no text.
                    "footnote" if attr(attrs, "w:type").is_some() && !empty => skip = 1,
                    "footnote" => out.note_prefix = attr(attrs, "w:id").map(|id| format!("[^{id}]: ")),
                    "p" => {
                        out.open_para();
                        if empty {
                            out.close_para();
                        }
                    }
                    "pStyle" => {
                        let style = attr(attrs, "w:val").unwrap_or_default().to_ascii_lowercase();
                        if let Some(p) = out.paras.last_mut() {
                            if style == "title" {
                                p.heading = 1;
                            } else if let Some(n) = style.strip_prefix("heading").and_then(|n| n.trim().parse::<usize>().ok()) {
                                p.heading = n;
                            } else if style.starts_with("listparagraph") || style.starts_with("listbullet") || style.starts_with("listnumber") {
                                p.list.get_or_insert(0);
                            }
                        }
                    }
                    "outlineLvl" => {
                        let level = attr(attrs, "w:val").and_then(|v| v.parse::<usize>().ok());
                        if let (Some(p), Some(level @ 0..=5)) = (out.paras.last_mut(), level) {
                            p.heading = level + 1;
                        }
                    }
                    "numPr" => {
                        if let Some(p) = out.paras.last_mut() {
                            p.list.get_or_insert(0);
                        }
                    }
                    "ilvl" => {
                        if let Some(p) = out.paras.last_mut() {
                            p.list = Some(attr(attrs, "w:val").and_then(|v| v.parse().ok()).unwrap_or(0).min(8));
                        }
                    }
                    "r" if !empty => runs += 1,
                    "t" => in_t = !empty,
                    "tab" if runs > 0 => out.text("\t"),
                    "br" | "cr" if runs > 0 => out.text("\n"),
                    "noBreakHyphen" => out.text("-"),
                    "footnoteReference" => {
                        if let Some(id) = attr(attrs, "w:id") {
                            out.text(&format!("[^{id}]"));
                        }
                    }
                    "hyperlink" if !empty => {
                        let url = attr(attrs, "r:id").and_then(|id| links.get(&id)).map(|r| r.target.clone());
                        out.open_link(url);
                    }
                    "tbl" if !empty => out.open_table(None),
                    "tc" if empty => out.close_cell(),
                    _ => {}
                }
            }
            Tok::Close(name) => {
                if skip > 0 {
                    skip -= 1;
                    continue;
                }
                match local(name) {
                    "p" => out.close_para(),
                    "r" => runs = runs.saturating_sub(1),
                    "t" => in_t = false,
                    "hyperlink" => out.close_link(),
                    "tc" => out.close_cell(),
                    "tr" => out.close_row(),
                    "tbl" => out.close_table(),
                    _ => {}
                }
            }
            Tok::Text(s) => {
                if in_t && skip == 0 {
                    out.text(&decode(s));
                }
            }
        }
    }
    out.blocks
}

// ---- Excel ----

fn xlsx(pkg: &mut Package) -> Result<Vec<String>, String> {
    let workbook = pkg.required("xl/workbook.xml")?;
    let rels = pkg.rels("xl/workbook.xml")?;
    let shared = shared_strings(&pkg.part("xl/sharedStrings.xml")?.unwrap_or_default());
    let mut sheets = Vec::new();
    for tok in Xml::new(&workbook) {
        if let Tok::Open { name, attrs, .. } = tok {
            if local(name) == "sheet" {
                let path = attr(attrs, "r:id").and_then(|id| rels.get(&id)).map(|r| resolve("xl", &r.target));
                sheets.push((attr(attrs, "name").unwrap_or_default(), path));
            }
        }
    }
    let (mut blocks, mut size) = (Vec::new(), 0);
    for (i, (name, path)) in sheets.into_iter().enumerate() {
        let path = path.unwrap_or_else(|| format!("xl/worksheets/sheet{}.xml", i + 1));
        // Chart sheets and missing parts have no cells.
        let Some(xml) = pkg.part(&path)? else { continue };
        let (rows, more) = sheet_rows(&xml, &shared);
        let table = markdown_table(&rows);
        let mut block = format!("## {name}\n\n{}", if table.is_empty() { "(empty sheet)" } else { table.as_str() });
        if more > 0 {
            block.push_str(&format!("\n\n({more} more rows)"));
        }
        size += block.len();
        blocks.push(block);
        if size > MAX_TEXT {
            break;
        }
    }
    Ok(blocks)
}

fn shared_strings(xml: &str) -> Vec<String> {
    let (mut out, mut cur) = (Vec::new(), String::new());
    let (mut in_t, mut phonetic) = (false, false);
    for tok in Xml::new(xml) {
        match tok {
            Tok::Open { name, empty, .. } => match local(name) {
                "si" if empty => out.push(String::new()),
                "si" => cur.clear(),
                "rPh" => phonetic = !empty,
                "t" => in_t = !empty,
                _ => {}
            },
            Tok::Close(name) => match local(name) {
                "si" => out.push(std::mem::take(&mut cur)),
                "rPh" => phonetic = false,
                "t" => in_t = false,
                _ => {}
            },
            Tok::Text(s) => {
                if in_t && !phonetic {
                    cur.push_str(&decode(s));
                }
            }
        }
    }
    out
}

/// A sheet's non-empty rows, each cell at its column so gaps stay empty.
/// A sheet's rows (the first MAX_ROWS, MAX_COLS wide) and how many more rows there were.
fn sheet_rows(xml: &str, shared: &[String]) -> (Vec<Vec<String>>, usize) {
    let (mut rows, mut row, mut more) = (Vec::new(), Vec::<String>::new(), 0);
    let (mut col, mut kind, mut value, mut in_value) = (0, String::new(), String::new(), false);
    for tok in Xml::new(xml) {
        match tok {
            Tok::Open { name, attrs, empty } => match local(name) {
                "row" => row.clear(),
                "c" => {
                    col = attr(attrs, "r").and_then(|r| column(&r)).unwrap_or(row.len());
                    kind = attr(attrs, "t").unwrap_or_default();
                    value.clear();
                }
                "v" | "t" => in_value = !empty,
                _ => {}
            },
            Tok::Close(name) => match local(name) {
                "v" | "t" => in_value = false,
                "c" => {
                    let text = match kind.as_str() {
                        "s" => value.trim().parse::<usize>().ok().and_then(|i| shared.get(i)).cloned().unwrap_or_default(),
                        "b" if !value.is_empty() => (if value.trim() == "1" { "TRUE" } else { "FALSE" }).to_string(),
                        _ => value.clone(),
                    };
                    // A cell far to the right (column XFD) would make every row huge: those are left out.
                    if col < MAX_COLS && rows.len() < MAX_ROWS {
                        if row.len() <= col {
                            row.resize(col + 1, String::new());
                        }
                        row[col] = text;
                    }
                }
                "row" => {
                    if rows.len() >= MAX_ROWS {
                        more += 1;
                    } else if row.iter().any(|c| !c.trim().is_empty()) {
                        rows.push(std::mem::take(&mut row));
                    }
                }
                _ => {}
            },
            Tok::Text(s) => {
                if in_value && rows.len() < MAX_ROWS {
                    value.push_str(&decode(s));
                }
            }
        }
    }
    (rows, more)
}

/// Zero-based column of a cell reference like "B3".
fn column(cell: &str) -> Option<usize> {
    let letters: Vec<u8> = cell.bytes().take_while(u8::is_ascii_alphabetic).collect();
    if letters.is_empty() || letters.len() > 3 {
        return None;
    }
    Some(letters.iter().fold(0, |n, b| n * 26 + usize::from(b.to_ascii_uppercase() - b'A') + 1) - 1)
}

// ---- PowerPoint ----

fn pptx(pkg: &mut Package) -> Result<Vec<String>, String> {
    let presentation = pkg.required("ppt/presentation.xml")?;
    let rels = pkg.rels("ppt/presentation.xml")?;
    let mut slides: Vec<String> = Xml::new(&presentation)
        .filter_map(|tok| match tok {
            Tok::Open { name, attrs, .. } if local(name) == "sldId" => {
                attr(attrs, "r:id").and_then(|id| rels.get(&id)).map(|r| resolve("ppt", &r.target))
            }
            _ => None,
        })
        .collect();
    if slides.is_empty() {
        let number = |path: &str| {
            path.strip_prefix("ppt/slides/slide")
                .and_then(|rest| rest.strip_suffix(".xml"))
                .and_then(|n| n.parse::<usize>().ok())
        };
        let mut found: Vec<(usize, String)> = pkg
            .zip
            .file_names()
            .filter_map(|name| name.ok())
            .filter_map(|name| number(&name).map(|n| (n, name.into_owned())))
            .collect();
        found.sort();
        slides = found.into_iter().map(|(_, name)| name).collect();
    }
    let (mut blocks, mut size) = (Vec::new(), 0);
    for (i, path) in slides.iter().enumerate() {
        let Some(xml) = pkg.part(path)? else { continue };
        let (title, body) = slide_text(&xml, false);
        let mut parts = vec![format!("## Slide {}", i + 1)];
        if let Some(title) = title.filter(|t| !t.trim().is_empty()) {
            parts.push(format!("### {}", title.trim()));
        }
        parts.extend(body);
        let notes = pkg.rels(path)?.into_values().find(|r| r.kind.ends_with("/notesSlide"));
        if let Some(notes) = notes {
            if let Some(xml) = pkg.part(&resolve(folder(path), &notes.target))? {
                let (_, notes) = slide_text(&xml, true);
                if !notes.is_empty() {
                    parts.push(format!("Notes: {}", notes.join("\n")));
                }
            }
        }
        let block = parts.join("\n\n");
        size += block.len();
        blocks.push(block);
        if size > MAX_TEXT {
            break;
        }
    }
    Ok(blocks)
}

/// A slide's title and other text blocks in order; for a notes page, only the notes text.
fn slide_text(xml: &str, notes: bool) -> (Option<String>, Vec<String>) {
    let mut out = Out::default();
    let (mut title, mut placeholder, mut shape_start) = (None, None::<String>, 0);
    let (mut in_t, mut skip) = (false, 0usize);
    for tok in Xml::new(xml) {
        match tok {
            Tok::Open { name, attrs, empty } => {
                if skip > 0 {
                    skip += usize::from(!empty);
                    continue;
                }
                match local(name) {
                    "Fallback" if !empty => skip = 1,
                    "sp" | "graphicFrame" if !empty => {
                        placeholder = None;
                        shape_start = out.blocks.len();
                    }
                    "ph" => placeholder = Some(attr(attrs, "type").unwrap_or_else(|| "obj".into())),
                    "p" => {
                        out.open_para();
                        if empty {
                            out.close_para();
                        }
                    }
                    "t" => in_t = !empty,
                    "br" => out.text("\n"),
                    "tbl" if !empty => out.open_table(None),
                    "tc" if empty => out.close_cell(),
                    _ => {}
                }
            }
            Tok::Close(name) => {
                if skip > 0 {
                    skip -= 1;
                    continue;
                }
                match local(name) {
                    "p" => out.close_para(),
                    "t" => in_t = false,
                    "tc" => out.close_cell(),
                    "tr" => out.close_row(),
                    "tbl" => out.close_table(),
                    "sp" | "graphicFrame" => {
                        let shape = out.blocks.split_off(shape_start.min(out.blocks.len()));
                        let kind = placeholder.take();
                        let is_title = matches!(kind.as_deref(), Some("title" | "ctrTitle"));
                        if notes {
                            if kind.as_deref() == Some("body") {
                                out.blocks.extend(shape);
                            }
                        } else if is_title && title.is_none() {
                            title = Some(shape.join(" "));
                        } else {
                            out.blocks.extend(shape);
                        }
                    }
                    _ => {}
                }
            }
            Tok::Text(s) => {
                if in_t && skip == 0 {
                    out.text(&decode(s));
                }
            }
        }
    }
    (title, out.blocks)
}

// ---- OpenDocument ----

fn odf(pkg: &mut Package) -> Result<Vec<String>, String> {
    let xml = pkg.required("content.xml")?;
    let spreadsheet = pkg.ext == "ods";
    let mut out = Out::default();
    let (mut lists, mut skip, mut slide) = (0usize, 0usize, 0);
    let (mut notes_start, mut citation, mut last_citation) = (None, None::<String>, String::new());
    let repeat = |attrs: &str, key: &str| attr(attrs, key).and_then(|n| n.parse::<usize>().ok()).unwrap_or(1);
    for tok in Xml::new(&xml) {
        match tok {
            Tok::Open { name, attrs, empty } => {
                if skip > 0 {
                    skip += usize::from(!empty);
                    continue;
                }
                match local(name) {
                    // Comments and deleted text from tracked changes.
                    "annotation" | "tracked-changes" if !empty => skip = 1,
                    "h" | "p" => {
                        out.open_para();
                        let p = out.paras.last_mut().expect("just opened");
                        if local(name) == "h" {
                            p.heading = attr(attrs, "text:outline-level").and_then(|n| n.parse().ok()).unwrap_or(1);
                        } else if lists > 0 {
                            p.list = Some(lists - 1);
                        }
                        if empty {
                            out.close_para();
                        }
                    }
                    "list-item" if !empty => lists += 1,
                    "s" => out.text(&" ".repeat(repeat(attrs, "text:c").min(100))),
                    "tab" => out.text("\t"),
                    "line-break" => out.text("\n"),
                    "a" if !empty => out.open_link(attr(attrs, "xlink:href")),
                    "note-citation" if !empty => citation = Some(String::new()),
                    "note-body" if !empty => {
                        out.to_notes = true;
                        out.note_prefix = Some(format!("[^{last_citation}]: "));
                    }
                    "table" if !empty => {
                        let heading = if spreadsheet && out.tables.is_empty() { attr(attrs, "table:name") } else { None };
                        out.open_table(heading);
                    }
                    "table-row" => {
                        if let Some(t) = out.tables.last_mut() {
                            t.row_repeat = repeat(attrs, "table:number-rows-repeated");
                        }
                        if empty {
                            out.close_row();
                        }
                    }
                    "table-cell" | "covered-table-cell" => {
                        if let Some(t) = out.tables.last_mut() {
                            t.cell_repeat = repeat(attrs, "table:number-columns-repeated");
                        }
                        if empty {
                            out.close_cell();
                        }
                    }
                    "page" if !empty => {
                        slide += 1;
                        out.add(format!("## Slide {slide}"));
                    }
                    "notes" if !empty => notes_start = Some(out.blocks.len()),
                    _ => {}
                }
            }
            Tok::Close(name) => {
                if skip > 0 {
                    skip -= 1;
                    continue;
                }
                match local(name) {
                    "h" | "p" => out.close_para(),
                    "list-item" => lists = lists.saturating_sub(1),
                    "a" => out.close_link(),
                    "note-citation" => {
                        last_citation = citation.take().unwrap_or_default().trim().to_string();
                        out.text(&format!("[^{last_citation}]"));
                    }
                    "note-body" => {
                        out.to_notes = false;
                        out.note_prefix = None;
                    }
                    "table" => out.close_table(),
                    "table-row" => out.close_row(),
                    "table-cell" | "covered-table-cell" => out.close_cell(),
                    "notes" => {
                        if let Some(start) = notes_start.take() {
                            let notes = out.blocks.split_off(start.min(out.blocks.len()));
                            if !notes.is_empty() {
                                out.add(format!("Notes: {}", notes.join("\n")));
                            }
                        }
                    }
                    _ => {}
                }
            }
            Tok::Text(s) => {
                if skip > 0 {
                    continue;
                }
                if let Some(c) = citation.as_mut() {
                    c.push_str(&decode(s));
                } else {
                    out.text(&decode(s));
                }
            }
        }
    }
    let mut blocks = out.blocks;
    if !out.notes.is_empty() {
        blocks.push("## Footnotes".into());
        blocks.extend(out.notes);
    }
    Ok(blocks)
}

// ---- Building Markdown ----

#[derive(Default)]
struct Para {
    text: String,
    heading: usize,
    list: Option<usize>,
    links: Vec<(usize, Option<String>)>,
}

#[derive(Default)]
struct Table {
    heading: Option<String>,
    rows: Vec<Vec<String>>,
    row: Vec<String>,
    cell: Vec<String>,
    row_repeat: usize,
    cell_repeat: usize,
}

/// Finished blocks plus the paragraphs and tables still open (both can nest).
#[derive(Default)]
struct Out {
    blocks: Vec<String>,
    notes: Vec<String>,
    to_notes: bool,
    note_prefix: Option<String>,
    paras: Vec<Para>,
    tables: Vec<Table>,
}

impl Out {
    fn text(&mut self, s: &str) {
        if let Some(p) = self.paras.last_mut() {
            p.text.push_str(s);
        }
    }

    fn open_para(&mut self) {
        self.paras.push(Para::default());
    }

    fn close_para(&mut self) {
        let Some(p) = self.paras.pop() else { return };
        let text = p.text.trim();
        if text.is_empty() {
            return;
        }
        let mut block = match (p.heading, p.list) {
            (1.., _) => format!("{} {text}", "#".repeat(p.heading.min(6))),
            (_, Some(level)) => format!("{}- {text}", "  ".repeat(level)),
            _ => text.to_string(),
        };
        if let Some(prefix) = self.note_prefix.take() {
            block.insert_str(0, &prefix);
        }
        self.add(block);
    }

    fn add(&mut self, block: String) {
        if self.to_notes {
            self.notes.push(block);
        } else if let Some(t) = self.tables.last_mut() {
            t.cell.push(block);
        } else {
            self.blocks.push(block);
        }
    }

    fn open_link(&mut self, url: Option<String>) {
        if let Some(p) = self.paras.last_mut() {
            p.links.push((p.text.len(), url));
        }
    }

    fn close_link(&mut self) {
        let Some(p) = self.paras.last_mut() else { return };
        if let Some((start, Some(url))) = p.links.pop() {
            if start < p.text.len() {
                let label = p.text.split_off(start);
                p.text.push_str(&format!("[{label}]({url})"));
            }
        }
    }

    fn open_table(&mut self, heading: Option<String>) {
        self.tables.push(Table { heading, ..Table::default() });
    }

    fn close_cell(&mut self) {
        let Some(t) = self.tables.last_mut() else { return };
        let cell = std::mem::take(&mut t.cell).join(" ");
        for _ in 0..t.cell_repeat.clamp(1, MAX_REPEAT) {
            t.row.push(cell.clone());
        }
        t.cell_repeat = 1;
    }

    fn close_row(&mut self) {
        let Some(t) = self.tables.last_mut() else { return };
        let row = std::mem::take(&mut t.row);
        for _ in 0..t.row_repeat.clamp(1, MAX_REPEAT) {
            t.rows.push(row.clone());
        }
        t.row_repeat = 1;
    }

    fn close_table(&mut self) {
        let Some(mut t) = self.tables.pop() else { return };
        if !t.row.is_empty() {
            t.rows.push(std::mem::take(&mut t.row));
        }
        let table = markdown_table(&t.rows);
        match t.heading {
            Some(name) => self.add(format!("## {name}\n\n{}", if table.is_empty() { "(empty sheet)" } else { table.as_str() })),
            None if !table.is_empty() => self.add(table),
            None => {}
        }
    }
}

/// A Markdown table with the first non-empty row as header; empty rows and empty outer columns are dropped.
fn markdown_table(rows: &[Vec<String>]) -> String {
    let filled = |c: &String| !c.trim().is_empty();
    let rows: Vec<&Vec<String>> = rows.iter().filter(|r| r.iter().any(filled)).collect();
    let Some(end) = rows.iter().filter_map(|r| r.iter().rposition(filled)).max() else { return String::new() };
    let start = rows.iter().filter_map(|r| r.iter().position(filled)).min().unwrap_or(0);
    let mut out = String::new();
    for (i, row) in rows.iter().enumerate() {
        out.push('|');
        for col in start..=end {
            let cell = row.get(col).map_or("", String::as_str);
            out.push(' ');
            out.push_str(&cell.split_whitespace().collect::<Vec<_>>().join(" ").replace('|', "\\|"));
            out.push_str(" |");
        }
        out.push('\n');
        if i == 0 {
            out.push('|');
            out.push_str(&" --- |".repeat(end - start + 1));
            out.push('\n');
        }
    }
    out.trim_end().to_string()
}

/// Collapses 3+ newlines to 2, trims, and caps the text at 20 MB.
fn finish(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    let mut newlines = 0;
    for c in text.chars() {
        newlines = if c == '\n' { newlines + 1 } else { 0 };
        if newlines <= 2 {
            out.push(c);
        }
    }
    let mut out = out.trim().to_string();
    if out.len() > MAX_TEXT {
        let mut cut = MAX_TEXT;
        while !out.is_char_boundary(cut) {
            cut -= 1;
        }
        out.truncate(cut);
        out.push_str("\n\n(stopped: the file has more than 20 MB of text)");
    }
    out
}

// ---- A small XML scanner: these parts are machine-written and simple ----

enum Tok<'a> {
    Open { name: &'a str, attrs: &'a str, empty: bool },
    Close(&'a str),
    /// Raw text; entities still encoded.
    Text(&'a str),
}

struct Xml<'a> {
    s: &'a str,
    pos: usize,
}

impl<'a> Xml<'a> {
    fn new(s: &'a str) -> Self {
        Xml { s, pos: 0 }
    }
}

impl<'a> Iterator for Xml<'a> {
    type Item = Tok<'a>;

    fn next(&mut self) -> Option<Tok<'a>> {
        loop {
            let rest = &self.s[self.pos..];
            if rest.is_empty() {
                return None;
            }
            if !rest.starts_with('<') {
                let end = rest.find('<').unwrap_or(rest.len());
                self.pos += end;
                return Some(Tok::Text(&rest[..end]));
            }
            if let Some(body) = rest.strip_prefix("<![CDATA[") {
                let end = body.find("]]>").unwrap_or(body.len());
                self.pos += (9 + end + 3).min(rest.len());
                return Some(Tok::Text(&body[..end]));
            }
            if rest.starts_with("<!--") {
                self.pos += rest.find("-->").map_or(rest.len(), |i| i + 3);
                continue;
            }
            let end = tag_end(rest);
            let tag = &rest[1..end];
            self.pos += (end + 1).min(rest.len());
            if tag.starts_with('?') || tag.starts_with('!') {
                continue;
            }
            if let Some(name) = tag.strip_prefix('/') {
                return Some(Tok::Close(name.trim()));
            }
            let empty = tag.ends_with('/');
            let tag = tag.strip_suffix('/').unwrap_or(tag);
            let split = tag.find(char::is_whitespace).unwrap_or(tag.len());
            return Some(Tok::Open { name: &tag[..split], attrs: &tag[split..], empty });
        }
    }
}

/// Index of the '>' closing the tag at the start of s, skipping quoted attribute values.
fn tag_end(s: &str) -> usize {
    let mut quote = None;
    for (i, c) in s.char_indices() {
        match (quote, c) {
            (None, '"' | '\'') => quote = Some(c),
            (Some(q), c) if c == q => quote = None,
            (None, '>') => return i,
            _ => {}
        }
    }
    s.len()
}

/// An element name without its namespace prefix.
fn local(name: &str) -> &str {
    name.rsplit_once(':').map_or(name, |(_, n)| n)
}

/// A decoded attribute value, by its full name (with prefix).
fn attr(attrs: &str, key: &str) -> Option<String> {
    let mut rest = attrs;
    loop {
        rest = rest.trim_start();
        let eq = rest.find('=')?;
        let name = rest[..eq].trim();
        let after = rest[eq + 1..].trim_start();
        let quote = after.chars().next().filter(|q| *q == '"' || *q == '\'')?;
        let close = after[1..].find(quote)? + 1;
        if name == key {
            return Some(decode(&after[1..close]).into_owned());
        }
        rest = &after[close + 1..];
    }
}

fn decode(s: &str) -> Cow<'_, str> {
    if !s.contains('&') {
        return Cow::Borrowed(s);
    }
    let mut out = String::with_capacity(s.len());
    let mut rest = s;
    while let Some(i) = rest.find('&') {
        out.push_str(&rest[..i]);
        rest = &rest[i..];
        let semi = rest.bytes().take(12).position(|b| b == b';');
        match semi.and_then(|j| entity(&rest[1..j]).map(|c| (j, c))) {
            Some((j, c)) => {
                out.push(c);
                rest = &rest[j + 1..];
            }
            None => {
                out.push('&');
                rest = &rest[1..];
            }
        }
    }
    out.push_str(rest);
    Cow::Owned(out)
}

fn entity(name: &str) -> Option<char> {
    match name {
        "amp" => Some('&'),
        "lt" => Some('<'),
        "gt" => Some('>'),
        "quot" => Some('"'),
        "apos" => Some('\''),
        _ => {
            let num = name.strip_prefix('#')?;
            let code = match num.strip_prefix(['x', 'X']) {
                Some(hex) => u32::from_str_radix(hex, 16).ok()?,
                None => num.parse().ok()?,
            };
            char::from_u32(code)
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Write;
    use zip::write::SimpleFileOptions;
    use zip::{CompressionMethod, ZipWriter};

    fn archive(parts: &[(&str, &str)]) -> Vec<u8> {
        let mut zip = ZipWriter::new(Cursor::new(Vec::new()));
        let options = SimpleFileOptions::default().compression_method(CompressionMethod::Deflated);
        for (name, body) in parts {
            zip.start_file(*name, options).unwrap();
            zip.write_all(body.as_bytes()).unwrap();
        }
        zip.finish().unwrap().into_inner()
    }

    #[test]
    fn word_headings_lists_tables_links_and_footnotes() {
        let doc = r#"<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<w:document xmlns:w="w" xmlns:r="r"><w:body>
<w:p><w:pPr><w:pStyle w:val="Title"/></w:pPr><w:r><w:t>Report</w:t></w:r></w:p>
<w:p><w:pPr><w:pStyle w:val="Heading2"/></w:pPr><w:r><w:t>Costs &amp; risks</w:t></w:r></w:p>
<w:p><w:r><w:t xml:space="preserve">Fish </w:t></w:r><w:r><w:t>&lt;chips&gt;</w:t><w:tab/><w:t>&#233;&#x263A;</w:t></w:r><w:r><w:footnoteReference w:id="1"/></w:r></w:p>
<w:p><w:pPr><w:numPr><w:ilvl w:val="1"/><w:numId w:val="3"/></w:numPr></w:pPr><w:r><w:t>second level</w:t></w:r></w:p>
<w:p><w:hyperlink r:id="rId5"><w:r><w:t>Example</w:t></w:r></w:hyperlink></w:p>
<w:tbl><w:tblPr/><w:tr><w:tc><w:p><w:r><w:t>Name</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>Pipe</w:t></w:r></w:p></w:tc></w:tr>
<w:tr><w:tc><w:p><w:r><w:t>a</w:t></w:r></w:p><w:p><w:r><w:t>b</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>x|y</w:t></w:r></w:p></w:tc></w:tr></w:tbl>
<w:p/><w:p/><w:p/>
<w:p><w:r><w:t>End</w:t><w:br/><w:t>line</w:t></w:r></w:p>
</w:body></w:document>"#;
        let rels = r#"<Relationships><Relationship Id="rId5" Type="t/hyperlink" Target="https://example.com/?a=1&amp;b=2" TargetMode="External"/></Relationships>"#;
        let notes = r#"<w:footnotes><w:footnote w:type="separator" w:id="-1"><w:p><w:r><w:separator/></w:r></w:p></w:footnote>
<w:footnote w:id="1"><w:p><w:r><w:footnoteRef/></w:r><w:r><w:t xml:space="preserve"> A note.</w:t></w:r></w:p></w:footnote></w:footnotes>"#;
        let bytes = archive(&[
            ("word/document.xml", doc),
            ("word/_rels/document.xml.rels", rels),
            ("word/footnotes.xml", notes),
        ]);
        let md = to_markdown(&bytes, "docx").unwrap();
        assert_eq!(
            md,
            "# Report\n\n## Costs & risks\n\nFish <chips>\té☺[^1]\n\n  - second level\n\n\
             [Example](https://example.com/?a=1&b=2)\n\n| Name | Pipe |\n| --- | --- |\n| a b | x\\|y |\n\n\
             End\nline\n\n## Footnotes\n\n[^1]: A note."
        );
    }

    #[test]
    fn excel_shared_strings_gaps_and_types() {
        let workbook = r#"<workbook xmlns:r="r"><sheets><sheet name="Second" sheetId="2" r:id="rId2"/><sheet name="Data &amp; more" sheetId="1" r:id="rId1"/></sheets></workbook>"#;
        let rels = r#"<Relationships><Relationship Id="rId1" Target="worksheets/sheet1.xml"/><Relationship Id="rId2" Target="/xl/worksheets/sheet2.xml"/></Relationships>"#;
        let shared = r#"<sst><si><t>Name</t></si><si><r><t>Sc</t></r><r><t xml:space="preserve">ore</t></r><rPh><t>x</t></rPh></si><si><t>Ann</t></si></sst>"#;
        let sheet1 = r#"<worksheet><sheetData>
<row r="1"><c r="A1" t="s"><v>0</v></c><c r="C1" t="s"><v>1</v></c><c r="E1" s="2"/></row>
<row r="2"><c r="A2" t="s"><v>2</v></c><c r="C2"><v>9.5</v></c><c r="D2" t="b"><v>1</v></c></row>
<row r="3"><c r="A3" t="inlineStr"><is><t>Bo|b</t></is></c><c r="C3" t="str"><f>A1</f><v>calc</v></c></row>
<row r="4"/>
</sheetData></worksheet>"#;
        let sheet2 = r#"<worksheet><sheetData><row r="1"><c r="B1"><v>1</v></c></row></sheetData></worksheet>"#;
        let bytes = archive(&[
            ("xl/workbook.xml", workbook),
            ("xl/_rels/workbook.xml.rels", rels),
            ("xl/sharedStrings.xml", shared),
            ("xl/worksheets/sheet1.xml", sheet1),
            ("xl/worksheets/sheet2.xml", sheet2),
        ]);
        let md = to_markdown(&bytes, "xlsx").unwrap();
        assert_eq!(
            md,
            "## Second\n\n| 1 |\n| --- |\n\n## Data & more\n\n\
             | Name |  | Score |  |\n| --- | --- | --- | --- |\n| Ann |  | 9.5 | TRUE |\n| Bo\\|b |  | calc |  |"
        );
    }

    #[test]
    fn excel_caps_rows() {
        let mut sheet = String::from("<worksheet><sheetData>");
        for r in 1..=2005 {
            sheet.push_str(&format!(r#"<row r="{r}"><c r="A{r}"><v>{r}</v></c></row>"#));
        }
        sheet.push_str("</sheetData></worksheet>");
        let bytes = archive(&[
            ("xl/workbook.xml", r#"<workbook><sheets><sheet name="S"/></sheets></workbook>"#),
            ("xl/worksheets/sheet1.xml", sheet.as_str()),
        ]);
        let md = to_markdown(&bytes, "xlsx").unwrap();
        assert!(md.ends_with("| 2000 |\n\n(5 more rows)"), "{}", &md[md.len() - 60..]);
    }

    fn slide(title: &str, body: &str) -> String {
        format!(
            r#"<p:sld xmlns:a="a" xmlns:p="p"><p:cSld><p:spTree>
<p:sp><p:nvSpPr><p:nvPr><p:ph type="body" idx="1"/></p:nvPr></p:nvSpPr><p:txBody><a:p><a:r><a:t>{body}</a:t></a:r></a:p><a:p/></p:txBody></p:sp>
<p:sp><p:nvSpPr><p:nvPr><p:ph type="title"/></p:nvPr></p:nvSpPr><p:txBody><a:p><a:r><a:t>{title}</a:t></a:r></a:p></p:txBody></p:sp>
</p:spTree></p:cSld></p:sld>"#
        )
    }

    #[test]
    fn powerpoint_order_titles_tables_and_notes() {
        let presentation = r#"<p:presentation xmlns:p="p" xmlns:r="r"><p:sldIdLst><p:sldId id="256" r:id="rId7"/><p:sldId id="257" r:id="rId3"/></p:sldIdLst></p:presentation>"#;
        let rels = r#"<Relationships><Relationship Id="rId3" Target="slides/slide1.xml"/><Relationship Id="rId7" Target="slides/slide2.xml"/></Relationships>"#;
        let first = slide("Opening", "Hello &quot;world&quot;");
        let table = r#"<p:sld xmlns:a="a" xmlns:p="p"><p:cSld><p:spTree>
<p:graphicFrame><a:graphic><a:graphicData><a:tbl><a:tr><a:tc><a:txBody><a:p><a:r><a:t>H1</a:t></a:r></a:p></a:txBody></a:tc><a:tc><a:txBody><a:p><a:r><a:t>H2</a:t></a:r></a:p></a:txBody></a:tc></a:tr>
<a:tr><a:tc><a:txBody><a:p><a:r><a:t>1</a:t></a:r></a:p></a:txBody></a:tc><a:tc><a:txBody><a:p><a:r><a:t>2</a:t></a:r></a:p></a:txBody></a:tc></a:tr></a:tbl></a:graphicData></a:graphic></p:graphicFrame>
</p:spTree></p:cSld></p:sld>"#;
        let slide_rels = r#"<Relationships><Relationship Id="rId2" Type="http://x/relationships/notesSlide" Target="../notesSlides/notesSlide4.xml"/></Relationships>"#;
        let notes = r#"<p:notes xmlns:a="a" xmlns:p="p"><p:cSld><p:spTree>
<p:sp><p:nvSpPr><p:nvPr><p:ph type="sldImg"/></p:nvPr></p:nvSpPr></p:sp>
<p:sp><p:nvSpPr><p:nvPr><p:ph type="body" idx="1"/></p:nvPr></p:nvSpPr><p:txBody><a:p><a:r><a:t>Say hi</a:t></a:r></a:p></p:txBody></p:sp>
<p:sp><p:nvSpPr><p:nvPr><p:ph type="sldNum" idx="5"/></p:nvPr></p:nvSpPr><p:txBody><a:p><a:fld><a:t>2</a:t></a:fld></a:p></p:txBody></p:sp>
</p:spTree></p:cSld></p:notes>"#;
        let bytes = archive(&[
            ("ppt/presentation.xml", presentation),
            ("ppt/_rels/presentation.xml.rels", rels),
            ("ppt/slides/slide1.xml", first.as_str()),
            ("ppt/slides/_rels/slide1.xml.rels", slide_rels),
            ("ppt/notesSlides/notesSlide4.xml", notes),
            ("ppt/slides/slide2.xml", table),
        ]);
        let md = to_markdown(&bytes, "pptx").unwrap();
        assert_eq!(
            md,
            "## Slide 1\n\n| H1 | H2 |\n| --- | --- |\n| 1 | 2 |\n\n\
             ## Slide 2\n\n### Opening\n\nHello \"world\"\n\nNotes: Say hi"
        );
    }

    #[test]
    fn powerpoint_falls_back_to_numeric_slide_order() {
        let (a, b) = (slide("Ten", "x"), slide("Two", "y"));
        let bytes = archive(&[
            ("ppt/presentation.xml", "<p:presentation/>"),
            ("ppt/slides/slide10.xml", a.as_str()),
            ("ppt/slides/slide2.xml", b.as_str()),
        ]);
        let md = to_markdown(&bytes, "pptx").unwrap();
        assert!(md.find("### Two").unwrap() < md.find("### Ten").unwrap(), "{md}");
    }

    #[test]
    fn opendocument_text_and_spreadsheet() {
        let odt = r#"<office:document-content xmlns:office="o" xmlns:text="t" xmlns:table="tb"><office:body><office:text>
<text:sequence-decls/>
<text:h text:outline-level="2">Intro &amp; aims</text:h>
<text:p>One<text:s text:c="2"/>two<text:tab/>three<text:line-break/>four<text:note text:note-class="footnote"><text:note-citation>1</text:note-citation><text:note-body><text:p>Noted.</text:p></text:note-body></text:note></text:p>
<text:list><text:list-item><text:p>item <text:a xlink:href="https://x.org">link</text:a></text:p><text:list><text:list-item><text:p>inner</text:p></text:list-item></text:list></text:list-item></text:list>
<office:annotation><text:p>a comment</text:p></office:annotation>
<table:table table:name="Table1"><table:table-row><table:table-cell><text:p>A</text:p></table:table-cell><table:table-cell><text:p>B</text:p></table:table-cell></table:table-row>
<table:table-row><table:table-cell><text:p>1</text:p></table:table-cell><table:table-cell table:number-columns-repeated="3"/></table:table-row></table:table>
</office:text></office:body></office:document-content>"#;
        let md = to_markdown(&archive(&[("content.xml", odt)]), "odt").unwrap();
        assert_eq!(
            md,
            "## Intro & aims\n\nOne  two\tthree\nfour[^1]\n\n- item [link](https://x.org)\n\n  - inner\n\n\
             | A | B |\n| --- | --- |\n| 1 |  |\n\n## Footnotes\n\n[^1]: Noted."
        );

        let ods = r#"<office:document-content><office:body><office:spreadsheet>
<table:table table:name="Budget"><table:table-column table:number-columns-repeated="1024"/>
<table:table-row><table:table-cell><text:p>Item</text:p></table:table-cell><table:table-cell table:number-columns-repeated="2"><text:p>x</text:p></table:table-cell><table:table-cell table:number-columns-repeated="16380"/></table:table-row>
<table:table-row table:number-rows-repeated="1048575"><table:table-cell table:number-columns-repeated="16384"/></table:table-row>
</table:table></office:spreadsheet></office:body></office:document-content>"#;
        let md = to_markdown(&archive(&[("content.xml", ods)]), "ods").unwrap();
        assert_eq!(md, "## Budget\n\n| Item | x | x |\n| --- | --- | --- |");
    }

    #[test]
    fn opendocument_slides() {
        let odp = r#"<office:document-content><office:body><office:presentation>
<draw:page draw:name="p1"><draw:frame><draw:text-box><text:p>First</text:p></draw:text-box></draw:frame>
<presentation:notes><draw:frame><draw:text-box><text:p>psst</text:p></draw:text-box></draw:frame></presentation:notes></draw:page>
<draw:page draw:name="p2"><draw:frame><draw:text-box><text:p>Second</text:p></draw:text-box></draw:frame></draw:page>
</office:presentation></office:body></office:document-content>"#;
        let md = to_markdown(&archive(&[("content.xml", odp)]), "odp").unwrap();
        assert_eq!(md, "## Slide 1\n\nFirst\n\nNotes: psst\n\n## Slide 2\n\nSecond");
    }

    #[test]
    fn plain_errors() {
        assert_eq!(
            to_markdown(b"just some text", "docx").unwrap_err(),
            "This isn't a valid .docx file (it isn't a zip archive)"
        );
        assert!(to_markdown(&archive(&[("other.xml", "<a/>")]), ".XLSX").unwrap_err().contains("no xl/workbook.xml"));
        assert!(to_markdown(b"", "pdf").unwrap_err().starts_with("Can't read .pdf"));
    }

    /// `OFFICE_SAMPLE=path/to/file.docx cargo test office::tests::sample -- --ignored --nocapture`
    #[test]
    #[ignore]
    fn sample() {
        let path = std::env::var("OFFICE_SAMPLE").expect("set OFFICE_SAMPLE");
        let ext = path.rsplit('.').next().unwrap();
        println!("{}", to_markdown(&std::fs::read(&path).unwrap(), ext).unwrap());
    }
}
