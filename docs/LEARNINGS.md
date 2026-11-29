# xclane Learnings Log

Verified findings, root causes, and fixes discovered while building and dogfooding `xclane` against real macOS / Xcode 27 / Antigravity workflows.

---

## 2026-11-26 — Antigravity `PreToolUse` vs `PostToolUse` stdout contract

- **Symptom:** Every `run_command` and `call_mcp_tool` invocation was denied (`tool call denied by pre-tool hook:`) after installing the `xclane` plugin.
- **Root cause:** `plugin/hooks/xclane-hook.sh` emitted `{}` on `PreToolUse` pass-through. Antigravity parses non-empty JSON on `PreToolUse` as a hook response requiring a valid `decision` field (`"allow"`, `"deny"`, `"ask"`, `"force_ask"`), so `{}` fails validation and denies the tool call. Meanwhile, `"allow"` auto-approves arbitrary shell commands and bypasses user permission prompts.
- **Fix:** Emit **0 bytes on stdout** (and exit `0`) for `PreToolUse` pass-through so normal permission rules apply unchanged; keep emitting `{}` on `PostToolUse`.
- **Prevention:** Keep the `PreToolUse` vs `PostToolUse` split in `plugin/hooks/xclane-hook.sh` and test both paths in smoke checks.

## 2026-11-26 — Xcode 27 uses `SWBBuildService` alongside `XCBBuildService`

- **Symptom:** Live Xcode 27 GUI builds run via `SWBBuildService` (Swift Build), not only `XCBBuildService`.
- **Root cause:** `XcodeGUIWatcher` originally checked only `XCBBuildService` when sampling Xcode-owned build-service CPU usage.
- **Fix:** Updated `XcodeGUIWatcher.xcodeOwnedBuildServices` to match both `XCBBuildService` and `SWBBuildService` processes whose ancestor chain includes `Xcode` (`Xcode.app`).
- **Prevention:** `XcodeGUIWatcherTests` covers both process names and verifies idle Xcode / idle build services do not false-positive.

## 2026-11-26 — `XCLANE_WORKTREE` env leak & false `env_stability` drift

- **Symptom:** Passing `XCLANE_WORKTREE` to `xcodebuild` causes Xcode to re-hash its build description across worktrees (triggering multi-second build-plan recomputation), and recording `PWD` / `XCLANE_SLOT` / `XCLANE_DERIVED_DATA` in `.last-env.json` triggers false `env_stability` drift in `xclane doctor --env`.
- **Root cause:** Xcode hashes the entire environment into its build plan, and `SlotCoordinator` injected `XCLANE_WORKTREE`, `XCLANE_SLOT`, and `XCLANE_DERIVED_DATA` before calling `EnvSanitizer.diffFromLast`.
- **Fix:** Strip `XCLANE_WORKTREE` before `xcodebuild` (keep it for `xclane run` only), and call `EnvSanitizer.diffFromLast` on the sanitized env with `PWD` and slot-specific `XCLANE_*` keys removed.
- **Prevention:** Regression tests in `MCPServerTests` / `EnvSanitizerTests` verify env sanitization and drift stability across slot switches.

## 2026-11-26 — Synchronous MCP stdio loop blocks `xclane_status` and ignores cancellation

