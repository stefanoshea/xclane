#!/usr/bin/env python3
"""Layer 1 & 2 live real-Xcode 27.2, simctl, CAS, dSYM, and fault-injection eval harness for xclane."""

import argparse
import json
import os
import plistlib
import re
import select
import signal
import subprocess
import sys
import tempfile
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from xcode_fixture import (
    cleanup_sandbox_simulators,
    create_workspace_multipackage_repo,
    init_ios_worktree_repo,
    list_all_simulator_udids,
    make_sandbox_env,
    run_cmd,
)


def parse_json_output(res: subprocess.CompletedProcess) -> dict:
    try:
        return json.loads(res.stdout)
    except Exception as exc:
        raise RuntimeError(f"Non-JSON output (exit={res.returncode}): stdout={res.stdout!r}, stderr={res.stderr!r}") from exc


def extract_udid(sim_str: str | None) -> str | None:
    if not sim_str:
        return None
    m = re.search(r"\(([0-9A-Fa-f-]{36})\)", sim_str)
    return m.group(1) if m else None


def du_bytes(path: Path) -> int:
    res = run_cmd(["/usr/bin/du", "-sk", str(path)], timeout=30)
    if res.returncode != 0:
        return 0
    return int(res.stdout.strip().split()[0]) * 1024


def eval_live_incremental_build(xclane_bin: str, sandbox: Path) -> tuple[bool, str]:
    env = make_sandbox_env(sandbox)
    _, wt1, wt2 = init_ios_worktree_repo(sandbox, file_count=20)
    base_args = ["-project", "BenchApp.xcodeproj", "-scheme", "BenchApp", "-destination", "generic/platform=iOS Simulator", "build"]

    # 1. Cold build in wt1
    r1 = run_cmd([xclane_bin, "xcodebuild", "--from", str(wt1), "--no-yield", "--json", "--"] + base_args, env=env, timeout=240)
    j1 = parse_json_output(r1)
    if r1.returncode != 0 or not j1.get("ok"):
        return False, f"Cold wt1 build failed: {j1}"
    d1 = j1["data"]
    if d1["compiledSwiftFiles"] <= 0:
        return False, f"Expected compiledSwiftFiles > 0 on cold build, got {d1}"

    # 2. Repeat warm build in wt1 -> 0 synced, 0 compiled
    r2 = run_cmd([xclane_bin, "xcodebuild", "--from", str(wt1), "--no-yield", "--json", "--"] + base_args, env=env, timeout=180)
    j2 = parse_json_output(r2)
    if r2.returncode != 0 or not j2.get("ok"):
        return False, f"Warm wt1 repeat failed: {j2}"
    d2 = j2["data"]
    if d2["syncedFiles"] != 0 or d2["compiledSwiftFiles"] != 0:
        return False, f"Expected synced=0 & compiled=0 on repeat wt1, got synced={d2['syncedFiles']}, compiled={d2['compiledSwiftFiles']}"

    # 3. Switch to wt2 pinned on Slot 1 (1 leaf file changed) -> incremental recompile
    r3 = run_cmd([xclane_bin, "xcodebuild", "--from", str(wt2), "--slot", "1", "--no-yield", "--json", "--"] + base_args, env=env, timeout=180)
    j3 = parse_json_output(r3)
    if r3.returncode != 0 or not j3.get("ok"):
        return False, f"Cross-wt wt2 incremental build failed: {j3}"
    d3 = j3["data"]
    if d3["syncedFiles"] != 1:
        return False, f"Expected syncedFiles=1 on wt1->wt2 switch, got {d3['syncedFiles']}"
    if d3["compiledSwiftFiles"] > 3:
        return False, f"Expected incremental compiledSwiftFiles <= 3 (Module000 + Registry + BenchApp), got {d3['compiledSwiftFiles']}"

    return True, (
        f"cold={d1['durationSeconds']:.2f}s ({d1['compiledSwiftFiles']} swift files), "
        f"warm={d2['durationSeconds']:.2f}s (0/0), "
        f"cross_wt={d3['durationSeconds']:.2f}s (synced={d3['syncedFiles']}, compiled={d3['compiledSwiftFiles']})"
    )


