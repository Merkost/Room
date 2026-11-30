# Mac App Store listing

For version 1.2.0. Name, subtitle, keywords, description and screenshots change only with a new version; **promotional text can change at any time**.

## Name

Room: Disk Space Analyzer

## Subtitle

Find large files & System Data

The two things people type when the Mac is full. No Mac app owns “System Data” in search today, and the screenshots answer both in frames two and three.

## Keywords

`storage,usage,treemap,map,folder,full,free,memory,ram,monitor,swap,cache,node,simulator,menu,ssd`

Commas, no spaces, nothing repeated from the name, subtitle or categories (Apple combines words across the three, so “large files”, “disk space” and “system data” are already covered). Apple searches the name, subtitle, keywords and categories, not the description. No app names or trademarks, Apple’s included (Xcode appears in a screenshot caption, not here). “cleaner” is left out on purpose: this edition moves only verified npm downloads, so the word would promise more than it does.

## Promotional text

Paste now, while 1.1.0 is live:

Running low on space? Map the folders you choose, find large files, check developer storage and watch memory from the menu bar. No ads or in-app purchases.

With 1.2.0:

See why your Mac is full. Map your folders, make sense of System Data, find large files, and keep an eye on memory. No ads or in-app purchases.

## Description

Mac almost full? Room shows where the space went, so you can decide what stays.

It reads sizes in the folders you approve, draws them as a map, and never moves anything without your review.

SEE WHERE YOUR SPACE WENT
• Overview: free space, your goal, and what each kind of file takes.
• Where is my space: used space under names you know, largest first, including what macOS calls System Data and what Room can’t explain.
• Disk Map: every folder is a room sized by the space it takes. Step inside to find large files and hidden items, and open them in Finder.

FOR DEVELOPERS
• Build folders in your projects, such as node_modules, target and .build.
• Simulators, Android images, Gradle storage and the folders AI tools keep.
• Everything here is shown with its size and left in place.

CLEAN WITH A WAY BACK
• This edition moves one thing to Trash: npm downloads older than 30 days that pass a check on your Mac.
• You approve the exact folders first.
• History puts items back until you empty Trash. Room never empties Trash.

KEEP MEMORY IN VIEW
• Memory pressure, compression, swap and what uses the most.
• Free space or memory in your menu bar. Room never quits your apps.

PRIVATE BY DESIGN
No account, no ads, no in-app purchases, and no data collected. On a Mac with Apple Intelligence ready, an optional on-device model can describe large folders. It sees names, sizes, dates and file types, never file contents.

Requires a Mac with Apple silicon running macOS 26 or later. In English.

## What’s New in 1.2.0

A faster way to see where your space went.

• New bar along the bottom with every place and your next step.
• Where is my space: used space under familiar names, including System Data.
• Developer and Memory each fit on one screen. Developer finds build folders in many kinds of project.
• Disk Map can describe large folders, on your Mac.
• A clearer menu bar window with a ring that fills as your disk does.
• Cleanup checks each item again right before it moves.

## Screenshots

Seven, in this order, from [`shots.json`](../scripts/store-media/shots.json). Each frame makes one point in six words or fewer, in bold type with one phrase in a flat brand colour, so it still reads at search-result size. The first frame works alone: it carries the promise and three badges (free, private, nothing moves without you). Frames two and three answer the subtitle. A magnified callout makes the detail legible where the window alone would be too small.

| # | Eyebrow | Headline | Field |
| --- | --- | --- | --- |
| 1 | Disk space analyzer | See what’s **filling your Mac** | Teal |
| 2 | Where is my space | **System Data**, explained | Paper |
| 3 | Disk map | Find **large files** and folders | Developer cyan |
| 4 | For developers | Size up **Xcode and simulators** | Graphite |
| 5 | Safe cleanup | Moved it? **Put it back.** | Paper |
| 6 | Memory monitor | Know when **memory** runs tight | Media green |
| 7 | Menu bar | Free space, **always in view** | Teal |

Every headline carries one search phrase, in case the store reads caption text (reported by ASO firms since June 2025, not confirmed by Apple). Flat colours only, no gradients, all from `RoomDesignTokens.swift`.

## Product page links

| Field | Value |
| --- | --- |
| Marketing URL | https://room.merkost.com/ |
| Support URL | https://room.merkost.com/support/ |
| Privacy policy URL | https://room.merkost.com/privacy/ |

Primary category **Utilities**. Secondary category **Developer Tools**.

## Field lengths

