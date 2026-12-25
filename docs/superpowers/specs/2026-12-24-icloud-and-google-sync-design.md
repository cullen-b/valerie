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
  It's a choice of this device, so Set Up Sync writes it to `this-mac.yaml`: in the shared `config.yaml` it would drag the others along.
  The phone keeps its own in `DeviceSettings.syncsThrough`.
- `sync.offer_icloud`, default `false`: whether the setup shows iCloud. Two pretend Macs synced through real iCloud on 2026-12-24
  (`cloud::tests::real_icloud`, in a zone of its own). It becomes `true`, with a What's New note, once a real Mac and iPhone have.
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
- Drive gives out file IDs for `appDataFolder` ahead of time (`files.generateIds`), and creating a file under a used ID answers 409
  ([documented](https://developers.google.com/workspace/drive/api/guides/manage-uploads)). That gives "write only if nobody else
  has". Drive v3 documents no ETag or If-Match. Not tried against Google yet. Whether the ID of a deleted file can be used
  again isn't documented, so nothing relies on it: replaced files stay for a day, and no write takes longer than 15 minutes.
- Google wants authorized domains to be top private domains that you own
  ([docs](https://support.google.com/cloud/answer/15549049)), and `github.io` belongs to GitHub; developers report "Domain not found"
  for it. `cullenbaker.com` is the owner's, and its subdomains count with it.
- `drive.appdata` is a non-sensitive scope ([docs](https://developers.google.com/workspace/drive/api/guides/api-specific-auth)), so there's
  no security review and no limit of 100 users, only the check of the name, logo and domain.
- Revoking a token takes the access of every client in the Google Cloud project away, on all devices, and Google deletes the
  hidden folder when an app is disconnected ([docs](https://developers.google.com/identity/protocols/oauth2/native-app),
  [docs](https://developers.google.com/workspace/drive/api/guides/appdata)). So stopping sync only forgets the sign-in.
- A "Desktop app" client gets a secret. Google's docs call it optional, but developers report that the sign-in fails without it, and
  Google's policy forbids client credentials in public repos ([docs](https://developers.google.com/identity/protocols/oauth2/policies)). So it's
  the GitHub Actions secret `VALERIE_GOOGLE_CLIENT_SECRET`, which `scripts/bundle-macos.sh` puts in the app. iPhone clients have none.
- **Open question for the owner**: the [Drive API's terms](https://developers.google.com/workspace/drive/api/terms) don't allow "backup of
  user or app content from a developer's app" without Google's written consent, while its guide names configuration files as a use of the
  hidden folder. Synced settings fit the guide; whether synced tabs and passwords do isn't said anywhere.

## How it works on the Mac

GitHub sync keeps its Git code (`sync::run`) unchanged. The two clouds share a second path, `src/cloud.rs`:

- `Store` is what a cloud does: list, get, put, name its place. iCloud and Drive each implement it.
- `cloud::run` is the counterpart of `sync::run`, with the same `Options` and `Outcome`. It uses `sync::write_mine` and
  `sync::read_theirs` as they are, and merges three ways between this folder, the files as both sides last had them (the
  **base**, kept in the data folder) and the cloud:
  - changed on one side: that side's file. Changed on both: text merges by line, and this device wins a clash, as
    with Git; anything else keeps this device's file. The merge is our own (`merge_lines`) and not `/usr/bin/diff3`, which
    marks a clash in the text instead of settling it.
  - first time here and the cloud has settings: they win, and the old ones stay in `config.before-sync.yaml`.
  - what mustn't sync is the same list as `GITIGNORE` in `src/sync.rs`, plus `.git`, plus the person's own simple lines. A line that's
    added later neither sends nor deletes what's in the cloud already. Links and files over 25 MB stay here too.
  - plugins and AI programs that arrive are held as before (`trust::hold_arrivals`), before they are on disk.
  - the sync key changed (another `sync-key.json`): start over with the cloud's files, then write this device's again.
- A put is all or nothing, and works only when nothing at all changed there since the last list. When another device was first: look
  again, merge again, try again. The store remembers what it listed, so `put` isn't told.
- `place` names the account and an ID that's made with the first file, so a cloud that was wiped and filled again counts as another one.
- The Mac starts the helper a second time for each sync. Agents' requests go through the first one, so neither waits for the other,
  and what `leave()` takes back at the end is never a synced file.

### Never lose data

- **An empty or missing cloud is never "delete everything".** A wiped zone, a disconnected Drive or another account means: forget
  the base and send this device's files again. Nothing here is deleted because of it.
- Files are deleted here only when the base had them, the cloud is the same place, and it still holds other files.
- A failed or half-finished get changes nothing here. Writes here go to a temporary file first, then rename.
- When the cloud's settings replace this device's, `config.yaml` is copied to `config.before-sync.yaml` first. Every file that sync
  replaces or deletes here goes to `before-sync/` in the data folder for 30 days, and so does the other device's side of a clash.
- When `config.yaml` or Valerie's mark (`.sync/mark`) is missing here though both sides had it, somebody emptied the folder: the
  cloud's files come back. That's checked at the start of a round and again just before anything is sent.
- A file that iCloud or Google names and doesn't have counts as lost only after 15 minutes. Then this device's copy goes up.
- A device that's new in a cloud with files is "joining" until it has read the others' files with the key. Until then it sends no
  tabs, and old changes to spaces from a phone don't touch its own spaces.
- Of a chat that grew on two devices, the one that was added to last counts.
- Most disks take `Plugins` for `plugins`. A path whose first part is a name that Valerie knows in another spelling is left alone, so
  nothing gets past the check of plugins, and a file whose name is taken here by one with other capitals stays in the cloud.
- Changing the way leaves the old place as it is (the repo stays on GitHub). After the first sync through a cloud that worked, the
  folder's `.git` moves to `before-sync/`: an older Valerie, which doesn't know clouds, would go on with that repo. If one joined
  the repo meanwhile, the cloud's files win at the next sync, because the repo's are older.
- Going back to GitHub joins the repo as on a new computer. Every file that the checkout writes over is copied to `before-sync/` first.
- An upload that fails takes its parts away again, except when nobody knows whether the index was saved.

## The files in the cloud

The same paths and bytes as in the GitHub repo (`config.yaml`, `sync-key.json`, `plugins/…`, `devices/<id>.json.enc`,
`devices/<id>.passwords.enc`, `chats/<id>.enc`), so `SyncEngine` on the phone stays as it is. The Mac and the phone must use the
same layout inside each cloud. For iCloud it's in `ios/ValerieKit/Sources/ValerieCore/CloudFiles.swift`, which the Mac's helper and the
phone both compile: an `index` record that names every file, and parts under names that are used once. For Google it's told in
`src/cloud_google.rs`. Tests of both sides read a shared fixture.

As on GitHub, settings and plugins are readable to the service, and tabs, chats and passwords are not.

Google Drive: nothing is ever changed in place. Each version of a file is a new Drive file, and a chain of indexes says which
ones count. An index names the ID of the next one, and only one device can create that. The comment in `src/cloud_google.rs` has the
whole layout, and both sides' tests read `ios/fixtures/google-index.json`. The place's name holds the first index's ID, so a folder that was
wiped and filled again counts as another place.

## On the phone

`SyncBackend` and `SyncRoute` are the slot. New: `ICloudSyncBackend`, `GoogleSyncBackend`, their cases in `SyncRoute`, and
which way is in use in the device's own settings (today `browser.device.repo` alone says it). iCloud is offered only when an
iCloud account is there.

## Google sign-in

System browser sheet on the phone (`ASWebAuthenticationSession`), a loopback address on the Mac, both with PKCE and only the
scope `drive.appdata`. The refresh token goes to the Keychain, never to a synced file or the log. When Google stops accepting it,
sync says "Sign in to Google again" once and keeps everything here. On the Mac the page opens in the default browser, or in
Safari when that is Valerie, because Google refuses sign-ins in pages that the app controls.

## Who does what

- **iCloud**: `src/cloud.rs` (the merge), `sync.through`, the choice in the Mac's setup, `src/cloud_icloud.rs`, the helper's
  new operations, the phone's iCloud route. It goes first and publishes the shared part early.
- **Google**: `src/cloud_google.rs`, `src/google.rs` (sign-in), the phone's Google route, and what `site/privacy.html` has to say about it:
  a draft that the owner has, outside this public repo, until their yes (all of `site/` is public as soon as it's pushed).

## Approaches left out

- Git with a local copy of the cloud as its remote: least new code, but iCloud would then need Git installed.
- iCloud in the main app: a new profile and entitlement, and macOS refuses to open the app at all if they don't fit.
- iCloud Drive files: no way to write only if nobody else has, and it needs another entitlement.
