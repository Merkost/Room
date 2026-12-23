<p align="center"><img src="Resources/Room-1024.png" width="112" alt="Room app icon"></p>

<h1 align="center">Room</h1>

<p align="center"><strong>See what fills your Mac, and decide what stays.</strong><br>Make space on your Mac. Storage and memory, native for macOS.</p>

<p align="center">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-000000?style=flat-square" alt="MIT license"></a>
  <a href="https://github.com/Merkost/Room/releases/latest"><img src="https://img.shields.io/github/v/release/Merkost/Room?style=flat-square&color=000000" alt="Latest release"></a>
  <img src="https://img.shields.io/badge/macOS-26%2B-000000?style=flat-square" alt="macOS 26 or later">
  <img src="https://img.shields.io/badge/Swift-6.2-000000?style=flat-square" alt="Swift 6.2">
</p>

<p align="center"><a href="#nothing-to-hide-walk-right-in"><img src="docs/media/open-source.svg" width="292" alt="Open source on GitHub. Walk right in."></a></p>

<p align="center"><a href="https://apps.apple.com/app/id6825292305"><img src="docs/media/mac-app-store-badge.svg" height="40" alt="Download on the Mac App Store"></a></p>

<p align="center"><a href="https://room.merkost.com/">Website</a> · <a href="https://room.merkost.com/guides/">Guides</a> · <a href="https://room.merkost.com/support/">Support</a> · <a href="https://room.merkost.com/privacy/">Privacy</a></p>