def eval_live_cross_slot_cas(xclane_bin: str, sandbox: Path) -> tuple[bool, str]:
    env = make_sandbox_env(sandbox)
    _, wt1, _ = init_ios_worktree_repo(sandbox, file_count=20)
    wt_clean = sandbox / "wt-clean"
    run_cmd(["git", "worktree", "add", "--detach", str(wt_clean), "HEAD"], cwd=wt1).check_returncode()
    base_args = [
        "-project", "BenchApp.xcodeproj", "-scheme", "BenchApp",
        "-destination", "generic/platform=iOS Simulator",
        "COMPILATION_CACHE_ENABLE_DIAGNOSTIC_REMARKS=YES",
        "build",
    ]

    # Slot 1 cold build populates shared CAS
    r1 = run_cmd([xclane_bin, "xcodebuild", "--from", str(wt1), "--slot", "1", "--no-yield", "--cache", "--json", "--"] + base_args, env=env, timeout=240)
    j1 = parse_json_output(r1)
    if r1.returncode != 0 or not j1.get("ok"):
        return False, f"Slot 1 cold build failed: {j1}"
    d1 = j1["data"]

    cache_dirs = list((sandbox / "home").glob("**/cache/compilation-cache"))
    if not cache_dirs:
        return False, "No compilation-cache directory created under XCLANE_HOME"
    cas_bytes = du_bytes(cache_dirs[0])
    if cas_bytes <= 0:
        return False, f"compilation-cache directory is empty ({cas_bytes} bytes)"

    # Slot 2 cold build from another clean worktree at the same HEAD verifies SWIFT_OTHER_PREFIX_MAPPINGS cross-slot Swift CAS hits
    r2 = run_cmd([xclane_bin, "xcodebuild", "--from", str(wt_clean), "--slot", "2", "--no-yield", "--cache", "--json", "--"] + base_args, env=env, timeout=240)
    j2 = parse_json_output(r2)
    if r2.returncode != 0 or not j2.get("ok"):
        return False, f"Slot 2 CAS build failed: {j2}"
    d2 = j2["data"]

    log2_path = Path(d2["logPath"])
    log2_text = log2_path.read_text(errors="replace") if log2_path.is_file() else ""
    remark_lines = [
        ln.strip() for ln in log2_text.splitlines()
        if ("cache hit" in ln.lower() or "cas" in ln.lower() or "compilation cache" in ln.lower() or "remark:" in ln.lower())
    ]
    cas_hits = sum(1 for ln in log2_text.splitlines() if "cache hit" in ln.lower())
    cas_misses = sum(1 for ln in log2_text.splitlines() if "cache miss" in ln.lower())

    if cas_hits <= 0:
        sample = "\n".join(remark_lines[:15])
        return False, (
            f"Expected >0 CAS cache hits in Slot 2 build log, got cas_hits={cas_hits}, cas_misses={cas_misses}, "
            f"cas_bytes={cas_bytes}. Log sample ({log2_path}):\n{sample}"
        )

    return True, (
        f"cas_bytes={cas_bytes // 1024}KB; Slot1={d1['durationSeconds']:.2f}s, "
        f"Slot2={d2['durationSeconds']:.2f}s, cas_hits={cas_hits}, cas_misses={cas_misses}"
    )


def eval_live_simctl_parallel_tests_and_explicit_lock(xclane_bin: str, sandbox: Path) -> tuple[bool, str]:
    env = make_sandbox_env(sandbox)
    Path(env["XCLANE_CONFIG"]).write_text(json.dumps({"lanes": 3, "maxConcurrent": 2}) + "\n")
    baseline_udids = list_all_simulator_udids()
    _, wt1, wt2 = init_ios_worktree_repo(sandbox, file_count=8)

    try:
        # 1. Build-only with named simulator -> MUST NOT lease a simulator
        rb = run_cmd(
            [
                xclane_bin, "xcodebuild", "--from", str(wt1), "--no-yield", "--json", "--",
                "-project", "BenchApp.xcodeproj", "-scheme", "BenchApp",
                "-destination", "platform=iOS Simulator,name=iPhone 18 Pro", "build",
            ],
            env=env, timeout=240,
        )
        jb = parse_json_output(rb)
        if rb.returncode != 0 or not jb.get("ok"):
            return False, f"Named simulator build-only failed: {jb}"
        if jb["data"].get("simulator") is not None:
            return False, f"Build-only unexpectedly leased a simulator: {jb['data']['simulator']}"
        if list((sandbox / "home" / "simulators").glob("sim-*.json")):
            return False, "Build-only created managed simulator metadata unexpectedly"

        # 2. Parallel tests from wt1 and wt2 -> distinct slots & distinct managed simulator clones
        test_args = [
            "-project", "BenchApp.xcodeproj", "-scheme", "BenchApp",
            "-destination", "platform=iOS Simulator,name=iPhone 18 Pro", "test",
        ]
        p1 = subprocess.Popen(
            [xclane_bin, "xcodebuild", "--from", str(wt1), "--no-yield", "--json", "--"] + test_args,
            env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
        )
        p2 = subprocess.Popen(
            [xclane_bin, "xcodebuild", "--from", str(wt2), "--no-yield", "--json", "--"] + test_args,
            env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
        )
        out1, err1 = p1.communicate(timeout=360)
        out2, err2 = p2.communicate(timeout=360)

        if p1.returncode != 0 or p2.returncode != 0:
            return False, f"Parallel tests failed: p1={p1.returncode} ({err1}\n{out1[-600:]}), p2={p2.returncode} ({err2}\n{out2[-600:]})"

        j1 = json.loads(out1)
        j2 = json.loads(out2)
        d1, d2 = j1["data"], j2["data"]
        if d1["lane"] == d2["lane"]:
            return False, f"Parallel tests collided on lane {d1['lane']}"
        u1, u2 = extract_udid(d1.get("simulator")), extract_udid(d2.get("simulator"))
        if not u1 or not u2 or u1 == u2:
            return False, f"Expected 2 distinct leased UDIDs, got {d1.get('simulator')} and {d2.get('simulator')}"
        t1, t2 = d1.get("tests") or {}, d2.get("tests") or {}
        if t1.get("passed", 0) < 2 or t1.get("failed", 0) != 0 or t2.get("passed", 0) < 2 or t2.get("failed", 0) != 0:
            return False, f"Unexpected parsed test counts: t1={t1}, t2={t2}"

        # 3. Parallel tests targeting the SAME explicit UDID (u1) -> serialized cleanly by leaseExplicit
        explicit_args = [
            "-project", "BenchApp.xcodeproj", "-scheme", "BenchApp",
            "-destination", f"platform=iOS Simulator,id={u1}", "test",
        ]
        q1 = subprocess.Popen(
            [xclane_bin, "xcodebuild", "--from", str(wt1), "--no-yield", "--json", "--"] + explicit_args,
            env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
        )
        q2 = subprocess.Popen(
            [xclane_bin, "xcodebuild", "--from", str(wt2), "--no-yield", "--json", "--"] + explicit_args,
            env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
        )
        eout1, eerr1 = q1.communicate(timeout=360)
        eout2, eerr2 = q2.communicate(timeout=360)
        if q1.returncode != 0 or q2.returncode != 0:
            return False, f"Explicit UDID serialized test failed: q1={q1.returncode} ({eerr1}), q2={q2.returncode} ({eerr2})"

        st = parse_json_output(run_cmd([xclane_bin, "status", "--json", "--from", str(wt1)], env=env))["data"]
        if st["activePermits"] or any(s.get("busy") for s in st.get("simulators", [])):
            return False, f"Leaked permit or busy simulator lock: {st}"

        return True, (
            f"build_no_lease=ok; parallel lanes=({d1['lane']},{d2['lane']}), "
            f"sims=({u1[:8]},{u2[:8]}), tests=({t1['passed']}p/{t2['passed']}p); "
            f"explicit_udid_serialized=ok"
        )
    finally:
        cleanup_sandbox_simulators(Path(env["XCLANE_HOME"]), baseline_udids)


