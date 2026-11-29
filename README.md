# xclane

Native Swift macOS (`macOS 15+`) Xcode build coordinator for **Antigravity, Claude Code, and OpenAI Codex**: warm fixed-path build slots, Xcode GUI (`windowtab-*`) coordination, managed simulator pooling, and a built-in stdio MCP server.

Inspired by [`xcslot`](https://github.com/ertembiyik/xcslot), rebuilt from the ground up in Swift 6 with zero third-party dependencies.

![How xclane coordinates parallel agents and Xcode](docs/images/xclane-architecture.png)

## Features

- **Warm build slots (`~/Library/Developer/xclane`, override via `$XCLANE_HOME`)**: Mirrors git worktrees via `clonefile(2)` at fixed paths so Xcode keeps incremental builds across parallel branches and agent worktrees.
- **3-tier fast sync, split manifest & conflict-safe write-back**: Reads `.git/index` directly using APFS nanosecond timestamps to bypass racy same-second `git status` re-hashing, separates lightweight slot metadata (`state.json`) from the per-file mirror table (`manifest.json`, skipping rewrites on unchanged syncs), and mirrors diffs via `clonefile(2)` across three tiers: stat hit -> Git blob OID hit (zero file reads across worktrees) -> 64 KB streaming compare for dirty and non-ignored untracked files (`sync.includeIgnored` defaults to `["*.xcconfig"]`), keeping warm wrapper overhead around `~0.11–0.15s`. After a command exits cleanly, **write-back** copies slot-created or modified files back to the source worktree while skipping any file edited concurrently in the worktree so live edits are never clobbered.
- **Kernel `flock(2)` locks & machine permit cap**: Zero `ps` polling, zero stale locks on `SIGKILL`, and machine-wide concurrency permits (`maxConcurrent`) acquired before syncing so slots stay fresh.
- **Xcode GUI (`windowtab-*`) & headless MCP awareness**: Coordinates with Xcode's open GUI window (`windowtab-*` via native Xcode MCP), active `gui-lock` cooperative leases (managed via `xclane gui-lock` or installed client hooks), configured external lockfiles, and live compiler/`XCBBuildService`/`SWBBuildService` activity owned by `Xcode.app` or Xcode 27's headless `Xcode Service.app` (`xcrun mcp-server`). When Xcode is busy, `xclane` waits until it finishes (up to `waitSeconds`, default `3600`; pass `--no-wait` to fail immediately or `--no-yield` to override).
- **Build-flavor & dirty-tree slot selection**: Ranks free slots by matching worktree + build flavor (scheme, configuration, destination, action, and build/cache settings), then same worktree, then warm matching-flavor slots from another worktree (re-syncing in place with the smallest git/dirty diff before opening cold `DerivedData`), then unused (`cold`) slots, then any remaining warm slot. Automatically caps `-jobs` when multiple `xcodebuild` permits are active concurrently.
- **Shared repo caches & multi-package workspaces**: Supports `.xcworkspace`, local & remote SwiftPM dependencies, and `-testPlan`; reuses the user's shared SwiftPM cache (`~/Library/Caches/org.swift.swiftpm` via `-packageCachePath`); maintains a repo-level APFS `SourcePackages` snapshot (and reads Xcode's existing `~/Library/Developer/Xcode/DerivedData` read-only) so Cold Slot 2 bootstraps offline even while Slot 1 is held busy; skips redundant network fetches (`-skipPackageUpdates -onlyUsePackageVersionsFromResolvedFile`) when `Package.resolved` matches; supports opt-in shared LLVM CAS (`--cache` or `"enableCompilationCache": true`, `10G` cap via `COMPILATION_CACHE_LIMIT_SIZE`) with slot-root prefix mapping (`SWIFT_OTHER_PREFIX_MAPPINGS` / `CLANG_OTHER_PREFIX_MAPPINGS`, hitting up to **100%** cross-slot compile tasks); and, when product handouts are requested (`--products-to`, `-derivedDataPath`, or `SYMROOT`/`DSTROOT`/`BUILD_DIR`/`BUILD_ROOT`/`CONFIGURATION_BUILD_DIR`), provides UUID-cached `dsymutil` handouts with `<App>.dSYM/Contents/Resources/<UUID>.plist` `DBGSourcePathRemapping`.
- **Workspace hygiene**: Ignores ephemeral Xcode user state (`xcuserdata`, `.DS_Store`) on untracked sync and write-back while preserving genuine generated files like `Package.resolved`.
- **Bounded storage & physical size reporting**: Caps active per-repo slots (`1..slots`), expires dormant slots idle longer than `slotIdleDays` (default `30` days), runs lazy daily housekeeping (at most once every 24h during `xclane` invocations, or on demand via `xclane slots prune` — no background daemon) to prune stale `.dSYM`s, old logs, oversized CAS, and idle simulators, and reports physical APFS allocation via `xclane status --sizes`.
- **Managed simulator pool, async pre-boot & parallel test sharding (`--shards N`)**: Lazily clones matching `Shutdown` baseline simulators into `xclane-<Device>-<n>` devices (falling back to `simctl create` when matching baselines are `Booted`; created devices are tracked in the same pool and pruned when idle) for test runs, starts background `simctl boot` immediately when leased to overlap simulator boot with compilation, prefers already-`Booted` clones on subsequent runs, disambiguates multi-baseline named destinations on builds without booting or locking, locks explicit `-destination id=<UDID>` test runs with `flock(2)`, and prunes idle clones. With `--shards N` (or `shards: N` in `xclane_test`), `xclane` builds once (`build-for-testing`), enumerates tests (`-enumerate-tests` supporting both XCTest and Swift Testing), balances suites via LPT bin packing (falling back to test-level round-robin when suites `< shards`), and fans `test-without-building` across up to `N` isolated simulator clones concurrently via deadlock-free `leaseMultiple`.
- **Background slot pre-warming (`xclane slots warm`)**: Automatically persists portable replay args (`lastBuildArgs`) after successful builds so idle spare slots can be pre-warmed ahead of parallel agent work (`xclane slots warm --if-idle --background` or MCP `xclane_slots` `action: "warm"`). Skips busy or already-warm slots at `HEAD`, throttles CPU/I/O with `taskpolicy -c utility -d throttle` (`--low-priority`), and stops automatically if an active build or Xcode GUI session starts.
- **Stall watchdog**: Detects silent/flat-CPU wedged builds across descendant process trees and terminates them cleanly with `build_stalled` (exit code 116; default `stallTimeoutSeconds: 300`, `0` disables).
- **Native stdio MCP server & multi-client plugins**: `xclane mcp` exposes `xclane_build`, `xclane_test` (with `shards`), `xclane_run` (each supporting `background: true` for long builds), `xclane_job` (inspect/wait/cancel background jobs), `xclane_status`, `xclane_slots` (`list`, `remove`, `prune`, `warm`), `xclane_sim` (list/prune managed simulators), and `xclane_doctor`.

