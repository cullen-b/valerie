#!/bin/zsh
# Makes the phone's icons from assets/icon.svg: the same drawing, filling the square (iOS rounds the corners itself), and the other colors you
# can pick in Settings (AppIcon-<name>, with a small picture of each for that list). The fun ones are drawings of their own, in ios/icons.
set -euo pipefail
cd "${0:A:h}/../.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
catalog=ios/Valerie/Assets.xcassets
sed -e 's/viewBox="0 0 1024 1024"/viewBox="100 100 824 824"/' -e 's/ rx="185"//' -e '/stroke-opacity="0.08"/d' -e 's/<g filter="url(#shadow)">/<g>/' assets/icon.svg > "$work/icon.svg"

# name, drawing, what is behind it
save() {
  local set=$catalog/AppIcon${1:+-$1}.appiconset small=$catalog/Icon-${1:-Night}.imageset
  sips -s format png "$2" --out "$work/now.png" >/dev/null
  mkdir -p "$set" "$small"
  magick "$work/now.png" -background "$3" -alpha remove -alpha off -resize 1024x1024 -strip "$set/icon.png"
  magick "$set/icon.png" -resize 192x192 -strip "$small/icon.png"
  echo '{
  "images" : [ { "filename" : "icon.png", "idiom" : "universal", "platform" : "ios", "size" : "1024x1024" } ],
  "info" : { "author" : "xcode", "version" : 1 }
}' > "$set/Contents.json"
  echo '{
  "images" : [ { "filename" : "icon.png", "idiom" : "universal" } ],
  "info" : { "author" : "xcode", "version" : 1 }
}' > "$small/Contents.json"
}
# name, then what the drawing's colors become: background from and to, glow, the V from and to, the dot
icon() {
  sed -e "s/#232846/$2/" -e "s/#3a2558/$3/" -e "s/#9d8cff/$4/g" -e "s/#ffffff/$5/" -e "s/#d9d3ff/$6/" -e "s/#ff7ab6/$7/" "$work/icon.svg" > "$work/now.svg"
  save "$1" "$work/now.svg" "$2"
}
icon ""    '#232846' '#3a2558' '#9d8cff' '#ffffff' '#d9d3ff' '#ff7ab6'
icon Paper '#faf7f2' '#ece4f4' '#c9bdf5' '#3b2f6b' '#5a4a9c' '#ff5fa5'
icon Ink   '#050507' '#17171c' '#4a4a55' '#ffffff' '#c9c9d2' '#ff7ab6'
icon Coral '#ff6f8f' '#ff9a5a' '#ffd27a' '#ffffff' '#fff1e4' '#5b2350'
icon Moss  '#0f3b36' '#1f5a3f' '#7fe0b0' '#f4fff8' '#c5f2d8' '#ffd166'
icon Sky        '#4fb4ff' '#8f9dff' '#d3f4ff' '#ffffff' '#eaf4ff' '#ffe066'
icon Butter     '#ffe27a' '#ffc94d' '#fff6cf' '#4a2c12' '#6d431c' '#ff5d5d'
icon Grape      '#5b1fb8' '#a32bd6' '#ff8df0' '#ffffff' '#f6dcff' '#b8ff5c'
icon Cherry     '#8f0f2e' '#c81e3f' '#ff7d6e' '#fff3ea' '#ffd3c9' '#7be08a'
icon Bubblegum  '#ffb3d9' '#ff8fc4' '#fff0c9' '#ffffff' '#fff0f8' '#3ec6e0'
for f in ios/icons/*.svg; do save "${f:t:r}" "$f" '#000000'; done
