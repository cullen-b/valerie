#!/bin/sh
# Gets Valerie ready for TestFlight, and sends it only when told to.
#   ios/scripts/testflight.sh archive                 a Release archive; nothing is uploaded
#   ios/scripts/testflight.sh upload --yes-upload     signs that archive for the App Store and uploads it to App Store Connect
# Uploading needs an app record for dev.valerie.browser in App Store Connect first (see "TestFlight" in ios/README.md).
set -eu
BUILD="$HOME/Library/Caches/valerie-ios-phone"
ARCHIVE="$BUILD/Valerie.xcarchive"
cd "$(dirname "$0")/.."

case "${1:-}" in
archive)
    number=$(git rev-list --count HEAD) # App Store Connect takes each build number once
    mkdir -p "$BUILD"
    rm -rf "$ARCHIVE"
    $(command -v lowpri || true) xcodebuild -project Valerie.xcodeproj -scheme Valerie -configuration Release -destination generic/platform=iOS \
        -derivedDataPath "$BUILD" -archivePath "$ARCHIVE" -allowProvisioningUpdates CURRENT_PROJECT_VERSION="$number" archive >"$BUILD/archive.log" 2>&1 || {
        grep -E "error: " "$BUILD/archive.log" | sort -u | head -5 >&2
        echo "The archive failed. The whole log is in $BUILD/archive.log" >&2
        exit 1
    }
    echo "Archived build $number: $ARCHIVE"
    ;;
upload)
    [ "${2:-}" = --yes-upload ] || { echo "This sends Valerie to Apple. If you mean it, run: $0 upload --yes-upload" >&2; exit 2; }
    [ -d "$ARCHIVE" ] || { echo "There is no archive yet. Run: $0 archive" >&2; exit 1; }
    # Internal only: people on the team can test it at once, without Apple reviewing it, and it can never go to the App Store.
    cat >"$BUILD/upload.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>method</key><string>app-store-connect</string>
<key>destination</key><string>upload</string>
<key>teamID</key><string>69JL3L3WVB</string>
<key>signingStyle</key><string>automatic</string>
<key>manageAppVersionAndBuildNumber</key><false/>
<key>testFlightInternalTestingOnly</key><true/>
</dict></plist>
PLIST
    # The system's own rsync first: Xcode's copy step fails ("Copy failed") when another rsync, such as Homebrew's, answers.
    PATH="/usr/bin:/bin:/usr/sbin:/sbin" xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportOptionsPlist "$BUILD/upload.plist" -exportPath "$BUILD/upload" -allowProvisioningUpdates
    ;;
*)
    sed -n '2,5s/^# \{0,1\}//p' "$0" >&2
    exit 2
    ;;
esac
