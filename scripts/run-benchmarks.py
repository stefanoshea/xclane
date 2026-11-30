#!/usr/bin/env python3
"""Reproducible real-Xcode 27.2 benchmark suite for xclane."""

import argparse
import json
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
        raise RuntimeError(f"Non-JSON output (exit={res.returncode}): {res.stdout!r}\n{res.stderr!r}") from exc


def resolve_plain_simulator_destination(device_name: str = "iPhone 18 Pro") -> str:
    """Resolve an explicit UDID for plain xcodebuild so multi-baseline hosts don't fail exit 70."""
    res = run_cmd(["xcrun", "simctl", "list", "devices", "available", "-j"], timeout=30)
    if res.returncode == 0:
        data = json.loads(res.stdout)
        candidates = []
        for runtime_id, devs in data.get("devices", {}).items():
            if ".iOS-" not in runtime_id:
                continue
            for d in devs:
                if d.get("name") == device_name and d.get("isAvailable"):
                    candidates.append((runtime_id, d.get("state") == "Shutdown", d.get("udid")))
        candidates.sort(key=lambda item: (item[0], item[1]), reverse=True)
        if candidates and candidates[0][2]:
            return f"platform=iOS Simulator,id={candidates[0][2]}"
    return "generic/platform=iOS Simulator"


def run_plain_xcodebuild(args: list[str], cwd: Path, dd_path: Path, cas_disabled: bool = True) -> dict:
    cmd = ["xcodebuild"] + args + ["-derivedDataPath", str(dd_path)]
    if cas_disabled:
        cmd.append("COMPILATION_CACHE_ENABLE_CACHING=NO")
    t0 = time.monotonic()
    res = run_cmd(cmd, cwd=cwd, timeout=300)
    elapsed = time.monotonic() - t0
    if res.returncode != 0:
        raise RuntimeError(f"Plain xcodebuild failed (exit={res.returncode}):\n{res.stderr[-1000:]}\n{res.stdout[-1000:]}")
    return {"durationSeconds": round(elapsed, 2)}


