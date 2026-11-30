#!/bin/zsh
# Turns captures into the website's images. Needs cwebp.
set -euo pipefail

if [[ $# -ne 2 || ${1:-} == --help ]]; then
    print 'Usage: zsh scripts/store-media/export-website.zsh <capture-directory> <store-screenshot-directory>'
    [[ ${1:-} == --help ]] && exit 0
    exit 2
fi
captures="${1:A}"
store="${2:A}"
assets="${0:A:h:h:h}/website/dist/assets"
mkdir -p "$assets/screens"

web() { cwebp -quiet -m 6 "$@" }
for name in overview disk-map developer memory history; do
    web -q 86 "$captures/$name.png" -o "$assets/screens/$name.webp"
    web -q 86 -resize 1180 0 "$captures/$name.png" -o "$assets/screens/$name-1180.webp"
done
# Phones get the app's narrow layout, trimmed to what the words beside it are about. x y width height, in pixels.
web -q 86 -crop 30 130 1540 1070 "$captures/overview-narrow.png" -o "$assets/screens/overview-phone.webp"
web -q 86 -crop 30 130 1540 1100 "$captures/disk-map-narrow.png" -o "$assets/screens/disk-map-phone.webp"
web -q 88 -crop 40 480 780 560 "$captures/developer-narrow.png" -o "$assets/screens/developer-phone.webp"
web -q 86 -crop 30 130 1540 1040 "$captures/memory-narrow.png" -o "$assets/screens/memory-phone.webp"
web -q 86 -crop 30 130 1540 1000 "$captures/history-narrow.png" -o "$assets/screens/history-phone.webp"
# The review sheet down to its folder approval, without the sample paths below it.
web -q 90 -crop 768 240 824 595 "$captures/caches-review.png" -o "$assets/screens/review.webp"
web -q 90 -crop 0 95 1120 1190 "$captures/space.png" -o "$assets/screens/space.webp"
web -q 92 -crop 0 50 640 664 "$captures/monitor.png" -o "$assets/screens/menu-bar.webp"
sips -s format jpeg -s formatOptions 82 -z 750 1200 "$store/01-overview.png" --out "$assets/share.jpg" >/dev/null
print -r -- "$assets"
