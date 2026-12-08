#!/usr/bin/env python3
"""End-to-end eval harness for xclane CLI, MCP stdio server, hooks, and security invariants."""

import argparse
import json
import os
import select
import shutil
import stat
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path


def run(cmd, cwd=None, env=None, input_text=None, timeout=30):
    return subprocess.run(
        cmd,
        cwd=cwd,
        env=env,
        input=input_text,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        timeout=timeout,
    )


def make_sandbox_env(sandbox: Path) -> dict:
    env = dict(os.environ)
    env["XCLANE_HOME"] = str(sandbox / "home")
    env["XCLANE_CONFIG"] = str(sandbox / "config.json")
    return env


def init_multi_worktree_repo(base: Path, file_count: int = 150) -> tuple[Path, Path, Path]:
    main_repo = base / "repo-main"
    main_repo.mkdir(parents=True)
    src_dir = main_repo / "Sources"
    src_dir.mkdir()
    for i in range(file_count):
        (src_dir / f"File{i:03d}.swift").write_text(f"public let v{i} = {i}\n")
    (main_repo / ".gitignore").write_text("Secrets.xcconfig\n*.local\n")
    (main_repo / ".xclane.json").write_text(
        json.dumps({"sync": {"includeIgnored": ["Secrets.xcconfig"]}}) + "\n"
    )
    (main_repo / "Secrets.xcconfig").write_text("API_KEY = local-dev\n")

    run(["git", "init", "-b", "main"], cwd=main_repo).check_returncode()
    run(["git", "config", "user.email", "eval@example.com"], cwd=main_repo).check_returncode()
    run(["git", "config", "user.name", "Eval"], cwd=main_repo).check_returncode()
    run(["git", "add", ".gitignore", ".xclane.json", "Sources"], cwd=main_repo).check_returncode()
    run(["git", "commit", "-m", "initial"], cwd=main_repo).check_returncode()

    wt1 = base / "wt-1"
    wt2 = base / "wt-2"
    run(["git", "worktree", "add", "-b", "branch-1", str(wt1)], cwd=main_repo).check_returncode()
    run(["git", "worktree", "add", "-b", "branch-2", str(wt2)], cwd=main_repo).check_returncode()
    (wt1 / "Secrets.xcconfig").write_text("API_KEY = local-dev\n")
    (wt2 / "Secrets.xcconfig").write_text("API_KEY = local-dev\n")

    # Mutate exactly 1 tracked file in wt-2 and commit
    (wt2 / "Sources" / "File000.swift").write_text("public let v0 = 999\n")
    run(["git", "add", "Sources/File000.swift"], cwd=wt2).check_returncode()
    run(["git", "commit", "-m", "change one file in wt2"], cwd=wt2).check_returncode()
    return main_repo, wt1, wt2


def eval_cli_surface(xclane_bin: str, sandbox: Path) -> tuple[bool, str]:
    env = make_sandbox_env(sandbox)
    help_cmds = [
        ["--version"],
        ["--help"],
        ["xcodebuild", "--help"],
        ["xcodebuild", "-h"],
        ["run", "--help"],
        ["sim", "--help"],
        ["doctor", "--help"],
        ["lanes", "--help"],
        ["lanes", "warm", "--help"],
        ["clean", "--help"],
        ["bench", "--help"],
        ["slots", "--help"],
        ["gui-lock", "--help"],
        ["plugin", "--help"],
    ]
    for args in help_cmds:
        res = run([xclane_bin] + args, env=env)
        if res.returncode != 0 or not res.stdout.strip():
            return False, f"Command {args} failed (exit={res.returncode}): {res.stderr}"
        if args == ["--version"] and "0.7.0" not in res.stdout:
            return False, f"Expected version 0.7.0, got: {res.stdout}"
        if args == ["plugin", "--help"] and "uninstall" not in res.stdout:
            return False, f"plugin --help missing uninstall subcommand: {res.stdout}"
        if args == ["xcodebuild", "--help"]:
            for flag in ("--shards", "--fast-agent", "--affected", "--index-store", "--no-shared-sdk-caches", "--lane"):
                if flag not in res.stdout:
                    return False, f"xcodebuild --help missing {flag} option: {res.stdout}"
        if args == ["sim", "--help"] and "slim" not in res.stdout:
            return False, f"sim --help missing slim subcommand: {res.stdout}"
        if args == ["doctor", "--help"] and "--profile" not in res.stdout:
            return False, f"doctor --help missing --profile option: {res.stdout}"
        if args == ["lanes", "warm", "--help"] and "--if-idle" not in res.stdout:
            return False, f"lanes warm --help missing --if-idle option: {res.stdout}"

    cmds_res = run([xclane_bin, "commands", "--json"], env=env)
    if cmds_res.returncode != 0:
        return False, f"commands --json failed: {cmds_res.stderr}"
    parsed = json.loads(cmds_res.stdout)
    if not parsed.get("ok"):
        return False, f"commands --json ok != true: {parsed}"

    for sub in (["status", "--json"], ["doctor", "--json"], ["doctor", "--profile", "--json"]):
        res = run([xclane_bin] + sub, cwd=str(sandbox), env=env)
        if res.returncode != 0:
            return False, f"{sub} failed: {res.stderr}"
        if not json.loads(res.stdout).get("ok"):
            return False, f"{sub} ok != true"

    return True, f"Checked {len(help_cmds)} help/version commands + JSON endpoints"


