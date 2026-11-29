---
name: xclane
description: Coordinate Xcode builds, tests, and iOS simulators across parallel agents and git worktrees using xclane warm build slots and Xcode GUI yielding.
---

# XCLane Runbook

Use `xclane` for headless builds, test runs, and parallel worktree verification so agents share warm fixed-path `DerivedData` slots and isolated simulator leases without colliding with the user's open Xcode window.

## When to Use `xclane` vs Native Xcode MCP

- **Use `xclane`** (`xclane_build`, `xclane_test`, `xclane_run` MCP tools, or `xclane xcodebuild ...` / `xclane run -- ...` in shell commands) for:
  - Builds and test suites in git worktrees or parallel agent sessions.
  - Headless CI-style verification (`build`, `test`, `swift test`, etc.).
  - Any run that benefits from warm incremental `DerivedData` slots and leased simulator clones.
- **Use native Xcode MCP** (`windowtab-*` workspace) for:
  - Interactive GUI inspection, SwiftUI `RenderPreview`, and Xcode Previews.
  - Connected physical-device debugging or user-facing Xcode window runs.
  - Note: the plugin hook automatically acquires and releases `xclane gui-lock` around Xcode MCP build/test calls (`BuildProject`, `RunSomeTests`, `RunAllTests`, `RunProject`) so background `xclane` agents yield cleanly.

## Core Workflows

### MCP Tools (Preferred)

- `xclane_build`: Build a scheme/target in a warm slot (`cwd`, `scheme`, `project`, `workspace`, `configuration`, `destination`, `extraArgs`, `productsDir`, `slot`, `noYield`, `noCache`, `background`).
- `xclane_test`: Run tests in a warm slot with an automatically leased simulator clone or locked explicit `id=<UDID>` (`cwd`, `scheme`, `project`, `workspace`, `configuration`, `destination`, `testPlan`, `onlyTesting`, `skipTesting`, `shards`, `simSlot`, `simDevice`, `simOS`, `extraArgs`, `slot`, `noYield`, `background`).
- `xclane_run`: Run an arbitrary command inside a synced slot with sanitized environment variables (`command`, `cwd`, `slot`, `noYield`, `background`).
- `xclane_job`: Inspect, wait on (`timeoutSeconds`), list, or cancel background jobs launched with `background: true` (`action`: `status` | `wait` | `list` | `cancel`, `jobId`, `timeoutSeconds`).
- `xclane_status`: Inspect active build slots, permits, simulator leases, and GUI lock state (`cwd`, `sizes`).
- `xclane_slots`: List, remove, prune, or pre-warm warm build slots (`action`: `list` | `remove` | `prune` | `warm`, `cwd`, `slot`, `count`, `all`, `force`, `ifIdle`, `lowPriority`, `confirm`, `sizes`, `background`).
- `xclane_sim`: Inspect or prune managed simulator clones (`action`: `list` | `prune`, `idleDays`).
- `xclane_doctor`: Diagnose toolchain, git repo, environment, and slot health (`cwd`, `checkEnv`).

### CLI Equivalents

```sh
xclane xcodebuild -scheme App -destination 'generic/platform=iOS Simulator' build
xclane xcodebuild -scheme App -destination 'platform=iOS Simulator,name=iPhone 18 Pro' test
xclane xcodebuild --shards 3 -scheme App -destination 'platform=iOS Simulator,name=iPhone 18 Pro' test
xclane slots warm --if-idle --background
xclane run -- swift test
xclane status --json
xclane doctor --json
```

## GUI Yielding, Simulator Slots & Troubleshooting

- **GUI yielding**: By default, `xclane` checks `gui-lock` leases, configured external lockfiles, and active compiler/`XCBBuildService`/`SWBBuildService` processes owned by `Xcode.app` or Xcode 27's headless `Xcode Service.app`, yielding while Xcode is building. Pass `--no-yield` (or `noYield: true` in MCP) only when explicitly overriding GUI yield.
- **Background slot pre-warming (`xclane slots warm`)**: After building in Slot 1, pre-warm Slot 2 at low utility QoS (`--if-idle --background`) so a second parallel agent or worktree lands on an already-warm slot immediately. Without explicit args after `--`, `xclane slots warm` replays the repository's last successful build arguments.
- **Parallel test sharding (`--shards N`)**: Builds once with `build-for-testing`, enumerates tests cleanly (XCTest + Swift Testing), and fans `test-without-building` across up to `N` isolated `xclane-*` simulator clones in parallel.
- **Long cold builds (`background: true`)**: If a cold build might exceed your MCP client's tool call timeout, pass `background: true` to `xclane_build` / `xclane_test` / `xclane_run` and poll or wait with `xclane_job`.
- **Simulator slots**: `xclane` lazily clones baseline simulators (`xclane-<Device>-<n>`) and leases them exclusively via `flock(2)` so parallel test runs do not race on a single booted simulator.
- **Dual-arch note (`generic/platform=iOS Simulator`):** On Apple Silicon Macs, `generic/platform=iOS Simulator` builds both `arm64` and `x86_64`. For faster build-only checks, use a concrete simulator destination (`platform=iOS Simulator,name=...`) or pass `ARCHS=arm64 ONLY_ACTIVE_ARCH=YES` when appropriate.
- **Disabling caching:** `--no-cache` (or `noCache: true` in MCP) forces `COMPILATION_CACHE_ENABLE_CACHING=NO`.
- **Diagnostics:** Run `xclane status --json` to see held permits/slots/simulators and `xclane doctor --env` to verify sanitized environment and toolchain paths.
- **Hook bypass**: Set `XCLANE_HOOK=0` in the environment only if you need to temporarily disable the `PreToolUse`/`PostToolUse` hook.
