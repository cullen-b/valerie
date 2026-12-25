#!/usr/bin/env python3
"""The app's words in other languages (docs/superpowers/specs/2026-12-25-phone-languages-design.md).

  strings.py [--from <DerivedData>]      builds the app, takes every text from it into the catalogs, and says what each language lacks.
                                         --from uses a build that's there, made with SWIFT_EMIT_LOC_STRINGS=YES.
  strings.py --missing de                prints what German lacks, as JSON: {text: comment, or the English forms of a text that counts}
  strings.py --take de file.json         puts translations in: {text: translation, or {"one": …, "other": …} for a text that counts}
  strings.py --check                     fails if a translation lost a placeholder. Without a build; missing texts are only counted.

A text without a translation shows in English, so nothing breaks before somebody translates it."""
import argparse, json, pathlib, plistlib, re, subprocess, sys, tempfile

IOS = pathlib.Path(__file__).resolve().parents[1]
LANGUAGES = ["de", "ja", "es", "fr", "pt-BR", "zh-Hans"]
APP, PHRASES = IOS / "Shared/Localizable.xcstrings", IOS / "Valerie/AppShortcuts.xcstrings"
# Extensions that don't take the folder Shared have a catalog of their own.
APART = ["ValerieShare", "ValerieAutoFill"]
# What the system says when it asks for something: a target's folder and its Info.plist.
ASKS = {"Valerie": "Info", "ValerieAutoFill": "AutoFill"}
CATALOGS = [APP, PHRASES, *(IOS / t / "Localizable.xcstrings" for t in APART), *(IOS / t / "InfoPlist.xcstrings" for t in ASKS)]
HOLE = re.compile(r"%(?:(\d+)\$)?(#@\w+@|@|l?l?[du]|l?f|\.\d+f|arg)|\$\{\w+\}")


def read(f):
    return json.loads(f.read_text()) if f.exists() else {"sourceLanguage": "en", "strings": {}, "version": "1.0"}


def write(f, catalog):
    f.write_text(json.dumps(catalog, ensure_ascii=False, indent=2, separators=(",", " : ")) + "\n")


def called(f, key):
    """The name of a text in the files for translators: the text, and for the system's questions also whose it is."""
    return f"{f.parent.name}/{key}" if f.stem == "InfoPlist" else key


def forms(entry, language):
    """{form: words} of one text: "" for a plain one, "one" and "other" for one that counts."""
    here = entry.get("localizations", {}).get(language, {})
    if "stringUnit" in here:
        return {"": here["stringUnit"]["value"]}
    if "stringSet" in here:
        return {str(i): v for i, v in enumerate(here["stringSet"]["values"])}
    return {k: v["stringUnit"]["value"] for k, v in here.get("variations", {}).get("plural", {}).items()}


def holes(text):
    """The places where a name or number goes, each with its number."""
    found, n = set(), 0
    for m in HOLE.finditer(text.replace("%%", "")):
        if m[0].startswith("$"):
            found.add(m[0])
            continue
        n += 1
        found.add((int(m[1] or n), m[2]))
    return found


def wanted(entry):
    return entry.get("shouldTranslate", True) and entry.get("extractionState") != "stale"


def wrong(key, entry, language):
    # A key such as "icon.neon" only names its English text.
    source = holes(key) or holes("".join(forms(entry, "en").get("", "")))
    for form, words in forms(entry, language).items():
        mine = holes(words)
        # "one" may leave out its number, and a phrase for Siri may leave out what it's about.
        if not words.strip() or not (mine <= source if form in ("zero", "one", "two") or form.isdigit() else mine == source):
            yield f"{language}: “{words}” doesn't have the same placeholders as “{key}”"


def missing(language):
    return {f: {k: e for k, e in read(f)["strings"].items() if wanted(e) and not forms(e, language)} for f in CATALOGS}


def build():
    out = pathlib.Path(tempfile.gettempdir()) / "valerie-strings"
    log = out / "build.log"
    out.mkdir(exist_ok=True)
    print("Building the app for its texts…", file=sys.stderr)
    with log.open("w") as f:
        done = subprocess.run(["nice", "-n", "10", "xcodebuild", "-project", IOS / "Valerie.xcodeproj", "-scheme", "Valerie", "-destination", "generic/platform=iOS", "-derivedDataPath", out / "dd",
                               "CODE_SIGNING_ALLOWED=NO", "SWIFT_EMIT_LOC_STRINGS=YES", "build"], stdout=f, stderr=subprocess.STDOUT)
    if done.returncode:
        sys.exit(f"The build failed: {log}")
    return out / "dd"


