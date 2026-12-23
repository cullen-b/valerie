#!/usr/bin/env python3
"""Says whether the Chromium that Valerie offers (chromium/version.json) is behind on security fixes.
   scripts/check-chromium.py     exit 0: up to date · 1: a newer build is out, or Chrome no longer patches this line · 2: couldn't look
.github/workflows/chromium.yml runs it every day. Valerie stays on Chrome's Extended Stable line, which gets security fixes for 8
weeks a version; CEF (the library that Valerie builds on) follows each fix by a few days, so being a few days behind is normal."""
import json
import pathlib
import sys
import urllib.request

CEF = "https://cef-builds.spotifycdn.com/index.json"
CHROME = "https://versionhistory.googleapis.com/v1/chrome/platforms/mac_arm64/channels/extended/versions/all/releases?filter=endtime=none"


def get(url):
    with urllib.request.urlopen(url, timeout=60) as r:
        return json.load(r)


def numbers(version):
    return [int(n) for n in version.split("+")[0].split(".")]


def verdict(pinned, builds, extended):
    """pinned: CEF's version string; builds: its stable builds; extended: the Chrome versions on the Extended Stable channel."""
    chrome = pinned.split("chromium-")[1]
    major = numbers(pinned)[0]
    newest = max((b for b in builds if numbers(b)[0] == major), key=numbers, default=pinned)
    supported = {numbers(v)[0] for v in extended}
    problems = []
    if numbers(newest) > numbers(pinned):
        problems.append(f"CEF {newest} is out; Valerie offers {pinned}. Put it in chromium/version.json with its SHA-256.")
    if supported and major not in supported:
        problems.append(f"Chrome's Extended Stable line is now {max(supported)}; {major} gets no more security fixes. Move to it (and to the cef crate for it).")
    ahead = max((v for v in extended if numbers(v)[0] == major), key=numbers, default=chrome)
    if not problems and numbers(ahead) > numbers(chrome):
        print(f"note: Chrome {ahead} is out and CEF has no build of it yet (Valerie offers {chrome})")
    return problems


def main():
    pin = json.loads((pathlib.Path(__file__).parent.parent / "chromium/version.json").read_text())["cef"]
    try:
        builds = [v["cef_version"] for v in get(CEF)["macosarm64"]["versions"] if v["channel"] == "stable"]
        extended = [r["version"] for r in get(CHROME)["releases"]]
    except (OSError, KeyError, ValueError) as e:
        print(f"couldn't look: {e}", file=sys.stderr)
        return 2
    problems = verdict(pin, builds, extended)
    print("\n".join(problems) or f"up to date: {pin}")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
