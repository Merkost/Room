# Mac App Store listing

Draft for version 1.5.0. Name, subtitle, keywords, description and screenshots change only with a new version; **promotional text can change at any time**.

## Name

Room: Make Space

## Subtitle

Find large files & System Data

The name says what you get; the subtitle carries the two things people type when the Mac is full. No Mac app owns “System Data” in search today, and the screenshots answer both in frames two and three.

## Keywords

`storage,usage,treemap,map,folder,full,free,memory,ram,monitor,swap,cache,node,simulator,menu,ssd`

Commas, no spaces, nothing repeated from the name, subtitle or categories (Apple combines words across the three, so “large files”, “disk space” and “system data” are already covered). Apple searches the name, subtitle, keywords and categories, not the description. No app names or trademarks, Apple’s included (Xcode appears in a screenshot caption, not here). “cleaner” is left out on purpose: this edition moves only what you tick on the Disk Map or in Exact copies, and verified npm downloads, so the word would promise more than it does.

## Promotional text

See why your Mac is full. Map your folders, find large and forgotten files, make sense of System Data, and watch memory. No ads or in-app purchases.

## Description

Mac almost full? Room shows where the space went, so you can decide what stays.

It reads sizes in the folders you approve, draws them as a map, and never moves anything without your review.

SEE WHERE YOUR SPACE WENT
• Overview: free space, your goal, and what each kind of file takes.
• Where is my space: used space under names you know, including what macOS calls System Data and what Room can’t see.
• Disk Map: every folder is a room sized by the space it takes. The biggest things, and big files unchanged for months, are listed beside it. Step inside and open any of them in Finder.
• Look before you decide: press Space on a file for Quick Look, or drop a folder on Room to map it.
• Share a picture of your storage, with no names in it.

FOR DEVELOPERS
• Build folders in your projects, such as node_modules, target and .build.
• Simulators, Android images, Gradle storage and the folders AI tools keep.
• Everything here is shown with its size and left in place.

CLEAN WITH A WAY BACK
• Clean Up shows caches, old builds and big untouched files together.
• Tick files and folders on the Disk Map to move them to Trash, after a review.
• Room also moves npm downloads older than 30 days that pass a check on your Mac.
• You approve each folder for that review, then confirm the move.
• Exact copies compares local files in a folder you choose. Pick the copy to keep and move the others to Trash.
• History can put unchanged items back if their original locations are free. Room never empties Trash.

KEEP MEMORY IN VIEW
• Memory pressure, compression, swap and what uses the most.
• Free space or memory in your menu bar. Room never quits your apps.
• A Free Space widget, and Shortcuts actions for free space and Make room.

PRIVATE BY DESIGN
No account, no ads, no in-app purchases, and no data collected. On a Mac with Apple Intelligence ready, an optional on-device model can describe large folders. It sees names, sizes, dates and file types, never file contents.

Requires a Mac with Apple silicon running macOS 26 or later. In English.

## What’s New in 1.5.0

Find what grew, pick what goes, put it back.

What grew now works for your home folder. In 1.4 it never appeared.

• Tick files and folders on the Disk Map and move them to Trash after a review. Clean Up takes you there.
• Find exact copies in a folder you choose. Keep one and move the others to Trash.
• Put moved items back from History, one item or a whole receipt.
• See which folders grew this week and open them in Disk Map.
• If you stop a scan, Overview and History keep your last finished one.
• Press ⌘F to find things in Disk Map, Clean Up and History.
• Go to (⌘K) now offers Exact copies.
• See why Room keeps a folder.
• See what each project takes, and measure what a build adds.
• Make room picks a closer fit on the right disk.
• Retry the parts of a scan that need folder access.
• History separates estimates from measured free space.
• Where is my space now names Apple Intelligence models and simulator runtimes.
• A Free Space widget that follows Hide sizes.
• Shortcuts: ask how much space is free, or open Make room with a goal.
• Room checks that what it moves is still what it scanned.

## What’s New in 1.4.0

Find what grew and decide what stays.

