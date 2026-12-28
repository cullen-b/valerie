# Valerie for iPhone and iPad

A native browser (Swift, SwiftUI, WebKit) with the spaces, tabs and themes you have in Valerie on your computer. It
runs on iOS 17 and later. It's built with the iOS 27.1 SDK, and everything newer than iOS 17 is behind an availability check.

## On your phone tomorrow

1. Connect the iPhone to this Mac with a cable and unlock it. If it asks, tap **Trust** and type its passcode.
2. Turn on Developer Mode, once per phone: Settings, Privacy & Security, Developer Mode (at the bottom). The phone restarts;
   unlock it and tap **Turn On**. If the switch isn't there yet, do step 3 first: iOS shows it after a Mac with Xcode has talked to the phone.
3. In the Terminal on this Mac:

   ```sh
   ~/code/valerie/ios/scripts/install-on-phone.sh
   ```

   It builds Valerie, adds the phone to the developer team if it's new, installs the app and opens it. If something is
   missing, it says what in one sentence; fix that and run it again.
4. On the phone, tap **Sync Through GitHub**, then **Sign In With GitHub**. Copy the code, paste it on GitHub's page and approve
   Valerie: the page closes by itself. GitHub only has a sign-in that reaches all your repos. To let Valerie reach just the one,
   tap **Use a Token Instead**, then **Open GitHub**. GitHub opens inside Valerie with the steps under it, and everything is
   filled in but one thing: under Repository access, choose **Only select repositories** and pick `valerie-sync`. Tap **Generate token** (twice: GitHub asks once more) and copy it. If your passkey does not work in there, the button
   next to Close opens the page in another browser.
5. With a token, tap **Paste**. If the phone asks for your sync passphrase, type the one from your computer, once. It does not ask when the
   key has already arrived through iCloud Keychain.

Without a computer or a GitHub account, tap **Not Now** when Valerie asks about your computer. Sync can be set up later: Settings, **Set Up Sync**.

To get a newer version later, do step 3 again. Your tabs and sign-in stay.

## TestFlight

Builds go to TestFlight as soon as a change is committed and checked: `ios/scripts/testflight.sh ship --yes-upload <commit>`.
Steps 1, 4 and 5 are done once and are here for reference.

