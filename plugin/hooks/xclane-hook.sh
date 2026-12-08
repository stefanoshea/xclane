#!/bin/sh
set -eu

exec python3 -c '
import json
import os
import re
import shutil
import subprocess
import sys
import time

XCODE_BUILD_TOOLS = ("BuildProject", "RunSomeTests", "RunAllTests", "RunProject")
CLAUDE_SHELL_TOOLS = {"Bash", "bash", "shell", "exec_command", "Shell"}
SAFE_ID_RE = re.compile(r"^[A-Za-z0-9._-]{1,128}$")
VAR_ASSIGN_RE = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*=")
SHELL_KEYWORDS = {"!", "time", "then", "do", "else", "elif", "if", "while", "until"}
BOUNDARY_OPS = {";", "&", "&&", "|", "||", "|&", "\n", "(", ")", "{", "}"}
READONLY_XCODEBUILD_FLAGS = {
    "-version",
    "-showsdks",
    "-list",
    "-showBuildSettings",
    "-showdestinations",
    "-showDestinations",
    "-help",
    "--help",
    "-usage",
    "-checkFirstLaunchStatus",
}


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


def resolve_xclane_home():
    override = os.environ.get("XCLANE_HOME")
    if override:
        return os.path.expanduser(override)
    return os.path.join(os.path.expanduser("~"), "Library", "Developer", "xclane")


def redact_command_for_log(cmd):
    tokens, _ = tokenize_shell_region(cmd, 0, len(cmd))
    spans = []
    for kind, text, start, end in tokens:
        if kind == "WORD" and VAR_ASSIGN_RE.match(text):
            key = text.split("=", 1)[0]
            if key != "XCLANE_ALLOW_RAW_XCODEBUILD":
                spans.append((start, end, f"{key}=<redacted>"))
    out = cmd
    for start, end, repl in reversed(spans):
        out = out[:start] + repl + out[end:]
    return out


def log_raw_optout(cmd, cwd):
    try:
        root = resolve_xclane_home()
        os.makedirs(root, exist_ok=True)
        log_path = os.path.join(root, "raw-xcodebuild-optout.log")
        fd = os.open(log_path, os.O_WRONLY | os.O_CREAT | os.O_APPEND, 0o600)
        with os.fdopen(fd, "a", encoding="utf-8") as f:
            entry = {
                "timestamp": int(time.time()),
                "cwd": cwd,
                "command": redact_command_for_log(cmd),
            }
            f.write(json.dumps(entry) + "\n")
    except Exception:
        pass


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


def find_matching_dollar_paren(s, open_paren_idx):
    """Given index of `(` in `$(`, return index of matching `)` or None."""
    n = len(s)
    i = open_paren_idx + 1
    depth = 1
    in_sq = False
    in_dq = False
    while i < n:
        ch = s[i]
        if in_sq:
            if ch == "\x27":
                in_sq = False
            i += 1
        elif in_dq:
            if ch == "\\" and i + 1 < n:
                i += 2
            elif ch == "\"":
                in_dq = False
                i += 1
            elif ch == "$" and i + 1 < n and s[i + 1] == "(":
                end = find_matching_dollar_paren(s, i + 1)
                if end is None:
                    return None
                i = end + 1
            elif ch == "`":
                bt_end = find_matching_backtick(s, i)
                if bt_end is None:
                    return None
                i = bt_end + 1
            else:
                i += 1
        else:
            if ch == "\\" and i + 1 < n:
                i += 2
            elif ch == "\x27":
                in_sq = True
                i += 1
            elif ch == "\"":
                in_dq = True
                i += 1
            elif ch == "(":
                depth += 1
                i += 1
            elif ch == ")":
                depth -= 1
                if depth == 0:
                    return i
                i += 1
            elif ch == "`":
                bt_end = find_matching_backtick(s, i)
                if bt_end is None:
                    return None
                i = bt_end + 1
            else:
                i += 1
    return None


def find_matching_backtick(s, open_idx):
    n = len(s)
    i = open_idx + 1
    while i < n:
        ch = s[i]
        if ch == "\\" and i + 1 < n:
            i += 2
        elif ch == "`":
            return i
        else:
            i += 1
    return None


def try_scan_substitution(s, i, end_idx, nested_regions, parts):
    """If `s[i:]` starts a `$(...)` or backtick substitution, record it and return new index."""
    c = s[i]
    if c == "$" and i + 1 < end_idx and s[i + 1] == "(":
        sub_end = find_matching_dollar_paren(s, i + 1)
        if sub_end is not None and sub_end < end_idx:
            nested_regions.append((i + 2, sub_end))
            parts.append(s[i : sub_end + 1])
            return sub_end + 1
    elif c == "`":
        bt_end = find_matching_backtick(s, i)
        if bt_end is not None and bt_end < end_idx:
            nested_regions.append((i + 1, bt_end))
            parts.append(s[i : bt_end + 1])
            return bt_end + 1
    return None