def eval_live_product_handout_and_dsym(xclane_bin: str, sandbox: Path) -> tuple[bool, str]:
    env = make_sandbox_env(sandbox)
    _, wt1, _ = init_ios_worktree_repo(sandbox, file_count=5)
    out_dir = sandbox / "handed-out"

    r = run_cmd(
        [
            xclane_bin, "xcodebuild", "--from", str(wt1), "--products-to", str(out_dir),
            "--no-yield", "--json", "--",
            "-project", "BenchApp.xcodeproj", "-scheme", "BenchApp",
            "-destination", "generic/platform=iOS Simulator", "build",
        ],
        env=env, timeout=240,
    )
    j = parse_json_output(r)
    if r.returncode != 0 or not j.get("ok"):
        return False, f"Product handout build failed: {j}"

    marker = out_dir / ".xclane-products"
    apps = list(out_dir.glob("**/BenchApp.app"))
    dsyms = list(out_dir.glob("**/BenchApp.dSYM"))
    if not marker.is_file() or not apps or not dsyms:
        return False, f"Missing handout artifacts: marker={marker.exists()}, apps={apps}, dsyms={dsyms}"

    app_bin = apps[0] / "BenchApp"
    u_app = run_cmd(["xcrun", "dwarfdump", "--uuid", str(app_bin)]).stdout.strip()
    u_dsym = run_cmd(["xcrun", "dwarfdump", "--uuid", str(dsyms[0])]).stdout.strip()
    app_uuids = re.findall(r"UUID:\s+([0-9A-Fa-f-]+)", u_app)
    dsym_uuids = re.findall(r"UUID:\s+([0-9A-Fa-f-]+)", u_dsym)
    if not app_uuids or set(app_uuids) != set(dsym_uuids):
        return False, f"UUID mismatch between app ({app_uuids}) and dSYM ({dsym_uuids})"

    resources_plist = dsyms[0] / "Contents" / "Resources" / f"{app_uuids[0]}.plist"
    if not resources_plist.is_file():
        return False, f"Expected LLDB remapping plist at {resources_plist}"

    plist_data = plistlib.loads(resources_plist.read_bytes())
    remapping = plist_data.get("DBGSourcePathRemapping", {})
    if not remapping:
        return False, f"Empty DBGSourcePathRemapping in {resources_plist}"

    # Inspect DWARF comp_dir / line table strings for prefix-mapped paths (e.g. /^src)
    dwarf_info = run_cmd(["xcrun", "dwarfdump", "--debug-info", str(dsyms[0])], timeout=60).stdout
    has_prefix_mapped_src = "/^src" in dwarf_info
    if has_prefix_mapped_src and "/^src" not in remapping:
        return False, (
            f"DWARF contains prefix-mapped '/^src' paths (from SWIFT_ENABLE_PROJECT_PREFIX_MAPPING), "
            f"but DBGSourcePathRemapping lacks '/^src': {remapping}"
        )

    # Also verify storage sizes accuracy while we have a populated repo
    st = parse_json_output(run_cmd([xclane_bin, "status", "--sizes", "--json", "--from", str(wt1)], env=env))["data"]
    storage = st.get("storage") or {}
    slots_dirs = list((sandbox / "home").glob("**/slots"))
    cache_dirs = list((sandbox / "home").glob("**/cache"))
    du_slots = du_bytes(slots_dirs[0]) if slots_dirs else 0
    du_cache = du_bytes(cache_dirs[0]) if cache_dirs else 0
    reported_slots = storage.get("lanesPhysicalBytes", 0)
    reported_cache = storage.get("cachePhysicalBytes", 0)
    if reported_slots <= 0 or reported_cache <= 0:
        return False, f"Expected >0 storage sizes, got {storage}"
    if abs(reported_slots - du_slots) > max(du_slots * 0.20, 2 * 1024 * 1024):
        return False, f"lanesPhysicalBytes={reported_slots} diverged from du={du_slots}"
    if abs(reported_cache - du_cache) > max(du_cache * 0.20, 2 * 1024 * 1024):
        return False, f"cachePhysicalBytes={reported_cache} diverged from du={du_cache}"

    return True, (
        f"UUID={app_uuids[0][:8]} matched; prefix_mapped_dwarf={has_prefix_mapped_src}; "
        f"remap_keys={sorted(remapping.keys())}; "
        f"lanes={reported_slots // (1024*1024)}MB(du={du_slots // (1024*1024)}MB), "
        f"cache={reported_cache // 1024}KB(du={du_cache // 1024}KB)"
    )


