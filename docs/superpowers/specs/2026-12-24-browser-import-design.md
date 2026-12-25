# Import from another browser

Status: approved by the owner on 2026-12-24.

## Why

People choose a new browser once, and import is their first minute in it. Arc shut down on 2026-12-22, so its users are choosing now.
Other importers lose folders, merge spaces or stop halfway without saying so. Valerie's must bring everything, prove it, and still be
one click (owner, 2026-12-24: "'lossless' needs to actually be simple").

## What people get

One card per browser with one button: **Bring Everything Over**. The welcome guide, File › Import From and the command bar all open it.

1. **Click.** Macs ask once for permission to read that browser's saved passwords. The card says so beforehand, in one sentence.
   No other question is asked.
2. **It's there.** Spaces, folders, favorites, pinned and open tabs, bookmarks, history, passwords and sign-ins. The sidebar comes first,
   within a few seconds; history, passwords and sign-ins finish behind it, with progress on the card. Imported tabs stay asleep
   until they're clicked.
3. **A receipt.** "Everything came over: 612 tabs, 137 folders, 4 spaces, 652 passwords." If something couldn't, the receipt says
   "3 things need you" and lists each one with its reason and a button. It never says "everything" unless the counts match.
4. **Undo Import** is on the receipt and in the command bar.

A small **Choose What Comes Over** link opens a preview of the resulting sidebar with checkboxes. Nobody has to open it.

## Goals, and what would make this a failure

- Nothing goes missing silently: every tab, folder, space, bookmark and login found is either in Valerie or on the receipt.
- Same order, nesting and names. A page saved in two places stays in both.
- What was in Valerie before the import isn't changed, moved or merged.
- The old browser's files are only read, never written.
- Logins of different profiles never mix.
- Failure: a wizard with many steps, a wrong count, or a work space that opens signed in as the personal account.

Not included: payment cards and addresses, Arc's Easels, Windows and Linux (paused), and the iPhone app's own importer.

## Approaches

1. **Built-in readers, an automatic check, and an agent for the leftovers (picked).** Fast, free, private and testable. More code per browser.
2. **An agent does the whole import.** It could cope with any browser, but it's slow, costs money, needs an AI that is already signed in,
   can drop items without noticing, and would have to see private data. It can't promise lossless.
3. **Ask people to export files.** Simple to build, but it isn't hassle free, and exports leave out spaces, order and sign-ins.

The owner chose one button over the earlier design's compulsory preview, wants passwords and sign-ins included, and agreed the browser order.

## Rules for where things go

- **Profiles.** Each profile of the old browser goes to the Valerie profile with the same name if that one has no logins or site data yet.
  Otherwise it gets its own, "Work (Arc)", so two accounts never mix. "Choose What Comes Over" can join them instead. Its spaces use that profile.
- **Spaces** keep name, icon, colors and order. If Valerie has an empty space with that name, it's used. If that space has tabs, the import
  makes a second one, "Work (Arc)". A space without a name gets its profile's name.
- **Splits** come over as splits. **Names people gave tabs** stay after the page loads. A pinned tab keeps the address it returns to.
- **Favorites** go to the top of the pinned tabs in the first space of their profile, so they open with the right login. If the favorites row is
  on (`sidebar.favorites`, off by default), the old default profile's favorites go there instead. The import doesn't change that setting.
