# Working on Valerie

Notes for every agent (Claude Code, Codex, OpenCode, …) working in this repo.

## Sign in yourself, and ask as soon as you are blocked (owner, 2026-12-21)

When a site needs a login, sign in. That is the point of Valerie.

- Open the page in a visible tab. Hidden tabs skip password fill.
- Click the username or password field so Valerie can offer a saved login, then click that saved account.
  Don't read, print, copy or type the password.
- If Valerie fills it, submit and carry on.
- If you are blocked, call `ask_user` at once so the owner is notified: no saved login, fill failed, 2FA,
  CAPTCHA, passkey, or a Keychain prompt. Don't sit waiting without asking. Don't read login codes from email.

## The owner's standing rule: every add/remove becomes a setting

When the owner asks to **remove** something (a label, a button, a behaviour) or **add** something, do it, **and**
add a setting so anyone can switch it back on or off:

- Make the requested state the default, and keep the other state one setting away.
- Name the setting after what you see (`sidebar.new_tab_button`, `start_page`), not after the implementation.
- Put it in `config/default.yaml` in the matching section, with a short comment saying what it controls and the
  allowed values (`true | false`, or "one of: a | b | c").
- Add the field to the matching struct in `src/config.rs` and read it where the feature lives.

## Never nag

No "press Esc to exit full screen" banners, ever, and no "esc to …" reminders unless `escape_hints` is on. The owner
finds them maddening.

## Mac first (owner, 2026-12-06)

Until the Mac release is final, only macOS is built, tested and released; Windows and Linux work is paused to go
faster. New features only have to work on a Mac: skip the Windows VM, the Linux container, `shortcut-test.py` on other
systems and `cargo check --target x86_64-pc-windows-msvc`. Still put Mac-only code behind `cfg!(target_os = "macos")`
where it's no extra work, so the port is easier. After the final Mac release, agents port everything to Windows and
Linux and bring back their jobs in `release.yml` and `ci.yml` (see git history).

## Name a device only when you know it's that device

Valerie runs on macOS, Windows and Linux (the last two are paused, see above). Text people see never assumes one: no `⌘`, `⇧`, "Keychain", "Finder" or "macOS dialog"
unless a platform check (`cfg!(target_os = ...)`, `/Mac/.test(navigator.platform)`) chose it. Write Mac and everyone-else versions
of a shortcut, and hide commands that only work on one system (`on_this_system` in `src/app.rs`). A new shortcut has to work on
all three; `scripts/shortcut-test.py` presses each one on real machines.

## Page scripts: no innerHTML

Scripts that run inside web pages (`ui/content.js`, plugin `script.js`) must build DOM with `createElement` /
`textContent`, never `innerHTML`: sites with Trusted Types (YouTube, Google) throw on it and the feature silently
breaks there.

## Page scripts: send through `post()`

`ui/content.js` talks to Valerie with `post()`, which writes JSON itself. Don't send messages with `JSON.stringify` of an
object: it hands the object to the page's `Object.prototype.toJSON` first, and the page could read nonces or plugin keys.

## Keep the settings file readable for people and LLMs

`config/default.yaml` is the reference for every option; users mostly edit their own small
`~/.config/valerie/config.yaml` (often by asking an LLM to). So:

- Group options under the existing section banners; don't scatter related keys.
- Give every key a one-line comment: what it does, the units (pixels, minutes), and the allowed values.
- Use plain words and positive names (`url_bar: true` shows it), not double negatives.
- Never break existing keys silently: users' files only hold overrides and are merged onto the defaults.

## Keep Valerie customisable by LLMs

Users change Valerie by asking an LLM, which reads the guide Valerie writes into their config folder
(`src/llm_guide.rs`, also `valerie llm-guide`). When you add a command, setting, plugin field or MCP tool, make sure
the guide covers it: commands with options go in `WITH_ARGS` (`src/command.rs`), settings get comments in
`config/default.yaml`, and `valerie check-config` should catch mistakes in anything new.

## Logs

Valerie writes a daily log to the data folder's `logs/` (`valerie paths` prints it; macOS:
`~/Library/Application Support/Valerie/logs/valerie-<date>.log`, UTC times, kept `logs.keep_days`). Read it first when
the owner reports a failure. When you add code where something can fail without the user seeing why, log it with
`crate::log::line("<area>", …)` (every toast is already logged). Never log secrets (tokens, passwords, keys).

## What's New: write a note with every change that people can see (owner, 2026-12-24)

After an update, people read what's new on Valerie's own page (`valerie://page/whats-new`, on the Mac and the phone). GitHub's
release page shows the same notes. So when you finish a change that people can see, put a note at the top of
`ios/ValerieKit/Sources/ValerieUI/Resources/whats-new.json`, in the same commit:

- `id` (small letters, digits and `-`, never used before), `date` (today, `YYYY-MM-DD`), `on` (`["mac"]`, `["ios"]` or both),
  `title` (up to 60 characters) and `text` (up to 240).
