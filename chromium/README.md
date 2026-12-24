# Chromium for chosen sites

An optional download for Macs with Apple silicon: Valerie shows a site in Chromium when its `engine` says so. It's built on
[CEF](https://github.com/chromiumembedded/cef), which wraps Chromium as a library. Valerie itself builds without any of this.

- `src/` is the bridge between Valerie and CEF, `version.json` the CEF that's used, `release.json` the download that people get.
- `scripts/build-chromium.sh` builds the component, `scripts/release-chromium.sh` signs, notarizes and publishes it
  (`.github/workflows/chromium.yml` runs both).
- `scripts/check-chromium.py` says when a security fix is out. It runs every day.

## Extensions

CEF runs extensions only in Chrome's full browser, not in the small one that it puts into other apps' windows. So when somebody has
extensions that can run here (`extensions.in_chromium`), each page is a full browser whose window nobody sees, and Valerie shows the
page itself (`src/full.rs`). Popups, right-click menus, printing and tabs that an extension opens go through Valerie. Without such
extensions, pages open in the small browser as before.

## Developer tools

CEF opens Chrome's DevTools only in a window of their own, and tells them that they can't dock. `src/devtools.rs` tells them that they
can, moves their view into the tab behind the page, and puts the page where they leave room for it, as Chrome does. Which side they're
on is up to their own menu.

## Our own CEF

CEF's standard download plays no H.264, HEVC or AAC, which x.com, Twitch, Reddit and most news sites use. So we build CEF ourselves
(`scripts/build-cef.sh`), from the same commit as the standard download, with `proprietary_codecs=true` and `ffmpeg_branding=Chrome`.
The archive is a release of its own (`cef-<version>`), and holds the `args.gn` that it was built with. `patches/` has our changes to the
source. In 156.0.35: who decodes H.264 and AAC. Waiting for the next build, so not compiled yet:

- `cef-extension-popups-at-once.patch`: CEF's own fix 19deb21, without which an extension's popup stays empty for its first two seconds.
  CEF has it from Chromium 160 on; take our copy out then.
- `cef-pump-sleeps-between-tasks.patch`: CEF's loop spins for 10 ms whenever a task is due within that time, and doesn't say when it has
  more to do. With this one a new tab is usable about 15 ms sooner, and 50 ms with extensions (tried by swapping the function in memory).
- `secure-input-ends-with-the-field.patch`: a password field that goes away while you're in it leaves the Mac in secure input, which stops
  text expanders and shortcuts in other apps. Chrome has this too.

After a new version: put it in `version.json` (`version`, `cef`, and the `url` and `sha256` of the archive), run
`scripts/build-cef.sh start` on a Mac with 100 GB free, wait a few hours (minutes for a new patch, if the build folder is still there),
upload the archive, then run the workflow.

## Who decodes what

| Format | Decoded by |
|---|---|
| H.264, HEVC | macOS (VideoToolbox) |
| AAC-LC, xHE-AAC | macOS (AudioToolbox) |
| HE-AAC, and H.264 or AAC that macOS declines | FFmpeg, inside Chromium |
| VP8, VP9, AV1, Opus, MP3 | Chromium's own decoders |

H.264 is encoded, for calls, by macOS: OpenH264 is left out.

H.264, HEVC and AAC are covered by patents, and groups such as [Via LA](https://www.via-la.com) sell licences for them. Valerie leaves
the work to macOS where it can, but the FFmpeg decoders are in the download too, and Valerie holds no such licence.
