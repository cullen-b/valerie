//! Reads the key and value files (LevelDB) that Chromium keeps its synced lists in, without changing anything in them.
use anyhow::{bail, Context, Result};
use std::collections::BTreeMap;
use std::path::Path;

/// The newest value of every key that starts with one of these.
pub fn read(folder: &Path, prefixes: &[&str]) -> Result<BTreeMap<String, Vec<u8>>> {
    let mut last = None;
    // The browser may be tidying its files while they're read.
    for _ in 0..3 {
        match once(folder, prefixes) {
            Ok(all) => return Ok(all),
            Err(e) => last = Some(e),
        }
        std::thread::sleep(std::time::Duration::from_millis(100));
    }
    Err(last.expect("it was tried"))
}

/// Each key's newest number, and its value unless it was deleted.
type Newest<'a> = BTreeMap<Vec<u8>, (u64, Option<Vec<u8>>)>;

fn once(folder: &Path, prefixes: &[&str]) -> Result<BTreeMap<String, Vec<u8>>> {
    let current = std::fs::read_to_string(folder.join("CURRENT"))?;
    let (tables, log) = live_files(&std::fs::read(folder.join(current.trim()))?)?;
    let mut all: Newest = BTreeMap::new();
    let mut keep = |key: &[u8], number: u64, value: Option<&[u8]>| {
        if prefixes.iter().any(|p| key.starts_with(p.as_bytes())) && all.get(key).is_none_or(|have| have.0 <= number) {
            all.insert(key.to_vec(), (number, value.map(<[u8]>::to_vec)));
        }
    };
    for n in tables {
        let file = ["ldb", "sst"].iter().map(|end| folder.join(format!("{n:06}.{end}"))).find(|f| f.is_file()).with_context(|| format!("the file {n:06}.ldb is missing"))?;
        table(&std::fs::read(file)?, &mut keep)?;
    }
    for e in std::fs::read_dir(folder)?.flatten() {
        let name = e.file_name().to_string_lossy().into_owned();
        if name.strip_suffix(".log").and_then(|n| n.parse::<u64>().ok()).is_some_and(|n| n >= log) {
            for batch in records(&std::fs::read(e.path())?) {
                // One that was being written is the last.
                let _ = changes(&batch, &mut keep);
            }
        }
    }
    Ok(all.into_iter().filter_map(|(k, (_, v))| Some((String::from_utf8(k).ok()?, v?))).collect())
}

/// Takes values off the front of some bytes.
pub struct Bytes<'a>(pub &'a [u8]);

impl<'a> Bytes<'a> {
    pub fn take(&mut self, n: usize) -> Result<&'a [u8]> {
        let (a, b) = self.0.split_at_checked(n).context("it ends too early")?;
        self.0 = b;
        Ok(a)
    }

    pub fn number(&mut self) -> Result<u64> {
        let mut out = 0u64;
        for shift in (0..64).step_by(7) {
            let b = self.take(1)?[0];
            out |= u64::from(b & 0x7f) << shift;
            if b < 0x80 {
                return Ok(out);
            }
        }
        bail!("a number is too long")
    }

    fn block(&mut self) -> Result<&'a [u8]> {
        let n = self.number()?;
        self.take(usize::try_from(n)?)
    }

    fn u32(&mut self) -> Result<u32> {
        Ok(u32::from_le_bytes(self.take(4)?.try_into()?))
    }
}

/// The records of a log. A damaged or unfinished one ends it.
fn records(data: &[u8]) -> Vec<Vec<u8>> {
    let (mut out, mut part) = (Vec::new(), Vec::new());
    for page in data.chunks(32768) {
        let mut b = Bytes(page);
        while b.0.len() >= 7 {
            let (Ok(_sum), Ok(head)) = (b.u32(), b.take(3)) else { return out };
            let kind = head[2];
            // The rest of a page that was set aside.
            if kind == 0 {
                break;
            }
            let Ok(body) = b.take(usize::from(u16::from_le_bytes([head[0], head[1]]))) else { return out };
            // 1 whole, 2 first, 3 middle, 4 last.
            if kind <= 2 {
                part.clear();
            }
            part.extend_from_slice(body);
            if kind == 1 || kind == 4 {
                out.push(std::mem::take(&mut part));
            }
        }
    }
    out
}

fn changes(batch: &[u8], keep: &mut impl FnMut(&[u8], u64, Option<&[u8]>)) -> Result<()> {
    let mut b = Bytes(batch);
    let first = u64::from_le_bytes(b.take(8)?.try_into()?);
    for i in 0..u64::from(b.u32()?) {
        match b.take(1)?[0] {
            1 => {
                let key = b.block()?;
                keep(key, first + i, Some(b.block()?));
            }
            0 => keep(b.block()?, first + i, None),
            k => bail!("unknown change {k}"),
        }
    }
    Ok(())
}

/// The numbers of the tables in use, and of the first log that isn't in them yet.
fn live_files(manifest: &[u8]) -> Result<(Vec<u64>, u64)> {
    let (mut tables, mut log) = (Vec::new(), 0);
    for r in records(manifest) {
        let mut b = Bytes(&r);
        while !b.0.is_empty() {
            match b.number()? {
                1 => drop(b.block()?),
                2 => log = b.number()?,
                3 | 4 | 9 => drop(b.number()?),
                5 => {
                    b.number()?;
                    b.block()?;
                }
                6 => {
                    b.number()?;
                    let n = b.number()?;
                    tables.retain(|t| *t != n);
                }
                7 => {
                    b.number()?;
                    tables.push(b.number()?);
                    b.number()?;
                    b.block()?;
                    b.block()?;
                }
                k => bail!("unknown entry {k} in the list of files"),
            }
        }
    }
    Ok((tables, log))
}

