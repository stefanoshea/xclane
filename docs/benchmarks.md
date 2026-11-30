# xclane Benchmarks

Real-world timings, LLVM CAS cross-lane hit rates, parallel test isolation, and physical APFS disk allocation measured against **Xcode 27.2** and **CoreSimulator** using [`scripts/run-benchmarks.py`](../scripts/run-benchmarks.py).

## Environment

- **Machine**: Apple M1 Pro (10 CPU cores, 32 GB RAM)
- **OS**: macOS 27.0.1 (`26A434`)
- **Xcode / SDK**: Xcode 27.2 (`27B52`), iOS 27.2 Simulator runtime
- **Configuration**: `lanes: 3`, `maxConcurrent: 2`, `compilationCacheLimitMB: 10240` (`10G` CAS cap)

---

## 1. Real-World Open-Source App (`mastodon/mastodon-ios`, 1,351 Compiled Swift Files)

Measured with `xclane 0.3.0` (`slots: 3` -> now `lanes: 3`, `maxConcurrent: 2`, `waitSeconds: 3600`, opt-in LLVM CAS off by default and tested explicitly with `--cache`) on [`mastodon/mastodon-ios`](https://github.com/mastodon/mastodon-ios) at commit [`f3dc8d3`](https://github.com/mastodon/mastodon-ios/commit/f3dc8d3) (`614` tracked `.swift` files across `Mastodon.xcodeproj`, local `MastodonSDK` SwiftPM packages, and remote dependencies -> **`1,351` compiled Swift files** on a cold build) across detached git worktrees (`wt-cold`, `wt-1`, `wt-2a`, `wt-2b`, `wt-edit`, `wt-3`):

```sh
xcodebuild -project Mastodon.xcodeproj -scheme Mastodon \
  -destination 'generic/platform=iOS Simulator' \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO \
  COMPILER_INDEX_STORE_ENABLE=NO ONLY_ACTIVE_ARCH=YES \
  -skipMacroValidation -skipPackagePluginValidation build
```

Plain `xcodebuild` cold baseline (`wt-cold`, isolated `-derivedDataPath`, `COMPILATION_CACHE_ENABLE_CACHING=NO`): **120.11s** (`3,072` `SwiftCompile` output lines, `1,351` compiled Swift files).

| Scenario | Wall Time | Synced / Compiled | Speedup vs Plain Cold | Notes |
| --- | ---: | ---: | ---: | --- |
| Plain `xcodebuild` cold (`wt-cold`) | **120.11s** | — / `1,351` | 1.00x | Isolated `-derivedDataPath`, no CAS |
| `xclane` Lane 1 cold (`wt-1`) | **126.58s** | `0` / `1,351` | 0.95x | Seeds global SwiftPM cache & `SourcePackages` APFS snapshot |
| Fresh worktree `wt-2a` (agent A env) | **14.71s** | `0` / `0` | **8.17x faster** | Reuses warm Lane 1 cross-worktree (`0.15s` wrapper overhead) |
| Fresh worktree `wt-2b` (agent B env) | **8.43s** | `0` / `0` | **14.25x faster** | Zero Swift files compiled (`0.18s` wrapper overhead) |
| Cross-worktree 1-file edit (`ShareActivityProvider.swift`) | **19.13s** | `1` / `1` | **6.28x faster** | Mirrors and recompiles only the single edited file |
| Cold Lane 2 without CAS (`wt-3`, Lane 1 held) | **110.17s** | `0` / `1,351` | **1.09x** | `0.09s` APFS `SourcePackages` snapshot + offline SPM |
| Cold Lane 2 **with opt-in `--cache` CAS** (`wt-3`) | **58.37s** | `0` / `1,351` | **2.06x faster** | **`1,823 / 1,823` (`100%`) CAS task hits** via `*_OTHER_PREFIX_MAPPINGS` (**-51.80s** vs no-CAS) |
| 2 parallel worktree builds (`wt-1` + `wt-2a`) | **25.02s** | — | — | Lanes `[2, 1]` concurrently (`-jobs` auto-capped, 0 errors) |

> Note: Pass `--cache` (or set `"enableCompilationCache": true`) for opt-in shared 10 GB LLVM CAS + `<laneDir>=/^slot` prefix mapping (`SWIFT_OTHER_PREFIX_MAPPINGS` / `CLANG_OTHER_PREFIX_MAPPINGS`). On `mastodon-ios`, `--cache` eliminates `51.80s` on Cold Lane 2 (`58.37s` vs `110.17s`, `100%` hits) at the cost of `+14.3s` on Lane 1 cold (`140.87s`), `+1.8s` on 1-file incremental edits (`20.88s`), and `2.54 GB` CAS storage, so `xclane` keeps CAS opt-in by default.

Physical APFS allocation measured immediately after building 2 `mastodon-ios` lanes (`xclane status --sizes --json`, default config):

| Component | Physical Size | Notes |
| --- | ---: | --- |
| Build lanes (`slots/1..2`, incl. APFS-cloned repo + `DerivedData` + `SourcePackages`) | **6.57 GiB** (`7.05 GB`) | Bounded by `lanes` (`3`) regardless of worktree count |
| Shared repo `SourcePackages` APFS snapshot (`cache/source-packages-snapshot`) | **354.0 MiB** (`371.2 MB`) | Enables instant offline Lane 2 bootstrap even while Lane 1 is locked |
| Build logs | **18.5 MiB** (`19.4 MB`) | Rotated daily (max 20 logs/repo) |
| **Total sandbox footprint** (2 built lanes, 0 simulators leased) | **6.93 GiB** (`7.44 GB`) | Opt-in `--cache` CAS adds **2.37 GiB** (`2.54 GB`); simulators (`~5 GB` each) clone lazily on `test` |

---

## 2. Multi-Package `.xcworkspace` + SwiftPM (`WorkApp`, 55 Swift Files)

Generated multi-package workspace containing `WorkApp.xcworkspace`, `WorkApp` + `WorkAppTests`, `WorkSmoke.xctestplan`, 4 chained local SwiftPM packages (`CoreKit`, `AnalyticsKit`, `FeatureFeed`, `FeatureProfile`), and 1 tagged git SwiftPM dependency (`RemoteDesignTokens`), across 2 git worktrees (`wt-1` and `wt-2` with 1 edited leaf file inside `Packages/FeatureFeed`), with opt-in `--cache` (`enableCompilationCache: true`):

```sh
swift build -c release
python3 scripts/run-benchmarks.py --bin .build/release/xclane --workspace --modules-per-pkg 12 --json
```

| Scenario | Wall Time | Synced Files | Compiled Swift | Notes |
| --- | ---: | ---: | ---: | --- |
| Plain `xcodebuild -workspace` cold (no CAS) | **13.63s** | — | — | Explicit `-destination id=<udid>` baseline |
| Plain `xcodebuild -workspace` warm repeat | **2.02s** | — | — | Same worktree & `DerivedData` |
| `xclane` Lane 1 cold (`wt-1`, CAS enabled) | **11.25s** | — | 66 | Resolves remote + local SPM packages & seeds shared CAS |
| `xclane` Lane 1 warm repeat (`wt-1`, 0 edits) | **2.77s** | 0 | 0 | Zero files synced or compiled |
| `xclane` Lane 1 cross-worktree (`wt-2`, 1 edited SPM file) | **3.94s** | 2 | 3 | **3.46x faster** than plain cold; recompiles only changed package leaf + dependents |
| `xclane` Lane 2 cold **without CAS** (`--no-cache`, `wt-2`) | **13.83s** | — | — | Cold Lane 2 `DerivedData` + fresh SPM resolution |
| `xclane` Lane 2 cold **with shared CAS + `SourcePackages` bootstrap** | **6.58s** | — | — | **2.10x faster** cold Lane 2 (**128 / 138 cacheable tasks = 93% hits**) |
| 2 parallel `.xcworkspace` builds (`wt-1` + `wt-2`) | **14.16s** | — | — | Lanes `[3, 2]` concurrently (`-jobs 5` auto-cap, 0 errors) |
| 2 parallel `-testPlan WorkSmoke` runs (`wt-1` + `wt-2`) | **87.88s** | — | — | Lanes `[3, 2]`, auto-leased & pre-booted `xclane-*` simulators, `[2, 2]` XCTest + Swift Testing passed |

Physical APFS allocation immediately after the 3-lane + 2-simulator `.xcworkspace` run (`xclane status --sizes --json`):
- Build lanes (`slots/1..3` incl. APFS-cloned `SourcePackages` & `DerivedData`): **483.9 MB**
- Shared repo CAS cache (`compilation-cache`): **185.0 MB**
- Build logs: **2.1 MB**
- 2 managed simulator clones: **9.07 GB** (`simPool.idleDays` auto-prunes idle clones)

---

## 3. Single-Project SwiftUI iOS App (`BenchApp`, 63 Swift Files)

Generated single-project SwiftUI iOS app (`BenchApp.swift`, `Registry.swift`, 60 `Module*.swift` files, plus `BenchAppTests.swift` with XCTest and Swift Testing) across 2 git worktrees (`wt-1` and `wt-2` with 1 edited leaf file `Module000.swift`), with opt-in `--cache` (`enableCompilationCache: true`):

```sh
swift build -c release
python3 scripts/run-benchmarks.py --bin .build/release/xclane --files 60 --json
```

| Scenario | Wall Time | Synced Files | Compiled Swift | Notes |
| --- | ---: | ---: | ---: | --- |
| Plain `xcodebuild` cold (isolated worktree, no CAS) | **8.22s** | — | — | Explicit `-destination id=<udid>` baseline |
| Plain `xcodebuild` warm repeat (no edits) | **1.66s** | — | — | Same worktree & `DerivedData` |
| `xclane` Lane 1 cold (`wt-1`, CAS enabled) | **6.88s** | — | 72 | Populates shared `compilation-cache` CAS |
| `xclane` Lane 1 warm repeat (`wt-1`, 0 edits) | **2.28s** | 0 | 0 | 3-tier stat hit; zero files copied or compiled |
| `xclane` Lane 1 cross-worktree (`wt-2`, 1 edited file) | **3.53s** | 1 | 2 | **2.33x faster** than plain cold; recompiles only changed leaf + dependent |
| `xclane` Lane 2 cold **without CAS** (`--no-cache`, `wt-2`) | **8.53s** | — | — | Cold Lane 2 `DerivedData`, CAS disabled |
| `xclane` Lane 2 cold **with shared CAS** (`wt-2`) | **4.25s** | — | — | **2.01x faster** than cold without CAS (**64 / 74 cacheable tasks = 86% hits**) |
| 2 parallel worktree builds (`wt-1` + `wt-2`) | **3.84s** | — | — | Lanes `[3, 2]` concurrently (`-jobs 5` auto-cap, 0 errors) |
| 2 parallel worktree test runs (`wt-1` + `wt-2`) | **73.31s** | — | — | Lanes `[3, 2]`, auto-leased `xclane-*` simulators, `[2, 2]` tests passed |

Physical APFS storage breakdown after the 63-file `BenchApp` run (`xclane status --sizes --json`):

| Component | Physical Size | Guardrail / Housekeeping Control |
| --- | ---: | --- |
| Build lanes (`slots/1..3`, APFS-cloned worktrees + `DerivedData`) | **222.5 MB** | Active `lanes` cap + `laneIdleDays` (default `30` days) |
| Shared repo caches (`compilation-cache` CAS) | **157.8 MB** | `COMPILATION_CACHE_LIMIT_SIZE` (`compilationCacheLimitMB`, default `10G`) |
| Build logs | **0.8 MB** | Rotated daily (14-day retention) |
| Managed simulator clones (2 × `iPhone 18 Pro`) | **9.95 GB** | `simPool.maxClones` + `simPool.idleDays` (`xclane sim prune`) |
| **Total sandbox footprint** | **10.32 GB** | All managed clones auto-pruned once idle past `idleDays` |

---

## 4. `v0.4.0`: Parallel Test Sharding (`--shards N`) & Lane Pre-Warming (`xclane lanes warm`)

### Parallel Test Sharding (`BenchApp`, 12 Tests Across 6 XCTest + Swift Testing Suites)

Measured in steady state on a warm Lane 1 with pre-booted `xclane-*` simulator clones (`12` tests across `4` XCTest suites + `2` Swift Testing `@Suite`s, `2.0s` workload per test = `24.0s` serial test payload):

| Mode | Total Wall Time | Phase 1+2+3 `commandSeconds` | Shard Worker Durations | Passed | End-to-End Speedup |
| --- | ---: | ---: | --- | ---: | ---: |
| `--shards 1` (single simulator, `-parallel-testing-enabled NO`) | **28.88s** | `28.08s` | — | `12/12` | 1.00x |
| `--shards 2` (2 isolated simulator clones) | **21.35s** | `20.07s` | `[15.51s, 15.51s]` | `12/12` | **1.35x** (`1.81x` shard time) |
| `--shards 3` (3 isolated simulator clones) | **18.61s** | `17.18s` | `[12.26s, 12.42s, 12.56s]` | `12/12` | **1.55x** (**2.24x** shard time) |

### Background Lane Pre-Warming (`WorkApp`, 55-File `.xcworkspace` + 4 Local SPM Packages + 1 Remote SPM Package)

Compares Agent 2 starting a fresh cross-worktree build (`wt-2`, 1 edited Swift file) when Lane 2 is cold vs pre-warmed via `xclane lanes warm`:

| Step | Wall Time | Synced / Compiled | Notes |
| --- | ---: | ---: | --- |
| Agent 1 cold Lane 1 (`wt-1`) | **14.65s** | — / `66` | Persists portable `lastBuildArgs` into `state.json` |
| Agent 2 hitting un-warmed cold Lane 3 (`wt-2`) | **13.08s** | — / `66` | Cold `DerivedData` full build |
| `xclane lanes warm --lane 2` (utility QoS replay) | **14.79s** | — | Replays `lastBuildArgs` with `taskpolicy -c utility -d throttle` |
| Agent 2 hitting pre-warmed Lane 2 (`wt-2`) | **3.99s** | `2` / `2` | **3.28x faster** vs cold Lane 3 (recompiles only changed package leaf + app) |

---

## 5. `v0.5.0`: Zero-Config Optimization Engine, `--fast-agent`, `--affected`, Weighted Sharding & `sim slim`

### Real-World App (`mastodon/mastodon-ios`, `1,351` Compiled Swift Files, Out-of-the-Box Defaults)

Measured with the `xclane 0.5.0` release binary using plain `generic/platform=iOS Simulator` build arguments (no manually tuned Xcode build settings):

| Mode | Cold Lane 1 | Cold Lane 2 | Warm 0-Edit | Warm 1-File Edit (`ShareActivityProvider.swift`) | Per-Lane `DerivedData` |
| --- | ---: | ---: | ---: | ---: | ---: |
| `v0.4.0`-equivalent baseline (`--index-store --no-shared-sdk-caches ONLY_ACTIVE_ARCH=NO`) | **211.37s** | **232.96s** | **18.51s** | **21.53s** | `3,504.1 MB` / `3,501.0 MB` |
| **`v0.5.0` zero-config default** (`disableIndexStore`, `shared-sdk`, `arm64`) | **113.21s** (**1.87x**) | **69.78s** (**3.34x**) | **15.55s** (**1.19x**) | **13.95s** (**1.54x**) | `1,415.0 MB` / `1,409.7 MB` (**-59.7%**) |
| **`v0.5.0 --fast-agent`** (skips dSYMs, debug dylib, stdlib copy, validation) | **87.91s** (**2.40x**) | **67.72s** (**3.44x**) | **15.64s** (**1.18x**) | **14.11s** (**1.53x**) | `1,281.1 MB` / `1,277.0 MB` (**-63.4%**) |

Shared `<root>/shared-sdk` allocation sits once at **`~632–634 MB`** across all lanes and repositories rather than duplicating across every lane's `DerivedData`.

### Diff-Aware Selective Testing (`--affected`) on Multi-Target `BenchMulti`

Measured on a 5-target `.xcodeproj` (`CoreKit`, `FeatureUI`, `BenchMultiApp`, `CoreKitTests`, `FeatureUITests`):

| Scenario | Wall Time | Scoped Targets | Passed | Speedup vs Full Warm |
| --- | ---: | --- | ---: | ---: |
| Full scheme test run (warm clone) | **12.83s** | All targets (`CoreKitTests`, `FeatureUITests`) | `2` | 1.00x |
| `--affected` after editing `FeatureUI/FeatureUI.swift` | **6.08s** | `["FeatureUITests"]` (`CoreKitTests` skipped) | `1` | **2.11x faster** |
| `--affected` after editing `README.md` only | **0.07s** | `[]` (`commandSeconds = 0.0s`) | `0` | **183.3x faster** |

### History-Weighted Test Sharding (`--shards 2`, Skewed 11-Test / 5-Suite Fixture)

Workload contains two slow XCTest suites (`SlowSuiteA`, `SlowSuiteB`: 2 × 2.5s each) alongside three fast suites (`FastSuiteA` with 5 tests; `FastSuiteB` and `FastSuiteC` with 1 test each):

| Run | Mode | Wall Time | `commandSeconds` | Shard Worker Durations | Test Counts / Shard |
| --- | --- | ---: | ---: | --- | --- |
| Run 1 (cold `test-timings.json`) | Equal-count LPT fallback | **111.17s**\* | `101.75s` | `[8.39s, 28.92s]` (both slow suites landed on Shard 2) | `[6, 5]` |
| Run 2 (warm `test-timings.json` EMA) | Duration-weighted LPT | **16.99s** | `15.48s` | **`[10.07s, 10.04s]`** (`0.03s` spread; **2.87x** max-shard win) | `[7, 4]` |

_\* Run 1 includes initial cold `build-for-testing` and cloning/booting 2 fresh simulator clones alongside the `[8.39s, 28.92s]` shard execution; Run 2 compares steady-state warm shard execution (`[10.07s, 10.04s]`)._

### Managed Simulator Slimming (`xclane sim slim`, `com.apple.gamed` Protected)

Measured against freshly cloned, shutdown `iPhone 18 Pro` clones using `test-without-building` on pre-built `BenchApp`:

| Clone Type | Disabled Daemons | First-Boot `test-without-building` `commandSeconds` | Warm Run 2 `commandSeconds` |
| --- | ---: | ---: | ---: |
| Stock `xclane-*` clone | `0` | **34.88s** | `3.87s` |
| Slimmed clone (`xclane sim slim`) | `65` (`com.apple.gamed` kept) | **22.30s** (**1.56x faster**, `-36.1%`) | **`3.67s`** (0 regression) |
