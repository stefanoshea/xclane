import Foundation
import Testing
@testable import XCLaneCore

@Suite("SlotCoordinator Multi-Worktree Integration")
struct SlotCoordinatorIntegrationTests {
    private func makeMultiWorktreeFixture() throws -> (
        tempDir: URL,
        rootDir: URL,
        wtA: URL,
        wtB: URL,
        coordinator: SlotCoordinator
    ) {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("xclane-coord-int-\(UUID().uuidString)")
        let rootDir = tempDir.appendingPathComponent("xclane-root")
        let repoMain = tempDir.appendingPathComponent("repo-main")
        let wtA = tempDir.appendingPathComponent("wt-a")
        let wtB = tempDir.appendingPathComponent("wt-b")

        try FileManager.default.createDirectory(at: repoMain.appendingPathComponent("Sources"), withIntermediateDirectories: true)
        try Data("let a = 1\n".utf8).write(to: repoMain.appendingPathComponent("Sources/A.swift"))
        try Data("let b = 2\n".utf8).write(to: repoMain.appendingPathComponent("Sources/B.swift"))
        try Data("Secrets.xcconfig\n".utf8).write(to: repoMain.appendingPathComponent(".gitignore"))
        try Data("{\"sync\":{\"includeIgnored\":[\"Secrets.xcconfig\"]}}\n".utf8)
            .write(to: repoMain.appendingPathComponent(".xclane.json"))
        try Data("SECRET_FLAG = 1\n".utf8).write(to: repoMain.appendingPathComponent("Secrets.xcconfig"))

        _ = try ProcessRunner.runSync(executable: "git", arguments: ["init", "-b", "main"], cwd: repoMain.path)
        _ = try ProcessRunner.runSync(executable: "git", arguments: ["config", "user.email", "test@example.com"], cwd: repoMain.path)
        _ = try ProcessRunner.runSync(executable: "git", arguments: ["config", "user.name", "Test"], cwd: repoMain.path)
        _ = try ProcessRunner.runSync(executable: "git", arguments: ["add", ".gitignore", ".xclane.json", "Sources"], cwd: repoMain.path)
        _ = try ProcessRunner.runSync(executable: "git", arguments: ["commit", "-m", "initial"], cwd: repoMain.path)

        _ = try ProcessRunner.runSync(executable: "git", arguments: ["worktree", "add", "-b", "branch-a", wtA.path], cwd: repoMain.path)
        _ = try ProcessRunner.runSync(executable: "git", arguments: ["worktree", "add", "-b", "branch-b", wtB.path], cwd: repoMain.path)
        try Data("SECRET_FLAG = 1\n".utf8).write(to: wtA.appendingPathComponent("Secrets.xcconfig"))
        try Data("SECRET_FLAG = 1\n".utf8).write(to: wtB.appendingPathComponent("Secrets.xcconfig"))
        try Data("let a = 99\n".utf8).write(to: wtB.appendingPathComponent("Sources/A.swift"))
        _ = try ProcessRunner.runSync(executable: "git", arguments: ["add", "Sources/A.swift"], cwd: wtB.path)
        _ = try ProcessRunner.runSync(executable: "git", arguments: ["commit", "-m", "edit A in wtB"], cwd: wtB.path)

        let config = UserConfig(slots: 3, maxConcurrent: 2, yieldToXcodeGUI: false)
        let coordinator = SlotCoordinator(root: rootDir.path, config: config, configPath: tempDir.appendingPathComponent("config.json").path)
        return (tempDir, rootDir, wtA, wtB, coordinator)
    }

