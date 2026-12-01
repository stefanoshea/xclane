import Foundation
import Testing
@testable import XCLaneCore

@Suite("Housekeeping and PrepareRunner", .serialized)
struct HousekeepingAndPrepareTests {
    private func makeTempDir(_ label: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("xclane-hk-\(label)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("PrepareRunner executes, caches input hashes, restores unchanged output mtimes, and re-runs on change")
    func prepareRunnerLifecycle() throws {
        let root = try makeTempDir("prepare")
        defer { try? FileManager.default.removeItem(at: root) }

        let inputURL = root.appendingPathComponent("Project.swift")
        let outputURL = root.appendingPathComponent("Generated.swift")
        let countURL = root.appendingPathComponent("count.txt")
        try Data("v1".utf8).write(to: inputURL)
        try Data("// generated\n".utf8).write(to: outputURL)
        let pinnedMtime: Int64 = 1_650_000_000_000_000_000
        WorktreeMirror.setMtime(at: outputURL.path, mtimeNs: pinnedMtime)

        let projectConfig = ProjectConfig(
            prepare: [
                PrepareStepConfig(
                    name: "gen",
                    run: ["/bin/sh", "-c", "printf '// generated\\n' > Generated.swift; echo x >> count.txt"],
                    inputs: ["Project.swift"],
                    outputs: ["Generated.swift"]
                )
            ]
        )

        var state = SlotState()
        let first = try PrepareRunner.runIfNeeded(
            slotSrc: root.path,
            projectConfig: projectConfig,
            env: ProcessInfo.processInfo.environment,
            state: &state
        )
        #expect(first.executed == ["gen"])
        #expect(first.skipped.isEmpty)
        #expect(WorktreeMirror.statFile(at: outputURL.path)?.mtimeNs == pinnedMtime)

        // Second run with identical inputs & present output -> skipped
        let second = try PrepareRunner.runIfNeeded(
            slotSrc: root.path,
            projectConfig: projectConfig,
            env: ProcessInfo.processInfo.environment,
            state: &state
        )
        #expect(second.executed.isEmpty)
        #expect(second.skipped == ["gen"])
        let runsAfterSkip = try String(contentsOf: countURL, encoding: .utf8)
            .split(whereSeparator: \.isNewline).count
        #expect(runsAfterSkip == 1)

        // Remove output -> re-runs even with unchanged input
        try FileManager.default.removeItem(at: outputURL)
        let third = try PrepareRunner.runIfNeeded(
            slotSrc: root.path,
            projectConfig: projectConfig,
            env: ProcessInfo.processInfo.environment,
            state: &state
        )
        #expect(third.executed == ["gen"])

        // Input changes -> re-runs
        try Data("v2".utf8).write(to: inputURL)
        let fourth = try PrepareRunner.runIfNeeded(
            slotSrc: root.path,
            projectConfig: projectConfig,
            env: ProcessInfo.processInfo.environment,
            state: &state
        )
        #expect(fourth.executed == ["gen"])
    }

    @Test("PrepareRunner detects Tuist + mise auto-steps and fails loudly on bad exit code")
    func prepareAutoDetectionAndFailure() throws {
        let root = try makeTempDir("prepare-tuist")
        defer { try? FileManager.default.removeItem(at: root) }

        try Data("import ProjectDescription".utf8).write(to: root.appendingPathComponent("Tuist.swift"))
        try Data("tuist = \"4.0\"".utf8).write(to: root.appendingPathComponent("mise.toml"))
        let steps = PrepareRunner.detectAutoSteps(in: root.path)
        #expect(steps.count == 1)
        #expect(steps[0].name == "tuist")
        #expect(steps[0].run == ["mise", "exec", "--", "tuist", "generate", "--no-open"])

        // Remove Tuist.swift so PrepareRunner does not attempt invoking uninstalled mise/tuist
        try FileManager.default.removeItem(at: root.appendingPathComponent("Tuist.swift"))
        try Data("x".utf8).write(to: root.appendingPathComponent("Trigger.swift"))

        let failingConfig = ProjectConfig(
            prepare: [PrepareStepConfig(name: "fail", run: ["/bin/sh", "-c", "echo boom >&2; exit 2"], inputs: ["Trigger.swift"])]
        )
        var state = SlotState()
        do {
            _ = try PrepareRunner.runIfNeeded(
                slotSrc: root.path,
                projectConfig: failingConfig,
                env: ProcessInfo.processInfo.environment,
                state: &state
            )
            Issue.record("Expected prepareFailed error")
        } catch {
            #expect(error.code == .prepareFailed)
            #expect(error.message.contains("boom"))
        }
    }

    @Test("Housekeeping removes orphan repos, expires idle excess slots, rotates logs, and skips held slots")
    func housekeepingSweepAndAtomicRemoval() throws {
        let root = try makeTempDir("sweep")
        defer { try? FileManager.default.removeItem(at: root) }

        let now = Date()
        let nowMs = Int64(now.timeIntervalSince1970 * 1000)

        // 1. Orphan repo (main dir does not exist, unlocked) -> should be removed
        let orphanRepo = XCLaneLayout.repoDir(root: root.path, main: "/nonexistent/orphan-\(UUID().uuidString)")
        try FileManager.default.createDirectory(atPath: orphanRepo, withIntermediateDirectories: true)
        Housekeeping.recordRepo(RepoIdentity(worktree: "/nonexistent/orphan", main: "/nonexistent/orphan", dir: orphanRepo))

        // 2. Active repo with 2 slots when config.slots = 1 (slot 2 idle > 24h) + 25 logs
        let activeMain = root.appendingPathComponent("real-main")
        try FileManager.default.createDirectory(at: activeMain, withIntermediateDirectories: true)
        let activeRepoDir = XCLaneLayout.repoDir(root: root.path, main: activeMain.path)
        let activeRepo = RepoIdentity(worktree: activeMain.path, main: activeMain.path, dir: activeRepoDir)
        Housekeeping.recordRepo(activeRepo)

        let slot1 = activeRepo.slotPaths(1)
        let slot2 = activeRepo.slotPaths(2)
        try FileManager.default.createDirectory(atPath: slot1.src, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: slot2.src, withIntermediateDirectories: true)
        try SlotState(source: activeMain.path, usedAtEpochMs: nowMs).save(to: slot1.state)
        try SlotState(source: activeMain.path, usedAtEpochMs: nowMs - 100_000_000).save(to: slot2.state)

        try FileManager.default.createDirectory(atPath: activeRepo.logsDir, withIntermediateDirectories: true)
        for i in 1...25 {
            let logFile = URL(fileURLWithPath: activeRepo.logsDir).appendingPathComponent("run-\(i).log")
            try Data("log \(i)\n".utf8).write(to: logFile)
            try FileManager.default.setAttributes(
                [.modificationDate: now.addingTimeInterval(TimeInterval(-100 + i))],
                ofItemAtPath: logFile.path
            )
        }

        let config = UserConfig(slots: 1)
        let report = try #require(Housekeeping.sweepIfDue(root: root.path, config: config, force: true, now: now))

        #expect(report.removedOrphanRepos.count == 1)
        #expect(!FileManager.default.fileExists(atPath: orphanRepo))
        #expect(report.expiredSlots.count == 1)
        #expect(!FileManager.default.fileExists(atPath: slot2.dir))
        #expect(FileManager.default.fileExists(atPath: slot1.dir))
        #expect(report.rotatedLogs == 5)
        let remainingLogs = try FileManager.default.contentsOfDirectory(atPath: activeRepo.logsDir)
        #expect(remainingLogs.count == 20)

        // Subsequent sweep within 24h without force skips cleanly
        #expect(Housekeeping.sweepIfDue(root: root.path, config: config, force: false, now: now.addingTimeInterval(60)) == nil)

        // Held slot cannot be removed atomically
        let held = try #require(KernelLock.tryAcquire(lockPath: slot1.lock, ownerPath: slot1.owner, label: "busy"))
        do {
            _ = try Housekeeping.removeSlotAtomically(repo: activeRepo, slotNumber: 1)
            Issue.record("Expected slotsBusy when removing locked slot")
        } catch {
            #expect(error.code == .slotsBusy)
        }
        held.release()
        #expect(try Housekeeping.removeSlotAtomically(repo: activeRepo, slotNumber: 1))
    }

    @Test("Housekeeping expires dormant active slots and prunes stale dSYMs")
    func housekeepingDormantSlotsAndDSYMs() throws {
        let root = try makeTempDir("dormant")
        defer { try? FileManager.default.removeItem(at: root) }

        let now = Date()
        let nowMs = Int64(now.timeIntervalSince1970 * 1000)

        let mainDir = root.appendingPathComponent("dormant-main")
        try FileManager.default.createDirectory(at: mainDir, withIntermediateDirectories: true)
        let repoDir = XCLaneLayout.repoDir(root: root.path, main: mainDir.path)
        let repo = RepoIdentity(worktree: mainDir.path, main: mainDir.path, dir: repoDir)
        Housekeeping.recordRepo(repo)

        let slot1 = repo.slotPaths(1)
        let slot2 = repo.slotPaths(2)
        try FileManager.default.createDirectory(atPath: slot1.src, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: slot2.src, withIntermediateDirectories: true)

        let oldMs = nowMs - Int64(40) * 86_400_000
        try SlotState(source: mainDir.path, usedAtEpochMs: oldMs).save(to: slot1.state)
        try SlotState(source: mainDir.path, usedAtEpochMs: nowMs - 86_400_000).save(to: slot2.state)

        // Create one stale and one fresh cached dSYM
        try FileManager.default.createDirectory(atPath: repo.dsymCacheDir, withIntermediateDirectories: true)
        let oldDsym = URL(fileURLWithPath: repo.dsymCacheDir).appendingPathComponent("OLD.dSYM")
        let freshDsym = URL(fileURLWithPath: repo.dsymCacheDir).appendingPathComponent("FRESH.dSYM")
        try FileManager.default.createDirectory(at: oldDsym, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: freshDsym, withIntermediateDirectories: true)
        try FileManager.default.setAttributes(
            [.modificationDate: now.addingTimeInterval(-35 * 86_400)],
            ofItemAtPath: oldDsym.path
        )

        let config = UserConfig(slots: 2, slotIdleDays: 30)
        let report = try #require(Housekeeping.sweepIfDue(root: root.path, config: config, force: true, now: now))

        #expect(report.expiredSlots.count == 1)
        #expect(!FileManager.default.fileExists(atPath: slot1.dir))
        #expect(FileManager.default.fileExists(atPath: slot2.dir))
        #expect(report.prunedCacheItems == 1)
        #expect(!FileManager.default.fileExists(atPath: oldDsym.path))
        #expect(FileManager.default.fileExists(atPath: freshDsym.path))
    }

    @Test("PrepareRunner hashes files inside directory inputs and re-runs when a nested file changes")
    func prepareRunnerDirectoryInputs() throws {
        let root = try makeTempDir("prepare-dir")
        defer { try? FileManager.default.removeItem(at: root) }

        let specsDir = root.appendingPathComponent("Specs")
        try FileManager.default.createDirectory(at: specsDir, withIntermediateDirectories: true)
        let specFile = specsDir.appendingPathComponent("App.yml")
        try Data("version: 1\n".utf8).write(to: specFile)

        let countFile = root.appendingPathComponent("runs.txt")
        let cfg = ProjectConfig(
            prepare: [
                PrepareStepConfig(
                    name: "gen-dir",
                    run: ["/bin/sh", "-c", "echo run >> runs.txt"],
                    inputs: ["Specs"]
                ),
            ]
        )

        var state = SlotState()
        let first = try PrepareRunner.runIfNeeded(slotSrc: root.path, projectConfig: cfg, env: ProcessInfo.processInfo.environment, state: &state)
        #expect(first.executed == ["gen-dir"])

        let second = try PrepareRunner.runIfNeeded(slotSrc: root.path, projectConfig: cfg, env: ProcessInfo.processInfo.environment, state: &state)
        #expect(second.skipped == ["gen-dir"])

        try Data("version: 2\n".utf8).write(to: specFile)
        let third = try PrepareRunner.runIfNeeded(slotSrc: root.path, projectConfig: cfg, env: ProcessInfo.processInfo.environment, state: &state)
        #expect(third.executed == ["gen-dir"])
        let lines = try String(contentsOf: countFile, encoding: .utf8).split(whereSeparator: \.isNewline).count
        #expect(lines == 2)
    }

    @Test("removeSlotAtomically unlocks locked git worktree and leaves git worktree list clean")
    func atomicRemovalUnlocksGitWorktree() throws {
        let root = try makeTempDir("unlock-worktree")
        defer { try? FileManager.default.removeItem(at: root) }

        let mainRepo = root.appendingPathComponent("main-repo").path
        try FileManager.default.createDirectory(atPath: mainRepo, withIntermediateDirectories: true)
        _ = try ProcessRunner.runSync(executable: "git", arguments: ["init"], cwd: mainRepo)
        _ = try ProcessRunner.runSync(executable: "git", arguments: ["config", "user.email", "ci@example.com"], cwd: mainRepo)
        _ = try ProcessRunner.runSync(executable: "git", arguments: ["config", "user.name", "CI"], cwd: mainRepo)
        try Data("hello\n".utf8).write(to: URL(fileURLWithPath: mainRepo).appendingPathComponent("README.md"))
        _ = try ProcessRunner.runSync(executable: "git", arguments: ["add", "."], cwd: mainRepo)
        _ = try ProcessRunner.runSync(executable: "git", arguments: ["commit", "-m", "init"], cwd: mainRepo)

        let head = try GitClient.headCommit(in: mainRepo)
        let repo = RepoIdentity(
            worktree: mainRepo,
            main: mainRepo,
            dir: XCLaneLayout.repoDir(root: root.appendingPathComponent("xclane-root").path, main: mainRepo)
        )
        let slot1 = repo.slotPaths(1)
        try GitClient.ensureDetachedWorktree(repoWorktree: mainRepo, slotSrc: slot1.src, head: head)

        let beforeList = try ProcessRunner.runSync(executable: "git", arguments: ["worktree", "list", "--porcelain"], cwd: mainRepo).stdout
        #expect(beforeList.contains(slot1.src))
        #expect(beforeList.contains("locked"))

        #expect(try Housekeeping.removeSlotAtomically(repo: repo, slotNumber: 1))
        #expect(!FileManager.default.fileExists(atPath: slot1.dir))

        let afterList = try ProcessRunner.runSync(executable: "git", arguments: ["worktree", "list", "--porcelain"], cwd: mainRepo).stdout
        #expect(!afterList.contains(slot1.src))
    }

    @Test("pruneCompilationCacheWithMetrics preserves 1x..2x caches and resets only above 2x limit")
    func pruneOversizedCompilationCache() throws {
        let root = try makeTempDir("cas-prune")
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default

        let mainDir = root.appendingPathComponent("repo-main")
        try fm.createDirectory(at: mainDir, withIntermediateDirectories: true)
        let repoDir = XCLaneLayout.repoDir(root: root.path, main: mainDir.path)
        let repo = RepoIdentity(worktree: mainDir.path, main: mainDir.path, dir: repoDir)
        Housekeeping.recordRepo(repo)

        let casDir = URL(fileURLWithPath: repo.compilationCacheDir)
        try fm.createDirectory(at: casDir, withIntermediateDirectories: true)

        // Write a ~1.2 MB blob -> between 1x (1 MB) and 2x (2 MB)
        let blob = casDir.appendingPathComponent("blob.bin")
        let payload = Data(repeating: 0x41, count: 1_250_000)
        try payload.write(to: blob)

        // Under 10 MB limit -> untouched, before == after
        let under = Housekeeping.pruneCompilationCacheWithMetrics(in: casDir.path, limitMB: 10)
        #expect(under.pruned == 0)
        #expect(under.reset == false)
        #expect(under.beforeBytes > 1_048_576)
        #expect(under.afterBytes == under.beforeBytes)
        #expect(fm.fileExists(atPath: blob.path))

        // Between 1x and 2x (1.25 MB vs 1 MB limit) -> stays intact (no full reset)
        let between = try #require(
            Housekeeping.sweepIfDue(
                root: root.path,
                config: UserConfig(compilationCacheLimitMB: 1),
                force: true
            )
        )
        #expect(between.compilationCacheReset == false)
        #expect(between.compilationCacheBytesAfter > 1_048_576)
        #expect(fm.fileExists(atPath: blob.path))

        // Over 2x limit (~2.5 MB vs 1 MB limit) -> safety-valve reset wipes entries and reports compilationCacheReset
        let blob2 = casDir.appendingPathComponent("blob2.bin")
        try payload.write(to: blob2)
        let report = try #require(
            Housekeeping.sweepIfDue(
                root: root.path,
                config: UserConfig(compilationCacheLimitMB: 1),
                force: true
            )
        )
        #expect(report.compilationCacheReset == true)
        #expect(report.prunedCacheItems == 1)
        #expect(report.compilationCacheBytesBefore > 2 * 1_048_576)
        #expect(report.compilationCacheBytesAfter == 0)
        #expect(!fm.fileExists(atPath: blob.path))
        #expect(!fm.fileExists(atPath: blob2.path))
    }

