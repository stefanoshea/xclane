import Darwin
import Foundation
import Testing
@testable import XCLaneCore

@Suite("v0.8 Large-Repo Field Findings", .serialized)
struct V08FieldFindingsTests {
    private func makeTempDir(_ label: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("xclane-v08-\(label)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeGitRepo(at dir: URL) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("public let x = 1\n".utf8).write(to: dir.appendingPathComponent("App.swift"))
        _ = try ProcessRunner.runSync(executable: "git", arguments: ["init", "-b", "main"], cwd: dir.path)
        _ = try ProcessRunner.runSync(executable: "git", arguments: ["config", "user.email", "test@example.com"], cwd: dir.path)
        _ = try ProcessRunner.runSync(executable: "git", arguments: ["config", "user.name", "Test"], cwd: dir.path)
        _ = try ProcessRunner.runSync(executable: "git", arguments: ["add", "."], cwd: dir.path)
        _ = try ProcessRunner.runSync(executable: "git", arguments: ["commit", "-m", "init"], cwd: dir.path)
    }

    private static var repoRootURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    // MARK: - Finding 1: dSYM cache size cap & simulator dSYM skip

    @Test("Finding 1: dSYM cache enforces LRU size cap and reports removals in prune")
    func dsymCacheSizeCapAndLRUPrune() throws {
        let dir = try makeTempDir("dsym-cap")
        defer { try? FileManager.default.removeItem(at: dir) }

        let rootDir = dir.appendingPathComponent("xclane-root")
        let mainRepo = dir.appendingPathComponent("repo")
        try makeGitRepo(at: mainRepo)
        let repo = try GitClient.resolveRepo(from: mainRepo.path, root: rootDir.path)
        Housekeeping.recordRepo(repo)

        let fm = FileManager.default
        try fm.createDirectory(atPath: repo.dsymCacheDir, withIntermediateDirectories: true)

        let now = Date()
        let chunk = Data(repeating: 0x42, count: 600_000) // ~0.6 MB per dSYM -> 6 dSYMs = ~3.6 MB
        let externalProducts = dir.appendingPathComponent("external-products")
        try fm.createDirectory(at: externalProducts, withIntermediateDirectories: true)
        for i in 1...6 {
            let dsymDir = URL(fileURLWithPath: repo.dsymCacheDir).appendingPathComponent("App-\(i).dSYM")
            try fm.createDirectory(at: dsymDir, withIntermediateDirectories: true)
            let bin = dsymDir.appendingPathComponent("dwarf")
            try chunk.write(to: bin)
            // Clone each dSYM externally (matching ProductHandout.embedDebugSymbols) so uniqueBytes == 0.
            let extClone = externalProducts.appendingPathComponent("App-\(i).dSYM")
            _ = Darwin.clonefile(dsymDir.path, extClone.path, 0)
            let stamp = now.addingTimeInterval(TimeInterval(-3600 + i * 60))
            try fm.setAttributes([.modificationDate: stamp], ofItemAtPath: dsymDir.path)
        }
        // Touch App-1.dSYM as most-recently-used -> App-2.dSYM should now be evicted as LRU.
        try fm.setAttributes([.modificationDate: now], ofItemAtPath: URL(fileURLWithPath: repo.dsymCacheDir).appendingPathComponent("App-1.dSYM").path)

        // Limit = 2 MB -> oldest entries evicted via LRU while newest entries (and recently used App-1) stay under limit.
        let report = try #require(
            Housekeeping.sweepIfDue(
                root: rootDir.path,
                config: UserConfig(dsymCacheLimitMB: 2),
                force: true,
                now: now
            )
        )
        #expect(report.prunedDSYMCount >= 2)
        #expect(report.reclaimedDSYMBytes > 0)
        let remainingApparentBytes = APFSStorageAccounting.measureDirectory(at: repo.dsymCacheDir)?.apparentBytes ?? 0
        #expect(remainingApparentBytes <= 2 * 1024 * 1024)
        #expect(fm.fileExists(atPath: URL(fileURLWithPath: repo.dsymCacheDir).appendingPathComponent("App-1.dSYM").path))
        #expect(fm.fileExists(atPath: URL(fileURLWithPath: repo.dsymCacheDir).appendingPathComponent("App-6.dSYM").path))
        #expect(!fm.fileExists(atPath: URL(fileURLWithPath: repo.dsymCacheDir).appendingPathComponent("App-2.dSYM").path))
    }

