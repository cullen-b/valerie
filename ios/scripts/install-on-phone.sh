#!/bin/sh
# Builds Valerie, puts it on the iPhone connected to this Mac and opens it. Run it again for a newer version; tabs and sign-in stay.
#   ios/scripts/install-on-phone.sh           build, install, open
#   ios/scripts/install-on-phone.sh --build   only build, so that the next install is quick
set -u
ID=dev.valerie.browser
BUILD="$HOME/Library/Caches/valerie-ios-phone"
APP="$BUILD/Build/Products/Release-iphoneos/Valerie.app"
LOG="$BUILD/last.log"
cd "$(dirname "$0")/.." || exit 1
mkdir -p "$BUILD"

say() { printf '%s\n' "$1"; }
fail() { say "$1" >&2; exit 1; }

build() { # extra xcodebuild arguments
    scripts/build-vpn.sh >"$LOG" 2>&1 || fail "Building ios/vpn failed. The whole log is in $LOG"
    run=$(command -v lowpri || true) # keeps the live trading app first in line, where there is one
    $run xcodebuild -project Valerie.xcodeproj -scheme Valerie -configuration Release -derivedDataPath "$BUILD" \
        -allowProvisioningUpdates "$@" build >"$LOG" 2>&1
    code=$?
    if [ $code = 75 ] && [ -d "$APP" ]; then say "This Mac is too busy to build, so this is the version it built last."; return 0; fi
    [ $code = 75 ] && fail "This Mac is too busy to build right now. Try again in a few minutes."
    [ $code = 0 ] && return 0
    grep -E "error: " "$LOG" | sort -u | head -5 >&2
    fail "Building Valerie failed. The whole log is in $LOG"
}

# Prints "state<tab>udid<tab>name" for the best real iPhone (or iPad) this Mac knows.
phone() {
    list=$(mktemp)
    xcrun devicectl list devices --timeout 15 --json-output "$list" >/dev/null 2>&1
    /usr/bin/python3 - "$list" <<'PY'
import json, sys
try:
    devices = json.load(open(sys.argv[1]))["result"]["devices"]
except Exception:
    devices = []
def field(d, name):
    if isinstance(d, dict):
        if name in d: return d[name]
        for v in d.values():
            found = field(v, name)
            if found is not None: return found
found = []
for d in devices:
    kind = str(field(d, "deviceType"))
    c = d.get("connectionProperties") or (d.get("properties") or {}).get("connection") or {}
    if field(d, "reality") == "simulated" or kind not in ("iPhone", "iPad") or "unavailable" in (c.get("tunnelState"), c.get("state")): continue
    state = "untrusted" if c.get("pairingState") != "paired" else "locked-down" if field(d, "developerModeStatus") == "disabled" else "ready"
    name = field(d.get("deviceProperties") or (d.get("properties") or {}).get("state") or {}, "name") or kind
    found.append(((c.get("transportType") != "wired", kind != "iPhone", state != "ready"), state, field(d, "udid") or d["identifier"], name))
if found: print("\t".join(min(found)[1:]))
PY
    rm -f "$list"
}

if [ "${1:-}" = --build ]; then
    say "Building Valerie…"
    build -destination generic/platform=iOS
    say "Built. Connect the iPhone and run this again without --build."
    exit 0
fi

found=$(phone)
state=$(printf '%s' "$found" | cut -f1); udid=$(printf '%s' "$found" | cut -f2); name=$(printf '%s' "$found" | cut -f3)
untrusted="Unlock the iPhone, tap Trust, type its passcode, and run this again."
case $state in
untrusted) fail "$untrusted" ;;
locked-down) fail "Turn on Developer Mode on the iPhone (Settings, Privacy & Security, Developer Mode), let it restart, tap Turn On, and run this again." ;;
ready) ;;
*)
    ioreg -p IOUSB -w0 | grep -qE "iPhone|iPad" && fail "$untrusted"
    fail "No iPhone is connected: plug it in with a cable, unlock it, and run this again."
    ;;
esac

signed_for() { security cms -D -i "$APP/embedded.mobileprovision" 2>/dev/null | grep -q "<string>$udid</string>"; }

say "Building Valerie for ${name}…"
build -destination generic/platform=iOS
if ! signed_for; then
    say "Adding ${name} to the Apple developer team…"
    build -destination "id=$udid" -allowProvisioningDeviceRegistration -destination-timeout 180
    signed_for || fail "Apple's developer site hasn't added this iPhone to the team yet. Wait a minute and run this again."
fi

say "Installing…"
xcrun devicectl device install app --device "$udid" "$APP" >"$LOG" 2>&1 || {
    grep -qi "developer mode" "$LOG" && fail "Turn on Developer Mode on the iPhone (Settings, Privacy & Security, Developer Mode), let it restart, tap Turn On, and run this again."
    grep -i "error" "$LOG" | head -3 >&2
    fail "The iPhone didn't take the app. Unlock it and run this again; the whole log is in $LOG"
}
if xcrun devicectl device process launch --terminate-existing --device "$udid" "$ID" >"$LOG" 2>&1; then
    say "Valerie is open on ${name}."
else
    say "Valerie is installed on ${name}. Unlock it and tap Valerie on the Home Screen."
fi