def eval_worktree_mirror_and_mtime(xclane_bin: str, sandbox: Path) -> tuple[bool, str]:
    env = make_sandbox_env(sandbox)
    _, wt1, wt2 = init_multi_worktree_repo(sandbox, file_count=150)

    # 1. Cold run in wt-1 -> mirrors tracked files + ignored Secrets.xcconfig
    r1 = run(
        [xclane_bin, "run", "--from", str(wt1), "--no-yield", "--json", "--", "/bin/test", "-f", "Secrets.xcconfig"],
        env=env,
    )
    if r1.returncode != 0:
        return False, f"wt1 run failed: {r1.stderr}\n{r1.stdout}"
    d1 = json.loads(r1.stdout)["data"]
    if d1["syncedFiles"] < 1:
        return False, f"Expected >=1 synced file (Secrets.xcconfig), got syncedFiles={d1['syncedFiles']}"
    timings = d1.get("timings") or {}
    if any(k not in timings for k in ("syncSeconds", "prepareSeconds", "bootstrapSeconds", "commandSeconds", "writeBackSeconds")):
        return False, f"Missing phase timings in BuildSummary: {d1}"

    # Record mtimes inside slot 1
    slot1_file = Path(env["XCLANE_HOME"])
    slot1_targets = list(slot1_file.glob("**/slots/*/src/Sources/File050.swift"))
    if not slot1_targets:
        return False, "Missing mirrored File050.swift in slot"
    mtime_before = slot1_targets[0].stat().st_mtime_ns

    # 2. Repeat run in wt-1 -> 0 synced files (stat hit)
    r2 = run(
        [xclane_bin, "run", "--from", str(wt1), "--no-yield", "--json", "--", "/usr/bin/true"],
        env=env,
    )
    d2 = json.loads(r2.stdout)["data"]
    if d2["syncedFiles"] != 0:
        return False, f"Expected syncedFiles=0 on repeat wt1 run, got {d2['syncedFiles']}"

    # 3. Cross-worktree run in wt-2 without --slot -> auto-selects warm slot 1, only 1 changed file copied, File050 mtime preserved, artifact written back
    r3 = run(
        [
            xclane_bin, "run", "--from", str(wt2), "--no-yield", "--json", "--",
            "/bin/sh", "-c", "echo generated-in-slot > Generated.txt",
        ],
        env=env,
    )
    if r3.returncode != 0:
        return False, f"wt2 run failed: {r3.stderr}"
    d3 = json.loads(r3.stdout)["data"]
    if d3["lane"] != 1:
        return False, f"Expected auto-selected warm lane=1 switching wt1->wt2, got lane={d3['lane']}"
    if d3["syncedFiles"] != 1:
        return False, f"Expected syncedFiles=1 switching wt1->wt2, got {d3['syncedFiles']}"
    if slot1_targets[0].stat().st_mtime_ns != mtime_before:
        return False, "Unchanged File050.swift mtime changed across worktree switch"
    if not (wt2 / "Generated.txt").exists() or (wt1 / "Generated.txt").exists():
        return False, "Write-back did not route Generated.txt strictly to wt2"

    st_res = run([xclane_bin, "status", "--sizes", "--json", "--from", str(wt2)], env=env)
    if st_res.returncode != 0:
        return False, f"status --sizes failed: {st_res.stderr}"
    storage = json.loads(st_res.stdout)["data"].get("storage") or {}
    if storage.get("totalPhysicalBytes", 0) <= 0 or storage.get("lanesPhysicalBytes", 0) <= 0:
        return False, f"Expected positive physical storage breakdown, got {storage}"

    return True, f"150 files: cold_copied={d1['syncedFiles']}, repeat_copied={d2['syncedFiles']}, cross_wt_copied={d3['syncedFiles']}"


def eval_parallel_slots_and_permit_cap(xclane_bin: str, sandbox: Path) -> tuple[bool, str]:
    env = make_sandbox_env(sandbox)
    _, wt1, wt2 = init_multi_worktree_repo(sandbox, file_count=10)

    # First test maxConcurrent=2 runs 2 concurrent worktree commands on distinct lanes
    Path(env["XCLANE_CONFIG"]).write_text(json.dumps({"lanes": 3, "maxConcurrent": 2}))
    p1 = subprocess.Popen(
        [xclane_bin, "run", "--from", str(wt1), "--no-yield", "--json", "--", "/bin/sleep", "1.2"],
        env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True
    )
    p2 = subprocess.Popen(
        [xclane_bin, "run", "--from", str(wt2), "--no-yield", "--json", "--", "/bin/sleep", "1.2"],
        env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True
    )
    t0 = time.monotonic()
    out1, err1 = p1.communicate(timeout=45)
    out2, err2 = p2.communicate(timeout=45)
    elapsed_parallel = time.monotonic() - t0
    if p1.returncode != 0 or p2.returncode != 0:
        return False, f"Parallel run failed: p1={p1.returncode} ({err1}), p2={p2.returncode} ({err2})"
    s1 = json.loads(out1)["data"]["lane"]
    s2 = json.loads(out2)["data"]["lane"]
    if s1 == s2:
        return False, f"Concurrent builds collided on lane {s1}"

    # Verify maxConcurrent=1 serializes two runs cleanly
    Path(env["XCLANE_CONFIG"]).write_text(json.dumps({"lanes": 3, "maxConcurrent": 1}))
    t1 = time.monotonic()
    q1 = subprocess.Popen(
        [xclane_bin, "run", "--from", str(wt1), "--no-yield", "--json", "--", "/bin/sleep", "0.8"],
        env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True
    )
    q2 = subprocess.Popen(
        [xclane_bin, "run", "--from", str(wt2), "--no-yield", "--json", "--", "/bin/sleep", "0.8"],
        env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True
    )
    q1.communicate(timeout=45)
    q2.communicate(timeout=45)
    elapsed_serial = time.monotonic() - t1
    if q1.returncode != 0 or q2.returncode != 0:
        return False, "Serialized permit run failed"
    if elapsed_serial < 1.4:
        return False, f"Expected maxConcurrent=1 to serialize >=1.4s, took {elapsed_serial:.2f}s"

    status = json.loads(run([xclane_bin, "status", "--json", "--from", str(wt1)], env=env).stdout)["data"]
    if status["activePermits"]:
        return False, f"Leaked permits after completion: {status['activePermits']}"

    return True, f"Parallel distinct slots ({s1}, {s2}) in {elapsed_parallel:.2f}s; cap=1 serialized in {elapsed_serial:.2f}s; 0 leaks"


