#!/usr/bin/env python3
"""Deterministic multi-file SwiftUI iOS .xcodeproj generator and simctl cleanup helpers."""

import hashlib
import json
import os
import subprocess
import time
from pathlib import Path


def pbx_id(key: str) -> str:
    return hashlib.sha1(key.encode("utf-8")).hexdigest()[:24].upper()


def run_cmd(cmd, cwd=None, env=None, input_text=None, timeout=180):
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


def list_all_simulator_udids() -> set[str]:
    res = run_cmd(["xcrun", "simctl", "list", "devices", "-j"], timeout=30)
    if res.returncode != 0:
        return set()
    data = json.loads(res.stdout)
    udids = set()
    for devices in data.get("devices", {}).values():
        for dev in devices:
            if udid := dev.get("udid"):
                udids.add(udid)
    return udids


def read_sandbox_sim_udids(xclane_home: Path) -> set[str]:
    sim_dir = xclane_home / "simulators"
    if not sim_dir.is_dir():
        return set()
    udids = set()
    for p in sim_dir.glob("sim-*.json"):
        try:
            data = json.loads(p.read_text())
            if udid := data.get("udid"):
                udids.add(udid)
        except Exception:
            pass
    return udids


def cleanup_sandbox_simulators(xclane_home: Path, baseline_udids: set[str] | None = None) -> list[str]:
    """Deletes any managed simulators recorded in xclane_home/simulators (never touching pre-existing ones)."""
    targets = set(read_sandbox_sim_udids(xclane_home))
    if baseline_udids is not None:
        current = list_all_simulator_udids()
        new_udids = current - baseline_udids
        if new_udids:
            # Cross-check name prefix `xclane-` before deleting anything discovered via diff
            res = run_cmd(["xcrun", "simctl", "list", "devices", "-j"], timeout=30)
            if res.returncode == 0:
                data = json.loads(res.stdout)
                for devices in data.get("devices", {}).values():
                    for dev in devices:
                        u = dev.get("udid")
                        if u in new_udids and str(dev.get("name", "")).startswith("xclane-"):
                            targets.add(u)
    deleted = []
    for udid in sorted(targets):
        if baseline_udids is not None and udid in baseline_udids:
            continue
        run_cmd(["xcrun", "simctl", "shutdown", udid], timeout=30)
        del_res = run_cmd(["xcrun", "simctl", "delete", udid], timeout=30)
        if del_res.returncode == 0:
            deleted.append(udid)
    return deleted