    @Test("Housekeeping prunes orphan SourcePackages snapshot only when 0 lanes remain")
    func housekeepingPrunesOrphanSourcePackagesSnapshot() throws {
        let root = try makeTempDir("sp-snapshot-prune")
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default

        let mainDir = root.appendingPathComponent("repo-main")
        try fm.createDirectory(at: mainDir, withIntermediateDirectories: true)
        let repoDir = XCLaneLayout.repoDir(root: root.path, main: mainDir.path)
        let repo = RepoIdentity(worktree: mainDir.path, main: mainDir.path, dir: repoDir)
        Housekeeping.recordRepo(repo)

        try fm.createDirectory(atPath: repo.sourcePackagesSnapshotDir, withIntermediateDirectories: true)
        try Data("checkouts".utf8).write(
            to: URL(fileURLWithPath: repo.sourcePackagesSnapshotDir).appendingPathComponent("workspace-state.json")
        )
        try Data("{}".utf8).write(to: URL(fileURLWithPath: repo.sourcePackagesSnapshotMetaPath))

        // While a lane exists, the snapshot must be preserved
        let slot1 = repo.slotPaths(1)
        try fm.createDirectory(atPath: slot1.src, withIntermediateDirectories: true)
        try SlotState(source: mainDir.path, usedAtEpochMs: Int64(Date().timeIntervalSince1970 * 1000)).saveMetadata(to: slot1.state)

        let reportWithSlot = try #require(
            Housekeeping.sweepIfDue(root: root.path, config: UserConfig(slots: 1, slotIdleDays: 30), force: true)
        )
        #expect(reportWithSlot.prunedCacheItems == 0)
        #expect(Housekeeping.pruneOrphanSourcePackagesSnapshot(in: repo) == 0)
        #expect(fm.fileExists(atPath: repo.sourcePackagesSnapshotDir))
        #expect(fm.fileExists(atPath: repo.sourcePackagesSnapshotMetaPath))

