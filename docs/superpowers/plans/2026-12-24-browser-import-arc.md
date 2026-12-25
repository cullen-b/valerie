# Import, stage 1 (Arc) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** One click brings everything from Arc into Valerie, with a checked receipt, undo, and an agent for the leftovers.

**Architecture:** A reader turns Arc's files into one common form (`Found`). `moving::apply` puts that into `State` and writes a `Record` of what it added;
`moving::verify` compares both. Secrets (passwords, cookies) are read on a thread after the sidebar is in. New spaces and profiles live in an overlay in the data folder
until the person presses Keep, so nothing syncs that undo couldn't take back.

**Tech Stack:** Rust, rusqlite, CommonCrypto (in macOS, no new dependency), plain HTML/JS in `ui/welcome.html`.

**Spec:** docs/superpowers/specs/2026-12-24-browser-import-design.md

## Global Constraints

- The old browser's files are only read, from a private copy. Secrets are never logged and never reach an agent.
- What was in Valerie before isn't changed, moved or merged; accounts never mix.
- The receipt says "Everything came over" only when the counts match and nothing is left over.
- Page text: plain words, `textContent` only, no system names outside a platform check.
- Other browsers keep today's importer until their stage.
- Builds and tests run on mbp2 (`mbp2 cargo test …`), else `lowpri`.

## Files

- `src/moving.rs`: common form, apply, verify, record, undo, held overlay, receipt text. No App, no I/O except the record files.
- `src/moving_arc.rs`: Arc's sidebar to `Found`, and the independent count.
- `src/moving_chromium.rs`: bookmarks as trees, passwords and cookies of a Chromium profile, decryption.
- `src/moving_ui.rs`: `impl App`: the flow, messages to the welcome page, keep, undo, the agent's last step (child of app.rs, like logins_ui).
- Modify: `src/state.rs` (`Tab.imported`, held spaces), `src/passwords.rs` (held passwords), `src/platform.rs` (cookies for a profile without a tab, SameSite),
  `src/config.rs` + `config/default.yaml` (overlay, `import:` settings), `src/command.rs`, `src/ai.rs` (brief), `src/llm_guide.rs`, `ui/welcome.html`, README.

## Review Focus

- A space whose name exists already with tabs in it: a second space "Work (Arc)", never a merge (Task 2).
- Importing again after deleting an imported tab: it stays deleted (Task 2).
- Permission refused: the sidebar is still there, and the receipt offers to unlock (Task 5).
- Undo after the person added a tab of their own to an imported space: that tab, the space and its profile stay (Task 2).
- Quitting Valerie between import and Keep: overlay, receipt and undo are still there at the next start (Task 3).

---

### Task 1: Common form and Arc reader

**Files:** Create `src/moving.rs` (types), `src/moving_arc.rs`. Test: in `src/moving_arc.rs`.

**Interfaces:** Produces `Item::{Tab{id,url,title,name}, Folder{id,name,children}, Split{id,children}}`; `Found{browser, profiles: Vec<(key,name)>, spaces: Vec<FoundSpace{id,name,profile,icon,theme,pinned,today}>,
favorites, bookmarks: Vec<(profile key, Vec<Item>)>, history, left: Vec<Left{kind,what,why}>, raw: Raw{tabs,folders,splits,spaces}}`; `moving_arc::read(root: &Path) -> Result<Found>`.

- [ ] Tests on a made-up sidebar: nested folders, empty folder, split, unnamed space, two profiles, tab named by hand, `arc://` page, easel, item in no list, colors and icon.
  Assert the exact tree, that `raw.tabs == found.count().tabs + tabs in left`, and that a tab dropped by hand from the result makes `Found::check()` fail.
- [ ] Implement; run `cargo test moving_arc`; commit.

### Task 2: Apply, verify, undo, import again

**Files:** `src/moving.rs`, `src/state.rs`. Test: in `src/moving.rs`.

**Interfaces:** Produces `apply(&mut State, &Config, Found, &Choices, Option<Record>) -> Result<Record>` (restores the state itself when `verify` fails), `undo(&mut State, &mut Record) -> Vec<TabId>`,
`Record{browser, at, held, seen, profiles, spaces, added, left, counts, …}`, `Overlay{replace, profiles, spaces}`.

- [ ] Tests: import equals source; twice changes nothing; deleted stays deleted; same-named space with tabs; empty default spaces are replaced; old importer's space is filled in, not doubled; favorites per profile;
  undo gives the exact earlier sidebar, bookmarks and history; undo keeps the person's own tab; `verify` failure leaves no trace; imported open tabs aren't archived until opened; 5,000 tabs under a second.
- [ ] Implement; run; commit.

### Task 3: Held until Keep

**Files:** `src/config.rs`, `src/app.rs` (`start_sync`, `edit_config_spaces`), `src/state.rs` (`apply_remote`), `src/passwords.rs`.

**Interfaces:** Produces `moving::held() -> Option<Overlay>` read by `Config::merged`; `passwords::save_held`, `passwords::release`, `passwords::forget`; `State::held_spaces: BTreeSet<String>` (saved).

- [ ] Tests: a held space isn't in what sync sends and isn't touched by `apply_remote`; after keep it has `pinned_modified > 0`; `export` leaves held passwords out, and includes them once changed by the person.
- [ ] Implement; run; commit.

### Task 4: Passwords and sign-ins

**Files:** `src/moving_chromium.rs`, `src/platform.rs`.

**Interfaces:** Produces `key(secret) -> [u8;16]`, `open(value:&[u8], key, host: Option<&str>) -> Result<String>`, `logins(profile dir, key) -> (Vec<Login>, Vec<Left>, usize raw)`, `cookies(...)`;
`platform::profile_cookies(profile, cookies, keep_existing, done)`, `platform::forget_sites(profile, domains, done)`.

- [ ] Tests with a made-up key: v10 round trip, version 24's host prefix, wrong key gives an error and no text, blocked sites aren't counted, two rows for one login keep the newest, unreadable rows are in `left` by site name only, session cookies stay session cookies.
- [ ] Implement; run; commit.

### Task 5: The flow, the card and the agent's last step

**Files:** `src/moving_ui.rs`, `src/app.rs`, `src/command.rs`, `ui/welcome.html`, `src/ai.rs`, `src/llm_guide.rs`, `config/default.yaml`, README.

**Interfaces:** Commands `import` (Arc opens the card and starts), `undo_import`, `keep_import`, `import_receipt`. Page messages `bring`, `look`, `unlock`, `keep_import`, `undo_import`, `import_agent`. Event `{type:"moving", source, step, receipt}`.
Settings `import.passwords | sign_ins | open_tabs | agent_help`. `ai::import_finish_brief(&Record, &Config, exe) -> String`.

- [ ] Test: the brief names the browser, where each space went, every leftover and the limits, and holds no username, password or cookie value.
- [ ] Implement; check the page in Playwright (before, working, receipt with and without leftovers, refused, undone, preview), light text on small windows, keyboard.
- [ ] Commit.

### Task 6: Proof and release

- [ ] Whole test suite on mbp2; test copy with a made-up Arc folder through the real app: import, restart, undo, import, keep.
- [ ] Trial on the owner's real Arc data in a test copy; compare counts; remove what the trial stored.
- [ ] Independent review; fix; website line; publish.