def create_ios_xcode_project(repo_dir: Path, file_count: int = 20) -> Path:
    """Creates a realistic multi-file SwiftUI iOS app + XCTest/SwiftTesting unit test .xcodeproj."""
    app_dir = repo_dir / "BenchApp"
    tests_dir = repo_dir / "BenchAppTests"
    proj_dir = repo_dir / "BenchApp.xcodeproj"
    schemes_dir = proj_dir / "xcshareddata" / "xcschemes"

    app_dir.mkdir(parents=True, exist_ok=True)
    tests_dir.mkdir(parents=True, exist_ok=True)
    schemes_dir.mkdir(parents=True, exist_ok=True)

    app_sources = ["BenchApp.swift", "Registry.swift"] + [f"Module{i:03d}.swift" for i in range(file_count)]

    (app_dir / "BenchApp.swift").write_text(
        """import SwiftUI

@main
struct BenchApp: App {
    var body: some Scene {
        WindowGroup {
            Text("Bench Total: \\(BenchRegistry.total)")
        }
    }
}
"""
    )

    module_calls = "\n        ".join(
        f"acc = (acc &+ Module{i:03d}.compute(seed: (acc & 0xFFFF) + {i + 1})) & 0x7FFF_FFFF"
        for i in range(file_count)
    )
    (app_dir / "Registry.swift").write_text(
        f"""import Foundation

public enum BenchRegistry {{
    public static var total: Int {{
        var acc = 0
        {module_calls}
        return acc
    }}
}}
"""
    )

    for i in range(file_count):
        (app_dir / f"Module{i:03d}.swift").write_text(
            f"""import Foundation

public struct Payload{i:03d}: Codable, Sendable, Equatable {{
    public let id: Int
    public let label: String
    public let values: [Int]

    public init(id: Int, label: String, values: [Int]) {{
        self.id = id
        self.label = label
        self.values = values
    }}
}}

public enum Module{i:03d} {{
    public static let factor: Int = {i + 3}

    public static func transform<T: Numeric>(_ value: T) -> T {{
        value + value
    }}

    public static func compute(seed: Int) -> Int {{
        let payload = Payload{i:03d}(
            id: seed,
            label: "mod-{i:03d}",
            values: [seed, factor, transform(factor)]
        )
        return payload.values.reduce(0, +)
    }}
}}
"""
        )

    (tests_dir / "BenchAppTests.swift").write_text(
        """import Testing
import XCTest
@testable import BenchApp

final class LegacyBenchXCTests: XCTestCase {
    func testXCTestPasses() {
        XCTAssertGreaterThan(BenchRegistry.total, 0)
    }
}

struct ModernBenchTests {
    @Test func swiftTestingPasses() {
        #expect(BenchRegistry.total > 0)
    }
}
"""
    )

    # IDs for project.pbxproj
    id_project = pbx_id("project")
    id_main_group = pbx_id("main_group")
    id_products_group = pbx_id("products_group")
    id_app_group = pbx_id("app_group")
    id_tests_group = pbx_id("tests_group")

    id_app_product = pbx_id("app_product")
    id_tests_product = pbx_id("tests_product")

    id_app_target = pbx_id("app_target")
    id_tests_target = pbx_id("tests_target")
    id_app_sources_phase = pbx_id("app_sources_phase")
    id_app_frameworks_phase = pbx_id("app_frameworks_phase")
    id_tests_sources_phase = pbx_id("tests_sources_phase")
    id_tests_frameworks_phase = pbx_id("tests_frameworks_phase")

    id_target_dep = pbx_id("target_dep")
    id_container_proxy = pbx_id("container_proxy")

    id_proj_cfg_list = pbx_id("proj_cfg_list")
    id_proj_cfg_debug = pbx_id("proj_cfg_debug")
    id_proj_cfg_release = pbx_id("proj_cfg_release")
    id_app_cfg_list = pbx_id("app_cfg_list")
    id_app_cfg_debug = pbx_id("app_cfg_debug")
    id_app_cfg_release = pbx_id("app_cfg_release")
    id_tests_cfg_list = pbx_id("tests_cfg_list")
    id_tests_cfg_debug = pbx_id("tests_cfg_debug")
    id_tests_cfg_release = pbx_id("tests_cfg_release")

    build_files_lines = []
    file_refs_lines = [
        f'\t\t{id_app_product} /* BenchApp.app */ = {{isa = PBXFileReference; explicitFileType = wrapper.application; includeInIndex = 0; path = BenchApp.app; sourceTree = BUILT_PRODUCTS_DIR; }};',
        f'\t\t{id_tests_product} /* BenchAppTests.xctest */ = {{isa = PBXFileReference; explicitFileType = wrapper.cfbundle; includeInIndex = 0; path = BenchAppTests.xctest; sourceTree = BUILT_PRODUCTS_DIR; }};',
    ]
    app_group_children = []
    app_phase_files = []

    for name in app_sources:
        fref = pbx_id(f"fref:{name}")
        bfile = pbx_id(f"bfile:{name}")
        file_refs_lines.append(
            f'\t\t{fref} /* {name} */ = {{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = {name}; sourceTree = "<group>"; }};'
        )
        build_files_lines.append(
            f'\t\t{bfile} /* {name} in Sources */ = {{isa = PBXBuildFile; fileRef = {fref} /* {name} */; }};'
        )
        app_group_children.append(f"\t\t\t\t{fref} /* {name} */,")
        app_phase_files.append(f"\t\t\t\t{bfile} /* {name} in Sources */,")

    tests_fref = pbx_id("fref:BenchAppTests.swift")
    tests_bfile = pbx_id("bfile:BenchAppTests.swift")
    file_refs_lines.append(
        f'\t\t{tests_fref} /* BenchAppTests.swift */ = {{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = BenchAppTests.swift; sourceTree = "<group>"; }};'
    )
    build_files_lines.append(
        f'\t\t{tests_bfile} /* BenchAppTests.swift in Sources */ = {{isa = PBXBuildFile; fileRef = {tests_fref} /* BenchAppTests.swift */; }};'
    )

    pbxproj = f"""// !$*UTF8*$!
{{
\tarchiveVersion = 1;
\tclasses = {{
\t}};
\tobjectVersion = 56;
\tobjects = {{

/* Begin PBXBuildFile section */
{chr(10).join(build_files_lines)}
/* End PBXBuildFile section */

/* Begin PBXContainerItemProxy section */
\t\t{id_container_proxy} /* PBXContainerItemProxy */ = {{
\t\t\tisa = PBXContainerItemProxy;
\t\t\tcontainerPortal = {id_project} /* Project object */;
\t\t\tproxyType = 1;
\t\t\tremoteGlobalIDString = {id_app_target};
\t\t\tremoteInfo = BenchApp;
\t\t}};
/* End PBXContainerItemProxy section */

/* Begin PBXFileReference section */
{chr(10).join(file_refs_lines)}
/* End PBXFileReference section */

/* Begin PBXFrameworksBuildPhase section */
\t\t{id_app_frameworks_phase} /* Frameworks */ = {{
\t\t\tisa = PBXFrameworksBuildPhase;
\t\t\tbuildActionMask = 2147483647;
\t\t\tfiles = (
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t}};
\t\t{id_tests_frameworks_phase} /* Frameworks */ = {{
\t\t\tisa = PBXFrameworksBuildPhase;
\t\t\tbuildActionMask = 2147483647;
\t\t\tfiles = (
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t}};
/* End PBXFrameworksBuildPhase section */

/* Begin PBXGroup section */
\t\t{id_main_group} = {{
\t\t\tisa = PBXGroup;
\t\t\tchildren = (
\t\t\t\t{id_app_group} /* BenchApp */,
\t\t\t\t{id_tests_group} /* BenchAppTests */,
\t\t\t\t{id_products_group} /* Products */,
\t\t\t);
\t\t\tsourceTree = "<group>";
\t\t}};
\t\t{id_app_group} /* BenchApp */ = {{
\t\t\tisa = PBXGroup;
\t\t\tchildren = (
{chr(10).join(app_group_children)}
\t\t\t);
\t\t\tpath = BenchApp;
\t\t\tsourceTree = "<group>";
\t\t}};
\t\t{id_tests_group} /* BenchAppTests */ = {{
\t\t\tisa = PBXGroup;
\t\t\tchildren = (
\t\t\t\t{tests_fref} /* BenchAppTests.swift */,
\t\t\t);
\t\t\tpath = BenchAppTests;
\t\t\tsourceTree = "<group>";
\t\t}};
\t\t{id_products_group} /* Products */ = {{
\t\t\tisa = PBXGroup;
\t\t\tchildren = (
\t\t\t\t{id_app_product} /* BenchApp.app */,
\t\t\t\t{id_tests_product} /* BenchAppTests.xctest */,
\t\t\t);
\t\t\tname = Products;
\t\t\tsourceTree = "<group>";
\t\t}};
/* End PBXGroup section */

/* Begin PBXNativeTarget section */
\t\t{id_app_target} /* BenchApp */ = {{
\t\t\tisa = PBXNativeTarget;
\t\t\tbuildConfigurationList = {id_app_cfg_list} /* Build configuration list for PBXNativeTarget "BenchApp" */;
\t\t\tbuildPhases = (
\t\t\t\t{id_app_sources_phase} /* Sources */,
\t\t\t\t{id_app_frameworks_phase} /* Frameworks */,
\t\t\t);
\t\t\tbuildRules = (
\t\t\t);
\t\t\tdependencies = (
\t\t\t);
\t\t\tname = BenchApp;
\t\t\tproductName = BenchApp;
\t\t\tproductReference = {id_app_product} /* BenchApp.app */;
\t\t\tproductType = "com.apple.product-type.application";
\t\t}};
\t\t{id_tests_target} /* BenchAppTests */ = {{
\t\t\tisa = PBXNativeTarget;
\t\t\tbuildConfigurationList = {id_tests_cfg_list} /* Build configuration list for PBXNativeTarget "BenchAppTests" */;
\t\t\tbuildPhases = (
\t\t\t\t{id_tests_sources_phase} /* Sources */,
\t\t\t\t{id_tests_frameworks_phase} /* Frameworks */,
\t\t\t);
\t\t\tbuildRules = (
\t\t\t);
\t\t\tdependencies = (
\t\t\t\t{id_target_dep} /* PBXTargetDependency */,
\t\t\t);
\t\t\tname = BenchAppTests;
\t\t\tproductName = BenchAppTests;
\t\t\tproductReference = {id_tests_product} /* BenchAppTests.xctest */;
\t\t\tproductType = "com.apple.product-type.bundle.unit-test";
\t\t}};
/* End PBXNativeTarget section */

/* Begin PBXProject section */
\t\t{id_project} /* Project object */ = {{
\t\t\tisa = PBXProject;
\t\t\tattributes = {{
\t\t\t\tBuildIndependentTargetsInParallel = 1;
\t\t\t\tLastSwiftUpdateCheck = 2700;
\t\t\t\tLastUpgradeCheck = 2700;
\t\t\t}};
\t\t\tbuildConfigurationList = {id_proj_cfg_list} /* Build configuration list for PBXProject "BenchApp" */;
\t\t\tcompatibilityVersion = "Xcode 14.0";
\t\t\tdevelopmentRegion = en;
\t\t\thasScannedForEncodings = 0;
\t\t\tknownRegions = (
\t\t\t\ten,
\t\t\t\tBase,
\t\t\t);
\t\t\tmainGroup = {id_main_group};
\t\t\tproductRefGroup = {id_products_group} /* Products */;
\t\t\tprojectDirPath = "";
\t\t\tprojectRoot = "";
\t\t\ttargets = (
\t\t\t\t{id_app_target} /* BenchApp */,
\t\t\t\t{id_tests_target} /* BenchAppTests */,
\t\t\t);
\t\t}};
/* End PBXProject section */

/* Begin PBXSourcesBuildPhase section */
\t\t{id_app_sources_phase} /* Sources */ = {{
\t\t\tisa = PBXSourcesBuildPhase;
\t\t\tbuildActionMask = 2147483647;
\t\t\tfiles = (
{chr(10).join(app_phase_files)}
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t}};
\t\t{id_tests_sources_phase} /* Sources */ = {{
\t\t\tisa = PBXSourcesBuildPhase;
\t\t\tbuildActionMask = 2147483647;
\t\t\tfiles = (
\t\t\t\t{tests_bfile} /* BenchAppTests.swift in Sources */,
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t}};
/* End PBXSourcesBuildPhase section */

/* Begin PBXTargetDependency section */
\t\t{id_target_dep} /* PBXTargetDependency */ = {{
\t\t\tisa = PBXTargetDependency;
\t\t\ttarget = {id_app_target} /* BenchApp */;
\t\t\ttargetProxy = {id_container_proxy} /* PBXContainerItemProxy */;
\t\t}};
/* End PBXTargetDependency section */

/* Begin XCBuildConfiguration section */
\t\t{id_proj_cfg_debug} /* Debug */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {{
\t\t\t\tALWAYS_SEARCH_USER_PATHS = NO;
\t\t\t\tCLANG_ENABLE_MODULES = YES;
\t\t\t\tCODE_SIGN_IDENTITY = "-";
\t\t\t\tCOPY_PHASE_STRIP = NO;
\t\t\t\tDEBUG_INFORMATION_FORMAT = dwarf;
\t\t\t\tENABLE_STRICT_OBJC_MSGSEND = YES;
\t\t\t\tENABLE_TESTABILITY = YES;
\t\t\t\tIPHONEOS_DEPLOYMENT_TARGET = 26.0;
\t\t\t\tONLY_ACTIVE_ARCH = YES;
\t\t\t\tSDKROOT = iphoneos;
\t\t\t\tSUPPORTED_PLATFORMS = "iphoneos iphonesimulator";
\t\t\t\tSWIFT_ACTIVE_COMPILATION_CONDITIONS = "DEBUG $(inherited)";
\t\t\t\tSWIFT_OPTIMIZATION_LEVEL = "-Onone";
\t\t\t\tSWIFT_VERSION = 6.0;
\t\t\t}};
\t\t\tname = Debug;
\t\t}};
\t\t{id_proj_cfg_release} /* Release */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {{
\t\t\t\tALWAYS_SEARCH_USER_PATHS = NO;
\t\t\t\tCLANG_ENABLE_MODULES = YES;
\t\t\t\tCODE_SIGN_IDENTITY = "-";
\t\t\t\tCOPY_PHASE_STRIP = NO;
\t\t\t\tDEBUG_INFORMATION_FORMAT = "dwarf-with-dsym";
\t\t\t\tENABLE_STRICT_OBJC_MSGSEND = YES;
\t\t\t\tIPHONEOS_DEPLOYMENT_TARGET = 26.0;
\t\t\t\tSDKROOT = iphoneos;
\t\t\t\tSUPPORTED_PLATFORMS = "iphoneos iphonesimulator";
\t\t\t\tSWIFT_COMPILATION_MODE = wholemodule;
\t\t\t\tSWIFT_VERSION = 6.0;
\t\t\t}};
\t\t\tname = Release;
\t\t}};
\t\t{id_app_cfg_debug} /* Debug */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {{
\t\t\t\tGENERATE_INFOPLIST_FILE = YES;
\t\t\t\tINFOPLIST_KEY_UIApplicationSceneManifest_Generation = YES;
\t\t\t\tINFOPLIST_KEY_UILaunchScreen_Generation = YES;
\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER = com.example.BenchApp;
\t\t\t\tPRODUCT_NAME = "$(TARGET_NAME)";
\t\t\t\tTARGETED_DEVICE_FAMILY = "1,2";
\t\t\t}};
\t\t\tname = Debug;
\t\t}};
\t\t{id_app_cfg_release} /* Release */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {{
\t\t\t\tGENERATE_INFOPLIST_FILE = YES;
\t\t\t\tINFOPLIST_KEY_UIApplicationSceneManifest_Generation = YES;
\t\t\t\tINFOPLIST_KEY_UILaunchScreen_Generation = YES;
\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER = com.example.BenchApp;
\t\t\t\tPRODUCT_NAME = "$(TARGET_NAME)";
\t\t\t\tTARGETED_DEVICE_FAMILY = "1,2";
\t\t\t}};
\t\t\tname = Release;
\t\t}};
\t\t{id_tests_cfg_debug} /* Debug */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {{
\t\t\t\tBUNDLE_LOADER = "$(TEST_HOST)";
\t\t\t\tENABLE_TESTING_SEARCH_PATHS = YES;
\t\t\t\tGENERATE_INFOPLIST_FILE = YES;
\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER = com.example.BenchAppTests;
\t\t\t\tPRODUCT_NAME = "$(TARGET_NAME)";
\t\t\t\tTARGETED_DEVICE_FAMILY = "1,2";
\t\t\t\tTEST_HOST = "$(BUILT_PRODUCTS_DIR)/BenchApp.app/$(BUNDLE_EXECUTABLE_FOLDER_PATH)/BenchApp";
\t\t\t}};
\t\t\tname = Debug;
\t\t}};
\t\t{id_tests_cfg_release} /* Release */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {{
\t\t\t\tBUNDLE_LOADER = "$(TEST_HOST)";
\t\t\t\tENABLE_TESTING_SEARCH_PATHS = YES;
\t\t\t\tGENERATE_INFOPLIST_FILE = YES;
\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER = com.example.BenchAppTests;
\t\t\t\tPRODUCT_NAME = "$(TARGET_NAME)";
\t\t\t\tTARGETED_DEVICE_FAMILY = "1,2";
\t\t\t\tTEST_HOST = "$(BUILT_PRODUCTS_DIR)/BenchApp.app/$(BUNDLE_EXECUTABLE_FOLDER_PATH)/BenchApp";
\t\t\t}};
\t\t\tname = Release;
\t\t}};
/* End XCBuildConfiguration section */

/* Begin XCConfigurationList section */
\t\t{id_proj_cfg_list} /* Build configuration list for PBXProject "BenchApp" */ = {{
\t\t\tisa = XCConfigurationList;
\t\t\tbuildConfigurations = (
\t\t\t\t{id_proj_cfg_debug} /* Debug */,
\t\t\t\t{id_proj_cfg_release} /* Release */,
\t\t\t);
\t\t\tdefaultConfigurationIsVisible = 0;
\t\t\tdefaultConfigurationName = Debug;
\t\t}};
\t\t{id_app_cfg_list} /* Build configuration list for PBXNativeTarget "BenchApp" */ = {{
\t\t\tisa = XCConfigurationList;
\t\t\tbuildConfigurations = (
\t\t\t\t{id_app_cfg_debug} /* Debug */,
\t\t\t\t{id_app_cfg_release} /* Release */,
\t\t\t);
\t\t\tdefaultConfigurationIsVisible = 0;
\t\t\tdefaultConfigurationName = Debug;
\t\t}};
\t\t{id_tests_cfg_list} /* Build configuration list for PBXNativeTarget "BenchAppTests" */ = {{
\t\t\tisa = XCConfigurationList;
\t\t\tbuildConfigurations = (
\t\t\t\t{id_tests_cfg_debug} /* Debug */,
\t\t\t\t{id_tests_cfg_release} /* Release */,
\t\t\t);
\t\t\tdefaultConfigurationIsVisible = 0;
\t\t\tdefaultConfigurationName = Debug;
\t\t}};
/* End XCConfigurationList section */

\t}};
\trootObject = {id_project} /* Project object */;
}}
"""
    (proj_dir / "project.pbxproj").write_text(pbxproj)

    xcscheme = f"""<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion = "2700" version = "1.7">
   <BuildAction parallelizeBuildables = "YES" buildImplicitDependencies = "YES">
      <BuildActionEntries>
         <BuildActionEntry buildForTesting = "YES" buildForRunning = "YES" buildForProfiling = "YES" buildForArchiving = "YES" buildForAnalyzing = "YES">
            <BuildableReference BuildableIdentifier = "primary" BlueprintIdentifier = "{id_app_target}" BuildableName = "BenchApp.app" BlueprintName = "BenchApp" ReferencedContainer = "container:BenchApp.xcodeproj"/>
         </BuildActionEntry>
         <BuildActionEntry buildForTesting = "YES" buildForRunning = "NO" buildForProfiling = "NO" buildForArchiving = "NO" buildForAnalyzing = "NO">
            <BuildableReference BuildableIdentifier = "primary" BlueprintIdentifier = "{id_tests_target}" BuildableName = "BenchAppTests.xctest" BlueprintName = "BenchAppTests" ReferencedContainer = "container:BenchApp.xcodeproj"/>
         </BuildActionEntry>
      </BuildActionEntries>
   </BuildAction>
   <TestAction buildConfiguration = "Debug" selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB" shouldUseLaunchSchemeArgsEnv = "YES">
      <Testables>
         <TestableReference skipped = "NO">
            <BuildableReference BuildableIdentifier = "primary" BlueprintIdentifier = "{id_tests_target}" BuildableName = "BenchAppTests.xctest" BlueprintName = "BenchAppTests" ReferencedContainer = "container:BenchApp.xcodeproj"/>
         </TestableReference>
      </Testables>
   </TestAction>
   <LaunchAction buildConfiguration = "Debug" selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB" launchStyle = "0" useCustomWorkingDirectory = "NO" ignoresPersistentStateOnLaunch = "NO" debugDocumentVersioning = "YES" debugServiceExtension = "internal" allowLocationSimulation = "YES">
      <BuildableProductRunnable runnableDebuggingMode = "0">
         <BuildableReference BuildableIdentifier = "primary" BlueprintIdentifier = "{id_app_target}" BuildableName = "BenchApp.app" BlueprintName = "BenchApp" ReferencedContainer = "container:BenchApp.xcodeproj"/>
      </BuildableProductRunnable>
   </LaunchAction>
   <ArchiveAction buildConfiguration = "Release" revealArchiveInOrganizer = "YES"/>
</Scheme>
"""
    (schemes_dir / "BenchApp.xcscheme").write_text(xcscheme)
    return proj_dir


