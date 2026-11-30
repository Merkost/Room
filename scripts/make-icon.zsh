#!/bin/zsh
# Regenerates Resources/Room.icns and Resources/Room-1024.png from Resources/Room.icon, the Icon Composer
# document that the builds compile with actool. The .icns is the fallback for a build without actool.
set -euo pipefail
repo="${0:A:h:h}"
ictool="$(xcode-select -p)/../Applications/Icon Composer.app/Contents/Executables/ictool"
[[ -x $ictool ]] || { print -u2 "Icon Composer's ictool is missing: install Xcode 26 or later."; exit 1 }
work="$(mktemp -d "${TMPDIR:-/tmp}/room-icon.XXXXXX")"
trap 'rm -rf -- "$work"' EXIT
"$ictool" "$repo/Resources/Room.icon" --export-image --output-file "$work/full.png" \
    --platform macOS --rendition Default --width 512 --height 512 --scale 2 >/dev/null
# The macOS grid: an 824-pixel body with a 100-pixel margin in 1024.
sips -z 824 824 "$work/full.png" --out "$work/body.png" >/dev/null
sips -p 1024 1024 "$work/body.png" --out "$repo/Resources/Room-1024.png" >/dev/null
set=$work/Room.iconset
mkdir "$set"
for size in 16 32 128 256 512; do
    sips -z $size $size "$repo/Resources/Room-1024.png" --out "$set/icon_${size}x${size}.png" >/dev/null
    sips -z $((size * 2)) $((size * 2)) "$repo/Resources/Room-1024.png" --out "$set/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$set" -o "$repo/Resources/Room.icns"
print "Wrote Resources/Room.icns and Resources/Room-1024.png"