    @Test("Finding 1: Simulator builds skip dSYM caching unless includeSimulatorDSYMs is requested")
    func simulatorSkipsDSYMCachingByDefault() async throws {
        let tempDir = try makeTempDir("sim-dsym-skip")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let rootDir = tempDir.appendingPathComponent("xclane-root")
        let repoDir = tempDir.appendingPathComponent("repo")
        try makeGitRepo(at: repoDir)
        let repo = try GitClient.resolveRepo(from: repoDir.path, root: rootDir.path)

        let binDir = tempDir.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
        let slot1 = repo.slotPaths(1)
        let productsDir = URL(fileURLWithPath: slot1.derivedData).appendingPathComponent("Build/Products/Debug-iphonesimulator")
        let stubPath = binDir.appendingPathComponent("xcodebuild")
        let stubScript = """
        #!/bin/sh
        mkdir -p "\(productsDir.path)/Demo.app.dSYM/Contents/Resources/DWARF"
        printf 'dwarf-bytes' > "\(productsDir.path)/Demo.app.dSYM/Contents/Resources/DWARF/Demo"
        echo "** BUILD SUCCEEDED **"
        exit 0
        """
        try Data(stubScript.utf8).write(to: stubPath)
        _ = Darwin.chmod(stubPath.path, 0o755)

        var rawEnv = ProcessInfo.processInfo.environment
        rawEnv["PATH"] = "\(binDir.path):\(rawEnv["PATH"] ?? "/usr/bin:/bin")"

        let coordinator = SlotCoordinator(
            root: rootDir.path,
            config: UserConfig(slots: 1, maxConcurrent: 1, yieldToXcodeGUI: false),
            configPath: tempDir.appendingPathComponent("config.json").path
        )

        let outDir = tempDir.appendingPathComponent("products-out")
        let simReq = XcodeBuildRunRequest(
            args: ["-scheme", "Demo", "-destination", "generic/platform=iOS Simulator", "build"],
            cwd: repoDir.path,
            requestedSlot: 1,
            noYield: true,
            productsDir: outDir.path,
            includeSimulatorDSYMs: false,
            rawEnv: rawEnv
        )
        let sum = try await coordinator.runXcodebuild(simReq, onStdout: { _ in }, onStderr: { _ in })
        #expect(sum.ok)

        let dsymCacheContents = (try? FileManager.default.contentsOfDirectory(atPath: repo.dsymCacheDir)) ?? []
        #expect(dsymCacheContents.isEmpty)
        let dsymOutExists = FileManager.default.fileExists(
            atPath: outDir.appendingPathComponent("Debug-iphonesimulator/Demo.app.dSYM").path
        )
        #expect(dsymOutExists == false)
    }

    // MARK: - Finding 2: Lane-local CompilationCache.noindex visibility & cap

