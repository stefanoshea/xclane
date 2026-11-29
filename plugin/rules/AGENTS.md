# XCLane Coordinator Rules

- Prefer `xclane` (`xclane_build`, `xclane_test`, `xclane_run` MCP tools, or `xclane xcodebuild`) over raw `xcodebuild` when building or testing inside a git worktree so builds use warm fixed-path slots, isolated simulator leases, and Xcode GUI coordination.
- For multi-suite test runs, pass `--shards N` (or `shards: N` in `xclane_test`) to build once and fan tests across parallel simulators; use `--affected` (or `affected: true`) when iterating on a focused change to test only targets impacted via PIFCache; use `xclane slots warm --if-idle --background` to pre-warm idle spare slots before parallel agent work.
- For fast agent iteration loops where dSYMs/debug dylibs are not needed, add `--fast-agent` (or `fastAgent: true`). Use `xclane sim slim --all` to trim background daemons in managed clones and `xclane doctor --profile` when diagnosing build-time bottlenecks or `.xcbuilddata` bloat.
- Keep using the native Xcode MCP (`windowtab-*`) for interactive previews (`RenderPreview`), physical device runs, and user-facing Xcode window tasks.
- Do not pass `--no-yield` unless the user explicitly asks to override Xcode GUI yielding.
- When diagnosing build-slot contention, simulator pool state, or environment issues, check `xclane_status` / `xclane_doctor` (or `xclane status --json` / `xclane doctor --json`).
