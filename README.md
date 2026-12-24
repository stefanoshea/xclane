# xclane

Native Swift macOS (`macOS 15+`) Xcode build coordinator for **Antigravity, Claude Code, and OpenAI Codex**: warm fixed-path build lanes, Xcode GUI (`windowtab-*`) coordination, managed simulator pooling, and a built-in stdio MCP server.

Inspired by [`xcslot`](https://github.com/ertembiyik/xcslot), rebuilt from the ground up in Swift 6 with zero third-party dependencies.

![How xclane coordinates parallel agents and Xcode](docs/images/xclane-architecture.png)

## Features

- **Warm build lanes (`~/Library/Developer/xclane`, override via `$XCLANE_HOME`)**: Mirrors git worktrees via `clonefile(2)` at fixed paths so Xcode keeps incremental builds across parallel branches and agent worktrees.
- **3-tier fast sync, split manifest & conflict-safe write-back**: Reads `.git/index` directly using APFS nanosecond timestamps to bypass racy same-second `git status` re-hashing, separates lightweight lane metadata (`state.json`) from the per-file mirror table (`manifest.json`, skipping rewrites on unchanged syncs), and mirrors diffs via `clonefile(2)` across three tiers: stat hit -> Git blob OID hit (zero file reads across worktrees) -> 64 KB streaming compare for dirty and non-ignored untracked files (`sync.includeIgnored` defaults to `["*.xcconfig"]`), keeping warm wrapper overhead around `~0.11–0.15s`. After a command exits cleanly, **write-back** copies lane-created or modified files back to the source worktree while skipping any file edited concurrently in the worktree so live edits are never clobbered.
- **Kernel `flock(2)` locks, crash-safe FIFO wait queues & machine permit cap**: Zero `ps` polling, zero stale locks on `SIGKILL`, target-aware FIFO ticket queueing across permits and lanes (dropping tickets while yielding to Xcode GUI), `jobId` + child `xcodebuild` PID tracking in `permit-*.owner.json`, `waiters` exposed in `xclane status --json`, and machine-wide concurrency permits (`maxConcurrent`) acquired before syncing so lanes stay fresh.
- **Xcode GUI (`windowtab-*`) & headless MCP awareness**: Coordinates with Xcode's open GUI window (`windowtab-*` via native Xcode MCP), active `gui-lock` cooperative leases (managed via `xclane gui-lock` or installed client hooks), configured external lockfiles, and live compiler/`XCBBuildService`/`SWBBuildService` activity owned by `Xcode.app` or Xcode 27's headless `Xcode Service.app` (`xcrun mcp-server`). When Xcode is busy, `xclane` waits until it finishes (up to `waitSeconds`, default `3600`; pass `--no-wait` to fail immediately or `--no-yield` to override).
- **Build-flavor affinity, scheme platform detection & sticky lane roles**: Normalizes omitted `-configuration` to the scheme's default (`Debug`/`Release`) before hashing/comparing flavors, protects warm `Release`/`watchOS` lanes from `Debug iOS` eviction, supports optional sticky `lanes.roles` in `.xclane.json`, inspects `.xcscheme`/`project.pbxproj` to detect scheme platforms (`iOS`/`watchOS`/`tvOS`/`visionOS`/`macOS`) so iOS `sim.deviceName` never hijacks watchOS/macOS schemes, defaults `xclane build` without `-destination` to `generic/platform=<scheme-platform>` for Simulator schemes, and auto-disables simulator clone leasing/sharding on physical-device destinations. Ranks free lanes by matching worktree + build flavor, then warm matching-flavor lanes from another worktree or detached lane, then same worktree (matching core flavor), then unused (`cold`) lanes, then detached/other warm lanes. If the best warm matching lane is busy and the best free alternative is cold or a different worktree's flavor, `xclane` waits briefly (up to `warmLaneWaitSeconds`, default `60`, scaled to the busy lane's last build duration) before falling back with a warning. Automatically caps `-jobs` when multiple `xcodebuild` permits are active concurrently.
- **Shared repo caches, scoped product handouts & multi-package workspaces**: Supports `.xcworkspace`, local & remote SwiftPM dependencies, and `-testPlan`; reuses the user's shared SwiftPM cache (`~/Library/Caches/org.swift.swiftpm` via `-packageCachePath`); maintains a repo-level APFS `SourcePackages` snapshot (and reads Xcode's existing `~/Library/Developer/Xcode/DerivedData` read-only) so Cold Lane 2 bootstraps offline even while Lane 1 is held busy; skips redundant network fetches (`-skipPackageUpdates -onlyUsePackageVersionsFromResolvedFile`) when `Package.resolved` matches; supports opt-in shared LLVM CAS (`--cache`, `"enableCompilationCache": true`, or `.xclane.json` `cache.compilationCache`) with lane-root prefix mapping (`SWIFT_OTHER_PREFIX_MAPPINGS` / `CLANG_OTHER_PREFIX_MAPPINGS`, hitting up to **100%** cross-lane compile tasks); and scopes product handouts (`--products-to`, with optional `--products-bundles-only` and repeatable `--products-filter <glob>`) to the active `<Config>-<platform>` directory with UUID-cached `dsymutil` remapping (`DBGSourcePathRemapping`).
- **Workspace hygiene**: Ignores ephemeral Xcode user state (`xcuserdata`, `.DS_Store`) on untracked sync and write-back while preserving genuine generated files like `Package.resolved`.
- **Bounded storage, log rotation & parallel physical size reporting**: Caps active per-repo lanes (`1..lanes`), expires dormant lanes idle longer than `laneIdleDays` (default `30` days), detaches lanes whose linked worktree was deleted (`git worktree remove`, reported with `lastSourceExists: false` / `reusable: true`) and clears their `DerivedData` after 24h idle, auto-prunes stale `.xcbuilddata` bundles (`keep: 2` post-build, `keep: 1` on sweep/clean), rotates logs with `logLimitMB` (`50`) / `logRetentionDays` (`7`) while protecting active recent logs, warns in `status --sizes` / `doctor` on oversized unused global caches, supports `xclane clean --stale-caches` (preserving warm lanes), and walks APFS buckets in parallel for `xclane status --sizes` and `xclane lanes list --sizes`.
- **Zero-config fast builds (on by default in `0.5+`) & `--fast-agent`**: Automatically injects `COMPILER_INDEX_STORE_ENABLE=NO` (override with `--index-store`), shares Apple SDK `MODULE_CACHE_DIR`, `SDK_STAT_CACHE_DIR`, and `SDK_EXPLICIT_MODULES_OUTPUT_PATH` across all lanes and repos in `<root>/shared-sdk` (opt out with `--no-shared-sdk-caches`), and scopes `generic/platform=*Simulator` builds on Apple Silicon to `ONLY_ACTIVE_ARCH=YES ARCHS=arm64` (unless `ONLY_ACTIVE_ARCH=`, `ARCHS=`, or `-arch` is passed). For rapid agent iteration loops, add `--fast-agent` (skips dSYMs, debug dylib wrapping, stdlib tool copy, and product validation while keeping XCTest and Swift Testing `file:line` diagnostics intact). Automatically bypassed on `archive`, `install`, `exportArchive`, `clean`, and `analyze`.
- **Managed simulator pool, async pre-boot, slim clones & diff-aware/weighted testing**: Lazily clones matching `Shutdown` baseline simulators into `xclane-<Device>-<n>` devices (falling back to `simctl create` when matching baselines are `Booted`) for test runs, starts background `simctl boot` immediately when leased to overlap simulator boot with compilation, prefers already-`Booted` clones on subsequent runs, locks explicit `-destination id=<UDID>` test runs with `flock(2)`, and prunes idle clones. Run `xclane sim slim --all` (or set `"simPool": { "slimClones": true }`) to disable 65 non-essential background daemons while protecting `com.apple.gamed`. Pass `--affected` (or `--affected-base <ref>`) to walk `XCBuildData/PIFCache` reverse dependencies and run only impacted test targets (skipping test execution in `~0.07s` when no test targets are impacted, falling back safely on manifest/config/unmapped source edits). Pass `--skip-ui-tests` (or heed the automatic hint when `-only-testing` targets only unit tests) to skip detected UI test targets. With `--shards N` (or `shards: N` in `xclane_test`), `xclane` builds once (`build-for-testing`), enumerates XCTest + Swift Testing identifiers with a shorter dedicated timeout, retry, and automatic single-simulator `test-without-building` fallback on stall, balances suites via EMA duration-weighted LPT bin packing (`test-timings.json`), and fans `test-without-building` across up to `N` isolated simulator clones concurrently.
- **Background lane pre-warming (`xclane lanes warm`)**: Automatically persists portable replay args (`lastBuildArgs`) after successful builds so idle spare lanes can be pre-warmed ahead of parallel agent work (`xclane lanes warm --if-idle --background` or MCP `xclane_lanes` `action: "warm"`). Skips busy or already-warm lanes at `HEAD`, throttles CPU/I/O with `taskpolicy -c utility -d throttle` (`--low-priority`), and stops automatically if an active build or Xcode GUI session starts.
- **Build diagnostics, structured warnings & SQLite forensics (`xclane doctor --profile`)**: Returns `warningBreakdown` (`appWarnings` vs `packageWarnings` vs `toolchainWarnings`, including bare `warning:` and `ld: warning:`) plus actionable `hints` in JSON and Markdown outputs, inspects `XCBuildData/build.db` (slowest tasks in the latest build iteration), detects `.xcbuilddata` bloat, and prunes stale `.xcbuilddata` bundles automatically.
- **Sleep-safe stall watchdog & bounded pipe draining**: Uses `CLOCK_UPTIME_RAW` / `ProcessInfo.systemUptime` for `stallTimeoutSeconds` and elapsed job durations (so macOS sleep never triggers false `build_stalled` kills) and drains stdout/stderr with `poll(2)` + a bounded post-exit timeout so orphaned grandchildren holding pipe FDs cannot hang finished `xclane_test` jobs. Terminates wedged builds cleanly with `build_stalled` (exit code 116; default `stallTimeoutSeconds: 300`, `0` disables).
- **CLI aliases & native stdio MCP server**: Supports `xclane build`, `xclane test`, and `--cwd` alongside `--from` across commands. `xclane mcp` exposes `xclane_build`, `xclane_test` (with `shards`, `affected`, `affectedBase`, `skipUITests`, `productsDir`, `productsBundlesOnly`, `productsFilter`, `fastAgent`, `indexStore`, `noSharedSDKCaches`), `xclane_run` (each supporting `background: true` for long builds), `xclane_job` (inspect/wait/cancel background jobs with pre-`xcodebuild` wait progress), `xclane_status`, `xclane_lanes` (`list`, `remove`, `prune`, `clean`, `warm`), `xclane_sim` (`list`, `prune`, `slim`), and `xclane_doctor` (with `checkEnv`, `profile`).

![Xcode 27.3 and xclane solve different layers](docs/images/xclane-vs-xcode273.png)

## Benchmarks (Xcode 27.2 / Apple M1 Pro)

Measured on [`mastodon/mastodon-ios`](https://github.com/mastodon/mastodon-ios) (`f3dc8d3`, **1,351 compiled Swift files**, `MastodonSDK` + remote SwiftPM packages) as well as two reproducible fixture suites: **`WorkApp`** (55-file multi-package `.xcworkspace` with 4 chained local SwiftPM packages, 1 remote dependency, and `WorkSmoke.xctestplan`) and **`BenchApp`** (63-file SwiftUI `.xcodeproj` + unit test target). See [docs/benchmarks.md](docs/benchmarks.md) for full methodology and storage breakdown.

![Cross-worktree build speedups with xclane](docs/images/xclane-benchmarks.png)

| Workload | Result | Highlight |
| --- | ---: | --- |
| **`v0.5.0+` zero-config** on `mastodon-ios` (`1,351` Swift files, generic simulator) | **113.21s** Cold L1 / **69.78s** Cold L2 / **13.95s** 1-file edit | vs **211.37s** L1 / **232.96s** L2 / **21.53s** `v0.4.0` baseline (**1.87x–3.34x faster** cold, **-60%** per-lane `DerivedData`) |
| **`v0.5.0+ --fast-agent`** on `mastodon-ios` (`1,351` Swift files) | **87.91s** Cold L1 / **67.72s** Cold L2 | **2.40x–3.44x faster** cold, **`1.28 GB`** per-lane `DerivedData` (**-63.4%** disk) |
| **`--affected`** selective testing (multi-target `BenchMulti`) | **6.08s** leaf change / **0.07s** docs-only (vs **12.83s** full warm) | Scopes via `PIFCache` (`FeatureUITests` only); skips 0-impact doc diffs completely |
| **History-weighted `--shards 2`** (skewed 11-test / 5-suite suite) | **16.99s** Run 2 (shard workers `[10.07s, 10.04s]`) | EMA timings fix Run 1 imbalance (`[8.39s, 28.92s]` -> `0.03s` spread, **2.87x** max-shard win) |
| **`xclane sim slim`** (65 background daemons disabled, `com.apple.gamed` kept) | **22.30s** first-boot test vs **34.88s** stock clone | **1.56x faster** (`-36.1%`) fresh simulator boot + **3.67s** warm Run 2 parity |
| `mastodon-ios` fresh worktree (`wt-2a` / `wt-2b` in warm Lane 1) | **14.71s** / **8.43s** (vs **120.11s** plain cold) | `0` synced, `0` compiled (**8.2x–14.2x faster**; **19.13s** for a 1-file `ShareActivityProvider.swift` edit) |
| `mastodon-ios` cold Lane 2 (`wt-3` **with opt-in `--cache` CAS**) | **58.37s** vs **110.17s** no-CAS (**120.11s** plain cold) | **`1,823 / 1,823` (`100%`) CAS task hits** via `*_OTHER_PREFIX_MAPPINGS` (**2.06x faster** than plain cold) |
| `mastodon-ios` 2 parallel worktree builds (`wt-1` + `wt-2a`) | **25.02s** wall clock | Distinct lanes `2` & `1` concurrently (`-jobs` auto-capped, 0 errors) |
| `WorkApp` `.xcworkspace` cross-worktree SPM edit (`wt-2` in warm Lane 1) | **3.94s** (vs **13.63s** plain cold) | `2` synced files, `3` compiled Swift files (**3.46x faster**) |
| `BenchApp` 12-test / 6-suite sharded test run (`--shards 3` vs `--shards 1`) | **18.61s** vs **28.88s** (`12/12` passed) | Shard execution `[12.26s, 12.42s, 12.56s]` (**2.24x** faster shard time; **1.55x** faster end-to-end) |
| `WorkApp` `.xcworkspace` Agent 2 hitting `xclane lanes warm` Lane 2 | **3.99s** (vs **13.08s** cold Lane 3) | Pre-warmed Lane 2 at utility QoS; `2` synced / `2` compiled (**3.28x faster**) |

## Install

**Requirements:** macOS 15+, Xcode, and a git repository (building from source also requires Swift 6 / `swift-tools-version: 6.0`).

### Homebrew (recommended)

```sh
brew install stefanoshea/tap/xclane
xclane plugin install --client all
```

### Quick install script (prebuilt Apple Silicon binary)

```sh
curl -fsSL https://raw.githubusercontent.com/stefanoshea/xclane/main/scripts/install.sh | sh
xclane plugin install --client all
```

Or run both in one command: `curl -fsSL https://raw.githubusercontent.com/stefanoshea/xclane/main/scripts/install.sh | sh -s -- --client all` (make sure `~/.local/bin` is on your `PATH`).

### Build from source

```sh
git clone https://github.com/stefanoshea/xclane.git
cd xclane
swift build -c release
.build/release/xclane plugin install --client all
```

### Client integrations

`--client` accepts `antigravity` (default), `claude`, `codex`, or `all`. The binary embeds the plugin bundle so `xclane plugin install` works standalone without a local checkout. For source/script installs, it installs `~/.local/bin/xclane` (Homebrew installs keep `/opt/homebrew/bin/xclane` authoritative), registers the MCP server/skills/rules, and installs `PreToolUse`/`PostToolUse` hooks (which intercept raw `xcodebuild` commands to route through `xclane` and automatically acquire/release `xclane gui-lock` around native Xcode MCP build/test calls):
- **Antigravity**: `~/.gemini/config/plugins/xclane` (MCP server, skill, rules, lifecycle hooks)
- **Claude Code**: `~/.claude.json` (`mcpServers.xclane`), `~/.claude/skills/xclane/SKILL.md`, and `~/.claude/settings.json` (`PreToolUse`/`PostToolUse` hooks)
- **OpenAI Codex**: `~/.codex/config.toml` (`[mcp_servers.xclane]`), `~/.codex/skills/xclane/SKILL.md`, and `~/.codex/hooks.json`

Or register the MCP server manually (for Antigravity, use `xclane plugin install --client antigravity`):
```sh
claude mcp add -s user xclane -- xclane mcp
codex mcp add xclane -- xclane mcp
```

To remove installed client integrations cleanly (without touching other MCP servers or hooks), run `xclane plugin uninstall --client all` (pass `--remove-binary` if installed via script/source; Homebrew users run `brew uninstall xclane`).

## Quick Start

`xclane` flags (`--no-yield`, `--cache`, `--no-cache`, `--no-wait`, `--products-to <dir>`, `--summary`, `--json`, etc.) go **before** `xcodebuild` arguments (`xclane xcodebuild [xclane-opts] <xcodebuild-args...>`):

```sh
# Build in a warm lane (auto-reuses shared SwiftPM cache + APFS SourcePackages snapshot)
xclane xcodebuild -workspace App.xcworkspace -scheme App -destination 'generic/platform=iOS Simulator' build

# Run tests on an automatically cloned & locked simulator
xclane xcodebuild -workspace App.xcworkspace -scheme App -testPlan UnitSmoke -destination 'platform=iOS Simulator,name=iPhone 18 Pro' test

# Run fast agent verification (skips dSYMs/debug dylibs/validation)
xclane xcodebuild --fast-agent -workspace App.xcworkspace -scheme App -destination 'generic/platform=iOS Simulator' build

# Run only test targets impacted by uncommitted / branch changes (via PIFCache)
xclane xcodebuild --affected -workspace App.xcworkspace -scheme App -destination 'platform=iOS Simulator,name=iPhone 18 Pro' test

# Slim managed simulator clones (disables 65 background daemons while keeping com.apple.gamed)
xclane sim slim --all

# Build once (build-for-testing) and fan tests across 3 isolated simulator clones in parallel
xclane xcodebuild --shards 3 -workspace App.xcworkspace -scheme App -destination 'platform=iOS Simulator,name=iPhone 18 Pro' test

# Pre-warm Lane 2 in the background while idle using low-priority utility QoS
xclane lanes warm --if-idle --background

# Run an arbitrary command inside a synced warm lane (with write-back)
xclane run -- swift test

# Build or test using the thin CLI aliases (defaults destination to Simulator when configured)
xclane build --cwd /path/to/repo -scheme App
xclane test --cwd /path/to/repo --skip-ui-tests -scheme App -only-testing:AppTests

# Inspect permits, waiters, GUI status, lanes, simulators, and parallel APFS disk usage
xclane status --cwd /path/to/repo --sizes --json

# Reclaim unused compilation/dSYM caches, old .xcbuilddata, and logs while keeping warm lanes
xclane clean --stale-caches --yes

# Check toolchain, git repo, build.db profile + .xcbuilddata bloat, and sanitized env stability
xclane doctor --env --profile
```

## Build Performance Tips

- **Zero-config `v0.5.0+` optimizations (automatic on `build`/`test`/`build-for-testing`):** By default, `xclane` injects `COMPILER_INDEX_STORE_ENABLE=NO`, shares Apple SDK `MODULE_CACHE_DIR` / `SDK_STAT_CACHE_DIR` / `SDK_EXPLICIT_MODULES_OUTPUT_PATH` across all lanes/repos under `<root>/shared-sdk`, and narrows `generic/platform=*Simulator` builds on Apple Silicon to `ONLY_ACTIVE_ARCH=YES ARCHS=arm64`. All optimizations are skipped automatically on `archive`, `install`, `exportArchive`, `clean`, and `analyze`. Override any setting individually with `--index-store`, `--no-shared-sdk-caches`, or explicit `ONLY_ACTIVE_ARCH=NO` / `ARCHS=...` / `-arch ...`.
- **`--fast-agent` mode:** Adds `GCC_GENERATE_DEBUGGING_SYMBOLS=NO`, `ENABLE_DEBUG_DYLIB=NO`, `VALIDATE_PRODUCT=NO`, and `DONT_RUN_SWIFT_STDLIB_TOOL=YES`, cutting Cold Lane 1 on `mastodon-ios` to **87.91s** (2.40x faster than baseline) while preserving XCTest and Swift Testing `file:line` failure diagnostics.
- **Opt-in shared LLVM compilation cache (`--cache` / `"enableCompilationCache": true`):** Off by default (`false`) because LLVM CAS adds ~14s on Lane 1 cold, ~1.8s on small incremental edits, and ~2.5 GB of disk on `mastodon-ios`; pass `--cache` (or set `"enableCompilationCache": true` in config) when running multi-lane builds across parallel agents (`SWIFT_OTHER_PREFIX_MAPPINGS` / `CLANG_OTHER_PREFIX_MAPPINGS` map `<laneDir>=/^slot`, delivering **93–100%** cross-lane CAS task hits and cutting Cold Lane 2 in half). Passing `--no-cache` injects `COMPILATION_CACHE_ENABLE_CACHING=NO` and omits `COMPILATION_CACHE_CAS_PATH`, disabling compile caching even when enabled in `.pbxproj` build settings (and updating the build flavor hash so switching cache modes on the same scheme reports `flavorSwitched: true`).
- **Stick to one cache mode per repo (and use `--lane <n>` when pinning):** Default mode and `--cache` produce distinct build flavors. Switching modes in the same lane triggers a full rebuild and keeps outputs for both modes inside that lane's `DerivedData` (roughly doubling per-lane disk usage). Pick one mode per repository — either keep the default or set `"enableCompilationCache": true` / always pass `--cache` — and pass `--lane <n>` if you explicitly want to pin a build to a separate lane.
- **Shared compilation cache cap:** When CAS is enabled, `xclane` passes `COMPILATION_CACHE_LIMIT_SIZE=10G` (`compilationCacheLimitMB`), which Xcode enforces across builds. During `xclane lanes prune` and daily housekeeping (when no lane in the repo is held), `xclane` runs `llvm-cas --prune` whenever the cache exceeds `1×` `compilationCacheLimitMB`, and only resets the CAS as a safety valve if it still exceeds `2×` `compilationCacheLimitMB` after pruning (reporting `cacheReset: true` in `BuildSummary` and printing the action in status output). On `SIGINT`/`SIGTERM`, `xclane` forwards the signal to `xcodebuild` and waits up to 5s before escalating so active compilers can finish their CAS writes.

## Configuration

User config lookup order: `$XCLANE_CONFIG` -> `$XDG_CONFIG_HOME/xclane/config.json` -> `~/.config/xclane/config.json`. Override the storage root directory with `$XCLANE_HOME` or `root`. Defaults:

```json
{
  "lanes": 3,
  "maxConcurrent": 3,
  "waitSeconds": 3600,
  "warmLaneWaitSeconds": 60,
  "stallTimeoutSeconds": 300,
  "enableCompilationCache": false,
  "compilationCacheLimitMB": 10240,
  "disableIndexStore": true,
  "shareSDKCaches": true,
  "singleArchSimulator": true,
  "fastAgentMode": false,
  "laneIdleDays": 30,
  "logLimitMB": 50,
  "logRetentionDays": 7,
  "yieldToXcodeGUI": true,
  "simPool": {
    "autoLease": true,
    "maxClones": 3,
    "idleDays": 7,
    "slimClones": false
  }
}
```

- `lanes`: `3` active lanes per repo (`slots` still accepted as a legacy key)
- `maxConcurrent`: `3` concurrent builds machine-wide
- `warmLaneWaitSeconds`: `60` max seconds to wait for a busy warm matching lane (scaled to its last `commandSeconds`) before falling back to a cold/other-flavor lane (`0` disables waiting)
- `stallTimeoutSeconds`: `300` idle seconds before `build_stalled` (`0` disables)
- `enableCompilationCache`: `false` (set `true` or pass `--cache` for opt-in shared LLVM CAS)
- `compilationCacheLimitMB`: `10240` (`10G` via `COMPILATION_CACHE_LIMIT_SIZE`)
- `disableIndexStore`: `true` (injects `COMPILER_INDEX_STORE_ENABLE=NO`; override with `--index-store`)
- `shareSDKCaches`: `true` (shares `MODULE_CACHE_DIR`, `SDK_STAT_CACHE_DIR`, and `SDK_EXPLICIT_MODULES_OUTPUT_PATH` under `<root>/shared-sdk`)
- `singleArchSimulator`: `true` (uses `ONLY_ACTIVE_ARCH=YES ARCHS=arm64` on Apple Silicon `generic/platform=*Simulator` builds)
- `fastAgentMode`: `false` (set `true` or pass `--fast-agent` to skip dSYMs/debug dylibs/validation/stdlib copy)
- `laneIdleDays`: `30` days before dormant lanes are pruned
- `logLimitMB`: `50` max MB of retained logs per repo (`0` disables byte cap)
- `logRetentionDays`: `7` days before old logs rotate (`0` disables age cap; active logs stay protected)
- `simPool`: `autoLease` leases clones on test runs; `maxClones: 3` caps clones per `(device, runtime)` baseline; `idleDays: 7`; `slimClones: false` (`true` auto-slims newly created clones)
- `yieldToXcodeGUI`: `true` (yields to both `Xcode.app` and headless `Xcode Service.app`)

### Per-Repo `.xclane.json`

Optional `.xclane.json` at the repository root customizes gitignored file mirroring, cached `prepare` generators (`pod install`, `xcodegen`, `tuist`), and default simulator targets. Even without `.xclane.json`, `sync.includeIgnored` defaults to `["*.xcconfig"]` and `Tuist.swift` / `Tuist/` projects are auto-detected for `prepare`. `prepare` commands run inside the lane worktree (skipping when hashed file/directory inputs are unchanged and declared outputs exist, preserving unchanged output mtimes; newly generated or modified files follow normal write-back), and `sim` provides defaults when `-destination` omits device/OS:

```json
{
  "sync": {
    "includeIgnored": ["*.xcconfig", "App/Secrets.plist"]
  },
  "prepare": [
    {
      "name": "xcodegen",
      "run": ["xcodegen", "generate"],
      "inputs": ["project.yml", "Specs"],
      "outputs": ["App.xcodeproj"]
    }
  ],
  "sim": {
    "deviceName": "iPhone 18 Pro",
    "osVersion": "27",
    "watchos": {
      "deviceName": "Apple Watch Ultra"
    }
  },
  "lanes": {
    "roles": [
      { "lane": 3, "configuration": "Release" },
      { "platform": "watchOS Simulator" }
    ]
  },
  "cache": {
    "compilationCache": true,
    "compilationCacheLimitMB": 4096
  }
}
```

## Locked Lane Worktrees & Cleanup

Each `xclane` lane registers a locked detached git worktree under `~/Library/Developer/xclane/<repo>-<hash>/slots/<n>/src` so `git worktree prune` will not erase warm build caches.

- Inspect lanes and physical APFS disk usage: `xclane status --sizes`
- Cleanly remove lanes (unlocks the git worktree first, deletes the lane atomically, and runs `git worktree prune`):
  ```sh
  xclane lanes remove --all --yes
  ```
- Prune orphan repos, dormant lanes, stale `.dSYM`s, old logs, oversized CAS, and idle simulators on demand: `xclane lanes prune`
- If you ever delete `~/Library/Developer/xclane` manually by hand, clean up any remaining locked worktree entries in your repo with:
  ```sh
  git worktree list
  git worktree unlock <missing-lane-path> && git worktree prune
  ```

## Testing, Evals & Benchmarks

Build `.build/release/xclane` (`swift build -c release`) before running the Python eval or benchmark scripts:

```sh
swift test                                                     # Unit & integration tests
python3 scripts/run-evals.py --bin .build/release/xclane       # Fast sandboxed CLI, MCP, hook & security evals
python3 scripts/run-live-xcode-evals.py --bin .build/release/xclane  # Real Xcode + simulator integration evals
python3 scripts/run-benchmarks.py --bin .build/release/xclane  # Reproduces the benchmark table
```

## Learnings

See [docs/LEARNINGS.md](docs/LEARNINGS.md) for verified findings and fixes from dogfooding `xclane` on macOS 27 / Xcode 27 / Antigravity.
