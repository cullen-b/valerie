#!/usr/bin/env bash
# Build Valerie.app so macOS can use it as the default browser (http/https handler).
set -euo pipefail
cd "$(dirname "$0")/.."
# Each build carries the commit it came from (shown in "Valerie updated" and `valerie --version`).
export VALERIE_BUILD="$(git rev-parse --short HEAD 2>/dev/null || echo dev)$(git diff --quiet 2>/dev/null || echo +)"
# The version's last number counts commits, so every build from main is newer than the one before (the updater
# compares these). CI checks out the whole history so the count matches a local build of the same commit.
BASE=$(grep -m1 '^version' Cargo.toml | cut -d'"' -f2 | cut -d. -f1-2)
export VALERIE_VERSION="${VALERIE_VERSION:-$BASE.$(git rev-list --count HEAD 2>/dev/null || echo 0)}"
VERSION="$VALERIE_VERSION"
APP=target/Valerie.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
if [ -n "${VALERIE_PREBUILT:-}" ]; then
  # Releases: the Apple silicon and Intel binaries CI built side by side (one folder each under this one), joined.
  lipo -create -output "$APP/Contents/MacOS/valerie" "$VALERIE_PREBUILT"/*/valerie
  chmod +x "$APP/Contents/MacOS/valerie"
elif [ -n "${VALERIE_UNIVERSAL:-}" ]; then
  # One app for Apple silicon and Intel Macs (releases).
  cargo build --release --locked --target aarch64-apple-darwin
  cargo build --release --locked --target x86_64-apple-darwin
  lipo -create -output "$APP/Contents/MacOS/valerie" target/aarch64-apple-darwin/release/valerie target/x86_64-apple-darwin/release/valerie
else
  cargo build --release
  cp target/release/valerie "$APP/Contents/MacOS/valerie"
fi
cp assets/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# The icon in layers, for the dark, clear and tinted icons of macOS 26 and later (ios/scripts/make-icons.py makes it).
cp assets/Assets.car "$APP/Contents/Resources/Assets.car"
# What Google wants to hear from a desktop app beside its client ID (src/google.rs). Without it Google isn't offered for sync.
if [ -n "${VALERIE_GOOGLE_CLIENT_SECRET:-}" ]; then
  printf '%s' "$VALERIE_GOOGLE_CLIENT_SECRET" > "$APP/Contents/Resources/google-client-secret"
fi
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Valerie</string>
  <key>CFBundleDisplayName</key><string>Valerie</string>
  <key>CFBundleIdentifier</key><string>dev.valerie.browser</string>
  <key>CFBundleVersion</key><string>${VERSION}</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleExecutable</key><string>valerie</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleIconName</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <!-- Without this, macOS refuses plain http:// pages in the page views and they stay blank. -->
  <key>NSAppTransportSecurity</key><dict><key>NSAllowsArbitraryLoadsInWebContent</key><true/></dict>
  <key>NSSupportsAutomaticGraphicsSwitching</key><true/>
  <key>NSCameraUsageDescription</key><string>Websites you allow can use the camera, for example for video calls.</string>
  <key>NSMicrophoneUsageDescription</key><string>Websites you allow can use the microphone, for example for video calls.</string>
  <key>NSSpeechRecognitionUsageDescription</key><string>Websites you allow can write down what you say, for example for dictation.</string>
  <key>NSLocationUsageDescription</key><string>Websites you allow can use your location, for example for maps.</string>
  <key>NSLocationWhenInUseUsageDescription</key><string>Websites you allow can use your location, for example for maps.</string>
  <key>NSBluetoothAlwaysUsageDescription</key><string>Valerie checks that the phone with your passkey is next to this Mac.</string>
  <key>CFBundleURLTypes</key>
  <array>
    <dict>
      <key>CFBundleURLName</key><string>Web site URL</string>
      <key>CFBundleURLSchemes</key><array><string>http</string><string>https</string></array>
    </dict>
    <dict>
      <key>CFBundleURLName</key><string>Valerie</string>
      <key>CFBundleURLSchemes</key><array><string>valerie</string></array>
    </dict>
  </array>
  <key>CFBundleDocumentTypes</key>
  <array>
    <dict>
      <key>CFBundleTypeName</key><string>HTML document</string>
      <key>CFBundleTypeRole</key><string>Viewer</string>
      <key>LSItemContentTypes</key><array><string>public.html</string><string>public.xhtml</string></array>
    </dict>
    <dict>
      <key>CFBundleTypeName</key><string>Markdown document</string>
      <key>CFBundleTypeRole</key><string>Editor</string>
      <key>LSHandlerRank</key><string>Alternate</string>
      <key>LSItemContentTypes</key><array><string>net.daringfireball.markdown</string></array>
    </dict>
  </array>
  <key>UTImportedTypeDeclarations</key>
  <array>
    <dict>
      <key>UTTypeIdentifier</key><string>net.daringfireball.markdown</string>
      <key>UTTypeDescription</key><string>Markdown document</string>
      <key>UTTypeConformsTo</key><array><string>public.plain-text</string></array>
      <key>UTTypeTagSpecification</key>
      <dict>
        <key>public.filename-extension</key><array><string>md</string><string>markdown</string><string>mdown</string><string>mkd</string><string>mkdn</string></array>
        <key>public.mime-type</key><array><string>text/markdown</string></array>
      </dict>
    </dict>
  </array>
</dict>
</plist>
PLIST
# ---- Signing ---------------------------------------------------------------------------------------------------
# Picks the best certificate in your keychain (override with VALERIE_SIGN_IDENTITY):
#   Developer ID Application (paid account; can be notarized and shared) > Valerie Release (the key releases are
#   signed with, so updates keep camera, microphone and keychain permissions; trusted for code signing once) >
#   Apple Development (free account; runs on your Mac) > ad-hoc (no account).
IDENTITY="${VALERIE_SIGN_IDENTITY:-}"
if [ -z "$IDENTITY" ]; then
  IDENTITIES=$(security find-identity -v -p codesigning 2>/dev/null || true)
  IDENTITY=$(echo "$IDENTITIES" | grep -o '"Developer ID Application: [^"]*"' | head -1 | tr -d '"' || true)
  [ -z "$IDENTITY" ] && IDENTITY=$(echo "$IDENTITIES" | grep -o '"Valerie Release"' | head -1 | tr -d '"' || true)
  [ -z "$IDENTITY" ] && IDENTITY=$(echo "$IDENTITIES" | grep -o '"Apple Development: [^"]*"' | head -1 | tr -d '"' || true)
fi
# Apple's certificates get a secure timestamp; Valerie's own release key pins its requirement to that one certificate
# (the updater checks updates against it, see src/update.rs).
SIGN_ARGS=(--timestamp)
# VALERIE_SIGN_KEYCHAIN: look for the certificate only in this keychain (for test builds from a throwaway keychain).
[ -n "${VALERIE_SIGN_KEYCHAIN:-}" ] && SIGN_ARGS+=(--keychain "$VALERIE_SIGN_KEYCHAIN")
if [ -n "$IDENTITY" ] && [[ "$IDENTITY" != Developer\ ID* ]] && [[ "$IDENTITY" != Apple\ Development* ]]; then
  HASH=$(security find-certificate -c "$IDENTITY" -Z 2>/dev/null | awk '/SHA-1 hash:/ {print $3; exit}')
  SIGN_ARGS=(--timestamp=none --requirements="=designated => identifier \"dev.valerie.browser\" and certificate leaf = H\"$HASH\"")
fi

# Developer ID builds carry Apple's provisioning profile (assets/Valerie.provisionprofile, team 69JL3L3WVB, valid to
# 2044), which lets Valerie use the modern keychain: no password prompts, and iCloud Keychain sync. macOS refuses to
# launch an app claiming these entitlements without a matching profile, so other signers never get them. The passkey
# entitlement is added only when the profile grants it (VALERIE_PROVISIONING_PROFILE picks another profile).
ENTITLEMENTS=$(mktemp -t valerie-entitlements).plist
cp assets/Valerie.entitlements "$ENTITLEMENTS"
PROFILE="${VALERIE_PROVISIONING_PROFILE:-assets/Valerie.provisionprofile}"
if [[ "$IDENTITY" == Developer\ ID* ]] && [ -f "$PROFILE" ] && [ -z "${VALERIE_NO_PROFILE:-}" ]; then
  cp "$PROFILE" "$APP/Contents/embedded.provisionprofile"
  GRANTED=$(mktemp -t valerie-profile).plist
  security cms -D -i "$PROFILE" | plutil -extract Entitlements xml1 -o "$GRANTED" -
  APP_ID=$(/usr/libexec/PlistBuddy -c "Print :com.apple.application-identifier" "$GRANTED")
  /usr/libexec/PlistBuddy -c "Add :com.apple.application-identifier string $APP_ID" \
    -c "Add :com.apple.developer.team-identifier string ${APP_ID%%.*}" \
    -c "Add :keychain-access-groups array" -c "Add :keychain-access-groups:0 string $APP_ID" "$ENTITLEMENTS"
  if /usr/libexec/PlistBuddy -c "Print :com.apple.developer.web-browser.public-key-credential" "$GRANTED" >/dev/null 2>&1; then
    /usr/libexec/PlistBuddy -c "Add :com.apple.developer.web-browser.public-key-credential bool true" "$ENTITLEMENTS"
    echo "Passkeys: entitlement added"
  fi
  echo "Provisioning profile: $PROFILE ($APP_ID)"
fi

# The small app that carries agents' requests to your iPhone (src/phone_asks.rs) and sync (src/cloud_icloud.rs) through iCloud. Its iCloud permission needs a
# profile of its own, so it's a separate app: macOS refuses to open an app whose permissions don't fit its profile, and this way
# that could never be Valerie itself. Only in Developer ID builds; without it Valerie asks on the computer alone.
PHONE_PROFILE="${VALERIE_PHONE_PROFILE:-assets/ValeriePhone.provisionprofile}"
if [[ "$IDENTITY" == Developer\ ID* ]] && [ -f "$PHONE_PROFILE" ] && [ -z "${VALERIE_NO_PROFILE:-}" ]; then
  PHONE="$APP/Contents/Helpers/ValeriePhone.app"
  mkdir -p "$PHONE/Contents/MacOS"
  SLICES=()
  for ARCH in $(lipo -archs "$APP/Contents/MacOS/valerie"); do
    xcrun swiftc -swift-version 6 -O -target "$ARCH-apple-macos14.0" -o "target/valerie-phone-$ARCH" mac/phone-helper/main.swift ios/ValerieKit/Sources/ValerieCore/CloudFiles.swift
    SLICES+=("target/valerie-phone-$ARCH")
  done
  lipo -create -output "$PHONE/Contents/MacOS/valerie-phone" "${SLICES[@]}"
  sed "s/@VERSION@/$VERSION/g" mac/phone-helper/Info.plist > "$PHONE/Contents/Info.plist"
  cp "$PHONE_PROFILE" "$PHONE/Contents/embedded.provisionprofile"
  codesign --force --options runtime "${SIGN_ARGS[@]}" --entitlements mac/phone-helper/entitlements.plist --sign "$IDENTITY" "$PHONE"
  echo "iCloud helper: added"
fi

if [ -n "$IDENTITY" ]; then
  codesign --force --options runtime "${SIGN_ARGS[@]}" --entitlements "$ENTITLEMENTS" --sign "$IDENTITY" "$APP/Contents/MacOS/valerie"
  codesign --force --options runtime "${SIGN_ARGS[@]}" --entitlements "$ENTITLEMENTS" --sign "$IDENTITY" "$APP"
  echo "Signed with: $IDENTITY"
else
  codesign --force --sign - "$APP" >/dev/null 2>&1 || true
  echo "Signed ad-hoc (no Apple certificate found; see README > Signing)"
  if security find-identity -p codesigning 2>/dev/null | grep -q '"Apple Development\|"Developer ID'; then
    echo "  You have a certificate macOS doesn't trust yet: install Apple's WWDR G3 intermediate,"
    echo "  https://www.apple.com/certificateauthority/AppleWWDRCAG3.cer (double-click it), then run this again."
  fi
fi
codesign --verify --deep --strict "$APP" && echo "Signature verified"

# ---- Notarization (Developer ID only) ----------------------------------------------------------------------------
# One of: VALERIE_NOTARY_PROFILE (saved once with `xcrun notarytool store-credentials valerie ...`); an App Store
# Connect API key (VALERIE_NOTARY_KEY = the .p8 file, VALERIE_NOTARY_KEY_ID, VALERIE_NOTARY_ISSUER); or an Apple ID
# with an app-specific password (VALERIE_NOTARY_APPLE_ID, VALERIE_NOTARY_PASSWORD, VALERIE_NOTARY_TEAM).
NOTARY=()
if [ -n "${VALERIE_NOTARY_PROFILE:-}" ]; then NOTARY=(--keychain-profile "$VALERIE_NOTARY_PROFILE")
elif [ -n "${VALERIE_NOTARY_KEY:-}" ]; then NOTARY=(--key "$VALERIE_NOTARY_KEY" --key-id "$VALERIE_NOTARY_KEY_ID" --issuer "$VALERIE_NOTARY_ISSUER")
elif [ -n "${VALERIE_NOTARY_APPLE_ID:-}" ]; then NOTARY=(--apple-id "$VALERIE_NOTARY_APPLE_ID" --password "$VALERIE_NOTARY_PASSWORD" --team-id "$VALERIE_NOTARY_TEAM")
fi
if [ ${#NOTARY[@]} -gt 0 ] && [[ "$IDENTITY" == Developer\ ID* ]]; then
  ZIP=target/Valerie-notarize.zip
  ditto -c -k --keepParent "$APP" "$ZIP"
  xcrun notarytool submit "$ZIP" "${NOTARY[@]}" --wait --timeout 30m
  xcrun stapler staple "$APP"
  rm -f "$ZIP"
  spctl --assess --type execute --verbose "$APP"
fi
echo "Built $APP. Move it to /Applications, then pick Valerie in System Settings > Desktop & Dock > Default web browser."
