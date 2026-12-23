#!/usr/bin/env bash
# Build, sign, notarize and pack the Chromium component, and publish it as a release of its own (tag chromium-<version>, never
# "latest", so nobody's Valerie updates to it). Runs in .github/workflows/chromium.yml; needs an Apple silicon Mac.
#   scripts/release-chromium.sh             build and pack into target/chromium
#   scripts/release-chromium.sh --publish   and upload it with gh
# A change of ours without a new CEF needs a new version too: give "version" in chromium/version.json one more number (156.0.35.1).
# It ends by writing chromium/release.json. People are only offered the download once that file is committed and in a release of
# Valerie. Signing and notarizing use the same variables as scripts/bundle-macos.sh: VALERIE_SIGN_IDENTITY, VALERIE_NOTARY_KEY
# with _KEY_ID and _ISSUER, or VALERIE_NOTARY_APPLE_ID with _PASSWORD and _TEAM.
set -euo pipefail
cd "$(dirname "$0")/.."
OUT=target/chromium
APP="$OUT/Valerie Chromium.app"
VERSION=$(plutil -extract version raw -o - chromium/version.json)
REPO="${GITHUB_REPOSITORY:-cullen-b/valerie}"
[[ "${VALERIE_SIGN_IDENTITY:-}" == Developer\ ID* ]] || { echo "set VALERIE_SIGN_IDENTITY to the Developer ID certificate: Valerie installs nothing else" >&2; exit 1; }
if [ -n "${VALERIE_NOTARY_KEY:-}" ]; then NOTARY=(--key "$VALERIE_NOTARY_KEY" --key-id "$VALERIE_NOTARY_KEY_ID" --issuer "$VALERIE_NOTARY_ISSUER")
elif [ -n "${VALERIE_NOTARY_APPLE_ID:-}" ]; then NOTARY=(--apple-id "$VALERIE_NOTARY_APPLE_ID" --password "$VALERIE_NOTARY_PASSWORD" --team-id "$VALERIE_NOTARY_TEAM")
else echo "set VALERIE_NOTARY_KEY or VALERIE_NOTARY_APPLE_ID" >&2; exit 1; fi

scripts/build-chromium.sh "$OUT"

# The same question Valerie asks before it installs (SIGNED_BY_US in src/chromium.rs).
REQUIREMENT=$(sed -n 's/^const SIGNED_BY_US: &str = r#"\(.*\)"#;$/\1/p' src/chromium.rs)
[ -n "$REQUIREMENT" ] && codesign --verify --test-requirement="$REQUIREMENT" "$APP" || { echo "Valerie would refuse this signature" >&2; exit 1; }

ditto -c -k --keepParent "$APP" "$OUT/notarize.zip"
RESULT=$(xcrun notarytool submit "$OUT/notarize.zip" "${NOTARY[@]}" --wait --timeout 60m --output-format json)
rm -f "$OUT/notarize.zip"
if [ "$(plutil -extract status raw -o - - <<<"$RESULT")" != Accepted ]; then
  echo "$RESULT" >&2
  xcrun notarytool log "$(plutil -extract id raw -o - - <<<"$RESULT")" "${NOTARY[@]}" >&2 || true
  exit 1
fi
xcrun stapler staple "$APP"

FILE="valerie-chromium-$VERSION-arm64.tar.xz"
(cd "$OUT" && XZ_OPT=-9T0 tar -cJf "$FILE" "Valerie Chromium.app")
SHA256=$(shasum -a 256 "$OUT/$FILE" | cut -d' ' -f1)
TAG="chromium-$VERSION"
if [ "${1:-}" = --publish ]; then
  gh release create "$TAG" "$OUT/$FILE" --repo "$REPO" --prerelease --latest=false --title "Chromium $VERSION for Valerie" \
    --notes "The optional Chromium engine. Valerie downloads it when you first open a site in Chromium; there's nothing to do here."
fi
printf '{ "version": "%s", "url": "https://github.com/%s/releases/download/%s/%s", "sha256": "%s", "bytes": %s }\n' \
  "$VERSION" "$REPO" "$TAG" "$FILE" "$SHA256" "$(stat -f %z "$OUT/$FILE")" > chromium/release.json
echo "Commit chromium/release.json to offer it:"
cat chromium/release.json
