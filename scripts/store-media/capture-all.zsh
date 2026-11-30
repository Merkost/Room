#!/bin/zsh
# Builds the Store fixture and captures every scene the listing and the website use.
#
#   window (default)  captures the real windows, Liquid Glass included. Needs an unlocked screen and
#                     Screen Recording access for the terminal.
#   --render          draws each window into a bitmap, for a locked or headless Mac. A bitmap cannot hold
#                     Liquid Glass, so a throwaway copy of the sources is built with bordered buttons.
set -euo pipefail

if [[ $# -lt 1 || ${1:-} == --help ]]; then
    print 'Usage: zsh scripts/store-media/capture-all.zsh <output-directory> [--render]'
    [[ ${1:-} == --help ]] && exit 0
    exit 2
fi
repo="${0:A:h:h:h}"
out="${1:A}"
mode="${2:-window}"
[[ $mode == window || $mode == --render ]] || { print -u2 "Unknown option: $mode"; exit 2 }
mkdir -p "$out/captures"
work="$(mktemp -d "${TMPDIR:-/tmp}/room-media-build.XXXXXX")"
# Neutral path: the review sheet and the Disk Map inspector can show it.
state="$(mktemp -d /private/tmp/room-media-state.XXXXXX)"
trap 'rm -rf -- "$work" "$state"' EXIT

sources="$repo"
if [[ $mode == --render ]]; then
    sources="$work/sources"
    mkdir -p "$sources"
    rsync -a --exclude .build --exclude .git "$repo/" "$sources/"
    sed -i '' -e 's/buttonStyle(\.glassProminent)/buttonStyle(.borderedProminent)/' -e 's/buttonStyle(\.glass)/buttonStyle(.bordered)/g' \
        "$sources/Sources/RoomApp/Design/RoomTokens.swift"
fi
zsh "$sources/scripts/store-media/build-fixture.zsh" "$work/fixture" >"$work/build.log" 2>&1 \
    || { grep -E "error" "$work/build.log" | head -20 >&2; exit 1 }
capture="$work/fixture/capture-window"
[[ $mode == window ]] && "$capture" preflight

shoot() {
    local name=$1; shift
    local png="$out/captures/$name.png"
    local pid
    rm -f "$png"
    if [[ $mode == --render ]]; then
        pid=$(zsh "$sources/scripts/store-media/launch-fixture.zsh" "$work/fixture" "$state" "$@" --shot "$png")
        for i in {1..160}; do kill -0 $pid 2>/dev/null || break; sleep 0.25; done
        kill $pid 2>/dev/null || true
    else
        pid=$(zsh "$sources/scripts/store-media/launch-fixture.zsh" "$work/fixture" "$state" "$@" --interactive)
        sleep 7
        local window=$("$capture" list $pid | awk 'NR == 1 {print $1}')
        local children=()
        [[ $name == caches-review ]] && children=(--include-child-windows)
        "$capture" png $pid $window "$png" $children
        kill $pid 2>/dev/null || true
    fi
    [[ -s $png ]] || { print -u2 "No capture for $name."; exit 1 }
    print -r -- "$name"
}

for scene in overview disk-map caches-review developer memory monitor history space; do shoot $scene $scene; done
for scene in overview disk-map developer memory history; do shoot $scene-narrow $scene --size 720x780; done

swift "$repo/scripts/store-media/render-screenshots.swift" "$out/captures" "$out/screenshots"
