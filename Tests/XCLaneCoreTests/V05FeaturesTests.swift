import Foundation
import SQLite3
import Testing
@testable import XCLaneCore
@testable import XCLaneMCP

private final class SlimmerMockSimctl: SimctlRunning, @unchecked Sendable {
    private let lock = NSLock()
    var devices: [SimctlDevice]
    var runtimes: [SimctlRuntime]
    var bootStatusValue: String = "Finished"
    var servicesByUDID: [String: [String]] = [:]
    private(set) var disabledCalls: [(udid: String, service: String)] = []
    private(set) var bootedUDIDs: [String] = []

    init(devices: [SimctlDevice], runtimes: [SimctlRuntime]) {
        self.devices = devices
        self.runtimes = runtimes
    }

    func listDevices() throws(XCLaneError) -> [SimctlDevice] {
        lock.lock()
        defer { lock.unlock() }
        return devices
    }

    func listRuntimes() throws(XCLaneError) -> [SimctlRuntime] {
        lock.lock()
        defer { lock.unlock() }
        return runtimes
    }

    func clone(udid: String, newName: String) throws(XCLaneError) -> String {
        lock.lock()
        defer { lock.unlock() }
        let newUDID = "SLIM-CLONE-\(UUID().uuidString.prefix(8))"
        devices.append(
            SimctlDevice(
                udid: newUDID,
                name: newName,
                state: "Shutdown",
                isAvailable: true,
                runtimeIdentifier: devices.first?.runtimeIdentifier ?? "com.apple.CoreSimulator.SimRuntime.iOS-27-0"
            )
        )
        return newUDID
    }

    func create(name: String, deviceTypeIdentifier: String, runtimeIdentifier: String) throws(XCLaneError) -> String {
        "CREATED-\(name)"
    }

    func boot(udid: String) throws(XCLaneError) {
        lock.lock()
        defer { lock.unlock() }
        bootedUDIDs.append(udid)
        if let idx = devices.firstIndex(where: { $0.udid == udid }) {
            let old = devices[idx]
            devices[idx] = SimctlDevice(
                udid: old.udid,
                name: old.name,
                state: "Booted",
                isAvailable: old.isAvailable,
                runtimeIdentifier: old.runtimeIdentifier,
                deviceTypeIdentifier: old.deviceTypeIdentifier
            )
        }
    }

    func shutdown(udid: String) throws(XCLaneError) {}

    func delete(udid: String) throws(XCLaneError) {
        lock.lock()
        defer { lock.unlock() }
        devices.removeAll { $0.udid == udid }
    }

    func bootStatus(udid: String) throws(XCLaneError) {}

    func listServices(udid: String) throws(XCLaneError) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return servicesByUDID[udid] ?? []
    }

    func disableService(udid: String, service: String) throws(XCLaneError) {
        lock.lock()
        defer { lock.unlock() }
        disabledCalls.append((udid, service))
    }
}