def eval_mcp_concurrency_cancel_and_jobs(xclane_bin: str, sandbox: Path) -> tuple[bool, str]:
    env = make_sandbox_env(sandbox)
    _, wt1, _ = init_multi_worktree_repo(sandbox, file_count=10)

    proc = subprocess.Popen(
        [xclane_bin, "mcp"],
        cwd=str(wt1),
        env=env,
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        bufsize=1,
    )
    try:
        def send(obj):
            proc.stdin.write(json.dumps(obj) + "\n")
            proc.stdin.flush()

        def read_for_id(target_id, timeout=5.0):
            deadline = time.monotonic() + timeout
            while time.monotonic() < deadline:
                r, _, _ = select.select([proc.stdout], [], [], max(0.05, deadline - time.monotonic()))
                if not r:
                    continue
                line = proc.stdout.readline()
                if not line:
                    raise RuntimeError("MCP EOF before response")
                msg = json.loads(line)
                if msg.get("id") == target_id:
                    return msg
            raise TimeoutError(f"Timed out waiting for response id={target_id}")

        send({"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": "2025-03-26"}})
        init_resp = read_for_id(1)
        if "result" not in init_resp:
            return False, f"MCP initialize failed: {init_resp}"
        send({"jsonrpc": "2.0", "method": "notifications/initialized"})

        send({"jsonrpc": "2.0", "id": 2, "method": "tools/list"})
        tools_resp = read_for_id(2)
        tool_names = {t["name"] for t in tools_resp["result"]["tools"]}
        expected_tools = {
            "xclane_build", "xclane_test", "xclane_run", "xclane_job",
            "xclane_status", "xclane_lanes", "xclane_sim", "xclane_doctor",
        }
        if tool_names != expected_tools:
            return False, f"Tool mismatch: got {sorted(tool_names)}"

        send({"jsonrpc": "2.0", "id": 3, "method": "resources/list"})
        res_list_resp = read_for_id(3)
        resources = res_list_resp.get("result", {}).get("resources", [])
        if not any(r.get("uri") == "ui://xclane/app.html" for r in resources):
            return False, f"Missing ui://xclane/app.html in resources/list: {res_list_resp}"

        send({"jsonrpc": "2.0", "id": 4, "method": "resources/read", "params": {"uri": "ui://xclane/app.html"}})
        res_read_resp = read_for_id(4)
        contents = res_read_resp.get("result", {}).get("contents", [])
        if not contents or "<!doctype html>" not in contents[0].get("text", ""):
            return False, f"Invalid resources/read response: {res_read_resp}"

        # Launch long-running xclane_run (30s) and verify xclane_status does NOT block
        send({
            "jsonrpc": "2.0", "id": 10, "method": "tools/call",
            "params": {"name": "xclane_run", "arguments": {"cwd": str(wt1), "command": ["/bin/sleep", "30"], "noYield": True}},
        })
        status_ms = 0.0
        status_data = {"activePermits": []}
        for poll_id in range(100, 130):
            time.sleep(0.15)
            t0 = time.monotonic()
            send({
                "jsonrpc": "2.0", "id": poll_id, "method": "tools/call",
                "params": {"name": "xclane_status", "arguments": {"cwd": str(wt1)}},
            })
            status_resp = read_for_id(poll_id, timeout=5.0)
            status_ms = (time.monotonic() - t0) * 1000.0
            if "### XCLane Status" not in status_resp["result"]["content"][0]["text"]:
                return False, f"Expected Markdown status text, got: {status_resp['result']['content']}"
            status_data = status_resp["result"]["structuredContent"]["data"]
            if len(status_data["activePermits"]) == 1:
                break
        if len(status_data["activePermits"]) != 1:
            return False, f"Expected 1 active permit while sleep runs, got {status_data['activePermits']}"

        # Cancel request 10 and confirm permit releases quickly
        send({"jsonrpc": "2.0", "method": "notifications/cancelled", "params": {"requestId": 10}})
        released = False
        for poll_id in range(200, 235):
            time.sleep(0.15)
            send({
                "jsonrpc": "2.0", "id": poll_id, "method": "tools/call",
                "params": {"name": "xclane_status", "arguments": {"cwd": str(wt1)}},
            })
            st = read_for_id(poll_id, timeout=5.0)["result"]["structuredContent"]["data"]
            if len(st["activePermits"]) == 0:
                released = True
                break
        if not released:
            return False, "Cancelled build did not release permit within timeout"

        # Background job flow: xclane_run(background=True) -> xclane_job(wait)
        send({
            "jsonrpc": "2.0", "id": 30, "method": "tools/call",
            "params": {
                "name": "xclane_run",
                "arguments": {"cwd": str(wt1), "command": ["/bin/sh", "-c", "echo mcp-bg"], "background": True, "noYield": True},
            },
        })
        bg_resp = read_for_id(30, timeout=10.0)
        job_id = bg_resp["result"]["structuredContent"]["data"]["jobId"]

        send({
            "jsonrpc": "2.0", "id": 31, "method": "tools/call",
            "params": {"name": "xclane_job", "arguments": {"action": "wait", "jobId": job_id, "timeoutSeconds": 30}},
        })
        wait_resp = read_for_id(31, timeout=35.0)
        job_state = wait_resp["result"]["structuredContent"]["data"]["state"]
        if job_state != "completed":
            return False, f"Background job did not complete: state={job_state}"
    finally:
        proc.stdin.close()
        proc.wait(timeout=5)

    # One-shot piped stdin (immediate EOF after tools/call xclane_status) must flush both replies before exit
    piped_input = "\n".join([
        json.dumps({"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": "2025-06-18"}}),
        json.dumps({"jsonrpc": "2.0", "method": "notifications/initialized"}),
        json.dumps({"jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": {"name": "xclane_status", "arguments": {"cwd": str(wt1)}}}),
    ]) + "\n"
    piped = run([xclane_bin, "mcp"], cwd=str(wt1), env=env, input_text=piped_input, timeout=10)
    if piped.returncode != 0:
        return False, f"One-shot piped MCP exited {piped.returncode}: {piped.stderr}"
    piped_msgs = [json.loads(line) for line in piped.stdout.splitlines() if line.strip()]
    piped_ids = {m.get("id") for m in piped_msgs}
    if {1, 2} - piped_ids:
        return False, f"One-shot piped MCP dropped replies on EOF: got ids {sorted(piped_ids)} from {piped.stdout!r}"

    return True, f"8 tools verified; non-blocking xclane_status={status_ms:.0f}ms; cancel released permit; job {job_id} completed; piped EOF flushed"