- One or two plain sentences: what they can do now, and where to find it. No commit titles, setting names or hype.
- One note for a feature, not one for each commit. Better wording goes into the same note with the same `id`: a new `id` makes it
  new again for everybody.
- No note for fixes nobody noticed, tests or refactoring. A release without a note says "Fixes and polish."
- A new note opens the page as a background tab, at most once a day. The page draws its art from the `id`.

## The iPhone app speaks seven languages (2026-12-25)

After you add or change a text that people see in `ios/`, run `ios/scripts/strings.py`, translate what it lists as missing (`--missing <language>`, then
`--take <language> <file>`) and commit the catalogs with the change. How texts become translatable: `ios/README.md`, "Languages". The Mac app is in English.

## The plugin marketplace

- Lives in its own repo, `cullen-b/valerie-plugins`: `plugins/<name>/` (a `plugin.yaml`) and `extensions/<name>/` (an
  unpacked web extension's `manifest.json`). `scripts/build_index.py` checks both on pull requests and, on `main`,
  writes `index.json` with every file pinned to a commit and checksummed. Valerie only installs what's in that list.
- `index.json` has `plugins` and `extensions` keys. Older Valerie versions read only `plugins`, so never put an
  extension there, and add new kinds under new keys.
- Valerie's side: `src/market.rs` (fetch, search, install, share by pull request from the user's GitHub sign-in),
  `ui/plugins.html` (the "Plugins" window), `valerie plugins …` in `src/main.rs`, and the offer to share after an agent
  makes one (`offer_to_share` in `src/app.rs`, setting `plugin_marketplace.offer_to_share`).
- Agents inside Valerie learn it from the guide (`src/llm_guide.rs`, "The plugin marketplace"); chat and task prompts
  point there (`src/ai.rs`, `src/agents.rs`). Change the guide when the marketplace changes.
- Merging into the marketplace repo publishes to everyone: only with the owner's yes. Its CI must pass first.

## iPhone app: never use a simulator on supahmac (owner, 2026-12-20)

supahmac is the owner's main Mac (`hostname` says SupahMac) and is busy with other work. No agent working on the app in `ios/`
may boot, open or use an iOS simulator there: not for tests, not for screenshots, not for a quick look. No exceptions.

- Run simulators on the other Mac, mbp2, with `mbp2 <cmd>` (the `mbp2` skill explains it). The app's tests and test builds run
  there too, through `ios/scripts/ui-test.py` below, which decides how many simulators run at once.
- **Run the app's tests only with `ios/scripts/ui-test.py`** (owner, 2026-12-20; `--help` explains it). It queues everybody's
  requests, builds once, starts each kind of device once and gives everybody their own results. Never write your own script
  that builds the app for tests or starts a simulator, and never run `xcodebuild test` or `simctl boot` yourself.
  - While you build something: only your own new tests, on one device. Unfinished work goes along with `--files` or `--patch`.
  - When it's done: commit it, and name its tests. Whoever makes the TestFlight build uploads once it builds and the core
    tests pass, then runs the named tests together on every shape (`-d all … --core`) and tells the owner what is off.
  - A batch can take long, so ask with `--submit` (it prints an id and ends), then run `--wait <id>` in the background. If your
    wait is stopped, run `--wait <id>` again: the request keeps its place and its result. Don't ask a second time. Take back
    what you no longer need with `--cancel <id>`. If the script lacks something, improve the script.
- **Test lightly** (owner, 2026-12-20: "we can be more relaxed around testing"). The owner would rather try a build on the
  phone soon than wait for long simulator runs. Enough for a commit and a TestFlight build: it builds, the core tests pass, and
  the change's own UI tests pass on the device it's for. Not needed: other shapes (unless the change is about that shape),
  proving that a new test fails on the old code, before-and-after pictures, or a run of everything again after a small fix.
  Sync and anything else that can lose tabs or data stay strict: core tests, the sync simulations and an independent review.
- If mbp2 is busy or off (exit 75), wait and try again later, or say that the check hasn't run. Never fall back to supahmac, not
  with `lowpri` either. This overrides the general rule that says to run the job here on exit 75.
- Only the TestFlight archive and upload may run on supahmac; they need no simulator.
- **Never ask before you upload a TestFlight build** (owner, 2026-12-22: "just push it if it passes your approval"). Once a change
  is committed and passes the checks above, run `ios/scripts/testflight.sh ship --yes-upload <commit>` and say that it's uploaded.
- **Every night the newest build goes to the public TestFlight link** (owner, 2026-12-24), so an upload reaches strangers. Put
  `TESTFLIGHT_INTERNAL=1` in front of `ship` for a build that only the owner should try.
- Put this rule in the brief of every agent that you start for the app.

## Building and checking