@Suite("v0.5.0 Optimization, PIF, Slimming, and Profiler Features", .serialized)
struct V05FeaturesTests {
    private func makeTempDir(_ label: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("xclane-v05-\(label)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("UserConfig decodes lanes and legacy slots keys cleanly")
    func userConfigDefaultsAndCompatibility() throws {
        let legacyJSON = #"{"slots": 4, "maxConcurrent": 2, "warmSlotWaitSeconds": 25, "slotIdleDays": 14}"#
        let decoded = try JSONDecoder().decode(UserConfig.self, from: Data(legacyJSON.utf8))
        #expect(decoded.slots == 4)
        #expect(decoded.warmSlotWaitSeconds == 25)
        #expect(decoded.slotIdleDays == 14)
        #expect(decoded.disableIndexStore == true)
        #expect(decoded.shareSDKCaches == true)
        #expect(decoded.singleArchSimulator == true)
        #expect(decoded.fastAgentMode == false)
        #expect(decoded.simPool.slimClones == false)

        let lanesJSON = #"{"lanes": 5, "maxConcurrent": 2, "warmLaneWaitSeconds": 45, "laneIdleDays": 10}"#
        let decodedLanes = try JSONDecoder().decode(UserConfig.self, from: Data(lanesJSON.utf8))
        #expect(decodedLanes.slots == 5)
        #expect(decodedLanes.warmSlotWaitSeconds == 45)
        #expect(decodedLanes.slotIdleDays == 10)

        let customJSON = """
        {
          "disableIndexStore": false,
          "shareSDKCaches": false,
          "singleArchSimulator": false,
          "fastAgentMode": true,
          "simPool": { "slimClones": true }
        }
        """
        let custom = try JSONDecoder().decode(UserConfig.self, from: Data(customJSON.utf8))
        #expect(custom.disableIndexStore == false)
        #expect(custom.shareSDKCaches == false)
        #expect(custom.singleArchSimulator == false)
        #expect(custom.fastAgentMode == true)
        #expect(custom.simPool.slimClones == true)
    }

    @Test("SharedCacheManager.injectOptimizationArgs applies defaults, fast-agent, overrides, and archive guard")
    func sharedCacheOptimizationInjection() throws {
        let root = try makeTempDir("opt-args")
        defer { try? FileManager.default.removeItem(at: root) }
        let cfg = UserConfig()

        let genericBuild = ["-project", "App.xcodeproj", "-scheme", "App", "-destination", "generic/platform=iOS Simulator", "build"]
        let defaultOut = SharedCacheManager.injectOptimizationArgs(
            into: genericBuild,
            root: root.path,
            config: cfg,
            createDirectories: false
        )
        #expect(defaultOut.contains("COMPILER_INDEX_STORE_ENABLE=NO"))
        #expect(defaultOut.contains { $0.hasPrefix("MODULE_CACHE_DIR=\(root.path)/shared-sdk/") })
        #expect(defaultOut.contains { $0.hasPrefix("SDK_STAT_CACHE_DIR=\(root.path)/shared-sdk/") })
        #expect(defaultOut.contains { $0.hasPrefix("SDK_EXPLICIT_MODULES_OUTPUT_PATH=\(root.path)/shared-sdk/") })
        #if arch(arm64)
        #expect(defaultOut.contains("ONLY_ACTIVE_ARCH=YES"))
        #expect(defaultOut.contains("ARCHS=arm64"))
        #endif

        // Fast-agent adds packaging/debug-info skips; indexStore=true restores index store
        let fastOut = SharedCacheManager.injectOptimizationArgs(
            into: genericBuild,
            root: root.path,
            config: cfg,
            enableIndexStore: true,
            disableSharedSDKCaches: true,
            fastAgent: true,
            createDirectories: false
        )
        #expect(!fastOut.contains("COMPILER_INDEX_STORE_ENABLE=NO"))
        #expect(!fastOut.contains { $0.hasPrefix("MODULE_CACHE_DIR=") })
        #expect(fastOut.contains("GCC_GENERATE_DEBUGGING_SYMBOLS=NO"))
        #expect(fastOut.contains("ENABLE_DEBUG_DYLIB=NO"))
        #expect(fastOut.contains("VALIDATE_PRODUCT=NO"))
        #expect(fastOut.contains("DONT_RUN_SWIFT_STDLIB_TOOL=YES"))

        // Caller explicit ONLY_ACTIVE_ARCH=NO must not be overwritten with ARCHS=arm64
        let explicitUniversal = genericBuild + ["ONLY_ACTIVE_ARCH=NO"]
        let respectedOut = SharedCacheManager.injectOptimizationArgs(
            into: explicitUniversal,
            root: root.path,
            config: cfg,
            createDirectories: false
        )
        #expect(!respectedOut.contains("ARCHS=arm64"))
        #expect(!respectedOut.contains("ONLY_ACTIVE_ARCH=YES"))

        // Release/maintenance/query actions must be left completely untouched
        for action in ["archive", "install", "exportArchive", "clean", "analyze", "-list", "-showBuildSettings"] {
            let untouched = SharedCacheManager.injectOptimizationArgs(
                into: ["-scheme", "App", action],
                root: root.path,
                config: cfg,
                fastAgent: true,
                createDirectories: false
            )
            #expect(untouched == ["-scheme", "App", action])
        }
    }

    @Test("SimulatorSlimmer disables safe background daemons while always protecting com.apple.gamed")
    func simulatorSlimmerProtectsGamedAndSlimsManagedOnly() async throws {
        let services: [String: Bool] = [
            "com.apple.posterboard": true,
            "com.apple.siri.inferenced": true,
            "com.apple.parsec-fbf": true,
            "com.apple.gamed": true,
            "com.apple.SpringBoard": true,
            "com.apple.assistant_service": false,
        ]
        let enabledNames = services.compactMap { $0.value ? $0.key : nil }
        let toDisable = SimulatorSlimmer.selectServicesToDisable(from: enabledNames)
        #expect(toDisable.contains("com.apple.posterboard"))
        #expect(toDisable.contains("com.apple.siri.inferenced"))
        #expect(toDisable.contains("com.apple.parsec-fbf"))
        #expect(!toDisable.contains("com.apple.gamed"))
        #expect(!toDisable.contains("com.apple.SpringBoard"))
        #expect(!toDisable.contains("com.apple.assistant_service"))

        // Managed simulator pool flow with mock simctl
        let root = try makeTempDir("slim-pool")
        defer { try? FileManager.default.removeItem(at: root) }
        let rt = SimctlRuntime(identifier: "com.apple.CoreSimulator.SimRuntime.iOS-27-0", name: "iOS 27.0", version: "27.0", platform: "iOS", isAvailable: true)
        let base = SimctlDevice(udid: "BASE-1", name: "iPhone 18 Pro", state: "Shutdown", isAvailable: true, runtimeIdentifier: rt.identifier)
        let mock = SlimmerMockSimctl(devices: [base], runtimes: [rt])

        let pool = SimulatorPool(
            root: root.path,
            config: SimPoolConfig(maxClones: 2, slimClones: true),
            simctl: mock
        )
        let lease = try await pool.lease(deviceName: "iPhone 18 Pro", label: "slim-test")
        let cloneUDID = lease.udid
        lease.release()

        mock.servicesByUDID[cloneUDID] = enabledNames
        let slimmed = try pool.slimManagedSimulators(udid: cloneUDID)
        #expect(slimmed.count == 1)
        #expect(slimmed[0].disabledServices.sorted() == [
            "com.apple.parsec-fbf",
            "com.apple.posterboard",
            "com.apple.siri.inferenced",
        ])
        #expect(!slimmed[0].disabledServices.contains("com.apple.gamed"))

        do {
            _ = try pool.slimManagedSimulators(udid: "BASE-1")
            Issue.record("Expected error when slimming unmanaged simulator UDID")
        } catch {
            #expect(error.code == .simulatorUnavailable)
        }
    }

