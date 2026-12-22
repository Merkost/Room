# Release

## Checklist for both editions

Do these in order. Nothing is merged, published or submitted until the owner says so.

1. Raise the version and build in `Resources/Info.plist` (direct), `Resources/Info-Store.plist` (App Store), and in `project.yml` for both `Room` and `RoomWidget`. Run `./scripts/generate-store-project.sh` and commit the result. The App Store build number must be one App Store Connect does not hold yet.
2. Bring the public texts up to date: [App Store texts and Direct release notes](APP_STORE.md), the [README](../README.md) and the [roadmap](ROADMAP.md).
3. Run `swift test --no-parallel`, `zsh scripts/check-promise.sh Sources` and `zsh scripts/check-design-gates.sh --report`.
4. Push, and wait until both editions are green on GitHub.
5. Check the direct edition on a real Mac, using test folders for anything that moves:
    - In System Settings, turn Full Disk Access off for Room, then quit and reopen Room.
    - Scan your home folder. Add a few GB to a folder that was already there, for example one in Documents, then scan again. Open the change line on Overview, or **Your week**. Under **Folders that grew**, the folder is named.
    - Open Disk Map and choose **Compare**. `Library` shows two sizes and no change.
    - Add a few GB to another folder that was there at the first scan. On the map, select it and choose **Scan this folder again**. Its size changes. Compare shows no change for it, and **Folders that grew** does not list it.
    - Stop a home scan halfway. Overview and History keep your last finished one.
    - Make a test folder with two identical files. With Hide sizes off and no scan running, press ⌘K, type "copies" and choose **Exact copies…**. Clean Up opens and asks for a folder. Choose the test folder. The **Exact copies** sheet lists the two files together.
6. Merge the pull request, then run `git switch main && git pull`. Build both releases from this merged, up-to-date `main`.
7. Release the direct edition: with the version already raised in step 1 and the team's account signed in to Xcode, run `./scripts/release-direct.sh <tag> <new folder> <notes.md>`, then publish with the command it prints. Check that the previous version offers the update.
8. Make the signed App Store archive and verify it, as in [Store archive](../scripts/STORE-ARCHIVE.md): `./scripts/archive-store.sh all`, then `./scripts/verify-store.sh archive` and `./scripts/verify-store.sh package <exported Room.pkg>`.
9. Check the signed App Store build on a test folder:
    - On Disk Map, tick ten files in one folder and move them to Trash. Quit and reopen Room, then restore them from History. Room asks for the original folder only.
    - Scan the folder again, move two of the files and quit Room. In Finder, press ⇧⌘G and open `~/Library/Containers/com.merkost.room/Data/Library/Application Support/Room/FolderReceipts`. Open the newest file in a text editor, change the first `trashAccessBookmark` to `x` and save. Reopen Room and restore both from History. Room asks for the original folder and for that one item in Trash, and restores nothing until both are allowed. If it asks only for the folder and restores one item, Room couldn't look at the other one in Trash. That item is still there, but note it before submitting.
    - Turn on Hide sizes. The Free Space widget shows no figure.
10. In App Store Connect, upload the package (the scripts never upload), enter the texts, choose free or paid, and submit to App Review. For 1.5.0, submit it in place of 1.4.0, which was not submitted.

## Direct releases and updates