fn table(file: &[u8], keep: &mut impl FnMut(&[u8], u64, Option<&[u8]>)) -> Result<()> {
    let foot = file.len().checked_sub(48).context("a table is too short")?;
    if file[foot + 40..] != 0xdb47_7524_8b80_fb57_u64.to_le_bytes() {
        bail!("a table is damaged");
    }
    let mut b = Bytes(&file[foot..]);
    b.number()?;
    b.number()?;
    let index = block(file, &mut b)?;
    for (_, at) in entries(&index)? {
        for (key, value) in entries(&block(file, &mut Bytes(&at))?)? {
            let (key, end) = key.split_at(key.len().checked_sub(8).context("a key is too short")?);
            let end = u64::from_le_bytes(end.try_into()?);
            keep(key, end >> 8, (end & 0xff == 1).then_some(value.as_slice()));
        }
    }
    Ok(())
}

/// The block that a place in the file, read from `at`, points to.
fn block(file: &[u8], at: &mut Bytes) -> Result<Vec<u8>> {
    let (from, len) = (usize::try_from(at.number()?)?, usize::try_from(at.number()?)?);
    let mut b = Bytes(file.get(from..).context("a block is outside the table")?);
    let data = b.take(len)?;
    match b.take(1)?[0] {
        0 => Ok(data.to_vec()),
        1 => unsnap(data),
        k => bail!("a block is packed in a way that Valerie doesn't know ({k})"),
    }
}

fn entries(block: &[u8]) -> Result<Vec<(Vec<u8>, Vec<u8>)>> {
    let tail = block.len().checked_sub(4).context("a block is too short")?;
    let restarts = u32::from_le_bytes(block[tail..].try_into()?) as usize;
    let mut b = Bytes(&block[..tail.checked_sub(restarts.saturating_mul(4)).context("a block is damaged")?]);
    let (mut out, mut key) = (Vec::new(), Vec::new());
    while !b.0.is_empty() {
        let (same, new, value) = (b.number()? as usize, b.number()? as usize, b.number()? as usize);
        if same > key.len() {
            bail!("a block is damaged");
        }
        key.truncate(same);
        key.extend_from_slice(b.take(new)?);
        out.push((key.clone(), b.take(value)?.to_vec()));
    }
    Ok(out)
}

/// Opens what Snappy packed.
fn unsnap(data: &[u8]) -> Result<Vec<u8>> {
    let mut b = Bytes(data);
    let size = usize::try_from(b.number()?)?;
    if size > 1 << 28 {
        bail!("a block is too large");
    }
    let mut out: Vec<u8> = Vec::with_capacity(size);
    let le = |b: &[u8]| b.iter().rev().fold(0usize, |n, x| n << 8 | usize::from(*x));
    while !b.0.is_empty() {
        let tag = usize::from(b.take(1)?[0]);
        let (len, back) = match tag & 3 {
            0 => {
                let n = tag >> 2;
                let n = if n < 60 { n } else { le(b.take(n - 59)?) };
                out.extend_from_slice(b.take(n + 1)?);
                continue;
            }
            1 => ((tag >> 2 & 7) + 4, (tag >> 5) << 8 | usize::from(b.take(1)?[0])),
            2 => ((tag >> 2) + 1, le(b.take(2)?)),
            _ => ((tag >> 2) + 1, le(b.take(4)?)),
        };
        let from = out.len().checked_sub(back).filter(|_| back > 0).context("a block is damaged")?;
        // It may repeat what it's just writing.
        for i in from..from + len {
            out.push(out[i]);
        }
    }
    if out.len() != size {
        bail!("a block is damaged");
    }
    Ok(out)
}

/// One field of a protocol buffer.
pub enum Field<'a> {
    Number(u64),
    Bytes(&'a [u8]),
}

/// The fields of a protocol buffer with their numbers. A damaged one ends early.
pub fn fields(data: &[u8]) -> Vec<(u64, Field<'_>)> {
    let mut b = Bytes(data);
    let mut out = Vec::new();
    let mut next = || -> Result<(u64, Field<'_>)> {
        let tag = b.number()?;
        let value = match tag & 7 {
            0 => Field::Number(b.number()?),
            1 => Field::Bytes(b.take(8)?),
            2 => Field::Bytes(b.block()?),
            5 => Field::Bytes(b.take(4)?),
            k => bail!("unknown kind {k}"),
        };
        Ok((tag >> 3, value))
    };
    while let Ok(f) = next() {
        out.push(f);
    }
    out
}

/// The field with this number, as the bytes of a message or a text.
pub fn message(data: &[u8], number: u64) -> Option<&[u8]> {
    fields(data).into_iter().rev().find_map(|(n, f)| match f {
        Field::Bytes(b) if n == number => Some(b),
        _ => None,
    })
}

pub fn words(data: &[u8], number: u64) -> String {
    message(data, number).map(|b| String::from_utf8_lossy(b).trim().to_string()).unwrap_or_default()
}

pub fn count(data: &[u8], number: u64) -> Option<u64> {
    fields(data).into_iter().rev().find_map(|(n, f)| match f {
        Field::Number(v) if n == number => Some(v),
        _ => None,
    })
}

#[cfg(test)]
#[path = "moving_leveldb_tests.rs"]
mod tests;
