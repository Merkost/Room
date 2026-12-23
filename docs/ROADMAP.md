# Roadmap

Updated 23 December 2026. Order is the plan; dates are not promises.

## Shipped

- **1.1.0 to 1.3.0:** the Overview and Developer redesign, onboarding v3, agent storage, the brand design system, optional on-device explanations (Apple Foundation Models, names and sizes only).
- **1.4.0:** share before Trash, build readiness, cloud savings. Direct download released; Store 1.4.0 (11) is on TestFlight and not yet submitted for review.

## 1.5.0 "Show me, then let me" (in progress)

1. **Trust in the move path.** Done: Disk Map items carry their scanned identity, and the folder engine checks what landed in Trash.
2. **The Store edition moves what you pick.** Done: Disk Map ticks and Exact copies, with per-review folder approval, receipts and Put Back. Everything Room suggests stays direct-only.
3. **System Data and Apple Intelligence explained.** Done, read-only.
4. **Shortcuts actions.** Done: free space, Make room for N GB, open a screen. Nothing moves from them.
   **Widget.** Done for the App Store edition: free space, following Hide sizes through a team App Group. The direct download has no widget yet (it would need the extension built and notarized outside Xcode).
5. **macOS 27.3 Full Disk Access.** Done: Room checks protected places folder by folder and names the ones it can't see.
6. **Housekeeping.** Done: unused views deleted (about 1,700 lines), CI builds and tests both editions. Kept: the three route types, which do different jobs (a screen, a saved place, a menu-bar request). Later: split the largest files; decide on models now used only by tests (`RoomOverviewModel`, `RoomOverviewPlanPresentation`) and the Disk Map zoom step nothing draws.
7. **What grew, for home folders.** Done: two finished home scans compare. A folder Room couldn't read in full shows no change, and if you stop a scan, Overview and History keep the last finished one.
8. **The promise, checked.** Done: Room keeps a list of the known calls that remove a file or move it to Trash, and GitHub fails the build when one more appears.
9. **Fewer questions on Put Back** (Store edition). Built: it asks for the original folder, and for an item in Trash only when the saved access no longer works. Not yet tried in a signed build.
10. **Exact copies in Go to.** Done.
11. **Launch.** A Show HN and r/macapps post built on "where did my 30 GB of Apple Intelligence go?", a System Data guide page on the site, an AlternativeTo listing.

Before release, on a real Mac: two home scans in the direct build, the Store build against a test folder (Disk Map move and Put Back, Exact copies), Full Disk Access with only some folders allowed, the Shortcuts actions in the Shortcuts app, the widget with Hide sizes on and off, and a signed archive passing `scripts/verify-store.sh`.

## Built, waiting for a release

- **1.6 Worktree builds:** clear the build output in Git worktrees and leave the work alone.
- **1.7 What grew:** Overview names what took your space, how much and since when.
- **1.8 Free space you need, and One by one:** say how much you want free and Room picks what gets you there; go through big files one at a time.

## 1.9 (in progress)

- **Gradle by version.** Gradle keeps a cache folder per version. A build now holds only the folder of its own version, so the others can be cleaned while you work. Direct download only: the App Store sandbox can't see what other tools have open.

## 2.0.0 "Room for AI and developers"

1. Local AI models: sizes across Ollama, LM Studio and Hugging Face, duplicates across tools, what deleting one really frees, with the tool's own command shown and never run.
2. Developer storage: Docker.raw explained, node_modules across projects, per-project and per-worktree build review.
3. "Your Mac, drawn" (below) as the visual 2.0.
4. Re-measure the on-device explanations on macOS 27.
5. Languages: German, French, Japanese, Chinese, Spanish, Portuguese.

## Redesign: "Your Mac, drawn" (parked)

Planned, not built. A personal, graphical, animated redesign of every screen (floor-plan hero per screen, kind glyphs, illustrated empty states, the Make room moment, a command bar, time-of-day tint).
- Plan and runnable web mockups: `room-site/design/fable-plan/` (round 2: hierarchy and navigation) and `room-site/design/fable-plan/v2/` (round 3: personal, graphical, motion). Open `v2/mockups/shell.html` for the whole app; `v2/mockups/index.html` is only a contact sheet.
- Build plan: `fable-plan/05-BUILD-PLAN.md` and `v2/04-BUILD-PLAN-V2.md`. Needs owner sign-off on the mockups first; UI changes need approved mockups.

## Not now

Automatic or scheduled cleaning, emptying Trash, running tool prune commands, iCloud eviction, anything that moves files from Siri or Shortcuts.

## Later

- A VoiceOver and keyboard pass on every screen.
- Light-mode polish and a second brand accent review.
