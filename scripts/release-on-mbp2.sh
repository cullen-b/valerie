#!/usr/bin/env bash
# Release main when GitHub has no free Macs: tests and compiles both halves on mbp2, then hands them to release.yml, which
# still signs, notarizes, opens the app on macOS 26 and 15, and publishes.
#   scripts/release-on-mbp2.sh            build what's on origin/main and start the release
#   scripts/release-on-mbp2.sh --build    only build; prints the folder with the two binaries
set -euo pipefail
cd "$(dirname "$0")/.."
# The macOS SDK that GitHub's builds use: apps behave differently depending on the SDK they were built with.
SDK="${VALERIE_SDK:-/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk}"
[ -d "$SDK" ] || { echo "No SDK at $SDK (set VALERIE_SDK)" >&2; exit 1; }

git fetch -q origin main
SHA=$(git rev-parse origin/main)
VERSION="$(git show "$SHA:Cargo.toml" | grep -m1 '^version' | cut -d'"' -f2 | cut -d. -f1-2).$(git rev-list --count "$SHA")"
WORK=$(mktemp -d -t valerie-release)
[ "${1:-}" = --build ] || trap 'rm -rf "$WORK"' EXIT
echo "Valerie $VERSION (${SHA:0:7}) on mbp2"

# From the commit, not the shared folder, which can hold other agents' unfinished edits.
git archive "$SHA" | tar -x -C "$WORK"
mkdir "$WORK/release-sdk" && cp -R "$SDK/" "$WORK/release-sdk/MacOSX.sdk"
cat > "$WORK/build-release.sh" <<BUILD
set -euo pipefail
export VALERIE_VERSION=$VERSION VALERIE_BUILD=${SHA:0:7} SDKROOT="\$PWD/release-sdk/MacOSX.sdk"
# A toolchain of its own, deleted with this folder, so nothing is installed on mbp2.
export RUSTUP_HOME="\$PWD/release-rustup" RUSTUP_TOOLCHAIN=stable
rustup toolchain install stable --profile minimal --target aarch64-apple-darwin,x86_64-apple-darwin
cargo test --locked
for t in aarch64-apple-darwin x86_64-apple-darwin; do
  cargo build --release --locked --target \$t
  mkdir -p bins/bin-\$t && cp target/\$t/release/valerie bins/bin-\$t/valerie
done
BUILD
(cd "$WORK" && mbp2 --pull bins bash build-release.sh)

for t in aarch64-apple-darwin:arm64 x86_64-apple-darwin:x86_64; do
  f="$WORK/bins/bin-${t%%:*}/valerie"
  [ "$(lipo -archs "$f")" = "${t##*:}" ] || { echo "$f isn't ${t##*:}" >&2; exit 1; }
  vtool -show-build "$f" | grep -E '^ *(sdk|minos|version) '
done
if [ "${1:-}" = --build ]; then echo "$WORK/bins"; exit 0; fi

git fetch -q origin main
[ "$(git rev-parse origin/main)" = "$SHA" ] || { echo "main moved on while this was building: run it again" >&2; exit 75; }
tar -czf "$WORK/bins.tar.gz" -C "$WORK/bins" .
gh release delete "bins-$SHA" --yes 2>/dev/null || true
gh release create "bins-$SHA" "$WORK/bins.tar.gz" --draft --target "$SHA" --title "Binaries for $VERSION" --notes "Built on mbp2 for release.yml, which deletes this."
gh workflow run release.yml --ref main -f prebuilt=true -f packaging_runner=macos-26-intel
echo "Started: gh run list --workflow release.yml"
