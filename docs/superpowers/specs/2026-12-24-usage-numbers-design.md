# Usage numbers: daily and monthly users, and downloads

## Why

The owner wants to know how many people use Valerie each day and month, and how many download it, on Mac and iPhone, without being
intrusive. The owner's decisions (2026-12-24): **off by default**; asked at the very end of onboarding; two ways to opt in, without and
with a user ID; a sentence for each, with an info button that shows the exact messages; people are encouraged to have their own agent audit
the code; we say that we prefer the ID, because it joins a Mac and an iPhone, and just as clearly that we don't care which they pick.

## Approaches

1. **Our own counter, where each message says how long ago the last one was (picked).** That is enough for exact users of a day, week or
   any 30 days without an ID. A small Cloudflare Worker and database, all in `usage/`.
2. An analytics service (PostHog, TelemetryDeck): quicker, but another company, and an ID for everybody.
3. Only GitHub's and Apple's numbers: nothing to build, but no Mac users at all, and Apple counts only people who share data with it.

## How it works

- One message at most on a day (UTC) that somebody uses Valerie: `{"app":"mac","days":3}`. `days` is 0 the first time and 30 for 30 or more.
- Users of a window: everybody's first day inside it is the one whose gap reaches past its start, so adding those up counts each once.
- With an ID: 32 random characters. Devices that sync with a passphrase share it in their encrypted file and settle on the lowest one. The
  counter keeps the ID and the last day it was used, for 31 days. Opting out sends `{"forget":"…"}`.
- The choice belongs to one device: `this-mac.yaml` on a computer, `device.json` on a phone. The phone ignores `share` in synced settings.
- Test copies and debug builds never count. Downloads come from GitHub every six hours; iPhone downloads stay in App Store Connect.

## Limits

Only people who opt in are counted, so the numbers are too low by an unknown amount. Without an ID, or without sync, a person with two
devices counts twice. Anybody can send made-up counts.
