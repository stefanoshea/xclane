# xclane

Native Swift macOS (`macOS 15+`) Xcode build coordinator for **Antigravity, Claude Code, and OpenAI Codex**: warm fixed-path build slots, Xcode GUI (`windowtab-*`) coordination, managed simulator pooling, and a built-in stdio MCP server.

Inspired by [`xcslot`](https://github.com/ertembiyik/xcslot), rebuilt from the ground up in Swift 6 with zero third-party dependencies.

![How xclane coordinates parallel agents and Xcode](docs/images/xclane-architecture.png)

## Features

- **Warm build slots (`~/Library/Developer/xclane`, override via `$XCLANE_HOME`)**: Mirrors git worktrees via `clonefile(2)` at fixed paths so Xcode keeps incremental builds across parallel branches and agent worktrees.
- **3-tier fast sync & conflict-safe write-back**: Stat hit -> Git blob OID hit (zero file reads across worktrees) -> 64 KB streaming compare for dirty and non-ignored untracked files (`sync.includeIgnored` mirrors selected gitignored files, defaulting to `["*.xcconfig"]`). After a command exits cleanly, **write-back** copies slot-created or modified files back to the source worktree while skipping any file edited concurrently in the worktree so live edits are never clobbered.
- **Kernel `flock(2)` locks & machine permit cap**: Zero `ps` polling, zero stale locks on `SIGKILL`, and machine-wide concurrency permits (`maxConcurrent`) acquired before syncing so slots stay fresh.
- **Xcode GUI (`windowtab-*`) & headless MCP awareness**: Coordinates with Xcode's open GUI window (`windowtab-*` via native Xcode MCP), active `gui-lock` cooperative leases (managed via `xclane gui-lock` or installed client hooks), configured external lockfiles, and live compiler/`XCBBuildService`/`SWBBuildService` activity owned by `Xcode.app` or Xcode 27's headless `Xcode Service.app` (`xcrun mcp-server`). When Xcode is busy, `xclane` waits until it finishes (up to `waitSeconds`, default `3600`; pass `--no-wait` to fail immediately or `--no-yield` to override).
- **Build-flavor & dirty-tree slot selection**: Ranks free slots by matching worktree + build flavor (scheme, configuration, destination, action, and build/cache settings), then same worktree, then unused (`cold`) slots, then warm slots from another worktree with the smallest git/dirty diff (re-syncing in place rather than wiping `DerivedData`). Automatically caps `-jobs` when multiple machine permits are active concurrently.
- **Shared repo caches & multi-package workspaces**: Supports `.xcworkspace`, local & remote SwiftPM dependencies, and `-testPlan`; injects `-packageCachePath`, `COMPILATION_CACHE_ENABLE_CACHING=YES`, and `COMPILATION_CACHE_CAS_PATH` (LLVM Content-Addressable Storage / CAS, default `10G` cap via `COMPILATION_CACHE_LIMIT_SIZE`) with Swift/Clang prefix mapping for cross-slot CAS hits; APFS-clones `SourcePackages/{repositories,checkouts,artifacts}` across slots or read-only from Xcode's existing `~/Library/Developer/Xcode/DerivedData` (without modifying Xcode's copy) with `workspace-state.json` path rewriting; skips redundant network package fetches (`-skipPackageUpdates -onlyUsePackageVersionsFromResolvedFile`) when `Package.resolved` is unchanged; and, when product handouts are requested (`--products-to`, `-derivedDataPath`, or `SYMROOT`/`DSTROOT`/`BUILD_DIR`/`BUILD_ROOT`/`CONFIGURATION_BUILD_DIR`), provides UUID-cached `dsymutil` handouts with `<App>.dSYM/Contents/Resources/<UUID>.plist` `DBGSourcePathRemapping`.
- **Workspace hygiene**: Ignores ephemeral Xcode user state (`xcuserdata`, `.DS_Store`) on untracked sync and write-back while preserving genuine generated files like `Package.resolved`.
- **Bounded storage & physical size reporting**: Caps active per-repo slots (`1..slots`), expires dormant slots idle longer than `slotIdleDays` (default `30` days), runs lazy daily housekeeping (at most once every 24h during `xclane` invocations, or on demand via `xclane slots prune` — no background daemon) to prune stale `.dSYM`s, old logs, oversized CAS, and idle simulators, and reports physical APFS allocation via `xclane status --sizes`.
- **Managed simulator pool**: Lazily clones matching `Shutdown` baseline simulators into `xclane-<Device>-<n>` devices (falling back to `simctl create` when matching baselines are `Booted`; created devices are tracked in the same pool and pruned when idle) for test runs, disambiguates multi-baseline named destinations on builds without booting or locking, locks explicit `-destination id=<UDID>` test runs with `flock(2)`, and prunes idle clones.
- **Stall watchdog**: Detects silent/flat-CPU wedged builds across descendant process trees and terminates them cleanly with `build_stalled` (exit code 116; default `stallTimeoutSeconds: 300`, `0` disables).
- **Native stdio MCP server & multi-client plugins**: `xclane mcp` exposes `xclane_build`, `xclane_test`, `xclane_run` (each supporting `background: true` for long builds), `xclane_job` (inspect/wait/cancel background jobs), `xclane_status`, `xclane_slots`, `xclane_sim` (list/prune managed simulators), and `xclane_doctor`.

![Xcode 27.3 and xclane solve different layers](docs/images/xclane-vs-xcode273.png)

## Benchmarks (Xcode 27.2 / Apple M1 Pro)

