import Darwin
import Foundation
import Testing
@testable import XCLaneCore

@Suite("v0.5.1 Handover Retest Fixes", .serialized)
struct V052RetestFixesTests {
    private func makeTempDir(_ label: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("xclane-retest-\(label)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeGitRepo(at dir: URL) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("let x = 1\n".utf8).write(to: dir.appendingPathComponent("App.swift"))
        _ = try ProcessRunner.runSync(executable: "git", arguments: ["init", "-b", "main"], cwd: dir.path)
        _ = try ProcessRunner.runSync(executable: "git", arguments: ["config", "user.email", "test@example.com"], cwd: dir.path)
        _ = try ProcessRunner.runSync(executable: "git", arguments: ["config", "user.name", "Test"], cwd: dir.path)
        _ = try ProcessRunner.runSync(executable: "git", arguments: ["add", "."], cwd: dir.path)
        _ = try ProcessRunner.runSync(executable: "git", arguments: ["commit", "-m", "init"], cwd: dir.path)
    }

    private func installXcodebuildStub(in binDir: URL, logPath: URL, sleepSeconds: String? = nil) throws {
        try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
        let stubPath = binDir.appendingPathComponent("xcodebuild")
        let sleepLine = sleepSeconds.map { "sleep \($0)\n" } ?? ""
        let script = """
        #!/bin/sh
        printf '%s|%s\\n' "${XCLANE_SLOT:-0}" "$*" >> "\(logPath.path)"
        \(sleepLine)echo "** BUILD SUCCEEDED **"
        exit 0
        """
        try Data(script.utf8).write(to: stubPath)
        _ = Darwin.chmod(stubPath.path, 0o755)
    }

    // MARK: - Change 1: Safe CAS Sweep + cacheReset + Signal Grace Period

    @Test("CAS between 1x and 2x stays intact across sweep; >2x resets and sets cacheReset=true")
    func compilationCacheSweepAndCacheResetReporting() async throws {
        let tempDir = try makeTempDir("cas-sweep")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let rootDir = tempDir.appendingPathComponent("xclane-root")
        let repoDir = tempDir.appendingPathComponent("repo")
        try makeGitRepo(at: repoDir)

        let binDir = tempDir.appendingPathComponent("bin")
        let logPath = tempDir.appendingPathComponent("xb.log")
        try installXcodebuildStub(in: binDir, logPath: logPath)

        var rawEnv = ProcessInfo.processInfo.environment
        rawEnv["PATH"] = "\(binDir.path):\(rawEnv["PATH"] ?? "/usr/bin:/bin")"

        let repo = try GitClient.resolveRepo(from: repoDir.path, root: rootDir.path)
        Housekeeping.recordRepo(repo)
        let casDir = URL(fileURLWithPath: repo.compilationCacheDir)
        try FileManager.default.createDirectory(at: casDir, withIntermediateDirectories: true)

        let payload = Data(repeating: 0x5A, count: 1_250_000)
        let blob1 = casDir.appendingPathComponent("cas-1.bin")
        try payload.write(to: blob1)

        let coordinator = SlotCoordinator(
            root: rootDir.path,
            config: UserConfig(slots: 1, maxConcurrent: 1, yieldToXcodeGUI: false, compilationCacheLimitMB: 1),
            configPath: tempDir.appendingPathComponent("config.json").path
        )

        // 1.25 MB vs 1 MB limit -> sweep keeps CAS intact and cacheReset is nil
        let msgs1 = LockedStrings()
        let sum1 = try await coordinator.runXcodebuild(
            XcodeBuildRunRequest(
                args: ["-scheme", "AppScheme", "build"],
                cwd: repoDir.path,
                noYield: true,
                forceCache: true,
                rawEnv: rawEnv
            ),
            onStdout: { _ in },
            onStderr: { _ in },
            onStatus: { msgs1.append($0) }
        )
        #expect(sum1.ok)
        #expect(sum1.cacheReset == nil)
        #expect(FileManager.default.fileExists(atPath: blob1.path))

        // Add another 1.25 MB (> 2 MB = 2x limit) and clear .swept stamp so next build sweeps
        let blob2 = casDir.appendingPathComponent("cas-2.bin")
        try payload.write(to: blob2)
        try? FileManager.default.removeItem(atPath: XCLaneLayout.sweptStampPath(root: rootDir.path))

        let msgs2 = LockedStrings()
        let sum2 = try await coordinator.runXcodebuild(
            XcodeBuildRunRequest(
                args: ["-scheme", "AppScheme", "build"],
                cwd: repoDir.path,
                noYield: true,
                forceCache: true,
                rawEnv: rawEnv
            ),
            onStdout: { _ in },
            onStderr: { _ in },
            onStatus: { msgs2.append($0) }
        )
        #expect(sum2.ok)
        #expect(sum2.cacheReset == true)
        #expect(msgs2.snapshot().contains { $0.contains("Housekeeping reset oversized shared compilation cache") })
        #expect(!FileManager.default.fileExists(atPath: blob1.path))
        #expect(!FileManager.default.fileExists(atPath: blob2.path))
    }

    @Test("ProcessRunner gives child a SIGTERM grace period to flush before escalating")
    func signalGracePeriodLetsChildFlushBeforeExit() async throws {
        let tempDir = try makeTempDir("sig-grace")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let marker = tempDir.appendingPathComponent("flushed.txt")
        let script = """
        trap 'sleep 0.35; echo flushed > "\(marker.path)"; exit 0' TERM
        echo ready
        while true; do sleep 0.1; done
        """

        let readyFlag = LockedFlag()
        let task = Task {
            try await ProcessRunner.runStreaming(
                argv: ["/bin/sh", "-c", script],
                cwd: tempDir.path,
                env: ProcessInfo.processInfo.environment,
                forwardSignals: false,
                signalGracePeriodSeconds: 2.0,
                onMappedLine: { line in
                    if line == "ready" {
                        readyFlag.set()
                    }
                },
                onStdout: { _ in },
                onStderr: { _ in }
            )
        }

        let deadline = Date().addingTimeInterval(5.0)
        while !readyFlag.get() && Date() < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(readyFlag.get())

        task.cancel()
        let output = try await task.value
        #expect(output.exitCode == 0)
        let written = try String(contentsOf: marker, encoding: .utf8)
        #expect(written.trimmingCharacters(in: .whitespacesAndNewlines) == "flushed")
    }

    // MARK: - Change 2: Busy Warm Slot Waiting & Fallback

    @Test("Busy warm slot waits and reuses slot within warmSlotWaitSeconds, or falls back with warning when exceeded")
    func busyWarmSlotWaitsOrFallsBack() async throws {
        let tempDir = try makeTempDir("warm-wait")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let rootDir = tempDir.appendingPathComponent("xclane-root")
        let repoMain = tempDir.appendingPathComponent("repo")
        let wtA = tempDir.appendingPathComponent("wt-a")
        let wtB = tempDir.appendingPathComponent("wt-b")
        try makeGitRepo(at: repoMain)
        _ = try ProcessRunner.runSync(executable: "git", arguments: ["worktree", "add", "-b", "branch-a", wtA.path], cwd: repoMain.path)
        _ = try ProcessRunner.runSync(executable: "git", arguments: ["worktree", "add", "-b", "branch-b", wtB.path], cwd: repoMain.path)

        let binDir = tempDir.appendingPathComponent("bin")
        let logPath = tempDir.appendingPathComponent("xb.log")
        try installXcodebuildStub(in: binDir, logPath: logPath)

        var rawEnv = ProcessInfo.processInfo.environment
        rawEnv["PATH"] = "\(binDir.path):\(rawEnv["PATH"] ?? "/usr/bin:/bin")"

        // 1. Warm Slot 1 from wtA
        let coordWait = SlotCoordinator(
            root: rootDir.path,
            config: UserConfig(slots: 2, maxConcurrent: 2, warmSlotWaitSeconds: 5, yieldToXcodeGUI: false),
            configPath: tempDir.appendingPathComponent("config.json").path
        )
        let warm1 = try await coordWait.runXcodebuild(
            XcodeBuildRunRequest(args: ["-scheme", "AppScheme", "build"], cwd: wtA.path, noYield: true, rawEnv: rawEnv),
            onStdout: { _ in },
            onStderr: { _ in }
        )
        #expect(warm1.ok)
        #expect(warm1.slot == 1)

        // Hold Slot 1 for 0.5s; start same-flavor build from wtA -> waits for Slot 1 and reuses it
        async let hold1 = coordWait.runCommand(
            CommandRunRequest(command: ["/bin/sleep", "0.5"], cwd: wtA.path, requestedSlot: 1, noYield: true),
            onStdout: { _ in },
            onStderr: { _ in }
        )
        try await Task.sleep(for: .milliseconds(150))

        let waitMsgs = LockedStrings()
        let reused = try await coordWait.runXcodebuild(
            XcodeBuildRunRequest(args: ["-scheme", "AppScheme", "build"], cwd: wtA.path, noYield: true, rawEnv: rawEnv),
            onStdout: { _ in },
            onStderr: { _ in },
            onStatus: { waitMsgs.append($0) }
        )
        let holdRes1 = try await hold1
        #expect(holdRes1.ok)
        #expect(reused.ok)
        #expect(reused.slot == 1)
        #expect(waitMsgs.snapshot().contains { $0.contains("Waiting for warm lane 1") })

        // 2. Hold Slot 1 for 2.2s with warmSlotWaitSeconds=1 -> waits briefly, falls back to cold Slot 2 with warning
        let coordShort = SlotCoordinator(
            root: rootDir.path,
            config: UserConfig(slots: 2, maxConcurrent: 2, warmSlotWaitSeconds: 1, yieldToXcodeGUI: false),
            configPath: tempDir.appendingPathComponent("config.json").path
        )
        async let hold2 = coordShort.runCommand(
            CommandRunRequest(command: ["/bin/sleep", "2.2"], cwd: wtA.path, requestedSlot: 1, noYield: true),
            onStdout: { _ in },
            onStderr: { _ in }
        )
        try await Task.sleep(for: .milliseconds(150))

        let fallbackMsgs = LockedStrings()
        let fallback = try await coordShort.runXcodebuild(
            XcodeBuildRunRequest(args: ["-scheme", "AppScheme", "build"], cwd: wtA.path, noYield: true, rawEnv: rawEnv),
            onStdout: { _ in },
            onStderr: { _ in },
            onStatus: { fallbackMsgs.append($0) }
        )
        let holdRes2 = try await hold2
        #expect(holdRes2.ok)
        #expect(fallback.ok)
        #expect(fallback.slot == 2)
        #expect(fallbackMsgs.snapshot().contains { $0.contains("Lane 1 busy; using cold lane 2 (expect a full build)") })

        // 3. Parallel runCommand across wtA and wtB still executes concurrently on distinct slots
        let start = Date()
        async let runA = coordWait.runCommand(
            CommandRunRequest(command: ["/bin/sleep", "0.7"], cwd: wtA.path, noYield: true),
            onStdout: { _ in },
            onStderr: { _ in }
        )
        async let runB = coordWait.runCommand(
            CommandRunRequest(command: ["/bin/sleep", "0.7"], cwd: wtB.path, noYield: true),
            onStdout: { _ in },
            onStderr: { _ in }
        )
        let (resA, resB) = try await (runA, runB)
        let elapsed = Date().timeIntervalSince(start)
        #expect(resA.ok && resB.ok)
        #expect(resA.slot != resB.slot)
        #expect(elapsed < 1.3)
    }

    // MARK: - Change 3: Removed Linked Worktrees

    @Test("Removed linked worktree shows sourceMissing, detaches on sweep (<24h), and clears DerivedData (>24h)")
    func removedLinkedWorktreeLifecycle() async throws {
        let tempDir = try makeTempDir("removed-wt")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let rootDir = tempDir.appendingPathComponent("xclane-root")
        let repoMain = tempDir.appendingPathComponent("repo")
        let wtB = tempDir.appendingPathComponent("wt-b")
        try makeGitRepo(at: repoMain)
        _ = try ProcessRunner.runSync(executable: "git", arguments: ["worktree", "add", "-b", "branch-b", wtB.path], cwd: repoMain.path)

        let binDir = tempDir.appendingPathComponent("bin")
        let logPath = tempDir.appendingPathComponent("xb.log")
        try installXcodebuildStub(in: binDir, logPath: logPath)

        var rawEnv = ProcessInfo.processInfo.environment
        rawEnv["PATH"] = "\(binDir.path):\(rawEnv["PATH"] ?? "/usr/bin:/bin")"

        let config = UserConfig(slots: 2, maxConcurrent: 2, yieldToXcodeGUI: false, slotIdleDays: 30)
        let coordinator = SlotCoordinator(root: rootDir.path, config: config)

        let build = try await coordinator.runXcodebuild(
            XcodeBuildRunRequest(args: ["-scheme", "AppScheme", "build"], cwd: wtB.path, noYield: true, rawEnv: rawEnv),
            onStdout: { _ in },
            onStderr: { _ in }
        )
        #expect(build.ok)
        #expect(build.slot == 1)

        let repo = try GitClient.resolveRepo(from: repoMain.path, root: rootDir.path)
        let slot1 = repo.slotPaths(1)
        try FileManager.default.createDirectory(atPath: slot1.derivedData, withIntermediateDirectories: true)
        let ddMarker = URL(fileURLWithPath: slot1.derivedData).appendingPathComponent("BuildMarker.txt")
        try Data("warm".utf8).write(to: ddMarker)

        // Remove linked worktree
        _ = try ProcessRunner.runSync(executable: "git", arguments: ["worktree", "remove", "--force", wtB.path], cwd: repoMain.path)

        let beforeSweep = try coordinator.listSlots(from: repoMain.path)
        let infoBefore = try #require(beforeSweep.first(where: { $0.slot == 1 }))
        #expect(infoBefore.sourceMissing == true)

        // Sweep < 24h: detaches source (free for any worktree) while preserving DerivedData
        let now = Date()
        let report1 = try #require(Housekeeping.sweepIfDue(root: rootDir.path, config: config, force: true, now: now))
        #expect(report1.releasedOrphanSlots.count == 1)
        #expect(report1.prunedDerivedDataSlots.isEmpty)

        let afterDetach = SlotState.loadMetadata(from: slot1.state)
        #expect(afterDetach.source == nil)
        #expect(FileManager.default.fileExists(atPath: ddMarker.path))

        // Sweep > 24h: clears DerivedData and resets buildFlavor
        let report2 = try #require(
            Housekeeping.sweepIfDue(
                root: rootDir.path,
                config: config,
                force: true,
                now: now.addingTimeInterval(25 * 3600)
            )
        )
        #expect(report2.prunedDerivedDataSlots.count == 1)
        #expect(!FileManager.default.fileExists(atPath: slot1.derivedData))
        let afterClear = SlotState.loadMetadata(from: slot1.state)
        #expect(afterClear.buildFlavor == nil)
    }

