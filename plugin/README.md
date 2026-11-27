# XCLane Agent Plugin Bundle

Agent integration bundle for [`xclane`](../README.md) (**Antigravity, Claude Code, and OpenAI Codex**) — warm fixed-path Xcode build slots, managed simulator pooling, Xcode GUI (`windowtab-*`) coordination, and a built-in stdio MCP server.

## What's Included

- **MCP Server (`xclane`)**: Exposes `xclane_build`, `xclane_test`, `xclane_run`, `xclane_job`, `xclane_status`, `xclane_slots`, `xclane_sim`, and `xclane_doctor` via `xclane mcp`.
- **Dual-Protocol Lifecycle Hooks (`hooks/xclane-hook.sh`)**:
  - `PreToolUse` (Antigravity `run_command`, Claude Code / Codex `Bash` / `shell` / `exec_command`): Redirects raw `xcodebuild` invocations inside git worktrees to `xclane xcodebuild` (or `xclane_build` / `xclane_test`). Set `XCLANE_HOOK=0` to disable.
  - `PreToolUse` / `PostToolUse` (Xcode MCP): Automatically acquires and releases `xclane gui-lock` around Xcode MCP build/test calls (`BuildProject`, `RunSomeTests`, `RunAllTests`, `RunProject`) so background agents yield cleanly.
- **Skill (`skills/xclane/SKILL.md`)**: Agent runbook for choosing between `xclane` and native Xcode MCP, GUI yielding, and simulator slots.
- **Rules (`rules/AGENTS.md`)**: Standing workspace rules active whenever the Antigravity plugin is enabled.

## Installation

Via Homebrew (recommended):

```sh
brew install stefanoshea/tap/xclane
xclane plugin install --client all   # or antigravity | claude | codex
```

Or build from source:

```sh
swift build -c release
.build/release/xclane plugin install --client all   # or antigravity | claude | codex
```

To remove client integrations cleanly later:

```sh
xclane plugin uninstall --client all   # add --remove-binary if installed outside Homebrew
```

## Managing in Antigravity

Once installed for Antigravity, open **Customizations** in Antigravity to view, enable, disable, or uninstall the **XCLane** (`xclane`) plugin. Changes take effect live without restarting.
