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

- **Overview** shows free space and how much more you could have. *Where is my space* shows what is used in four groups, with names you know, and says what it can’t see.
- **Disk Map** turns folders into rooms sized by what they hold. See the biggest files at once however deep they sit, step inside, compare scans, save views, and move around with the keyboard.
- **Clean Up** draws everything that could go in one picture: caches, old build folders, and big files you haven't changed for months. Press one and its dots move into the space you get back. It also says what removing each one would cost.
- **Developer** sizes project build folders, simulators, Android images, Gradle storage and what AI tools keep, on one screen.
- **Memory** shows pressure over time, compression, swap, and what uses the most.
- **History** keeps a receipt for every move, so unchanged items can be put back until you empty Trash.
- **Menu bar** shows free space or memory.
- **Make room** suggests what to review for a space goal. You can drop a folder into Room to scan it or share a picture of your storage without file names.
- **In the direct edition**, Sort through lets you work through big files one at a time. Apps you haven't opened shows apps macOS last recorded opening at least six months ago, or has no record of opening.

On a Mac with Apple Intelligence ready, an on-device model can describe large folders. It sees names, sizes, dates and file types, never file contents, and it can never make something removable on its own say.

| | |
| --- | --- |
| ![The Disk Map on a sample home folder](docs/media/large-files.jpg) | ![The Developer screen on a sample Mac](docs/media/developer.jpg) |

Screenshots show made-up sample data.

## Editions

The App Store edition is sandboxed. The direct edition, [downloaded from GitHub](https://github.com/Merkost/Room/releases/latest) or built from this repository, can do more because it is not.

| | Mac App Store | Direct (GitHub or source) |
| --- | --- | --- |
| What can move to Trash | npm downloads older than 30 days that pass a local SHA-512 check, after you approve each folder. | A wider cache catalog, project build folders, and files or folders you tick on the Disk Map, each after a review. |
| Developer | Reports sizes and leaves everything in place. | Also moves ticked build folders, reviews finished Git worktrees, and shows commands for tools that clean themselves (Room never runs them). |
| Memory | Monitoring and suggestions. | Also a review for quitting selected apps normally. |
| Alerts | None. | Optional notice when the disk is filling. |
| Access | Folders you choose. | Your home folder; Full Disk Access is optional. |
| Updates | Through the App Store. | Room asks to check GitHub once a day, then offers each new release. Every update is signature-checked. |

## How Room keeps your files safe

- Scanning only reads.
- Nothing moves without a review that names what will move and what it costs.
- Everything moves to Trash. Room never deletes permanently and never empties Trash, so space returns when you empty it.
- Items are checked again immediately before they move, and anything newly risky is refused.
- Restore checks the item and its original location first, and never overwrites.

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
./scripts/release-direct.sh v1.4.0 .build/release notes.md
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
- [Release notes](docs/RELEASE.md): past builds and what was verified.

## Feedback

Report bugs and ideas in [GitHub issues](https://github.com/Merkost/Room/issues). Please remove private file names and paths from screenshots.

## License

The code is under the [MIT License](LICENSE). Built by Merkost.

The license does not cover the Room name, the app icon and mark (`Room.icon`, `Room.icns`, `Room-1024.png`, `RoomIcon.svg`, `RoomMark.svg` and `RoomPreview.png` in `Resources`), or the screenshots. Please don't use them for your own app. The Mac App Store badge belongs to Apple, and [Sparkle](https://github.com/sparkle-project/Sparkle) keeps its own license.