    // MARK: - Change 4 & Change 5: Slot Status Distinction & Storage Breakdown

    @Test("SlotInfo distinguishes cold, synced (not built), and warm, and status --sizes accounts for full cache")
    func slotStatusDistinctionAndCompleteStorageBreakdown() async throws {
        let tempDir = try makeTempDir("status-sizes")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let rootDir = tempDir.appendingPathComponent("xclane-root")
        let repoMain = tempDir.appendingPathComponent("repo")
        try makeGitRepo(at: repoMain)

        let binDir = tempDir.appendingPathComponent("bin")
        let logPath = tempDir.appendingPathComponent("xb.log")
        try installXcodebuildStub(in: binDir, logPath: logPath)

        var rawEnv = ProcessInfo.processInfo.environment
        rawEnv["PATH"] = "\(binDir.path):\(rawEnv["PATH"] ?? "/usr/bin:/bin")"

        let coordinator = SlotCoordinator(
            root: rootDir.path,
            config: UserConfig(slots: 2, maxConcurrent: 2, yieldToXcodeGUI: false)
        )

        // Initially cold
        let initial = try coordinator.listSlots(from: repoMain.path)
        #expect(initial.allSatisfy { $0.status == "cold" })

        // runCommand-only -> synced, not built
        let runRes = try await coordinator.runCommand(
            CommandRunRequest(command: ["/usr/bin/true"], cwd: repoMain.path, noYield: true),
            onStdout: { _ in },
            onStderr: { _ in }
        )
        #expect(runRes.ok)
        let afterRun = try coordinator.listSlots(from: repoMain.path)
        let slot1AfterRun = try #require(afterRun.first(where: { $0.slot == runRes.slot }))
        #expect(slot1AfterRun.status == "synced")
        #expect(slot1AfterRun.buildFlavor == nil)
        #expect(slot1AfterRun.lastBuiltAtEpochMs == nil)

        // runXcodebuild -> warm with flavor, timestamp, commandSeconds, and cache mode
        let buildRes = try await coordinator.runXcodebuild(
            XcodeBuildRunRequest(args: ["-scheme", "AppScheme", "build"], cwd: repoMain.path, noYield: true, rawEnv: rawEnv),
            onStdout: { _ in },
            onStderr: { _ in }
        )
        #expect(buildRes.ok)
        let afterBuild = try coordinator.listSlots(from: repoMain.path)
        let slot1AfterBuild = try #require(afterBuild.first(where: { $0.slot == buildRes.slot }))
        #expect(slot1AfterBuild.status == "warm")
        #expect(slot1AfterBuild.buildFlavor?.scheme == "AppScheme")
        #expect(slot1AfterBuild.lastBuiltAtEpochMs != nil)
        #expect(slot1AfterBuild.lastCommandSeconds != nil)
        #expect(slot1AfterBuild.lastCacheEnabled == false)

        // Populate every cache directory under repo/cache and verify StorageBreakdown sums accurately
        let repo = try GitClient.resolveRepo(from: repoMain.path, root: rootDir.path)
        let fm = FileManager.default
        let payload = Data(repeating: 0x33, count: 8192)
        try fm.createDirectory(atPath: repo.compilationCacheDir, withIntermediateDirectories: true)
        try fm.createDirectory(atPath: repo.packageCacheDir, withIntermediateDirectories: true)
        try fm.createDirectory(atPath: repo.sourcePackagesSnapshotDir, withIntermediateDirectories: true)
        try fm.createDirectory(atPath: repo.dsymCacheDir, withIntermediateDirectories: true)
        try payload.write(to: URL(fileURLWithPath: repo.compilationCacheDir).appendingPathComponent("a.bin"))
        try payload.write(to: URL(fileURLWithPath: repo.packageCacheDir).appendingPathComponent("b.bin"))
        try payload.write(to: URL(fileURLWithPath: repo.sourcePackagesSnapshotDir).appendingPathComponent("c.bin"))
        try payload.write(to: URL(fileURLWithPath: repo.dsymCacheDir).appendingPathComponent("d.bin"))
        try payload.write(to: URL(fileURLWithPath: repo.cacheDir).appendingPathComponent("test-timings.json"))

        let report = await coordinator.status(from: repoMain.path, sizes: true)
        let storage = try #require(report.storage)
        #expect(storage.compilationCachePhysicalBytes > 0)
        #expect(storage.packageCachePhysicalBytes > 0)
        #expect(storage.sourcePackagesSnapshotPhysicalBytes > 0)
        #expect(storage.dsymCachePhysicalBytes > 0)
        #expect(storage.otherCachePhysicalBytes > 0)
        let breakdownSum = storage.compilationCachePhysicalBytes
            + storage.packageCachePhysicalBytes
            + storage.sourcePackagesSnapshotPhysicalBytes
            + storage.dsymCachePhysicalBytes
            + storage.otherCachePhysicalBytes
        #expect(breakdownSum == storage.cachePhysicalBytes)
    }