def eval_chaos_sigkill_recovery(xclane_bin: str, sandbox: Path) -> tuple[bool, str]:
    env = make_sandbox_env(sandbox)
    _, wt1, _ = init_ios_worktree_repo(sandbox, file_count=3)

    proc = subprocess.Popen(
        [xclane_bin, "run", "--from", str(wt1), "--no-yield", "--", "/bin/sleep", "20"],
        env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
    )
    held = False
    deadline = time.monotonic() + 10.0
    while time.monotonic() < deadline:
        st = parse_json_output(run_cmd([xclane_bin, "status", "--json", "--from", str(wt1)], env=env))["data"]
        if len(st["activePermits"]) == 1 and any(s["busy"] for s in st["lanes"]):
            held = True
            break
        time.sleep(0.15)
    if not held:
        proc.kill()
        proc.wait(timeout=5)
        return False, "Process never held permit/lane before SIGKILL"

    os.kill(proc.pid, signal.SIGKILL)
    proc.wait(timeout=5)

    # Immediately verify kernel flock released on SIGKILL with zero cleanup grace period
    st_after = parse_json_output(run_cmd([xclane_bin, "status", "--json", "--from", str(wt1)], env=env))["data"]
    if st_after["activePermits"] or any(s["busy"] for s in st_after["lanes"]):
        return False, f"Locks remained after SIGKILL: {st_after}"

    follow_up = run_cmd([xclane_bin, "run", "--from", str(wt1), "--no-yield", "--json", "--", "/usr/bin/true"], env=env, timeout=20)
    if follow_up.returncode != 0:
        return False, f"Follow-up run after SIGKILL failed: {follow_up.stderr}"

    return True, "Kernel flock locks vanished immediately on SIGKILL and follow-up run succeeded"


def eval_chaos_mcp_eof_cleanup(xclane_bin: str, sandbox: Path) -> tuple[bool, str]:
    env = make_sandbox_env(sandbox)
    _, wt1, _ = init_ios_worktree_repo(sandbox, file_count=3)

    proc = subprocess.Popen(
        [xclane_bin, "mcp"],
        cwd=str(wt1), env=env,
        stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
        text=True, bufsize=1,
    )
    try:
        proc.stdin.write(json.dumps({"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": "2025-03-26"}}) + "\n")
        proc.stdin.flush()
        r, _, _ = select.select([proc.stdout], [], [], 5.0)
        if not r or not proc.stdout.readline():
            return False, "MCP failed initialize"
        proc.stdin.write(json.dumps({"jsonrpc": "2.0", "method": "notifications/initialized"}) + "\n")
        proc.stdin.write(json.dumps({
            "jsonrpc": "2.0", "id": 2, "method": "tools/call",
            "params": {"name": "xclane_run", "arguments": {"cwd": str(wt1), "command": ["/bin/sleep", "30"], "noYield": True}},
        }) + "\n")
        proc.stdin.flush()

        held = False
        for _ in range(40):
            st = parse_json_output(run_cmd([xclane_bin, "status", "--json", "--from", str(wt1)], env=env))["data"]
            if len(st["activePermits"]) == 1:
                held = True
                break
            time.sleep(0.15)
        if not held:
            return False, "MCP xclane_run never acquired permit"

        # Abruptly close stdin (simulating client crash)
        proc.stdin.close()
        proc.wait(timeout=6.0)
    finally:
        if proc.poll() is None:
            proc.kill()
            proc.wait(timeout=5)

    st_after = parse_json_output(run_cmd([xclane_bin, "status", "--json", "--from", str(wt1)], env=env))["data"]
    if st_after["activePermits"] or any(s["busy"] for s in st_after["lanes"]):
        return False, f"Locks leaked after MCP stdin EOF: {st_after}"

    return True, "MCP EOF cancelled active child run cleanly and released all locks"


def eval_chaos_live_edit_writeback_safety(xclane_bin: str, sandbox: Path) -> tuple[bool, str]:
    env = make_sandbox_env(sandbox)
    _, wt1, _ = init_ios_worktree_repo(sandbox, file_count=3)
    target = wt1 / "BenchApp" / "Module001.swift"

    # Prime slot once
    run_cmd([xclane_bin, "run", "--from", str(wt1), "--no-yield", "--", "/usr/bin/true"], env=env, timeout=20).check_returncode()

    proc = subprocess.Popen(
        [
            xclane_bin, "run", "--from", str(wt1), "--no-yield", "--json", "--",
            "/bin/sh", "-c", "sleep 1.0 && echo '// from-slot' >> BenchApp/Module001.swift",
        ],
        env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
    )
    time.sleep(0.35)
    target.write_text("// from-human-live-edit\n")
    out, err = proc.communicate(timeout=20)
    if proc.returncode != 0:
        return False, f"Slot run failed: {err}"
    if target.read_text() != "// from-human-live-edit\n":
        return False, f"Write-back clobbered concurrent worktree edit! Got: {target.read_text()!r}"

    return True, "Concurrent worktree edit was preserved during slot write-back"


