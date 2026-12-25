//! What only Edge has: Collections (which Microsoft took out in 2026, leaving their file behind) and shared workspaces.
use crate::moving_chromium::copy_of;
use anyhow::Result;
use serde_json::Value;
use std::path::Path;

pub struct Collection {
    pub id: String,
    pub name: String,
    /// Title and address of each page.
    pub pages: Vec<(String, String)>,
}

/// The collections in their order, and how many of the things in them have no page: notes and pictures.
pub fn collections(profile: &Path) -> Result<(Vec<Collection>, usize)> {
    let db = profile.join("Collections/collectionsSQLite");
    if !db.is_file() {
        return Ok(Default::default());
    }
    let (_copy, c) = copy_of(&db)?;
    let mut q = c.prepare("SELECT id, title FROM collections WHERE COALESCE(is_marked_for_deletion, 0) = 0 ORDER BY position")?;
    let all: Vec<(String, String)> = q.query_map([], |r| Ok((r.get(0)?, r.get(1)?)))?.collect::<rusqlite::Result<_>>()?;
    let mut q = c.prepare("SELECT COALESCE(i.title, ''), CAST(COALESCE(i.source, '') AS TEXT) FROM items i JOIN collections_items_relationship r ON r.item_id = i.id WHERE r.parent_id = ?1 AND COALESCE(i.is_marked_for_deletion, 0) = 0 ORDER BY r.position")?;
    let (mut out, mut others) = (Vec::new(), 0);
    for (id, name) in all {
        let mut pages = Vec::new();
        for row in q.query_map([&id], |r| Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?)))? {
            let (title, source) = row?;
            let source: Value = serde_json::from_str(&source).unwrap_or_default();
            match source["url"].as_str().filter(|u| u.starts_with("http")) {
                Some(url) => pages.push((title, url.to_string())),
                None => others += 1,
            }
        }
        out.push(Collection { id, name, pages });
    }
    Ok((out, others))
}

/// The names of its workspaces. Their tabs are kept in the person's Microsoft account, not on this computer.
pub fn workspaces(profile: &Path) -> Vec<String> {
    let v: Value = std::fs::read(profile.join("Workspaces/WorkspacesCache")).ok().and_then(|t| serde_json::from_slice(&t).ok()).unwrap_or_default();
    v["workspaces"].as_array().into_iter().flatten().filter_map(|w| Some(w["name"].as_str()?.trim().to_string()).filter(|n| !n.is_empty())).collect()
}

#[cfg(test)]
mod tests {
    use crate::moving_chrome::tests::names;

    #[test]
    fn collections_become_folders() {
        let dir = std::env::temp_dir().join(format!("valerie-edge-{}", crate::crypt::hex(&crate::crypt::random::<6>())));
        let p = dir.join("Default");
        std::fs::create_dir_all(p.join("Collections")).unwrap();
        std::fs::create_dir_all(p.join("Workspaces")).unwrap();
        std::fs::write(p.join("Bookmarks"), "{}").unwrap();
        std::fs::write(p.join("Workspaces/WorkspacesCache"), r#"{"workspaces":[{"name":"Team","count":4}]}"#).unwrap();
        let c = rusqlite::Connection::open(p.join("Collections/collectionsSQLite")).unwrap();
        c.execute_batch(r#"CREATE TABLE collections (id LONGVARCHAR PRIMARY KEY, title LONGVARCHAR, position INTEGER, is_marked_for_deletion INTEGER);
            CREATE TABLE items (id LONGVARCHAR PRIMARY KEY, title LONGVARCHAR, source BLOB, type LONGVARCHAR, is_marked_for_deletion INTEGER);
            CREATE TABLE collections_items_relationship (item_id LONGVARCHAR, parent_id LONGVARCHAR, position INTEGER);
            INSERT INTO collections VALUES ('b', 'Second', 1, 0), ('a', 'First ü', 0, NULL), ('x', 'Thrown away', 2, 1);
            INSERT INTO items VALUES ('1', 'One', CAST('{"url":"https://one.example/","websiteName":"One"}' AS BLOB), 'website', 0), ('2', 'Two', '{"url":"https://two.example/"}', 'website', NULL), ('3', NULL, NULL, 'annotation', 0), ('4', 'Gone', '{"url":"https://gone.example/"}', 'website', 1);
            INSERT INTO collections_items_relationship VALUES ('2', 'a', 1), ('1', 'a', 0), ('3', 'a', 2), ('4', 'a', 3), ('1', 'b', 0);"#).unwrap();
        drop(c);
        let f = crate::moving_chrome::read("edge", &dir, None).unwrap();
        assert_eq!(names(&f.bookmarks[0].1), "Collections[First ü[One Two] Second[One]]");
        assert_eq!(f.left.iter().map(|l| l.what.as_str()).collect::<Vec<_>>(), ["1 note or picture in a collection", "The workspace Team"]);
        std::fs::remove_dir_all(dir).unwrap();
    }
}
