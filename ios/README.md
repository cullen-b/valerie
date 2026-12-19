# Valerie for iPhone and iPad

A native browser (Swift, SwiftUI, WebKit) with the spaces, tabs and themes you have in Valerie on your computer. It
runs on iOS 17 and later. It's built with the iOS 27.1 SDK, and everything newer than iOS 17 is behind an availability check.

## Build and run

Open `Valerie.xcodeproj` in Xcode 27.1 or later and run the `Valerie` scheme, or:

```sh
cd ios
xcodebuild -project Valerie.xcodeproj -scheme Valerie -destination 'platform=iOS Simulator,name=iPhone 17e' build
```

On a device, Xcode has to be signed in to team 69JL3L3WVB (Xcode, Settings, Accounts).

## Test

```sh
cd ios/ValerieKit && swift test     # formats, merging, sync, layout, search; runs on a Mac without a simulator
cargo test ios_compat               # the same fixtures through the desktop's real code
TEST_RUNNER_SHOTS=/some/folder TEST_RUNNER_SYNC=/demo/folder xcodebuild test -project Valerie.xcodeproj -scheme Valerie -destination …
```

The UI tests (`ValerieUITests`) walk through the app on real pages and save a screenshot of each stop. `SYNC` is a
folder laid out like the sync repo (`config.yaml`, `devices/<id>.json`). `TouchTests` drags and swipes with a pretend
finger in whatever shape the device has; run them on an iPhone, an iPad and an iPhone Duo, closed and open.

Debug builds read these environment variables: `VALERIE_PROFILE` (its own data), `VALERIE_FRESH` (start empty),
`VALERIE_WELCOMED` (skip the first screens), `VALERIE_OPEN` (addresses to open, with spaces between them) and `VALERIE_SYNC_FOLDER` (sync through a folder instead of GitHub).

## What's where

| Folder | What it holds |
| --- | --- |
| `ValerieKit/Sources/ValerieCore` | No UIKit: settings, spaces and tabs, encryption, merging, sync, command bar matching, layout rules |
| `ValerieKit/Sources/ValerieUI` | The interface and the web views |
| `Valerie`, `Config` | The app target: launch, background refresh, icon, Info.plist, build settings |
| `fixtures` | Files that both the phone's tests and `src/ios_compat.rs` read, so neither side can change a format alone |
| `scripts` | `generate-defaults.py`, `build-blocklist.sh`, `make-icon.sh` |
| `screenshots` | What the app looks like on each device |

- **Settings** come from the synced `config.yaml` on top of `config/default.yaml`. After changing a default that the
  phone uses, run `scripts/generate-defaults.py` (a test fails until you do). The phone's own settings are under `mobile:`.
- **Blocking** uses the desktop's default list, [StevenBlack/hosts](https://github.com/StevenBlack/hosts) (ads, trackers
  and malware), compiled by the desktop's own code. `scripts/build-blocklist.sh` refreshes it.
- **Sync** reads the repo that the desktop writes and only ever writes this phone's own `devices/<id>.json.enc`. The key
  comes from iCloud Keychain, or from the passphrase typed once. The first sync joins the phone's tabs with the
  computer's instead of replacing them.
- **The Mobile space** is in an extra `mobile` field that computers ignore, so it's shared between phones and never
  shows up as a space on a computer. Its open tabs do appear in the computer's command bar.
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
- TestFlight and the App Store
