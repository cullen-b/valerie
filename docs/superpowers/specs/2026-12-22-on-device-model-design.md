# Apple's on-device model in the iPhone app

## Why

People won't open Valerie instead of a chat app, so the model gets no chat and no Agents screen. It does two things that need the page
itself, with your logins, and that no site offers:

1. **Filter This Page**: "only with a washer", "hide AI news". Items that don't fit fade out as you scroll. A pill counts them, shows them
   again or stops.
2. **Compare Tabs**: pick two to five tabs. Valerie reads the same facts from each page, and a tap on a fact goes to where the page says so.

Later that day the owner asked for a third: **Ask About This Page**, a chat about the open page only (`mobile.ask_page`; see `ios/README.md`).

The first two are under the address, in the search field ("filter …", "compare"), and there as commands for buttons and gestures.

## What the trial showed (2026-12-22, on a Mac with an M4; not on a phone yet)

- Apple's model beat Gemma E2B at every job that we tried, was faster, and adds nothing to the download.
- Filtering: 511 of 540 items right with the final prompt. Ten items take about two seconds.
- Not good enough, so left out: finding a tab from a vague description (8 of 11), filling in forms, tasks with several steps.
- Left to name the facts itself, the model made some up. So Valerie names them for each kind of page, or you do.

## Rules

- **It costs nothing until it's used.** The framework loads 259 more libraries, so a small framework of our own holds everything that uses it. The
  app carries that one without linking it and loads it on first use. Before that it only looks at the iOS version, the memory and the settings. `testflight.sh` checks the archive.
- **Code does what code can.** Prices are compared in code. A fact whose numbers aren't on the page isn't shown.
- **In doubt, an item stays.** The model refuses some harmless headlines. Those stay visible.
- **It stops by itself**: on another page, after 300 items until you say go on, and while the app or the tab isn't in front.
- Page text is data to the model. It can only answer with matches and facts, and it has no tools, so a page can't make it do anything.
- Settings: `mobile.on_device_ai.enabled` and `suggestions`, and a switch in Settings on the phone.