def tokenize_shell_region(s, start_idx, end_idx):
    """Tokenize a shell region [start_idx, end_idx) preserving raw spans and nested substitutions."""
    tokens = []
    nested_regions = []
    i = start_idx

    while i < end_idx:
        ch = s[i]

        # Line continuation at token boundary
        if ch == "\\" and i + 1 < end_idx and s[i + 1] == "\n":
            i += 2
            continue

        if ch in (" ", "\t", "\r"):
            i += 1
            continue

        if ch == "\n":
            tokens.append(("OP", "\n", i, i + 1))
            i += 1
            continue

        if ch == "#":
            while i < end_idx and s[i] != "\n":
                i += 1
            continue

        # Multi-char operators & redirections
        two = s[i : min(end_idx, i + 2)]
        three = s[i : min(end_idx, i + 3)]
        if three in ("<<<", "&>>"):
            tokens.append(("OP", three, i, i + 3))
            i += 3
            continue
        if two in ("&&", "||", "|&", ">>", "<<", "<>", ">&", "<&", "&>", ";;"):
            tokens.append(("OP", two, i, i + 2))
            i += 2
            continue
        if ch in (";", "&", "|", "(", ")", "{", "}", "<", ">"):
            tokens.append(("OP", ch, i, i + 1))
            i += 1
            continue

        # FD-prefixed redirection like 2> or 2>&1
        if ch.isdigit():
            m = re.match(r"(\d+(?:>>?|<<?<?|<>|>&|<&)(?:\d+|-)?)", s[i:end_idx])
            if m and (i == start_idx or s[i - 1] in (" ", "\t", "\n", ";", "&", "|", "(")):
                op = m.group(1)
                tokens.append(("OP", op, i, i + len(op)))
                i += len(op)
                continue

        # Scan a shell word (handling quotes, escapes, and nested substitutions)
        word_start = i
        parts = []
        while i < end_idx:
            c = s[i]
            if c in (" ", "\t", "\r", "\n", ";", "&", "|", "(", ")", "<", ">"):
                break
            if c == "\\" and i + 1 < end_idx:
                if s[i + 1] == "\n":
                    i += 2
                    continue
                parts.append(s[i + 1])
                i += 2
                continue
            if c == "\x27":
                i += 1
                sq_start = i
                while i < end_idx and s[i] != "\x27":
                    i += 1
                parts.append(s[sq_start:i])
                if i < end_idx and s[i] == "\x27":
                    i += 1
                continue
            if c == "\"":
                i += 1
                while i < end_idx and s[i] != "\"":
                    dc = s[i]
                    if dc == "\\" and i + 1 < end_idx:
                        if s[i + 1] == "\n":
                            i += 2
                            continue
                        if s[i + 1] in ("\"", "\\", "$", "`"):
                            parts.append(s[i + 1])
                            i += 2
                        else:
                            parts.append(dc)
                            parts.append(s[i + 1])
                            i += 2
                    else:
                        next_idx = try_scan_substitution(s, i, end_idx, nested_regions, parts)
                        if next_idx is not None:
                            i = next_idx
                        else:
                            parts.append(dc)
                            i += 1
                if i < end_idx and s[i] == "\"":
                    i += 1
                continue
            next_idx = try_scan_substitution(s, i, end_idx, nested_regions, parts)
            if next_idx is not None:
                i = next_idx
                continue
            parts.append(c)
            i += 1

        word_text = "".join(parts)
        tokens.append(("WORD", word_text, word_start, i))

    return tokens, nested_regions


def split_simple_commands(tokens):
    commands = []
    cur = []
    for tok in tokens:
        if tok[0] == "OP" and tok[1] in BOUNDARY_OPS:
            if cur:
                commands.append(cur)
                cur = []
        else:
            cur.append(tok)
    if cur:
        commands.append(cur)
    return commands


def strip_redirections(cmd_tokens):
    words = []
    i = 0
    while i < len(cmd_tokens):
        kind, text, start, end = cmd_tokens[i]
        if kind == "OP":
            # Skip standalone redirection operator and target word if operator has no embedded target (e.g. `>`, `<`, `>>`)
            if text in ("<", ">", ">>", "<<", "<<<", "<>", ">&", "<&", "&>", "&>>") or re.match(r"^\d+(?:>>?|<<?<?|<>|>&|<&)$", text):
                i += 2
            else:
                i += 1
            continue
        words.append((text, start, end))
        i += 1
    return words