1. **The app record.** In [App Store Connect](https://appstoreconnect.apple.com/apps): Apps, +, New App, iOS, bundle ID `dev.valerie.browser`,
   any SKU, and a name. Names are unique across the whole App Store, so "Valerie" may be taken; the name under the icon
   on the phone stays "Valerie" whatever you pick.
2. **Archive**: `ios/scripts/testflight.sh archive [commit]`. It builds a clean copy of that commit (HEAD if you name none),
   not the folder, so unfinished edits stay out. The build number is the number of commits, so it goes up by itself.
   Xcode's compile cache makes a build after a small change take seconds, not a minute.
3. **Upload**: `ios/scripts/testflight.sh upload --yes-upload`. Your own team can test the build a few minutes later.
   Every night the newest build also goes to the external group "Public" and its [public link](https://testflight.apple.com/join/kdwHpMn2),
   once Beta App Review approves it (`.github/workflows/testflight-public.yml`; `gh workflow run testflight-public.yml` does it now).
   With `TESTFLIGHT_INTERNAL=1` in front, a build stays on the team (`testFlightInternalTestingOnly`). The first time, Xcode asks Apple for a distribution
   certificate that Apple keeps ("cloud-managed"), because this Mac has none of its own.
   `ios/scripts/testflight.sh ship --yes-upload [commit]` does steps 2 and 3 in one go and says how long each took.
4. **The encryption question.** Valerie encrypts synced tabs with libsodium's XChaCha20-Poly1305 and Argon2id, which are
   published, standard methods but not the ones built into iOS. The owner answered App Store Connect's questions for build
   757 on 2026-12-19 ("standard encryption algorithms"), and Apple recorded that the app uses no non-exempt encryption.
   `ITSAppUsesNonExemptEncryption` in `Config/Info.plist` carries that answer, so later builds aren't asked. It is a legal
   statement by the account owner: ask them before changing it, and again if the app's encryption changes or it is to be
   sold in France. On 2026-12-22 the owner confirmed
   that the answer still holds with Tailscale, which adds WireGuard, Noise and Go's own TLS (all published, standard methods).
5. **The tester.** In the app's TestFlight tab, make an internal group with your Apple account in it, then install TestFlight on the phone.

## Build and run

Open `Valerie.xcodeproj` in Xcode 27.1 or later and run the `Valerie` scheme, or:

```sh
cd ios
xcodebuild -project Valerie.xcodeproj -scheme Valerie -destination 'platform=iOS Simulator,name=iPhone 17e' build
```

Builds for a real device are signed automatically by team 69JL3L3WVB, which this Mac is already set up for. Another Mac
needs an account of that team in Xcode (Settings, Accounts). `scripts/install-on-phone.sh --build` only builds, so that the next install is quick.

## Test

`scripts/ui-test.py` is how agents run all of these: it queues everybody's requests and runs them together on the other Mac,
with one build and each kind of device started once (`--help` explains it). What follows is what it does underneath.

```sh
cd ios/ValerieKit && swift test     # formats, merging, sync, layout, search; runs on a Mac without a simulator
cargo test ios_compat               # the same fixtures through the desktop's real code
RUNS=60000 COUNT=1 swift test       # more random syncs (normally 3,000 of each kind); COUNT prints what several Macs lost and what came back
WRITE_FIXTURES=1 swift test         # after a change to merging: writes the fixtures again, for `cargo test ios_compat`
TEST_RUNNER_SHOTS=/some/folder TEST_RUNNER_SYNC=/demo/folder xcodebuild test -project Valerie.xcodeproj -scheme Valerie -destination …
```

The UI tests (`ValerieUITests`) walk through the app on real pages and save a screenshot of each stop. `SYNC` is a
folder laid out like the sync repo (`config.yaml`, `devices/<id>.json`). `TouchTests` drags and swipes with a pretend
finger in whatever shape the device has, and `ShapeTests` checks where the pages, the controls and the sidebar are
and which swipe does what; run them on an iPhone, an iPad and an iPhone Duo, closed and open.
`FirstRunTests` signs in to a pretend GitHub, `ValerieUITests/github-stub.py`, whose address goes in `TEST_RUNNER_GITHUB`,
starts without sync, and walks through the tour. With `TEST_RUNNER_SNAP=<folder>` each stop asks for its picture with a
`<name>.ask` file there, because a closed iPhone Duo’s own screenshots are black. `film(name)` and `cut(name)` do the same for a film (`<name>.mov`).

Debug builds read these environment variables: `VALERIE_PROFILE` (its own data), `VALERIE_FRESH` (start empty),
`VALERIE_WELCOMED` (skip the first screens), `VALERIE_SPACE` (the space to start in; the UI tests use Personal),
`VALERIE_SETTINGS` (YAML that takes the place of the synced settings), `VALERIE_OPEN` (addresses to open, with spaces between them),
`VALERIE_UNDO_STAYS` (seconds that a message with a button stays), `VALERIE_ADD_EXTENSION` (a .zip file to add, as if you had picked it), `VALERIE_SYNC_FOLDER` (sync through a folder instead of
GitHub), `VALERIE_ICLOUD_FOLDER` (a folder that stands in for iCloud, which a simulator isn't signed in to), `VALERIE_GITHUB_API` and `VALERIE_GITHUB_SITE` (other addresses for GitHub's API and website).

## What's where

| Folder | What it holds |
| --- | --- |
| `ValerieKit/Sources/ValerieCore` | No UIKit: settings, spaces and tabs, encryption, merging, sync, command bar matching, layout rules |
| `ValerieKit/Sources/ValerieUI` | The interface and the web views |
| `Valerie`, `Config` | The app target: launch, background refresh, actions for Shortcuts, icon, Info.plist, build settings |
| `ValerieWidgets`, `ValerieShare`, `Shared` | The widgets, the share sheet, and the actions that the widgets and the app both have |
| `fixtures` | Files that both the phone's tests and `src/ios_compat.rs` read, so neither side can change a format alone |
| `scripts` | `install-on-phone.sh`, `testflight.sh`, `publish-testflight.py`, `generate-defaults.py`, `strings.py`, `build-blocklist.sh`, `make-shortcut.sh`, `make-icons.py` |
| `screenshots` | What the app looks like on each device |

- **Settings** come from the synced `config.yaml` on top of `config/default.yaml`. After changing a default that the
  phone uses, run `scripts/generate-defaults.py` (a test fails until you do). The phone's own settings are under `mobile:`.
- **Languages**: German, Japanese, Spanish, French, Brazilian Portuguese and Simplified Chinese, else English; iOS has the switch (Settings, Apps,
  Valerie, Language). `Text("…")`, `say("…")`, `MenuEntry(title: "…")` and `String(localized: "…")` are translated, a plain `String` isn't. The texts are in
  `Shared/Localizable.xcstrings` (app and widgets), and beside the share sheet and AutoFill. After you add or change a text, run
  `scripts/strings.py`: it builds the app, collects the texts and says what's missing. `--missing de` prints those and `--take de file.json` puts the
  translations in. A text without one shows in English. Never compare a text that people see (`MenuEntry.key` stays English), and keep whole sentences
  in one text. Claude wrote the translations; they're marked `needs_review` until somebody who speaks the language has read them.
- **Blocking** uses the lists of `content_blocking.lists`, the site rules (`rules:`, block and hide) and lists that you add in Settings → Ad
  Blocking, which stay on this device. `ValerieCore/AdFilters.swift`, `AdRegex.swift` and `AdRules.swift` are `src/filters.rs`,
  `src/filter_regex.rs` and `webkit_rules` of `src/blocking.rs` again, and `fixtures/filters.json` holds both to the same rules, letter for letter
  (after a change on the desktop: `cargo test -- --ignored write_ios_filters`, then port what the phone's test names).
  `Web/Blocker.swift` downloads the lists every `refresh_days` (`mobile.ad_list_downloads`), a few seconds after the start, over https and up to 15 MB
  each. Pages keep the rules that they have until WebKit has compiled the new ones, and a failed download or compile changes nothing. Compiling the
  standard lists takes about 420 MB in WebKit's own process, so it waits when memory is short, and stops after three starts that didn't survive it.
  Until the lists are here, [StevenBlack/hosts](https://github.com/StevenBlack/hosts) blocks: it comes with the app, because its licence allows that.
  `scripts/build-blocklist.sh` refreshes it. A page that you open yourself is blocked only by a filter for pages (`$document`).
  Not on the phone: scriptlets, hiding by a page's text, hiding by a list on Google's own sites and `youtube_ads`, which need a script in every page.
- **The first run** (`Views/Welcome.swift`) offers each way to sync that works on this device (`routes` in `SyncController.swift`), and
  starting without. Another way to sync is a case of `SyncRoute` (`ValerieCore/FirstRun.swift`) with its words and its form in
  `Views/SyncSetup.swift`, around `SyncSteps`, which has the passphrase and how it went; with more than one, Settings asks which too. The steps on GitHub follow the page's address only, never what is on the page. With sync on, it then asks for
  notifications (`mobile.ask_notifications`, `NotifyAsk`): iOS asks once per install, so the step says why first and leads to nothing else.
- **The tour** runs once after the first setup (`mobile.tour`), and again only from Settings. Everything it says is in
  `ValerieCore/Tour.swift`, by the shape of the device and whether sync is on. It points at views marked with `.tourSpot(…)`.
- **Sync through iCloud** (`ValerieCore/ICloudSync.swift`) has the same files. How they lie there is in `ValerieCore/CloudFiles.swift`, which the
  Mac's helper compiles too, and `fixtures/icloud-lines.json` holds the helper and `src/cloud_icloud.rs` to the same words. iCloud shows only
  with `sync.offer_icloud` and an iCloud account on the device. When nothing is there yet, the phone chooses the passphrase.
- **Sync** reads the repo that the desktop writes and only ever writes this phone's own `devices/<id>.json.enc`. The key
  comes from iCloud Keychain, or from the passphrase typed once. The first sync joins the phone's tabs with the
  computer's instead of replacing them.
- **Saved tabs are never lost to an old copy.** A computer takes a space's whole list from the device with the highest
  `modified`. So the phone remembers the list it last got, repeats its own edits on any newer one before it sends it
  (`ValerieCore/Replay.swift`), and numbers its edit two above that list instead of using the time. An edit made on a
  computer in the meantime is then always the newer one. Until the phone has seen another device's list of a space, it
  sends its own with 0, which never replaces anything.
- **A list that a computer already has goes up one below its number**, with the real number in `theirs`, which only phones read. So a
  computer leaves it alone, unless its own list is older: it lost its saved state, is back from a backup, or gave the name to
  another space. Such a computer takes the phone's list at its first sync, and then shows a number that no list of its own ever had.
  That tells the phone what happened, and it sends the list again under its real number. The phone's own edits go up in steps of two,
  so that the number below one is never that of an older list. Build 786 and older ones went up in steps of one, so after an update the
  lists from before it keep their real number until their next edit. The number is 0 while a computer has the name in two cases
  (below).
- **Beside another phone with an older version (build 786 or before), lists keep their real number**, because such a phone can take the
  lower number for an older list, and then bring back what was removed from it. A phone's file says with `below` that its version knows
  better. A file without it counts until it's 30 days older than the newest file in the repo. As long as it counts, a computer that
  lost its saved state can lose tabs, as it could with those builds. If the old phone syncs again after that time, its file counts
  again from this phone's next sync on. A tab that's removed or moved around that time can come back once, or be in two spaces. When
  the old phone gets the update, each list keeps its real number until its next edit.
- **A tab saved on the phone stays pending until another device's list shows it**, however long that takes; no time limit
  is involved. A removal is only pending until it has gone up once. If a newer list from another device still has the tab
  after that, the tab comes back on the phone, because someone may have saved it again. What has gone up is read from the
  phone's own file in the repo, so this also holds when an answer got lost.
- **A tab moved to another space, or to or from the favorites, stays in both lists on the computers for a while**
  (`ValerieCore/Moves.swift`). A computer that slept can keep its own version of the new list and still take the old list,
  and then it would have the tab in neither. So the phone shows the tab only in its new place, but leaves it in the old
  list that it sends until every computer's current file shows it in the new one. Then it takes it out of the old list. A
  computer whose file is missing or can't be opened is waited for too, but not one that last synced over 30 days before the
  newest one. If someone deletes the new one of the two on a computer in the meantime, or the whole space it's in, the old
  one stays. If both spaces are deleted, the tab goes with them.
- **The phone's own file can know more than the phone**, after it was restored from an older backup or lost what it had
  saved. Then what's in the file is the phone's own edit again, before it looks at anything else. So tabs that were saved since the
  backup stay, also when their space was renamed or deleted in the meantime, or no computer's file is there. What was removed
  between the backup and the file stays removed. Two things can come back: a tab that a computer removed after it had taken it
  from the phone (with several computers, any tab that one of them removed since the file went up), and, when the phone lost all
  that it had saved, a tab that a computer removed from a list that never had a number. The file has no saved tabs for a space
  that the settings dropped, so a tab that was only there is lost with the phone's memory.
- **A saved tab that's missing from a newer list** counts as removed only if the device that sent the list was seen to have
  had the tab while it was up to date with the others. Otherwise the phone adds it again, and a tab that was really removed
  comes back once. With one computer that happens only when both sides changed something before they had synced, for example to a
  tab that was just saved or moved on the phone, and was removed on the computer before the phone heard that it had arrived.
- **With two or more computers, a tab that you removed can come back**, also in ordinary use: when you remove it on a computer that
  was behind another one the last time the phone saw its file. The phone can't tell that from a computer that never had the tab, and
  it keeps the tab, because removing it again is a smaller nuisance than losing it. Every saved tab that a sync does take away
  goes in the phone's list of closed tabs, where it can be reopened.
- **Spaces follow the computers.** A space that the settings no longer name, and that the computer that synced last no longer
  has, goes away on the phone too. If it was renamed, its tabs and pending edits move to the new name. The phone
  tells by the list's number, which stays the same in a rename, and by its tabs. If it was deleted, its tabs can be
  reopened, and a tab that the phone had saved there before any computer heard of it goes to the first space. A space that was
  renamed and lost over half of its tabs before the phone looked counts as deleted. Nothing is lost then, but what was on its way to
  it goes to the first space.
  The phone never sends saved tabs for a space that the settings dropped. A computer makes a space again when another
  device's file still has pinned tabs in it, so one that was just deleted or renamed can come back there.
- **A space can have a lock** (`mobile.space_lock`; `Space.locked`, `PrivateCover`). It's kept on the phone. The cover is there from the start and
  whenever you leave Valerie; one check opens all locked spaces. Search, closed tabs, links from other apps and bug reports leave a hidden space
  out, but History can't: visits don't say which space they were in. `VALERIE_LOCK=4` says yes after 4 seconds in a test.
- **Spaces can be made, renamed and removed on the phone** (`mobile.space_editing`; `SpaceEdits.swift`, and `src/space_edits.rs` on computers). It
  shows on the phone at once. The phone still never writes `config.yaml`: it lists what you did as `space_edits` in its own file, a computer
  writes that into the settings, once, and says in `took_space_edits` of its file how far it got. Until then the phone puts its edits on top of
  the settings, and its file keeps the names that computers know, because one with an older Valerie would take a new name for another space. A
  computer that slept still lists the old spaces, so both sides read its file as if it had heard of the edits already. They stay in the phone's
  file for 30 days for that. If a computer has made a space of its own by the new name meanwhile, that one gets the tabs of both. When a clash in
  `config.yaml` brings an old name back, the computer whose lines won repairs it (`plan` in `src/space_edits.rs`). Without sync they just stay on the phone. When the phone meets a repo for the first time, the spaces that only it has join
  the ones there, and what you renamed or removed before stays out of it. A new space shares the sign-ins of the one you were in. A removed
  one's tabs go in the list of closed tabs. `SpaceEditTests.swift` plays random histories of this with one or two Macs.
- **A name can be used again for another space.** A computer's numbers for a list only go up. If one shows a lower number than
  before, or the same one with other tabs, another space has the name now, or the computer is back from a backup. With one
  computer, the phone follows the space that got the name. Where it can't tell, it keeps the tabs of both, so tabs that were
  removed with the old space can come back. They do when you delete a space on the computer and make a new one with its name.
  If the old space was the one that changed last, the computer first takes its list from the phone's old file, over the other space's
  tabs. The phone gives those back at its next sync, together with the old space's if the computer's file had those already.
  **One case can still cost a computer tabs:** on the computer you delete or rename a space and give its name to another one, and
  before the phone has read of that, you edit the old space on the phone, or the one with its name on the computer. The computer
  takes the phone's list over the other space's tabs, because it goes by the name and the number. If the phone still reads the file
  that the computer wrote before that, it gives the tabs back. If not, those that the phone had seen are in its closed
  tabs, and newer ones are only in the sync repo's history. This can't happen any more once the computer's change is in the repo,
  because the phone reads before it sends. Only a change in the desktop app can prevent it.
- **A computer that lost its saved state, or is back from a backup, gets its tabs again** from the phone's file, at its first sync. So what
  you save there after that is added to them. A tab that you removed there since the phone last looked comes back as well.
  The file that a computer writes just before that still has the lists from the backup. The phone doesn't join those with its own, so
  what was removed or moved since the backup stays that way. It does join them when it has edits that the computer hasn't seen
  and fewer than half of the old list's tabs are still here, because the list may then be another space's.
  The phone's file has to be there. If it isn't, or you edit a list or delete or rename a space in the few seconds before that first
  sync is done, the phone takes what's missing there as removed. Those tabs are in its closed tabs.
- **Three rare cases are still wrong.** One: the phone offers a list as N−1, and someone edits that list on a computer in the
  one second that gives it the number N. The phone can't tell the two lists apart, and the edit can get lost. Two: what you
  remove on a computer that lost its saved state comes back if the phone hadn't synced before. Three: a list that nobody ever edited
  has the number 0, which never replaces anything, so a computer that lost such a list doesn't get it back.
- **Three more cases can bring a removed tab back once**, without losing any. One: a device's clock is more than 30 days ahead
  of the others, or an older phone's clock is more than 30 days behind. The older phone's file then looks too old to count. Two:
  a phone goes back to an older build of the app. Three: an older phone that never had a Mobile space looks like a computer.
- **Names that differ only in case are one space**, as they are for the computer (A to Z only). If someone changes `work` to `Work`
  in the settings file by hand, the computer has both, and puts what the phone sends into the first. So the phone shows both lists
  as one and sends them together. A tab that you remove there comes back for as long as the computer's other one has it.
- **Several computers can still lose tabs to each other**, because the newest list replaces the others. The phone adds what it
  knows of, but not what it never saw. `SpaceTests.swift` and `PhoneEditTests.swift` count such tabs apart from the ones that the phone is to blame for.
- **Stop Syncing cuts the link**: the phone forgets what the other devices had, and which computers there were. Connecting again, to the same repo too, joins
  the lists as the first sync did, so nothing that was removed in between goes away on a computer. "Use Another Token" (or "Sign In Again")
  only swaps the token, and sync goes on where it was, unless the app closes before there's a new one.
- **Sent tabs** (`ValerieCore/SentTabs.swift`, `ValerieUI/SendTab.swift`, on the computer `src/sent_tabs.rs`; `sync.send_tabs`) are in the sender's own
  encrypted file, in `sent`, with the id of the device they're for. Nobody writes another device's file. A device says with `takes_tabs` that it opens
  what comes, so one with an older version, or with the setting off, can't be picked. The receiver keeps the ids of what came in the same file as its
  tabs: after a restart both are there, or neither is and the tab comes once more. A tab stays in the sender's file for a week from when it first
  went up, and nobody compares two devices' clocks. A device that's off for longer than that week doesn't get it. At most 300 wait at a time: the
  next one is refused with a message, and none is dropped to make room. What came isn't archived until you've been told (on a computer: until its
  space was on screen with somebody there), also when the app was stopped in between. A copy of these notes, `sent-tabs.json`, is written after the
  state and only read when the state has none, because an older version drops them when it saves. An entry that can't be read is skipped, and the
  others still come. Logs and web pages only get to see "Tab from" and the device's name. Devices with the same name are all offered, with when each was
  last heard from, because a phone that was installed again leaves its old self behind. Only http and https
  addresses travel, never private tabs, and only sealed files count. `fixtures/sent-tabs.json` holds both sides to the same format.
- **Handoff** (`HandsOff` in `ValerieUI/SendTab.swift`, `mobile.handoff`) offers the address of the page on screen to your other Apple devices nearby, never a private one.
- **A sync that fails is tried again** while the app is in front: after 15 seconds, then each time twice as long, up to 5
  minutes. When only you can fix it (a token that's refused or can't save), it waits for you.
- **Closing and removing** are different things, as on the computer. Closing a pinned, kept or favorite tab (also when a page
  or a download does it) puts its page away and leaves the tab where it is. "Close and Remove from Sidebar", "Unpin (no longer saved)",
  "Delete Folder and Its Tabs" and moving it to Today take one out, and they do so on every device. Each says so and
  offers Undo, which puts the tab back in its place with the address it was saved with. Showing a saved tab beside the page
  leaves it saved. Moving one to a space that computers don't get (Mobile) or that none of them shows yet makes a copy.
- **What's kept on the phone**: its files open only after the first unlock since it started. Other devices' tabs
  (`devices.json`) and the downloaded sync files stay out of backups, and Stop Syncing deletes them. The sync key goes to
  iCloud Keychain unless `passwords.icloud_keychain` is false. The GitHub token, and a key that isn't for iCloud, never leave
  the device, not in a backup either. Site icons come from a site's front page and its usual icon files; the full address
  of a tab is never fetched for one. Only text in the shape of a GitHub token is ever sent to
  GitHub, and a token that worked is cleared from the clipboard after Paste.
- **Passwords** (`ValerieCore/Logins.swift`, `Web/LoginFields.swift`, `Views/LoginBar.swift`, `Views/PasswordsView.swift`; `mobile.passwords`) are the
  logins of `passwords:` on a computer. They're one Keychain item that opens only while the device is unlocked and is in no backup and not in
  iCloud. iOS keeps it when the app is deleted, and Stop Syncing leaves it too. With `sync.encrypt` and `sync.passwords`, each device writes
  `devices/<id>.passwords.enc`, and the newest change wins, also a deletion. Two changes in the same second would leave two computers apart, so the
  phone picks one and gives it a later time. A change made here is always later than the one it replaces, whatever another device's clock said.
  A file that doesn't open is skipped, and with a locked Keychain, or when the files weren't read, nothing is written.
  Somebody who holds your phone could set up sync with a repo of their own. So logins only go to the repo and key they went to before
  (`SyncReading.home`, kept as `DeviceSettings.loginsGoTo`). With any other, `syncPasswords` sends and takes nothing while logins are saved here,
  and the tabs sync on. Valerie asks once, in words and then with Face ID; after a no, the list has a "Sync Passwords" button.
  In the same way `face_id: false` waits for "Stop Asking on This Device" in the list (`opensLoginsOn`), because others can write the settings;
  a request from the phone can't change `mobile.passwords` at all. Both need a passcode on the device.
  The list locks when you leave its last screen or the app. A page's cookies and logins are of one profile (`Page.profile`).
  Renaming a login sends a deletion of the old name; a computer keeps that name's one-time-code key, which exists nowhere else.
  A page's script lives in a world of its own. It says that you tapped a sign-in field, with a key made for that tap. The logins are shown by
  the app, never by the page, only for exactly that origin over https (or on this device), in the page itself or a frame. In a frame of another
  site (App Store Connect's sign-in is one) they're that site's, the bar names it, and `passwords.in_frames: false` turns it off.
  After your tap and Face ID, one password goes into that frame, and the script takes it only with that key. Copies stay on this device's
  clipboard for a minute. In tests, `VALERIE_LOCK=1` stands for a Face ID that says yes, `no` for one that doesn't, and `yes,no` for one after the other.
- **Passwords in other apps** (`ValerieAutoFill`, `ValerieUI/AutoFill.swift`, `ValerieLinks/AutoFillBox.swift`; `mobile.passwords.other_apps`): an AutoFill
  extension, off until you turn it on in iOS. While it's on, the app leaves it a copy of the logins in a keychain group of its own
  (`dev.valerie.browser.autofill`), the only one that the extension can read. The Keychain opens that copy only with Face ID, Touch ID or the passcode,
  each time and whatever `face_id` says. Only the app writes it, when a login changes and when Valerie comes to the front, and removes it when AutoFill is off.
  iOS itself knows the sites and names, for its suggestions, but no password.
- **Passwords from another app** (iOS 26): Apple's Passwords and Chrome can export to Valerie, because the extension says `SupportsCredentialExchange`. iOS then
  opens the app with a token (`TakesExports`), and the import screen shows what came. Passkeys can't come along.
- **Apple Passwords…** in the bar over a sign-in field (`PickPassword`; `mobile.passwords.apple_button`) opens two real sign-in fields. iOS offers its Passwords
  key there, and no app can open that list by itself. What you pick goes into the page the same way as one of Valerie's logins.
- **The app's icon** comes in ten colors and six fun drawings (`Views/IconView.swift`, `mobile.icon_choice`). `scripts/make-icons.py` makes them all, for
  the Mac too, from layers that say what they become in each look: default, dark, and tinted (which clear uses as well). The usual icon is a layered
  Icon Composer file (`Valerie/AppIcon.icon`), so it gets real glass. The others are flat pictures of each look in the asset catalog, because Xcode
  adds 2 to 3 MB of pictures for older systems to every layered icon. A new color is one more line in `COLORS`; a new drawing is
  `icons/<name>.svg` and a function that says which of its shapes are layers. Both also go in `IconView` and `src/app_icons.rs`.
- **Importing** (`ValerieCore/Importing.swift`, `Views/ImportView.swift`; `mobile.import_button`) reads the .zip that Safari exports (Settings, Apps,
  Safari, Export; from iOS 26 on a button opens that), or another browser's bookmarks (.html) and passwords (.csv). Safari names its files in your
  language, so a file's contents say what it is; payment cards are skipped. Bookmarks go in a folder among the kept tabs of a space you pick, at most
  5000 at a time, without pages which that space has already. A password that's here already is never replaced. In tests, `VALERIE_IMPORT` is the file
  that "Choose File…" takes.
- **VPNs** (`ValerieCore/VPN.swift`, `ValerieUI/VPN.swift`, `vpn/`): Tailscale is a Go library that `scripts/build-vpn.sh` builds. Run that once
  before you open the project in Xcode; the other scripts run it themselves. `scripts/build-vpn.sh --licenses` also rewrites the licenses
  that the app shows, so use it after a change to `vpn/go.mod`. `VPNTests` uses `vpn/testnet`, a tailnet without an account.
  iOS doesn't tell an app the names of your shortcuts, so they come from two places: a Mac writes the output of `shortcuts list` as
  `shortcuts` in its sync file once it sees a phone's file, and "Send Shortcuts to Valerie", a shortcut that `scripts/make-shortcut.sh`
  makes and Apple signs, sends this device's own. The app hands that file to the Shortcuts app through the share sheet.
  The design is in `docs/superpowers/specs/2026-12-22-space-vpn-design.md`.
- **Changes you ask a computer for** (`ValerieCore/Asks.swift`, `Views/Customize.swift`, on the computer `src/phone_requests.rs`)
  travel as `asks` in the phone's own sealed file, and a computer replies with `answers` in its own. It writes a claim first and
  starts only when that claim is in the repo and no other computer has one. One request runs at a time, on all computers together.
  A claim stops counting after 25 minutes, and its computer uses no answer later than 15. Without a sync passphrase nothing is sent.
- **Apple's model on the device** (`ios/ValerieModel/`, `ValerieUI/DeviceModel.swift`, `Web/PageFilter.swift`, `Comparison.swift`,
  `Views/OnDevice.swift`) filters a page's list and compares tabs, on iOS 27 with Apple Intelligence. The framework brings hundreds of libraries,
  so only `ValerieModel.framework` uses it. The app carries that framework but doesn't link it, and loads it when somebody uses one of the two.
  (`-delay_framework` can't do this: the linker ignores it while the app supports iOS 17.) `scripts/testflight.sh` refuses an archive that
  would load either at launch. Prices and which facts count are checked in code
  (`ValerieCore/PageWish.swift`, `PageFacts.swift`). In tests, `VALERIE_MODEL=ready` puts a simple stand-in there, and `real` asks the model that
  the simulator borrows from its Mac, if that has one.
- **Ask About This Page** (`ValerieCore/PageParts.swift`, `ValerieUI/PageChat.swift`, `Views/PageChatSheet.swift`, `mobile.ask_page`): a chat about the open
  page with that same model, in Page Tools and as the command `ask_page`. The page is cut into parts under their headings. A question gets the
  parts that share its words. "Summarize" goes through all of them in turn and then answers from its notes. When an answer didn't see the whole page, it says so.
  The page's text stands between two lines with a random mark, the model has no tools, and links in an answer are plain text. The chat goes with its sheet, so
  private tabs have it too. Prompts and sizes are the app's: the framework only takes text and streams text back (`answer`, `room`, `tokens` in `Door.swift`),
  so another model can go behind it without a change to the sheet.
- **Agents' requests** (`ValerieCore/AgentAsks.swift`, `AgentDesk.swift`, `AgentCloud.swift`, `Views/AgentCard.swift`, on the computer
  `src/phone_asks.rs` and `mac/phone-helper`): when an agent calls `ask_user` and nobody is at the computer (`mcp.ask_on_phone`), the request
  also lies in your private iCloud database (zone `Agents`, types `AgentAsk` and `AgentAnswer`, one field `sealed`), sealed with the sync key. A
  subscription there makes iCloud send the notification. Done on the request's page sends that site's cookies back; a pick sends none. TestFlight
  and release builds use the container's Production schema, so a new type or field has to be deployed there first. `AgentTests` uses a folder instead.
- **Agents at work** (`mobile.agents_at_work`, `Views/AgentWork.swift`, on the computer `show_work_on_phone` in `src/agents_ui.rs`): while an
  agent uses a tab, the computer keeps a sealed record `work-<computer>` in the same zone. It has the type `AgentAnswer`, since a new `AgentAsk`
  makes iCloud notify you. Watching a tab writes `watch-<computer>`; the computer then answers with `picture-<computer>` every few seconds.
- **Buttons, gestures, widgets and scripts of your own** (`ValerieCore/Custom.swift`, `Views/OwnButtons.swift`, `Web/Custom.swift`)
  are settings (`mobile.buttons` and so on). Anything with code waits for an OK on each phone. The OK is for that exact code,
  is kept in `asks.json` and never syncs. The code runs only in web views, in Valerie's own content world.
- **Saved state** (`ValerieCore/Saved.swift`) is read field by field, so a new field needs a line there with its standard
  value. A file that can't be read is set aside as `<name>.unreadable-<time>`, never overwritten.
- **Downloads** (`Web/Downloads.swift`) arrive in a hidden folder and go to the Downloads folder in Files when they're whole. iOS lets no
  app in there until the person picks it, so after the first download Valerie asks once, keeps the system's bookmark of the folder in
  `downloads.json`, and moves along what it had saved until then. Without it, or when the folder is gone, files go to Valerie's own folder
  in Files. A download that iOS cut off while you were away goes on when you're back. The list is in Settings and in the address's
  menu. A private tab's downloads leave the list with it; the files stay.
- **The Mobile space** is in an extra `mobile` field that computers ignore, so it's shared between phones and never
  shows up as a space on a computer. Its open tabs do appear in the computer's command bar.
- **The privacy manifest** (`Valerie/PrivacyInfo.xcprivacy`) says that nothing is tracked, and that a user ID and "product
  interaction" are collected for analytics: that's what the usage numbers send for people who opt in. The app's privacy answers in App
  Store Connect have to say the same. Its other entry, reading file details, is for libsodium. Yams and swift-sodium aren't on Apple's list of packages that have to bring their own.
- **Usage numbers** (`ValerieCore/Usage.swift`, `Views/UsageNumbers.swift`) are off until you opt in, at the end of the setup or in
  Settings. The file says everything that is sent; the counter is in `usage/`. Debug builds never send anything, and only ask when a test
  sets `VALERIE_USAGE_COUNTER`.
- **What's New** (`ValerieCore/WhatsNew.swift`, `ValerieUI/WhatsNewPage.swift`) is a tab at `valerie://page/whats-new`, the only page of its
  own that the app serves. `Resources/whats-new.html` and the notes in `whats-new.json` are the Mac's too. After an update with a new note it
  goes among the tabs without coming to the front, at most once a day (`whats_new`). Debug builds only do that when a test sets `VALERIE_WHATS_NEW`.
- **Logs** are in the app's `Library/Application Support/logs`, for 7 days. They hold failures and timings, never secrets.
- **Report a Bug** (`ValerieCore/BugReport.swift`, `Views/ReportBug.swift`) comes with a shake (`mobile.gestures.shake`), in Settings and in the
  search field (`mobile.report_button`). You see all of it and pick what goes along. A classic token or an app sign-in posts the issue itself. The
  fine-grained tokens that the setup makes can't write to a public repo of somebody else, so with those GitHub's page opens with everything
  filled in. Without a sign-in it's an email to `triage.email`. A long log loses its oldest lines, never your words.

- **Sign In With GitHub** uses the OAuth app "Valerie" of the account `cullen-b` (GitHub, Settings, Developer settings). Its client ID is
  `VALERIE_GITHUB_CLIENT_ID` in `Config/Valerie.xcconfig`; empty hides the button. It needs "Enable Device Flow" on and "Token expiration"
  off, because Valerie can't renew a sign-in that expires. There is no client secret.
- **Sync through Google Drive** (`ValerieCore/GoogleSync.swift`, `Views/GoogleForm.swift`) is offered once `VALERIE_GOOGLE_CLIENT_ID` in
  `Config/Valerie.xcconfig` has the ID of an "iOS" client at Google. It has to be in the same Google Cloud project as the Mac's client
  (`OWN_CLIENT_ID` in `src/google.rs`), because Google gives every project a hidden folder of its own. The page opens in the
  system's sign-in sheet and only asks for `drive.appdata`. How the files lie there is written in `src/cloud_google.rs`, and the
  tests of both sides read `fixtures/google-index.json`. Stop Syncing forgets the sign-in on this device and doesn't revoke it:
  Google would sign out your other devices too and delete the synced files.

## Where things are

- **Starting the app opens the Mobile space**, the first in the row, on the page you last had there (`mobile.open_in`,
  `mobile.space.position`). Coming back to the app while it still runs keeps your place.
- **Pages reach every edge of the screen** (`mobile.edge_to_edge`). The web view has the whole screen, and the system insets
  what's in it, so text stays clear of the clock, the camera and the home indicator while the page's background runs on
  behind them. Behind the clock is a band in the page's own color, and the clock turns dark or light to match it.
  Pages that ask for the whole screen (`viewport-fit=cover`) keep clear of its edges themselves, so `PageHost` tells WebKit what
  is covered already at every edge, the bar included (`obscuredContentInsets`, iOS 26). Otherwise they would leave that room free twice.
- **Every device has the same layout**, except an open iPhone Duo held sideways: an iPhone, an iPad and an iPhone Duo, closed or open and upright. There is no sidebar and no button for one
  (`mobile.sidebar: never`), and nothing stands next to the clock, so a live activity there moves nothing. Other layouts build on this one.
- **The bar** is centered at the bottom (`mobile.bar.position: bottom`). On a Duo that's half open like a book it's on one half. From left to right it has reload, back, the page, the save button and the tabs.
  While the screen is upright it stands 36 points above the edge (`mobile.bar.bottom_gap`), because iOS takes swipes that start lower to leave the app.
  With no page open, all of it but the tabs is the search field. Back is always there with a page, dimmed when
  there's nothing to go back to (`mobile.bar.back_button: when_useful` hides it then). `mobile.bar.reload_button: false` takes reload out, and
  `mobile.bar.space_button: true` puts the space's icon at the left end. Without that icon, the bar's color and the name that
  shows as you swipe say which space you're in; its start page is in the menu of the tab count (hold it).
- **The tab list** is a sheet that a swipe up on the bar or a tap on the tab count brings, at most 560 points wide and right above the
  bar's place. It never goes under the clock or the camera at a Duo's side (`StageLayout.sheet`).
- **A closed iPhone Duo** gives pages the whole screen (`mobile.folded_full_screen`). The clock and the camera at the side float over the
  page on glass that the system draws itself (`StageLayout.clockPlate` is its place), and the clock goes with the bar while you scroll down. It also goes while a
  button of the page is under it (`mobile.clock_hides_for_buttons`, `UnderClock.swift`), and comes back when there's none. The system still counts that side as unsafe, so
  `PageWebView` leaves it out. The sheet ends below the clock, or stands beside it when the Duo is turned.
- **An open Duo held upright** gives pages the whole screen too (`mobile.unfolded_full_screen`), whatever color the site asks for. The clock floats on
  Valerie's own glass, the same as the bar's (`StageLayout.clockPlate`), and goes in the same two cases. With `false` there's a band with the page's color behind it.
- **An open iPhone Duo held sideways** has the controls in the strip with the clock and the camera, and pages have the full height
  (`mobile.unfolded_sideways: side`). A swipe toward the page, on the controls or at the page's edge, brings a sidebar with the tabs, and
  a swipe back or the button puts it away. The sidebar is 218 points wide and ends at the controls. It takes the same moves as changing space does
  (`StageLayout.sidebarOpens`), on all of the controls, the spaces' icons too. In the list, blank space and folders' names change space as everywhere
  (`mobile.space_swipe`), but in the first space, where nothing comes before it, the swipe towards the controls puts the sidebar away. What a swipe does is
  decided as it starts, also when the finger turns back. The last space only stops softly, because the sidebar never slides against the finger.
  `mobile.unfolded_blank_swipe: sidebar` moves the sidebar from any space, `space` never. Up and down on the controls always changes space. A finger can catch the
  sidebar while it slides. It starts hidden, and the Duo remembers the choice. `as_upright` gives it the same layout as upright.
- **Desktop sites on an open Duo** (`mobile.unfolded_desktop_sites`, `Browser.isDesktop`): a page loads as on a computer while the Duo is open.
  Opening or closing it never reloads a page, so nothing you typed is lost. `Tab.mobileSite` remembers a tab that you switched back.
- **The reader is a book** on a wide screen (`mobile.reader_book`): CSS columns, each half the window, turned by the scroll view's paging. With
  that much room the reader covers the screen instead of being a sheet, whose size iOS picks on a Duo, so the middle of the book is the fold.
- **Left-handed** (`mobile.left_handed`, a switch in Settings) mirrors the bar and puts the sidebar at the left. The strip at the side stays where iOS puts it.
- **The controls at the side** are for an iPhone Duo with `mobile.bar.position: auto`: closed, they're in the strip with its clock
  and camera. So are those of an open one with `mobile.clock_in_sidebar: false` or `bar.position: beside`. `UIView.LayoutRegion.bar(onEdge:extent:)` (iOS 27.1) says where in that strip an app may put a bar. What doesn't
  fit goes in this order: Forward, New Tab, the row of all spaces, Reload (`StripPlan`). Each is also in a menu or the list.
- **An open iPhone Duo held upright** normally has no such strip (`toolbarVerticalBehavior(.disabled)`, iOS 27.1). The system then puts the clock and its
  marks in the window's top row. The clock goes away with the bar while you scroll down. With `mobile.sidebar: shown`,
  `layoutGuide(for: .bar(onEdge: .top, …))` says which part of that row is free, and the
  sidebar's buttons stand there: back, forward and reload on its side (39 points wide, to fit), back and forward when it's
  upright, and none where the system doesn't say (what doesn't fit goes a row lower). Everything beside the page takes 28% of the width, but the sidebar is never
  under 236 points. The gear is next to the address. The page has no empty band at its top while the clock is over the sidebar. With the
  sidebar at the left (`mobile.sidebar_side: left`), the clock is on the page's side: the page goes on under it and the clock floats on its
  plate, as with no sidebar, while back, forward and reload stand in the sidebar's top row, level with it. With the
  sidebar hidden, the controls are at the bottom.
- **The sidebar** of an iPad or an open Duo (`mobile.sidebar: shown` or `hidden`, which is how it starts) is at the right (`mobile.sidebar_side`) and slides in over the page. It's the only tab
  list there: while it's hidden, a swipe up on the bar or a tap on the tab count brings it. `mobile.hidden_sidebar_opens: sheet`
  brings the phone's sheet instead. The sidebar doesn't say the space's name (`mobile.sidebar_space_name`) and has no save button
  (`mobile.sidebar_save_button`): hold the address to save the page, or swipe its tab to the right.
  The page's corners are round where it meets the sidebar, as on a computer (`mobile.sidebar_corner_radius`, 0 for square).
- **Liquid Glass** (`liquid_glass`, off by default; `settings: { liquid_glass: true }` in one space, `mobile.space.liquid_glass` for the
  Mobile space) lets the page show through the tab list, the search field, the sidebar and, more than usual, the bar.
- **With the controls in a closed Duo's strip**, the tab list comes up next to them, or from that side with `mobile.tab_list_from: side`.
- **Above the open tabs is only a line.** Hold it, or New Tab, to close all of today's tabs. `mobile.today_labels` brings back
  "Today" and "Clear".
- **An iPhone Duo's strip** shows three spaces at once too and scrolls for the others. Nothing in it ever reaches up to the clock. Sideways
  on those icons, or right beside them (all of the strip's 84 points of width), changes space, and up and down scrolls them.
  Where sideways brings the sidebar (an open Duo), up and down changes space on the icons too. `mobile.strip_space_swipe` sets either one everywhere. Everywhere else on the strip, sideways brings the tab list.
- **In the first space** nothing comes before it, so there a swipe on blank space that way puts the tab list away
  (`mobile.end_swipe_closes`). The last space does the same at its side, unless the list would have to leave against the finger.
- **The side of the sidebar has no grip** (`mobile.side_grip`), and neither has a tab list at the side. A finger still pulls there.
- **Under the tabs are three spaces** (`mobile.space_icons`): the one you're in and its neighbors. The row keeps still while
  you hold a tab over it: hold it over the last one to go there, move off the row, and the next one shows. Private tabs have no button there (`mobile.private_button`): hold New Tab, the plus or
  the tab count.

`StageLayout` decides all of this from sizes and safe areas, and `LayoutTests` checks it for every shape and setting.

## Outside the app

- **Everything that comes in** is an `OutsideRequest` (`ValerieLinks`, a small module that the extensions share with the app) and goes through
  `Browser.act(on:)` (`ValerieUI/Outside.swift`). A locked private space stays as it is; what isn't for it goes to another space.
- **Links**: `valerie://search`, `new-tab` (the start page), `private-tab`, `reading-list`, `show`, and `open?url=` with a percent-encoded http or https
  address. Any website or app can use them, so everything else does nothing, and none of them saves, closes or changes anything.
- **Siri and Shortcuts** (`Valerie/Actions.swift`, `Shared/ControlActions.swift`; `mobile.outside`): Open Link, Search, New Tab, New Private Tab, Open Space,
  Save to Reading List and Get Current Page. The last one needs an unlocked device, and with a private tab on screen it says that no page is open.
- **Widgets** (`ValerieWidgets`) hold only links, so they need no data from the app: Search and Tabs (medium, and a rectangle on the Lock Screen) and One Button
  (small, and a circle or a line on the Lock Screen), whose button you choose. Control Center has Search and New Tab from iOS 18 on. The system runs those two actions
  in the app, which is why `Shared` is in both targets.
- **The share sheet** (`ValerieShare`) offers Open in Valerie and Read Later. It leaves the page in a keychain group that it has with the app
  (`dev.valerie.browser.shared`, `SharedLinks`), and Valerie takes it from there. That's not an app group, because each profile of the team allows any keychain group
  that starts with its ID, so nothing has to be set up at Apple. It can't read the app's own group with the sync key. iOS has no sure way to open
  an app from there: it asks the app that shares, as Firefox does, and otherwise the page opens the next time you go to Valerie.
- **Versions**: all extensions get the app's settings through `Config/Extension.xcconfig`, and the build number that `scripts/testflight.sh` gives is for all targets.
  They use no API that Apple wants a reason for, so they have no privacy manifest. `ValerieLinks` must stay free of `ValerieCore`, whose libsodium would need one.

## Extensions

- **Web extensions** (Settings → Extensions, `mobile.extensions`) run in WebKit's own `WKWebExtension`, so they need iOS 18.4. On older systems nothing of it shows.
  `ValerieUI/Web/Extensions.swift` has all of it. Call WebKit there by the names that start with two underscores where there are such (`__extension(withResourceBaseURL:)`): their
  Swift versions need a library that iOS 18 and older don't have, and the app wouldn't open there.
- **Adding one**: from the marketplace's `index.json` (each file's checksum must be right) or a .zip file. `ZipArchive` and `ExtensionManifest` in `ValerieCore` look at
  everything before a file is written, the question lists what it can read, and nothing runs before the answer. They're on this device only, in `extensions/` beside `extensions.json`.
- **One controller for each profile**, made with the first page after an extension is on, so without extensions nothing of it loads. Pages from before that are made
  again where they were. Private tabs have a controller of their own, only for extensions that you let in there, and it goes with the last private tab.
- **No service workers**: WebKit runs them only in apps with Apple's `com.apple.developer.web-browser` entitlement, and otherwise an extension waits for its own forever. So
  `ExtensionManifest.prepare` makes them scripts of a background page, which Safari's extensions have too. `importScripts` doesn't exist there.
- **A new version gets a new address** (`place`), so nothing that WebKit kept of the old one's pages can run (a Mac did that with workers on macOS 26).
- **Not there**: messages to other apps, items in menus, keyboard shortcuts, side panels, and what only Chrome has. The question and the detail page name what an extension misses.

## Tools for a page

- **Page Tools** (hold the address, or the Tools button above the search field; `mobile.page_tools` picks and orders them) has the reader, Read Later, Translate, text
  size, dark page, ad blocking, desktop site, print and Save as PDF. What you pick for a site there is kept on this device
  (`DeviceSettings.sites`) and wins over the shared settings (`pages.dark_mode`, `content_blocking`, `sites`).
- **The grid of tabs** (`TabGrid`, `mobile.tab_grid`) shows the pictures that switching tabs uses; private tabs have theirs only in memory. A page
  that's zoomed in, or a map under the fingers, keeps its pinch.
- **Forget This Website** (Page Tools, or hold a visit in History) removes visits, cookies and storage in every profile, choices, closed tabs and
  open pages. WebKit keeps data by a site's main name, so mail.example.com takes example.com along.
- **Half-filled forms** (`mobile.keep_forms`): `trimPages` asks a page whether something that you typed is still in it before it puts it away.
- **Hide Something** (`HidePicker`): a clear cover over the page takes the taps, a frame shows what you'd hide, and Bigger takes the box around it. The
  selectors are in `SiteChoice.hidden` on this device and go in as a style sheet before the page draws. Not in private tabs. **Mini Player** floats
  the biggest video that plays, and **Copy as Markdown** copies the article (`scripts/page-extras.js`).
- **Page scripts** (`Resources/page-tools.js`) come from the computer's `ui/content.js` through `ios/scripts/generate-page-scripts.py`, so cookie
  banners (`privacy.cookie_banners`), finding the article and telling whether a page is dark work the same on both. A core test fails when the file is out of date.
- **The reader** shows text and pictures only: `Article.html` has no scripts and forbids them. **The reading list** keeps whole articles in
  `reading-<id>.json`, for reading without a connection. It stays on the device.
- **Translate** uses Apple's translation on the device on iOS 18 and later, and the service in `translate.service` otherwise.
- **Private tabs** ask for Face ID when you come back to the app (`mobile.private_tabs.lock`), and a cover hides them in the app switcher (`cover`).
- **A page that was blocked** says so and offers Open Anyway. A page that crashes three times within a minute stays closed until you reload it.
  From the third message in a row, a site's messages can be stopped.
- **Windows on an iPad** (`Views/PageWindow.swift`, `mobile.page_windows`): Open in New Window, in the address's menu, gives the page a window of its own. It isn't a
  tab there: its number is below zero, it's never saved or synced, and Move to Your Tabs brings it back. Only one window has the tabs.

## Touch: who gets the finger

Everything that moves follows the finger, can be taken back halfway, and finishes by how far and how fast you went.

| Where the finger starts | What it does | Who gives way |
| --- | --- | --- |
| The edge of the screen, page in view | Back and forward (the page's own swipe) | The sidebar, unless the page has nowhere to go that way |
| The grip at the screen's edge, sidebar hidden | Pulls the sidebar in | The page's forward swipe, only along the grip's 96 points |
| The sidebar's inner edge, sidebar shown | Pushes it away | The page's swipe there: the sidebar is in front |
| The page, sideways | Back and forward from anywhere (`mobile.page_swipe`), with an arrow that fills where letting go acts | Valerie, to whatever moves sideways itself |
| The page | Scrolls and swipes whatever the site made; pulling down at the top reloads. It never changes space | Valerie |
| A link, two quick taps or one with two fingers | Opens it in a tab behind the page, right after this one | WebKit's zoom, only on a link. One tap never waits |
| A page where there's nothing to press, two quick taps | Opens the search field. On the Mobile start page too | WebKit's zoom. One tap never waits |
| The controls, along them (sideways on the bar, up or down on a Duo) | The next or previous space | Their buttons, once the finger moves |
| The controls, toward the page | Pulls out the tabs, or the sidebar of an open Duo | The same |
| The row of spaces under the tabs | Sideways the next or previous space, down closes the sheet | Its buttons |
| A tab in the list, to the left | Closes it: a short swipe shows the button, a long one does it when you let go | Scrolling, unless you move clearly sideways |
| A tab in the list, to the right | Keeps it, in the same two ways: a kept tab, or a tile in Mobile | The same |
| Blank space in the list | Sideways the next or previous space | Scrolling, unless you move clearly sideways |
| The list in the sheet, pulled down past its top | Moves the sheet, and closes it | Scrolling back to the top comes first |
| A tab, tile, folder, space or link, held still | Lifts it after half a second; held longer, its menu opens | Scrolling wins if you move first |

- **Changing space takes a clear move**: 92 points, or a flick of at least 31, in a direction that's mostly along the controls.
  Blank space in the tab list takes that swipe too: below the tabs, the space's name and the line above the open tabs. So does a folder's
  own row (`mobile.space_swipe_on_folders`), but not the tabs in it. A tab or a tile never does. `mobile.space_swipe: controls` leaves it to the controls, `anywhere` adds New Tab and the start pages.
- **A swipe back anywhere** (`WideSwipe`, `mobile.page_swipe`: `anywhere` or `edge`) starts only once the page's script has said that nothing under
  the finger moves sideways: no box that scrolls that way, `touch-action`, slider, canvas or marked text. A page that keeps the finger's moves
  (`preventDefault`) gets them. The edges stay the system's, with its own animation.
- **Two taps on a link** (`mobile.double_tap_link`, `mobile.two_finger_tap_link`: `background_tab`, `new_tab` or `off`) never hold
  up one tap. The first goes to the page at once; when a second lands within 0.3 seconds and 40 points, `LinkTaps` takes back what
  the first one did (it stops the load, or goes back) and opens the link behind the page. Links to a place on the same page,
  `javascript:`, `mailto:`, `tel:` and downloads stay as they are, and so do buttons and text. It can't take back what else a site's
  script did on the first tap, or an address that a site replaced instead of adding one. A page that's open gets a setting that was
  off after it's opened again.
- **Two taps on a page** (`mobile.double_tap_page`: `command_bar`, `zoom` or `off`) open the search field only where the page's
  script finds nothing to press, at both taps: no link, button, field, label, role, `onclick`, hand cursor, video, canvas or frame
  under the finger, no selected text, and no `touch-action` that says the place moves by itself. A script's own listeners don't show,
  so it also watches what the first tap does: if the page keeps the event, changes, or goes somewhere, the second tap is the page's.
  It can't know about a listener that does nothing visible to one tap, such as a bare `dblclick` listener. In a frame, also from
  another site, the script inside it decides in the same way; where no script runs (a PDF), nothing happens.
- **Two taps on a control** (`mobile.double_tap_controls`: `command_bar` or `off`) open the command bar, empty: on a blank part of the
  tab list, the sidebar button, the tab count, and the address in the bar or the sidebar. One tap never waits. It acts at once, and
  when a second comes down within 0.4 seconds of it and 24 points, `SecondTap` takes it before anything that the first one put there, and the
  list goes back to how it was.
- **The address of a saved tab** (`mobile.address_on_saved_tab`: `new_tab` or `this_tab`): what you search for or go to from there opens
  in a new tab, and the pinned or kept tab or favorite stays on its page. Return on the untouched address still loads the page again.
- **Two taps on a tab** open its menu (`TabMenu`), over the page and the list that you had: `mobile.double_tap_tab` (`menu` or `off`), and
  `mobile.double_tap_saved_tab` (`menu`, `close` or `off`) for pinned and kept tabs and favorites, in the list, a folder or on the Mobile start
  page. With `close` they close the page as the − does, and the tab stays saved. The first tap lights up the row and starts to load
  the page, and nothing moves until `mobile.double_tap_wait` seconds after the finger came down (`TabWait`). A second tap in that time finds
  the screen as it was; the tab isn't activated, nothing is synced, and a page that only the first tap made goes away again. Any other
  touch calls the first tap off. With `off`, and with `close` on a tab that's closed already, there's no wait.
- **A long swipe on a tab** acts from 60% of the way between your finger and the edge of the screen, at least 48 points and at
  most 42% of the row (`RowSwipe`). So it works from anywhere on the row. The button changes and there's a tap under your finger
  at that point; going back over it calls it off. A flick (900 points a second) acts too, and a slow short swipe only shows
  the button. `mobile.swipe_closes` and `mobile.swipe_keeps` turn them off.
- **The x** (`mobile.tab_close_buttons`) is only on Today's tabs. A saved tab has a − instead (`mobile.minus_for_saved_tabs`), and only while
  its page is open: it closes the page, the row stays and the − goes away.
- **Closing several tabs in a row**: the sheet keeps its height while you do, so the next tab comes up to your finger. It gets
  shorter a second after the last one, or at once when you scroll, drag or leave (`Browser.holdList`).
- **Swiping between tabs** isn't there on purpose: sideways on the controls is for spaces.
- **A hidden sidebar** never takes a swipe from a page that can use it. The button that shows and hides it stays in the
  same place. Each device remembers the choice, apart for each shape (an open and a closed iPhone Duo are
  two shapes); `mobile.sidebar` says how it starts.
- **Drags** are the system's, so a second finger can scroll, change space or open a folder. Hold a tab over a closed folder
  or a space's icon for a moment and it opens. Hold it at the left or right side of the list and the space next to this one
  comes, one after the other while you stay there (`mobile.tab_drag_changes_space`). A tab that you picked up near the side and carry up or
  down stays in its space, and the sheet doesn't get shorter until you let go. A tab dropped on one side of the page opens beside it; the divider shares
  the width, and pushing it all the way over ends the split. Links and text from other apps can be dropped in.
  While you drag, the free place after the last tile is outlined. In a space with nothing pinned, the line with its name turns into
  "Drop to pin", and with nothing saved the line above Today turns into "Drop to keep". They take the room that's there, so no row moves.
- **A held tab** lifts after 0.4 seconds, with a tap under your finger, and from then on moving it is a drag. Its menu opens once you
  have held it still for `mobile.tab_menu_after` seconds, or when you let go without having moved (`HoldMenu`). The system's own menu
  opens after 0.85 seconds, between a tab and the tiles, and lets a finger that enters it choose from it instead of dragging
  (measured: 0 of 12 drags). Closing it as the finger moves doesn't help, because the system then starts no drag.
  Before iOS 17.4 it's still that menu. Private tabs can't be dragged, so theirs is too.
- **Without dragging**: every tab has "Move to…" in its menu, and VoiceOver has the same moves as actions.
- **The order of spaces** is this device's own, because the phone never writes `config.yaml`. Drag them in Settings, Spaces, or in the row of icons.
- **Changing a space:** hold its name above the tabs, or its icon, or open Settings, Spaces (`SpacesView.swift`). Names and icons go to computers
  the way colors do. The Mobile space can get another name, icon and color, but only a computer's settings can turn it off. One shared space always stays.
- **Keyboard shortcuts** are the desktop's, from `keybindings` in the synced settings, for the commands the phone has.

## Searching and saving

- **Searching a site** (`Bangs.swift`) follows `src/bangs.rs`: "youtube cats", "!gh next.js" and "next.js !gh". The plain search stays the first
  or last row. `Resources/bangs.zip` is a copy of `assets/bangs.zip`; a core test compares them. A "!" that no bang knows is a wish for a change.
- **Ask ChatGPT** (`mobile.search.ask_ai`, or Settings, "Ask AI with") sends what you typed there only when you tap the row.

- **The search field** is right above the keyboard on every screen, with the best match next to it (`mobile.search.field`; `top` puts
  it at the top of its panel on an iPad or an open iPhone Duo). It never touches the keys or the top of the screen: the list of
  results gives way (`Views/CommandBar.swift`). While an iPad's keyboard floats, the field is at the top, out of its way.
- **Return opens the top hit** (`mobile.search.top_hit`): a saved site, or a front page you visit often, whose address or name
  begins with what you typed. The rest goes in behind the caret, selected. Delete takes it away, and then Return searches.
- **Saved sites come first** (`mobile.search.saved_first`): as tiles by the empty field in the Mobile space, and above open tabs
  as you type. The tiles are always in view, in one row or two, depending on the room (`CommandSearch.tileRows`).
- **You can always get out of the search field**: the panel leaves at least a fifth of the height above the keyboard free, and a
  tap there closes it. So does the x at the left of the field (`mobile.search.close_button`).
- **Paste, Scan and Speak** are in the empty field (`mobile.search.buttons`). Paste is the system's button, and Valerie only asks
  whether there is text, so iOS shows no notice.
- **`mobile.search.keyboard_on_open`** brings up the keyboard as soon as the Mobile space's start page opens. It's off, so that
  the tiles have room.
- **The bookmark in the bar saves the page** (`mobile.bar.save_button`): in the Mobile space as a tile for exactly this page,
  elsewhere as a pinned tab. Tapped again, it takes the page out.
- **The start page has no Paste, Scan and Speak buttons** (`mobile.space.buttons`): they're in the open search field.
- **Tiles move under your finger**: hold and drag one to another place, or onto Remove, which shows above them meanwhile. VoiceOver
  has the same as actions. A message such as "Saved to Mobile" lifts the tiles while it shows, so it never covers one.
- When the field closes, the log says how quick it was (`speed`, `search: …`). `testSearchSpeed` measures that with a long
  history, if whoever runs it puts one in `Application Support/Test-speed/history.json`.

## Haptics: what your hand is told

Each feel means one thing everywhere. Code says what happened, `browser.feel(.snap)`, and never picks a vibration itself.

| Kind | Feels like | Means | For example |
| --- | --- | --- | --- |
| `snap` | light tick | Something snapped into place | Another space, a tab closed or copied, Undo, the next match, a row passed while dragging |
| `threshold` | the same tick | From here on, letting go does it | A long swipe on a tab, pulling the tab list, back and forward, the bar |
| `edge` | soft bump | You're at an end | No more spaces, nothing to go back to, find starts over or finds nothing |
| `lift`, `drop` | firm tap | Picked up (as soon as it lifts, before it moves), put down | Tabs, folders, spaces |
| `done` | success | What you asked for is saved or finished | A saved page, Sync Now, an accepted key, a download |
| `failed` | error | What you asked for didn't work | The same, when it fails |
| `heavy` | heavier tap | One action on many things | Clear Today, Close Private Tabs, deleting a folder with its tabs |

- `mobile.haptics` is `full`, `light` (only `threshold`, `done` and `failed`) or `off`. True and false still mean `full` and `off`.
- One event is one feel. `OneAtATime` drops a second one within 50 ms, unless it's `done` or `failed`. A swipe ticks at its
  point, or when the finger lifts if a flick never got that far (`Crossing`), and what it then does adds nothing.
- Nothing is felt while you type or a page loads, or for what Valerie and pages do by themselves.
- While the sidebar slides, it and the page keep one layout and only move: `SidebarSlides` is the only view code that may read `Browser.sidebarPull`,
  because anything else that does is laid out again at each step of the finger. The page gets its new width once, as a close starts or an opening ends, and
  its old picture fades out over that (`HostController.fadeOver`). Debug builds write what was worked out, and where the sidebar was at each frame, to the
  file in `VALERIE_SLIDES`; `SlideTests` films each slide and fails when something is worked out at every step. A simulator can't show how smooth it is on a phone.
- Nobody can feel a simulator. Debug builds write each feel to the file in `VALERIE_HAPTICS`, and `HapticTests` reads it.

## Next

- Being the default browser and passkeys: both wait for Apple's `com.apple.developer.web-browser` entitlement. Until `VALERIE_DEFAULT_BROWSER`
  is YES, `passwords.offer_passkeys: auto` hides passkeys from sites (`Web/Passkeys.swift`), so they offer another way to sign in.
  When a site asks for one anyway, a message says so and offers Safari (`passwords.passkey_note`)
- One-time codes from Valerie's own logins; AutoFill from iCloud Keychain works through the system
- A CloudKit backend behind `SyncBackend`
- Changing `config.yaml` from the phone, reading chats
- The App Store (TestFlight is ready to go, see above)