    @Test("PIFGraph resolves direct and transitive affected test targets, doc skips, and fallback cases")
    func pifGraphResolution() throws {
        let root = try makeTempDir("pif")
        defer { try? FileManager.default.removeItem(at: root) }
        let slotSrc = root.appendingPathComponent("slot1/src")
        let dd = root.appendingPathComponent("slot1/dd")
        let pif = dd.appendingPathComponent("Build/Intermediates.noindex/XCBuildData/PIFCache")
        for sub in ["workspace", "project", "target"] {
            try FileManager.default.createDirectory(at: pif.appendingPathComponent(sub), withIntermediateDirectories: true)
        }
        try FileManager.default.createDirectory(at: slotSrc, withIntermediateDirectories: true)

        let wsJSON: [String: Any] = ["projects": ["PROJ-SIGN"]]
        let projJSON: [String: Any] = [
            "projectDirectory": slotSrc.path,
            "targets": ["T-CORE", "T-FEAT", "T-CORE-TESTS", "T-FEAT-TESTS"],
            "groupTree": [
                "type": "group",
                "path": "",
                "sourceTree": "<group>",
                "children": [
                    ["type": "file", "guid": "F-CORE", "path": "Core/Core.swift", "sourceTree": "<group>"],
                    ["type": "file", "guid": "F-FEAT", "path": "Feature/Feature.swift", "sourceTree": "<group>"],
                    ["type": "file", "guid": "F-CORE-T", "path": "CoreTests/CoreTests.swift", "sourceTree": "<group>"],
                    ["type": "file", "guid": "F-FEAT-T", "path": "FeatureTests/FeatureTests.swift", "sourceTree": "<group>"],
                ],
            ],
        ]
        func writeJSON(_ obj: Any, to url: URL) throws {
            let data = try JSONSerialization.data(withJSONObject: obj)
            try data.write(to: url)
        }
        try writeJSON(wsJSON, to: pif.appendingPathComponent("workspace/WS-json"))
        try writeJSON(projJSON, to: pif.appendingPathComponent("project/PROJ-SIGN-json"))

        try writeJSON([
            "guid": "T-CORE",
            "name": "CoreKit",
            "productTypeIdentifier": "com.apple.product-type.framework",
            "buildPhases": [["type": "com.apple.buildphase.sources", "buildFiles": [["fileReference": "F-CORE"]]]],
            "dependencies": [],
        ], to: pif.appendingPathComponent("target/T-CORE-json"))

        try writeJSON([
            "guid": "T-FEAT",
            "name": "FeatureKit",
            "productTypeIdentifier": "com.apple.product-type.framework",
            "buildPhases": [["type": "com.apple.buildphase.sources", "buildFiles": [["fileReference": "F-FEAT"]]]],
            "dependencies": [["guid": "T-CORE"]],
        ], to: pif.appendingPathComponent("target/T-FEAT-json"))

        try writeJSON([
            "guid": "T-CORE-TESTS",
            "name": "CoreKitTests",
            "productTypeIdentifier": "com.apple.product-type.bundle.unit-test",
            "buildPhases": [["type": "com.apple.buildphase.sources", "buildFiles": [["fileReference": "F-CORE-T"]]]],
            "dependencies": [["guid": "T-CORE"]],
        ], to: pif.appendingPathComponent("target/T-CORE-TESTS-json"))

        try writeJSON([
            "guid": "T-FEAT-TESTS",
            "name": "FeatureKitTests",
            "productTypeIdentifier": "com.apple.product-type.bundle.unit-test",
            "buildPhases": [["type": "com.apple.buildphase.sources", "buildFiles": [["fileReference": "F-FEAT-T"]]]],
            "dependencies": [["guid": "T-FEAT"]],
        ], to: pif.appendingPathComponent("target/T-FEAT-TESTS-json"))

        let graph = try #require(PIFGraph.load(from: dd.path, slotSrc: slotSrc.path))

        // Core.swift impacts CoreKitTests AND transitive dependent FeatureKitTests
        let coreImpact = graph.affectedTargets(forChangedPaths: ["Core/Core.swift"])
        #expect(!coreImpact.requiresFullTestFallback)
        #expect(coreImpact.affectedTestTargets == ["CoreKitTests", "FeatureKitTests"])

        // Feature.swift impacts only FeatureKitTests
        let featImpact = graph.affectedTargets(forChangedPaths: ["Feature/Feature.swift"])
        #expect(!featImpact.requiresFullTestFallback)
        #expect(featImpact.affectedTestTargets == ["FeatureKitTests"])

        // Docs-only change impacts 0 test targets
        let docsImpact = graph.affectedTargets(forChangedPaths: ["README.md", "docs/notes.txt"])
        #expect(!docsImpact.requiresFullTestFallback)
        #expect(docsImpact.affectedTestTargets.isEmpty)

        // Manifest or unmapped source file forces full test fallback
        let pbxImpact = graph.affectedTargets(forChangedPaths: ["BenchApp.xcodeproj/project.pbxproj"])
        #expect(pbxImpact.requiresFullTestFallback)
        let newSwiftImpact = graph.affectedTargets(forChangedPaths: ["Core/BrandNewFile.swift"])
        #expect(newSwiftImpact.requiresFullTestFallback)
        let entitlementsImpact = graph.affectedTargets(forChangedPaths: ["App/App.entitlements"])
        #expect(entitlementsImpact.requiresFullTestFallback)
    }

