# Sync through iCloud or Google Drive, beside GitHub

The owner's request (2026-12-24): iCloud first, then Google, ship both. Google goes beside GitHub, not in its place.
iCloud matters most because it needs no account to make and no sign-in on a Mac or iPhone.

## What people see

- Setting up sync, on the Mac (welcome guide, "Set Up Sync") and on the phone, offers the ways that work on that device:
  **iCloud**, then **GitHub**, then **Google Drive**. Google only shows once Valerie has a Google client ID.
- One way is in use at a time on a device. Whoever syncs through GitHub today keeps doing so and notices nothing.
- iCloud: one click. No sign-in, no Git, no repo. The sync passphrase stays (tabs, chats and passwords are sealed with it); the
  key is in iCloud Keychain already, so another device usually needs no typing.
- The phone can be the first device: with an empty iCloud or Drive it chooses the passphrase itself.
- Errors name the service in use (`SyncProblem` says "GitHub" everywhere today). A full iCloud says so.

## Settings

- `sync.through: github | icloud | google`, default `github`, so that existing files keep their meaning (`sync.repo` empty = off).
- `sync.google_client_id`: empty = Valerie's own, which is empty until the owner registers it; then Google isn't offered.
- One helper says whether sync is on (`SyncConfig::on()`); every `sync.repo.is_empty()` check uses it.

## Facts checked on 2026-12-24

- `mac/phone-helper` (`ValeriePhone.app`) is already signed for CloudKit production with container `iCloud.dev.valerie.browser`.
  The main app's profile has no iCloud and doesn't need it: the helper carries sync too.
- The helper already saves records of type `AgentAnswer` with the bytes field `sealed`, so both should be in the production
  schema. Sync uses that type in a zone of its own (`Sync`), split into parts below CloudKit's 1 MB record limit, so nothing has
  to be deployed in Apple's console. The subscription for agents' requests is limited to the zone `Agents` and the type
  `AgentAsk`, so sync sends no notifications.
- Data in the private database counts toward the person's own iCloud storage (Apple: `quotaExceeded`).
- `/usr/bin/git` on a Mac without Apple's developer tools only opens an installer. `/usr/bin/diff3` is part of macOS.
- Drive gives out file IDs for `appDataFolder` ahead of time (`files.generateIds`), and creating a file under a used ID is said
  to answer 409. That would give "write only if nobody else has" without If-Match. Not tried yet.
- Google is reported to refuse `github.io` as an authorized domain (Stack Overflow, Google's forum; not from Google's own docs).
  `cullenbaker.com` is the owner's.

## How it works on the Mac

GitHub sync keeps its Git code (`sync::run`) unchanged. The two clouds share a second path, `src/cloud.rs`:

- `Store` is what a cloud does: list, get, put, name its place. iCloud and Drive each implement it.
- `cloud::run` is the counterpart of `sync::run`, with the same `Options` and `Outcome`. It uses `sync::write_mine` and
  `sync::read_theirs` as they are, and merges three ways between this folder, the files as both sides last had them (the
  **base**, kept in the data folder) and the cloud:
  - changed on one side: that side's file. Changed on both: text merges by line with `diff3`, and this device wins a clash, as
    with Git; anything else keeps this device's file.
  - first time here and the cloud has settings: they win, and the old ones stay in `config.before-sync.yaml`.
  - what mustn't sync is the same list as `GITIGNORE` in `src/sync.rs`, plus `.git`, plus the person's own simple lines.
  - plugins and AI programs that arrive are held as before (`trust::hold_arrivals`), before they are on disk.
  - the sync key changed (another `sync-key.json`): start over with the cloud's files, then write this device's again.
- A put is all or nothing and names the versions it saw. When another device was first: look again, merge again, try again.

### Never lose data

- **An empty or missing cloud is never "delete everything".** A wiped zone, a disconnected Drive or another account means: forget
  the base and send this device's files again. Nothing here is deleted because of it.
- Files are deleted here only when the base had them, the cloud is the same place, and it still holds other files.
- A failed or half-finished get changes nothing here. Writes here go to a temporary file first, then rename.
- Before the first sync with another way, `config.yaml` is copied to `config.before-sync.yaml`.
- Changing the way leaves the old place as it is (the repo stays on GitHub).

## The files in the cloud

The same paths and bytes as in the GitHub repo (`config.yaml`, `sync-key.json`, `plugins/…`, `devices/<id>.json.enc`,
`devices/<id>.passwords.enc`, `chats/<id>.enc`), so `SyncEngine` on the phone stays as it is. The Mac and the phone must use the
same layout inside each cloud: write it down in one comment in `src/cloud_icloud.rs` or `src/cloud_google.rs` and point the
Swift file at it, with a shared fixture that both sides' tests read.

As on GitHub, settings and plugins are readable to the service, and tabs, chats and passwords are not.

## On the phone

`SyncBackend` and `SyncRoute` are the slot. New: `ICloudSyncBackend`, `GoogleSyncBackend`, their cases in `SyncRoute`, and
which way is in use in the device's own settings (today `browser.device.repo` alone says it). iCloud is offered only when an
iCloud account is there.

## Google sign-in

System browser sheet on the phone (`ASWebAuthenticationSession`), a loopback address on the Mac, both with PKCE and only the
scope `drive.appdata`. The refresh token goes to the Keychain, never to a synced file or the log. When Google stops accepting it,
sync says "Sign in to Google again" once and keeps everything here.

## Who does what

- **iCloud**: `src/cloud.rs` (the merge), `sync.through`, the choice in the Mac's setup, `src/cloud_icloud.rs`, the helper's
  new operations, the phone's iCloud route. It goes first and publishes the shared part early.
- **Google**: `src/cloud_google.rs`, `src/google.rs` (sign-in), the phone's Google route, `site/privacy.html`.

## Approaches left out

- Git with a local copy of the cloud as its remote: least new code, but iCloud would then need Git installed.
- iCloud in the main app: a new profile and entitlement, and macOS refuses to open the app at all if they don't fit.
- iCloud Drive files: no way to write only if nobody else has, and it needs another entitlement.
