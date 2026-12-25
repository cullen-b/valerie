#!/usr/bin/env python3
"""Write assets/bangs.zip, the bangs ("!gh next.js") that src/bangs.rs knows: Kagi's list, then what only DuckDuckGo's has (from Unduck).

Each line of its bangs.txt: names (separated by spaces), the site's name, its search address with %s, and the page for a
bang without words when that isn't the site's own start page. An address "=site:x.org %s" is a search with your own engine.
"""
import json, re, sys, urllib.parse, urllib.request, zipfile
from pathlib import Path

SOURCES = {"kagisearch/bangs": ("data/bangs.json", "LICENSE"), "t3dotgg/unduck": ("public/bangs.txt", "LICENSE")}


def get(repo, path):
    with urllib.request.urlopen(f"https://raw.githubusercontent.com/{repo}/main/{path}", timeout=60) as r:
        return r.read().decode()


def address(url):
    if url.startswith("/search?q="):  # Kagi's own search, narrowed to a site
        return "=" + urllib.parse.unquote_plus(url.removeprefix("/search?q=").replace("{{{s}}}", "%s")) if "&" not in url else None
    ok = re.match(r"https?://[^/\s]+\.[^/\s]+(/|\?|$)", url) and "{{{s}}}" in url
    return url.replace("{{{s}}}", "%s") if ok else None


def main():
    kagi, ddg = (get(repo, files[0]) for repo, files in SOURCES.items())
    lines, taken = [], set()

    def add(names, site, url, home=""):
        names = [n for n in dict.fromkeys(n.strip().lower() for n in names) if n and not re.search(r"\s", n) and n not in taken]
        url = address(url)
        if names and url and not re.search(r"[\t\n]", site + url):
            taken.update(names)
            lines.append("\t".join([" ".join(names), site.replace(" (Kagi Search)", ""), url, home]).rstrip("\t"))

    for b in json.loads(kagi):
        if "x" not in b:  # those take their words apart with a pattern of their own
            add([b["t"], *b.get("ts", [])], b["s"], b["u"], f"https://{b['ad']}" if b.get("ad") else "")
    for line in filter(None, ddg.splitlines()):
        name, site, url = line.split("\t")
        add([name], site.removeprefix("www."), url)
    out = Path(__file__).parent.parent / "assets/bangs.zip"
    notice = "\n\n".join(f"The list has entries from https://github.com/{r}\n\n{get(r, f[1])}" for r, f in SOURCES.items())
    with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED, compresslevel=9) as z:
        for name, text in {"bangs.txt": "\n".join(lines) + "\n", "LICENSES.txt": notice}.items():
            z.writestr(zipfile.ZipInfo(name, (2026, 1, 1, 0, 0, 0)), text, zipfile.ZIP_DEFLATED, 9)
    # The phone's app has a copy of its own.
    (out.parent.parent / "ios/ValerieKit/Sources/ValerieUI/Resources/bangs.zip").write_bytes(out.read_bytes())
    print(f"{len(taken)} bangs of {len(lines)} sites, {out.stat().st_size // 1024} KB")


if __name__ == "__main__":
    sys.exit(main())