def collect(dd):
    """Every text that a build found, into the catalogs. Texts that are gone from the code leave the catalogs too, if nobody translated them."""
    data = {}
    for f in dd.rglob("*.stringsdata"):
        source = pathlib.Path(json.loads(f.read_text()).get("source", ""))
        if source.exists() and "Yams" not in f.parts:
            data.setdefault(source.parent.name if source.parent.name in APART else "app", []).append(f)
    for catalog, files in [(APP, data["app"]), (PHRASES, data["app"]), *((IOS / t / "Localizable.xcstrings", data[t]) for t in APART)]:
        if not catalog.exists():
            write(catalog, read(catalog))
        subprocess.run(["xcrun", "xcstringstool", "sync", catalog, "--stringsdata", *files], check=True)
        now = read(catalog)
        for k, e in now["strings"].items():
            # Two sentences side by side go without the space in some languages. Anything else without a word stays as it is.
            if k != "%@ %@" and not re.search(r"[A-Za-z]", HOLE.sub("", k)):
                e["shouldTranslate"] = False
        now["strings"] = {k: e for k, e in now["strings"].items() if e.get("extractionState") != "stale"}
        write(catalog, now)
    for target, plist in ASKS.items():
        f = IOS / target / "InfoPlist.xcstrings"
        old, words = read(f), plistlib.loads((IOS / f"Config/{plist}.plist").read_bytes())
        old["strings"] = {k: {"extractionState": "manual", "localizations": {**old["strings"].get(k, {}).get("localizations", {}), "en": unit(v)}}
                          for k, v in sorted(words.items()) if k.endswith("UsageDescription")}
        write(f, old)


def unit(words, state="translated"):
    return {"stringUnit": {"state": state, "value": words}}


def take(language, words):
    left = dict(words)
    for f in CATALOGS:
        catalog = read(f)
        for k, e in catalog["strings"].items():
            if (new := words.get(called(f, k))) is None:
                continue
            left.pop(called(f, k), None)
            if isinstance(new, dict) and "0" in new:
                new = list(new.values())
            if isinstance(new, dict):
                now = {"variations": {"plural": {form: unit(v, "needs_review" if language != "en" else "translated") for form, v in new.items()}}}
            elif isinstance(new, list):
                now = {"stringSet": {"state": "needs_review", "values": new}}
            else:
                now = unit(new, "needs_review" if language != "en" else "translated")
            e.setdefault("localizations", {})[language] = now
            e["localizations"] = dict(sorted(e["localizations"].items()))
        write(f, catalog)
    if left:
        print("Not in the catalogs:", *left, sep="\n  ")


def check(loud=True):
    bad = [w for f in CATALOGS for k, e in read(f)["strings"].items() for l in LANGUAGES if e.get("localizations") for w in wrong(k, e, l)]
    if loud:
        for l in LANGUAGES:
            n = sum(len(m) for m in missing(l).values())
            print(f"{l}: {'complete' if not n else f'{n} texts are still in English (strings.py --missing {l})'}")
    print(*bad, sep="\n", end="\n" if bad else "")
    return bad


if __name__ == "__main__":
    a = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    a.add_argument("--from", dest="dd", type=pathlib.Path)
    a.add_argument("--missing", metavar="LANGUAGE")
    a.add_argument("--take", nargs=2, metavar=("LANGUAGE", "FILE"))
    a.add_argument("--check", action="store_true")
    a = a.parse_args()
    if a.missing:
        out = {}
        for f, lacks in missing(a.missing).items():
            for k, e in lacks.items():
                english = forms(e, "en")
                out.setdefault(called(f, k), english.get("") if english.get("") not in (None, k) else {x: y for x, y in english.items() if x} or e.get("comment", ""))
        print(json.dumps(out, ensure_ascii=False, indent=1))
    elif a.take:
        take(a.take[0], json.loads(pathlib.Path(a.take[1]).read_text()))
        sys.exit(1 if check() else 0)
    else:
        if not a.check:
            collect(a.dd or build())
        sys.exit(1 if check() else 0)