    @Test("Finding 2: Per-lane compilation cache limit is injected when shared CAS is off, surfaced in status --sizes, and pruned")
    func laneLocalCompilationCacheManaged() async throws {
        let tempDir = try makeTempDir("lane-cas")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let rootDir = tempDir.appendingPathComponent("xclane-root")
        let repoDir = tempDir.appendingPathComponent("repo")
        try makeGitRepo(at: repoDir)
        let repo = try GitClient.resolveRepo(from: repoDir.path, root: rootDir.path)

        let cfg = UserConfig(slots: 3, enableCompilationCache: false, compilationCacheLimitMB: 9_000)
        let injected = SharedCacheManager.injectCacheArgs(into: ["-scheme", "App", "build"], repo: repo, config: cfg)
        #expect(!injected.contains("COMPILATION_CACHE_ENABLE_CACHING=YES"))
        #expect(injected.contains("COMPILATION_CACHE_LIMIT_SIZE=3000M"))

        // Populate lane 1's CompilationCache.noindex with 2.5 MB and configure limit=1 MB total across 1 lane
        let tinyCfg = UserConfig(slots: 1, maxConcurrent: 1, yieldToXcodeGUI: false, compilationCacheLimitMB: 1)
        let slot1 = repo.slotPaths(1)
        let fm = FileManager.default
        try fm.createDirectory(atPath: slot1.src, withIntermediateDirectories: true)
        try SlotState(source: repoDir.path, usedAtEpochMs: Int64(Date().timeIntervalSince1970 * 1000)).save(to: slot1.state)
        Housekeeping.recordRepo(repo)

        let laneCas = SharedCacheManager.laneCompilationCacheDir(for: slot1)
        try fm.createDirectory(atPath: laneCas, withIntermediateDirectories: true)
        try Data(repeating: 0xAA, count: 2_500_000).write(to: URL(fileURLWithPath: laneCas).appendingPathComponent("cas-data.bin"))

        let coordinator = SlotCoordinator(
            root: rootDir.path,
            config: tinyCfg,
            configPath: tempDir.appendingPathComponent("config.json").path
        )
        let statusReport = await coordinator.status(from: repoDir.path, sizes: true)
        let storage = try #require(statusReport.storage)
        #expect(storage.laneCompilationCachePhysicalBytes >= 2_400_000)
        #expect(statusReport.slots.first?.compilationCacheBytes ?? 0 >= 2_400_000)

        let sweep = try #require(Housekeeping.sweepIfDue(root: rootDir.path, config: tinyCfg, force: true))
        #expect(sweep.laneCompilationCacheBytesBefore >= 2_400_000)
        #expect(sweep.laneCompilationCacheBytesAfter < sweep.laneCompilationCacheBytesBefore)
    }

    // MARK: - Finding 3: Total storage limit eviction & low-disk warning

    @Test("Finding 3: Total storage cap evicts oldest idle lane DerivedData and never evicts busy lanes; low disk warns")
    func storageLimitEvictsOldestIdleAndLowDiskWarns() throws {
        let tempDir = try makeTempDir("storage-limit")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let rootDir = tempDir.appendingPathComponent("xclane-root")
        let repoDir = tempDir.appendingPathComponent("repo")
        try makeGitRepo(at: repoDir)
        let repo = try GitClient.resolveRepo(from: repoDir.path, root: rootDir.path)
        Housekeeping.recordRepo(repo)

        let fm = FileManager.default
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)

        // Slot 1: very old idle (3 MB), Slot 2: busy (2 MB), Slot 3: newer idle (2 MB)
        for (n, usedOffsetMs, bytes) in [(1, -500_000_000 as Int64, 3_000_000), (2, -900_000_000, 2_000_000), (3, -10_000_000, 2_000_000)] {
            let paths = repo.slotPaths(n)
            try fm.createDirectory(atPath: paths.derivedData, withIntermediateDirectories: true)
            try Data(repeating: 0x11, count: bytes).write(to: URL(fileURLWithPath: paths.derivedData).appendingPathComponent("blob.bin"))
            try SlotState(source: repoDir.path, head: "h\(n)", usedAtEpochMs: nowMs + usedOffsetMs, buildFlavor: nil).save(to: paths.state)
        }