• Press ⌘F to find things in Disk Map, Clean Up and History.
• See which folders grew this week and open them in Disk Map.
• Find exact copies in a folder you choose. Review them in Finder.
• Put back a single item from History.
• See why Room keeps a folder.
• See what each project takes, and measure what a build adds.
• Try Quick Refresh for repeat scans of larger folders.
• Make room picks a closer fit on the right disk.
• Retry the parts of a scan that need folder access.
• History separates estimates from measured free space.

## Direct release notes for 1.5.0

For the GitHub release, saved as the notes file that `release-direct.sh` takes. Direct users already have 1.4.0, so this lists only what is new for them.

What grew now works for your home folder. In 1.4 it never appeared. Your first comparison needs two scans with 1.5.0.

• Compare shows two sizes and no change for a folder Room couldn’t read in full on both dates, or one that shares a linked file with a place outside it. The same goes for a folder you scanned on its own since the earlier scan, and the folders above it.
• If you stop a scan, Overview and History keep your last finished one.
• Large files in Make room and Scan this folder again now work for your home folder.
• After moving a file or folder, Room checks what arrived in Trash.
• Room checks that what it moves is still what it scanned.
• Go to (⌘K) now offers Exact copies.
• Where is my space now names Apple Intelligence models and simulator runtimes.
• Shortcuts: ask how much space is free, open Make room with a goal, or open a screen.
• Full Disk Access is checked folder by folder, and Room names what it can’t see.

## Screenshots

Eight, in this order, from [`shots.json`](../scripts/store-media/shots.json). Black and white only, with large headlines that still read at search-result size. Light windows sit on black and dark windows on white; the colour is the app's own. No badges or callouts. The first frame leans its window back to catch the eye. Every other frame is flat and arranges words and picture its own way.

| # | Headline | Layout | Frame |
| --- | --- | --- | --- |
| 1 | Mac full? Make space. | Words above the leaning window | Black |
| 2 | Spot the space hogs. | Words beside the Biggest list | White |
| 3 | System Data, decoded. | Picture first, words below | Black |
| 4 | Forgot about these? | Close-up running off the edges | White |
| 5 | Your code is small. Your builds aren’t. | Small line, huge line, whole window | Black |
| 6 | Oops? Put it back. *Until you empty Trash.* | Words above and below the list | White |
| 7 | Flex your free space. | The picture fills the frame, with a small headline | Black |
| 8 | Space, at a glance. | Menu bar panel top right, words bottom left | White |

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
| Name | 16 | 30 characters |
| Subtitle | 30 | 30 characters |
| Keywords | 96 | 100 UTF-8 bytes |
| Promotional text | 148 | 170 characters |
| Description | 2,053 | 4,000 characters |
| What’s New | 1,112 | 4,000 characters |

[App Store search](https://developer.apple.com/app-store/search/) · [Product page](https://developer.apple.com/app-store/product-page/) · [App Review Guidelines](https://developer.apple.com/app-store/review/guidelines/#accurate-metadata)

## Capture Store media

Run from the repository root on an Apple silicon Mac running macOS 26 or later. The fixture linker uses SwiftBuild debug-test products and expects the Xcode 27.2 layout.

```sh
media_dir=$(mktemp -d "${TMPDIR:-/tmp}/room-store-media.XXXXXX")
zsh scripts/store-media/capture-all.zsh "$media_dir"
```

`capture-all.zsh` builds the fixture, captures every scene into `captures/`, and renders the eight 2880×1800 opaque sRGB listing screenshots into `screenshots/` from the [shot manifest](../scripts/store-media/shots.json). The developer frame is taken with Devices chosen, pressed by window position. Frames 2, 4, 6, 7 and 8 show a crop given as fractions of the capture, so check them and the developer frame after a layout change. Window capture needs an unlocked screen; each sample window comes to the front for a moment and captures itself, so no Screen Recording permission is needed. On a locked or headless Mac add `--render`: each window is drawn into a bitmap instead, which cannot hold Liquid Glass, so recapture the real windows before submitting a listing.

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