def init_ios_worktree_repo(base: Path, file_count: int = 20) -> tuple[Path, Path, Path]:
    main_repo = base / "repo-main"
    create_ios_xcode_project(main_repo, file_count=file_count)

    run_cmd(["git", "init", "-b", "main"], cwd=main_repo).check_returncode()
    run_cmd(["git", "config", "user.email", "eval@example.com"], cwd=main_repo).check_returncode()
    run_cmd(["git", "config", "user.name", "Eval"], cwd=main_repo).check_returncode()
    run_cmd(["git", "add", "."], cwd=main_repo).check_returncode()
    run_cmd(["git", "commit", "-m", "initial BenchApp"], cwd=main_repo).check_returncode()

    wt1 = base / "wt-1"
    wt2 = base / "wt-2"
    run_cmd(["git", "worktree", "add", "-b", "branch-1", str(wt1)], cwd=main_repo).check_returncode()
    run_cmd(["git", "worktree", "add", "-b", "branch-2", str(wt2)], cwd=main_repo).check_returncode()

    # Mutate 1 leaf file in wt-2 and commit
    (wt2 / "BenchApp" / "Module000.swift").write_text(
        """import Foundation

public struct Payload000: Codable, Sendable, Equatable {
    public let id: Int
    public let label: String
    public let values: [Int]

    public init(id: Int, label: String, values: [Int]) {
        self.id = id
        self.label = label
        self.values = values
    }
}

public enum Module000 {
    public static let factor: Int = 99

    public static func transform<T: Numeric>(_ value: T) -> T {
        value + value
    }

    public static func compute(seed: Int) -> Int {
        let payload = Payload000(
            id: seed,
            label: "mod-000-v2",
            values: [seed, factor, transform(factor)]
        )
        return payload.values.reduce(0, +)
    }
}
"""
    )
    run_cmd(["git", "add", "BenchApp/Module000.swift"], cwd=wt2).check_returncode()
    run_cmd(["git", "commit", "-m", "mutate Module000 in wt2"], cwd=wt2).check_returncode()
    return main_repo, wt1, wt2