- `cargo build`, `cargo test` (one Keychain test is opt-in: `cargo test -- --ignored keychain`). The modern-keychain
  path (`passwords.mac_keychain`) only works in a Developer ID build carrying `assets/Valerie.provisionprofile`; to test
  it, copy the test binary into an `.app` with that profile, sign it with the Developer ID and the entitlements
  `bundle-macos.sh` gives `Valerie.app`, and run it with `--ignored keychain`. Unsigned, the test says it was skipped.
- Every push to `main` is tested, built for macOS (Linux and Windows are paused), signed with Valerie's release key and published
  with `latest.json` (`.github/workflows/release.yml`). **The owner's rule (2026-11-05): push everything to stable unless
  they explicitly say not to**, so every build goes straight to stable (`PUBLISH_TO: stable` in that file): everyone gets each merge within hours, so a merge is a public release.
  The edge feed (`updates.channel: edge`, the owner's Mac via its `this-mac.yaml`) still gets every build too. To go
  back to testing builds that only edge copies get, set `PUBLISH_TO: edge` (only when the owner asks); then a build
  reaches everyone only when the owner approves it and it's promoted with `gh workflow run promote.yml`.
  `scripts/install-macos.sh` is only for trying a build before it's pushed.
- Before a release is published, `scripts/smoke-macos.sh` opens the built app on macOS 26 and 15 (free standard runners)
  and fails the release if it doesn't stay up with tabs open. If a release still crashes at launch twice in a row on
  someone's Mac, Valerie goes back to the version it replaced and skips the bad one (`roll_back_if_crashing` in
  `src/update.rs`, setting `updates.roll_back_on_crash`), so the version it replaced is kept until the new one has run
  for 2 minutes.
- Release keys: Valerie's own key (`assets/release-signing.pem`; private half in the `MACOS_SIGNING_P12` secret and the
  owner's keychain) and Apple's Developer ID for team 69JL3L3WVB (`MACOS_DEVELOPER_ID_P12`; notarized with the
  `APPLE_NOTARY_*` secrets). `MACOS_SIGNER` in `release.yml` picks which one signs. The updater and `site/install.sh`
  accept only what `RELEASE_REQUIREMENTS` lists: macOS ties camera, microphone and keychain permissions to the signer,
  so changing keys takes one release that lists both, and the Developer ID requirement (team ID, not a certificate
  hash) survives certificate renewals.
- Test instances never update themselves (unless `VALERIE_UPDATE_TEST=1`, which updates that instance's own copy of
  the app); "Restart Valerie" keeps the instance's `VALERIE_*` folders.
- Run the app as the `.app`, not the bare `target/*/valerie` binary: WebKit keeps the bare binary's logins in a
  separate store (`~/Library/WebKit/valerie` vs `~/Library/WebKit/dev.valerie.browser`).
- UI is plain HTML/JS in `ui/`; `VALERIE_UI_DIR=ui cargo run` reloads it from disk.
- **The owner may be using Valerie while you work, so stay out of their way.** Test with `scripts/test-copy.sh`: `up` runs a
  copy with its own folders and profile, no window and no focus; `up window` gives it real windows on a display that isn't
  the main one (no focus either). Real mouse and key tests use the Linux container or Windows VM, because on a Mac they
  take over the owner's own cursor and keyboard. On the owner's real Valerie, only read: logs, settings and status. No
  tabs (hidden ones included), clicks, page scripts or restarts unless the owner agrees, for example when a bug only shows
  with their logins. **Debugging is the standing exception (owner, 2026-11-19):** when a bug doesn't reproduce in a test
  copy, inspect the owner's real tabs without asking (activate, `eval_js`, screenshot, network, navigate the tab involved),
  touch only the tabs involved and leave them working; still ask before restarts or settings changes.
- Run test instances with `VALERIE_CONFIG_DIR`/`VALERIE_DATA_DIR` pointing at a temp dir and a non-default
  `mcp.port` (e.g. 7790) so you never touch the owner's real browser. Also give the test config its own profiles
  and spaces (e.g. `profiles: [{ name: Test }]`, `spaces: [{ name: Test, profile: Test }]`): cookies and site
  storage are keyed by profile name, so a test using "Personal" reads and writes the owner's real logins. Drive them through the MCP server
  (token in `$VALERIE_DATA_DIR/mcp-token`); the `screenshot` tool shows a page.
- Agents a test instance starts (customize, chats, tasks) run with that instance's folders, but they can still read
  the owner's real `~/.config/valerie`. After testing one, check that the real config didn't change.
- The agent shell can't capture the screen. Check UI changes by loading `ui/*.html` in Playwright with a stubbed
  `window.ipc` and mock state.
- `cargo check --target x86_64-pc-windows-msvc` type-checks the Windows build (not needed while it's paused); CI
  builds macOS only for now.
- Speed and memory: `scripts/perf-bench.py --app <a .app>` measures launch, new tab, tab switch, idle CPU, wakeups
  and memory the way ardia.dev/benchmarks does (a test copy; run it at normal priority). `VALERIE_TRACE=1` prints
  each launch step's time.
- Plan and roadmap: `PLAN.md`.