        // Once all lanes are gone, sweep removes the orphan snapshot and metadata
        try fm.removeItem(atPath: slot1.dir)
        let reportNoSlot = try #require(
            Housekeeping.sweepIfDue(root: root.path, config: UserConfig(slots: 1, slotIdleDays: 30), force: true)
        )
        #expect(reportNoSlot.prunedCacheItems == 1)
        #expect(!fm.fileExists(atPath: repo.sourcePackagesSnapshotDir))
        #expect(!fm.fileExists(atPath: repo.sourcePackagesSnapshotMetaPath))
    }

    @Test("Housekeeping prunes stale shared-sdk entries while preserving fresh nested entries and active permits")
    func housekeepingPrunesStaleSharedSDKCaches() async throws {
        let root = try makeTempDir("shared-sdk-prune")
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default
        let now = Date()
        let staleDate = now.addingTimeInterval(-35 * 86_400)
        let freshDate = now.addingTimeInterval(-2 * 86_400)

        let sharedRoot = URL(fileURLWithPath: XCLaneLayout.sharedSDKCachesDir(root: root.path))
        let moduleCache = sharedRoot.appendingPathComponent("ModuleCache.noindex")
        let statCaches = sharedRoot.appendingPathComponent("SDKStatCaches")
        let explicitModules = sharedRoot.appendingPathComponent("SDKExplicitPrecompiledModules")

        let staleBucket = moduleCache.appendingPathComponent("stale-bucket")
        let activeBucket = moduleCache.appendingPathComponent("active-bucket")
        let staleStat = statCaches.appendingPathComponent("old.sdkstatcache")
        let staleExplicit = explicitModules.appendingPathComponent("old-explicit")
        let symlinkStat = statCaches.appendingPathComponent("link.sdkstatcache")

        try fm.createDirectory(at: staleBucket, withIntermediateDirectories: true)
        try fm.createDirectory(at: activeBucket, withIntermediateDirectories: true)
        try fm.createDirectory(at: statCaches, withIntermediateDirectories: true)
        try fm.createDirectory(at: staleExplicit, withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: symlinkStat.path, withDestinationPath: "/tmp/nonexistent-sdkstat")

        let staleBucketFile = staleBucket.appendingPathComponent("Mod.pcm")
        let activeBucketFile = activeBucket.appendingPathComponent("Fresh.pcm")
        let staleExplicitFile = staleExplicit.appendingPathComponent("SDK.pcm")
        try Data("old".utf8).write(to: staleBucketFile)
        try Data("new".utf8).write(to: activeBucketFile)
        try Data("stat".utf8).write(to: staleStat)
        try Data("exp".utf8).write(to: staleExplicitFile)

        // Make activeBucket directory mtime stale, but keep its nested file fresh -> must be kept
        for path in [staleBucketFile.path, staleBucket.path, activeBucket.path, staleStat.path, staleExplicitFile.path, staleExplicit.path] {
            try fm.setAttributes([.modificationDate: staleDate], ofItemAtPath: path)
        }
        try fm.setAttributes([.modificationDate: freshDate], ofItemAtPath: activeBucketFile.path)

        // While a permit is held, shared-sdk pruning must be skipped
        let permit = try await PermitPool.acquire(root: root.path, maxConcurrent: 2, waitSeconds: 0, label: "xcodebuild")
        let reportBusy = try #require(
            Housekeeping.sweepIfDue(root: root.path, config: UserConfig(slotIdleDays: 30), force: true, now: now)
        )
        #expect(reportBusy.prunedCacheItems == 0)
        #expect(fm.fileExists(atPath: staleBucket.path))
        #expect(fm.fileExists(atPath: staleStat.path))
        #expect(fm.fileExists(atPath: staleExplicit.path))
        permit.release()

        // When idle, stale buckets/files are pruned and activeBucket is preserved
        let reportIdle = try #require(
            Housekeeping.sweepIfDue(root: root.path, config: UserConfig(slotIdleDays: 30), force: true, now: now)
        )
        #expect(reportIdle.prunedCacheItems == 3)
        #expect(!fm.fileExists(atPath: staleBucket.path))
        #expect(!fm.fileExists(atPath: staleStat.path))
        #expect(!fm.fileExists(atPath: staleExplicit.path))
        #expect(fm.fileExists(atPath: activeBucket.path))
        #expect(fm.fileExists(atPath: activeBucketFile.path))
        #expect((try? fm.destinationOfSymbolicLink(atPath: symlinkStat.path)) == "/tmp/nonexistent-sdkstat")
    }
}
