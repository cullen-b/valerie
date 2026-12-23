#!/bin/sh
# Gets Valerie ready for TestFlight, and sends it only when told to.
#   ios/scripts/testflight.sh archive [commit]             a Release archive of that commit (default: HEAD); nothing is uploaded
#   ios/scripts/testflight.sh upload --yes-upload          signs that archive for the App Store and uploads it to App Store Connect
#   ios/scripts/testflight.sh ship --yes-upload [commit]   both, and says how long each took
# TESTFLIGHT_EXTERNAL=1 before upload or ship makes a build that external groups and the public link can get too (after Beta App Review).
# Uploading needs an app record for dev.valerie.browser in App Store Connect first (see "TestFlight" in ios/README.md).
set -eu
BUILD="$HOME/Library/Caches/valerie-ios-phone"
ARCHIVE="$BUILD/Valerie.xcarchive"
SRC="$BUILD/src" # a clean copy of the commit, kept between builds
cd "$(dirname "$0")/../.."

archive() {
    rev=$(git rev-parse --short "${1:-HEAD}")
    number=$(git rev-list --count "$rev") # App Store Connect takes each build number once
    # The commit and not the folder: unfinished edits stay out, and the folder may change while this builds.
    rm -rf "$SRC.new" "$ARCHIVE"
    mkdir -p "$SRC.new" "$SRC/ios"
    git archive "$rev" ios | tar -x -C "$SRC.new"
    # By content, so that only changed files get a new time and the build compiles only those.
    /usr/bin/rsync -a -c --delete "$SRC.new/ios/" "$SRC/ios/"
    rm -rf "$SRC.new"
    if [ -x "$SRC/ios/scripts/build-vpn.sh" ]; then "$SRC/ios/scripts/build-vpn.sh" >"$BUILD/vpn.log" 2>&1 || { tail -5 "$BUILD/vpn.log" >&2; echo "Building ios/vpn failed. The whole log is in $BUILD/vpn.log" >&2; exit 1; }; fi
    # An archive always starts from nothing; the compile cache gives it back what it compiled before from the same sources.
    (cd "$SRC/ios" && $(command -v lowpri || true) xcodebuild -project Valerie.xcodeproj -scheme Valerie -configuration Release -destination generic/platform=iOS \
        -derivedDataPath "$BUILD" -archivePath "$ARCHIVE" -allowProvisioningUpdates CURRENT_PROJECT_VERSION="$number" COMPILATION_CACHE_ENABLE_CACHING=YES \
        archive >"$BUILD/archive.log" 2>&1) || {
        grep -E "error: " "$BUILD/archive.log" | sort -u | head -5 >&2
        echo "The archive failed. The whole log is in $BUILD/archive.log" >&2
        exit 1
    }
    # Apple's model may not cost anything at launch: its framework is in the app, and the app itself links neither.
    app="$ARCHIVE/Products/Applications/Valerie.app"
    if xcrun otool -L "$app/Valerie" | grep -E "FoundationModels|ValerieModel" >&2 || [ ! -e "$app/Frameworks/ValerieModel.framework/ValerieModel" ]; then
        echo "The app has to carry ValerieModel.framework without linking it or FoundationModels (see ios/README.md)." >&2
        exit 1
    fi
    echo "Archived build $number ($rev): $ARCHIVE"
}

upload() {
    [ -d "$ARCHIVE" ] || { echo "There is no archive yet. Run: $0 archive" >&2; exit 1; }
    # Internal only: people on the team can test it at once, without Apple reviewing it, and it can never go to the App Store.
    internal=true
    [ "${TESTFLIGHT_EXTERNAL:-}" = 1 ] && internal=false
    cat >"$BUILD/upload.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>method</key><string>app-store-connect</string>
<key>destination</key><string>upload</string>
<key>teamID</key><string>69JL3L3WVB</string>
<key>signingStyle</key><string>automatic</string>
<key>manageAppVersionAndBuildNumber</key><false/>
<key>testFlightInternalTestingOnly</key><$internal/>
</dict></plist>
PLIST
    # The system's own rsync first: Xcode's copy step fails ("Copy failed") when another rsync, such as Homebrew's, answers.
    PATH="/usr/bin:/bin:/usr/sbin:/sbin" xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportOptionsPlist "$BUILD/upload.plist" -exportPath "$BUILD/upload" -allowProvisioningUpdates
}

yes_upload() {
    [ "${1:-}" = --yes-upload ] || { echo "This sends Valerie to Apple. If you mean it, run: $0 $2 --yes-upload" >&2; exit 2; }
}

case "${1:-}" in
archive)
    archive "${2:-}"
    ;;
upload)
    yes_upload "${2:-}" upload
    upload
    ;;
ship)
    yes_upload "${2:-}" ship
    began=$(date +%s)
    archive "${3:-}"
    built=$(date +%s)
    upload >"$BUILD/upload.log" 2>&1 || { tail -20 "$BUILD/upload.log" >&2; echo "The upload failed. The whole log is in $BUILD/upload.log" >&2; exit 1; }
    echo "Uploaded. Archive $((built - began))s (with any wait for a free processor), upload $(($(date +%s) - built))s. Apple then takes a few minutes before TestFlight offers it."
    ;;
*)
    sed -n '2,6s/^# \{0,1\}//p' "$0" >&2
    exit 2
    ;;
esac