- **Symptom:** Calling `xclane_build` on a large project's cold build blocks the stdio read loop until completion, preventing concurrent `xclane_status` inspection and ignoring `notifications/cancelled`.
- **Root cause:** `XCLaneMCPServer.runStdioLoop` awaited each `handleLine` sequentially on the main read loop and discarded `notifications/cancelled`.
- **Fix:** Read stdin lines via an `AsyncStream`, dispatch `tools/call` concurrently in tracked `Task`s protected by `stdoutLock`, wire `notifications/cancelled` to cancel the matching `Task` (which triggers `ProcessRunner.runStreaming`'s cancellation handler to kill the `xcodebuild` tree and release locks), and emit `notifications/progress` milestones when `_meta.progressToken` is supplied. Also exposed `onlyTesting`, `skipTesting`, `testPlan`, `waitSeconds`, and `stallTimeoutSeconds` on the MCP schemas.
- **Prevention:** `MCPServerTests` covers `notifications/cancelled`, `notifications/progress` encoding, and full tool schema fields.

## 2026-11-26 — Zero-boilerplate `xclane_test` simulator leasing when `-destination` is omitted

- **Symptom:** Calling `xclane_test` (or `xclane xcodebuild test`) without an explicit `-destination` skipped `SimulatorPool` auto-leasing.
- **Root cause:** `SlotCoordinator` only leased a simulator clone when `rewritten.simulatorRequest != nil` (parsed from an existing `-destination '...,name=...'`).
- **Fix:** When `simPool.autoLease` is enabled and `isTestAction` is true with no `-destination` flag (or `--sim-slot` / `--sim-device` is passed), lease a simulator using `--sim-device` → `.xclane.json` `sim.deviceName` → `config.simPool.defaultDeviceName` → `"iPhone 18 Pro"` and inject `-destination platform=iOS Simulator,id=<udid>`.

## 2026-11-26 — macOS GUI app `PATH` vs `~/.local/bin`

- **Symptom:** Antigravity GUI spawns MCP servers and hooks without interactive `.zshrc` `PATH` additions (`~/.local/bin`).
- **Root cause:** `launchd`-launched macOS apps only inherit system `PATH` unless configured otherwise.
- **Fix:** `xclane-hook.sh` falls back to `~/.local/bin/xclane`, `/opt/homebrew/bin/xclane`, and `/usr/local/bin/xclane`, and `xclane plugin install` stamps the installed absolute binary path into `~/.gemini/config/plugins/xclane/mcp_config.json` (and ensures `chmod 0755` on `xclane-hook.sh`).

## 2026-11-26 — Swift 6 `Darwin.flock` struct vs function shadowing

- **Symptom:** Unqualified `flock(...)` in Swift 6 resolves to `struct Darwin.flock` rather than the `flock(2)` C function, failing compilation.
- **Root cause:** Darwin exports both `struct flock` (for `fcntl`) and `func flock(_: Int32, _: Int32) -> Int32`.
- **Fix:** Import `Darwin` and either call `Darwin.flock` via a tiny wrapper or qualify/disambiguate cleanly (as in `KernelLock.swift`).

---

## 2026-11-27 — Xcode 27 CAS key (`COMPILATION_CACHE_CAS_PATH`) + prefix mapping

- **Symptom:** Injecting `COMPILATION_CACHE_PATH=...` alone did not enable cross-slot LLVM CAS cache reuse in `SWBCore`, because slots live at distinct paths (`slots/1/src` vs `slots/2/src`) and Xcode 27's `SWBCore` reads `COMPILATION_CACHE_CAS_PATH`.
- **Root cause:** Inspected `SWBCore` and `Swift.xcspec` / `Clang.xcspec` in Xcode 27.2: the CAS directory setting is `COMPILATION_CACHE_CAS_PATH`, and `SWIFT_ENABLE_PREFIX_MAPPING`, `SWIFT_ENABLE_PROJECT_PREFIX_MAPPING`, `CLANG_ENABLE_PREFIX_MAPPING`, and `CLANG_ENABLE_PROJECT_PREFIX_MAPPING` normalize per-slot paths into `/^src`, `/^derived`, and `/^built`.
- **Fix:** Updated `SharedCacheManager.injectCacheArgs` to inject `COMPILATION_CACHE_CAS_PATH` and enable Swift/Clang prefix mapping settings unless `noCache` or caller overrides are set.

## 2026-11-27 — Headless `xcrun mcp-server` runs as `Xcode Service.app`

- **Symptom:** `XcodeGUIWatcher` only treated processes descending from `Xcode.app` as Xcode-managed builds, missing headless builds started via Xcode 27's standalone `xcrun mcp-server`.
- **Root cause:** `xcrun mcp-server` launches `/Applications/Xcode.app/Contents/Developer/Library/Xcode/Agents/Xcode Service.app/Contents/MacOS/Xcode Service`, which parents its own `SWBBuildService`.
- **Fix:** Matched both `Xcode` and `Xcode Service` in `XcodeGUIWatcher.status` (`isXcodeProcess`), keeping idle `<15%` CPU non-blocking while yielding when compilers or `SWBBuildService` are active.

## 2026-11-27 — Stall watchdog false positive, concurrent `-jobs` cap, and `Booted` simulator cloning

- **Symptom:** Two concurrent parallel builds triggered `SWBBuildService` to spawn ~10+ `swift-frontend` workers each (load average >300). Short-lived `swift-frontend` processes exiting between the watchdog's two `listProcesses()` snapshots made `cpu2 < cpu1` (`deltaNs == 0`), tripping false `exit 116` (`build_stalled`) kills. Separately, `SimulatorPool` picked a `Booted` baseline device at the same runtime and failed `simctl clone` (CoreSimulator 405 / `exit 149`), `xclane_build` leased simulators for build-only actions, explicit `-destination id=<UDID>` runs had no lock isolation, `SlotSelector` evicted another active worktree's warm slot ahead of a cold slot, and subcommand `--help` flags (`xclane xcodebuild --help`, `xclane sim --help`, etc.) failed or touched slots.
- **Root cause:** Watchdog summed raw aggregate CPU across before/after sets instead of per-PID deltas; `SlotCoordinator` launched unthrottled concurrent builds and auto-leased on any `simulatorRequest`; `SimulatorPool.resolveBaselineDevice` ignored `dev.state`; `SlotSelector` ranked cross-worktree flavor above same-worktree reuse and cold slots; `CLIParser` passed `--help` through before checking xclane subcommands.
- **Fix:**
  - `ProcessRunner.analyzeProcessTreeActivity` computes per-PID CPU deltas across surviving children, treats process tree churn as activity, and requires two consecutive stalled samples when `stallTimeoutSeconds >= 10`.
  - `SlotCoordinator.injectConcurrencyJobCapIfNeeded` injects `-jobs max(2, processorCount / activePermitCount)` when >1 permit is active.
  - `SlotCoordinator.shouldLeaseSimulator` restricts auto-leasing to test actions unless explicitly requested, lets explicit `-destination` override `.xclane.json` `sim`, and acquires `SimulatorPool.leaseExplicit(udid:)` for explicit `id=<UDID>` test runs.
  - `SimulatorPool` sorts `Shutdown` baselines before `Booted` and falls back to `simctl.create` when baselines are `Booted` or `clone` fails.
  - `SlotSelector` ranks same-worktree slots and cold slots ahead of cross-worktree warm slot eviction.
  - Added `--help`/`-h` interception across `xcodebuild`, `run`, `slots`, `sim`, `gui-lock`, `plugin` and unescaped `\ ` in `OutputPathMapper`.
  - Added `background: true` + `xclane_job` (`list`, `status`, `wait`, `cancel`), progress heartbeats, and EOF child cancellation in `XCLaneMCPServer`.

## 2026-11-27 — `NSConcreteTask.waitUntilExit()` concurrent deadlock in `ProcessRunner.runStreaming`

- **Symptom:** Running two concurrent `ProcessRunner.runStreaming` invocations in the same process (triggered by `concurrentWorktreesUseDistinctSlots` and concurrent `xclane mcp` tool calls) intermittently deadlocked inside Foundation's `-[NSConcreteTask waitUntilExit]` even after child processes exited, while `SignalForwarder` overwrote process-wide `Darwin.signal` handlers across concurrent callers.
- **Root cause:** `Foundation.Process.waitUntilExit()` blocks inside an internal `RunLoop`/condition lock when multiple `Process` instances finish concurrently in the same process, and per-instance `DispatchSourceSignal` setup/teardown stomped sibling handlers.
- **Fix:** Replaced `process.waitUntilExit()` in `ProcessRunner.runStreaming` with `process.terminationHandler` signaling a lock-guarded `ProcessExitGate` plus `ioGroup.notify(...)`, and moved signal forwarding to a shared `SignalRegistry` keyed by registration token so handlers install once and restore only when the last active runner stops.

## 2026-11-27 — Live Xcode 27.2 verification findings (`SwiftCompile` dedup, registry lock contention, Swift Testing formatting, and named-destination builds)

- **Symptom:** Running the live real-Xcode eval harness against Xcode 27.2 uncovered three real issues: (1) `DiagnosticParser` over-counted `SwiftCompile` lines (`10` instead of `2` on an incremental `generic/platform=iOS Simulator` build because Xcode 27 emits a driver batch header plus dual status lines across architectures); (2) parallel `xclane test` runs failed with exit `118` (`Timed out waiting for simulator registry lock`) because `SimulatorPool.withRegistryLock` waited only `2.0s` while holding `registry.lock` across `simctl clone`; (3) Swift Testing functions without custom display names (`✔ Test foo() passed ...`) are unquoted and were skipped by `parseSwiftTestingResult`; and (4) non-test `build` commands passing `-destination 'platform=iOS Simulator,name=iPhone 18 Pro'` failed with `xcodebuild` exit `70` when multiple matching `iPhone 18 Pro` baselines existed on the host.
- **Root cause:** `DiagnosticParser` counted raw line prefixes and required quotes around Swift Testing names; `SimulatorPool.withRegistryLock` hardcoded 200 × 10ms retries; and `SlotCoordinator` passed ambiguous named simulator destinations straight to `xcodebuild` on build-only actions.
- **Fix:** Deduplicated compiled Swift source paths in `DiagnosticParser` and added unquoted Swift Testing result/issue parsing; added cooperative async deadline waiting (`withRegistryLockAsync`) in `SimulatorPool`; resolved unambiguous baseline simulator UDIDs for non-test builds without cloning/booting/locking in `SlotCoordinator`; and added `ok` parity on `SuccessEnvelope` for failed builds/commands.

## 2026-11-27 — Multi-package `.xcworkspace`, `-testPlan`, and `SourcePackages` bootstrapping findings

- **Symptom:** Preparing `xclane` for large multi-package `.xcworkspace` repos exposed three issues: (1) `XcodeBuildArgs` treated `-testPlan <Name>` as a filesystem path in `treeInputs` and ignored `-workspace`/`-project` container identity in `BuildFlavor`; (2) `SharedCacheManager.bootstrapSourcePackagesIfNeeded` only cloned `SourcePackages/repositories` without cloning `checkouts`/`artifacts`, could read from an actively locked donor slot, and naive text replacement on `workspace-state.json` missed Foundation's escaped `\/` slashes; and (3) `WorktreeMirror.syncInto` performed `F_GETPATH` case-clash checks on warm Tier 1/2 hits while `writeBack` allowed ephemeral `xcuserdata` to pollute live worktrees (distinct from genuine generated `swiftpm/Package.resolved`, which should still write back).
- **Root cause:** `-testPlan` accepts a scheme test plan name (with UUID-formatted configuration IDs in `.xctestplan`), `JSONSerialization` writes `\/` escaped paths in `workspace-state.json`, and `WorktreeMirror` ran per-file canonicalization and case checks before stat/OID short-circuits.
- **Fix:** Moved `-testPlan` out of `treeInputs` and tracked normalized workspace/project container identity in `keySettingsHash`; upgraded `bootstrapSourcePackagesIfNeeded` to APFS-clone `repositories`/`checkouts`/`artifacts`, skip locked donor slots, and recursively transform parsed JSON strings (`rewriteWorkspaceStateData`) before re-encoding without escaped slashes; hoisted `canonicalSlotRoot` and skipped `actualCasePath` on warm hits while filtering `xcuserdata`/`.DS_Store` from untracked sync and write-back.

## 2026-11-27 — Large monorepo field test findings (60+ packages, 10k+ Swift files, 6k+ dirty paths)

- **Symptoms:** Field-testing `xclane` on a 10,000+ file iOS monorepo with 60+ local packages, 71 remote SwiftPM pins, and 6,370 dirty paths surfaced five usability and performance bottlenecks: (1) network package resolution into an empty `SourcePackages` triggered macOS Keychain prompts for `"github.com"` via `xcodebuild` (even with `-scmProvider system`, verified in `com.apple.securityd` logs); (2) Slot 1 always downloaded remote packages from scratch even when Xcode's existing `~/Library/Developer/Xcode/DerivedData` already held a matching `SourcePackages` directory; (3) `WorktreeMirror` walked ancestor directories uncached on every file and duplicated git status/submodule walks, slowing warm no-op syncs; (4) warm no-op builds reported `warningCount: 0` because Xcode skipped unchanged targets, and Swift macro targets emitted benign `"Internal Error: DecodingError.dataCorrupted ... Corrupted JSON ... unexpected end of file"` lines with `COMPILATION_CACHE_ENABLE_CACHING=YES`; and (5) one-shot MCP clients closing stdin right after sending `tools/call xclane_status` exited before the reply flushed, while clients requesting `protocolVersion` `"2025-06-18"` fell back to `"2024-11-05"`.
- **Root cause:** `bootstrapSourcePackagesIfNeeded` only looked at peer `xclane` slots; `SlotState` did not track `Package.resolved` hashes to gate `-skipPackageUpdates -onlyUsePackageVersionsFromResolvedFile`; `WorktreeMirror.isInsideProductsDir` was uncached per ancestor directory and `SlotCoordinator` re-ran `dirtyPaths`; `BuildSummary` lacked `warningsComplete`, `cacheWarnings`, and per-phase `timings`; and `XCLaneMCPServer` cancelled read-only tool tasks alongside long-running builds at EOF.
- **Fix:** Added read-only `~/Library/Developer/Xcode/DerivedData/*/info.plist` (`WorkspacePath`) bootstrapping + `Package.resolved`-hashed `-skipPackageUpdates -onlyUsePackageVersionsFromResolvedFile`; memoized `isInsideProductsDir` and shared `dirtyPaths`/submodule discovery across sync; added `BuildTimings`, `warningsComplete`, and `cacheWarnings` parsing (re-run with `--no-cache` if macro CAS warnings block cache hits); added `"2025-06-18"` negotiation and EOF reply draining for quick read-only MCP calls while still cancelling builds on disconnect.

## 2026-11-27 — `v0.2.1` monorepo field-test refinements (container-scoped `Package.resolved`, CAS pruning, `--no-cache`, flavor metadata)

- **Symptoms:** Further testing on a 60+ package, 10k-file workspace with 93 `Package.resolved` files revealed four issues: (1) recursive `Package.resolved` hashing picked up unrelated local-package resolved files (408 revisions vs the workspace's 71), defeating offline skip checks after a DerivedData seed and adding ~2.7–3.5s per build; (2) `warningsComplete` returned `false` even on a full compilation of a newly built scheme in an already-used slot, and cross-scheme rebuilds in the same slot had no `flavorSwitched` indicator; (3) `--no-cache` omitted cache flags instead of passing `COMPILATION_CACHE_ENABLE_CACHING=NO`, so projects setting compilation caching in `.pbxproj` still populated a 10 GB in-slot cache; and (4) `COMPILATION_CACHE_LIMIT_SIZE=10G` allowed shared CAS storage to reach 20 GB across full builds.
- **Root cause:** Recursive `Package.resolved` enumeration wasn't scoped to `rewritten.containerRelativePath`; `warningsComplete` only checked `!isWarmSlot`; `injectCacheArgs` became a no-op under `disableCache`; and LLVM CAS retains multi-generation data unless pruned.
- **Fix:** Scoped `computePackageResolvedHash` directly to the built `.xcworkspace`/`.xcodeproj` `Package.resolved` (with `bootstrapSeconds` tracked in `BuildTimings`); tracked per-flavor peak compiled Swift file counts (`flavorCompiledCounts`) and reported `flavorSwitched`/`previousFlavor`; injected `COMPILATION_CACHE_ENABLE_CACHING=NO` on `--no-cache`; added `xcrun llvm-cas --prune` + hard-cap enforcement in `Housekeeping` with separate compilation/package cache sizes in `StorageBreakdown`; and documented single-arch `ARCHS=arm64` / concrete simulator tips for Apple Silicon `generic/platform=iOS Simulator` builds.

## 2026-11-27 — `v0.2.2` monorepo field-test follow-ups (cache mode in flavor, 1× CAS limit, fast write-back, full timings)

- **Symptoms:** Follow-up testing on the 10k-file monorepo found: (1) switching between `--no-cache` and cached builds on the same scheme kept `keySettingsHash` identical (`flavorSwitched: false`) and triggered unexpected full rebuilds; (2) `xcrun llvm-cas --prune` only collects obsolete CAS generations older than the active `primary` + `upstream` chain, leaving a live CAS above `10 GB` when the reset threshold was `1.5×`; (3) `writeBack` took ~8.8 s after a full rebuild even with 0 returned files because it re-scanned/sorted 10k mirrored paths and compared pre-existing untracked files; and (4) `Package.resolved` hash format upgrades triggered a one-time resolve without explaining why, while ~2 s of setup/acquire/checkout/finalize overhead was outside `BuildTimings`.
- **Root cause:** `XcodeBuildArgs` stripped `COMPILATION_CACHE_*` before hashing and `SlotCoordinator` injected cache args after `rewrite()`; `Housekeeping` capped resets at `1.5×`; `WorktreeMirror.writeBack` built/sorted `files.keys ∪ untracked` and compared pre-existing untracked files; and `Package.resolved` hashes lacked a version prefix.
- **Fix:** Included all injected cache/prefix-mapping settings in `BuildFlavor.keySettingsHash` and `describeFlavorTransition`; enforced `1×` `compilationCacheLimitMB` after `llvm-cas --prune` with before/after sizes in `HousekeepingReport` / `slots prune`; skipped unchanged mirrored entries and pre-sync untracked files (`ctimeNs < postSyncNs`) in `writeBack` while memoizing `isInsideProductsDir` by parent directory via `access(2)`; versioned `Package.resolved` hashes (`v2:`) with a dedicated upgrade status line; and accounted for 100% of `durationSeconds` across telescoping `BuildTimings` phases.

## 2026-11-29 — `v0.3.0` optimization audit (`OTHER_PREFIX_MAPPINGS`, `GitIndexReader`, split manifest, async simulator pre-boot)

- **Symptoms:** Benchmarking `xclane` across large multi-package SwiftPM apps (`mastodon/mastodon-ios`, `WorkApp`) exposed six bottlenecks: (1) `SlotSelector` preferred unused cold Slot 2 (`Tier 2`) over reusing another worktree's warm matching-flavor Slot 1 (`Tier 3`), causing sequential fresh worktrees to rebuild cold; (2) `git worktree add` wrote tracked files in the same second as `.git/worktrees/<name>/index`, so Git's whole-second racy-git check re-hashed the entire tree on fresh worktrees (`git status` ~250–430 ms); (3) `-packageCachePath` pointed at an empty per-repo folder instead of `~/Library/Caches/org.swift.swiftpm`, and `bootstrapSourcePackagesIfNeeded` skipped locked Slot 1 when Cold Slot 2 opened while Slot 1 was busy; (4) `SWIFT_ENABLE_PROJECT_PREFIX_MAPPING=YES` alone only mapped each target's own `PROJECT_DIR` / `PROJECT_TEMP_DIR` / `BUILT_PRODUCTS_DIR` — leaving the parent slot root (`slots/<n>`) and `DerivedData/SourcePackages` unmapped, so SwiftPM/workspace targets saw **0% Swift CAS hits** (only SDK `.pcm`s hit); (5) `state.json` serialized the entire `files` mirror table on every metadata load/save, and `OutputPathMapper` + $O(N^2)$ `LineBufferedStream.pending` shifting added ~0.85s finalize overhead; and (6) `xclane test` left leased `Shutdown` clones unbooted until compilation finished.
- **Root cause:** `SlotSelector` ranked cold slots above cross-worktree matching-flavor reuse; Git's index timestamp granularity is 1s rather than APFS nanoseconds; busy-slot `SourcePackages` cloning lacked a repo-level snapshot; Xcode 27 `Swift.xcspec` / `Clang.xcspec` require `SWIFT_OTHER_PREFIX_MAPPINGS` / `CLANG_OTHER_PREFIX_MAPPINGS` to remap parent slot paths into `/^slot`; `state.json` mixed tiny slot metadata with large file manifests; and `SimulatorPool` did not overlap `simctl boot` with compilation.
- **Fix:**
  - Promoted matching-flavor cross-worktree reuse above cold slots (`Tier 2` vs `Tier 3`, keeping `nil` flavor isolated).
  - Added native `.git/index` v2/v3 nanosecond reader (`GitIndexReader`), `worktreeStatus`/`--no-optional-locks`, `ensureDetachedWorktree` file fast-path, and `freshCheckoutAtHead` byte-compare skip, and split `state.json` (metadata) from `manifest.json` (per-file table, skipped on unchanged syncs), cutting warm wrapper overhead to `~0.11–0.15s`.
  - Reused `~/Library/Caches/org.swift.swiftpm` and added a repo-level APFS `source-packages-snapshot` for instant offline Cold Slot 2 bootstrapping while Slot 1 is held.
  - Filtered `-jobs` caps to `xcodebuild` permits and early-returned `SimulatorPool.prune` on empty registries.
  - Injected `SWIFT_OTHER_PREFIX_MAPPINGS` + `CLANG_OTHER_PREFIX_MAPPINGS` (`$(inherited) <slotDir>=/^slot`) post-flavor-hash when `--cache` is active (raising cross-slot CAS hit rates to **93–100%**, including `1,823 / 1,823` on `mastodon-ios`), while keeping `enableCompilationCache: false` opt-in by default so Slot 1 cold and single-file edits stay lean.
  - Added async detached `simctl boot` pre-boot during `xclane test` compilation + `Booted`-first clone selection in `SimulatorPool`.

## 2026-11-29 — `macos-15` CI cooperative pool hang fix + `v0.4.0` sharding & pre-warming learnings

- **Symptoms & Findings:**
  1. **CI `swift test` hang on 3-core `macos-15` runners**: Unconditional `simctl.listDevices()` inside `SimulatorPool.list()` stalled/wedged `CoreSimulatorService` in tests with zero managed clones (turning a 2s local test run into 54s–15m hangs on CI), compounded by `Task.detached` running blocking `ProcessRunner.runSync` git subprocesses inside Swift's limited cooperative thread pool.
  2. **Xcode test enumeration (`-enumerate-tests`) requires `-xctestrun` (or runnable destination) after `build-for-testing`**: Passing `generic/platform=iOS Simulator` to `test-without-building -enumerate-tests` fails with exit `70`; enumerating against the `.xctestrun` produced by Phase 1 (`build-for-testing`) with a concrete `-destination platform=...,id=<UDID>` and `-test-enumeration-style flat -test-enumeration-format json -test-enumeration-output-path <path>` returns exact enabled identifiers across both `XCTestCase` and Swift Testing `@Test` suites, which `-only-testing:@<file>` executes identically across `N` isolated simulator clones.
  3. **Multi-simulator leasing AB-BA deadlock prevention**: Waiting sequentially for a second simulator clone inside `leaseMultiple` can deadlock if two sharded runs each hold one clone and block waiting for each other's clone. Acquiring the primary lease with `waitSeconds` and all extra shard clones via single non-blocking `tryAcquireOrClone` passes degrades gracefully without ever deadlocking.
- **Fix:** Short-circuited `SimulatorPool.list()` when the registry is empty, moved `SlotCoordinator.resolveRepoHeadAndStatus` blocking `git` calls to `DispatchQueue.global(qos: .userInitiated)` via `withCheckedContinuation`, added `timeout-minutes: 15` to GitHub workflows, and implemented `TestSharder` (`--shards N` / `xclane_test` `shards`) + `xclane slots warm` (`lastBuildArgs` replay, `--if-idle`, `taskpolicy -c utility -d throttle`, `--background`).

---

## 2026-11-29 — `v0.5.0` low-level Xcode optimizations, CoreSimulator daemon forensics & `PIFCache` impact analysis

- **Findings:**
  1. **Sharing Apple SDK caches skips explicit `.pcm` tasks at the `XCBuild` level**: Injecting `MODULE_CACHE_DIR`, `SDK_STAT_CACHE_DIR`, and `SDK_EXPLICIT_MODULES_OUTPUT_PATH` under `<root>/shared-sdk` eliminates redundant Apple SDK `.pcm` and `.sdkstatcache` rebuilds on Slot 2 (dropping `mastodon-ios` Cold Slot 2 from `232.96s` to `69.78s` zero-config). Interestingly, on a single-target project with a modified Swift file (`BenchApp` `Module000.swift` edited across slots), `shared-sdk` satisfies all SDK explicit module dependencies on disk so `XCBuild` skips launching those 126 clang jobs altogether, leaving only target Swift compilation tasks whose input list includes the edited sibling file; testing an unmodified peer worktree at the same `HEAD` confirms `22 / 22` (`100%`) cross-slot Swift CAS hits alongside `shared-sdk`.
  2. **Simulator daemon slimming requires protecting `com.apple.gamed`**: Disabling 65 background daemons (`posterboard`, `siri`, `spotlight`, `parsec`, `photoanalysis`, `cloudd`, etc.) via `xcrun simctl spawn <udid> launchctl disable` reduces fresh-clone first-boot test latency (`34.88s -> 22.30s`), whereas disabling `com.apple.gamed` triggers a reproducible `~10s` XPC timeout stall during test-host startup. `SimulatorSlimmer.neverDisableSubstrings` therefore explicitly protects `"gamed"` alongside core runtime/XCTest daemons.
  3. **`build.db` binary `key_names` + `PIFCache` target graph**: XCBuild's `build.db` stores `key_names.key` blobs that may begin with non-UTF-8 prefix bytes, requiring safe `String(decoding:as:UTF8.self)` control-character sanitization in `BuildDBProfiler`. Separately, `XCBuildData/PIFCache/{workspace,project,target}/*-json` encodes exact source-file membership (`groupTree` + `buildPhases`) and target dependencies (`dependencies`), allowing `--affected` to traverse reverse edges cleanly and skip 0-impact doc diffs while falling back conservatively when project manifests, `.xcconfig`/entitlements, or unmapped code files change.
  4. **Never optimize release/archive actions**: Automatically suppressing index store, shared SDK caches, single-arch narrowing, and `--fast-agent` (`GCC_GENERATE_DEBUGGING_SYMBOLS=NO`, `ENABLE_DEBUG_DYLIB=NO`, `VALIDATE_PRODUCT=NO`, `DONT_RUN_SWIFT_STDLIB_TOOL=YES`) when the parsed action list includes `archive`, `install`, `exportArchive`, `clean`, or `analyze` ensures distribution builds remain untouched.
- **Verification:** Covered in `V05FeaturesTests` (`116/116` Swift Testing unit tests including `LIBDISPATCH_COOPERATIVE_POOL_STRICT=1`), `run-evals.py` (`7/7`), and `run-live-xcode-evals.py` (`13/13` including live `--affected`, `--fast-agent` failure diagnostics, and `doctor --profile`).
