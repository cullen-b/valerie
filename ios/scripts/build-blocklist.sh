#!/bin/zsh
# Refreshes the phone's bundled ad and tracker rules: downloads the desktop's default list and compiles it with the
# desktop's own compiler (src/blocking.rs), then packs the JSON (WebKit compiles it on the phone, once per version).
set -euo pipefail
cd "${0:A:h}/../.."
out=ios/ValerieKit/Sources/ValerieUI/Resources/blocklist.json.zlib
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
curl -fsSL --max-time 120 -o "$work/hosts" https://raw.githubusercontent.com/StevenBlack/hosts/master/hosts
BLOCKLIST_HOSTS="$work/hosts" BLOCKLIST_OUT="$work/rules.json" cargo test write_ios_blocklist -- --ignored
mkdir -p "${out:h}"
python3 - "$work/rules.json" "$out" <<'PY'
import json, sys, zlib
data = open(sys.argv[1], "rb").read()
c = zlib.compressobj(9, zlib.DEFLATED, -15)
open(sys.argv[2], "wb").write(c.compress(data) + c.flush())
print(f"{len(json.loads(data))} rules, {len(data) >> 20} MB as JSON")
PY
ls -lh "$out"