    @Test("GitClient.changedPaths captures dirty changes, baseRef diffs, initial commit nil fallback, and blocks flag injection")
    func gitClientChangedPaths() throws {
        let repo = try makeTempDir("git-changed")
        defer { try? FileManager.default.removeItem(at: repo) }

        try Data("a\n".utf8).write(to: repo.appendingPathComponent("A.swift"))
        try Data("b\n".utf8).write(to: repo.appendingPathComponent("B.swift"))
        _ = try ProcessRunner.runSync(executable: "git", arguments: ["init", "-b", "main"], cwd: repo.path)
        _ = try ProcessRunner.runSync(executable: "git", arguments: ["config", "user.email", "test@example.com"], cwd: repo.path)
        _ = try ProcessRunner.runSync(executable: "git", arguments: ["config", "user.name", "Test"], cwd: repo.path)
        _ = try ProcessRunner.runSync(executable: "git", arguments: ["add", "."], cwd: repo.path)
        _ = try ProcessRunner.runSync(executable: "git", arguments: ["commit", "-m", "initial"], cwd: repo.path)

        // Single-commit repo without baseRef or dirty files returns nil (full-test fallback)
        #expect(try GitClient.changedPaths(in: repo.path, baseRef: nil, currentDirty: []) == nil)

        let baseHead = try GitClient.headCommit(in: repo.path)
        try Data("a2\n".utf8).write(to: repo.appendingPathComponent("A.swift"))
        _ = try ProcessRunner.runSync(executable: "git", arguments: ["add", "A.swift"], cwd: repo.path)
        _ = try ProcessRunner.runSync(executable: "git", arguments: ["commit", "-m", "edit A"], cwd: repo.path)

        let paths = try GitClient.changedPaths(
            in: repo.path,
            baseRef: baseHead,
            currentDirty: ["C.swift"]
        )
        #expect(paths == Set(["A.swift", "C.swift"]))

        // Reject option-like refs and fail loudly on nonexistent baseRef instead of silently returning []
        do {
            _ = try GitClient.changedPaths(in: repo.path, baseRef: "--output=/tmp/pwn", currentDirty: [])
            Issue.record("Expected flag-like baseRef rejection")
        } catch {
            #expect(error.code == .usageError)
        }
        do {
            _ = try GitClient.changedPaths(in: repo.path, baseRef: "nonexistent-ref-xyz", currentDirty: [])
            Issue.record("Expected error for invalid baseRef")
        } catch {
            #expect(error.code == .syncFailed)
        }
    }