def analyze_region(s, start_idx, end_idx, state):
    tokens, nested_regions = tokenize_shell_region(s, start_idx, end_idx)
    for sub_start, sub_end in nested_regions:
        analyze_region(s, sub_start, sub_end, state)

    for raw_cmd in split_simple_commands(tokens):
        words = strip_redirections(raw_cmd)
        if not words:
            continue

        idx = 0
        # Handle `export XCLANE_ALLOW_RAW_XCODEBUILD=1` earlier in the script
        if words[0][0] == "export":
            for w, _, _ in words[1:]:
                if w == "XCLANE_ALLOW_RAW_XCODEBUILD=1":
                    state["allow_raw_optout"] = True
            continue

        # Skip leading shell keywords and VAR=val assignments
        while idx < len(words):
            w = words[idx][0]
            if w in SHELL_KEYWORDS:
                idx += 1
                continue
            if VAR_ASSIGN_RE.match(w):
                if w == "XCLANE_ALLOW_RAW_XCODEBUILD=1":
                    state["allow_raw_optout"] = True
                idx += 1
                continue
            if w == "command":
                # `command -v ...` or `command -V ...` is just lookup, never execution
                if idx + 1 < len(words) and words[idx + 1][0] in ("-v", "-V"):
                    idx = len(words)
                    break
                idx += 1
                continue
            if w == "nohup":
                idx += 1
                continue
            break

        if idx >= len(words):
            continue

        # Unwrap `env [flags...] [VAR=val...]`
        while idx < len(words) and os.path.basename(words[idx][0]) == "env":
            idx += 1
            while idx < len(words):
                ew = words[idx][0]
                if ew == "--":
                    idx += 1
                    break
                if ew in ("-u", "-C", "-S"):
                    idx += 2
                    continue
                if ew.startswith("-"):
                    idx += 1
                    continue
                if VAR_ASSIGN_RE.match(ew):
                    if ew == "XCLANE_ALLOW_RAW_XCODEBUILD=1":
                        state["allow_raw_optout"] = True
                    idx += 1
                    continue
                break

        if idx >= len(words):
            continue

        cmd_word, cmd_start, cmd_end = words[idx]
        cmd_base = os.path.basename(cmd_word)

        if cmd_base == "xclane":
            continue

        if cmd_base == "xcrun":
            scan = idx + 1
            xcrun_lookup_only = False
            xcrun_sdk = None
            while scan < len(words):
                w = words[scan][0]
                if w in ("-f", "--find", "--show-sdk-path", "--show-sdk-version", "--show-sdk-build-version", "--show-sdk-platform-path", "--show-sdk-platform-version"):
                    xcrun_lookup_only = True
                    break
                if w in ("--sdk", "-sdk") and scan + 1 < len(words):
                    xcrun_sdk = words[scan + 1][0]
                    scan += 2
                    continue
                if w in ("--toolchain", "--log"):
                    scan += 2
                    continue
                if w.startswith("-"):
                    scan += 1
                    continue
                break
            if xcrun_lookup_only or scan >= len(words):
                continue
            target_word, _, target_end = words[scan]
            if os.path.basename(target_word) != "xcodebuild":
                continue
            cmd_end = target_end
            replacement = f"xclane xcodebuild -sdk {xcrun_sdk}" if xcrun_sdk else "xclane xcodebuild"
            arg_words = [w for w, _, _ in words[scan + 1 :]]
        elif cmd_base == "xcodebuild":
            replacement = "xclane xcodebuild"
            arg_words = [w for w, _, _ in words[idx + 1 :]]
        else:
            continue

        if any(a in READONLY_XCODEBUILD_FLAGS for a in arg_words):
            continue

        state["raw_spans"].append((cmd_start, cmd_end, replacement))


def inspect_shell_command(cmd):
    state = {"raw_spans": [], "allow_raw_optout": os.environ.get("XCLANE_ALLOW_RAW_XCODEBUILD") == "1"}
    analyze_region(cmd, 0, len(cmd), state)
    spans = sorted(set(state["raw_spans"]), key=lambda item: (item[0], item[1]))
    if not spans:
        return False, False, cmd
    if state["allow_raw_optout"]:
        return True, True, cmd
    rewritten = cmd
    for start, end, replacement in reversed(spans):
        rewritten = rewritten[:start] + replacement + rewritten[end:]
    return True, False, rewritten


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

        has_raw_xcodebuild, allow_optout, rewritten = inspect_shell_command(cmd)
        if has_raw_xcodebuild and xclane_bin and in_git_worktree(cwd):
            if allow_optout:
                log_raw_optout(cmd, cwd)
                sys.stderr.write("[xclane-hook] raw xcodebuild allowed via XCLANE_ALLOW_RAW_XCODEBUILD=1 (logged)\n")
                pass_through(protocol, event)
            reason = (
                "Run xcodebuild through xclane for warm build lanes, simulator pooling, "
                "and Xcode GUI coordination (or call xclane_build / xclane_test MCP tools, "
                "or use `xclane bench` / `XCLANE_ALLOW_RAW_XCODEBUILD=1` for baseline measurement). "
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