- **Bookmarks** become a closed folder called "Chrome Bookmarks" (or the browser's name) at the end of the pinned tabs, with the same folders. They
  also stay searchable. The same address in two folders stays in both. The reading list, closed tab groups, Edge's Collections and Vivaldi's saved
  sessions and web panels are folders in it.
- **Open tabs** go to the space they were in; for browsers without spaces, to one named after their profile. Tab groups become folders.
  They aren't archived automatically until they've been opened once; today's 24-hour rule would clear them away the next day.
- **Passwords** go to the vault of the matching profile. If Valerie already has a different password for that login, Valerie's stays and the
  receipt lists the login, without showing either password.
- **Sign-ins** go to WebKit, and along to Chromium the first time it shows a page in that profile. A profile Chromium already has data for keeps its own. In a profile the person chose to join, a site that already has
  cookies keeps them, and the receipt lists it. Some sites tie a login to the old browser (Google can); the receipt says that a few may ask again.
  Private-window data is never read.
- **History** never pushes out Valerie's own. The limit is `history.max_pages` (5,000), and the receipt says "the latest 5,000 of 21,300" when not all of it
  fits.
- **Extensions** can't be moved as they are. They're on the receipt, with a link to the store or a matching Valerie plugin.
- **Importing again** adds only what's new, and doesn't bring back what the person deleted from Valerie since. Each import keeps a record
  of source items by the old browser's own id (or its place and address where it has none).
- **People who used the older importer** have no such record. If a space already holds most of the source's tabs, it counts as that import: the new one
  fills in what's missing there instead of making a second copy.

## Safari is the exception

macOS gives other apps no way to read Safari's saved passwords, so the receipt asks for a password export from Safari, with one button to open it and one to pick the file.
All its files need Full Disk Access, so the card asks for that first. Its profiles become spaces, its tab groups folders, and its windows the open tabs.

## What each browser has of its own

- **Chrome, Edge, Brave, Helium, Chromium:** one space for each profile, window by window; a window with a name of its own is a space. Newer versions lock their
  bookmarks (and tabs) with the key to the passwords, so that is asked for first.
- **Vivaldi:** workspaces are spaces, stacks folders, tiled tabs splits. Notes stay behind.
- **Firefox:** containers are spaces with a profile of their own; one without an open tab only becomes a profile. All containers share the passwords.
- **Zen:** the same containers, but its workspaces are the spaces. **Dia:** chats and notes stay behind, and nothing can be read without the key.
- **Two browsers at once:** the second import never goes into spaces or profiles that the first one made. Undoing one leaves what both brought.
- **What the count shows and reading didn't find** is on the receipt as left over; the rest still comes.

## If permission is refused

- **Saved passwords refused:** everything else still comes over. The receipt offers "Unlock Passwords and Sign-Ins". For Dia 1.55 and later, the same
  key opens the sidebar, so the card says that before asking; old leftover files are never used in its place.
- **Folder blocked by macOS** (Safari, and other browsers on some Macs): the browser stays on the list as "Needs access", with a button to the right settings
  page. It's never hidden.

## Undo

Before it writes, Valerie saves its state and settings. The sidebar part goes in whole or not at all. Undo removes only what the import added: tabs, folders,
spaces, profiles, passwords, history, and the sign-ins of sites the import signed in. Things the person has added since stay, with their space and profile.

New spaces and profiles stay in the import's own notes until then, also when the person renames, moves or colors them, and only Keep writes them to the
settings. Imported tabs in a space the person already had are held one by one. With sync on, Keep first takes in what the other devices changed: a space
of theirs with the same name stays theirs, and the imported one becomes "Work (Arc)". What Undo and Keep still have to do is written down first, so quitting
halfway loses nothing.

Undo is offered for a day, or until the person presses **Keep** on the receipt. Until then, nothing imported goes to sync, iCloud Keychain or the phone, so undo can't
delete anything on another device. The receipt says "On your other devices after you press Keep". When passwords do sync, they carry the date the old
browser changed them, so an old one never beats a newer one from another device.

## Where the person's agent helps

The import itself never needs an AI. An agent gets what code can't know in advance:

- **The last step, after our own import is done and checked** (owner): "Let your agent finish anything we couldn't move?" with **Let My Agent Finish** and
  **No Thanks**. It's asked only when something is left over, and never starts by itself. The agent gets a brief written for this import: the browser and where
  its files are, what came over and where each profile and space went, the check's result, every leftover with its reason, what it may do about each kind,
  and what it must leave alone (everything already imported, passwords, cookies). It asks before it installs anything, and ends with what it did and what it couldn't.
- **Browsers Valerie doesn't know.** An agent reads that browser's files or export and writes a **Valerie import file** (documented JSON: spaces,
  folders, tabs, splits, favorites, bookmarks). `valerie import <file>` runs it through the same check, receipt and undo as a built-in browser.
- **Asking from outside.** Any connected agent can start an import, read the receipt and undo it, so "move me over from Arc" works in a chat.
- **Tidying up** ("sort these 200 tabs") happens only when asked, after the import.

Agents never see passwords, cookies or the key that unlocks them: the receipt gives them counts and site names only. They propose changes and
the person agrees before anything is installed.

## Browsers, in order

1. The card, receipt, undo and checks, with **Arc**.
2. **Dia, Ardia, Zen.**
3. **Chrome, Vivaldi** (workspaces and tab stacks), **Edge, Brave**, and Helium and Chromium, which share their format; then **Safari, Firefox**.

Each stage ships on its own once its checks pass. The website and the guide for agents are updated with each.

## How it's built

- Each browser gets a reader that turns its files into one common form, which holds ids, profiles, splits, custom names, icons and colors as well as
  today's titles and addresses. Reading, planning and applying are separate, so the preview, the import and its check use one plan.
- **The check:** the reader counts the raw items in the source without using the conversion code. After applying, Valerie's real state is compared
  with the plan and those counts. When Valerie's state differs from the plan, the saved state goes back; what couldn't be read is on the receipt.
- Files are read from a private copy, with their `-wal`, so a running browser doesn't matter. The copy is deleted straight after.
- Today's gaps to close: `src/import.rs` drops Arc's profiles, splits, icons and colors; imported names aren't kept as `custom_title`; `apply_import`
  drops repeated bookmarks and reports them as imported; Ardia's `parkedPins` are missed and pins copied across windows (`pinKey`) come twice; only one
  Firefox or Zen profile is read; signed-in Chrome bookmarks (`AccountBookmarks`) aren't read; blocked browsers vanish from `available()`.
- Formats learned so far: Zen `zen-sessions.jsonlz4` and `containers.json`; Ardia `session.json`; Dia `User Data/<profile>/tabs.db` (SQLCipher 4, key derived
  from "Dia Safe Storage", described in crabrowser/cra#79). They're read to learn the format; no code is copied.
- Chromium's passwords and cookies are encrypted with the browser's Safe Storage key from the Keychain. The key is held in memory only, never
  logged. Cookies go in through `platform::set_cookies`, which exists, extended with SameSite and with a way in for a profile that has no open tab.
- Work happens off the main thread. New dependencies for decryption and LZ4 are already in `Cargo.lock` through others where possible.
- Settings, all on by default: `import.passwords`, `import.sign_ins`, `import.open_tabs`, `import.agent_help`; `history.import` stays.

## How it's proven

- Made-up files per browser, shaped as that browser writes them, with the awkward cases: nested, empty and repeated folders, unnamed and same-named spaces, splits,
  several profiles, a browser that is running, a damaged file, thousands of tabs.
- For every browser: import equals source, importing twice changes nothing, undo returns the exact earlier sidebar, bookmarks, history and passwords, a failure halfway leaves no trace.
- Passwords and sign-ins: tested with made-up keys; a test searches the logs and the agent's view for the secrets.
- Undo and import go through the sync simulations and get an independent review, because they can lose tabs.
- A trial on the owner's real Arc data in a separate test copy, comparing counts, before Arc ships.

## Left to the builder

The card's exact look (within Valerie's design), file layout, the import file's field names, and which leftovers have a button.