def eval_hook_contract(xclane_bin: str, hook_path: Path, sandbox: Path) -> tuple[bool, str]:
    env = make_sandbox_env(sandbox)
    env["PATH"] = f"{Path(xclane_bin).parent}:{env.get('PATH', '')}"
    _, wt1, _ = init_multi_worktree_repo(sandbox, file_count=3)

    def invoke(payload):
        return run([str(hook_path)], env=env, input_text=json.dumps(payload))

    # 1. Benign git status -> 0 bytes stdout
    r_benign = invoke({
        "hookEventName": "PreToolUse", "cwd": str(wt1),
        "toolCall": {"id": "t1", "name": "run_command", "args": {"CommandLine": "git status"}},
    })
    if r_benign.returncode != 0 or r_benign.stdout != "":
        return False, f"Benign command emitted unexpected output: {r_benign.stdout!r}"

    # 2. Raw xcodebuild -> denied with xclane suggestion
    r_raw = invoke({
        "hookEventName": "PreToolUse", "cwd": str(wt1),
        "toolCall": {"id": "t2", "name": "run_command", "args": {"CommandLine": "xcodebuild -scheme App build"}},
    })
    d_raw = json.loads(r_raw.stdout)
    if d_raw.get("decision") != "deny" or "xclane xcodebuild" not in d_raw.get("reason", ""):
        return False, f"Raw xcodebuild not denied cleanly: {r_raw.stdout}"

    # 3. Path/substring bypass attempt ("cd /tmp/xclane && xcodebuild build") -> MUST still deny
    r_bypass = invoke({
        "hookEventName": "PreToolUse", "cwd": str(wt1),
        "toolCall": {"id": "t3", "name": "run_command", "args": {"CommandLine": "cd /tmp/xclane && xcodebuild build"}},
    })
    d_bypass = json.loads(r_bypass.stdout)
    if d_bypass.get("decision") != "deny":
        return False, f"Substring bypass succeeded unexpectedly: {r_bypass.stdout!r}"

    # 4. Already wrapped xclane xcodebuild -> 0 bytes stdout
    r_wrapped = invoke({
        "hookEventName": "PreToolUse", "cwd": str(wt1),
        "toolCall": {"id": "t4", "name": "run_command", "args": {"CommandLine": "xclane xcodebuild -scheme App build"}},
    })
    if r_wrapped.returncode != 0 or r_wrapped.stdout != "":
        return False, f"Wrapped xclane xcodebuild was blocked: {r_wrapped.stdout!r}"

    # 4b. Chained bypass (`xclane xcodebuild ... && xcodebuild ...`) -> MUST still deny
    r_chained = invoke({
        "hookEventName": "PreToolUse", "cwd": str(wt1),
        "toolCall": {"id": "t4b", "name": "run_command", "args": {"CommandLine": "xclane xcodebuild -scheme Foo build && xcodebuild -scheme Bar build"}},
    })
    if r_chained.returncode != 0 or not r_chained.stdout.strip() or json.loads(r_chained.stdout).get("decision") != "deny":
        return False, f"Chained raw xcodebuild bypass was not denied: {r_chained.stdout!r}"

    # 5. Xcode MCP BuildProject PreToolUse + PostToolUse toggles gui-lock safely
    r_pre_mcp = invoke({
        "hookEventName": "PreToolUse", "cwd": str(wt1),
        "toolCall": {"id": "mcp-call-1", "name": "call_mcp_tool", "args": {"ServerName": "xcode", "ToolName": "BuildProject"}},
    })
    if r_pre_mcp.stdout != "":
        return False, f"PreToolUse MCP emitted non-empty stdout: {r_pre_mcp.stdout!r}"
    st_busy = json.loads(run([xclane_bin, "gui-lock", "status", "--json"], env=env).stdout)["data"]["busy"]
    if not st_busy:
        return False, "Hook did not acquire gui-lock on BuildProject PreToolUse"

    r_post_mcp = invoke({
        "hookEventName": "PostToolUse", "cwd": str(wt1),
        "toolCall": {"id": "mcp-call-1", "name": "call_mcp_tool", "args": {"ServerName": "xcode", "ToolName": "BuildProject"}},
    })
    if r_post_mcp.stdout.strip() != "{}":
        return False, f"PostToolUse expected '{{}}', got {r_post_mcp.stdout!r}"
    st_idle = not json.loads(run([xclane_bin, "gui-lock", "status", "--json"], env=env).stdout)["data"]["busy"]
    if not st_idle:
        return False, "Hook did not release gui-lock on BuildProject PostToolUse"

    # 6. Malicious toolCall.id traversal ignored safely
    sentinel = Path(env["XCLANE_HOME"]) / "escape.json"
    invoke({
        "hookEventName": "PreToolUse", "cwd": str(wt1),
        "toolCall": {"id": "../escape", "name": "call_mcp_tool", "args": {"ServerName": "xcode", "ToolName": "BuildProject"}},
    })
    if sentinel.exists():
        return False, "Hook allowed path traversal via toolCall.id"

    # 7. Claude Code / Codex PreToolUse Bash raw xcodebuild -> hookSpecificOutput deny; wrapped/benign -> 0 bytes
    r_claude_deny = invoke({
        "hook_event_name": "PreToolUse", "cwd": str(wt1), "tool_use_id": "tu-1",
        "tool_name": "Bash", "tool_input": {"command": "xcodebuild -scheme App build"},
    })
    d_claude = json.loads(r_claude_deny.stdout)
    hso = d_claude.get("hookSpecificOutput") or {}
    if hso.get("permissionDecision") != "deny" or "xclane xcodebuild" not in hso.get("permissionDecisionReason", ""):
        return False, f"Claude Bash xcodebuild not denied cleanly: {r_claude_deny.stdout!r}"

    r_codex_allow = invoke({
        "hook_event_name": "PreToolUse", "cwd": str(wt1), "call_id": "cx-1",
        "tool_name": "exec_command", "tool_input": {"cmd": "xclane xcodebuild -scheme App build"},
    })
    if r_codex_allow.returncode != 0 or r_codex_allow.stdout != "":
        return False, f"Wrapped Codex exec_command blocked unexpectedly: {r_codex_allow.stdout!r}"

    # 8. Claude Code / Codex MCP mcp__xcode__BuildProject toggles gui-lock safely with 0-byte pass-through
    r_cpre = invoke({
        "hook_event_name": "PreToolUse", "cwd": str(wt1), "tool_use_id": "mcp-c1",
        "tool_name": "mcp__xcode__BuildProject", "tool_input": {},
    })
    if r_cpre.stdout != "":
        return False, f"Claude PreToolUse MCP emitted unexpected stdout: {r_cpre.stdout!r}"
    if not json.loads(run([xclane_bin, "gui-lock", "status", "--json"], env=env).stdout)["data"]["busy"]:
        return False, "Hook did not acquire gui-lock on mcp__xcode__BuildProject"
    r_cpost = invoke({
        "hook_event_name": "PostToolUse", "cwd": str(wt1), "tool_use_id": "mcp-c1",
        "tool_name": "mcp__xcode__BuildProject", "tool_input": {},
    })
    if r_cpost.stdout != "":
        return False, f"Claude PostToolUse emitted unexpected stdout: {r_cpost.stdout!r}"
    if json.loads(run([xclane_bin, "gui-lock", "status", "--json"], env=env).stdout)["data"]["busy"]:
        return False, "Hook did not release gui-lock on mcp__xcode__BuildProject PostToolUse"

    # 9. Shell-aware tokenization: allow quoted text & read-only xcodebuild flags, deny env/compound raw xcodebuild with accurate suggestion, allow opt-out
    for allowed_cmd in (
        "pgrep -fl 'xclane xcodebuild|xcodebuild .*App.xcworkspace' | grep -v pgrep",
        "sysctl -n hw.ncpu; xcodebuild -version | head -2",
        'echo "xcodebuild"',
        "xcodebuild -list -scheme App",
        "xcodebuild -showBuildSettings -scheme App",
        "xcodebuild -showdestinations -scheme App",
        "xcodebuild -showsdks",
    ):
        r_ok = invoke({
            "hook_event_name": "PreToolUse", "cwd": str(wt1), "tool_use_id": "tu-allow",
            "tool_name": "Bash", "tool_input": {"command": allowed_cmd},
        })
        if r_ok.returncode != 0 or r_ok.stdout != "":
            return False, f"Command should have been allowed ({allowed_cmd}): {r_ok.stdout!r}"

    for raw_cmd, expected_sugg in (
        ("cd x && xcodebuild build", "cd x && xclane xcodebuild build"),
        ("env FOO=1 xcodebuild test", "env FOO=1 xclane xcodebuild test"),
        ("xcrun xcodebuild -scheme App build", "xclane xcodebuild -scheme App build"),
    ):
        r_blk = invoke({
            "hook_event_name": "PreToolUse", "cwd": str(wt1), "tool_use_id": "tu-deny",
            "tool_name": "Bash", "tool_input": {"command": raw_cmd},
        })
        d_blk = json.loads(r_blk.stdout).get("hookSpecificOutput") or {}
        if d_blk.get("permissionDecision") != "deny" or expected_sugg not in d_blk.get("permissionDecisionReason", ""):
            return False, f"Command ({raw_cmd}) missing expected suggestion ({expected_sugg}): {r_blk.stdout!r}"

    r_optout = invoke({
        "hook_event_name": "PreToolUse", "cwd": str(wt1), "tool_use_id": "tu-optout",
        "tool_name": "Bash", "tool_input": {"command": "XCLANE_ALLOW_RAW_XCODEBUILD=1 xcodebuild -scheme App build"},
    })
    if r_optout.returncode != 0 or r_optout.stdout != "":
        return False, f"Opt-out env var did not allow raw xcodebuild: {r_optout.stdout!r}"
    optout_log = Path(env["XCLANE_HOME"]) / "raw-xcodebuild-optout.log"
    if not optout_log.is_file():
        return False, "Opt-out log raw-xcodebuild-optout.log was not created"

    return True, "All 9 Antigravity, Claude Code & Codex hook checks (incl. shell tokenization & opt-out) passed"