def eval_chaos_gui_yield_gate(xclane_bin: str, sandbox: Path) -> tuple[bool, str]:
    env = make_sandbox_env(sandbox)
    _, wt1, _ = init_ios_worktree_repo(sandbox, file_count=2)

    acq = run_cmd([xclane_bin, "gui-lock", "acquire", "--id", "eval-gui", "--ttl", "15"], env=env)
    if acq.returncode != 0:
        return False, f"gui-lock acquire failed: {acq.stderr}"

    try:
        t0 = time.monotonic()
        proc = subprocess.Popen(
            [xclane_bin, "run", "--from", str(wt1), "--wait", "15", "--json", "--", "/usr/bin/true"],
            env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
        )
        time.sleep(1.5)
        if proc.poll() is not None:
            out, err = proc.communicate()
            return False, f"xclane run did NOT yield to active gui-lock! Exited {proc.returncode}: {out} {err}"

        rel = run_cmd([xclane_bin, "gui-lock", "release", "--id", "eval-gui"], env=env)
        if rel.returncode != 0:
            proc.kill()
            return False, f"gui-lock release failed: {rel.stderr}"

        out, err = proc.communicate(timeout=15)
        elapsed = time.monotonic() - t0
        if proc.returncode != 0:
            return False, f"xclane run failed after gui-lock release: {err} {out}"

        return True, f"Yielded cleanly while gui-lock active, completed in {elapsed:.2f}s after release"
    finally:
        run_cmd([xclane_bin, "gui-lock", "release", "--id", "eval-gui"], env=env)


def eval_live_xcworkspace_multipackage_spm_and_testplan(xclane_bin: str, sandbox: Path) -> tuple[bool, str]:
    env = make_sandbox_env(sandbox)
    Path(env["XCLANE_CONFIG"]).write_text(json.dumps({"enableCompilationCache": True}) + "\n")
    baseline_udids = list_all_simulator_udids()
    _, wt1, wt2 = create_workspace_multipackage_repo(sandbox, modules_per_pkg=10)
    build_args = [
        "-workspace", "WorkApp.xcworkspace",
        "-scheme", "WorkApp",
        "-destination", "platform=iOS Simulator,name=iPhone 18 Pro",
        "build",
    ]

    try:
        # 1. Cold build on wt1 Slot 1 (resolves remote + 4 local SPM packages)
        r1 = run_cmd([xclane_bin, "xcodebuild", "--from", str(wt1), "--slot", "1", "--no-yield", "--json", "--"] + build_args, env=env, timeout=300)
        j1 = parse_json_output(r1)
        if r1.returncode != 0 or not j1.get("ok"):
            return False, f"Cold workspace wt1 build failed: {j1}"
        d1 = j1["data"]

        sp1_dirs = list((sandbox / "home").glob("**/slots/1/DerivedData/SourcePackages"))
        if not sp1_dirs:
            return False, "Missing slots/1/DerivedData/SourcePackages"
        sp1 = sp1_dirs[0]
        if not (sp1 / "repositories").is_dir() or not (sp1 / "checkouts").is_dir() or not (sp1 / "workspace-state.json").is_file():
            return False, f"Incomplete SourcePackages in slot 1: {list(sp1.iterdir())}"

        # 2. Cross-worktree incremental build (wt2 pinned to Slot 1, 1 file mutated inside Packages/FeatureFeed)
        r2 = run_cmd([xclane_bin, "xcodebuild", "--from", str(wt2), "--slot", "1", "--no-yield", "--json", "--"] + build_args, env=env, timeout=240)
        j2 = parse_json_output(r2)
        if r2.returncode != 0 or not j2.get("ok"):
            return False, f"Cross-wt workspace wt2 build failed: {j2}"
        d2 = j2["data"]
        if d2["syncedFiles"] != 1:
            return False, f"Expected syncedFiles=1 across workspace worktree switch, got {d2['syncedFiles']}"
        if d2["compiledSwiftFiles"] > 5:
            return False, f"Expected incremental package compile <= 5 Swift files, got {d2['compiledSwiftFiles']}"

        # 3. Cold Slot 2 (wt2, --slot 2): verifies full SourcePackages APFS bootstrap, rewritten workspace-state.json, and cross-slot CAS hits
        r3 = run_cmd(
            [xclane_bin, "xcodebuild", "--from", str(wt2), "--slot", "2", "--no-yield", "--json", "--"]
            + build_args
            + ["COMPILATION_CACHE_ENABLE_DIAGNOSTIC_REMARKS=YES"],
            env=env, timeout=300,
        )
        j3 = parse_json_output(r3)
        if r3.returncode != 0 or not j3.get("ok"):
            return False, f"Cold Slot 2 workspace build failed: {j3}"
        d3 = j3["data"]

        sp2_dirs = list((sandbox / "home").glob("**/slots/2/DerivedData/SourcePackages"))
        if not sp2_dirs or not (sp2_dirs[0] / "checkouts").is_dir() or not (sp2_dirs[0] / "workspace-state.json").is_file():
            return False, "Slot 2 SourcePackages bootstrap missing checkouts/workspace-state.json"
        ws2_state = (sp2_dirs[0] / "workspace-state.json").read_text()
        if "/slots/1/src" in ws2_state or "/slots/1/DerivedData" in ws2_state:
            return False, "Slot 2 workspace-state.json still references slot 1 paths!"
        ws2_json = json.loads(ws2_state)
        dep_ids = [d.get("packageRef", {}).get("identity") for d in ws2_json.get("object", {}).get("dependencies", [])]
        if "remote-design-tokens" not in dep_ids:
            return False, f"Slot 2 workspace-state.json missing remote-design-tokens: {dep_ids}"

        log3 = Path(d3["logPath"]).read_text(errors="replace")
        cas_hits = sum(1 for ln in log3.splitlines() if "cache hit" in ln.lower())
        if cas_hits <= 0:
            return False, f"Expected >0 cross-slot CAS hits on Slot 2 workspace build, got {cas_hits}"

        # 4. Run -testPlan WorkSmoke end-to-end on leased simulator clone
        test_args = [
            "-workspace", "WorkApp.xcworkspace",
            "-scheme", "WorkApp",
            "-testPlan", "WorkSmoke",
            "-destination", "platform=iOS Simulator,name=iPhone 18 Pro",
            "test",
        ]
        rt = run_cmd([xclane_bin, "xcodebuild", "--from", str(wt2), "--slot", "1", "--no-yield", "--json", "--"] + test_args, env=env, timeout=360)
        jt = parse_json_output(rt)
        if rt.returncode != 0 or not jt.get("ok"):
            return False, f"Workspace -testPlan test run failed: {jt}"
        tt = jt["data"].get("tests") or {}
        if tt.get("passed", 0) < 2 or tt.get("failed", 0) != 0:
            return False, f"Unexpected workspace test results: {tt}"

        # 5. Confirm zero xcuserdata / ephemeral dirt leaked back to wt1 or wt2 (only swiftpm/Package.resolved if untracked initially)
        for name, wt in (("wt1", wt1), ("wt2", wt2)):
            gs = run_cmd(["git", "status", "--porcelain", "-uall"], cwd=wt).stdout.strip()
            unexpected = [
                ln for ln in gs.splitlines()
                if ln.strip() and not ln.strip().endswith("swiftpm/Package.resolved")
            ]
            if unexpected:
                return False, f"Unexpected dirty git status after workspace build/test in {name}: {unexpected!r}"

        return True, (
            f"cold={d1['durationSeconds']:.2f}s ({d1['compiledSwiftFiles']} swift files), "
            f"cross_wt={d2['durationSeconds']:.2f}s (synced={d2['syncedFiles']}, compiled={d2['compiledSwiftFiles']}), "
            f"slot2_cas={d3['durationSeconds']:.2f}s (hits={cas_hits}), testPlan=WorkSmoke ({tt['passed']} passed)"
        )
    finally:
        cleanup_sandbox_simulators(Path(env["XCLANE_HOME"]), baseline_udids)


