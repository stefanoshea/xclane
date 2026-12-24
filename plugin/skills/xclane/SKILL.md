---
name: xclane
description: Coordinate Xcode builds, tests, and iOS simulators across parallel agents and git worktrees using xclane warm build lanes and Xcode GUI yielding.
---

# XCLane Runbook

Use `xclane` for headless builds, test runs, and parallel worktree verification so agents share warm fixed-path `DerivedData` lanes and isolated simulator leases without colliding with the user's open Xcode window.

## When to Use `xclane` vs Native Xcode MCP

- **Use `xclane`** (`xclane_build`, `xclane_test`, `xclane_run` MCP tools, or `xclane xcodebuild ...` / `xclane run -- ...` in shell commands) for:
  - Builds and test suites in git worktrees or parallel agent sessions.
  - Headless CI-style verification (`build`, `test`, `swift test`, etc.).
  - Any run that benefits from warm incremental `DerivedData` lanes and leased simulator clones.
- **Use native Xcode MCP** (`windowtab-*` workspace) for:
  - Interactive GUI inspection, SwiftUI `RenderPreview`, and Xcode Previews.
  - Connected physical-device debugging or user-facing Xcode window runs.
  - Note: the plugin hook automatically acquires and releases `xclane gui-lock` around Xcode MCP build/test calls (`BuildProject`, `RunSomeTests`, `RunAllTests`, `RunProject`) so background `xclane` agents yield cleanly.

## Core Workflows

### MCP Tools (Preferred)

- `xclane_build`: Build a scheme/target in a warm lane (`cwd`, `scheme`, `project`, `workspace`, `configuration`, `destination`, `extraArgs`, `productsDir`, `productsBundlesOnly`, `productsFilter`, `lane`, `noYield`, `cache`, `noCache`, `indexStore`, `noSharedSDKCaches`, `fastAgent`, `background`, `syncTimeoutSeconds`).
- `xclane_test`: Run tests in a warm lane with an automatically leased simulator clone or locked explicit `id=<UDID>` (`cwd`, `scheme`, `project`, `workspace`, `configuration`, `destination`, `testPlan`, `onlyTesting`, `skipTesting`, `skipUITests`, `shards`, `affected`, `affectedBase`, `simLane`, `simDevice`, `simOS`, `productsDir`, `productsBundlesOnly`, `productsFilter`, `extraArgs`, `lane`, `noYield`, `fastAgent`, `indexStore`, `noSharedSDKCaches`, `background`, `syncTimeoutSeconds`).
- `xclane_run`: Run an arbitrary command inside a synced lane with sanitized environment variables (`command`, `cwd`, `lane`, `noYield`, `background`, `syncTimeoutSeconds`).
- `xclane_job`: Inspect, wait on (`timeoutSeconds`), list (`limit`), read logs (`action: "log"` with `tailLines` / `grep`), or cancel background jobs launched explicitly or auto-backgrounded (`action`: `status` | `wait` | `list` | `log` | `cancel`, `jobId`, `timeoutSeconds`, `limit`, `tailLines`, `grep`).
- `xclane_status`: Inspect active build lanes, permits, FIFO wait queue (`waiters`), simulator leases, and GUI lock state (`cwd`, `sizes`). Passing `cwd` inside the target repo resolves its lanes; outside a repo, `knownRepos` lists tracked repositories.
- `xclane_lanes`: List, remove, prune, clean, or pre-warm warm build lanes (`action`: `list` | `remove` | `prune` | `clean` | `warm`, `cwd`, `lane`, `count`, `all`, `keepShared`, `staleCaches`, `force`, `ifIdle`, `lowPriority`, `confirm`, `sizes`, `fastAgent`, `indexStore`, `background`, `syncTimeoutSeconds`).
- `xclane_sim`: Inspect, prune, or slim managed simulator clones (`action`: `list` | `prune` | `slim`, `idleDays`, `udid`).
- `xclane_doctor`: Diagnose toolchain, git repo, environment, lane health, and build.db timings (`cwd`, `checkEnv`, `profile`).

### CLI Equivalents

```sh
xclane build --cwd /path/to/repo -scheme App
xclane test --cwd /path/to/repo --skip-ui-tests -scheme App -only-testing:AppTests
xclane xcodebuild --products-to ./out --products-bundles-only -scheme App build
xclane xcodebuild --fast-agent -scheme App -destination 'generic/platform=iOS Simulator' build
xclane xcodebuild --affected -scheme App -destination 'platform=iOS Simulator,name=iPhone 18 Pro' test
xclane xcodebuild --shards 3 -scheme App -destination 'platform=iOS Simulator,name=iPhone 18 Pro' test
xclane lanes warm --if-idle --background
xclane sim slim --all
xclane run -- swift test
xclane status --cwd /path/to/repo --sizes --json
xclane clean --stale-caches --yes
xclane clean --all --keep-shared --yes
xclane bench -- -scheme App -destination 'generic/platform=iOS Simulator' build
xclane doctor --cwd /path/to/repo --profile --json
```

## GUI Yielding, Simulator Lanes & Troubleshooting