def eval_multi_client_install(xclane_bin: str, hook_path: Path, sandbox: Path) -> tuple[bool, str]:
    fake_home = sandbox / "fake-home"
    claude_dir = fake_home / ".claude"
    codex_dir = fake_home / ".codex"
    claude_dir.mkdir(parents=True)
    codex_dir.mkdir(parents=True)

    # Seed pre-existing user settings to verify non-destructive merging
    (claude_dir / "settings.json").write_text(json.dumps({
        "theme": "dark",
        "hooks": {"SessionStart": [{"matcher": "*", "hooks": [{"type": "command", "command": "echo keep-me"}]}]},
    }))
    (fake_home / ".claude.json").write_text(json.dumps({
        "numStartups": 5,
        "mcpServers": {"other": {"command": "/usr/bin/other", "args": []}},
    }))
    (codex_dir / "config.toml").write_text('model = "gpt-5"\n\n[mcp_servers.other]\ncommand = "/usr/bin/other"\nargs = []\n')
    (codex_dir / "hooks.json").write_text(json.dumps({
        "hooks": {"PreToolUse": [{"matcher": "Write", "hooks": [{"type": "command", "command": "echo keep-codex"}]}]},
    }))

    env = make_sandbox_env(sandbox)
    env["HOME"] = str(fake_home)
    source_dir = hook_path.parent.parent

    # Run install twice to verify idempotency and PATH invocation (bare `xclane`)
    bin_dir = fake_home / ".local" / "bin"
    bin_dir.mkdir(parents=True)
    shutil.copy2(xclane_bin, bin_dir / "xclane")
    os.chmod(bin_dir / "xclane", 0o755)
    env["PATH"] = f"{bin_dir}:{env.get('PATH', '')}"

    for idx in range(2):
        cmd_exe = "xclane" if idx == 0 else str(bin_dir / "xclane")
        res = run(
            [cmd_exe, "plugin", "install", "--client", "all", "--skip-binary", "--source-dir", str(source_dir), "--json"],
            env=env,
        )
        if res.returncode != 0:
            return False, f"plugin install --client all failed ({cmd_exe}): {res.stderr}\n{res.stdout}"

    # Verify Antigravity, Claude Code, and Codex files exist
    expected_files = [
        fake_home / ".gemini/config/plugins/xclane/mcp_config.json",
        claude_dir / "skills/xclane/SKILL.md",
        claude_dir / "hooks/xclane-hook.sh",
        codex_dir / "skills/xclane/SKILL.md",
        codex_dir / "hooks/xclane-hook.sh",
    ]
    for p in expected_files:
        if not p.is_file():
            return False, f"Missing installed client file: {p}"

    # Verify Claude JSON preserved existing keys & added exactly 1 xclane entry cleanly
    c_settings = json.loads((claude_dir / "settings.json").read_text())
    if c_settings.get("theme") != "dark" or not c_settings["hooks"].get("SessionStart"):
        return False, f"Claude settings.json clobbered existing settings: {c_settings}"
    if len(c_settings["hooks"]["PreToolUse"]) != 2:
        return False, f"Expected idempotent 2 PreToolUse matchers in Claude settings.json, got {c_settings['hooks']['PreToolUse']}"

    c_json = json.loads((fake_home / ".claude.json").read_text())
    if c_json.get("numStartups") != 5 or "other" not in c_json.get("mcpServers", {}) or "xclane" not in c_json.get("mcpServers", {}):
        return False, f".claude.json did not preserve existing servers + xclane: {c_json}"

    # Verify Codex config.toml + hooks.json preserved existing entries without duplicating
    toml_text = (codex_dir / "config.toml").read_text()
    if toml_text.count("[mcp_servers.xclane]") != 1 or "[mcp_servers.other]" not in toml_text or 'model = "gpt-5"' not in toml_text:
        return False, f"Codex config.toml corrupted or duplicated:\n{toml_text}"
    cx_hooks = json.loads((codex_dir / "hooks.json").read_text())
    if len(cx_hooks["hooks"]["PreToolUse"]) != 3:
        return False, f"Expected keep-codex + 2 xclane PreToolUse hooks in Codex hooks.json, got {cx_hooks}"

    # Verify uninstall removes all client integrations and bin cleanly without clobbering existing config
    backup_settings = (claude_dir / "settings.json").read_text()
    malformed = "{ invalid json trailing"
    (claude_dir / "settings.json").write_text(malformed)
    bad_res = run(
        ["xclane", "plugin", "install", "--client", "claude", "--skip-binary", "--source-dir", str(source_dir), "--json"],
        env=env,
    )
    if bad_res.returncode == 0 or (claude_dir / "settings.json").read_text() != malformed:
        return False, f"Malformed settings.json was overwritten or did not fail: rc={bad_res.returncode}"
    (claude_dir / "settings.json").write_text(backup_settings)

    uninst_res = run(
        [str(bin_dir / "xclane"), "plugin", "uninstall", "--client", "all", "--remove-binary", "--json"],
        env=env,
    )
    if uninst_res.returncode != 0:
        return False, f"plugin uninstall --client all failed: {uninst_res.stderr}\n{uninst_res.stdout}"
    uninst_data = json.loads(uninst_res.stdout).get("data", {})
    if uninst_data.get("removedBinaryPath") != str(bin_dir / "xclane"):
        return False, f"Expected removedBinaryPath={bin_dir / 'xclane'}, got {uninst_data}"
    if (bin_dir / "xclane").exists():
        return False, "Expected binary to be removed by --remove-binary"
    for removed_path in [
        fake_home / ".gemini/config/plugins/xclane",
        claude_dir / "skills/xclane/SKILL.md",
        claude_dir / "hooks/xclane-hook.sh",
        codex_dir / "skills/xclane/SKILL.md",
        codex_dir / "hooks/xclane-hook.sh",
    ]:
        if removed_path.exists():
            return False, f"Expected uninstall to remove {removed_path}"

    c_settings_after = json.loads((claude_dir / "settings.json").read_text())
    if c_settings_after.get("theme") != "dark" or not c_settings_after.get("hooks", {}).get("SessionStart"):
        return False, f"Uninstall clobbered Claude settings.json: {c_settings_after}"
    if "PreToolUse" in c_settings_after["hooks"] or "PostToolUse" in c_settings_after["hooks"]:
        return False, f"Uninstall left xclane hooks in Claude settings.json: {c_settings_after}"
    c_json_after = json.loads((fake_home / ".claude.json").read_text())
    if c_json_after.get("numStartups") != 5 or "other" not in c_json_after.get("mcpServers", {}) or "xclane" in c_json_after.get("mcpServers", {}):
        return False, f"Uninstall corrupted .claude.json: {c_json_after}"
    toml_after = (codex_dir / "config.toml").read_text()
    if "[mcp_servers.xclane]" in toml_after or "[mcp_servers.other]" not in toml_after or 'model = "gpt-5"' not in toml_after:
        return False, f"Uninstall corrupted Codex config.toml:\n{toml_after}"
    cx_hooks_after = json.loads((codex_dir / "hooks.json").read_text())
    if len(cx_hooks_after["hooks"]["PreToolUse"]) != 1 or "PostToolUse" in cx_hooks_after["hooks"]:
        return False, f"Uninstall corrupted Codex hooks.json: {cx_hooks_after}"

    # Verify uninstall is idempotent
    idem_res = run([xclane_bin, "plugin", "uninstall", "--client", "all", "--json"], env=env)
    if idem_res.returncode != 0 or json.loads(idem_res.stdout).get("data", {}).get("removedDestinations") != {}:
        return False, f"Second uninstall was not cleanly idempotent: {idem_res.stdout}"

    # Verify embedded plugin assets match plugin/ byte-for-byte
    repo_root = source_dir.parent
    sync_script = repo_root / "scripts" / "sync-embedded-plugin.py"
    if sync_script.is_file():
        sync_res = run(
            [
                sys.executable,
                str(sync_script),
                "--check",
                "--plugin-dir",
                str(source_dir),
                "--output",
                str(repo_root / "Sources" / "xclane" / "EmbeddedPluginAssets.swift"),
            ],
            cwd=str(repo_root),
            env=env,
        )
        if sync_res.returncode != 0:
            return False, f"Embedded plugin sync check failed: {sync_res.stderr}\n{sync_res.stdout}"

    # Verify standalone binary installs from embedded assets with no plugin/ directory nearby
    with tempfile.TemporaryDirectory(prefix="xclane-standalone-") as iso_tmp:
        iso_dir = Path(iso_tmp)
        iso_bin_dir = iso_dir / "bin"
        iso_bin_dir.mkdir(parents=True)
        iso_bin = iso_bin_dir / "xclane"
        shutil.copy2(xclane_bin, iso_bin)
        os.chmod(iso_bin, 0o755)
        iso_home = iso_dir / "home"
        iso_home.mkdir()
        iso_env = make_sandbox_env(iso_dir / "sandbox")
        iso_env["HOME"] = str(iso_home)
        iso_env["PATH"] = f"{iso_bin_dir}:{os.environ.get('PATH', '')}"

        standalone_res = run(
            [str(iso_bin), "plugin", "install", "--client", "all", "--skip-binary", "--json"],
            cwd=str(iso_dir),
            env=iso_env,
        )
        if standalone_res.returncode != 0:
            return False, f"Standalone embedded plugin install failed: {standalone_res.stderr}\n{standalone_res.stdout}"
        standalone_payload = json.loads(standalone_res.stdout)
        if standalone_payload.get("data", {}).get("pluginSource") != "embedded":
            return False, f"Expected embedded pluginSource for standalone binary, got {standalone_payload}"

        standalone_files = [
            iso_home / ".gemini/config/plugins/xclane/mcp_config.json",
            iso_home / ".claude/skills/xclane/SKILL.md",
            iso_home / ".claude/hooks/xclane-hook.sh",
            iso_home / ".codex/skills/xclane/SKILL.md",
            iso_home / ".codex/hooks/xclane-hook.sh",
        ]
        for p in standalone_files:
            if not p.is_file():
                return False, f"Missing standalone embedded client file: {p}"
        for hook_file in (
            iso_home / ".gemini/config/plugins/xclane/hooks/xclane-hook.sh",
            iso_home / ".claude/hooks/xclane-hook.sh",
            iso_home / ".codex/hooks/xclane-hook.sh",
        ):
            if not os.access(hook_file, os.X_OK):
                return False, f"Standalone hook is not executable: {hook_file}"

    return True, "Antigravity, Claude Code, Codex, and standalone embedded plugin install verified idempotently"