    @Test("DiagnosticParser extracts suite durations, TestTimingsStore applies EMA, and TestSharder balances by duration")
    func durationsTimingsAndWeightedSharding() throws {
        let log = """
        Test Case '-[AppTests.FastSuite testOne]' passed (0.060 seconds).
        Test Case '-[AppTests.SlowSuite testOne]' passed (12.450 seconds).
        ✔ Suite ModernSwiftSuite passed after 3.250 seconds.
        """
        let parsed = DiagnosticParser.parse(output: log)
        #expect(parsed.suiteDurations["AppTests/FastSuite"] == 0.06)
        #expect(parsed.suiteDurations["AppTests/SlowSuite"] == 12.45)
        #expect(parsed.suiteDurations["ModernSwiftSuite"] == 3.25)

        let temp = try makeTempDir("timings")
        defer { try? FileManager.default.removeItem(at: temp) }
        let storePath = temp.appendingPathComponent("test-timings.json").path
        TestTimingsStore.mergeAndSave(observed: ["SlowSuite": 10.0, "MedA": 4.0], to: storePath)
        TestTimingsStore.mergeAndSave(observed: ["SlowSuite": 20.0], to: storePath)
        let loaded = TestTimingsStore.load(from: storePath)
        // EMA: 0.7 * 20.0 + 0.3 * 10.0 = 17.0
        #expect(abs((loaded["SlowSuite"] ?? 0) - 17.0) < 0.001)

        // Duration-weighted LPT must pair SlowSuite (17s) on shard 0 alone while MedA(4)+MedB(4)+MedC(4)=12s go to shard 1
        let tests = [
            "AppTests/SlowSuite/testOnly()",
            "AppTests/MedA/test1()",
            "AppTests/MedB/test1()",
            "AppTests/MedC/test1()",
        ]
        let shards = TestSharder.partition(
            tests: tests,
            shardCount: 2,
            suiteDurations: ["SlowSuite": 17.0, "MedA": 4.0, "MedB": 4.0, "MedC": 4.0]
        )
        #expect(shards.count == 2)
        #expect(shards[0].suites == ["AppTests/SlowSuite"])
        #expect(Set(shards[1].suites) == Set(["AppTests/MedA", "AppTests/MedB", "AppTests/MedC"]))
    }

