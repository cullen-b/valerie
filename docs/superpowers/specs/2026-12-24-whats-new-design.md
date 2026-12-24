# What's New: a tab about every update, and a word about usage numbers

Approved by the owner on 2026-12-24 ("Open in background once a day yes great", "make the tab pretty and cool and unique", "the same for iOS").

**Why:** people see that Valerie keeps getting better, and those who set it up before usage numbers existed hear that they can opt in.

**What people see**
- After an update that brings something to see, `valerie://page/whats-new` opens as a tab in the background, at most once in 24 hours. It never takes them off their page. An update with only fixes opens nothing.
- Notes are grouped by day (there can be 11 releases in one), the newest first. Those that this device hasn't shown yet are marked New. The top says which version is running.
- A new install starts with everything read, and nothing opens.
- A card on that page says that they can opt in to usage numbers. It shows until they answer, on this page or in the setup. "See the choices" opens the Usage Numbers screen, "No thanks" is a no; either one counts as the answer. Nothing is sent unless they opt in there.
- "What's New" is in the command bar and the Help menu (Mac), and in Settings (iPhone, iPad).
- The notes come with the app: reading them contacts nobody.
- Settings: `whats_new.open_after_update`, `whats_new.usage_card`.
- GitHub's release pages show the same notes, or "Fixes and polish." when there are none.

**Approaches:** (1) notes that come with the app, written with each change: chosen, because it's private and readable. (2) Reading GitHub's release pages: contacts GitHub, and they were commit titles. (3) AI summaries while releasing: nobody reads them before the public does.

**How**
- One notes file for both apps: `ios/ValerieKit/Sources/ValerieUI/Resources/whats-new.json`, the newest first: `{id, date, on: ["mac","ios"], title, text}`. One page beside it: `whats-new.html`. They are in `ios/` because the TestFlight build only gets that folder; the Mac app includes them from there.
- What was shown is remembered by note id, not by version, so the order and the number of releases don't matter. It stays on the device.
- The page asks the app through `valerie.call(name, args)`, a promise, on both:
  - `whats_new` gives `{version, device: "Mac"|"iPhone"|"iPad", ask: bool, notes: [{id, date, title, text, isNew}]}`, only the notes for that device, the newest first.
  - `whats_new_seen`: the page was really on screen, so these notes aren't new next time.
  - `whats_new_usage` with `{answer: "choices" | "no"}`.