def eval_security_invariants(xclane_bin: str, sandbox: Path) -> tuple[bool, str]:
    env = make_sandbox_env(sandbox)
    _, wt1, _ = init_multi_worktree_repo(sandbox, file_count=3)

    # Traversal rejection on CLI
    for args in (
        ["gui-lock", "acquire", "--id", "../escape"],
        ["gui-lock", "release", "--id", "../escape"],
        ["sim", "release", "../escape"],
    ):
        res = run([xclane_bin] + args, env=env)
        if res.returncode == 0:
            return False, f"Traversal command succeeded unexpectedly: {args}"

    # No plaintext secrets stored in .last-env.json (recorded during xclane xcodebuild)
    secret = "eval-top-secret-credential-4242"
    secret_env = dict(env)
    secret_env["AWS_SECRET_ACCESS_KEY"] = secret
    run([xclane_bin, "xcodebuild", "--from", str(wt1), "--no-yield", "--", "-list"], env=secret_env)

    last_env = Path(env["XCLANE_HOME"]) / ".last-env.json"
    if not last_env.exists():
        return False, ".last-env.json not created"
    text = last_env.read_text()
    if secret in text:
        return False, "Plaintext secret found inside .last-env.json!"
    mode = stat.S_IMODE(last_env.stat().st_mode)
    if mode != 0o600:
        return False, f"Expected .last-env.json mode 0600, got {oct(mode)}"

    doc = run([xclane_bin, "doctor", "--env", "--json", "--from", str(wt1)], env=secret_env)
    if doc.returncode != 0 or not json.loads(doc.stdout)["ok"]:
        return False, f"doctor --env failed with secret env: {doc.stdout}"

    return True, "Traversal rejected, .last-env.json hashed with mode 0600, doctor --env clean"


