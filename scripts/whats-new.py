#!/usr/bin/env python3
"""What a release page says is new: the notes for the Mac (the file that the What's New page shows) that weren't there yet at the
release before. `scripts/whats-new.py v0.1.950 [HEAD]`."""
import json, subprocess, sys

FILE = "ios/ValerieKit/Sources/ValerieUI/Resources/whats-new.json"


def notes(commit):
    r = subprocess.run(["git", "show", f"{commit}:{FILE}"], capture_output=True, text=True)
    return json.loads(r.stdout) if r.returncode == 0 else []


before, now = sys.argv[1], sys.argv[2] if len(sys.argv) > 2 else "HEAD"
old = notes(before)
had = {n["id"] for n in old}
new = [n for n in notes(now) if "mac" in n["on"] and n["id"] not in had]
if not old:  # The first release with notes: the older ones went out long ago.
    new = [n for n in new if n["date"] == new[0]["date"]]
print("\n".join(f"- **{n['title']}.** {n['text']}" for n in new) if new else "Fixes and polish.")