    // MARK: - Change 6: Cache Mode Slot Preference & Switch Warning

    @Test("Prefers slot matching requested cache mode and warns when cache mode switches in a slot")
    func prefersMatchingCacheModeAndWarnsOnSwitch() async throws {
        let tempDir = try makeTempDir("cache-mode")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let rootDir = tempDir.appendingPathComponent("xclane-root")
        let repoMain = tempDir.appendingPathComponent("repo")
        let wtB = tempDir.appendingPathComponent("wt-b")
        try makeGitRepo(at: repoMain)
        _ = try ProcessRunner.runSync(executable: "git", arguments: ["worktree", "add", "-b", "branch-b", wtB.path], cwd: repoMain.path)

        let binDir = tempDir.appendingPathComponent("bin")
        let logPath = tempDir.appendingPathComponent("xb.log")
        try installXcodebuildStub(in: binDir, logPath: logPath)

        var rawEnv = ProcessInfo.processInfo.environment
        rawEnv["PATH"] = "\(binDir.path):\(rawEnv["PATH"] ?? "/usr/bin:/bin")"

        let coordinator = SlotCoordinator(
            root: rootDir.path,
            config: UserConfig(slots: 2, maxConcurrent: 2, yieldToXcodeGUI: false)
        )

        // Slot 1 built in default mode from repoMain
        let b1 = try await coordinator.runXcodebuild(
            XcodeBuildRunRequest(args: ["-scheme", "AppScheme", "build"], cwd: repoMain.path, requestedSlot: 1, noYield: true, rawEnv: rawEnv),
            onStdout: { _ in },
            onStderr: { _ in }
        )
        #expect(b1.ok && b1.slot == 1)

        // Slot 2 built with --cache from wtB
        let b2 = try await coordinator.runXcodebuild(
            XcodeBuildRunRequest(args: ["-scheme", "AppScheme", "build"], cwd: wtB.path, requestedSlot: 2, noYield: true, forceCache: true, rawEnv: rawEnv),
            onStdout: { _ in },
            onStderr: { _ in }
        )
        #expect(b2.ok && b2.slot == 2)

        // From repoMain with --cache (no explicit slot): prefers Slot 2 (matching mode) over clobbering Slot 1
        let b3 = try await coordinator.runXcodebuild(
            XcodeBuildRunRequest(args: ["-scheme", "AppScheme", "build"], cwd: repoMain.path, noYield: true, forceCache: true, rawEnv: rawEnv),
            onStdout: { _ in },
            onStderr: { _ in }
        )
        #expect(b3.ok)
        #expect(b3.slot == 2)
        #expect(b3.flavorSwitched == false)

        // Forcing --cache onto default-mode Slot 1 emits cache-mode switch warning
        let switchMsgs = LockedStrings()
        let b4 = try await coordinator.runXcodebuild(
            XcodeBuildRunRequest(args: ["-scheme", "AppScheme", "build"], cwd: repoMain.path, requestedSlot: 1, noYield: true, forceCache: true, rawEnv: rawEnv),
            onStdout: { _ in },
            onStderr: { _ in },
            onStatus: { switchMsgs.append($0) }
        )
        #expect(b4.ok)
        #expect(b4.flavorSwitched == true)
        #expect(switchMsgs.snapshot().contains { $0.contains("switched cache mode (default -> --cache)") })
    }