The direct edition updates itself with [Sparkle](https://sparkle-project.org). The Store edition links none of it.

Room reads `appcast.xml` from the **latest** GitHub release, so every release marked latest must carry that file. The feed and each download are signed with an EdDSA key kept in the publisher's login keychain under the account `room`; the public half is `SUPublicEDKey` in `Resources/Info.plist`. Keep a backup of the private key: without it, installed copies cannot be given a new version unless they were signed with a Developer ID.

Signing needs the team's account signed in to Xcode. With no Developer ID Application certificate in the keychain, the script has Xcode sign with the Developer ID that Apple holds and notarize through the same account. With a certificate in the keychain, run `xcrun notarytool store-credentials room-notary` once instead.

For each release:

1. Raise `CFBundleShortVersionString` and `CFBundleVersion` in `Resources/Info.plist`. Room offers an update only when the build number is higher.
2. Run `./scripts/release-direct.sh <tag> <new folder> [notes.md]`. It builds, signs, notarizes, zips and writes the feed. It uploads nothing.
3. Publish with the command it prints.

Copies released before Room had updates need one manual download.

## Store media handoff — 20 November 2026

The local handoff has seven 2880×1800 Store screenshots, including Developer → AI Tools, and three native Room previews. The videos run for 24.50 seconds (Overview and Disk Map), 26.67 seconds (Caches review), and 22.00 seconds (Memory and Monitor). FFprobe verified the 1920×1080 H.264 encodes and stereo AAC. The Monitor uses a fixture window with the native readout. [Capture, render and verify Store media](APP_STORE.md#capture-store-media)

These media files are local release artifacts. App Store Connect processing and publication for this handoff remain unverified. The October entries below describe earlier release evidence.

## Local Store signing — 21 November 2026

Xcode created a development-signed arm64 archive for `com.merkost.room`. Local verification confirmed the app signature, App Sandbox, user-selected file access, and app-scoped bookmarks. The archived app launched and opened the Simulator Runtimes folder picker. Xcode stopped distribution export because it could not find the Mac Installer Distribution identity or a matching Store provisioning profile. The local keychain check also found no valid Store app distribution identity for Room’s team. [Store archive and verification](../scripts/STORE-ARCHIVE.md)

## Historical candidates — 22 October 2026

- **Store 1.0.0 (5)** — final native archive and genuine Mac App Store export succeeded. The app, installer, profile, entitlements, and exact C4 icon passed distribution verification. Xcode reported **Upload succeeded**. Apple completed build processing and build 5 was selected for version 1.0.0. Apple confirmed the submission as **Waiting for Review** on 22 October 2026 at 10:03 AM (Australia/Sydney). Approval and public availability remain pending.
- **Direct 1.8.0 (13)** — final Release rebuild succeeded in **157.34 s**. Actual Scan and Stop were verified without moving files; the Full scan scope was preserved.

The release refines the native hierarchy across Clean, Memory, Disk Map, Developer, Settings, and the menu-bar popup. It uses system typography, a stable toolbar, aligned native scan controls, a solid semantic canvas, smaller measured-value groups, and clearer read-access/setup states. Clean no longer presents an unmeasured first run as a large zero. The approved C4 soft-pocket geometry is unchanged.

## Fresh test checkpoint

| Edition | Result | Local evidence |
| --- | --- | --- |
| Direct 1.8.0 (13) | **186 tests / 20 suites passed in 38.784 s** | `store-publish/direct13-test-build.log` |
| Store 1.0.0 (5) | **171 tests / 20 suites passed in 40.619 s** | `store-publish/store5-test-build.log` |

These are fresh runs for the current release refinement, totaling 357 test executions across the two editions. A subsequent cosmetic fix changed only the swap label tint. The final Direct rebuild, Store archive/export, and distribution-signature checks passed after that fix; the tests were not rerun for the label tint. Unit tests, native acceptance, signing, upload, and review status remain separate evidence.

## Native Store 5 acceptance

The sandboxed Store 5 preview completed a disposable-fixture cleanup and recovery flow:

1. An approved-folder scan found a supported synthetic npm download object.
2. The exact reviewed write grant was required before moving it to Trash.
3. Room quit and relaunched; the cleanup receipt persisted.
4. The prior write grant was not retained. Recovery required a fresh grant.
5. Restore returned the object with matching **SHA256 and SHA512** content hashes.

No user cache moved, Trash was never emptied, and unrelated opened apps were not quit. This is a native synthetic-fixture result, not evidence that every cache or arbitrary file can be cleaned. Evidence: `store-publish/store5-native-acceptance.json` and its owned-fixture manifest.

Native Memory refresh, hidden-file Disk Map and allocated-size presentation, read-only Android/Gradle/project mapping, Settings appearance and About, and RAM/Storage monitor controls were verified. Optional Apple on-device inference remained **not ready**; Analyze honestly preserved rule-based review. No successful Apple-model inference is claimed.

## Final signing and upload

The earlier account/signing block was resolved using the publisher’s Apple account. The required Mac app and installer distribution certificates and explicit Store profile were created/imported with user approval. The final exported Store package passed:

- Expected bundle identifier `com.merkost.room`, version 1.0.0, build 5, and team/profile match.
- Deep strict application signature and the expected Mac app distribution authority.
- Installer distribution certificate, team, and certificate-fingerprint checks.
- App Sandbox, user-selected read/write access, and app-scoped bookmarks; no debug entitlement or network-client entitlement.
- Byte-identical approved C4 icon.

The installer checker’s generic Apple-chain label includes “Development”; its actual leaf is the expected **3rd Party Mac Developer Installer** distribution certificate, independently checked by name and fingerprint. This is not a development-signed Store upload claim.

Final local export evidence: `store-publish/store5-final-archive.log`, `store5-final-export.log`, and `store5-final-distribution-proof.json`. The separately executed upload log, `store5-upload.log`, reports 100%, **Upload succeeded**, and package processing on 22 October 2026. The processed build was subsequently observed and attached in App Store Connect. Upload and build processing do not establish review submission.

## Listing and screenshots

The Store title and subtitle were saved live as **Room: Disk Space & Memory** / **Storage maps & cache review**. The app is configured to be free, with no ads or in-app purchases. **Data Not Collected** was published after user confirmation. Private review contact details are omitted here.

Six current Store 5 screenshot compositions are prepared under `screenshots-store5`: Disk Map, Clean, Developer, reviewed cleanup, Memory, and the menu-bar monitor. Each is **2880×1800, opaque sRGB**, using fresh actual Store 5 captures. Source/output hashes and synthetic-folder labels are recorded; no old Store 3/4 native crops are reused. All six were uploaded, and all six finished Apple processing. The final English description, promotional text, keywords, reviewer notes, and sandbox usage explanation are saved.

## Product boundaries

Store cleanup admits only supported SHA512-addressed npm download-object leaves modified more than 30 days ago, within approved folders and bounded local content verification plus exact reviewed write access. npm indexes/temp, installed packages, and other process-guarded caches remain held because complete background-tool visibility is unavailable. General agent-cache cleanup, worktree actions, external model executables, and other-app termination are excluded from the Store edition.

Verification does not prove non-use. Downloads may recur, active installs may retry, and offline installs may fail. Room does not empty Trash. Restore rechecks content, identity, and access and refuses occupied destinations. Read approvals cover accessible descendants, while macOS protection and separate-volume approval remain. AVD metadata does not establish verified last launch; Gradle references cover selected project wrappers, and a missing reference does not mean unused.

The Direct edition retains broader guarded cache scanning, explicit normal app-quit review, and separate conservative worktree review. Current Direct 13 Scan/Stop acceptance moved no files. Successful actual local-model Analyze, busy Stop, owned-worker exit, Quit, and healthy relaunch remain specifically **historical Direct build 11** evidence; those interactive model flows were not rerun on Direct 13. Earlier Store 2 recovery and Store 3 functional checks are retained as historical checkpoints and are not relabeled as Store 5 runs.

## App Review submission

A 26-second preview was rendered from actual native Store 5 window captures and uploaded. It showed the Disk Map with synthetic folders and Memory with live macOS readings, using explanatory captions and scene dissolves. The 1920×1080, 30 fps H.264 High 4.0 video had BT.709 color and silent stereo AAC. Full decode and black-frame checks passed. The App Review receipt confirmed build 5, one submitted app version with the video and six screenshots attached, and **Waiting for Review**. Automatic release after approval was selected at the time.

Support: `https://room.merkost.dev/support/`. Privacy: `https://room.merkost.dev/privacy/`.

The historical evidence filenames refer to private release records kept by the publisher.
