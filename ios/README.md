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
4. On the phone, tap **Sync With My Computer**, then **Make a Token on GitHub**. Safari opens GitHub's page with everything
   filled in but one thing: under Repository access, choose **Only select repositories** and pick `valerie-sync`. Tap
   **Generate token** and copy it.
5. Go back to Valerie and tap **Paste**. If the phone asks for your sync passphrase, type the one from your computer, once.
   It doesn't ask when the key has already arrived through iCloud Keychain.

To get a newer version later, do step 3 again. Your tabs and sign-in stay.

## TestFlight

Nothing has been uploaded yet, and nothing is until someone runs the last line here. In this order:

1. **The app record.** In [App Store Connect](https://appstoreconnect.apple.com/apps): Apps, +, New App, iOS, bundle ID `dev.valerie.browser`,
   any SKU, and a name. Names are unique across the whole App Store, so "Valerie" may be taken; the name under the icon
   on the phone stays "Valerie" whatever you pick.
2. **Archive**: `ios/scripts/testflight.sh archive`. The build number is the number of commits, so it goes up by itself.
3. **Upload**: `ios/scripts/testflight.sh upload --yes-upload`. The build is for testers on your own team only
   (`testFlightInternalTestingOnly`), so Apple doesn't review it first. The first time, Xcode asks Apple for a distribution
   certificate that Apple keeps ("cloud-managed"), because this Mac has none of its own.
4. **The encryption question.** Valerie encrypts synced tabs with libsodium's XChaCha20-Poly1305 and Argon2id, which are
   published, standard methods but not the ones built into iOS. The owner answered App Store Connect's questions for build
   757 on 2026-12-19 ("standard encryption algorithms"), and Apple recorded that the app uses no non-exempt encryption.
   `ITSAppUsesNonExemptEncryption` in `Config/Info.plist` carries that answer, so later builds aren't asked. It is a legal
   statement by the account owner: ask them before changing it, and again if the app's encryption changes or it is to be
   sold in France.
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

```sh
cd ios/ValerieKit && swift test     # formats, merging, sync, layout, search; runs on a Mac without a simulator
cargo test ios_compat               # the same fixtures through the desktop's real code
RUNS=60000 swift test               # more of the random syncs that check that no saved tab is lost (normally 3,000)
WRITE_FIXTURES=1 swift test         # after a change to merging: writes the fixtures again, for `cargo test ios_compat`
TEST_RUNNER_SHOTS=/some/folder TEST_RUNNER_SYNC=/demo/folder xcodebuild test -project Valerie.xcodeproj -scheme Valerie -destination …
```

The UI tests (`ValerieUITests`) walk through the app on real pages and save a screenshot of each stop. `SYNC` is a
folder laid out like the sync repo (`config.yaml`, `devices/<id>.json`). `TouchTests` drags and swipes with a pretend
finger in whatever shape the device has; run them on an iPhone, an iPad and an iPhone Duo, closed and open.
`FirstRunTests` signs in to a pretend GitHub, `ValerieUITests/github-stub.py`, whose address goes in `TEST_RUNNER_GITHUB`.

Debug builds read these environment variables: `VALERIE_PROFILE` (its own data), `VALERIE_FRESH` (start empty),
`VALERIE_WELCOMED` (skip the first screens), `VALERIE_OPEN` (addresses to open, with spaces between them),
`VALERIE_UNDO_STAYS` (seconds that a message with a button stays), `VALERIE_SYNC_FOLDER` (sync through a folder instead of
GitHub) and `VALERIE_GITHUB_API` (another address for GitHub's API).

## What's where

| Folder | What it holds |
| --- | --- |
| `ValerieKit/Sources/ValerieCore` | No UIKit: settings, spaces and tabs, encryption, merging, sync, command bar matching, layout rules |
| `ValerieKit/Sources/ValerieUI` | The interface and the web views |
| `Valerie`, `Config` | The app target: launch, background refresh, icon, Info.plist, build settings |
| `fixtures` | Files that both the phone's tests and `src/ios_compat.rs` read, so neither side can change a format alone |
| `scripts` | `install-on-phone.sh`, `testflight.sh`, `generate-defaults.py`, `build-blocklist.sh`, `make-icon.sh` |
| `screenshots` | What the app looks like on each device |

- **Settings** come from the synced `config.yaml` on top of `config/default.yaml`. After changing a default that the
  phone uses, run `scripts/generate-defaults.py` (a test fails until you do). The phone's own settings are under `mobile:`.
- **Blocking** uses the desktop's default list, [StevenBlack/hosts](https://github.com/StevenBlack/hosts) (ads, trackers
  and malware), compiled by the desktop's own code. `scripts/build-blocklist.sh` refreshes it.
- **Sync** reads the repo that the desktop writes and only ever writes this phone's own `devices/<id>.json.enc`. The key
  comes from iCloud Keychain, or from the passphrase typed once. The first sync joins the phone's tabs with the
  computer's instead of replacing them.
- **Saved tabs are never lost to an old copy.** A computer takes a space's whole list from the device with the highest
  `modified`. So the phone remembers the list it last got, repeats its own edits on any newer one before it sends it
  (`ValerieCore/Replay.swift`), and numbers its edit one above that list instead of using the time. An edit made on a
  computer in the meantime is then always the newer one. Until the phone has seen another device's list of a space, it
  sends its own with 0, which never replaces anything.
- **A tab saved on the phone stays pending until another device's list shows it**, however long that takes; no time limit
  is involved. A removal is only pending until it has gone up once. If a newer list from another device still has the tab
  after that, the tab comes back on the phone, because someone may have saved it again. What has gone up is read from the
  phone's own file in the repo, so this also holds when an answer got lost.
- **A tab moved to another space, or to or from the favorites, stays in both lists on the computers for a while**
  (`ValerieCore/Moves.swift`). A computer that slept can keep its own version of the new list and still take the old list,
  and then it would have the tab in neither. So the phone shows the tab only in its new place, but leaves it in the old
  list that it sends until every computer's file shows it in the new one. Then it takes it out of the old list. A computer
  that last synced over 30 days before the newest one isn't waited for. If someone deletes the new one of the two on a
  computer in the meantime, the old one stays.
- **The phone's own file can know more than the phone**, after it was restored from an older backup or lost what it had
  saved. Then that file joins the merge like another device's, so tabs that were saved since then stay.
- **A saved tab that's missing from a newer list** counts as removed only if the device that sent the list was seen to have
  had the tab while it was up to date with the others. Otherwise the phone adds it again. So in doubt a removed tab can
  come back once, but it isn't lost. Every saved tab that a sync does take away goes in the phone's list of closed tabs,
  where it can be reopened.
- **Spaces follow the computers.** A space that the settings no longer name, and that the computer that synced last no longer
  has, goes away on the phone too. If it was renamed, its tabs and pending edits move to the new name. If it was deleted,
  its tabs can be reopened. The phone never sends saved tabs for a space that the settings dropped.
- **Stop Syncing cuts the link**: the phone forgets what the other devices had. Connecting again, to the same repo too, joins
  the lists as the first sync did, so nothing that was removed in between goes away on a computer. "Use Another Token"
  only swaps the token, and sync goes on where it was, unless the app closes before there's a new one.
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
- **Saved state** (`ValerieCore/Saved.swift`) is read field by field, so a new field needs a line there with its standard
  value. A file that can't be read is set aside as `<name>.unreadable-<time>`, never overwritten.
- **The Mobile space** is in an extra `mobile` field that computers ignore, so it's shared between phones and never
  shows up as a space on a computer. Its open tabs do appear in the computer's command bar.
- **The privacy manifest** (`Valerie/PrivacyInfo.xcprivacy`) says that nothing is tracked or collected. Its one entry, reading
  file details, is for libsodium. Yams and swift-sodium aren't on Apple's list of packages that have to bring their own.
- **Logs** are in the app's `Library/Application Support/logs`, for 7 days. They hold failures and timings, never secrets.

## Touch: who gets the finger

Everything that moves follows the finger, can be taken back halfway, and finishes by how far and how fast you went.

| Where the finger starts | What it does | Who gives way |
| --- | --- | --- |
| Screen edge, page in view | Back and forward (the system's own swipe) | The sidebar, unless the page has nothing to go back to |
| The grip at the leading edge, sidebar hidden | Pulls the sidebar in | The page's back swipe, only along the grip's 96 points |
| The sidebar's inner edge, sidebar shown | Pushes it away | The page's back swipe there: the sidebar is in front |
| The page | Scrolls and swipes whatever the site made; pulling down at the top reloads | Valerie |
| The bar, sideways | The next or previous space | The bar's buttons, once the finger moves |
| The bar, away from the edge | Pulls the tabs out | The same |
| The sheet's grip | Moves the sheet | Nothing else moves it, so scrolling or dragging a tab never closes it |
| The list, sideways | The next or previous space | Scrolling wins if you start up or down |
| A tab, tile, folder, space or link, held still | Lifts it after half a second; held longer, its menu opens | Scrolling wins if you move first |

- **A hidden sidebar** never takes the back swipe from a page that can go back. The button in the lower corner stays in the
  same place, shown or hidden. Each device remembers the choice, apart for each shape (an open and a closed iPhone Duo are
  two shapes); `mobile.sidebar` says how it starts.
- **Drags** are the system's, so a second finger can scroll, change space or open a folder. Hold a tab over a closed folder
  or a space's icon for a moment and it opens. A tab dropped on one side of the page opens beside it; the divider shares
  the width, and pushing it all the way over ends the split. Links and text from other apps can be dropped in.
- **Without dragging**: every tab has "Move to…" in its menu, and VoiceOver has the same moves as actions.
- **The order of spaces** is this device's own, because the phone never writes `config.yaml`.
- **Keyboard shortcuts** are the desktop's, from `keybindings` in the synced settings, for the commands the phone has.

## Next

- Sign in with GitHub: register the GitHub app and put its client ID in `VALERIE_GITHUB_CLIENT_ID` (`Config/Valerie.xcconfig`).
  Until then the button is hidden and a fine-grained token works.
- Being the default browser (Apple has to grant the entitlement), passkeys, and opening links sent from other apps
- Valerie's own passwords and one-time codes; AutoFill from iCloud Keychain works through the system
- A CloudKit backend behind `SyncBackend`
- Share extension and widgets
- Changing `config.yaml` from the phone, site rules (`rules:`), refreshing the block list between app updates, reading chats
- The App Store (TestFlight is ready to go, see above)
