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
| `website` | Static public marketing, support, and privacy pages |

## Editions

`ROOM_EDITION=store` defines `ROOM_APP_STORE` across app, core, and test targets. The Store build removes external model execution and app-termination controls at compile time. It also replaces broad catalogue discovery with explicit approved-folder inputs.

Read approvals and temporary cleanup write approvals are distinct. Review grants bind to physical folder identity and expire with their review. Restore uses exact receipt locations and exact Trash-item authorization rather than a broad Trash grant.

## Data flow

An explicit scan runs on its engine actor and reports partial progress to the main-actor model. Models separate measured, eligible, and held bytes. Cleanup operates only on candidates minted by a completed scan and revalidates them before mutation.

Disk Map reads metadata. Its catalog retains the current complete map, a dated reference and the previous complete scan when distinct. Comparisons require the same root and volume. [Quick Refresh](MAP-REFRESH.md) verifies eligible branches in memory. Analysis cannot bypass cleanup protections. Memory guidance requires sustained pressure across fresh readings.

Exact copies runs only after a folder selection. It groups ordinary local files by size, then uses SHA-256 and a byte comparison. The Store edition only reveals matches in Finder. Direct repeats identity and content checks against the chosen keeper before each move. Hashes and keeper choices are never persisted.

Recovery receipts remain local. Restore validates the original receipt, current item identity and destination state. A changed or regenerated destination stays in place. Trash observations are separate from changes in free space. In Direct, an explicit shortfall check compares open, unlinked file identities against the receipt. It never quits a process.

`Sources/RoomApp/Design/RoomDesignTokens.swift` is generated from the design system source (`design/brand-ds` in the room-site repository, `tokens/room.tokens.json`): run `node build/all.mjs` there and copy `dist/RoomDesignTokens.swift` here unchanged. Never edit it by hand; `RoomDesignTokensTests` fails if it drifts from the JSON copy in the test resources.