    @Test("BuildDBProfiler inspects synthetic SQLite build.db and Housekeeping protects shared-sdk + prunes stale xcbuilddata")
    func buildDBProfilerAndHousekeeping() throws {
        let root = try makeTempDir("profiler")
        defer { try? FileManager.default.removeItem(at: root) }

        let dd = root.appendingPathComponent("slot1-dd")
        let xcbd = dd.appendingPathComponent("Build/Intermediates.noindex/XCBuildData")
        try FileManager.default.createDirectory(at: xcbd, withIntermediateDirectories: true)

        let dbPath = xcbd.appendingPathComponent("build.db").path
        var db: OpaquePointer?
        #expect(sqlite3_open(dbPath, &db) == SQLITE_OK)
        let schemaSQL = """
            CREATE TABLE info (iteration INTEGER);
            INSERT INTO info (iteration) VALUES (3);
            CREATE TABLE key_names (id INTEGER PRIMARY KEY, key BLOB);
            CREATE TABLE rule_results (key_id INTEGER, value BLOB, built_at INTEGER, computed_at INTEGER, start REAL, end REAL);
            INSERT INTO key_names (id, key) VALUES (1, CAST('Tcompile App.swift' AS BLOB));
            INSERT INTO key_names (id, key) VALUES (2, CAST('TValidateEmbeddedBinary App.app' AS BLOB));
            INSERT INTO rule_results VALUES (1, X'00', 3, 3, 1.0, 4.25);
            INSERT INTO rule_results VALUES (2, X'00', 3, 3, 4.25, 6.00);
            INSERT INTO rule_results VALUES (2, X'00', 2, 2, 0.0, 9.0);
        """
        var errMsg: UnsafeMutablePointer<CChar>?
        let execRC = sqlite3_exec(db, schemaSQL, nil, nil, &errMsg)
        if let errMsg { sqlite3_free(errMsg) }
        sqlite3_close(db)
        #expect(execRC == SQLITE_OK)

        // Create two .xcbuilddata dirs; make active older on disk so build-state.plist must be what protects it
        let oldXCBD = xcbd.appendingPathComponent("old-hash.xcbuilddata")
        let activeXCBD = xcbd.appendingPathComponent("active-hash.xcbuilddata")
        try FileManager.default.createDirectory(at: activeXCBD, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: oldXCBD, withIntermediateDirectories: true)
        try Data(repeating: 0xBB, count: 4096).write(to: activeXCBD.appendingPathComponent("manifest.bin"))
        try Data(repeating: 0xAA, count: 8192).write(to: oldXCBD.appendingPathComponent("manifest.bin"))
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000)], ofItemAtPath: activeXCBD.path)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 2_000_000)], ofItemAtPath: oldXCBD.path)
        let plistData = try PropertyListSerialization.data(
            fromPropertyList: ["lastBuildDescriptionID": "active-hash"],
            format: .xml,
            options: 0
        )
        try plistData.write(to: xcbd.appendingPathComponent("build-state.plist"))

        let report = try #require(BuildDBProfiler.profile(slotNumber: 1, derivedDataPath: dd.path))
        #expect(report.iteration == 3)
        #expect(report.totalRules == 3)
        #expect(report.tasksInLatestIteration == 2)
        #expect(report.xcbuilddataCount == 2)
        #expect(report.reclaimableXCBuildDataBytes > 0)
        #expect(report.topSlowestTasks.count == 2)
        #expect(report.topSlowestTasks[0].task.contains("compile App.swift"))
        #expect(report.topSlowestTasks[0].durationSeconds == 3.25)
        #expect(report.recommendations.contains { $0.contains("--fast-agent") })
        #expect(report.recommendations.contains { $0.contains("lanes prune") })

        // Pruning stale .xcbuilddata preserves active-hash.xcbuilddata and removes old-hash.xcbuilddata
        let pruneRes = Housekeeping.pruneStaleXCBuildData(in: dd.path)
        #expect(pruneRes.prunedCount == 1)
        #expect(pruneRes.reclaimedBytes > 0)
        #expect(!FileManager.default.fileExists(atPath: oldXCBD.path))
        #expect(FileManager.default.fileExists(atPath: activeXCBD.path))

        // Housekeeping must protect shared-sdk from orphan repo removal
        let sharedSDKDir = URL(fileURLWithPath: XCLaneLayout.sharedSDKCachesDir(root: root.path))
        try FileManager.default.createDirectory(at: sharedSDKDir, withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: sharedSDKDir.appendingPathComponent("marker.txt"))
        _ = Housekeeping.sweepIfDue(root: root.path, config: UserConfig(), force: true)
        #expect(FileManager.default.fileExists(atPath: sharedSDKDir.appendingPathComponent("marker.txt").path))
    }

    @Test("MCP server exposes v0.5.0 version, schemas, doctor profile, and sim slim error handling")
    func mcpServerV05Surface() async throws {
        let tempDir = try makeTempDir("mcp-v05")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        var env = ProcessInfo.processInfo.environment
        env["XCLANE_HOME"] = tempDir.appendingPathComponent("home").path
        env["XCLANE_CONFIG"] = tempDir.appendingPathComponent("config.json").path
        let server = XCLaneMCPServer(env: env, home: tempDir.path, defaultCwd: tempDir.path)

        let initReq = #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}"#
        let initResp = try #require(await server.handleLine(initReq))
        let initVal = try JSONDecoder().decode(JSONValue.self, from: Data(initResp.utf8)).objectValue
        let serverVersion = initVal?["result"]?.objectValue?["serverInfo"]?.objectValue?["version"]?.stringValue
        #expect(serverVersion == "0.7.0")

        let listReq = #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#
        let listResp = try #require(await server.handleLine(listReq))
        #expect(listResp.contains("\"fastAgent\""))
        #expect(listResp.contains("\"affected\""))
        #expect(listResp.contains("\"affectedBase\""))
        #expect(listResp.contains("\"indexStore\""))
        #expect(listResp.contains("\"noSharedSDKCaches\""))
        #expect(listResp.contains("\"profile\""))
        #expect(listResp.contains("list, prune, or slim"))

        let docReq = #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"xclane_doctor","arguments":{"profile":true}}}"#
        let docResp = try #require(await server.handleLine(docReq))
        #expect(docResp.contains("build_profile"))

        let slimBadReq = #"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"xclane_sim","arguments":{"action":"slim","udid":"../bad"}}}"#
        let slimBadResp = try #require(await server.handleLine(slimBadReq))
        let slimObj = try JSONDecoder().decode(JSONValue.self, from: Data(slimBadResp.utf8)).objectValue
        #expect(slimObj?["result"]?.objectValue?["isError"] == .bool(true))
    }
}