        let busyLock = try #require(
            KernelLock.tryAcquire(lockPath: repo.slotPaths(2).lock, ownerPath: repo.slotPaths(2).owner, label: "busy-test")
        )
        defer { busyLock.release() }

        let cfg = UserConfig(slots: 3, maxStorageGB: 0, lowDiskWarningGB: 30, lowDiskWarningPercent: 10)
        // Limit of 4.5 MB -> oldest idle (lane 1, 3 MB) evicted; busy lane 2 preserved; newer lane 3 preserved!
        let result = Housekeeping.enforceStorageLimit(root: rootDir.path, config: cfg, limitBytes: 4_500_000)
        #expect(result.evictedSlots.contains(where: { $0.hasSuffix("#1") }))
        #expect(!result.evictedSlots.contains(where: { $0.hasSuffix("#2") }))
        #expect(!fm.fileExists(atPath: repo.slotPaths(1).derivedData))
        #expect(fm.fileExists(atPath: repo.slotPaths(2).derivedData))

        // Low-disk warning check
        let warnCfg = UserConfig(lowDiskWarningGB: 30, lowDiskWarningPercent: 10)
        let total500GB: Int64 = 500 * 1024 * 1024 * 1024
        let avail15GB: Int64 = 15 * 1024 * 1024 * 1024
        let avail200GB: Int64 = 200 * 1024 * 1024 * 1024
        let lowDiskOpt = Housekeeping.checkDiskSpace(
            at: rootDir.path,
            config: warnCfg,
            overrideAvailableBytes: avail15GB,
            overrideTotalBytes: total500GB
        )
        let lowDisk = try #require(lowDiskOpt)
        #expect(lowDisk.lowDiskWarning != nil)

        let healthyDiskOpt = Housekeeping.checkDiskSpace(
            at: rootDir.path,
            config: warnCfg,
            overrideAvailableBytes: avail200GB,
            overrideTotalBytes: total500GB
        )
        let healthyDisk = try #require(healthyDiskOpt)
        #expect(healthyDisk.lowDiskWarning == nil)
    }

    // MARK: - Finding 4: APFS clone-aware storage accounting

    @Test("Finding 4: APFSStorageAccounting counts internal clones once and excludes external clone shared extents")
    func apfsCloneAwareSizing() throws {
        let tempDir = try makeTempDir("apfs-clones")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let dirA = tempDir.appendingPathComponent("laneA")
        let dirB = tempDir.appendingPathComponent("laneB")
        let dirSnap = tempDir.appendingPathComponent("snapshot")
        let externalDir = tempDir.appendingPathComponent("worktree-src")
        for d in [dirA, dirB, dirSnap, externalDir] {
            try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        }

        // 4 MB shared payload cloned inside laneA, laneB, and snapshot (all inside walked set -> counted ONCE)
        let payload = Data(repeating: 0x7E, count: 4_194_304)
        let snapFile = dirSnap.appendingPathComponent("pkg.bin").path
        try payload.write(to: URL(fileURLWithPath: snapFile))
        #expect(Darwin.clonefile(snapFile, dirA.appendingPathComponent("pkg.bin").path, 0) == 0)
        #expect(Darwin.clonefile(snapFile, dirB.appendingPathComponent("pkg.bin").path, 0) == 0)

        // 2 MB external payload cloned from external worktree into laneA -> shared with outside holder
        let extFile = externalDir.appendingPathComponent("ext.bin").path
        try Data(repeating: 0x3C, count: 2_097_152).write(to: URL(fileURLWithPath: extFile))
        #expect(Darwin.clonefile(extFile, dirA.appendingPathComponent("ext.bin").path, 0) == 0)

        let m = APFSStorageAccounting.measure(buckets: [
            .init(key: "laneA", path: dirA.path),
            .init(key: "laneB", path: dirB.path),
            .init(key: "snapshot", path: dirSnap.path),
        ])

        // Apparent = ~3 * 4MB + 2MB = ~14MB; Unique = ~4MB (external clone contributes 0 private bytes!)
        #expect(m.totalApparentBytes >= 14_000_000)
        #expect(m.totalUniqueBytes >= 3_800_000 && m.totalUniqueBytes <= 4_600_000)
        #expect(m.sharedCloneSavingsBytes >= 9_000_000)
    }

    // MARK: - Finding 5: Platform-aware lane selection & stale product dir pruning

    @Test("Finding 5: SlotSelector normalizes destination families across -destination and -sdk, and prune preserves active platform product dirs")
    func platformSeparationAndProductDirPruning() throws {
        // Real builds set destinationFamily from `-destination` ("iOS Simulator") or `-sdk` ("iphonesimulator").
        let simDestFlavor = BuildFlavor(scheme: "App", configuration: "Debug", destinationFamily: "iOS Simulator", actionClass: "build", keySettingsHash: "h1")
        let simSDKReleaseFlavor = BuildFlavor(scheme: "App", configuration: "Release", destinationFamily: "iphonesimulator", actionClass: "build", keySettingsHash: "h2")
        let devFlavor = BuildFlavor(scheme: "App", configuration: "Debug", destinationFamily: "iphoneos", actionClass: "build", keySettingsHash: "h1")

        let candidates = [
            SlotCandidate(slotNumber: 1, state: SlotState(source: "/repo/wt", head: "c1", usedAtEpochMs: 500, buildFlavor: simDestFlavor)),
            SlotCandidate(slotNumber: 2, state: SlotState()),
        ]
        // Device build avoids warm simulator lane 1 and picks cold lane 2.
        let orderForDevice = SlotSelector.orderSlots(
            candidates: candidates,
            worktree: "/repo/wt",
            head: "c1",
            flavor: devFlavor,
            currentDirtyPaths: [],
            diffFilesBetween: { _, _ in [] }
        )
        #expect(orderForDevice == [2, 1])

        // Same-worktree Release build on `-sdk iphonesimulator` still prefers lane 1 ("iOS Simulator") over cold lane 2.
        let orderForSimRelease = SlotSelector.orderSlots(
            candidates: candidates,
            worktree: "/repo/wt",
            head: "c1",
            flavor: simSDKReleaseFlavor,
            currentDirtyPaths: [],
            diffFilesBetween: { _, _ in [] }
        )
        #expect(orderForSimRelease == [1, 2])

        // Product dir pruning removes stale Debug-iphoneos dir while protecting Debug-iphonesimulator even when both are old.
        let tempDir = try makeTempDir("prod-prune")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let rootDir = tempDir.appendingPathComponent("root")
        let mainRepo = tempDir.appendingPathComponent("repo")
        try makeGitRepo(at: mainRepo)
        let repo = try GitClient.resolveRepo(from: mainRepo.path, root: rootDir.path)
        Housekeeping.recordRepo(repo)

        let slot1 = repo.slotPaths(1)
        let fm = FileManager.default
        let productsRoot = URL(fileURLWithPath: slot1.derivedData).appendingPathComponent("Build/Products")
        let simProducts = productsRoot.appendingPathComponent("Debug-iphonesimulator")
        let devProducts = productsRoot.appendingPathComponent("Debug-iphoneos")
        try fm.createDirectory(at: simProducts, withIntermediateDirectories: true)
        try fm.createDirectory(at: devProducts, withIntermediateDirectories: true)
        try Data(repeating: 0x01, count: 100_000).write(to: simProducts.appendingPathComponent("App.app"))
        try Data(repeating: 0x01, count: 100_000).write(to: devProducts.appendingPathComponent("App.app"))
        try SlotState(source: mainRepo.path, head: "c1", usedAtEpochMs: Int64(Date().timeIntervalSince1970 * 1000), buildFlavor: simDestFlavor).save(to: slot1.state)

        let oldDate = Date().addingTimeInterval(-10 * 86_400)
        for p in [simProducts, simProducts.appendingPathComponent("App.app"), devProducts, devProducts.appendingPathComponent("App.app")] {
            try fm.setAttributes([.modificationDate: oldDate], ofItemAtPath: p.path)
        }

        let swept = Housekeeping.pruneStaleProductDirs(repo: repo, idleDays: 7)
        #expect(swept.prunedDirs.count == 1)
        #expect(!fm.fileExists(atPath: devProducts.path))
        #expect(fm.fileExists(atPath: simProducts.path))
    }

    // MARK: - Finding 6: SourcePackages clonefile verification

    @Test("Finding 6: SourcePackages snapshot and bootstrap use clonefile(2) so disk blocks are shared once")
    func sourcePackagesUsesAPFSClone() throws {
        let tempDir = try makeTempDir("sp-clone")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let rootDir = tempDir.appendingPathComponent("root")
        let repoDir = tempDir.appendingPathComponent("repo")
        try makeGitRepo(at: repoDir)
        let repo = try GitClient.resolveRepo(from: repoDir.path, root: rootDir.path)

        let slot1 = repo.slotPaths(1)
        let slot2 = repo.slotPaths(2)
        let fm = FileManager.default
        for spSub in ["repositories", "checkouts", "artifacts", "registry"] {
            let dir = URL(fileURLWithPath: slot1.derivedData).appendingPathComponent("SourcePackages/\(spSub)")
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data(repeating: 0x4F, count: 1_048_576).write(to: dir.appendingPathComponent("data.bin"))
        }
        let stateData = Data(#"{"object":{"pins":[]},"version":3}"#.utf8)
        try stateData.write(to: URL(fileURLWithPath: slot1.derivedData).appendingPathComponent("SourcePackages/workspace-state.json"))

        SharedCacheManager.refreshSourcePackagesSnapshotIfNeeded(repo: repo, sourceSlot: slot1, packageResolvedHash: "hash1")
        // Lock slot1 so bootstrap reads from snapshot
        let slot1Lock = try #require(KernelLock.tryAcquire(lockPath: slot1.lock, ownerPath: slot1.owner, label: "lock1"))
        defer { slot1Lock.release() }

        let boot = SharedCacheManager.bootstrapSourcePackagesIfNeeded(repo: repo, targetSlot: slot2, slotCount: 2)
        #expect(boot.bootstrapped)
        #expect(fm.fileExists(atPath: URL(fileURLWithPath: slot2.derivedData).appendingPathComponent("SourcePackages/registry/data.bin").path))

        let m = APFSStorageAccounting.measure(buckets: [
            .init(key: "slot1", path: URL(fileURLWithPath: slot1.derivedData).appendingPathComponent("SourcePackages").path),
            .init(key: "snapshot", path: repo.sourcePackagesSnapshotDir),
            .init(key: "slot2", path: URL(fileURLWithPath: slot2.derivedData).appendingPathComponent("SourcePackages").path),
        ])
        // 4 MB x 3 copies = ~12 MB apparent, ~4 MB unique on APFS!
        #expect(m.totalApparentBytes >= 12_000_000)
        #expect(m.totalUniqueBytes >= 3_900_000 && m.totalUniqueBytes <= 4_600_000)
    }

    // MARK: - Finding 7: Simulator orphan lock cleanup

    @Test("Finding 7: SimulatorPool prunes orphan lock files while keeping actively locked simulators")
    func simulatorOrphanLockCleanup() throws {
        let tempDir = try makeTempDir("sim-locks")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let rootDir = tempDir.appendingPathComponent("root")
        let simsDir = URL(fileURLWithPath: XCLaneLayout.simulatorsDir(root: rootDir.path))
        try FileManager.default.createDirectory(at: simsDir, withIntermediateDirectories: true)

        let pool = SimulatorPool(root: rootDir.path)
        let orphanUDID = "ORPHAN-1111"
        let heldUDID = "HELD-2222"
        FileManager.default.createFile(atPath: pool.lockPath(for: orphanUDID), contents: Data())
        try Data("{\"pid\":99999}".utf8).write(to: URL(fileURLWithPath: pool.ownerPath(for: orphanUDID)))

        let heldLock = try #require(
            KernelLock.tryAcquire(lockPath: pool.lockPath(for: heldUDID), ownerPath: pool.ownerPath(for: heldUDID), label: "active")
        )
        defer { heldLock.release() }

        let removed = pool.pruneOrphanLocks()
        #expect(removed == 1)
        #expect(!FileManager.default.fileExists(atPath: pool.lockPath(for: orphanUDID)))
        #expect(!FileManager.default.fileExists(atPath: pool.ownerPath(for: orphanUDID)))
        #expect(FileManager.default.fileExists(atPath: pool.lockPath(for: heldUDID)))

        // Also verify Housekeeping.sweepIfDue reports non-zero prunedSimulatorLocks.
        let sweepOrphanUDID = "ORPHAN-SWEEP-3333"
        FileManager.default.createFile(atPath: pool.lockPath(for: sweepOrphanUDID), contents: Data())
        let sweepReport = try #require(Housekeeping.sweepIfDue(root: rootDir.path, config: UserConfig(), force: true))
        #expect(sweepReport.prunedSimulatorLocks >= 1)
        #expect(!FileManager.default.fileExists(atPath: pool.lockPath(for: sweepOrphanUDID)))
    }

    // MARK: - Finding 8 & 9: Prune kept items explanation & `Cleaner.clean`

    @Test("Findings 8 & 9: Housekeeping explains kept items and Cleaner.clean enforces confirmation/locks and removes everything")
    func keptItemsExplanationAndClean() throws {
        let tempDir = try makeTempDir("clean")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let rootDir = tempDir.appendingPathComponent("root")
        let repoDir = tempDir.appendingPathComponent("repo")
        try makeGitRepo(at: repoDir)
        let repo = try GitClient.resolveRepo(from: repoDir.path, root: rootDir.path)
        Housekeeping.recordRepo(repo)

        let slot1 = repo.slotPaths(1)
        let fm = FileManager.default
        try fm.createDirectory(atPath: slot1.derivedData, withIntermediateDirectories: true)
        try Data(repeating: 0x05, count: 500_000).write(to: URL(fileURLWithPath: slot1.derivedData).appendingPathComponent("obj.bin"))
        try SlotState(source: repoDir.path, usedAtEpochMs: Int64(Date().timeIntervalSince1970 * 1000)).save(to: slot1.state)
        try fm.createDirectory(atPath: repo.dsymCacheDir, withIntermediateDirectories: true)
        try Data(repeating: 0x06, count: 100_000).write(to: URL(fileURLWithPath: repo.dsymCacheDir).appendingPathComponent("App.dSYM"))

        let sweep = try #require(Housekeeping.sweepIfDue(root: rootDir.path, config: UserConfig(), force: true))
        #expect(sweep.keptItems.contains(where: { $0.label.contains("lane 1") && $0.reason.contains("laneIdleDays") }))
        #expect(sweep.keptItems.contains(where: { $0.label.contains("dsym-cache") }))

        // Confirmation required without --yes
        do {
            _ = try Cleaner.clean(root: rootDir.path, config: UserConfig(), cwd: repoDir.path, all: true, confirmed: false)
            Issue.record("Expected confirmationRequired")
        } catch {
            #expect(error.code == .confirmationRequired)
        }

        // Busy permit blocks without --force
        let permit = try #require(try? acquireTestPermit(root: rootDir.path))
        do {
            _ = try Cleaner.clean(root: rootDir.path, config: UserConfig(), cwd: repoDir.path, all: true, confirmed: true, force: false)
            Issue.record("Expected slotsBusy")
        } catch {
            #expect(error.code == .slotsBusy)
        }
        permit.release()

        // Single-repo clean with keepShared: true removes lanes while preserving repo shared caches
        let keepSharedReport = try Cleaner.clean(
            root: rootDir.path,
            config: UserConfig(),
            cwd: repoDir.path,
            all: false,
            keepShared: true,
            confirmed: true
        )
        #expect(keepSharedReport.removedLanes == 1)
        #expect(!fm.fileExists(atPath: slot1.dir))
        #expect(fm.fileExists(atPath: repo.dsymCacheDir))

        // Full clean --all removes remaining shared caches and shared-sdk (unless keepShared)
        let sharedSDK = XCLaneLayout.sharedSDKCachesDir(root: rootDir.path)
        try fm.createDirectory(atPath: sharedSDK, withIntermediateDirectories: true)
        let cleanReport = try Cleaner.clean(
            root: rootDir.path,
            config: UserConfig(),
            cwd: repoDir.path,
            all: true,
            keepShared: false,
            confirmed: true
        )
        #expect(cleanReport.removedRepos.count == 1)
        #expect(!fm.fileExists(atPath: repo.dir))
        #expect(!fm.fileExists(atPath: sharedSDK))
    }

    private func acquireTestPermit(root: String) throws -> HeldLock? {
        try FileManager.default.createDirectory(atPath: XCLaneLayout.permitsDir(root: root), withIntermediateDirectories: true)
        let lockPath = URL(fileURLWithPath: XCLaneLayout.permitsDir(root: root)).appendingPathComponent("permit-1.lock").path
        let ownerPath = URL(fileURLWithPath: XCLaneLayout.permitsDir(root: root)).appendingPathComponent("permit-1.owner.json").path
        return KernelLock.tryAcquire(lockPath: lockPath, ownerPath: ownerPath, label: "busy-clean-test")
    }

    // MARK: - Findings 10 & 11: Shell-aware PreToolUse hook & opt-out

    @Test("Findings 10 & 11: Shell-aware PreToolUse hook handles quotes, compound commands, env, read-only queries, and opt-out")
    func shellAwareHookBehavior() throws {
        let tempDir = try makeTempDir("hook")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let wt = tempDir.appendingPathComponent("wt")
        try makeGitRepo(at: wt)
        let xclaneHome = tempDir.appendingPathComponent("xclane-home")
        let fakeBin = tempDir.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: fakeBin, withIntermediateDirectories: true)
        let fakeXclane = fakeBin.appendingPathComponent("xclane")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: fakeXclane)
        _ = Darwin.chmod(fakeXclane.path, 0o755)

        let hookURL = Self.repoRootURL.appendingPathComponent("plugin/hooks/xclane-hook.sh")
        #expect(FileManager.default.isExecutableFile(atPath: hookURL.path))

        var env = ProcessInfo.processInfo.environment
        env["XCLANE_HOME"] = xclaneHome.path
        env["PATH"] = "\(fakeBin.path):\(env["PATH"] ?? "/usr/bin:/bin")"
        env.removeValue(forKey: "XCLANE_DERIVED_DATA")
        env.removeValue(forKey: "XCLANE_HOOK")
        env.removeValue(forKey: "XCLANE_ALLOW_RAW_XCODEBUILD")

        func runHook(command: String) throws -> (stdout: String, stderr: String, exitCode: Int32) {
            let payload: [String: Any] = [
                "hook_event_name": "PreToolUse",
                "cwd": wt.path,
                "tool_use_id": "tu-test",
                "tool_name": "Bash",
                "tool_input": ["command": command],
            ]
            let inputData = try JSONSerialization.data(withJSONObject: payload)
            let proc = Process()
            proc.executableURL = hookURL
            proc.environment = env
            let inPipe = Pipe()
            let outPipe = Pipe()
            let errPipe = Pipe()
            proc.standardInput = inPipe
            proc.standardOutput = outPipe
            proc.standardError = errPipe
            try proc.run()
            inPipe.fileHandleForWriting.write(inputData)
            try inPipe.fileHandleForWriting.close()
            proc.waitUntilExit()
            let outStr = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            let errStr = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            return (outStr, errStr, proc.terminationStatus)
        }

        // Required ALLOW cases from field report Finding 10
        let allowedCommands = [
            "pgrep -fl 'xclane xcodebuild|xcodebuild .*App.xcworkspace' | grep -v pgrep",
            "sysctl -n hw.ncpu; xcodebuild -version | head -2",
            "echo \"xcodebuild\"",
            "xcodebuild -showsdks",
            "xcodebuild -list -scheme App",
            "xcodebuild -showBuildSettings -scheme App",
            "xcodebuild -showdestinations -scheme App",
        ]
        for cmd in allowedCommands {
            let res = try runHook(command: cmd)
            #expect(res.exitCode == 0)
            #expect(res.stdout.isEmpty, "Expected allow for: \(cmd), got: \(res.stdout)")
        }

        // Required DENY cases from field report Finding 10
        let deniedCases: [(command: String, expectedSuggestion: String)] = [
            ("cd x && xcodebuild build", "cd x && xclane xcodebuild build"),
            ("env FOO=1 xcodebuild test", "env FOO=1 xclane xcodebuild test"),
            ("xcrun xcodebuild -scheme App build", "xclane xcodebuild -scheme App build"),
            ("xcrun -sdk iphonesimulator xcodebuild -scheme App build", "xclane xcodebuild -sdk iphonesimulator -scheme App build"),
            ("echo ok; $(xcodebuild build)", "echo ok; $(xclane xcodebuild build)"),
        ]
        for item in deniedCases {
            let res = try runHook(command: item.command)
            #expect(res.exitCode == 0)
            let data = try #require(res.stdout.data(using: .utf8))
            let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let hso = try #require(json["hookSpecificOutput"] as? [String: Any])
            #expect(hso["permissionDecision"] as? String == "deny")
            let reason = try #require(hso["permissionDecisionReason"] as? String)
            #expect(reason.contains(item.expectedSuggestion), "Expected '\(item.expectedSuggestion)' in reason: \(reason)")
        }

        // Required OPT-OUT case from Finding 11 (verifies secret env assignments are redacted in opt-out log)
        let optOutRes = try runHook(command: "API_SECRET=supersecret XCLANE_ALLOW_RAW_XCODEBUILD=1 xcodebuild -scheme App build")
        #expect(optOutRes.exitCode == 0)
        #expect(optOutRes.stdout.isEmpty)
        #expect(optOutRes.stderr.contains("XCLANE_ALLOW_RAW_XCODEBUILD=1"))
        let optOutLog = xclaneHome.appendingPathComponent("raw-xcodebuild-optout.log")
        #expect(FileManager.default.fileExists(atPath: optOutLog.path))
        let optOutLogText = try String(contentsOf: optOutLog, encoding: .utf8)
        #expect(!optOutLogText.contains("supersecret"))
        #expect(optOutLogText.contains("API_SECRET=<redacted>"))
    }
}