![Xcode 27.3 and xclane solve different layers](docs/images/xclane-vs-xcode273.png)

## Benchmarks (Xcode 27.2 / Apple M1 Pro)

Measured on [`mastodon/mastodon-ios`](https://github.com/mastodon/mastodon-ios) (`f3dc8d3`, **1,351 compiled Swift files**, `MastodonSDK` + remote SwiftPM packages) as well as two reproducible fixture suites: **`WorkApp`** (55-file multi-package `.xcworkspace` with 4 chained local SwiftPM packages, 1 remote dependency, and `WorkSmoke.xctestplan`) and **`BenchApp`** (63-file SwiftUI `.xcodeproj` + unit test target). See [docs/benchmarks.md](docs/benchmarks.md) for full methodology and storage breakdown.

![Cross-worktree build speedups with xclane](docs/images/xclane-benchmarks.png)

| Workload | Result | Highlight |
| --- | ---: | --- |
| `mastodon-ios` fresh worktree (`wt-2a` / `wt-2b` in warm Slot 1) | **14.71s** / **8.43s** (vs **120.11s** plain cold) | `0` synced, `0` compiled (**8.2x–14.2x faster**; **19.13s** for a 1-file `ShareActivityProvider.swift` edit) |
| `mastodon-ios` cold Slot 2 (`wt-3` **with opt-in `--cache` CAS**) | **58.37s** vs **110.17s** no-CAS (**120.11s** plain cold) | **`1,823 / 1,823` (`100%`) CAS task hits** via `*_OTHER_PREFIX_MAPPINGS` (**2.06x faster** than plain cold) |
| `mastodon-ios` 2 parallel worktree builds (`wt-1` + `wt-2a`) | **25.02s** wall clock | Distinct slots `2` & `1` concurrently (`-jobs` auto-capped, 0 errors) |
| `WorkApp` `.xcworkspace` cross-worktree SPM edit (`wt-2` in warm Slot 1) | **3.94s** (vs **13.63s** plain cold) | `2` synced files, `3` compiled Swift files (**3.46x faster**) |
| `WorkApp` `.xcworkspace` cold Slot 2 **with opt-in `--cache` CAS** | **6.58s** vs **13.83s** | **128 / 138 cacheable tasks (93% hits)** (**2.10x faster**) |
| `BenchApp` 63-file cross-worktree edit (`wt-2` in warm Slot 1) | **3.53s** (vs **8.22s** plain cold) | `1` synced file, `2` compiled Swift files (**2.33x faster**) |
| `BenchApp` 63-file cold Slot 2 **with opt-in `--cache` CAS** | **4.25s** vs **8.53s** | **64 / 74 cacheable tasks (86% CAS hit rate)** (**2.01x faster**) |
| `BenchApp` 12-test / 6-suite sharded test run (`--shards 3` vs `--shards 1`) | **18.61s** vs **28.88s** (`12/12` passed) | Shard execution `[12.26s, 12.42s, 12.56s]` (**2.24x** faster shard time; **1.55x** faster end-to-end) |
| `WorkApp` `.xcworkspace` Agent 2 hitting `xclane slots warm` Slot 2 | **3.99s** (vs **13.08s** cold Slot 3) | Pre-warmed Slot 2 at utility QoS; `2` synced / `2` compiled (**3.28x faster**) |
| 2 parallel worktree `WorkApp` `.xcworkspace` `-testPlan` test runs | **87.88s** wall clock | Distinct slots `3` & `2` + distinct pre-booted `xclane-*` simulator clones; `2/2` tests passed in each |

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
# Build in a warm slot (auto-reuses shared SwiftPM cache + APFS SourcePackages snapshot)
xclane xcodebuild -workspace App.xcworkspace -scheme App -destination 'generic/platform=iOS Simulator' build

# Run tests on an automatically cloned & locked simulator
xclane xcodebuild -workspace App.xcworkspace -scheme App -testPlan UnitSmoke -destination 'platform=iOS Simulator,name=iPhone 18 Pro' test

# Build once (build-for-testing) and fan tests across 3 isolated simulator clones in parallel
xclane xcodebuild --shards 3 -workspace App.xcworkspace -scheme App -destination 'platform=iOS Simulator,name=iPhone 18 Pro' test

# Pre-warm Slot 2 in the background while idle using low-priority utility QoS
xclane slots warm --if-idle --background

# Run an arbitrary command inside a synced warm slot (with write-back)
xclane run -- swift test

# Inspect permits, GUI status, slots, simulators, and physical APFS disk usage
xclane status --sizes --json

# Check toolchain, git repo, and sanitized environment stability vs the last build
xclane doctor --env
```

## Build Performance Tips

- **Dual-architecture simulator builds (`generic/platform=iOS Simulator`):** On Apple Silicon Macs, `generic/platform=iOS Simulator` compiles and links both `arm64` and `x86_64` slices (`CreateUniversalBinary` on every binary/bundle). For faster build-only verification during development, either target a concrete simulator destination (e.g. `-destination 'platform=iOS Simulator,name=iPhone 18 Pro'`) or pass `ARCHS=arm64 ONLY_ACTIVE_ARCH=YES` (`xclane` passes your architecture settings through untouched).
- **Opt-in shared LLVM compilation cache (`--cache` / `"enableCompilationCache": true`):** Off by default (`false`) because LLVM CAS adds ~14s on Slot 1 cold, ~1.8s on small incremental edits, and ~2.5 GB of disk on `mastodon-ios`; pass `--cache` (or set `"enableCompilationCache": true` in config) when running multi-slot builds across parallel agents (`SWIFT_OTHER_PREFIX_MAPPINGS` / `CLANG_OTHER_PREFIX_MAPPINGS` map `<slotDir>=/^slot`, delivering **93–100%** cross-slot CAS task hits and cutting Cold Slot 2 in half). Passing `--no-cache` injects `COMPILATION_CACHE_ENABLE_CACHING=NO` and omits `COMPILATION_CACHE_CAS_PATH`, disabling compile caching even when enabled in `.pbxproj` build settings (and updating the build flavor hash so switching cache modes on the same scheme reports `flavorSwitched: true`).
- **Shared compilation cache cap:** When CAS is enabled, `xclane` passes `COMPILATION_CACHE_LIMIT_SIZE=10G` (`compilationCacheLimitMB`), which LLVM CAS applies per active generation (the live `primary` + `upstream` chained generations can temporarily exceed `10G` during builds). `xcrun llvm-cas --prune` removes only obsolete generations outside the active chain, so `xclane slots prune` and daily housekeeping run `llvm-cas --prune` first and reset the CAS whenever it remains above `1×` `compilationCacheLimitMB` while all slots are idle.

## Configuration

User config lookup order: `$XCLANE_CONFIG` -> `$XDG_CONFIG_HOME/xclane/config.json` -> `~/.config/xclane/config.json`. Override the slots root directory with `$XCLANE_HOME` or `root`. Defaults:

```json
{
  "slots": 3,
  "maxConcurrent": 3,
  "waitSeconds": 3600,
  "stallTimeoutSeconds": 300,
  "enableCompilationCache": false,
  "compilationCacheLimitMB": 10240,
  "slotIdleDays": 30,
  "yieldToXcodeGUI": true,
  "simPool": {
    "autoLease": true,
    "maxClones": 3,
    "idleDays": 7
  }
}
```

- `slots`: `3` active slots per repo
- `maxConcurrent`: `3` concurrent builds machine-wide
- `stallTimeoutSeconds`: `300` idle seconds before `build_stalled` (`0` disables)
- `enableCompilationCache`: `false` (set `true` or pass `--cache` for opt-in shared LLVM CAS)
- `compilationCacheLimitMB`: `10240` (`10G` via `COMPILATION_CACHE_LIMIT_SIZE`)
- `slotIdleDays`: `30` days before dormant slots are pruned
- `simPool`: `autoLease` leases clones on test runs; `maxClones: 3` caps clones per `(device, runtime)` baseline; `idleDays: 7`
- `yieldToXcodeGUI`: `true` (yields to both `Xcode.app` and headless `Xcode Service.app`)

### Per-Repo `.xclane.json`

Optional `.xclane.json` at the repository root customizes gitignored file mirroring, cached `prepare` generators (`pod install`, `xcodegen`, `tuist`), and default simulator targets. Even without `.xclane.json`, `sync.includeIgnored` defaults to `["*.xcconfig"]` and `Tuist.swift` / `Tuist/` projects are auto-detected for `prepare`. `prepare` commands run inside the slot worktree (skipping when hashed file/directory inputs are unchanged and declared outputs exist, preserving unchanged output mtimes; newly generated or modified files follow normal write-back), and `sim` provides defaults when `-destination` omits device/OS:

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
    "osVersion": "27"
  }
}
```

## Locked Slot Worktrees & Cleanup

Each `xclane` slot registers a locked detached git worktree under `~/Library/Developer/xclane/<repo>-<hash>/slots/<n>/src` so `git worktree prune` will not erase warm build caches.

- Inspect slots and physical APFS disk usage: `xclane status --sizes`
- Cleanly remove slots (unlocks the git worktree first, deletes the slot atomically, and runs `git worktree prune`):
  ```sh
  xclane slots remove --all --yes
  ```
- Prune orphan repos, dormant slots, stale `.dSYM`s, old logs, oversized CAS, and idle simulators on demand: `xclane slots prune`
- If you ever delete `~/Library/Developer/xclane` manually by hand, clean up any remaining locked worktree entries in your repo with:
  ```sh
  git worktree list
  git worktree unlock <missing-slot-path> && git worktree prune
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
