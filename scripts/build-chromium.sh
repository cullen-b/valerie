#!/usr/bin/env bash
# Build the optional Chromium engine (chromium/) for Apple silicon: "Valerie Chromium.app", which Valerie downloads when
# somebody first opens a site in Chromium. Building Valerie itself never needs this.
#   scripts/build-chromium.sh [folder]     build into folder (default target/chromium), signed ad hoc unless
#                                          VALERIE_SIGN_IDENTITY names a certificate
# CHROMIUM_CACHE is where the CEF archive is kept (default ~/Library/Caches/valerie-chromium-build). Needs cmake and ninja.
# chromium/version.json pins the archive by its SHA-256 and says where it is ("url": our own build with H.264 and AAC, made by
# scripts/build-cef.sh; without it, CEF's standard download). Signing, notarizing and publishing: scripts/release-chromium.sh.
set -euo pipefail
cd "$(dirname "$0")/.."
OUT="${1:-target/chromium}"
CACHE="${CHROMIUM_CACHE:-$HOME/Library/Caches/valerie-chromium-build}"
pin() { plutil -extract "$1" raw -o - chromium/version.json; }
CEF=$(pin cef) SHA256=$(pin sha256) VERSION=$(pin version)
FROM=$(pin url 2>/dev/null) || FROM=
command -v cmake >/dev/null && command -v ninja >/dev/null || { echo "needs cmake and ninja" >&2; exit 1; }

# ---- CEF: download once, check it's the pinned one, lay it out the way the cef crate's build expects ----
NAME="cef_binary_${CEF}_macosarm64_minimal"
: "${FROM:=https://cef-builds.spotifycdn.com/${NAME//+/%2B}.tar.xz}"
SDK="$CACHE/$SHA256"
if [ ! -f "$SDK/archive.json" ]; then
  mkdir -p "$CACHE"
  ARCHIVE="$CACHE/$SHA256.tar.xz"
  [ -f "$ARCHIVE" ] || { curl -fSL --retry 3 -o "$ARCHIVE.part" "$FROM" && mv "$ARCHIVE.part" "$ARCHIVE"; }
  GOT=$(shasum -a 256 "$ARCHIVE" | cut -d' ' -f1)
  [ "$GOT" = "$SHA256" ] || { echo "the CEF archive isn't the pinned one: $GOT" >&2; rm -f "$ARCHIVE"; exit 1; }
  rm -rf "$SDK" "$SDK.unpack"
  mkdir -p "$SDK.unpack"
  tar -xf "$ARCHIVE" -C "$SDK.unpack"
  mv "$SDK.unpack/$NAME/Release" "$SDK"
  for f in CMakeLists.txt cmake include libcef_dll CREDITS.html LICENSE.txt; do mv "$SDK.unpack/$NAME/$f" "$SDK/"; done
  # The crate only accepts a CEF as old as its own or older, by this name. A newer build of the same release line is fine:
  # CEF's versioned interface stays the same, and that's how security updates come in without a new crate.
  echo '{"type":"minimal","name":"cef_binary_1.0.0.tar.xz","sha1":""}' > "$SDK/archive.json"
  rm -rf "$SDK.unpack" "$ARCHIVE"
fi

# ---- Build ----
TARGET="${CARGO_TARGET_DIR:-$PWD/target/chromium-build}"
export MACOSX_DEPLOYMENT_TARGET=14.0
CEF_PATH="$SDK" CARGO_TARGET_DIR="$TARGET" cargo build --release --locked --target aarch64-apple-darwin --manifest-path chromium/Cargo.toml
BUILT="$TARGET/aarch64-apple-darwin/release"

strip -x "$BUILT/libvalerie_chromium.dylib" "$BUILT/valerie-chromium-helper"

# ---- The app: Chromium's own bundle layout, so its helpers find each other ----
APP="$OUT/Valerie Chromium.app"
F="$APP/Contents/Frameworks"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$F"
ID=dev.valerie.browser.chromium
plist() { # name, id
  cat <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>$1</string>
  <key>CFBundleDisplayName</key><string>$1</string>
  <key>CFBundleIdentifier</key><string>$2</string>
  <key>CFBundleExecutable</key><string>$1</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  $([ "$2" = "$ID" ] || echo '<key>LSUIElement</key><true/>')
  <key>LSEnvironment</key><dict><key>MallocNanoZone</key><string>0</string></dict>
  <key>NSSupportsAutomaticGraphicsSwitching</key><true/>
</dict></plist>
PLIST
}
plist "Valerie Chromium" "$ID" > "$APP/Contents/Info.plist"
cp "$BUILT/valerie-chromium-helper" "$APP/Contents/MacOS/Valerie Chromium"
cp "$SDK/CREDITS.html" "$SDK/LICENSE.txt" "$APP/Contents/Resources/"
cp chromium/version.json "$APP/Contents/Resources/version.json"
cp "$BUILT/libvalerie_chromium.dylib" "$F/"
install_name_tool -id @rpath/libvalerie_chromium.dylib "$F/libvalerie_chromium.dylib" 2>/dev/null
ditto "$SDK/Chromium Embedded Framework.framework" "$F/Chromium Embedded Framework.framework"
# Chromium's own words in other languages: only menus and error texts, most of which Valerie writes itself.
[ -n "${CHROMIUM_ALL_LANGUAGES:-}" ] || find "$F/Chromium Embedded Framework.framework/" -name '*.lproj' ! -name 'en.lproj' ! -name 'en_GB.lproj' -prune -exec rm -rf {} +
# One helper runs every kind of process: Chromium only picks its usual " (Renderer)" and " (GPU)" apps by itself, not when
# it's told where the helper is.
HELPER="Valerie Chromium Helper"
mkdir -p "$F/$HELPER.app/Contents/MacOS"
plist "$HELPER" "$ID.helper" > "$F/$HELPER.app/Contents/Info.plist"
cp "$BUILT/valerie-chromium-helper" "$F/$HELPER.app/Contents/MacOS/$HELPER"

# ---- Sign, inside out ----
IDENTITY="${VALERIE_SIGN_IDENTITY:--}"
ARGS=(--force --sign "$IDENTITY")
[ "$IDENTITY" = - ] || ARGS+=(--options runtime --timestamp)
[ -n "${VALERIE_SIGN_KEYCHAIN:-}" ] && ARGS+=(--keychain "$VALERIE_SIGN_KEYCHAIN")
FW="$F/Chromium Embedded Framework.framework"
find "$FW/" -name '*.dylib' -exec codesign "${ARGS[@]}" {} \;
codesign "${ARGS[@]}" "$FW"
codesign "${ARGS[@]}" "$F/libvalerie_chromium.dylib"
# Pages and graphics compile code as they run (JavaScript, WebAssembly, shaders). All of it is signed by one team, so
# macOS's library check stays on.
codesign "${ARGS[@]}" --entitlements chromium/jit.entitlements "$F/$HELPER.app"
codesign "${ARGS[@]}" "$APP"
codesign --verify --deep --strict "$APP"
echo "Built $APP ($(du -sm "$APP" | cut -f1) MB, CEF $CEF)"