![Room's Overview on a sample Mac: free space, a goal, and what each kind of file takes](docs/media/overview.jpg)

Room reads sizes, draws them so you can follow the space to the folder, and moves nothing without a review. It runs on your Mac, needs no account, and has no ads or analytics.

## Nothing to hide. Walk right in.

Room looks through your Mac, so you should be able to look through Room. It is MIT licensed: read how it works, fork it, lift the treemap, borrow the careful move-to-Trash engine, ship something better.

Make yourself at home. The house rules are short:

- **Keep the copyright line.** That is the whole of the license's ask.
- **Bring your own name and icon.** Those stay ours, so nobody mistakes your build for Room.
- **Take the safety rules too.** If your fork moves files, review first, use Trash, and never empty it.

Found something that could be better? [Open an issue](https://github.com/Merkost/Room/issues) or send a pull request.

## What it does

This page describes Room 1.5.0. The Mac App Store and the [latest release on GitHub](https://github.com/Merkost/Room/releases/latest) may not have all of it yet, so check the version number there.

- **Overview** shows free space, what you can review, and any folders the scan missed. Open the change line to see which folders grew between finished scans of the same disk. This works for your home folder too, once you have two scans made with 1.5.0. If you stop a scan, Overview and History keep your last finished one. With disk-filling alerts on, the growth line lists what grew when free space dropped. When free space falls by 2 GB or more within the hour, Overview says so right away and links to Disk Map.
- **Disk Map** previews each folder’s largest contents and lists the biggest items. Rows say in words when a file is in iCloud and downloaded. **Expand map** gives the whole window to the map. **Scan again** can verify and reuse unchanged folders on repeat scans. **Folders → Full Scan** always measures everything again. [How refresh works](docs/MAP-REFRESH.md).
- **Compare** puts two finished scans of a folder side by side. A folder Room couldn’t read in full on both dates, or one that shares a linked file with a place outside it, shows its two sizes and no change. So does a folder you scanned on its own since the earlier scan, and the folders above it.
- **Find in Disk Map** opens with **⌘F** on a finished map. Search names and paths in the folder you’re viewing or across the whole map, narrow by size, file or folder, or click a room. Choose a match to open it on the map, then press **⌘F** to come back to your results; moving on in the map ends the search. Smaller items Room grouped under Other have no names, so Find can’t match them. Hide turns Find off. **Go to** (**⌘K**) ranks names the same way, and offers **Exact copies…**.
- **Clean Up** brings caches, old builds and large untouched files together. Circles select items for review. In the App Store edition, arrows open the Disk Map, where you tick old builds and large files. The ring breaks down your selection by size. A cache that came back quickly says when, like **Back within 2 days last time**. In the Direct edition, a Gradle build holds only the cache of its own version, so you can clear older ones while you work. Open a folder Room kept to see why.
- **Find in Clean Up** opens with **⌘F** after a scan. Search for an app, project, folder or file. Choose individual matches and see how much you’ve selected outside the results. In Rooms and Age, click a group of smaller places to search just those items. Press **Esc** to return. **Exact copies** compares files in a folder you choose and has its own **⌘F** search.
- **Developer** sizes build folders, simulators, Android images and tool storage. Pick a category and filter the list. The Direct edition also checks for identical worktree assets. **Details** shows each project's footprint: builds, dependencies, Xcode and Gradle storage, and what its worktrees could share. **Measure a build** compares folders before and after a build; Room remembers what it took and warns, in Developer and on Overview, when free space no longer covers it. In Direct, **Keep by project** lists projects whose dependencies you want to keep, including ones missing from the last scan. You can still clear their build outputs.
- **Memory** plots usage over time. Point at a reading to see the time, memory in use and pressure. In the Direct edition, tick apps, or your own tools such as dev servers in **In the background**, to ask them to quit after a review. Helpers inside an app, system processes and Room itself stay out of reach.
- **History** groups receipts by month. Press **⌘F** to find an item by name, original path or source. Restore one item or the eligible items on a receipt. If a newer file is in the way, choose **Location in use** to find the older copy in Trash. Click **Restored** to show a verified original in Finder. **What grew back?** needs two finished scans of the same folder after the move. A receipt says **Back within N days** when a later complete scan found a cache back, and Pick for me then tries it last.
- **Menu bar** shows free space or memory. Open **Review** to see the caches you selected in a current scan. If the scan is old or incomplete, the button opens Clean Up. Below your free-space goal, **Make room** opens Clean Up with that amount filled in.
- **Weekly alerts** in Direct are optional. In **Settings → Alerts**, choose **Cache growth**, **Free space lost**, or both. Choosing only free space skips the cache scan. The first check is silent.
- **Links** open a screen from a script, Shortcut or launcher. Try `room://developer`, `room://clean-up`, `room://disk-map`, `room://memory`, `room://history` or `room://overview`. Use `room://make-room?free=20` to open Clean Up with 20 GB as the free space you need. It ticks nothing and leaves your ongoing goal alone.
- **Shortcuts actions** let you ask Room how much space is free, open Clean Up with the free space you need, or open a screen. Find them under Room in the Shortcuts app, or ask Siri “How much space is free in Room”. While Hide sizes is on, it doesn’t say any sizes.
- **Free Space widget** (App Store edition) shows free space on the desktop or in Notification Center and opens Room when clicked. It follows Hide sizes.
- **Free space you need** in Clean Up takes the amount you want to have free. Type gigabytes or paste a size in MB, GB or TB, and **Pick for me** ticks what Room suggests until there’s enough. Old installers you downloaded can be among them, but never your other files or anything you unticked. If that falls short, Room shows what else could help, like big files, large iCloud downloads or, in Direct, **Share space**. Room checks each iCloud copy again before showing it in Finder. Only Finder’s **Remove Download** removes the local copy.
- **In the direct edition**, **One by one** goes through your big files one at a time. The link is in Clean Up, above those files. Choose **Trash** to tick a file for the review, **Later** to see it again next time, or **Keep** to skip it for six months. Apps you haven't opened shows apps macOS last recorded opening at least six months ago, or has no record of opening.

To measure a build, open **Developer → Projects → Details → Measure a build**. Choose a project and any tool folders to include, save a baseline, then build as usual. Return to **Details** and choose **Compare**. Room shows project changes separately from shared caches that other builds can also affect. The baseline stays in memory until reset, a new Developer scan, loss of access or quit.

On a Mac with Apple Intelligence ready, an on-device model can describe large folders. It sees names, sizes, dates and file types, never file contents, and it can never make something removable on its own say.

| | |
| --- | --- |
| ![The Disk Map on a sample home folder](docs/media/large-files.jpg) | ![The Developer screen on a sample Mac](docs/media/developer.jpg) |

Screenshots show made-up sample data.

## Editions

The App Store edition is sandboxed. The direct edition, [downloaded from GitHub](https://github.com/Merkost/Room/releases/latest) or built from this repository, can do more because it is not.

| | Mac App Store | Direct (GitHub or source) |
| --- | --- | --- |
| What can move to Trash | Files and folders you tick on the Disk Map, copies you pick in Exact copies, and npm downloads older than 30 days that pass a local SHA-512 check. You approve the folder each one is in, for that review only. | Files or folders you tick on the Disk Map, a wider cache catalog and project build folders, each after a review. |
| Developer | Reports sizes and leaves everything in place. | Also moves ticked build folders, including the ones in agents' worktrees, reviews finished Git worktrees, and shows commands for tools that clean themselves (Room never runs them). |
| Exact copies | Choose a keeper and select copies to move to Trash. You can also prefer a folder for this comparison. | Also share space between identical files on APFS. |
| Memory | Monitoring and suggestions. | Also a review for quitting ticked apps and your own background tools normally. Room asks each to stop once and never forces it. |
| Alerts | None. | Optional disk-filling, build readiness and weekly alerts. |
| Access | Folders you choose. | Your home folder; Full Disk Access is optional. |
| Updates | Through the App Store. | Room asks to check GitHub once a day, then offers each new release. Every update is signature-checked. |

In the Direct edition, **Developer → Worktrees** lets you move build folders out of the Git worktrees coding agents make, and leaves the worktree and your code where they are. Room looks in `~/.codex/worktrees`, `~/.claude/worktrees`, `~/.t3/worktrees`, `~/.grok/worktrees` and `~/.worktrees`, where `CODEX_HOME` and `CLAUDE_CONFIG_DIR` point inside your home folder, and in `.claude/worktrees` and `.worktrees` at the root of each repository it finds a project in. A folder is offered only when both are true: Git ignores it, and a project rule or a cache marker shows a tool made it. A folder that is in use, or was written in the last hour, waits. Nothing starts ticked.

## Keep every copy on less space

In the Direct edition, go to **Clean Up → Exact copies** and choose a folder. When Room finds eligible files, click **Share space…**. The review starts empty. Choose individual copies or use **Select all** for the groups shown by your search. The source stays in place. Each selected copy keeps its name and location and can be edited independently.

**Developer → Scan** and **Scan everything** check inactive Git worktrees automatically in the Direct edition. Room checks the managed locations `~/.t3/worktrees`, `~/.codex/worktrees`, `~/.claude/worktrees` and `~/.worktrees`, plus `.worktrees` and `.claude/worktrees` under discovered projects. Turn this check off in **Developer → Choose folders…**. You can also choose a worktrees shortcut in **Exact copies**.

The scan reads eligible tracked media and fonts locally. Room compares files at the same path with the same committed contents and checks for storage they can share on APFS. When it finds savings, Overview links to **Developer → Share space…**. The estimate stays separate from the build cleanup total.

Choose a project, a worktree or individual copies. In a long review, use **Filter copies** to narrow the list. **Select matches** only selects the visible results. Room asks you to reveal any hidden selections before sharing. Nothing changes until you confirm. After sharing some copies, Room rechecks the rest.

Close the files before sharing. APFS shares identical data until a copy changes. Selected files get new file IDs, so some aliases may need relinking. Room reports how much data is now shared. Snapshots can delay changes in free space. If Room quits partway through a file, the next launch removes the hidden copy it was using, but only when that copy matches the file exactly. Otherwise Overview says so and shows the copy in Finder, so you keep the version you want.

## How Room keeps your files safe

Nothing you pick is ever deleted. It moves to Trash, and Room never empties it.

Share space replaces one of two identical files with a copy that uses the same storage, after checking that they match. Share space is in the direct edition only.

- Disk Map reads metadata. Exact copies and the Developer worktree check read file contents to compare them. Room checks selected copies again before sharing space. Searches use the names already scanned. Hashes, queries and keeper choices stay in memory.
- Nothing moves without a review that names what will move and what it costs.
- Shared blocks, open files and snapshots can delay or reduce the space you get back after you empty Trash.
- Items are checked again immediately before they move, and anything newly risky is refused.
- Restore checks the item in Trash and both folders. A newer file stays in place. New cache, folder and worktree receipts record which Trash directory received the move. If that folder changes, Room leaves the item alone and keeps any worktree recovery lock.

## Build and test

You need an Apple silicon Mac with macOS 26 or later and Xcode with Swift 6.2 or later.

```sh
git clone https://github.com/Merkost/Room.git
cd Room
swift build
```

Build a local, ad hoc signed app bundle:

```sh
./scripts/build.sh "$PWD/.build/Room.app"               # direct edition
./scripts/build-store.sh "$PWD/.build/Room Store.app"   # sandboxed Store preview
```

macOS ties permissions such as Full Disk Access to the signature, so expect to grant them again after a new local build. A local direct build also offers newer releases from GitHub. Store distribution uses the [archive workflow](scripts/STORE-ARCHIVE.md).

Run the tests for both editions:

```sh
swift test --no-parallel
ROOM_EDITION=store swift test --no-parallel --scratch-path .build/store-tests
```

A few tests open real windows or use the real Trash, and need an unlocked screen.

Package a direct release and its update feed (see [Release notes](docs/RELEASE.md#direct-releases-and-updates)):

```sh
./scripts/release-direct.sh v1.5.0 .build/release notes.md
```

## Project layout

| Path | What is there |
| --- | --- |
| `Sources/RoomCore` | Scanning, measuring, the move and restore engines. No UI. |
| `Sources/RoomApp` | The SwiftUI and AppKit app. |
| `Tests` | Tests for both targets. |
| `scripts` | Builds, the Store archive, the design check and Store media. |
| `Resources` | Icon, property lists and entitlements. |

`#if ROOM_APP_STORE` separates the editions. After adding or removing a source file, run `./scripts/generate-store-project.sh`.

- [Design](DESIGN.md): the interface and its rules.
- [Architecture](docs/ARCHITECTURE.md): file access, scanning and recovery.
- [App Store listing and screenshots](docs/APP_STORE.md): listing text and how to capture the screenshots.
- [Release](docs/RELEASE.md): the release checklist, past builds and what was verified.

## Feedback

Report bugs and ideas in [GitHub issues](https://github.com/Merkost/Room/issues). Please remove private file names and paths from screenshots.

## License

The code is under the [MIT License](LICENSE). Built by Merkost.

The license does not cover the Room name, the app icon and mark (`Room.icon`, `Room.icns`, `Room-1024.png` and `RoomMark.svg` in `Resources`), or the screenshots. Please don't use them for your own app. The Mac App Store badge belongs to Apple, and [Sparkle](https://github.com/sparkle-project/Sparkle) keeps its own license.