    @Test("runCommand mirrors ignored files, preserves unchanged mtimes, writes back, and removes slots")
    func multiWorktreeLifecycle() async throws {
        let (tempDir, _, wtA, wtB, coordinator) = try makeMultiWorktreeFixture()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // 1. Cold run in wtA mirrors tracked files + gitignored Secrets.xcconfig
        let r1 = try await coordinator.runCommand(
            CommandRunRequest(
                command: ["/bin/sh", "-c", "test -f Secrets.xcconfig && grep -q 'SECRET_FLAG = 1' Secrets.xcconfig"],
                cwd: wtA.path,
                noYield: true
            ),
            onStdout: { _ in },
            onStderr: { _ in }
        )
        #expect(r1.ok)
        #expect(r1.syncedFiles >= 1)
        let timings1 = try #require(r1.timings)
        let phaseSum = timings1.setupSeconds
            + timings1.acquireSeconds
            + timings1.checkoutSeconds
            + timings1.syncSeconds
            + timings1.prepareSeconds
            + timings1.bootstrapSeconds
            + timings1.commandSeconds
            + timings1.writeBackSeconds
            + timings1.finalizeSeconds
            + timings1.handoutSeconds
        #expect(abs(phaseSum - r1.durationSeconds) < 0.01)

        // 2. Repeat run in wtA has 0 synced files (stat hit)
        let r2 = try await coordinator.runCommand(
            CommandRunRequest(command: ["/usr/bin/true"], cwd: wtA.path, noYield: true),
            onStdout: { _ in },
            onStderr: { _ in }
        )
        #expect(r2.ok)
        #expect(r2.slot == r1.slot)
        #expect(r2.syncedFiles == 0)

        // 3. Switching to wtB on same slot only copies 1 changed file (A.swift) and writes back Created.txt
        let r3 = try await coordinator.runCommand(
            CommandRunRequest(
                command: ["/bin/sh", "-c", "echo built > Created.txt"],
                cwd: wtB.path,
                requestedSlot: r1.slot,
                noYield: true
            ),
            onStdout: { _ in },
            onStderr: { _ in }
        )
        #expect(r3.ok)
        #expect(r3.syncedFiles == 1)
        #expect(FileManager.default.fileExists(atPath: wtB.appendingPathComponent("Created.txt").path))
        #expect(!FileManager.default.fileExists(atPath: wtA.appendingPathComponent("Created.txt").path))

        // 4. Status and doctor checks work cleanly
        let stNoSizes = await coordinator.status(from: wtB.path, sizes: false)
        #expect(stNoSizes.storage == nil)

        let st = await coordinator.status(from: wtB.path, sizes: true)
        #expect(st.activePermits.isEmpty)
        #expect(st.slots.contains(where: { $0.slot == r1.slot && ($0.sizeBytes ?? 0) > 0 }))
        let storage = try #require(st.storage)
        #expect(storage.slotsPhysicalBytes > 0)
        #expect(storage.totalPhysicalBytes >= storage.slotsPhysicalBytes)

        let doc = await coordinator.doctor(from: wtB.path, checkEnv: true)
        #expect(doc.ok)

        // 5. Slot removal requires confirmation, then succeeds
        do {
            _ = try coordinator.removeSlots(from: wtB.path, slotNumber: nil, all: true, confirmed: false)
            Issue.record("Expected confirmationRequired")
        } catch {
            #expect(error.code == .confirmationRequired)
        }
        let removed = try coordinator.removeSlots(from: wtB.path, slotNumber: nil, all: true, confirmed: true)
        #expect(removed.contains(r1.slot))
    }

    @Test("concurrent runCommand across two worktrees selects distinct slots and releases all permits")
    func concurrentWorktreesUseDistinctSlots() async throws {
        let (tempDir, _, wtA, wtB, coordinator) = try makeMultiWorktreeFixture()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        async let sumA = coordinator.runCommand(
            CommandRunRequest(command: ["/bin/sleep", "0.6"], cwd: wtA.path, noYield: true),
            onStdout: { _ in },
            onStderr: { _ in }
        )
        async let sumB = coordinator.runCommand(
            CommandRunRequest(command: ["/bin/sleep", "0.6"], cwd: wtB.path, noYield: true),
            onStdout: { _ in },
            onStderr: { _ in }
        )

        let (resA, resB) = try await (sumA, sumB)
        #expect(resA.ok && resB.ok)
        #expect(resA.slot != resB.slot)

        let st = await coordinator.status(from: wtA.path, sizes: false)
        #expect(st.activePermits.isEmpty)
    }