def eval_live_gui_idle_no_false_positive(xclane_bin: str, sandbox: Path) -> tuple[bool, str]:
    env = make_sandbox_env(sandbox)
    _, wt1, _ = init_ios_worktree_repo(sandbox, file_count=2)

    # Check live process table first using real DarwinProcessInspector via gui-lock status & yielding run
    gst = parse_json_output(run_cmd([xclane_bin, "gui-lock", "status", "--json"], env=env))["data"]
    if gst.get("busy"):
        return True, f"Skipped (live Xcode build genuinely active on host: {gst.get('reasons')})"

    r = run_cmd([xclane_bin, "run", "--from", str(wt1), "--wait", "4", "--json", "--", "/usr/bin/true"], env=env, timeout=15)
    j = parse_json_output(r)
    if r.returncode != 0 or not j.get("ok"):
        return False, f"Yield-enabled run blocked/failed while Xcode GUI idle: {j}"

    return True, "Live host Xcode.app / Xcode Service.app reported idle and yield gate allowed run immediately"


def eval_live_slots_warm(xclane_bin: str, sandbox: Path) -> tuple[bool, str]:
    env = make_sandbox_env(sandbox)
    _, wt1, wt2 = init_ios_worktree_repo(sandbox, file_count=12)

    # 1. Cold build in Slot 1
    r1 = run_cmd(
        [
            xclane_bin, "xcodebuild", "--from", str(wt1), "--slot", "1", "--no-yield", "--json", "--",
            "-project", "BenchApp.xcodeproj", "-scheme", "BenchApp", "-destination", "generic/platform=iOS Simulator", "build",
        ],
        env=env,
        timeout=240,
    )
    j1 = parse_json_output(r1)
    if r1.returncode != 0 or not j1.get("ok"):
        return False, f"Slot 1 initial build failed: {j1}"

    # 2. Pre-warm Lane 2 automatically replaying lastBuildArgs
    rw = run_cmd([xclane_bin, "lanes", "warm", "--from", str(wt1), "--no-yield", "--json"], env=env, timeout=240)
    jw = parse_json_output(rw)
    if rw.returncode != 0 or not jw.get("ok"):
        return False, f"lanes warm failed: {jw}"
    entries = {e["lane"]: e for e in jw["data"].get("entries", [])}
    if entries.get(2, {}).get("status") != "warmed":
        return False, f"Expected Lane 2 warmed, got entries={entries}"

    # 3. Cross-worktree build pinned to pre-warmed Lane 2 should compile incrementally (0-1 files)
    r2 = run_cmd(
        [
            xclane_bin, "xcodebuild", "--from", str(wt2), "--lane", "2", "--no-yield", "--json", "--",
            "-project", "BenchApp.xcodeproj", "-scheme", "BenchApp", "-destination", "generic/platform=iOS Simulator", "build",
        ],
        env=env,
        timeout=240,
    )
    j2 = parse_json_output(r2)
    if r2.returncode != 0 or not j2.get("ok"):
        return False, f"Pre-warmed Slot 2 follow-up build failed: {j2}"
    d2 = j2["data"]
    if d2["compiledSwiftFiles"] > 2:
        return False, f"Expected incremental compile on pre-warmed Slot 2, compiled {d2['compiledSwiftFiles']}"

    return True, (
        f"slot1={j1['data']['durationSeconds']:.2f}s, "
        f"warm_slot2={entries[2]['durationSeconds']:.2f}s, "
        f"wt2_slot2={d2['durationSeconds']:.2f}s (compiled={d2['compiledSwiftFiles']})"
    )