- **GUI yielding**: By default, `xclane` checks `gui-lock` leases, configured external lockfiles, and active compiler/`XCBBuildService`/`SWBBuildService` processes owned by `Xcode.app` or Xcode 27's headless `Xcode Service.app`, yielding while Xcode is building. Pass `--no-yield` (or `noYield: true` in MCP) only when explicitly overriding GUI yield.
- **Zero-config build optimizations (on by default)**: For `build`/`test`/`build-for-testing` actions (automatically skipped on `archive`, `install`, `exportArchive`, `clean`, and `analyze`), `xclane` disables the compiler index store (`COMPILER_INDEX_STORE_ENABLE=NO`), shares Apple SDK `MODULE_CACHE_DIR` / `SDK_STAT_CACHE_DIR` / `SDK_EXPLICIT_MODULES_OUTPUT_PATH` across all lanes and repos, and narrows Apple Silicon simulator builds (generic, explicit `-destination`, and auto-leased tests) to `ONLY_ACTIVE_ARCH=YES ARCHS=arm64`. Project-level simulator defaults belong in `.xclane.json` (`.xcbay.json` is legacy). Override with `--index-store`, `--no-shared-sdk-caches`, or explicit `ARCHS=`/`ONLY_ACTIVE_ARCH=NO`.
- **`--fast-agent` preset (`fastAgent: true`)**: Skips debug symbol generation, debug dylib wrapping, Swift stdlib tool copy, and product validation for rapid agent edit-build-test loops while keeping XCTest and Swift Testing `file:line` diagnostics intact.
- **Diff-aware `--affected` testing & history-weighted sharding**: `--affected` (or `--affected-base <ref>`) queries `XCBuildData/PIFCache` reverse dependencies from changed git paths to test only impacted test targets (skipping test execution when 0 test targets are impacted, falling back to full suite on manifest/config/unmatched edits). Multi-shard runs (`--shards N`) automatically balance suites by EMA duration history stored in `test-timings.json`.
- **Background lane pre-warming (`xclane lanes warm`)**: After building in Lane 1, pre-warm Lane 2 at low utility QoS (`--if-idle --background`) so a second parallel agent or worktree lands on an already-warm lane immediately. Without explicit args after `--`, `xclane lanes warm` replays the repository's last successful build arguments.
- **Long cold builds (auto-backgrounding + `background: true`)**: MCP calls to `xclane_build`, `xclane_test`, `xclane_run`, and `xclane_lanes(action: "warm")` automatically transition to a background job after `syncTimeoutSeconds` (default `90`, `0` disables; pass `background: true` to return `jobId` immediately). Use `xclane_job` (`wait`, `status`, `list`, `log` with `tailLines`/`grep`) to follow progress and inspect build logs cleanly.
- **Simulator lanes & slimming**: `xclane` lazily clones baseline simulators (`xclane-<Device>-<n>`) and leases them exclusively via `flock(2)` so parallel test runs do not race on a single booted simulator. Run `xclane sim slim --all` (or configure `simPool.slimClones: true`) to disable background daemons inside managed clones for faster first-boot simulator startup.
- **Disabling caching & avoiding mode mixing:** `--no-cache` (or `noCache: true` in MCP) forces `COMPILATION_CACHE_ENABLE_CACHING=NO`. Stick to one cache mode per repo (`--cache` vs default): switching modes in the same lane triggers a full rebuild and duplicates `DerivedData` outputs inside that lane. Use `--lane <n>` to pin a specific lane when needed (otherwise `xclane` prefers matching-mode warm lanes and waits briefly up to `warmLaneWaitSeconds` before falling back to a cold lane).
- **Diagnostics & wait queues:** Run `xclane status --json` to inspect held permits (`jobId`, `childPid`), FIFO `waiters`, reusable detached lanes (`lastSourceExists`, `reusable`), and simulators; `BuildSummary` includes structured `warningBreakdown` (`appWarnings` / `packageWarnings` / `toolchainWarnings`) and actionable `hints`. Use `xclane doctor --env` for sanitized env checks and `xclane doctor --profile` for `build.db` timings and reclaimable `.xcbuilddata`.
- **Storage limits & cleanup**: `xclane` caps dSYM cache growth (`dsymCacheLimitMB`, default `5120`), per-lane `CompilationCache.noindex` (`compilationCacheLimitMB`), log size/age (`logLimitMB: 50`, `logRetentionDays: 7`), and overall storage (`maxStorageGB`, default ~15% of disk clamped to `40...150 GB`), auto-prunes stale `.xcbuilddata`, emits low-disk and unused-cache warnings, counts APFS clones once in parallel for `status --sizes` / `lanes list --sizes`, and skips simulator dSYM caching unless `--include-simulator-dsyms` (`includeSimulatorDSYMs: true`) is passed. Use `xclane clean --stale-caches --yes` to reclaim unused caches/logs while keeping warm lanes intact, or `xclane clean` for full wipes.
- **Per-platform simulator defaults & lane roles**: `.xclane.json` supports `sim.ios`, `sim.watchos`, `sim.tvos`, `sim.visionos`, `lanes.roles`, and `cache.compilationCache`; watchOS/tvOS/visionOS/macOS schemes never inherit an iOS `sim.deviceName`, and physical-device destinations automatically disable simulator clone leasing and sharding.
- **Baselines & Hook opt-out**: Read-only `xcodebuild` commands (`-version`, `-showsdks`, `-list`, `-showBuildSettings`, `-showdestinations`) pass through the hook automatically. To measure a plain baseline against warm xclane builds, run `xclane bench -- <args>` or set `XCLANE_ALLOW_RAW_XCODEBUILD=1` on the command (logged to `<root>/raw-xcodebuild-optout.log`). Set `XCLANE_HOOK=0` in the environment only to disable the hook completely.
