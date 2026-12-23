#!/bin/zsh
# Refreshes the ad and tracker rules that come with the phone app. They block until the phone has downloaded the lists in the
# settings, and stand in for one that it can't get. The hosts file is StevenBlack's: its licence (MIT) lets an app include it,
# unlike EasyList's and uBlock Origin's. The desktop's own code makes the rules (src/blocking.rs), one JSON list per line.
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
print(f"{[len(json.loads(l)) for l in data.splitlines()]} rules, {len(data) >> 20} MB as JSON")
PY
ls -lh "$out"