def main():
    parser = argparse.ArgumentParser(description="Run end-to-end evals for xclane.")
    repo_root = Path(__file__).resolve().parent.parent
    parser.add_argument("--bin", default=str(Path.home() / ".local" / "bin" / "xclane"))
    parser.add_argument("--hook", default=str(repo_root / "plugin" / "hooks" / "xclane-hook.sh"))
    parser.add_argument("--json", action="store_true")
    args = parser.parse_args()

    xclane_bin = str(Path(args.bin).resolve())
    hook_path = Path(args.hook).resolve()
    if not Path(xclane_bin).is_file():
        sys.stderr.write(f"Binary not found: {xclane_bin}\n")
        return 2

    suites = [
        ("cli_surface", lambda sb: eval_cli_surface(xclane_bin, sb)),
        ("worktree_mirror_and_mtime", lambda sb: eval_worktree_mirror_and_mtime(xclane_bin, sb)),
        ("parallel_slots_and_permit_cap", lambda sb: eval_parallel_slots_and_permit_cap(xclane_bin, sb)),
        ("mcp_concurrency_cancel_and_jobs", lambda sb: eval_mcp_concurrency_cancel_and_jobs(xclane_bin, sb)),
        ("hook_contract_and_bypass_resistance", lambda sb: eval_hook_contract(xclane_bin, hook_path, sb)),
        ("multi_client_install", lambda sb: eval_multi_client_install(xclane_bin, hook_path, sb)),
        ("security_invariants", lambda sb: eval_security_invariants(xclane_bin, sb)),
    ]

    results = []
    all_ok = True
    for name, fn in suites:
        t0 = time.monotonic()
        with tempfile.TemporaryDirectory(prefix=f"xclane-eval-{name}-") as tmp:
            try:
                ok, detail = fn(Path(tmp))
            except Exception as exc:
                ok, detail = False, f"Exception: {exc}"
        elapsed = round(time.monotonic() - t0, 2)
        results.append({"eval": name, "passed": ok, "elapsedSeconds": elapsed, "detail": detail})
        if not ok:
            all_ok = False

    if args.json:
        print(json.dumps({"passed": all_ok, "results": results}, indent=2))
    else:
        for r in results:
            tag = "PASS" if r["passed"] else "FAIL"
            print(f"[{tag}] {r['eval']} ({r['elapsedSeconds']}s) — {r['detail']}")
        passed_count = sum(1 for r in results if r["passed"])
        print(f"\nEval scorecard: {passed_count}/{len(results)} passed")

    return 0 if all_ok else 1


if __name__ == "__main__":
    sys.exit(main())