def create_remote_spm_repo(remote_dir: Path) -> Path:
    """Creates a local tagged git SPM package (RemoteDesignTokens) resolvable via file:// URL."""
    src_dir = remote_dir / "Sources" / "RemoteDesignTokens"
    src_dir.mkdir(parents=True, exist_ok=True)
    (remote_dir / "Package.swift").write_text(
        """// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "RemoteDesignTokens",
    platforms: [.iOS(.v17)],
    products: [
        .library(name: "RemoteDesignTokens", targets: ["RemoteDesignTokens"]),
    ],
    targets: [
        .target(name: "RemoteDesignTokens"),
    ]
)
"""
    )
    (src_dir / "DesignTokens.swift").write_text(
        """import Foundation

public struct TokenValue: Codable, Sendable, Equatable {
    public let name: String
    public let points: Int

    public init(name: String, points: Int) {
        self.name = name
        self.points = points
    }
}

public enum DesignTokens {
    public static let spacing = TokenValue(name: "spacing.md", points: 16)
    public static let accentScale: Int = 7
}
"""
    )
    run_cmd(["git", "init", "-b", "main"], cwd=remote_dir).check_returncode()
    run_cmd(["git", "config", "user.email", "eval@example.com"], cwd=remote_dir).check_returncode()
    run_cmd(["git", "config", "user.name", "Eval"], cwd=remote_dir).check_returncode()
    run_cmd(["git", "add", "."], cwd=remote_dir).check_returncode()
    run_cmd(["git", "commit", "-m", "RemoteDesignTokens 1.0.0"], cwd=remote_dir).check_returncode()
    run_cmd(["git", "tag", "1.0.0"], cwd=remote_dir).check_returncode()
    return remote_dir


def _write_local_spm_package(
    pkg_dir: Path,
    name: str,
    dep_lines: list[str],
    target_deps: list[str],
    imports: list[str],
    body_expr: str,
    module_prefix: str,
    modules_per_pkg: int,
) -> None:
    src_dir = pkg_dir / "Sources" / name
    src_dir.mkdir(parents=True, exist_ok=True)
    deps_block = ",\n        ".join(dep_lines)
    tdeps_block = ", ".join(target_deps)
    (pkg_dir / "Package.swift").write_text(
        f"""// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "{name}",
    platforms: [.iOS(.v17)],
    products: [
        .library(name: "{name}", targets: ["{name}"]),
    ],
    dependencies: [
        {deps_block}
    ],
    targets: [
        .target(
            name: "{name}",
            dependencies: [{tdeps_block}]
        ),
    ]
)
"""
    )
    for i in range(modules_per_pkg):
        (src_dir / f"{module_prefix}Module{i:03d}.swift").write_text(
            f"""import Foundation

public struct {module_prefix}Model{i:03d}: Codable, Sendable, Equatable {{
    public let id: Int
    public let tag: String

    public init(id: Int, tag: String) {{
        self.id = id
        self.tag = tag
    }}
}}

public enum {module_prefix}Module{i:03d} {{
    public static let weight: Int = {i + 2}

    public static func evaluate(seed: Int) -> Int {{
        let m = {module_prefix}Model{i:03d}(id: seed, tag: "{module_prefix.lower()}-{i:03d}")
        return ((m.id + weight) & 0xFFFF)
    }}
}}
"""
        )

    import_lines = "\n".join(f"import {imp}" for imp in imports)
    mod_calls = "\n        ".join(
        f"acc = (acc &+ {module_prefix}Module{i:03d}.evaluate(seed: acc + {i + 1})) & 0x7FFF_FFFF"
        for i in range(modules_per_pkg)
    )
    (src_dir / f"{name}.swift").write_text(
        f"""import Foundation
{import_lines}

public enum {name} {{
    public static func score() -> Int {{
        var acc = {body_expr}
        {mod_calls}
        return acc
    }}
}}
"""
    )