| Field | Used | Limit |
| --- | ---: | ---: |
| Name | 25 | 30 characters |
| Subtitle | 30 | 30 characters |
| Keywords | 96 | 100 UTF-8 bytes |
| Promotional text (now) | 155 | 170 characters |
| Promotional text (1.2.0) | 143 | 170 characters |
| Description | 1,500 | 4,000 characters |
| What’s New | 465 | 4,000 characters |

[App Store search](https://developer.apple.com/app-store/search/) · [Product page](https://developer.apple.com/app-store/product-page/) · [App Review Guidelines](https://developer.apple.com/app-store/review/guidelines/#accurate-metadata)

## Capture Store media

Run from the repository root on an Apple silicon Mac running macOS 26 or later. The fixture linker uses SwiftBuild debug-test products and expects the Xcode 27.2 layout.

```sh
media_dir=$(mktemp -d "${TMPDIR:-/tmp}/room-store-media.XXXXXX")
zsh scripts/store-media/capture-all.zsh "$media_dir"
```

`capture-all.zsh` builds the fixture, captures every scene into `captures/`, and renders the seven 2880×1800 opaque sRGB listing screenshots into `screenshots/` from the [shot manifest](../scripts/store-media/shots.json). Window capture needs an unlocked screen; each sample window comes to the front for a moment and captures itself, so no Screen Recording permission is needed. On a locked or headless Mac add `--render`: each window is drawn into a bitmap instead, which cannot hold Liquid Glass, so recapture the real windows before submitting a listing.

The ad hoc signed fixture displays the Store UI with made-up storage, projects and memory history, and only cleanup the Store edition can do. It has a separate bundle identifier, writes its sample data under a neutral temporary folder because the review sheet shows sample paths, and rejects moves to Trash. The Monitor composition shows the native readout without the macOS menu bar anchor. [Apple screenshot specifications](https://developer.apple.com/help/app-store-connect/reference/app-information/screenshot-specifications/)

The video renderer below also needs Python 3.9 or later and FFmpeg with `ffprobe` and `libx264`. Build the fixture once and keep it for recordings:

```sh
build_dir=$(mktemp -d "${TMPDIR:-/tmp}/room-media-build.XXXXXX")
state_dir=$(mktemp -d /private/tmp/room-media-state.XXXXXX)
zsh scripts/store-media/build-fixture.zsh "$build_dir"
capture="$build_dir/capture-window"
"$capture" preflight
mkdir -p "$media_dir/recordings"
fixture_pid=$(zsh scripts/store-media/launch-fixture.zsh "$build_dir" "$state_dir" overview --interactive)
window_id=$("$capture" list "$fixture_pid" | awk 'NR == 1 {print $1}')
```

## Record and render previews

Launch the fixture with `--interactive` to bring it forward for a recording. Verify its window ID with `list`. Start recordings one at a time because overlapping sessions can interrupt macOS recording. The recorder fits the fixture window in a 1920×1080 frame and excludes system and microphone audio.

| Recording | Native footage |
| --- | --- |
| `overview.mov` | Hold Overview with its measured map. |
| `overview-map-interactive.mov` | Start in Overview, open Disk Map, step into Mobile Studio, then choose Largest 20. |
| `cache-review-interactive.mov` | Start on the populated Caches review and deselect two rows. Record with `--include-child-windows`. |
| `memory.mov` | Hold Memory with the sample pressure chart. |
| `monitor.mov` | Hold the Monitor fixture window with the disk, memory and cache readouts. |

```sh
"$capture" record "$fixture_pid" "$window_id" 24 "$media_dir/recordings/overview-map-interactive.mov"
python3 scripts/store-media/render-previews.py --recordings "$media_dir/recordings" --exports "$media_dir/previews"
python3 scripts/store-media/render-previews.py --verify "$media_dir"/previews/*.mov
```

The [preview edit sheet](../scripts/store-media/preview-edits.json) records the cuts for the captured takes. Adjust cut times for a new take with `--edit-sheet` and render an individual preview with `--only`. The renderer verifies progressive 1920×1080 H.264 High Level 4.0 at 30 fps with BT.709 and silent stereo AAC. It saves a five-second poster and a JSON report with the input and output hashes for each preview. Review the final frames for visible sample paths, UI changes and legibility before publishing. [Apple preview specifications](https://developer.apple.com/help/app-store-connect/reference/app-information/app-preview-specifications/)

Keep the source tools, manifests and caption copy in Git. Keep raw captures, generated media, local fixture state and certificate or signing artifacts in external build or release storage. Choose the final listing copy, assets, build and release timing in App Store Connect as a separate publisher step.
