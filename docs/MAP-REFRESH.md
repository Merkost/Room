# Disk Map refresh

Use **Scan again** as usual. Room starts with a full scan. If repeated scans of an approved local folder are similar in size, Room can prepare a set of folder records and verify them on the next scan. **Folders → Full Scan** always reads all entries and clears the records. When the map looks suitable, **Folders → Prepare Quick Refresh** lets you prepare them explicitly. The same menu then offers **Quick Refresh**.

Automatic preparation needs a complete local map with at least 4,096 files. Room looks for at least 1,024 files in likely file-only folders containing 64 or more files each. After a repeat full scan within 25% of the earlier file count, the next scan can prepare records. A refresh only keeps unchanged records. Room returns to full scans for three passes if less than a third of the map is covered or fewer than 70% of the previously covered files were reusable. These thresholds affect how Room scans, never which results it verifies.

## What changes

Room still walks the directories. For up to 128 folders within the four retained levels, it can reuse a measured branch when every entry is an ordinary local file with a single link. It checks the names, IDs, dates, access flags and sizes returned by `getattrlistbulk` with a SHA-256 digest. It reads no file contents for this check.

The first pass checks the directory metadata on both sides of the measurement. A refresh verifies the folder identity, visibility, metadata and scan policy before reusing its totals, retained nodes and largest files. Changed folders, mixed folders and unsupported metadata take the normal scan path. Hard links still go through the full walk so the same blocks cannot be counted twice. There is no background watcher.

Room checks the root identity, volume, device and folder access again. A mismatch discards the proposed result and asks you to check access or choose the folder again. Partial results cannot establish a reusable record or replace a complete comparison. A new map, full scan, revoked permission, Forget History or relaunch clears the in-memory records. The usual saved maps remain subject to the history and access settings.

## Local measurements

On a 16,384-file tree the median repeat scan took **50 ms** with Quick Refresh and **398 ms** with a full scan. Preparation took **704 ms** and peak memory increased by about **6 MiB**. On 128 unchanged files the two repeat scans took about 3 ms each. The feature is optional, and most useful for repeated checks of larger trees.

| Files | Change | Pass | Wall time (ms) | Process energy (mJ) | Peak footprint (MiB) | Folders reused |
| ---: | --- | --- | ---: | ---: | ---: | ---: |
| 128 | None | Full | 2.966 | 1.889 | 3.797 | 0 |
| 128 | None | Prepare | 4.340 | 2.828 | 4.485 | 0 |
| 128 | None | Quick | 3.102 | 1.276 | 4.469 | 4 |
| 128 | One write | Full | 3.511 | 1.904 | 3.844 | 0 |
| 128 | One write | Quick | 2.654 | 1.713 | 4.516 | 3 |
| 16,384 | None | Full | 398.210 | 91.629 | 5.079 | 0 |
| 16,384 | None | Prepare | 703.843 | 199.437 | 11.110 | 0 |
| 16,384 | None | Quick | 49.525 | 29.515 | 11.360 | 64 |
| 16,384 | One write | Full | 404.494 | 91.127 | 5.079 | 0 |
| 16,384 | One write | Quick | 48.043 | 29.615 | 11.516 | 63 |

Measured on 17 December 2026 on an Apple M4 Pro running macOS 27.3, using Swift 6.4.2 with optimization. The Mac was busy. Across the three runs the large unchanged full scan ranged from 295 to 571 ms and Quick Refresh from 44 to 57 ms. These are synthetic, warm-cache results. Other disk layouts and background work will affect timings.

Each case runs in a new process with a fresh local tree of four folders of 32 files or 64 folders of 256 files. Files start at 4 KiB. The write case alternates one file between 8 and 4 KiB outside the timed section. Each pass must match the expected logical bytes and file count. The quick case starts with one preparation pass.

Each run reports the median of nine timed scans after warm-up, plus the process high-water mark including setup. Energy is the difference in the process's `ri_energy_nj` reading across a scan. Peak footprint uses `ri_lifetime_max_phys_footprint`. The table takes the median of three runs for each metric.

## Reproduce

From the repository root on macOS, run the following commands. The helper creates and removes its own synthetic files in the temporary directory.

```sh
out=$(mktemp -d)
swiftc -O -whole-module-optimization -num-threads 3 -package-name Room \
  -module-name RoomCore -swift-version 6 -parse-as-library \
  Sources/RoomCore/*.swift scripts/benchmark-map-refresh.swift -o "$out/benchmark"
for run in 1 2 3
do
  "$out/benchmark" | tee "$out/results-$run.csv"
done
```

`DiskRefreshTests` also compares the tree, category and hidden totals, largest files, issue list and sizes with a fresh walk after adds, renames, moves, rewrites and removals. `RoomInsightsAccessTests` covers revoking access and forgetting history.