    @Test("evaluateBuildMetadata tracks per-flavor warningsComplete and flavor switching")
    func evaluateBuildMetadataSemantics() {
        let appFlavor = BuildFlavor(
            scheme: "AppScheme",
            configuration: "Debug",
            destinationFamily: "iOS Simulator",
            actionClass: "build",
            keySettingsHash: "app"
        )
        let pkgFlavor = BuildFlavor(
            scheme: "SmallPkg",
            configuration: "Debug",
            destinationFamily: "iOS Simulator",
            actionClass: "build",
            keySettingsHash: "pkg"
        )

        // 1. Cold build of SmallPkg -> warningsComplete=true, not a flavor switch
        let cold = SlotCoordinator.evaluateBuildMetadata(
            isWarmSlot: false,
            actionClass: "build",
            previousFlavor: nil,
            currentFlavor: pkgFlavor,
            previousFlavorCompiledCount: nil,
            compiledSwiftFiles: 1
        )
        #expect(cold.warningsComplete)
        #expect(!cold.flavorSwitched)
        #expect(cold.previousFlavor == nil)

        // 2. First build of AppScheme in slot already used by SmallPkg -> full warnings + flavorSwitched=true
        let firstAppInWarmSlot = SlotCoordinator.evaluateBuildMetadata(
            isWarmSlot: true,
            actionClass: "build",
            previousFlavor: pkgFlavor,
            currentFlavor: appFlavor,
            previousFlavorCompiledCount: nil,
            compiledSwiftFiles: 10_200
        )
        #expect(firstAppInWarmSlot.warningsComplete)
        #expect(firstAppInWarmSlot.flavorSwitched)
        #expect(firstAppInWarmSlot.previousFlavor == pkgFlavor)

        // 3. Subsequent warm no-op build of AppScheme (0 vs 10_200) -> warningsComplete=false, same flavor
        let warmNoop = SlotCoordinator.evaluateBuildMetadata(
            isWarmSlot: true,
            actionClass: "build",
            previousFlavor: appFlavor,
            currentFlavor: appFlavor,
            previousFlavorCompiledCount: 10_200,
            compiledSwiftFiles: 0
        )
        #expect(!warmNoop.warningsComplete)
        #expect(!warmNoop.flavorSwitched)
        #expect(warmNoop.previousFlavor == nil)

        // 4. Subsequent warm full recompile of AppScheme (10_200 >= 10_200) -> warningsComplete=true
        let warmFull = SlotCoordinator.evaluateBuildMetadata(
            isWarmSlot: true,
            actionClass: "build",
            previousFlavor: appFlavor,
            currentFlavor: appFlavor,
            previousFlavorCompiledCount: 10_200,
            compiledSwiftFiles: 10_200
        )
        #expect(warmFull.warningsComplete)
    }

    @Test("runXcodebuild reports flavorSwitched=true when switching from --no-cache to cached build of the same scheme")
    func noCacheThenNormalReportsFlavorSwitched() async throws {
        let (tempDir, _, wtA, _, coordinator) = try makeMultiWorktreeFixture()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let binDir = tempDir.appendingPathComponent("stub-bin")
        try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
        let argsLog = tempDir.appendingPathComponent("xcodebuild-args.log")
        let stubPath = binDir.appendingPathComponent("xcodebuild")
        let stubScript = """
        #!/bin/sh
        printf '%s\\n' "$*" >> "\(argsLog.path)"
        echo "** BUILD SUCCEEDED **"
        exit 0
        """
        try Data(stubScript.utf8).write(to: stubPath)
        _ = Darwin.chmod(stubPath.path, 0o755)

        var rawEnv = ProcessInfo.processInfo.environment
        rawEnv["PATH"] = "\(binDir.path):\(rawEnv["PATH"] ?? "/usr/bin:/bin")"

        let buildArgs = ["-workspace", "App.xcworkspace", "-scheme", "App", "build"]

        // 1. --no-cache build -> flavorSwitched=false, stub receives COMPILATION_CACHE_ENABLE_CACHING=NO
        let r1 = try await coordinator.runXcodebuild(
            XcodeBuildRunRequest(args: buildArgs, cwd: wtA.path, noYield: true, noCache: true, rawEnv: rawEnv),
            onStdout: { _ in },
            onStderr: { _ in }
        )
        #expect(r1.ok)
        #expect(r1.flavorSwitched == false)
        #expect(r1.previousFlavor == nil)

        // 2. Cached build of the same scheme via forceCache -> reuses slot, reports flavorSwitched=true
        let r2 = try await coordinator.runXcodebuild(
            XcodeBuildRunRequest(args: buildArgs, cwd: wtA.path, noYield: true, noCache: false, forceCache: true, rawEnv: rawEnv),
            onStdout: { _ in },
            onStderr: { _ in }
        )
        #expect(r2.ok)
        #expect(r2.slot == r1.slot)
        #expect(r2.flavorSwitched == true)
        #expect(r2.previousFlavor?.scheme == "App")

        // 3. Repeat cached build -> flavorSwitched=false
        let r3 = try await coordinator.runXcodebuild(
            XcodeBuildRunRequest(args: buildArgs, cwd: wtA.path, noYield: true, noCache: false, forceCache: true, rawEnv: rawEnv),
            onStdout: { _ in },
            onStderr: { _ in }
        )
        #expect(r3.ok)
        #expect(r3.slot == r1.slot)
        #expect(r3.flavorSwitched == false)

        let recordedLines = try String(contentsOf: argsLog, encoding: .utf8)
            .split(whereSeparator: \.isNewline)
            .map(String.init)
        #expect(recordedLines.count == 3)
        #expect(recordedLines[0].contains("COMPILATION_CACHE_ENABLE_CACHING=NO"))
        #expect(recordedLines[1].contains("COMPILATION_CACHE_ENABLE_CACHING=YES"))
        #expect(recordedLines[2].contains("COMPILATION_CACHE_ENABLE_CACHING=YES"))
    }
}
