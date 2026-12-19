#!/bin/zsh
# Makes the phone's icon from assets/icon.svg: the same drawing, filling the square (iOS rounds the corners itself).
set -euo pipefail
cd "${0:A:h}/../.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
sed -e 's/viewBox="0 0 1024 1024"/viewBox="100 100 824 824"/' -e 's/ rx="185"//' -e '/stroke-opacity="0.08"/d' -e 's/<g filter="url(#shadow)">/<g>/' assets/icon.svg > "$work/icon.svg"
sips -s format png "$work/icon.svg" --out "$work/icon.png" >/dev/null
magick "$work/icon.png" -background '#232846' -alpha remove -alpha off -resize 1024x1024 -strip ios/Valerie/Assets.xcassets/AppIcon.appiconset/icon.png
