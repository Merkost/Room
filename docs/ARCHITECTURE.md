# Architecture

Room is a Swift package with an executable and two test targets.

| Area | Responsibility |
|---|---|
| `Sources/RoomCore` | Metadata scanning, cache catalogue, disk maps, memory snapshots, local analysis, and recovery receipts |
| `Sources/RoomApp` | Native views, observable models, menu bar monitor, and macOS file permission dialogs |
| `Tests/RoomCoreTests` | Scanner, classification, filesystem identity, and recovery boundaries |
| `Tests/RoomAppTests` | Selection, permission, cancellation, and action boundaries |
| `Resources` | Application metadata, icon, and Store entitlements |
| `scripts` | Local build and packaging |
| `Sources/RoomWidget` | The App Store edition's free-space widget (built by `project.yml`, not SwiftPM) |

## Editions

`ROOM_EDITION=store` defines `ROOM_APP_STORE` across app, core, and test targets. The Store build removes external model execution and app-termination controls at compile time. It also replaces broad catalogue discovery with explicit approved-folder inputs.

Read approvals and temporary cleanup write approvals are distinct. Review grants bind to physical folder identity and expire with their review. Restore uses exact receipt locations and exact Trash-item authorization rather than a broad Trash grant.

## Data flow

An explicit scan runs on its engine actor and reports partial progress to the main-actor model. Models separate measured, eligible, and held bytes. Cleanup operates only on candidates minted by a completed scan and revalidates them before mutation.

Clean Up searches the current report in memory. A match inside a cache uses the same entry ID and source key as the item picker. A query containing a slash checks individual paths even when several folders share a checkbox. Find preserves the selection. Search results expire when the query or measured items change.

Review holds the exact cache entry IDs, subtotals and scan revision it opened with. Ticking a partial source again restores only those entries. The main list still lets the person select the whole source. A mixed review keeps the same IDs while it checks the other items.

The folder’s scan identity follows the tick into Review. The evidence reader, review and move engine reject a different item under the same name. Clean Up finds old installers and large untouched files with a bounded metadata walk. It checks for newer descendants, skips cloud-only items and counts no recoverable bytes for hard-linked files. The review carries the observed timestamps into the final check. Age-based suggestions skip credentials, game saves and backups. A manual Disk Map move warns about them, including items inside a backup. Room checks the cautions again before moving anything.

Folder layouts can identify cache contents, downloads, project output or saved state. A layout match alone never makes a folder eligible. The same decision supplies the reason shown in Clean Up.

The folder check and Direct’s installed-app cache scan share the same personal file rules. A saved login, signing key, game save, project state, SQL export, compressed database backup or local model file (`.gguf` or `.safetensors`) can block a whole folder, even below the first level. Room rechecks before a move. An earlier description or a cache tag cannot override this evidence.

Folder reviews also protect Xcode archives, tool settings and project work such as migrations, patches and experiment runs. Room checks the full set of file types observed during its bounded walk before shortening the list for display. A change in that evidence invalidates a saved answer. The same check runs again before a move.

Outside a recognized cache or log location, the folder still needs a valid cache tag at move time. A backup exclusion alone cannot support a cleanup offer. System identifiers, personal libraries, whole tool homes, session endpoints and databases other than the conventional Cache.db can all outweigh a tag. These checks apply to the optional folder review. Dedicated cleanup rules keep their own eligibility checks.

When a rule settles the answer, Room keeps the folder out of the on-device model’s input. The remaining folders share batches. The review receives answers in the original order, including when a batch fails or has to be split.

Room indexes installed apps once per folder check. It recognizes full identifiers, conventional helper names and unique names in app storage locations. A bounded check of each app’s extension, XPC, login item and framework directories can link a component with a different identifier to its parent. Both bundles must have local executables. Only known storage layouts identify an enclosing browser or app. Shared group containers and personal folders supply no app to open.

An owner label never qualifies a folder for cleanup. When owners conflict, Room withholds the name and checks every possible owner and its helpers for activity. Direct also checks running executables against the identities of installed app directories at review. These identities stay in memory. Open rechecks the app’s directory identity, identifier, executable and foreground eligibility at the click. A replacement copy needs a fresh review.

Direct’s cache scanner combines executable paths with registered bundle identifiers. It matches the process list once per cache during a scan. Singleton locks stay live, and both plan review and the final move get a fresh process list. The Store edition keeps guarded caches unavailable when its sandbox cannot verify activity.

Gradle keeps a cache folder per version, so Direct holds each one separately (`CacheToolVersions`). It reads the names of the files your running Java processes hold open and takes the version from Gradle’s own jars or from the cache folder they’re in. A process that is starting and hasn’t opened a version yet, an open editor, or a failed check holds every version. Folders all versions share, like `modules-2`, stay held while any Java process runs. The names are compared and dropped.

Disk Map reads metadata. Its catalog retains the current map, a dated reference and the previous finished scan when distinct. A scan is finished unless it was stopped or the scanned folder itself was lost; folders inside it may still be unread. In the catalog an unfinished scan never replaces a finished one, and comparisons require finished scans of the same root and volume. [Quick Refresh](MAP-REFRESH.md) verifies eligible branches in memory. Analysis cannot bypass cleanup protections. Memory guidance requires sustained pressure across fresh readings.

