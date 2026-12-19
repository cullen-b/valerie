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
folder laid out like the sync repo (`config.yaml`, `devices/<id>.json`).

Debug builds read these environment variables: `VALERIE_PROFILE` (its own data), `VALERIE_FRESH` (start empty),
`VALERIE_WELCOMED` (skip the first screens) and `VALERIE_SYNC_FOLDER` (sync through a folder instead of GitHub).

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

## Next

- Sign in with GitHub: register the GitHub app and put its client ID in `VALERIE_GITHUB_CLIENT_ID` (`Config/Valerie.xcconfig`).
  Until then the button is hidden and a fine-grained token works.
- Being the default browser (Apple has to grant the entitlement), passkeys, and opening links sent from other apps
- Valerie's own passwords and one-time codes; AutoFill from iCloud Keychain works through the system
- A CloudKit backend behind `SyncBackend`
- Share extension and widgets
- Changing `config.yaml` from the phone, site rules (`rules:`), refreshing the block list between app updates, reading chats
- TestFlight and the App Store
