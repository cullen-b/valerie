# Valerie for iPhone in other languages

Approved as the last stage of the owner's plan (2026-12-24). Only the iPhone and iPad app; the Mac app comes later.

## What people get

- The app is in their iPhone's language: Spanish, German, French, Brazilian Portuguese, Japanese or Simplified Chinese, else English.
- iOS has the switch for one app (Settings, Apps, Valerie, Language) as soon as an app has more than one language, so Valerie needs none.
- Text that isn't translated yet is in English. Nothing is ever blank.

## How it works

- One catalog, `ios/Shared/Localizable.xcstrings`, belongs to the app and the widgets; the share sheet and AutoFill have small ones of their own. `Text("…")` and
  `String(localized:)` look in the running app's own bundle, also from inside `ValerieKit`, so the package needs no catalog.
- Xcode's own tools find the texts: a build with `SWIFT_EMIT_LOC_STRINGS` writes them down with the right placeholders, and
  `xcstringstool sync` puts them in the catalog. The parser that works without a build doesn't know types (`%arg`), so it's only good for counting.
- `ios/scripts/strings.py` does both, and `--check` fails when a translation has other placeholders than the English.

## What has to change in the code

A trial on f579b072 found 535 texts (3,400 words) that work as they are. The others are plain `String`s:

- `Browser.say` and `MenuEntry` take a `LocalizedStringResource`, with a second version for text that's already finished (a page's title). Literals
  pick the first by themselves, so most places that call them stay as they are.
- The tour, the first run and error messages in `ValerieCore` become `String(localized:)`.
- Code must not compare texts that people see: `say` knows Undo by its label's key, which stays English in every language.
- Counts ("3 tabs") use the catalog's plurals.

## What stays in English

What's New, the names of settings in the YAML file, commands that agents use, logs, the facts that Compare Tabs asks Apple's model for, and names such as Valerie, Face ID and Page Tools' own ids.

## Translations

Claude writes them, with a short list of fixed words for each language (tab, space, pin, private) so that one thing has one name. A second pass
by a fresh agent reads each language against the English, with the place each text is used in. They're marked `needs_review` in the catalog until a
person who speaks the language has read them, which Xcode shows and the app ignores.

## Checks

- `strings.py --check` in the core tests' run.
- UI tests keep running in English. One new test opens the setup, the start page, the tab list and Settings in German (long words), Japanese and Chinese, and
  takes pictures to look at for cut-off text.

## Order

1. The code changes, the script and an English catalog. Nobody sees a difference.
2. German and Japanese, with pictures: they show most layout problems.
3. The other four, then a What's New note.
