use super::*;

fn number(mut n: u64) -> Vec<u8> {
    let mut out = Vec::new();
    while n >= 0x80 {
        out.push(n as u8 | 0x80);
        n >>= 7;
    }
    out.push(n as u8);
    out
}

fn block(b: &[u8]) -> Vec<u8> {
    [number(b.len() as u64), b.to_vec()].concat()
}

/// A log with these records, split over its pages as LevelDB does.
fn log(records: &[Vec<u8>]) -> Vec<u8> {
    let mut out: Vec<u8> = Vec::new();
    for r in records {
        let (mut rest, mut first) = (r.as_slice(), true);
        loop {
            let room = 32768 - out.len() % 32768;
            if room < 7 {
                out.extend(vec![0; room]);
                continue;
            }
            let n = rest.len().min(room - 7);
            let last = n == rest.len();
            let kind = match (first, last) { (true, true) => 1, (true, false) => 2, (false, false) => 3, (false, true) => 4 };
            out.extend([0, 0, 0, 0, n as u8, (n >> 8) as u8, kind]);
            out.extend(&rest[..n]);
            (rest, first) = (&rest[n..], false);
            if last {
                break;
            }
        }
    }
    out
}

fn batch(first: u64, changes: &[(&str, Option<&[u8]>)]) -> Vec<u8> {
    let mut out = [first.to_le_bytes().to_vec(), (changes.len() as u32).to_le_bytes().to_vec()].concat();
    for (k, v) in changes {
        out.push(u8::from(v.is_some()));
        out.extend(block(k.as_bytes()));
        out.extend(v.map(block).unwrap_or_default());
    }
    out
}

/// A table whose one block repeats parts of its keys, packed when `snap`.
fn one_table(rows: &[(&str, u64, Option<&[u8]>)], snap: bool) -> Vec<u8> {
    let entries = |rows: &[(Vec<u8>, Vec<u8>)]| {
        let (mut out, mut last) = (Vec::new(), Vec::new());
        for (k, v) in rows {
            let same = k.iter().zip(&last).take_while(|(a, b)| a == b).count();
            out.extend([number(same as u64), number((k.len() - same) as u64), number(v.len() as u64), k[same..].to_vec(), v.clone()].concat());
            last.clone_from(k);
        }
        out.extend([0, 0, 0, 0, 1, 0, 0, 0]);
        out
    };
    let rows: Vec<(Vec<u8>, Vec<u8>)> = rows.iter().map(|(k, n, v)| ([k.as_bytes(), &(n << 8 | u64::from(v.is_some())).to_le_bytes()].concat(), v.unwrap_or_default().to_vec())).collect();
    let mut data = entries(&rows);
    if snap {
        // Everything as it is, in one piece with a length of two bytes.
        let n = data.len() - 1;
        data = [number(data.len() as u64), vec![61 << 2, n as u8, (n >> 8) as u8], data].concat();
    }
    let index = entries(&[(b"zzzzzzzzz".to_vec(), [number(0), number(data.len() as u64)].concat())]);
    let mut foot = [number(0), number(0), number(data.len() as u64 + 5), number(index.len() as u64)].concat();
    foot.resize(40, 0);
    [data, vec![u8::from(snap), 0, 0, 0, 0], index, vec![0; 5], foot, 0xdb47_7524_8b80_fb57_u64.to_le_bytes().to_vec()].concat()
}

#[test]
fn the_newest_value_wins_wherever_it_is() {
    let dir = std::env::temp_dir().join(format!("valerie-leveldb-{}", crate::crypt::hex(&crate::crypt::random::<6>())));
    std::fs::create_dir_all(&dir).unwrap();
    let file = |level: u64, n: u64| [number(7), number(level), number(n), number(1), block(b"a"), block(b"b")].concat();
    let list = [[number(1), block(b"leveldb.BytewiseComparator"), file(0, 4), file(1, 5), file(1, 6)].concat(), [number(6), number(1), number(6), number(2), number(7), number(9), number(0)].concat()];
    std::fs::write(dir.join("CURRENT"), "MANIFEST-000002\n").unwrap();
    std::fs::write(dir.join("MANIFEST-000002"), log(&list)).unwrap();
    std::fs::write(dir.join("000005.ldb"), one_table(&[("k-gone", 1, Some(b"x")), ("k-kept", 2, Some(b"old")), ("k-table", 3, Some(b"here"))], true)).unwrap();
    std::fs::write(dir.join("000004.ldb"), one_table(&[("k-gone", 5, None), ("k-kept", 6, Some(b"newer"))], false)).unwrap();
    // Neither is in use any more.
    std::fs::write(dir.join("000006.ldb"), one_table(&[("k-dead", 9, Some(b"x"))], false)).unwrap();
    std::fs::write(dir.join("000003.log"), log(&[batch(9, &[("k-dead", Some(b"x"))])])).unwrap();
    let long = vec![7u8; 70_000];
    std::fs::write(dir.join("000007.log"), [log(&[batch(10, &[("k-long", Some(&long)), ("other", Some(b"x"))]), batch(12, &[("k-kept", Some(b"newest"))])]), vec![1, 2, 3, 4, 200, 0, 1, 5]].concat()).unwrap();
    let all = read(&dir, &["k-"]).unwrap();
    assert_eq!(all.keys().map(String::as_str).collect::<Vec<_>>(), ["k-kept", "k-long", "k-table"]);
    assert_eq!((all["k-kept"].as_slice(), all["k-long"].len(), all["k-table"].as_slice()), (&b"newest"[..], 70_000, &b"here"[..]));
    std::fs::remove_dir_all(&dir).unwrap();
}

#[test]
fn snappy_opens_and_refuses_damage() {
    // "abcd", then 8 more from 4 back, then 3 from 1 back.
    assert_eq!(unsnap(&[15, 3 << 2, b'a', b'b', b'c', b'd', 1 | 4 << 2, 4, 2 | 2 << 2, 1, 0]).unwrap(), b"abcdabcdabcdddd");
    for bad in [&[4, 1 | 4 << 2, 9][..], &[9, 0, b'a'], &[5, 3 << 2, b'a'], &[1, 2, 0, 0]] {
        assert!(unsnap(bad).is_err());
    }
}