def eval_live_parallel_test_sharding(xclane_bin: str, sandbox: Path) -> tuple[bool, str]:
    env = make_sandbox_env(sandbox)
    baseline_udids = list_all_simulator_udids()
    _, wt1, _ = init_ios_worktree_repo(sandbox, file_count=4)
    try:
        # Inject 6 sleeping tests across 3 suites (both XCTest and Swift Testing)
        tests_swift = wt1 / "BenchAppTests" / "BenchAppTests.swift"
        tests_swift.write_text(
            """import Foundation
import Testing
import XCTest
@testable import BenchApp

final class ShardXCSuiteA: XCTestCase {
    func testAlpha1() { Thread.sleep(forTimeInterval: 1.5); XCTAssertGreaterThan(BenchRegistry.total, 0) }
    func testAlpha2() { Thread.sleep(forTimeInterval: 1.5); XCTAssertGreaterThan(BenchRegistry.total, 0) }
}

final class ShardXCSuiteB: XCTestCase {
    func testBeta1() { Thread.sleep(forTimeInterval: 1.5); XCTAssertGreaterThan(BenchRegistry.total, 0) }
    func testBeta2() { Thread.sleep(forTimeInterval: 1.5); XCTAssertGreaterThan(BenchRegistry.total, 0) }
}

@Suite struct ShardSwiftSuiteC {
    @Test func gamma1() async throws { try await Task.sleep(for: .milliseconds(1500)); #expect(BenchRegistry.total > 0) }
    @Test func gamma2() async throws { try await Task.sleep(for: .milliseconds(1500)); #expect(BenchRegistry.total > 0) }
}
"""
        )
        run_cmd(["git", "add", "."], cwd=wt1).check_returncode()
        run_cmd(["git", "commit", "-m", "Add multi-suite sharded tests"], cwd=wt1).check_returncode()

        r = run_cmd(
            [
                xclane_bin, "xcodebuild", "--from", str(wt1), "--shards", "2", "--no-yield", "--json", "--",
                "-project", "BenchApp.xcodeproj", "-scheme", "BenchApp", "test",
            ],
            env=env,
            timeout=300,
        )
        j = parse_json_output(r)
        if r.returncode != 0 or not j.get("ok"):
            return False, f"Sharded test run failed: {j}"

        d = j["data"]
        tests = d.get("tests") or {}
        shards = d.get("shards") or []
        if len(shards) != 2:
            return False, f"Expected 2 shards, got {len(shards)}: {shards}"
        if tests.get("passed") != 6 or tests.get("failed") != 0:
            return False, f"Expected 6 passed / 0 failed across XCTest+SwiftTesting, got {tests}"
        sims = {s["simulator"] for s in shards}
        if len(sims) != 2:
            return False, f"Expected 2 distinct simulator UDIDs, got {sims}"

        return True, (
            f"total={d['durationSeconds']:.2f}s, shards=2, sims={len(sims)}, "
            f"passed={tests['passed']}, shardDurations={[round(s['durationSeconds'], 2) for s in shards]}"
        )
    finally:
        cleanup_sandbox_simulators(Path(env["XCLANE_HOME"]), baseline_udids)


def eval_live_v05_optimizations_affected_and_profile(xclane_bin: str, sandbox: Path) -> tuple[bool, str]:
    env = make_sandbox_env(sandbox)
    baseline_udids = list_all_simulator_udids()
    _, wt1, _ = init_ios_worktree_repo(sandbox, file_count=10)

    try:
        # 1. Default build populates shared-sdk caches, disables Index.noindex, and writes build.db + PIFCache
        r1 = run_cmd(
            [
                xclane_bin, "xcodebuild", "--from", str(wt1), "--no-yield", "--json", "--",
                "-project", "BenchApp.xcodeproj", "-scheme", "BenchApp", "test",
            ],
            env=env, timeout=240,
        )
        j1 = parse_json_output(r1)
        if r1.returncode != 0 or not j1.get("ok"):
            return False, f"Initial v0.5 test run failed: {j1}"

        shared_sdk = Path(env["XCLANE_HOME"]) / "shared-sdk"
        if not (shared_sdk / "ModuleCache.noindex").is_dir() or not (shared_sdk / "SDKStatCaches").is_dir():
            return False, f"Expected shared-sdk cache directories under {shared_sdk}"

        # Verify COMPILER_INDEX_STORE_ENABLE=NO worked (no Index.noindex/DataStore populated)
        index_stores = list((Path(env["XCLANE_HOME"])).glob("**/slots/*/derivedData/Index.noindex/v*/DataStore"))
        if any(p.exists() for p in index_stores):
            return False, f"Index.noindex DataStore unexpectedly created despite default disableIndexStore=true: {index_stores}"

        # 2. doctor --profile --json inspects build.db
        doc = run_cmd([xclane_bin, "doctor", "--profile", "--json", "--from", str(wt1)], env=env, timeout=30)
        doc_json = parse_json_output(doc)
        prof = doc_json.get("data", {}).get("profile")
        if doc.returncode != 0 or not prof or prof.get("tasksInLatestIteration", 0) <= 0 or not prof.get("topSlowestTasks"):
            return False, f"Expected non-empty build.db profile from doctor --profile, got {doc_json}"

        # 3. --affected with doc-only edit skips tests (0 impacted test targets)
        (wt1 / "NOTES.md").write_text("docs change only\n")
        r_doc = run_cmd(
            [
                xclane_bin, "xcodebuild", "--from", str(wt1), "--affected", "--no-yield", "--json", "--",
                "-project", "BenchApp.xcodeproj", "-scheme", "BenchApp", "test",
            ],
            env=env, timeout=120,
        )
        j_doc = parse_json_output(r_doc)
        if r_doc.returncode != 0 or not j_doc.get("ok"):
            return False, f"--affected doc-only failed: {j_doc}"
        d_doc = j_doc["data"]
        if d_doc.get("affectedTargets") != [] or d_doc.get("timings", {}).get("commandSeconds", -1) != 0:
            return False, f"Expected 0 affectedTargets and 0s commandSeconds for docs edit, got {d_doc}"

        # 4. --affected + --fast-agent with failing test source change runs BenchAppTests and preserves file:line diagnostics
        test_file = wt1 / "BenchAppTests" / "BenchAppTests.swift"
        orig = test_file.read_text()
        test_file.write_text(orig.replace("XCTAssertGreaterThan(BenchRegistry.total, 0)", "XCTAssertEqual(1, 2)"))
        r_fail = run_cmd(
            [
                xclane_bin, "xcodebuild", "--from", str(wt1), "--affected", "--fast-agent", "--no-yield", "--json", "--",
                "-project", "BenchApp.xcodeproj", "-scheme", "BenchApp", "test",
            ],
            env=env, timeout=180,
        )
        j_fail = parse_json_output(r_fail)
        d_fail = j_fail.get("data", {})
        if r_fail.returncode == 0 or d_fail.get("affectedTargets") != ["BenchAppTests"]:
            return False, f"Expected failing run scoped to ['BenchAppTests'], got rc={r_fail.returncode}, data={d_fail}"
        failures = (d_fail.get("tests") or {}).get("failures") or []
        if not failures or not failures[0].get("file") or not failures[0].get("line"):
            return False, f"--fast-agent failed to preserve test failure file:line diagnostic: {failures}"

        return True, (
            f"shared-sdk active, profile tasks={prof['tasksInLatestIteration']}, "
            f"doc-skip=0s, --affected+--fast-agent preserved {Path(failures[0]['file']).name}:{failures[0]['line']}"
        )
    finally:
        cleanup_sandbox_simulators(Path(env["XCLANE_HOME"]), baseline_udids)