    // MARK: - Review Remediation Tests

    @Test("Real llvm-cas cache between 1x and 2x retains cache hits after sweep")
    func realLlvmCasAbove1xLimitRetainsHitsAcrossSweep() throws {
        guard let xcrun = ProcessRunner.resolveExecutable("xcrun", env: ProcessInfo.processInfo.environment) else {
            return
        }
        let tempDir = try makeTempDir("real-cas")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let rootDir = tempDir.appendingPathComponent("xclane-root")
        let repoMain = tempDir.appendingPathComponent("repo")
        try makeGitRepo(at: repoMain)

        let repo = try GitClient.resolveRepo(from: repoMain.path, root: rootDir.path)
        Housekeeping.recordRepo(repo)

        // Generate 1.35 MB of pseudo-random data so APFS/CAS stores >1 MB (between 1x and 2x of 1 MB limit)
        var bytes = [UInt8](repeating: 0, count: 1_350_000)
        var state: UInt64 = 0x1234_5678_9ABC_DEF0
        for i in bytes.indices {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            bytes[i] = UInt8(truncatingIfNeeded: state >> 56)
        }
        let payloadPath = tempDir.appendingPathComponent("payload.bin").path
        try Data(bytes).write(to: URL(fileURLWithPath: payloadPath))

        let makeOut = try ProcessRunner.runSync(
            executable: xcrun,
            arguments: ["llvm-cas", "--cas=\(repo.compilationCacheDir)", "--make-blob", "--data=\(payloadPath)"]
        )
        guard makeOut.exitCode == 0 else {
            // Skip gracefully if toolchain lacks llvm-cas
            return
        }
        let casID = makeOut.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(casID.hasPrefix("llvmcas://"))

        let putOut = try ProcessRunner.runSync(
            executable: xcrun,
            arguments: ["llvm-cas", "--cas=\(repo.compilationCacheDir)", "--put-cache-key", casID, casID]
        )
        #expect(putOut.exitCode == 0)

        let sizeBefore = try #require(Housekeeping.directoryPhysicalSizeBytes(at: repo.compilationCacheDir))
        #expect(sizeBefore > 1_048_576)
        #expect(sizeBefore < 2 * 1_048_576)

        let report = try #require(
            Housekeeping.sweepIfDue(
                root: rootDir.path,
                config: UserConfig(compilationCacheLimitMB: 1),
                force: true
            )
        )
        #expect(report.compilationCacheReset == false)

