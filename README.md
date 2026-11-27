# xclane

Native Swift macOS Xcode build coordinator for **Antigravity, Claude Code, and OpenAI Codex**: warm fixed-path build slots, Xcode GUI (`windowtab-*`) coordination, managed simulator pooling, and a built-in stdio MCP server.

Inspired by [`xcslot`](https://github.com/ertembiyik/xcslot), rebuilt from the ground up in Swift 6 with zero third-party dependencies.

## Features

- **Warm build slots (`~/Library/Developer/xclane`)**: Mirrors git worktrees via `clonefile(2)` at fixed paths so Xcode keeps incremental builds across parallel branches and agent worktrees.
- **3-tier fast sync**: Stat hit -> Git blob OID hit (zero file reads across worktrees) -> 64 KB streaming compare for dirty/untracked files, with concurrent live-edit protection on write-back.
- **Kernel `flock(2)` locks & machine permit cap**: Zero `ps` polling, zero stale locks on `SIGKILL`, and permit acquisition before syncing so slots stay fresh.
- **Xcode GUI (`windowtab-*`) & headless MCP awareness**: Detects active `gui-lock` leases, external lockfiles, and live compiler/`XCBBuildService`/`SWBBuildService` activity owned by `Xcode.app` or Xcode 27's headless `Xcode Service.app` (`xcrun mcp-server`), yielding cleanly (override with `--no-yield`).
- **Build-flavor & dirty-tree slot selection**: Prefers same-worktree reuse and cold slots before evicting another active worktree's warm slot, and caps `-jobs` automatically when multiple machine permits are active concurrently.
- **Shared repo caches & multi-package workspaces**: Supports `.xcworkspace`, local & remote SwiftPM dependencies, and `-testPlan`; injects `-packageCachePath`, `COMPILATION_CACHE_ENABLE_CACHING=YES`, and `COMPILATION_CACHE_CAS_PATH` (default `10G` cap via `COMPILATION_CACHE_LIMIT_SIZE`) with Swift/Clang prefix mapping for cross-slot CAS hits; APFS-clones `SourcePackages/{repositories,checkouts,artifacts}` across slots **or read-only from Xcode's existing `~/Library/Developer/Xcode/DerivedData`** with `workspace-state.json` path rewriting; skips redundant network package fetches (`-skipPackageUpdates -onlyUsePackageVersionsFromResolvedFile`) when `Package.resolved` is unchanged; and provides UUID-cached `dsymutil` handouts with `<App>.dSYM/Contents/Resources/<UUID>.plist` `DBGSourcePathRemapping`.
- **Workspace hygiene & fast sync**: Ignores ephemeral Xcode user state (`xcuserdata`, `.DS_Store`) on untracked sync and write-back while preserving genuine generated files like `Package.resolved`.
- **Bounded storage & physical size reporting**: Caps active `DerivedData` slots, expires dormant slots after `slotIdleDays` (default `30` days), prunes stale cached dSYMs/logs/simulators daily, and reports physical APFS allocation via `xclane status --sizes`.
- **Managed simulator pool**: Lazily clones `Shutdown` baselines (falling back to `simctl create` if `Booted`) for test runs, disambiguates multi-baseline named destinations on builds, locks explicit `-destination id=<UDID>` runs with `flock(2)`, and prunes idle clones.
- **Stall watchdog**: Detects silent/flat-CPU wedged builds across descendant process trees and terminates them cleanly with `build_stalled` (exit code 116).
- **Native stdio MCP server & Antigravity plugin**: `xclane mcp` exposes `xclane_build`, `xclane_test`, `xclane_run`, `xclane_job` (for async `background: true` cold builds), `xclane_status`, `xclane_slots`, `xclane_sim`, and `xclane_doctor`.

## Benchmarks (Xcode 27.2 / Apple M1 Pro)

Measured on a 63-file SwiftUI iOS project + unit test target (`BenchApp`) across 2 git worktrees (`wt-1` and `wt-2` with 1 edited leaf file). See [docs/benchmarks.md](docs/benchmarks.md) for full methodology and storage breakdown.

| Workload | Result | Highlight |
| --- | ---: | --- |
| `.xcworkspace` cross-worktree SPM edit (`wt-2` in warm Slot 1) | **3.96s** (vs **13.13s** plain cold) | `2` synced files, `3` compiled Swift files (**3.32x faster**) |
| `.xcworkspace` cold Slot 2 **with CAS + `SourcePackages` bootstrap** vs **without CAS** | **6.83s** vs **13.17s** | **92 / 138 cacheable tasks (67% hits)** (**1.93x faster**) |
| 63-file `BenchApp` cross-worktree edit (`wt-2` in warm Slot 1) | **3.53s** (vs **8.22s** plain cold) | `1` synced file, `2` compiled Swift files (**2.33x faster**) |
| 63-file `BenchApp` cold Slot 2 **with shared CAS** vs **without CAS** | **4.25s** vs **8.53s** | **64 / 74 cacheable tasks (86% CAS hit rate)** (**2.01x faster**) |
| 2 parallel worktree `.xcworkspace` `-testPlan` test runs | **69.35s** wall clock | Distinct slots `[3, 2]` + distinct `xclane-*` simulators, `[2, 2]` passed |

## Build & Install

```sh
swift build -c release
.build/release/xclane plugin install --client all
```

`--client` accepts `antigravity` (default), `claude`, `codex`, or `all`. It installs `~/.local/bin/xclane` and configures:
- **Antigravity**: `~/.gemini/config/plugins/xclane` (MCP server, skill, rules, lifecycle hooks)
- **Claude Code**: `~/.claude.json` (`mcpServers.xclane`), `~/.claude/skills/xclane/SKILL.md`, and `~/.claude/settings.json` (`PreToolUse`/`PostToolUse` hooks)
- **OpenAI Codex**: `~/.codex/config.toml` (`[mcp_servers.xclane]`), `~/.codex/skills/xclane/SKILL.md`, and `~/.codex/hooks.json`

Or register the MCP server manually:
```sh
claude mcp add -s user xclane -- ~/.local/bin/xclane mcp
codex mcp add xclane -- ~/.local/bin/xclane mcp
```

Make sure `~/.local/bin` is on your `PATH`.

## Quick Start

```sh
xclane xcodebuild -workspace App.xcworkspace -scheme App -destination 'generic/platform=iOS Simulator' build
xclane xcodebuild -workspace App.xcworkspace -scheme App -testPlan UnitSmoke -destination 'platform=iOS Simulator,name=iPhone 18 Pro' test
xclane run -- swift test
xclane status --sizes --json
xclane doctor --env
```

## Build Performance Tips

- **Dual-architecture simulator builds (`generic/platform=iOS Simulator`):** On Apple Silicon Macs, `generic/platform=iOS Simulator` compiles and links both `arm64` and `x86_64` slices (`CreateUniversalBinary` on every binary/bundle). For faster build-only verification during development, either target a concrete simulator destination (e.g. `-destination 'platform=iOS Simulator,name=iPhone 18 Pro'`) or pass `ARCHS=arm64 ONLY_ACTIVE_ARCH=YES` (`xclane` passes your architecture settings through untouched).
- **What the shared compilation cache does and doesn't accelerate:** With a warm CAS cache (`COMPILATION_CACHE_CAS_PATH`), Swift compilation tasks hit at ~100%, while `SwiftDriver` lookups, linking (`ld`), asset catalogs, XIBs/storyboards, and App Intents extraction remain per-slot costs on a cold slot. Keeping warm slots intact and letting `xclane` seed Slot 1 from Xcode's existing `DerivedData/SourcePackages` delivers the largest end-to-end speedup.
- **Disabling compile caching cleanly:** Passing `--no-cache` injects `COMPILATION_CACHE_ENABLE_CACHING=NO` so Xcode skips compile caching even when a project enables it in `.pbxproj` build settings.
- **Shared compilation cache cap:** `xclane` passes `COMPILATION_CACHE_LIMIT_SIZE=10G` (`compilationCacheLimitMB`), and daily housekeeping runs `xcrun llvm-cas --prune` (and resets if over 1.5× the limit when all slots are idle) so multi-generation CAS data stays bounded.

## Configuration

User config lives at `~/.config/xclane/config.json` (or `$XCLANE_CONFIG`). Defaults:

- `slots`: `3` active slots per repo
- `maxConcurrent`: `3` concurrent builds machine-wide
- `compilationCacheLimitMB`: `10240` (`10G` via `COMPILATION_CACHE_LIMIT_SIZE`)
- `slotIdleDays`: `30` days before dormant active slots are pruned
- `simPool`: `autoLease: true`, `maxClones: 3`, `idleDays: 7`
- `yieldToXcodeGUI`: `true`

## Locked Slot Worktrees & Cleanup

Each `xclane` slot registers a locked detached git worktree under `~/Library/Developer/xclane/<repo>-<hash>/slots/<n>/src` so `git worktree prune` will not erase warm build caches.

- Inspect slots and physical APFS disk usage: `xclane status --sizes`
- Cleanly remove slots (unlocks the git worktree first, deletes the slot atomically, and runs `git worktree prune`):
  ```sh
  xclane slots remove --all --yes
  ```
- Prune orphan repos, dormant slots, stale `.dSYM`s, old logs, and idle simulators on demand: `xclane slots prune`
- If you ever delete `~/Library/Developer/xclane` manually by hand, clean up any remaining locked worktree entries in your repo with:
  ```sh
  git worktree list
  git worktree unlock <missing-slot-path> && git worktree prune
  ```

Optional per-repo `.xclane.json` mirrors gitignored secrets/config, runs cached `prepare` generators (`pod install`, `xcodegen`, `tuist` — with directory input hashing), and sets default simulator targets:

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

## Testing, Evals & Benchmarks

```sh
swift test
python3 scripts/run-evals.py --bin .build/release/xclane
python3 scripts/run-live-xcode-evals.py --bin .build/release/xclane
python3 scripts/run-benchmarks.py --bin .build/release/xclane
```

## Learnings

See [docs/LEARNINGS.md](docs/LEARNINGS.md) for verified findings and fixes from dogfooding `xclane` on macOS 27 / Xcode 27 / Antigravity.