def main():
    parser = argparse.ArgumentParser(description="Run Layer 1 (live Xcode) & Layer 2 (chaos) evals for xclane.")
    repo_root = Path(__file__).resolve().parent.parent
    parser.add_argument("--bin", default=str(repo_root / ".build" / "release" / "xclane"))
    parser.add_argument("--json", action="store_true")
    parser.add_argument("--filter", help="Run only evals containing this substring")
    args = parser.parse_args()

    xclane_bin = str(Path(args.bin).resolve())
    if not Path(xclane_bin).is_file():
        sys.stderr.write(f"Binary not found: {xclane_bin}\n")
        return 2

    suites = [
        ("live_incremental_build", lambda sb: eval_live_incremental_build(xclane_bin, sb)),
        ("live_cross_slot_cas", lambda sb: eval_live_cross_slot_cas(xclane_bin, sb)),
        ("live_simctl_parallel_tests_and_explicit_lock", lambda sb: eval_live_simctl_parallel_tests_and_explicit_lock(xclane_bin, sb)),
        ("live_product_handout_and_dsym", lambda sb: eval_live_product_handout_and_dsym(xclane_bin, sb)),
        ("live_xcworkspace_multipackage_spm_and_testplan", lambda sb: eval_live_xcworkspace_multipackage_spm_and_testplan(xclane_bin, sb)),
        ("live_slots_warm", lambda sb: eval_live_slots_warm(xclane_bin, sb)),
        ("live_parallel_test_sharding", lambda sb: eval_live_parallel_test_sharding(xclane_bin, sb)),
        ("live_v05_optimizations_affected_and_profile", lambda sb: eval_live_v05_optimizations_affected_and_profile(xclane_bin, sb)),
        ("live_gui_idle_no_false_positive", lambda sb: eval_live_gui_idle_no_false_positive(xclane_bin, sb)),
        ("chaos_sigkill_recovery", lambda sb: eval_chaos_sigkill_recovery(xclane_bin, sb)),
        ("chaos_mcp_eof_cleanup", lambda sb: eval_chaos_mcp_eof_cleanup(xclane_bin, sb)),
        ("chaos_live_edit_writeback_safety", lambda sb: eval_chaos_live_edit_writeback_safety(xclane_bin, sb)),
        ("chaos_gui_yield_gate", lambda sb: eval_chaos_gui_yield_gate(xclane_bin, sb)),
    ]
    if args.filter:
        suites = [(n, fn) for n, fn in suites if args.filter in n]

    results = []
    all_ok = True
    for name, fn in suites:
        t0 = time.monotonic()
        with tempfile.TemporaryDirectory(prefix=f"xclane-live-{name}-") as tmp:
            try:
                ok, detail = fn(Path(tmp))
            except Exception as exc:
                ok, detail = False, f"Exception: {exc}"
        elapsed = round(time.monotonic() - t0, 2)
        results.append({"eval": name, "passed": ok, "elapsedSeconds": elapsed, "detail": detail})
        if not ok:
            all_ok = False
        if not args.json:
            tag = "PASS" if ok else "FAIL"
            print(f"[{tag}] {name} ({elapsed}s) — {detail}", flush=True)

    if args.json:
        print(json.dumps({"passed": all_ok, "results": results}, indent=2))
    else:
        passed_count = sum(1 for r in results if r["passed"])
        print(f"\nLive Xcode & Chaos eval scorecard: {passed_count}/{len(results)} passed")

    return 0 if all_ok else 1


if __name__ == "__main__":
    sys.exit(main())
