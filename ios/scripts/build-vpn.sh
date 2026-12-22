#!/bin/sh
# Puts ios/vpn (Tailscale inside Valerie) where the app's package looks for it: ios/ValerieKit/Vendor/ValerieVPN.xcframework.
# The scripts that build the app run this first. It only builds when something in ios/vpn changed; otherwise it copies the last one.
#   ios/scripts/build-vpn.sh             for iPhone, iPad and their simulators on Apple silicon
#   ios/scripts/build-vpn.sh --licenses  also writes the licenses of everything in it, which the app shows
#   ios/scripts/build-vpn.sh --testnet <file>  only the test network for VPNTests, a program for this Mac
#   ios/scripts/build-vpn.sh --mac    only a library and the test network for this Mac, in ios/vpn/build/mac
# Needs Xcode. It fetches the Go compiler into a cache folder and installs nothing.
set -eu
GO_VERSION=1.27.5
GO_SHA256=fc3e42ad253316ca380b8c79650e5949a2070035240bcba14020400eef19d2b0
cd "$(dirname "$0")/../vpn"
CACHE="$HOME/Library/Caches/valerie-go"
GO="$CACHE/$GO_VERSION/go/bin/go"
VENDOR=../ValerieKit/Vendor
MADE="$CACHE/made/$(cat vpn.go go.mod go.sum ValerieVPN.h module.modulemap ../scripts/build-vpn.sh | shasum -a 256 | cut -c1-16)"

deliver() {
    mkdir -p "$VENDOR"
    rm -rf "$VENDOR/ValerieVPN.xcframework"
    cp -Rpc "$MADE/ValerieVPN.xcframework" "$VENDOR/"
}
if [ -z "${1:-}" ] && [ -d "$MADE/ValerieVPN.xcframework" ]; then deliver; exit 0; fi

if [ ! -x "$GO" ]; then
    mkdir -p "$CACHE/$GO_VERSION"
    curl -fsSL "https://go.dev/dl/go$GO_VERSION.darwin-arm64.tar.gz" -o "$CACHE/go.tar.gz"
    echo "$GO_SHA256  $CACHE/go.tar.gz" | shasum -a 256 -c - >/dev/null || { rm -f "$CACHE/go.tar.gz"; echo "The Go download doesn't match its checksum." >&2; exit 1; }
    tar -xzf "$CACHE/go.tar.gz" -C "$CACHE/$GO_VERSION"
    rm -f "$CACHE/go.tar.gz"
fi
export GOPATH="$CACHE/path" GOCACHE="$CACHE/build" GOTOOLCHAIN=local GOFLAGS=-mod=readonly CGO_ENABLED=1
# Parts of Tailscale that a browser has no use for.
TAGS=ts_omit_aws,ts_omit_kube,ts_omit_ssh,ts_omit_bird,ts_omit_tap,ts_omit_systray,ts_omit_completion,ts_omit_webclient,ts_omit_taildrop,ts_omit_tpm,ts_omit_capture,ts_omit_logtail,ts_omit_drive,ts_omit_relayserver,ts_omit_wakeonlan,ts_omit_desktop_sessions
if [ "${1:-}" = --testnet ]; then exec "$GO" build -trimpath -o "$2" ./testnet; fi
if [ "${1:-}" = --mac ]; then
    rm -rf build/mac; mkdir -p build/mac
    export CGO_CFLAGS=-mmacos-version-min=14.0 CGO_LDFLAGS=-mmacos-version-min=14.0 MACOSX_DEPLOYMENT_TARGET=14.0
    "$GO" build -trimpath -tags "$TAGS" -buildmode=c-archive -o build/mac/libValerieVPN.a .
    "$GO" build -trimpath -o build/mac/testnet ./testnet
    exit 0
fi

if [ "${1:-}" = --licenses ]; then
    {
        echo "Tailscale inside Valerie is built from these open-source projects."
        GOOS=ios GOARCH=arm64 "$GO" list -tags "ios,$TAGS" -deps -f '{{with .Module}}{{if not .Main}}{{.Path}} {{.Version}} {{.Dir}}{{end}}{{end}}' . | sort -u | while read -r path version dir; do
            printf '\n\n==== %s %s ====\n' "$path" "$version"
            found=$(find "$dir" -maxdepth 1 -type f \( -iname 'LICENSE*' -o -iname 'COPYING*' -o -iname 'NOTICE*' \) | sort)
            [ -n "$found" ] || { echo "no license file: $path" >&2; exit 1; }
            for f in $found; do echo; cat "$f"; done
        done
        printf '\n\n==== The Go programming language %s ====\n\n' "$GO_VERSION"
        cat "$CACHE/$GO_VERSION/go/LICENSE"
    } >../ValerieKit/Sources/ValerieUI/Resources/vpn-licenses.txt
fi

archive() { # folder, sdk, target
    mkdir -p "$WORK/$1/Headers"
    printf '#!/bin/sh\nexec xcrun -sdk %s clang -target %s "$@"\n' "$2" "$3" >"$WORK/$1/cc"
    chmod +x "$WORK/$1/cc"
    GOOS=ios GOARCH=arm64 CC="$WORK/$1/cc" $(command -v lowpri || true) "$GO" build -trimpath -ldflags "-s -w" -tags "ios,$TAGS" -buildmode=c-archive -o "$WORK/$1/libValerieVPN.a" .
    cp ValerieVPN.h module.modulemap "$WORK/$1/Headers/"
}
mkdir -p "$CACHE/made"
WORK=$(mktemp -d "$CACHE/made/work.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
archive device iphoneos arm64-apple-ios17.0
archive simulator iphonesimulator arm64-apple-ios17.0-simulator
xcodebuild -create-xcframework -library "$WORK/device/libValerieVPN.a" -headers "$WORK/device/Headers" \
    -library "$WORK/simulator/libValerieVPN.a" -headers "$WORK/simulator/Headers" -output "$WORK/out/ValerieVPN.xcframework" >/dev/null
rm -rf "$MADE"
mv "$WORK/out" "$MADE"
deliver