        // Real CAS key lookup & blob read still succeed on the next build
        let getOut = try ProcessRunner.runSync(
            executable: xcrun,
            arguments: ["llvm-cas", "--cas=\(repo.compilationCacheDir)", "--get-cache-result", casID]
        )
        #expect(getOut.exitCode == 0)
        #expect(getOut.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == casID)
    }

    @Test("SignalRegistry forwards SIGTERM and waits grace period before escalating")
    func signalRegistryForwardsSIGTERMWithGracePeriod() async throws {
        let tempDir = try makeTempDir("sigreg-forward")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let marker = tempDir.appendingPathComponent("flushed.txt")
        let script = """
        trap 'sleep 0.35; echo flushed > "\(marker.path)"; exit 143' TERM
        echo ready
        while true; do sleep 0.1; done
        """

        let readyFlag = LockedFlag()
        let pidBox = LockedPIDBox()
        let task = Task {
            try await ProcessRunner.runStreaming(
                argv: ["/bin/sh", "-c", script],
                cwd: tempDir.path,
                env: ProcessInfo.processInfo.environment,
                forwardSignals: true,
                signalGracePeriodSeconds: 2.0,
                onSpawn: { pid in pidBox.set(pid) },
                onMappedLine: { line in
                    if line == "ready" {
                        readyFlag.set()
                    }
                },
                onStdout: { _ in },
                onStderr: { _ in }
            )
        }

        let deadline = Date().addingTimeInterval(5.0)
        while (!readyFlag.get() || pidBox.get() == nil) && Date() < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(readyFlag.get())
        let childPID = try #require(pidBox.get())

        ProcessRunner.simulateForwardedSignal(SIGTERM, forChildPID: childPID)
        let output = try await task.value
        #expect(output.terminatedBySignal == SIGTERM)
        let written = try String(contentsOf: marker, encoding: .utf8)
        #expect(written.trimmingCharacters(in: .whitespacesAndNewlines) == "flushed")
    }

    @Test("Busy matching-mode slot waits instead of clobbering free different-mode slot on same worktree")
    func busyMatchingModeSlotWaitsInsteadOfClobberingFreeDifferentModeSlot() async throws {
        let tempDir = try makeTempDir("tier2-wait")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let rootDir = tempDir.appendingPathComponent("xclane-root")
        let repoMain = tempDir.appendingPathComponent("repo")
        let wtB = tempDir.appendingPathComponent("wt-b")
        try makeGitRepo(at: repoMain)
        _ = try ProcessRunner.runSync(executable: "git", arguments: ["worktree", "add", "-b", "branch-b", wtB.path], cwd: repoMain.path)

        let binDir = tempDir.appendingPathComponent("bin")
        let logPath = tempDir.appendingPathComponent("xb.log")
        try installXcodebuildStub(in: binDir, logPath: logPath)

        var rawEnv = ProcessInfo.processInfo.environment
        rawEnv["PATH"] = "\(binDir.path):\(rawEnv["PATH"] ?? "/usr/bin:/bin")"

        let coordinator = SlotCoordinator(
            root: rootDir.path,
            config: UserConfig(slots: 2, maxConcurrent: 2, warmSlotWaitSeconds: 5, yieldToXcodeGUI: false)
        )

        // Slot 1: default mode (repoMain); Slot 2: --cache mode (wtB)
        let b1 = try await coordinator.runXcodebuild(
            XcodeBuildRunRequest(args: ["-scheme", "AppScheme", "build"], cwd: repoMain.path, requestedSlot: 1, noYield: true, rawEnv: rawEnv),
            onStdout: { _ in },
            onStderr: { _ in }
        )
        let b2 = try await coordinator.runXcodebuild(
            XcodeBuildRunRequest(args: ["-scheme", "AppScheme", "build"], cwd: wtB.path, requestedSlot: 2, noYield: true, forceCache: true, rawEnv: rawEnv),
            onStdout: { _ in },
            onStderr: { _ in }
        )
        #expect(b1.slot == 1 && b2.slot == 2)

        // Hold Slot 2 (--cache) for 0.5s while requesting --cache from repoMain -> waits for Slot 2 (Tier 1) rather than clobbering Slot 1 (Tier 2)
        async let hold2 = coordinator.runCommand(
            CommandRunRequest(command: ["/bin/sleep", "0.5"], cwd: wtB.path, requestedSlot: 2, noYield: true),
            onStdout: { _ in },
            onStderr: { _ in }
        )
        try await Task.sleep(for: .milliseconds(150))

        let msgs = LockedStrings()
        let b3 = try await coordinator.runXcodebuild(
            XcodeBuildRunRequest(args: ["-scheme", "AppScheme", "build"], cwd: repoMain.path, noYield: true, forceCache: true, rawEnv: rawEnv),
            onStdout: { _ in },
            onStderr: { _ in },
            onStatus: { msgs.append($0) }
        )
        let holdRes = try await hold2
        #expect(holdRes.ok)
        #expect(b3.ok)
        #expect(b3.slot == 2)
        #expect(b3.flavorSwitched == false)
        #expect(msgs.snapshot().contains { $0.contains("Waiting for warm lane 2") })
    }

    @Test("Early --affected zero-target skip leaves unbuilt slot synced rather than warm")
    func affectedZeroTargetsSkipDoesNotMarkUnbuiltSlotWarm() async throws {
        let tempDir = try makeTempDir("affected-unbuilt")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let rootDir = tempDir.appendingPathComponent("xclane-root")
        let repoMain = tempDir.appendingPathComponent("repo")
        try makeGitRepo(at: repoMain)
        try Data("let core = 1\n".utf8).write(to: repoMain.appendingPathComponent("Core.swift"))
        try Data("# Docs\n".utf8).write(to: repoMain.appendingPathComponent("README.md"))
        _ = try ProcessRunner.runSync(executable: "git", arguments: ["add", "."], cwd: repoMain.path)
        _ = try ProcessRunner.runSync(executable: "git", arguments: ["commit", "-m", "add core and docs"], cwd: repoMain.path)

        // Modify only README.md so --affected finds 0 impacted test targets
        try Data("# Docs updated\n".utf8).write(to: repoMain.appendingPathComponent("README.md"))

        let repo = try GitClient.resolveRepo(from: repoMain.path, root: rootDir.path)
        let slot2 = repo.slotPaths(2)
        let pif = URL(fileURLWithPath: slot2.derivedData).appendingPathComponent("Build/Intermediates.noindex/XCBuildData/PIFCache")
        for sub in ["workspace", "project", "target"] {
            try FileManager.default.createDirectory(at: pif.appendingPathComponent(sub), withIntermediateDirectories: true)
        }
        try FileManager.default.createDirectory(atPath: slot2.src, withIntermediateDirectories: true)
        func writeJSON(_ obj: Any, to url: URL) throws {
            try JSONSerialization.data(withJSONObject: obj).write(to: url)
        }
        try writeJSON(["projects": ["P1"]], to: pif.appendingPathComponent("workspace/WS-json"))
        try writeJSON([
            "projectDirectory": slot2.src,
            "targets": ["T-APP", "T-TESTS"],
            "groupTree": [
                "type": "group",
                "path": "",
                "sourceTree": "<group>",
                "children": [
                    ["type": "file", "guid": "F-CORE", "path": "Core.swift", "sourceTree": "<group>"],
                ],
            ],
        ], to: pif.appendingPathComponent("project/P1-json"))
        try writeJSON([
            "guid": "T-APP",
            "name": "App",
            "productTypeIdentifier": "com.apple.product-type.application",
            "buildPhases": [["type": "com.apple.buildphase.sources", "buildFiles": [["fileReference": "F-CORE"]]]],
            "dependencies": [],
        ], to: pif.appendingPathComponent("target/T-APP-json"))
        try writeJSON([
            "guid": "T-TESTS",
            "name": "AppTests",
            "productTypeIdentifier": "com.apple.product-type.bundle.unit-test",
            "buildPhases": [],
            "dependencies": [["guid": "T-APP"]],
        ], to: pif.appendingPathComponent("target/T-TESTS-json"))

        let coordinator = SlotCoordinator(
            root: rootDir.path,
            config: UserConfig(slots: 2, maxConcurrent: 2, yieldToXcodeGUI: false)
        )
        let summary = try await coordinator.runXcodebuild(
            XcodeBuildRunRequest(args: ["-scheme", "AppScheme", "test"], cwd: repoMain.path, requestedSlot: 1, noYield: true, affected: true),
            onStdout: { _ in },
            onStderr: { _ in }
        )
        #expect(summary.ok)
        #expect(summary.affectedTargets == [])

        let slots = try coordinator.listSlots(from: repoMain.path)
        let slot1 = try #require(slots.first(where: { $0.slot == 1 }))
        #expect(slot1.status == "synced")
        #expect(slot1.buildFlavor == nil)
    }

    @Test("Housekeeping preserves locked or live-source slots during orphan sweep")
    func housekeepingPreservesLockedAndLiveSlots() throws {
        let tempDir = try makeTempDir("hk-guard")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let rootDir = tempDir.appendingPathComponent("xclane-root")
        let repoMain = tempDir.appendingPathComponent("repo")
        try makeGitRepo(at: repoMain)

        let repo = try GitClient.resolveRepo(from: repoMain.path, root: rootDir.path)
        Housekeeping.recordRepo(repo)

        let slot1 = repo.slotPaths(1)
        let slot2 = repo.slotPaths(2)
        try FileManager.default.createDirectory(atPath: slot1.derivedData, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: slot2.derivedData, withIntermediateDirectories: true)
        let oldMs = Int64(Date().addingTimeInterval(-48 * 3600).timeIntervalSince1970 * 1000)

        // Slot 1 points to live repoMain -> must never be detached or cleared
        try SlotState(source: repoMain.path, head: "h1", usedAtEpochMs: oldMs).saveMetadata(to: slot1.state)
        // Slot 2 points to missing path, but is currently locked -> must be skipped
        try SlotState(source: "/nonexistent/deleted-wt", head: "h2", usedAtEpochMs: oldMs).saveMetadata(to: slot2.state)
        let held = try #require(KernelLock.tryAcquire(lockPath: slot2.lock, ownerPath: slot2.owner, label: "active"))
        defer { held.release() }

        let report = try #require(
            Housekeeping.sweepIfDue(root: rootDir.path, config: UserConfig(slots: 2, slotIdleDays: 30), force: true)
        )
        #expect(report.releasedOrphanSlots.isEmpty)
        #expect(report.prunedDerivedDataSlots.isEmpty)
        #expect(SlotState.loadMetadata(from: slot1.state).source == repoMain.path)
        #expect(SlotState.loadMetadata(from: slot2.state).source == "/nonexistent/deleted-wt")
        #expect(FileManager.default.fileExists(atPath: slot2.derivedData))
    }

    @Test("Failed first xcodebuild leaves slot synced rather than warm, and same-worktree runs run in parallel")
    func failedFirstBuildLeavesSyncedAndSameWorktreeRunsRunInParallel() async throws {
        let tempDir = try makeTempDir("fail-unwarm-and-run-par")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let rootDir = tempDir.appendingPathComponent("xclane-root")
        let repoMain = tempDir.appendingPathComponent("repo")
        try makeGitRepo(at: repoMain)

        let binDir = tempDir.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
        let failStub = binDir.appendingPathComponent("xcodebuild")
        try Data("#!/bin/sh\necho 'error: failed'\nexit 1\n".utf8).write(to: failStub)
        _ = Darwin.chmod(failStub.path, 0o755)

        var rawEnv = ProcessInfo.processInfo.environment
        rawEnv["PATH"] = "\(binDir.path):\(rawEnv["PATH"] ?? "/usr/bin:/bin")"

        let coordinator = SlotCoordinator(
            root: rootDir.path,
            config: UserConfig(slots: 2, maxConcurrent: 2, warmSlotWaitSeconds: 10, yieldToXcodeGUI: false)
        )

        // Failed first build leaves Slot 1 at status="synced", buildFlavor=nil
        let failed = try await coordinator.runXcodebuild(
            XcodeBuildRunRequest(args: ["-scheme", "AppScheme", "build"], cwd: repoMain.path, noYield: true, rawEnv: rawEnv),
            onStdout: { _ in },
            onStderr: { _ in }
        )
        #expect(!failed.ok)
        let slotsAfterFail = try coordinator.listSlots(from: repoMain.path)
        let s1 = try #require(slotsAfterFail.first(where: { $0.slot == failed.slot }))
        #expect(s1.status == "synced")
        #expect(s1.buildFlavor == nil)
        #expect(s1.lastBuiltAtEpochMs == nil)

        // Two concurrent `xclane run` invocations from the same worktree do not wait on each other
        let start = Date()
        async let r1 = coordinator.runCommand(
            CommandRunRequest(command: ["/bin/sleep", "0.7"], cwd: repoMain.path, noYield: true),
            onStdout: { _ in },
            onStderr: { _ in }
        )
        async let r2 = coordinator.runCommand(
            CommandRunRequest(command: ["/bin/sleep", "0.7"], cwd: repoMain.path, noYield: true),
            onStdout: { _ in },
            onStderr: { _ in }
        )
        let (res1, res2) = try await (r1, r2)
        let elapsed = Date().timeIntervalSince(start)
        #expect(res1.ok && res2.ok)
        #expect(res1.slot != res2.slot)
        #expect(elapsed < 1.3)
    }

    @Test("Explicit -clonedSourcePackagesDirPath skips SourcePackages bootstrap and offline skip flags")
    func explicitClonedSourcePackagesSkipsBootstrapAndOfflineFlags() async throws {
        let tempDir = try makeTempDir("explicit-sp")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let rootDir = tempDir.appendingPathComponent("xclane-root")
        let repoMain = tempDir.appendingPathComponent("repo")
        try makeGitRepo(at: repoMain)

        // Create a workspace Package.resolved so offline checks would trigger without the override
        let xcproj = repoMain.appendingPathComponent("App.xcodeproj/project.xcworkspace/xcshareddata/swiftpm")
        try FileManager.default.createDirectory(at: xcproj, withIntermediateDirectories: true)
        try Data(#"{"pins":[{"identity":"foo","state":{"revision":"abc123"}}],"version":2}"#.utf8)
            .write(to: xcproj.appendingPathComponent("Package.resolved"))
        _ = try ProcessRunner.runSync(executable: "git", arguments: ["add", "."], cwd: repoMain.path)
        _ = try ProcessRunner.runSync(executable: "git", arguments: ["commit", "-m", "add resolved"], cwd: repoMain.path)

        let repo = try GitClient.resolveRepo(from: repoMain.path, root: rootDir.path)
        let snapSP = URL(fileURLWithPath: repo.sourcePackagesSnapshotDir)
        for sub in ["repositories", "checkouts"] {
            try FileManager.default.createDirectory(at: snapSP.appendingPathComponent(sub), withIntermediateDirectories: true)
        }
        try Data("{}".utf8).write(to: snapSP.appendingPathComponent("workspace-state.json"))
        let snapMeta = #"{"sourceSlotSrc":"/tmp/a","sourceDerivedData":"/tmp/dd","createdAtEpochMs":1}"#
        try Data(snapMeta.utf8).write(to: URL(fileURLWithPath: repo.sourcePackagesSnapshotMetaPath))
        // Mark daily sweep as recent so sweepIfDue doesn't prune the synthetic 0-lane snapshot before bootstrap check runs
        try Data("\(Int64(Date().timeIntervalSince1970))\n".utf8)
            .write(to: URL(fileURLWithPath: XCLaneLayout.sweptStampPath(root: rootDir.path)))

        let binDir = tempDir.appendingPathComponent("bin")
        let logPath = tempDir.appendingPathComponent("xb.log")
        try installXcodebuildStub(in: binDir, logPath: logPath)

        var rawEnv = ProcessInfo.processInfo.environment
        rawEnv["PATH"] = "\(binDir.path):\(rawEnv["PATH"] ?? "/usr/bin:/bin")"

        let customSP = tempDir.appendingPathComponent("custom-sp").path
        let coordinator = SlotCoordinator(
            root: rootDir.path,
            config: UserConfig(slots: 1, maxConcurrent: 1, yieldToXcodeGUI: false)
        )
        let summary = try await coordinator.runXcodebuild(
            XcodeBuildRunRequest(
                args: ["-project", "App.xcodeproj", "-scheme", "App", "-clonedSourcePackagesDirPath", customSP, "build"],
                cwd: repoMain.path,
                noYield: true,
                rawEnv: rawEnv
            ),
            onStdout: { _ in },
            onStderr: { _ in }
        )
        #expect(summary.ok)

        let slot1SP = URL(fileURLWithPath: repo.slotPaths(1).derivedData).appendingPathComponent("SourcePackages")
        #expect(!FileManager.default.fileExists(atPath: slot1SP.path))

        let logged = try String(contentsOf: logPath, encoding: .utf8)
        #expect(logged.contains("-clonedSourcePackagesDirPath \(customSP)"))
        #expect(!logged.contains("-skipPackageUpdates"))
        #expect(!logged.contains("-onlyUsePackageVersionsFromResolvedFile"))
        #expect(SlotState.loadMetadata(from: repo.slotPaths(1).state).packageResolvedHash == nil)

        // When a lane already has a recorded packageResolvedHash and SourcePackages on disk,
        // an explicit -clonedSourcePackagesDirPath build must not overwrite packageResolvedHash or refresh the repo snapshot
        var seededState = SlotState.loadMetadata(from: repo.slotPaths(1).state)
        seededState.packageResolvedHash = "v2:old-hash"
        try seededState.saveMetadata(to: repo.slotPaths(1).state)
        try FileManager.default.createDirectory(
            at: slot1SP.appendingPathComponent("repositories"),
            withIntermediateDirectories: true
        )
        try Data("{}".utf8).write(to: slot1SP.appendingPathComponent("workspace-state.json"))

        let secondSummary = try await coordinator.runXcodebuild(
            XcodeBuildRunRequest(
                args: ["-project", "App.xcodeproj", "-scheme", "App", "-clonedSourcePackagesDirPath", customSP, "build"],
                cwd: repoMain.path,
                noYield: true,
                rawEnv: rawEnv
            ),
            onStdout: { _ in },
            onStderr: { _ in }
        )
        #expect(secondSummary.ok)
        #expect(SlotState.loadMetadata(from: repo.slotPaths(1).state).packageResolvedHash == "v2:old-hash")
        #expect((try? String(contentsOfFile: repo.sourcePackagesSnapshotMetaPath, encoding: .utf8)) == snapMeta)
    }
}

private final class LockedStrings: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []

    func append(_ value: String) {
        lock.lock()
        items.append(value)
        lock.unlock()
    }

    func snapshot() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return items
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    func set() {
        lock.lock()
        value = true
        lock.unlock()
    }

    func get() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

private final class LockedPIDBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Int32? = nil

    func set(_ pid: Int32) {
        lock.lock()
        value = pid
        lock.unlock()
    }

    func get() -> Int32? {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}