def main() -> int:
    parser = argparse.ArgumentParser(description="Run reproducible real-Xcode benchmarks for xclane.")
    repo_root = Path(__file__).resolve().parent.parent
    parser.add_argument("--bin", default=str(repo_root / ".build" / "release" / "xclane"))
    parser.add_argument("--files", type=int, default=60, help="Number of Module*.swift files in BenchApp")
    parser.add_argument("--workspace", action="store_true", help="Benchmark multi-package .xcworkspace + SPM fixture instead of single .xcodeproj")
    parser.add_argument("--modules-per-pkg", type=int, default=12, help="Modules per local SPM package when --workspace is set")
    parser.add_argument("--json", action="store_true")
    args = parser.parse_args()

    xclane_bin = str(Path(args.bin).resolve())
    if not Path(xclane_bin).is_file():
        sys.stderr.write(f"Binary not found: {xclane_bin}\n")
        return 2

    baseline_udids = list_all_simulator_udids()
    with tempfile.TemporaryDirectory(prefix="xclane-bench-") as tmp:
        sb = Path(tmp)
        env = make_sandbox_env(sb)
        Path(env["XCLANE_CONFIG"]).write_text(json.dumps({"lanes": 3, "maxConcurrent": 2}) + "\n")
        if args.workspace:
            _, wt1, wt2 = create_workspace_multipackage_repo(sb, modules_per_pkg=args.modules_per_pkg)
            container_flags = ["-workspace", "WorkApp.xcworkspace", "-scheme", "WorkApp"]
            expected_file_count = 4 * (args.modules_per_pkg + 1) + 3
        else:
            _, wt1, wt2 = init_ios_worktree_repo(sb, file_count=args.files)
            container_flags = ["-project", "BenchApp.xcodeproj", "-scheme", "BenchApp"]
            expected_file_count = args.files + 3

        build_args = container_flags + [
            "-destination", "platform=iOS Simulator,name=iPhone 18 Pro",
            "build",
        ]
        plain_dest = resolve_plain_simulator_destination("iPhone 18 Pro")
        plain_build_args = container_flags + [
            "-destination", plain_dest,
            "build",
        ]

        try:
            # 1. Baseline plain xcodebuild cold & warm
            plain_dd = sb / "plain-dd"
            plain_cold = run_plain_xcodebuild(plain_build_args, cwd=wt2, dd_path=plain_dd, cas_disabled=True)
            plain_warm = run_plain_xcodebuild(plain_build_args, cwd=wt2, dd_path=plain_dd, cas_disabled=True)

            # 2. xclane Slot 1 cold build (wt1, CAS enabled)
            s1_cold_res = run_cmd(
                [xclane_bin, "xcodebuild", "--from", str(wt1), "--slot", "1", "--no-yield", "--cache", "--json", "--"]
                + build_args
                + ["COMPILATION_CACHE_ENABLE_DIAGNOSTIC_REMARKS=YES"],
                env=env, timeout=300,
            )
            s1_cold = parse_json_output(s1_cold_res)["data"]
            assert s1_cold["ok"], f"s1_cold failed: {s1_cold}"

            # 3. xclane Slot 1 warm repeat (wt1, 0 edits)
            s1_warm_res = run_cmd(
                [xclane_bin, "xcodebuild", "--from", str(wt1), "--slot", "1", "--no-yield", "--cache", "--json", "--"] + build_args,
                env=env, timeout=240,
            )
            s1_warm = parse_json_output(s1_warm_res)["data"]
            assert s1_warm["ok"], f"s1_warm failed: {s1_warm}"

            # 4. xclane Slot 1 cross-worktree incremental build (wt2, 1 Swift file edited)
            s1_cross_res = run_cmd(
                [xclane_bin, "xcodebuild", "--from", str(wt2), "--slot", "1", "--no-yield", "--cache", "--json", "--"] + build_args,
                env=env, timeout=240,
            )
            s1_cross = parse_json_output(s1_cross_res)["data"]
            assert s1_cross["ok"], f"s1_cross failed: {s1_cross}"

            # 5A. Cold Slot 2 WITHOUT CAS (--no-cache) in an isolated fresh home so Slot 2 DD is 100% cold
            env_nocache = make_sandbox_env(sb / "nocache")
            s2_nocache_res = run_cmd(
                [xclane_bin, "xcodebuild", "--from", str(wt2), "--slot", "2", "--no-yield", "--no-cache", "--json", "--"] + build_args,
                env=env_nocache, timeout=300,
            )
            s2_nocache = parse_json_output(s2_nocache_res)["data"]
            assert s2_nocache["ok"], f"s2_nocache failed: {s2_nocache}"

            # 5B. Cold Slot 2 WITH shared CAS populated by Slot 1
            s2_cas_res = run_cmd(
                [xclane_bin, "xcodebuild", "--from", str(wt2), "--slot", "2", "--no-yield", "--cache", "--json", "--"]
                + build_args
                + ["COMPILATION_CACHE_ENABLE_DIAGNOSTIC_REMARKS=YES"],
                env=env, timeout=300,
            )
            s2_cas = parse_json_output(s2_cas_res)["data"]
            assert s2_cas["ok"], f"s2_cas failed: {s2_cas}"

            cas_log = Path(s2_cas["logPath"]).read_text(errors="replace")
            cas_hits = sum(1 for ln in cas_log.splitlines() if "cache hit" in ln.lower())
            cas_misses = sum(1 for ln in cas_log.splitlines() if "cache miss" in ln.lower())
            cache_metrics_lines = [
                ln.strip() for ln in cas_log.splitlines()
                if "cacheable tasks" in ln.lower()
            ]

            # 6. 2 parallel warm/incremental worktree builds (wt1 + wt2 concurrently)
            t_pb = time.monotonic()
            pb1 = subprocess.Popen(
                [xclane_bin, "xcodebuild", "--from", str(wt1), "--no-yield", "--json", "--"] + build_args,
                env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
            )
            pb2 = subprocess.Popen(
                [xclane_bin, "xcodebuild", "--from", str(wt2), "--no-yield", "--json", "--"] + build_args,
                env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
            )
            pbo1, pbe1 = pb1.communicate(timeout=300)
            pbo2, pbe2 = pb2.communicate(timeout=300)
            parallel_build_wall = round(time.monotonic() - t_pb, 2)
            assert pb1.returncode == 0 and pb2.returncode == 0, (
                f"Parallel builds failed (rc={pb1.returncode},{pb2.returncode}):\n"
                f"stdout1={pbo1[-1200:]}\nstderr1={pbe1}\n"
                f"stdout2={pbo2[-1200:]}\nstderr2={pbe2}"
            )
            pbd1 = json.loads(pbo1)["data"]
            pbd2 = json.loads(pbo2)["data"]

            # 7. 2 parallel worktree test runs with auto-leased isolated simulators
            test_args = container_flags + (["-testPlan", "WorkSmoke"] if args.workspace else []) + [
                "-destination", "platform=iOS Simulator,name=iPhone 18 Pro",
                "test",
            ]
            t_pt = time.monotonic()
            pt1 = subprocess.Popen(
                [xclane_bin, "xcodebuild", "--from", str(wt1), "--no-yield", "--json", "--"] + test_args,
                env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
            )
            pt2 = subprocess.Popen(
                [xclane_bin, "xcodebuild", "--from", str(wt2), "--no-yield", "--json", "--"] + test_args,
                env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
            )
            pto1, pte1 = pt1.communicate(timeout=360)
            pto2, pte2 = pt2.communicate(timeout=360)
            parallel_test_wall = round(time.monotonic() - t_pt, 2)
            if pt1.returncode != 0 or pt2.returncode != 0:
                tails = []
                for idx, raw_out in ((1, pto1), (2, pto2)):
                    try:
                        lp = Path(json.loads(raw_out)["data"]["logPath"])
                        if lp.is_file():
                            tails.append(f"=== LOG TAIL {idx} ({lp}) ===\n" + "\n".join(lp.read_text(errors="replace").splitlines()[-80:]))
                    except Exception:
                        pass
                raise AssertionError(
                    f"Parallel tests failed (rc={pt1.returncode},{pt2.returncode}):\n"
                    f"stdout1={pto1[-1500:]}\nstderr1={pte1}\n"
                    f"stdout2={pto2[-1500:]}\nstderr2={pte2}\n" + "\n".join(tails)
                )
            ptd1 = json.loads(pto1)["data"]
            ptd2 = json.loads(pto2)["data"]

            # 8. Storage sizes breakdown
            status_sizes = parse_json_output(
                run_cmd([xclane_bin, "status", "--sizes", "--json", "--from", str(wt1)], env=env, timeout=30)
            )["data"]

            summary = {
                "mode": "workspace_multipackage" if args.workspace else "single_project",
                "fileCount": expected_file_count,
                "plainColdSeconds": plain_cold["durationSeconds"],
                "plainWarmSeconds": plain_warm["durationSeconds"],
                "slot1ColdSeconds": round(s1_cold["durationSeconds"], 2),
                "slot1ColdCompiledSwiftFiles": s1_cold["compiledSwiftFiles"],
                "slot1WarmSeconds": round(s1_warm["durationSeconds"], 2),
                "slot1WarmSyncedFiles": s1_warm["syncedFiles"],
                "slot1WarmCompiledSwiftFiles": s1_warm["compiledSwiftFiles"],
                "slot1CrossWorktreeSeconds": round(s1_cross["durationSeconds"], 2),
                "slot1CrossWorktreeSyncedFiles": s1_cross["syncedFiles"],
                "slot1CrossWorktreeCompiledSwiftFiles": s1_cross["compiledSwiftFiles"],
                "slot2ColdNoCacheSeconds": round(s2_nocache["durationSeconds"], 2),
                "slot2ColdWithCASSeconds": round(s2_cas["durationSeconds"], 2),
                "slot2CASHits": cas_hits,
                "slot2CASMisses": cas_misses,
                "slot2CompilationCacheMetrics": cache_metrics_lines[-1] if cache_metrics_lines else None,
                "parallelBuildWallSeconds": parallel_build_wall,
                "parallelBuildSlots": [pbd1["lane"], pbd2["lane"]],
                "parallelTestWallSeconds": parallel_test_wall,
                "parallelTestSlots": [ptd1["lane"], ptd2["lane"]],
                "parallelTestPassedCounts": [ptd1["tests"]["passed"], ptd2["tests"]["passed"]],
                "storage": status_sizes.get("storage"),
            }

            if args.json:
                print(json.dumps(summary, indent=2))
            else:
                print(json.dumps(summary, indent=2))
            return 0
        finally:
            cleanup_sandbox_simulators(Path(env["XCLANE_HOME"]), baseline_udids)


if __name__ == "__main__":
    sys.exit(main())