def create_workspace_multipackage_repo(base: Path, modules_per_pkg: int = 10) -> tuple[Path, Path, Path]:
    """Creates a realistic multi-package .xcworkspace repo (1 remote git SPM + 4 local SPM packages + WorkApp + WorkSmoke.xctestplan)."""
    remote_repo = create_remote_spm_repo(base / "remote-design-tokens")
    remote_url = remote_repo.resolve().as_uri()

    main_repo = base / "workspace-main"
    pkgs_dir = main_repo / "Packages"
    app_dir = main_repo / "WorkApp"
    tests_dir = main_repo / "WorkAppTests"
    ws_dir = main_repo / "WorkApp.xcworkspace"
    proj_dir = main_repo / "WorkApp.xcodeproj"
    schemes_dir = proj_dir / "xcshareddata" / "xcschemes"

    app_dir.mkdir(parents=True, exist_ok=True)
    tests_dir.mkdir(parents=True, exist_ok=True)
    ws_dir.mkdir(parents=True, exist_ok=True)
    schemes_dir.mkdir(parents=True, exist_ok=True)

    # 4 chained local SwiftPM packages + 1 remote git package dependency
    _write_local_spm_package(
        pkgs_dir / "CoreKit",
        name="CoreKit",
        dep_lines=[f'.package(url: "{remote_url}", from: "1.0.0")'],
        target_deps=['.product(name: "RemoteDesignTokens", package: "remote-design-tokens")'],
        imports=["RemoteDesignTokens"],
        body_expr="DesignTokens.spacing.points + DesignTokens.accentScale",
        module_prefix="Core",
        modules_per_pkg=modules_per_pkg,
    )
    _write_local_spm_package(
        pkgs_dir / "AnalyticsKit",
        name="AnalyticsKit",
        dep_lines=['.package(path: "../CoreKit")'],
        target_deps=['"CoreKit"'],
        imports=["CoreKit"],
        body_expr="CoreKit.score()",
        module_prefix="Analytics",
        modules_per_pkg=modules_per_pkg,
    )
    _write_local_spm_package(
        pkgs_dir / "FeatureFeed",
        name="FeatureFeed",
        dep_lines=['.package(path: "../CoreKit")', '.package(path: "../AnalyticsKit")'],
        target_deps=['"CoreKit"', '"AnalyticsKit"'],
        imports=["CoreKit", "AnalyticsKit"],
        body_expr="CoreKit.score() + AnalyticsKit.score()",
        module_prefix="Feed",
        modules_per_pkg=modules_per_pkg,
    )
    _write_local_spm_package(
        pkgs_dir / "FeatureProfile",
        name="FeatureProfile",
        dep_lines=['.package(path: "../CoreKit")', '.package(path: "../AnalyticsKit")'],
        target_deps=['"CoreKit"', '"AnalyticsKit"'],
        imports=["CoreKit", "AnalyticsKit"],
        body_expr="CoreKit.score() + AnalyticsKit.score()",
        module_prefix="Profile",
        modules_per_pkg=modules_per_pkg,
    )

    (ws_dir / "contents.xcworkspacedata").write_text(
        """<?xml version="1.0" encoding="UTF-8"?>
<Workspace version = "1.0">
   <FileRef location = "group:WorkApp.xcodeproj"/>
   <FileRef location = "group:Packages/CoreKit"/>
   <FileRef location = "group:Packages/AnalyticsKit"/>
   <FileRef location = "group:Packages/FeatureFeed"/>
   <FileRef location = "group:Packages/FeatureProfile"/>
</Workspace>
"""
    )

    (app_dir / "WorkApp.swift").write_text(
        """import SwiftUI
import CoreKit
import AnalyticsKit
import FeatureFeed
import FeatureProfile
import RemoteDesignTokens

public enum WorkDashboard {
    public static func summaryTotal() -> Int {
        (CoreKit.score() &+ FeatureFeed.score() &+ FeatureProfile.score() &+ DesignTokens.spacing.points) & 0x7FFF_FFFF
    }
}

@main
struct WorkApp: App {
    var body: some Scene {
        WindowGroup {
            Text("Work Dashboard: \\(WorkDashboard.summaryTotal())")
        }
    }
}
"""
    )

    (tests_dir / "WorkAppTests.swift").write_text(
        """import Testing
import XCTest
@testable import WorkApp
import CoreKit
import FeatureFeed
import FeatureProfile
import RemoteDesignTokens

final class WorkAppXCTests: XCTestCase {
    func testWorkspaceGraphXCTest() {
        XCTAssertGreaterThan(WorkDashboard.summaryTotal(), 0)
        XCTAssertEqual(DesignTokens.spacing.points, 16)
    }
}

struct WorkAppModernTests {
    @Test func workspaceGraphSwiftTesting() {
        #expect(FeatureFeed.score() > 0)
        #expect(FeatureProfile.score() > 0)
        #expect(CoreKit.score() > 0)
    }
}
"""
    )

    # Xcode project + pbxproj IDs
    id_project = pbx_id("ws:project")
    id_main_group = pbx_id("ws:main_group")
    id_products_group = pbx_id("ws:products_group")
    id_app_group = pbx_id("ws:app_group")
    id_tests_group = pbx_id("ws:tests_group")
    id_frameworks_group = pbx_id("ws:frameworks_group")

    id_app_product = pbx_id("ws:app_product")
    id_tests_product = pbx_id("ws:tests_product")

    id_app_fref = pbx_id("ws:app_swift_fref")
    id_app_bfile = pbx_id("ws:app_swift_bfile")
    id_tests_fref = pbx_id("ws:tests_swift_fref")
    id_tests_bfile = pbx_id("ws:tests_swift_bfile")

    id_app_target = pbx_id("ws:app_target")
    id_tests_target = pbx_id("ws:tests_target")
    id_app_sources_phase = pbx_id("ws:app_sources")
    id_app_frameworks_phase = pbx_id("ws:app_frameworks")
    id_tests_sources_phase = pbx_id("ws:tests_sources")
    id_tests_frameworks_phase = pbx_id("ws:tests_frameworks")

    id_target_dep = pbx_id("ws:target_dep")
    id_container_proxy = pbx_id("ws:container_proxy")

    id_proj_cfg_list = pbx_id("ws:proj_cfg_list")
    id_proj_cfg_debug = pbx_id("ws:proj_cfg_debug")
    id_proj_cfg_release = pbx_id("ws:proj_cfg_release")
    id_app_cfg_list = pbx_id("ws:app_cfg_list")
    id_app_cfg_debug = pbx_id("ws:app_cfg_debug")
    id_app_cfg_release = pbx_id("ws:app_cfg_release")
    id_tests_cfg_list = pbx_id("ws:tests_cfg_list")
    id_tests_cfg_debug = pbx_id("ws:tests_cfg_debug")
    id_tests_cfg_release = pbx_id("ws:tests_cfg_release")

    # Package references & product dependencies
    id_remote_ref = pbx_id("ws:pkgref:remote-design-tokens")
    local_pkgs = ["CoreKit", "AnalyticsKit", "FeatureFeed", "FeatureProfile"]
    local_ref_ids = {name: pbx_id(f"ws:pkgref:{name}") for name in local_pkgs}

    all_products = [
        ("RemoteDesignTokens", id_remote_ref),
        ("CoreKit", local_ref_ids["CoreKit"]),
        ("AnalyticsKit", local_ref_ids["AnalyticsKit"]),
        ("FeatureFeed", local_ref_ids["FeatureFeed"]),
        ("FeatureProfile", local_ref_ids["FeatureProfile"]),
    ]
    app_pkg_dep_ids = {name: pbx_id(f"ws:app_pkgdep:{name}") for name, _ in all_products}
    app_pkg_bfile_ids = {name: pbx_id(f"ws:app_pkgbfile:{name}") for name, _ in all_products}
    tests_pkg_dep_ids = {name: pbx_id(f"ws:tests_pkgdep:{name}") for name, _ in all_products}
    tests_pkg_bfile_ids = {name: pbx_id(f"ws:tests_pkgbfile:{name}") for name, _ in all_products}

    pkg_build_files = []
    app_fw_files = []
    tests_fw_files = []
    pkg_product_deps = []
    for prod_name, pkg_ref in all_products:
        ad = app_pkg_dep_ids[prod_name]
        ab = app_pkg_bfile_ids[prod_name]
        td = tests_pkg_dep_ids[prod_name]
        tb = tests_pkg_bfile_ids[prod_name]
        pkg_build_files.append(f"\t\t{ab} /* {prod_name} in Frameworks */ = {{isa = PBXBuildFile; productRef = {ad} /* {prod_name} */; }};")
        pkg_build_files.append(f"\t\t{tb} /* {prod_name} in Frameworks */ = {{isa = PBXBuildFile; productRef = {td} /* {prod_name} */; }};")
        app_fw_files.append(f"\t\t\t\t{ab} /* {prod_name} in Frameworks */,")
        tests_fw_files.append(f"\t\t\t\t{tb} /* {prod_name} in Frameworks */,")
        pkg_product_deps.append(f"\t\t{ad} /* {prod_name} */ = {{isa = XCSwiftPackageProductDependency; package = {pkg_ref}; productName = {prod_name}; }};")
        pkg_product_deps.append(f"\t\t{td} /* {prod_name} */ = {{isa = XCSwiftPackageProductDependency; package = {pkg_ref}; productName = {prod_name}; }};")

    local_ref_entries = "\n".join(
        f'\t\t{local_ref_ids[name]} /* XCLocalSwiftPackageReference "Packages/{name}" */ = {{isa = XCLocalSwiftPackageReference; relativePath = "Packages/{name}"; }};'
        for name in local_pkgs
    )
    proj_pkg_ref_list = ",\n".join(
        [f'\t\t\t\t{id_remote_ref} /* XCRemoteSwiftPackageReference "remote-design-tokens" */']
        + [f'\t\t\t\t{local_ref_ids[name]} /* XCLocalSwiftPackageReference "Packages/{name}" */' for name in local_pkgs]
    )

    pbxproj = f"""// !$*UTF8*$!
{{
\tarchiveVersion = 1;
\tclasses = {{
\t}};
\tobjectVersion = 56;
\tobjects = {{

/* Begin PBXBuildFile section */
\t\t{id_app_bfile} /* WorkApp.swift in Sources */ = {{isa = PBXBuildFile; fileRef = {id_app_fref} /* WorkApp.swift */; }};
\t\t{id_tests_bfile} /* WorkAppTests.swift in Sources */ = {{isa = PBXBuildFile; fileRef = {id_tests_fref} /* WorkAppTests.swift */; }};
{chr(10).join(pkg_build_files)}
/* End PBXBuildFile section */

/* Begin PBXContainerItemProxy section */
\t\t{id_container_proxy} /* PBXContainerItemProxy */ = {{
\t\t\tisa = PBXContainerItemProxy;
\t\t\tcontainerPortal = {id_project} /* Project object */;
\t\t\tproxyType = 1;
\t\t\tremoteGlobalIDString = {id_app_target};
\t\t\tremoteInfo = WorkApp;
\t\t}};
/* End PBXContainerItemProxy section */

/* Begin PBXFileReference section */
\t\t{id_app_product} /* WorkApp.app */ = {{isa = PBXFileReference; explicitFileType = wrapper.application; includeInIndex = 0; path = WorkApp.app; sourceTree = BUILT_PRODUCTS_DIR; }};
\t\t{id_tests_product} /* WorkAppTests.xctest */ = {{isa = PBXFileReference; explicitFileType = wrapper.cfbundle; includeInIndex = 0; path = WorkAppTests.xctest; sourceTree = BUILT_PRODUCTS_DIR; }};
\t\t{id_app_fref} /* WorkApp.swift */ = {{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = WorkApp.swift; sourceTree = "<group>"; }};
\t\t{id_tests_fref} /* WorkAppTests.swift */ = {{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = WorkAppTests.swift; sourceTree = "<group>"; }};
/* End PBXFileReference section */

/* Begin PBXFrameworksBuildPhase section */
\t\t{id_app_frameworks_phase} /* Frameworks */ = {{
\t\t\tisa = PBXFrameworksBuildPhase;
\t\t\tbuildActionMask = 2147483647;
\t\t\tfiles = (
{chr(10).join(app_fw_files)}
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t}};
\t\t{id_tests_frameworks_phase} /* Frameworks */ = {{
\t\t\tisa = PBXFrameworksBuildPhase;
\t\t\tbuildActionMask = 2147483647;
\t\t\tfiles = (
{chr(10).join(tests_fw_files)}
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t}};
/* End PBXFrameworksBuildPhase section */

/* Begin PBXGroup section */
\t\t{id_main_group} = {{
\t\t\tisa = PBXGroup;
\t\t\tchildren = (
\t\t\t\t{id_app_group} /* WorkApp */,
\t\t\t\t{id_tests_group} /* WorkAppTests */,
\t\t\t\t{id_products_group} /* Products */,
\t\t\t\t{id_frameworks_group} /* Frameworks */,
\t\t\t);
\t\t\tsourceTree = "<group>";
\t\t}};
\t\t{id_app_group} /* WorkApp */ = {{
\t\t\tisa = PBXGroup;
\t\t\tchildren = (
\t\t\t\t{id_app_fref} /* WorkApp.swift */,
\t\t\t);
\t\t\tpath = WorkApp;
\t\t\tsourceTree = "<group>";
\t\t}};
\t\t{id_tests_group} /* WorkAppTests */ = {{
\t\t\tisa = PBXGroup;
\t\t\tchildren = (
\t\t\t\t{id_tests_fref} /* WorkAppTests.swift */,
\t\t\t);
\t\t\tpath = WorkAppTests;
\t\t\tsourceTree = "<group>";
\t\t}};
\t\t{id_products_group} /* Products */ = {{
\t\t\tisa = PBXGroup;
\t\t\tchildren = (
\t\t\t\t{id_app_product} /* WorkApp.app */,
\t\t\t\t{id_tests_product} /* WorkAppTests.xctest */,
\t\t\t);
\t\t\tname = Products;
\t\t\tsourceTree = "<group>";
\t\t}};
\t\t{id_frameworks_group} /* Frameworks */ = {{
\t\t\tisa = PBXGroup;
\t\t\tchildren = (
\t\t\t);
\t\t\tname = Frameworks;
\t\t\tsourceTree = "<group>";
\t\t}};
/* End PBXGroup section */

/* Begin PBXNativeTarget section */
\t\t{id_app_target} /* WorkApp */ = {{
\t\t\tisa = PBXNativeTarget;
\t\t\tbuildConfigurationList = {id_app_cfg_list} /* Build configuration list for PBXNativeTarget "WorkApp" */;
\t\t\tbuildPhases = (
\t\t\t\t{id_app_sources_phase} /* Sources */,
\t\t\t\t{id_app_frameworks_phase} /* Frameworks */,
\t\t\t);
\t\t\tbuildRules = (
\t\t\t);
\t\t\tdependencies = (
\t\t\t);
\t\t\tname = WorkApp;
\t\t\tpackageProductDependencies = (
{chr(10).join(f"\t\t\t\t{app_pkg_dep_ids[name]} /* {name} */," for name, _ in all_products)}
\t\t\t);
\t\t\tproductName = WorkApp;
\t\t\tproductReference = {id_app_product} /* WorkApp.app */;
\t\t\tproductType = "com.apple.product-type.application";
\t\t}};
\t\t{id_tests_target} /* WorkAppTests */ = {{
\t\t\tisa = PBXNativeTarget;
\t\t\tbuildConfigurationList = {id_tests_cfg_list} /* Build configuration list for PBXNativeTarget "WorkAppTests" */;
\t\t\tbuildPhases = (
\t\t\t\t{id_tests_sources_phase} /* Sources */,
\t\t\t\t{id_tests_frameworks_phase} /* Frameworks */,
\t\t\t);
\t\t\tbuildRules = (
\t\t\t);
\t\t\tdependencies = (
\t\t\t\t{id_target_dep} /* PBXTargetDependency */,
\t\t\t);
\t\t\tname = WorkAppTests;
\t\t\tpackageProductDependencies = (
{chr(10).join(f"\t\t\t\t{tests_pkg_dep_ids[name]} /* {name} */," for name, _ in all_products)}
\t\t\t);
\t\t\tproductName = WorkAppTests;
\t\t\tproductReference = {id_tests_product} /* WorkAppTests.xctest */;
\t\t\tproductType = "com.apple.product-type.bundle.unit-test";
\t\t}};
/* End PBXNativeTarget section */

/* Begin PBXProject section */
\t\t{id_project} /* Project object */ = {{
\t\t\tisa = PBXProject;
\t\t\tattributes = {{
\t\t\t\tBuildIndependentTargetsInParallel = 1;
\t\t\t\tLastSwiftUpdateCheck = 2700;
\t\t\t\tLastUpgradeCheck = 2700;
\t\t\t}};
\t\t\tbuildConfigurationList = {id_proj_cfg_list} /* Build configuration list for PBXProject "WorkApp" */;
\t\t\tcompatibilityVersion = "Xcode 14.0";
\t\t\tdevelopmentRegion = en;
\t\t\thasScannedForEncodings = 0;
\t\t\tknownRegions = (
\t\t\t\ten,
\t\t\t\tBase,
\t\t\t);
\t\t\tmainGroup = {id_main_group};
\t\t\tpackageReferences = (
{proj_pkg_ref_list}
\t\t\t);
\t\t\tproductRefGroup = {id_products_group} /* Products */;
\t\t\tprojectDirPath = "";
\t\t\tprojectRoot = "";
\t\t\ttargets = (
\t\t\t\t{id_app_target} /* WorkApp */,
\t\t\t\t{id_tests_target} /* WorkAppTests */,
\t\t\t);
\t\t}};
/* End PBXProject section */

/* Begin PBXSourcesBuildPhase section */
\t\t{id_app_sources_phase} /* Sources */ = {{
\t\t\tisa = PBXSourcesBuildPhase;
\t\t\tbuildActionMask = 2147483647;
\t\t\tfiles = (
\t\t\t\t{id_app_bfile} /* WorkApp.swift in Sources */,
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t}};
\t\t{id_tests_sources_phase} /* Sources */ = {{
\t\t\tisa = PBXSourcesBuildPhase;
\t\t\tbuildActionMask = 2147483647;
\t\t\tfiles = (
\t\t\t\t{id_tests_bfile} /* WorkAppTests.swift in Sources */,
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t}};
/* End PBXSourcesBuildPhase section */

/* Begin PBXTargetDependency section */
\t\t{id_target_dep} /* PBXTargetDependency */ = {{
\t\t\tisa = PBXTargetDependency;
\t\t\ttarget = {id_app_target} /* WorkApp */;
\t\t\ttargetProxy = {id_container_proxy} /* PBXContainerItemProxy */;
\t\t}};
/* End PBXTargetDependency section */

/* Begin XCBuildConfiguration section */
\t\t{id_proj_cfg_debug} /* Debug */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {{
\t\t\t\tALWAYS_SEARCH_USER_PATHS = NO;
\t\t\t\tCLANG_ENABLE_MODULES = YES;
\t\t\t\tCODE_SIGN_IDENTITY = "-";
\t\t\t\tCOPY_PHASE_STRIP = NO;
\t\t\t\tDEBUG_INFORMATION_FORMAT = dwarf;
\t\t\t\tENABLE_STRICT_OBJC_MSGSEND = YES;
\t\t\t\tENABLE_TESTABILITY = YES;
\t\t\t\tIPHONEOS_DEPLOYMENT_TARGET = 26.0;
\t\t\t\tONLY_ACTIVE_ARCH = YES;
\t\t\t\tSDKROOT = iphoneos;
\t\t\t\tSUPPORTED_PLATFORMS = "iphoneos iphonesimulator";
\t\t\t\tSWIFT_ACTIVE_COMPILATION_CONDITIONS = "DEBUG $(inherited)";
\t\t\t\tSWIFT_OPTIMIZATION_LEVEL = "-Onone";
\t\t\t\tSWIFT_VERSION = 6.0;
\t\t\t}};
\t\t\tname = Debug;
\t\t}};
\t\t{id_proj_cfg_release} /* Release */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {{
\t\t\t\tALWAYS_SEARCH_USER_PATHS = NO;
\t\t\t\tCLANG_ENABLE_MODULES = YES;
\t\t\t\tCODE_SIGN_IDENTITY = "-";
\t\t\t\tCOPY_PHASE_STRIP = NO;
\t\t\t\tDEBUG_INFORMATION_FORMAT = "dwarf-with-dsym";
\t\t\t\tENABLE_STRICT_OBJC_MSGSEND = YES;
\t\t\t\tIPHONEOS_DEPLOYMENT_TARGET = 26.0;
\t\t\t\tSDKROOT = iphoneos;
\t\t\t\tSUPPORTED_PLATFORMS = "iphoneos iphonesimulator";
\t\t\t\tSWIFT_COMPILATION_MODE = wholemodule;
\t\t\t\tSWIFT_VERSION = 6.0;
\t\t\t}};
\t\t\tname = Release;
\t\t}};
\t\t{id_app_cfg_debug} /* Debug */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {{
\t\t\t\tGENERATE_INFOPLIST_FILE = YES;
\t\t\t\tINFOPLIST_KEY_UIApplicationSceneManifest_Generation = YES;
\t\t\t\tINFOPLIST_KEY_UILaunchScreen_Generation = YES;
\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER = com.example.WorkApp;
\t\t\t\tPRODUCT_NAME = "$(TARGET_NAME)";
\t\t\t\tTARGETED_DEVICE_FAMILY = "1,2";
\t\t\t}};
\t\t\tname = Debug;
\t\t}};
\t\t{id_app_cfg_release} /* Release */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {{
\t\t\t\tGENERATE_INFOPLIST_FILE = YES;
\t\t\t\tINFOPLIST_KEY_UIApplicationSceneManifest_Generation = YES;
\t\t\t\tINFOPLIST_KEY_UILaunchScreen_Generation = YES;
\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER = com.example.WorkApp;
\t\t\t\tPRODUCT_NAME = "$(TARGET_NAME)";
\t\t\t\tTARGETED_DEVICE_FAMILY = "1,2";
\t\t\t}};
\t\t\tname = Release;
\t\t}};
\t\t{id_tests_cfg_debug} /* Debug */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {{
\t\t\t\tBUNDLE_LOADER = "$(TEST_HOST)";
\t\t\t\tENABLE_TESTING_SEARCH_PATHS = YES;
\t\t\t\tGENERATE_INFOPLIST_FILE = YES;
\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER = com.example.WorkAppTests;
\t\t\t\tPRODUCT_NAME = "$(TARGET_NAME)";
\t\t\t\tTARGETED_DEVICE_FAMILY = "1,2";
\t\t\t\tTEST_HOST = "$(BUILT_PRODUCTS_DIR)/WorkApp.app/$(BUNDLE_EXECUTABLE_FOLDER_PATH)/WorkApp";
\t\t\t}};
\t\t\tname = Debug;
\t\t}};
\t\t{id_tests_cfg_release} /* Release */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {{
\t\t\t\tBUNDLE_LOADER = "$(TEST_HOST)";
\t\t\t\tENABLE_TESTING_SEARCH_PATHS = YES;
\t\t\t\tGENERATE_INFOPLIST_FILE = YES;
\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER = com.example.WorkAppTests;
\t\t\t\tPRODUCT_NAME = "$(TARGET_NAME)";
\t\t\t\tTARGETED_DEVICE_FAMILY = "1,2";
\t\t\t\tTEST_HOST = "$(BUILT_PRODUCTS_DIR)/WorkApp.app/$(BUNDLE_EXECUTABLE_FOLDER_PATH)/WorkApp";
\t\t\t}};
\t\t\tname = Release;
\t\t}};
/* End XCBuildConfiguration section */

/* Begin XCConfigurationList section */
\t\t{id_proj_cfg_list} /* Build configuration list for PBXProject "WorkApp" */ = {{
\t\t\tisa = XCConfigurationList;
\t\t\tbuildConfigurations = (
\t\t\t\t{id_proj_cfg_debug} /* Debug */,
\t\t\t\t{id_proj_cfg_release} /* Release */,
\t\t\t);
\t\t\tdefaultConfigurationIsVisible = 0;
\t\t\tdefaultConfigurationName = Debug;
\t\t}};
\t\t{id_app_cfg_list} /* Build configuration list for PBXNativeTarget "WorkApp" */ = {{
\t\t\tisa = XCConfigurationList;
\t\t\tbuildConfigurations = (
\t\t\t\t{id_app_cfg_debug} /* Debug */,
\t\t\t\t{id_app_cfg_release} /* Release */,
\t\t\t);
\t\t\tdefaultConfigurationIsVisible = 0;
\t\t\tdefaultConfigurationName = Debug;
\t\t}};
\t\t{id_tests_cfg_list} /* Build configuration list for PBXNativeTarget "WorkAppTests" */ = {{
\t\t\tisa = XCConfigurationList;
\t\t\tbuildConfigurations = (
\t\t\t\t{id_tests_cfg_debug} /* Debug */,
\t\t\t\t{id_tests_cfg_release} /* Release */,
\t\t\t);
\t\t\tdefaultConfigurationIsVisible = 0;
\t\t\tdefaultConfigurationName = Debug;
\t\t}};
/* End XCConfigurationList section */

/* Begin XCLocalSwiftPackageReference section */
{local_ref_entries}
/* End XCLocalSwiftPackageReference section */

/* Begin XCRemoteSwiftPackageReference section */
\t\t{id_remote_ref} /* XCRemoteSwiftPackageReference "remote-design-tokens" */ = {{
\t\t\tisa = XCRemoteSwiftPackageReference;
\t\t\trepositoryURL = "{remote_url}";
\t\t\trequirement = {{
\t\t\t\tkind = upToNextMajorVersion;
\t\t\t\tminimumVersion = 1.0.0;
\t\t\t}};
\t\t}};
/* End XCRemoteSwiftPackageReference section */

/* Begin XCSwiftPackageProductDependency section */
{chr(10).join(pkg_product_deps)}
/* End XCSwiftPackageProductDependency section */

\t}};
\trootObject = {id_project} /* Project object */;
}}
"""
    (proj_dir / "project.pbxproj").write_text(pbxproj)

    (main_repo / "WorkSmoke.xctestplan").write_text(
        json.dumps(
            {
                "configurations": [
                    {
                        "id": "11111111-2222-3333-4444-555555555555",
                        "name": "Configuration 1",
                        "options": {},
                    }
                ],
                "defaultOptions": {
                    "codeCoverage": False,
                },
                "testTargets": [
                    {
                        "target": {
                            "containerPath": "container:WorkApp.xcodeproj",
                            "identifier": id_tests_target,
                            "name": "WorkAppTests",
                        }
                    }
                ],
                "version": 1,
            },
            indent=2,
        )
        + "\n"
    )

    xcscheme = f"""<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion = "2700" version = "1.7">
   <BuildAction parallelizeBuildables = "YES" buildImplicitDependencies = "YES">
      <BuildActionEntries>
         <BuildActionEntry buildForTesting = "YES" buildForRunning = "YES" buildForProfiling = "YES" buildForArchiving = "YES" buildForAnalyzing = "YES">
            <BuildableReference BuildableIdentifier = "primary" BlueprintIdentifier = "{id_app_target}" BuildableName = "WorkApp.app" BlueprintName = "WorkApp" ReferencedContainer = "container:WorkApp.xcodeproj"/>
         </BuildActionEntry>
         <BuildActionEntry buildForTesting = "YES" buildForRunning = "NO" buildForProfiling = "NO" buildForArchiving = "NO" buildForAnalyzing = "NO">
            <BuildableReference BuildableIdentifier = "primary" BlueprintIdentifier = "{id_tests_target}" BuildableName = "WorkAppTests.xctest" BlueprintName = "WorkAppTests" ReferencedContainer = "container:WorkApp.xcodeproj"/>
         </BuildActionEntry>
      </BuildActionEntries>
   </BuildAction>
   <TestAction buildConfiguration = "Debug" selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB" shouldUseLaunchSchemeArgsEnv = "YES">
      <TestPlans>
         <TestPlanReference reference = "container:WorkSmoke.xctestplan" default = "YES"/>
      </TestPlans>
      <Testables>
         <TestableReference skipped = "NO">
            <BuildableReference BuildableIdentifier = "primary" BlueprintIdentifier = "{id_tests_target}" BuildableName = "WorkAppTests.xctest" BlueprintName = "WorkAppTests" ReferencedContainer = "container:WorkApp.xcodeproj"/>
         </TestableReference>
      </Testables>
   </TestAction>
   <LaunchAction buildConfiguration = "Debug" selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB" launchStyle = "0" useCustomWorkingDirectory = "NO" ignoresPersistentStateOnLaunch = "NO" debugDocumentVersioning = "YES" debugServiceExtension = "internal" allowLocationSimulation = "YES">
      <BuildableProductRunnable runnableDebuggingMode = "0">
         <BuildableReference BuildableIdentifier = "primary" BlueprintIdentifier = "{id_app_target}" BuildableName = "WorkApp.app" BlueprintName = "WorkApp" ReferencedContainer = "container:WorkApp.xcodeproj"/>
      </BuildableProductRunnable>
   </LaunchAction>
   <ArchiveAction buildConfiguration = "Release" revealArchiveInOrganizer = "YES"/>
</Scheme>
"""
    (schemes_dir / "WorkApp.xcscheme").write_text(xcscheme)

    run_cmd(["git", "init", "-b", "main"], cwd=main_repo).check_returncode()
    run_cmd(["git", "config", "user.email", "eval@example.com"], cwd=main_repo).check_returncode()
    run_cmd(["git", "config", "user.name", "Eval"], cwd=main_repo).check_returncode()
    run_cmd(["git", "add", "."], cwd=main_repo).check_returncode()
    run_cmd(["git", "commit", "-m", "initial multi-package WorkApp workspace"], cwd=main_repo).check_returncode()

    wt1 = base / "ws-wt-1"
    wt2 = base / "ws-wt-2"
    run_cmd(["git", "worktree", "add", "-b", "branch-1", str(wt1)], cwd=main_repo).check_returncode()
    run_cmd(["git", "worktree", "add", "-b", "branch-2", str(wt2)], cwd=main_repo).check_returncode()

    # Mutate 1 leaf file inside local package Packages/FeatureFeed in wt2
    (wt2 / "Packages" / "FeatureFeed" / "Sources" / "FeatureFeed" / "FeedModule000.swift").write_text(
        """import Foundation

public struct FeedModel000: Codable, Sendable, Equatable {
    public let id: Int
    public let tag: String

    public init(id: Int, tag: String) {
        self.id = id
        self.tag = tag
    }
}

public enum FeedModule000 {
    public static let weight: Int = 777

    public static func evaluate(seed: Int) -> Int {
        let m = FeedModel000(id: seed, tag: "feed-000-v2")
        return ((m.id + weight) & 0xFFFF)
    }
}
"""
    )
    run_cmd(["git", "add", "Packages/FeatureFeed/Sources/FeatureFeed/FeedModule000.swift"], cwd=wt2).check_returncode()
    run_cmd(["git", "commit", "-m", "mutate FeedModule000 inside local SPM package in wt2"], cwd=wt2).check_returncode()
    return main_repo, wt1, wt2