Measured on [`Dimillian/IceCubesApp`](https://github.com/Dimillian/IceCubesApp) (`98098b9`, **1,761 compiled Swift files**, 13 local + remote SwiftPM packages) as well as two reproducible fixture suites: **`WorkApp`** (55-file multi-package `.xcworkspace` with 4 chained local SwiftPM packages, 1 remote dependency, and `WorkSmoke.xctestplan`) and **`BenchApp`** (63-file SwiftUI `.xcodeproj` + unit test target). See [docs/benchmarks.md](docs/benchmarks.md) for full methodology and storage breakdown.

![Cross-worktree build speedups with xclane](docs/images/xclane-benchmarks.png)

| Workload | Result | Highlight |
| --- | ---: | --- |
| `IceCubesApp` fresh worktree (`wt-2` in warm Slot 1) | **9.26s** (vs **138.09s** plain cold) | `0` synced files, `0` compiled Swift files (**14.91x faster**; **9.47s** for a 1-file `AppView.swift` edit) |
| `IceCubesApp` cold Slot 2 **with shared CAS + `SourcePackages` bootstrap** | **100.20s** (vs **138.09s** plain cold) | **1,850 / 2,632 cacheable tasks (70% CAS hits)**, `0.11s` bootstrap (**1.38x faster**) |
| `WorkApp` `.xcworkspace` cross-worktree SPM edit (`wt-2` in warm Slot 1) | **3.96s** (vs **13.13s** plain cold) | `2` synced files, `3` compiled Swift files (**3.32x faster**) |
| `WorkApp` `.xcworkspace` cold Slot 2 **with CAS + `SourcePackages` bootstrap** vs **without CAS** | **6.83s** vs **13.17s** | **92 / 138 cacheable tasks (67% hits)** (**1.93x faster**) |
| `BenchApp` 63-file cross-worktree edit (`wt-2` in warm Slot 1) | **3.53s** (vs **8.22s** plain cold) | `1` synced file, `2` compiled Swift files (**2.33x faster**) |
| `BenchApp` 63-file cold Slot 2 **with shared CAS** vs **without CAS** | **4.25s** vs **8.53s** | **64 / 74 cacheable tasks (86% CAS hit rate)** (**2.01x faster**) |
| 2 parallel worktree `WorkApp` `.xcworkspace` `-testPlan` test runs | **69.35s** wall clock | Distinct slots `3` & `2` + distinct `xclane-*` simulator clones; `2/2` tests passed in each |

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

`xclane` flags (`--no-yield`, `--no-cache`, `--no-wait`, `--products-to <dir>`, `--summary`, `--json`, etc.) go **before** `xcodebuild` arguments (`xclane xcodebuild [xclane-opts] <xcodebuild-args...>`):

```sh
# Build in a warm slot (auto-injects shared CAS + package cache)
xclane xcodebuild -workspace App.xcworkspace -scheme App -destination 'generic/platform=iOS Simulator' build

# Run tests on an automatically cloned & locked simulator
xclane xcodebuild -workspace App.xcworkspace -scheme App -testPlan UnitSmoke -destination 'platform=iOS Simulator,name=iPhone 18 Pro' test

# Run an arbitrary command inside a synced warm slot (with write-back)
xclane run -- swift test

# Inspect permits, GUI status, slots, simulators, and physical APFS disk usage
xclane status --sizes --json

# Check toolchain, git repo, and sanitized environment stability vs the last build
xclane doctor --env
```

## Build Performance Tips

- **Dual-architecture simulator builds (`generic/platform=iOS Simulator`):** On Apple Silicon Macs, `generic/platform=iOS Simulator` compiles and links both `arm64` and `x86_64` slices (`CreateUniversalBinary` on every binary/bundle). For faster build-only verification during development, either target a concrete simulator destination (e.g. `-destination 'platform=iOS Simulator,name=iPhone 18 Pro'`) or pass `ARCHS=arm64 ONLY_ACTIVE_ARCH=YES` (`xclane` passes your architecture settings through untouched).
- **What the shared compilation cache does and doesn't accelerate:** With a warm CAS cache (`COMPILATION_CACHE_CAS_PATH`), Swift compilation tasks hit at ~100%, while `SwiftDriver` lookups, linking (`ld`), asset catalogs, XIBs/storyboards, and App Intents extraction remain per-slot costs on a cold slot. Keeping warm slots intact and letting `xclane` automatically seed Slot 1 from Xcode's existing `DerivedData/SourcePackages` (and clone into Slots 2–3) delivers the largest end-to-end speedup.
- **Disabling compile caching cleanly:** Passing `--no-cache` injects `COMPILATION_CACHE_ENABLE_CACHING=NO` and omits `COMPILATION_CACHE_CAS_PATH`, so Xcode skips compile caching even when enabled in `.pbxproj` build settings (and updates the build flavor hash so switching cache modes on the same scheme reports `flavorSwitched: true`).
- **Shared compilation cache cap:** `xclane` passes `COMPILATION_CACHE_LIMIT_SIZE=10G` (`compilationCacheLimitMB`), which LLVM CAS applies per active generation (the live `primary` + `upstream` chained generations can temporarily exceed `10G` during builds). `xcrun llvm-cas --prune` removes only obsolete generations outside the active chain, so `xclane slots prune` and daily housekeeping run `llvm-cas --prune` first and reset the CAS whenever it remains above `1×` `compilationCacheLimitMB` while all slots are idle.

## Configuration

User config lookup order: `$XCLANE_CONFIG` -> `$XDG_CONFIG_HOME/xclane/config.json` -> `~/.config/xclane/config.json`. Override the slots root directory with `$XCLANE_HOME` or `root`. Defaults:

```json
{
  "slots": 3,
  "maxConcurrent": 3,
  "waitSeconds": 3600,
  "stallTimeoutSeconds": 300,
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
