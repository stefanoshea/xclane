# xclane Benchmarks

Real-world timings, LLVM CAS cross-slot hit rates, parallel test isolation, and physical APFS disk allocation measured against **Xcode 27.2** and **CoreSimulator** using [`scripts/run-benchmarks.py`](../scripts/run-benchmarks.py).

## Environment

- **Machine**: Apple M1 Pro (10 CPU cores, 32 GB RAM)
- **OS**: macOS 27.0.1 (`26A434`)
- **Xcode / SDK**: Xcode 27.2 (`27B52`), iOS 27.2 Simulator runtime
- **Configuration**: `slots: 3`, `maxConcurrent: 2`, `compilationCacheLimitMB: 10240` (`10G` CAS cap)

---

## 1. Real-World Open-Source App (`Dimillian/IceCubesApp`, 1,761 Compiled Swift Files)

Measured with `xclane 0.2.4` on [`Dimillian/IceCubesApp`](https://github.com/Dimillian/IceCubesApp) at commit [`98098b9`](https://github.com/Dimillian/IceCubesApp/commit/98098b9) (`431` tracked `.swift` files across `IceCubesApp.xcodeproj`, 13 local SwiftPM packages, and remote dependencies -> **`1,761` compiled Swift files** on a cold build) across detached git worktrees (`wt-cold`, `wt-1`, `wt-2`, `wt-3`) with `IceCubesApp.xcconfig` copied from `IceCubesApp.xcconfig.template`:

```sh
xcodebuild -project IceCubesApp.xcodeproj -scheme IceCubesApp \
  -destination 'generic/platform=iOS Simulator' \
  CODE_SIGNING_ALLOWED=NO COMPILER_INDEX_STORE_ENABLE=NO ONLY_ACTIVE_ARCH=YES \
  -skipMacroValidation -skipPackagePluginValidation build
```

| Scenario | Wall Time | Synced Files | Compiled Swift | Notes |
| --- | ---: | ---: | ---: | --- |
| Plain `xcodebuild` cold (`wt-cold`, isolated `-derivedDataPath`, no CAS) | **138.09s** | — | 1,761 | Baseline fresh worktree cold compile |
| `xclane` Slot 1 cold (`wt-1`, CAS enabled) | **138.17s** | 1 | 1,761 | Seeds shared LLVM CAS (`sync`: `0.27s`, `setup`: `0.28s`) |
| `xclane` Slot 1 warm from fresh worktree (`wt-2`, 0 edits, distinct agent env) | **9.26s** | 0 | 0 | **14.91x faster** than plain cold; `TERM_SESSION_ID` & `CLAUDE_CODE_SESSION_ID` stripped (`sync`: `0.09s`) |
| `xclane` Slot 1 cross-worktree 1-file edit (`wt-2`, `IceCubesApp/App/Main/AppView.swift`) | **9.47s** | 1 | 1 | **14.58x faster** than plain cold; recompiles only the edited SwiftUI file |
| `xclane` Slot 2 cold **with shared CAS + `SourcePackages` bootstrap** (`wt-3`) | **100.20s** | 1 | 1,761 | **1.38x faster** than plain cold (**1,850 / 2,632 cacheable tasks = 70% hits**, `bootstrap`: `0.11s`) |

Physical APFS allocation measured immediately after building 2 `IceCubesApp` slots (`xclane status --sizes --json`):

| Component | Physical Size | Notes |
| --- | ---: | --- |
| Build slots (`slots/1..2`, incl. APFS-cloned repo + `DerivedData` + `SourcePackages`) | **7.70 GiB** (`8.27 GB`) | `3.87 GiB` (Slot 1) + `3.83 GiB` (Slot 2); capped at `slots` (`3`) regardless of worktree count |
| Shared LLVM compilation cache (`compilation-cache` CAS) | **2.80 GiB** (`3.00 GB`) | Shared across all slots; bounded by `compilationCacheLimitMB` (`10G`) |
| Shared SwiftPM cache (`package-cache`) | **164.2 MiB** (`172.2 MB`) | Shared across all slots |
| Build logs | **13.2 MiB** (`13.8 MB`) | Rotated daily (14-day retention) |
| **Total sandbox footprint** (2 built `IceCubesApp` slots, 0 simulators leased) | **10.67 GiB** (`11.46 GB`) | Managed simulator clones (`~5 GB` each) leased only on `test` runs |

---

## 2. Multi-Package `.xcworkspace` + SwiftPM (`WorkApp`, 55 Swift Files)

Generated multi-package workspace containing `WorkApp.xcworkspace`, `WorkApp` + `WorkAppTests`, `WorkSmoke.xctestplan`, 4 chained local SwiftPM packages (`CoreKit`, `AnalyticsKit`, `FeatureFeed`, `FeatureProfile`), and 1 tagged git SwiftPM dependency (`RemoteDesignTokens`), across 2 git worktrees (`wt-1` and `wt-2` with 1 edited leaf file inside `Packages/FeatureFeed`):

```sh
swift build -c release
python3 scripts/run-benchmarks.py --bin .build/release/xclane --workspace --modules-per-pkg 12 --json
```

| Scenario | Wall Time | Synced Files | Compiled Swift | Notes |
| --- | ---: | ---: | ---: | --- |
| Plain `xcodebuild -workspace` cold (no CAS) | **13.13s** | — | — | Explicit `-destination id=<udid>` baseline |
| Plain `xcodebuild -workspace` warm repeat | **2.28s** | — | — | Same worktree & `DerivedData` |
| `xclane` Slot 1 cold (`wt-1`, CAS enabled) | **11.37s** | — | 66 | Resolves remote + local SPM packages & seeds shared CAS |
| `xclane` Slot 1 warm repeat (`wt-1`, 0 edits) | **2.96s** | 0 | 0 | Zero files synced or compiled |
| `xclane` Slot 1 cross-worktree (`wt-2`, 1 edited SPM file) | **3.96s** | 2 | 3 | **3.32x faster** than plain cold; recompiles only changed package leaf + dependents |
| `xclane` Slot 2 cold **without CAS** (`--no-cache`, `wt-2`) | **13.17s** | — | — | Cold Slot 2 `DerivedData` + fresh SPM resolution |
| `xclane` Slot 2 cold **with shared CAS + `SourcePackages` bootstrap** | **6.83s** | — | — | **1.93x faster** cold Slot 2 (**92 / 138 cacheable tasks = 67% hits**, 184 hit remarks) |
| 2 parallel `.xcworkspace` builds (`wt-1` + `wt-2`) | **7.35s** | — | — | Slots `[3, 2]` concurrently (`-jobs 5` auto-cap, 0 errors) |
| 2 parallel `-testPlan WorkSmoke` runs (`wt-1` + `wt-2`) | **69.35s** | — | — | Slots `[3, 2]`, auto-leased `xclane-*` simulators, `[2, 2]` XCTest + Swift Testing passed |

Physical APFS allocation immediately after the 3-slot + 2-simulator `.xcworkspace` run (`xclane status --sizes --json`):
- Build slots (`slots/1..3` incl. APFS-cloned `SourcePackages` & `DerivedData`): **334.2 MB**
- Shared repo CAS cache (`compilation-cache`): **214.4 MB**
- Build logs: **1.8 MB**
- 2 managed `iPhone 18 Pro` simulator clones: **9.99 GB** (`simPool.idleDays` auto-prunes idle clones)

---

## 3. Single-Project SwiftUI iOS App (`BenchApp`, 63 Swift Files)

Generated single-project SwiftUI iOS app (`BenchApp.swift`, `Registry.swift`, 60 `Module*.swift` files, plus `BenchAppTests.swift` with XCTest and Swift Testing) across 2 git worktrees (`wt-1` and `wt-2` with 1 edited leaf file `Module000.swift`):

```sh
swift build -c release
python3 scripts/run-benchmarks.py --bin .build/release/xclane --files 60 --json
```

| Scenario | Wall Time | Synced Files | Compiled Swift | Notes |
| --- | ---: | ---: | ---: | --- |
| Plain `xcodebuild` cold (isolated worktree, no CAS) | **8.22s** | — | — | Explicit `-destination id=<udid>` baseline |
| Plain `xcodebuild` warm repeat (no edits) | **1.66s** | — | — | Same worktree & `DerivedData` |
| `xclane` Slot 1 cold (`wt-1`, CAS enabled) | **6.88s** | — | 72 | Populates shared `compilation-cache` CAS |
| `xclane` Slot 1 warm repeat (`wt-1`, 0 edits) | **2.28s** | 0 | 0 | 3-tier stat hit; zero files copied or compiled |
| `xclane` Slot 1 cross-worktree (`wt-2`, 1 edited file) | **3.53s** | 1 | 2 | **2.33x faster** than plain cold; recompiles only changed leaf + dependent |
| `xclane` Slot 2 cold **without CAS** (`--no-cache`, `wt-2`) | **8.53s** | — | — | Cold Slot 2 `DerivedData`, CAS disabled |
| `xclane` Slot 2 cold **with shared CAS** (`wt-2`) | **4.25s** | — | — | **2.01x faster** than cold without CAS (**64 / 74 cacheable tasks = 86% hits**) |
| 2 parallel worktree builds (`wt-1` + `wt-2`) | **3.84s** | — | — | Slots `[3, 2]` concurrently (`-jobs 5` auto-cap, 0 errors) |
| 2 parallel worktree test runs (`wt-1` + `wt-2`) | **73.31s** | — | — | Slots `[3, 2]`, auto-leased `xclane-*` simulators, `[2, 2]` tests passed |

Physical APFS storage breakdown after the 63-file `BenchApp` run (`xclane status --sizes --json`):

| Component | Physical Size | Guardrail / Housekeeping Control |
| --- | ---: | --- |
| Build slots (`slots/1..3`, APFS-cloned worktrees + `DerivedData`) | **222.5 MB** | Active `slots` cap + `slotIdleDays` (default `30` days) |
| Shared repo caches (`compilation-cache` CAS) | **157.8 MB** | `COMPILATION_CACHE_LIMIT_SIZE` (`compilationCacheLimitMB`, default `10G`) |
| Build logs | **0.8 MB** | Rotated daily (14-day retention) |
| Managed simulator clones (2 × `iPhone 18 Pro`) | **9.95 GB** | `simPool.maxClones` + `simPool.idleDays` (`xclane sim prune`) |
| **Total sandbox footprint** | **10.32 GB** | All managed clones auto-pruned once idle past `idleDays` |
