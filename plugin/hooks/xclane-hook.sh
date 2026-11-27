#!/bin/sh
set -eu

exec python3 -c '
import json
import os
import re
import shutil
import subprocess
import sys

XCODE_BUILD_TOOLS = ("BuildProject", "RunSomeTests", "RunAllTests", "RunProject")
CLAUDE_SHELL_TOOLS = {"Bash", "bash", "shell", "exec_command", "Shell"}
SAFE_ID_RE = re.compile(r"^[A-Za-z0-9._-]{1,128}$")
XCODEBUILD_RE = re.compile(
    r"(^|[;&|(\n]|\$\()"          # command boundary
    r"(\s*(?:[A-Za-z_][A-Za-z0-9_]*=(?:\"[^\"]*\"|\x27[^\x27]*\x27|\S*)\s+)*)"  # optional VAR=val
    r"(?:xcrun\s+)?xcodebuild\b"
)


def resolve_xclane_bin():
    found = shutil.which("xclane")
    if found:
        return found
    home = os.path.expanduser("~")
    for candidate in (
        os.path.join(home, ".local", "bin", "xclane"),
        "/opt/homebrew/bin/xclane",
        "/usr/local/bin/xclane",
    ):
        if os.path.isfile(candidate) and os.access(candidate, os.X_OK):
            return candidate
    return None


def pass_through(protocol, event):
    # Antigravity expects {} on PostToolUse and 0 bytes on PreToolUse;
    # Claude Code / Codex accept 0 bytes + exit 0 on both events.
    if protocol == "antigravity" and event == "PostToolUse":
        sys.stdout.write("{}\n")
    sys.exit(0)


def deny_xcodebuild(protocol, reason):
    if protocol == "claude":
        out = {
            "hookSpecificOutput": {
                "hookEventName": "PreToolUse",
                "permissionDecision": "deny",
                "permissionDecisionReason": reason,
            }
        }
    else:
        out = {
            "decision": "deny",
            "reason": reason,
        }
    sys.stdout.write(json.dumps(out) + "\n")
    sys.exit(0)


def detect_xcode_mcp_tool(tool_name, args):
    if not isinstance(args, dict):
        args = {}
    if tool_name == "call_mcp_tool":
        server = args.get("ServerName", "")
        mcp_tool = args.get("ToolName", "")
        if server == "xcode" and mcp_tool in XCODE_BUILD_TOOLS:
            return mcp_tool
        return None
    if tool_name.startswith("mcp_") or tool_name.startswith("call_mcp"):
        for candidate in XCODE_BUILD_TOOLS:
            if candidate in tool_name:
                server = str(args.get("ServerName") or "")
                if server == "xcode" or "xcode" in tool_name.lower():
                    return candidate
    return None


def is_safe_lease_id(tool_id):
    return bool(tool_id and ".." not in tool_id and SAFE_ID_RE.match(tool_id))


def in_git_worktree(cwd):
    if not cwd or not os.path.isdir(cwd):
        return False
    try:
        res = subprocess.run(
            ["git", "-C", cwd, "rev-parse", "--is-inside-work-tree"],
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
            timeout=3,
        )
        return res.returncode == 0 and res.stdout.strip() == "true"
    except Exception:
        return False


def main():
    protocol = "antigravity"
    event = ""
    try:
        raw = sys.stdin.read()
        if not raw.strip():
            pass_through(protocol, event)
        payload = json.loads(raw)
    except Exception:
        pass_through(protocol, event)

    if not isinstance(payload, dict):
        pass_through(protocol, event)

    if "hook_event_name" in payload or "tool_name" in payload:
        protocol = "claude"
        event = str(payload.get("hook_event_name") or "")
        tool_name = str(payload.get("tool_name") or "")
        args = payload.get("tool_input") or {}
        tool_id = str(payload.get("tool_use_id") or payload.get("call_id") or payload.get("session_id") or "")
    else:
        protocol = "antigravity"
        event = str(payload.get("hookEventName") or "")
        tool_call = payload.get("toolCall") or {}
        if not isinstance(tool_call, dict):
            pass_through(protocol, event)
        tool_id = str(tool_call.get("id") or "")
        tool_name = str(tool_call.get("name") or "")
        args = tool_call.get("args") or {}

    if os.environ.get("XCLANE_HOOK") == "0":
        pass_through(protocol, event)

    if not isinstance(args, dict):
        args = {}
    cwd = payload.get("cwd") or os.getcwd()

    xclane_bin = resolve_xclane_bin()

    # Case A: PreToolUse + shell tool (Antigravity run_command, Claude/Codex Bash/shell/exec_command)
    is_shell_tool = (
        tool_name == "run_command" if protocol == "antigravity" else tool_name in CLAUDE_SHELL_TOOLS
    )
    if event == "PreToolUse" and is_shell_tool:
        cmd = args.get("CommandLine") or args.get("command") or args.get("cmd") or ""
        if not isinstance(cmd, str) or not cmd.strip():
            pass_through(protocol, event)

        if os.environ.get("XCLANE_DERIVED_DATA"):
            pass_through(protocol, event)

        # Strip already-wrapped `xclane ... xcodebuild` invocations so chained commands
        # like `xclane xcodebuild ... && xcodebuild ...` are still caught and denied.
        remaining_cmd = re.sub(
            r"(^|[;&|(\n]|\$\()"
            r"(\s*(?:[A-Za-z_][A-Za-z0-9_]*=(?:\"[^\"]*\"|\x27[^\x27]*\x27|\S*)\s+)*)"
            r"xclane\s+(?:[^\n;&|]*\s+)?xcodebuild\b",
            r"\1\2__xclane_wrapped__",
            cmd,
        )

        if xclane_bin and XCODEBUILD_RE.search(remaining_cmd) and in_git_worktree(cwd):
            rewritten = XCODEBUILD_RE.sub(r"\1\2xclane xcodebuild", remaining_cmd).replace("__xclane_wrapped__", "xclane xcodebuild")
            reason = (
                "Run xcodebuild through xclane for warm build slots, simulator pooling, "
                "and Xcode GUI coordination (or call xclane_build / xclane_test MCP tools). "
                f"Suggested: {rewritten}"
            )
            deny_xcodebuild(protocol, reason)

        pass_through(protocol, event)

    # Case B: PreToolUse + Xcode MCP build/test tool
    if event == "PreToolUse":
        matched_tool = detect_xcode_mcp_tool(tool_name, args)
        if matched_tool and xclane_bin and is_safe_lease_id(tool_id):
            try:
                subprocess.run(
                    [xclane_bin, "gui-lock", "acquire", "--id", tool_id, "--label", matched_tool],
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                    timeout=5,
                )
            except Exception:
                pass
        pass_through(protocol, event)

    # Case C: PostToolUse + Xcode MCP build/test tool
    if event == "PostToolUse":
        matched_tool = detect_xcode_mcp_tool(tool_name, args)
        if matched_tool and xclane_bin and is_safe_lease_id(tool_id):
            try:
                subprocess.run(
                    [xclane_bin, "gui-lock", "release", "--id", tool_id],
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                    timeout=5,
                )
            except Exception:
                pass
        pass_through(protocol, event)

    pass_through(protocol, event)


if __name__ == "__main__":
    main()
'