Exact copies runs only after a folder selection. It groups ordinary local files by size, then uses SHA-256 and a byte comparison. Search filters whole groups by relative path in memory. Trash review uses the full selection, including any ticks outside the search. The Store edition moves the same selection once macOS has allowed each exact folder for that review. A folder preference lasts for one scan. It can suggest a single eligible keeper and never ticks files. Explicit choices take priority. Room repeats identity and content checks against the chosen keeper before each move. Hashes, queries and keeper choices are never persisted.

Direct also offers **Share space** for verified local APFS copies. Its separate, initially empty selection covers only the displayed groups. The source is the chosen keeper or a compatible file with the fewest private bytes. Estimates count only fully private destinations. Each operation holds the window's cleanup slot and invalidates allocation estimates after a change. Sharing creates no Trash receipt.

Room checks ownership, dates, links, exclusions, permissions, extended attributes and APFS clone metadata. It skips known open files, ACLs, resource forks, cloud paths and packages. It locks both descriptors, compares data again and stages an APFS clone in a private sibling directory. An atomic exchange keeps the reviewed name in place. Both identities, dates, contents and shared storage are checked before the displaced file can be removed. If validation fails, Room exchanges the names back only when both files still match the expected identities. An uncertain recovery stops the batch and offers the staging location in Finder. A process interruption can leave a hidden `.room-share-…` directory beside the file. Edits to shared files are independent. File IDs and change times can change.

An explicitly chosen managed worktrees folder has a separate comparison. Only registered linked checkouts with verifiable local Git metadata can participate. Room checks for activity, Git locks and changed index or branch state. It groups regular, non-executable images, videos and fonts of at least 32 KiB by repository, relative path and blob ID. The index and HEAD must agree. The first copy must match the raw Git blob and the others must match it byte for byte. Room never offers these groups for Trash. Ordinary folder comparisons cannot authorize sharing inside a repository.

Build comparisons are two explicit, read-only measurements of one project and optional tool folders. The project scanner recognizes outputs again on each pass, including newly created folders. A verified workspace path ties DerivedData to the project. Shared cache changes stay separate. The session checks grants and physical roots on both passes, suppresses incomplete totals, and never persists its baseline or feeds it into cleanup.

The menu bar can open a cache review only for a complete, current scan. The report, candidate revision, selected groups, exclusions and byte count must still match. A busy window drops a pending review without changing its current screen.

A project's dependency protection applies to Developer, Clean Up and Pick for me. Paths are compared conservatively and kept across narrower or incomplete scans. At the list limit, Room can replace one missing sibling only after a complete scan and a fresh local directory check. Removing a rule never selects additional dependencies.

The amount in Clean Up is the free space to end up with, kept while Room is open. Links, the Shortcut, the menu bar and notices only leave a `RoomCleanUpRequest`; the window takes it once nothing else is open or running, shows Clean Up and fills in the amount. Only Pick for me and the person change ticks. Pick for me checks the scan, the disk and the ticks again before it adds anything. A review opened while the amount is missing binds its target to a volume and device, so another disk can’t answer it. Every row contributes to the reclaim estimate, and each folder keeps its link to its cautions.

Sharing space leads back to Clean Up with the same amount and a new capacity reading. Shared file sizes cannot predict the change in free space. For iCloud downloads, Room checks File Provider status and file identity again before revealing a file in Finder. The handoff stops if Hide turns on, the file changes or the view closes.

History uses observed free space and stops showing progress if a receipt is restored or the disk changes. Growth across a move is a general folder comparison. Attributing regrowth to a receipt requires a matching path in two complete scans after the move. Room indexes eligible paths per source when it installs a scan, so drawing the selection and checking history can reuse the same paths. With no relevant receipts, the lookup skips the candidates entirely.

Direct’s weekly cache and free-space alerts are independent. The first complete reading after opting in sets a baseline. Weekly history contains timestamps, byte counts, fixed cache categories and opaque comparison keys. The two readings must cover the same cache scope or volume. Room saves the relevant baselines before posting at most one combined notice per week.

Direct’s optional disk alerts use the hourly schedule and existing Overview and menu bar readings. Room rechecks free space after measuring, so a temporary drop can clear without an alert. When free space crosses below 1 GB, Room can warn during a measurement and add the explanation to Overview afterwards. Both paths respect the daily limit and Hide setting.

Size checks use the same macOS policy as Disk Map to keep cloud-only files offline. The comparison follows the home disk and combines growth across folders belonging to the same installed app. Shrinking or removed folders offset increases. A partial earlier measurement, a duplicate path or a change of owner rules out attribution. Swap growth requires two readings of the allocation on the startup disk. A swap reading alone cannot establish earlier folder sizes. None of these measurements feeds cleanup.

Room keeps sizes and hashed keys for up to 1,500 locations, retaining whole groups. An omitted path in a limited comparison cannot be reported as new growth. Only the alert itself retains display names. Changing disks starts a fresh comparison. Forget History removes the saved comparison and cancels pending measurements.

Recovery receipts remain local. Restore validates the original receipt, current item identity and destination state. A changed or regenerated destination stays in place. Trash observations are separate from changes in free space. In Direct, an explicit shortfall check compares open, unlinked file identities against the receipt. It never quits a process.

`Sources/RoomApp/Design/RoomDesignTokens.swift` is generated from the design system source (`design/brand-ds` in the room-site repository, `tokens/room.tokens.json`): run `node build/all.mjs` there and copy `dist/RoomDesignTokens.swift` here unchanged. Never edit it by hand; `RoomDesignTokensTests` fails if it drifts from the JSON copy in the test resources.
