import Foundation

public struct CleanReport: Codable, Sendable, Equatable {
    public let scope: String
    public let removedRepos: [String]
    public let removedLanes: Int
    public let removedSimulators: [String]
    public let removedCaches: [String]
    public let keptShared: Bool
    public let volumeFreeBeforeBytes: Int64?
    public let volumeFreeAfterBytes: Int64?
    public let measuredFreedBytes: Int64
    public let estimatedRemovedBytes: Int64

    public init(
        scope: String,
        removedRepos: [String],
        removedLanes: Int,
        removedSimulators: [String],
        removedCaches: [String],
        keptShared: Bool,
        volumeFreeBeforeBytes: Int64?,
        volumeFreeAfterBytes: Int64?,
        measuredFreedBytes: Int64,
        estimatedRemovedBytes: Int64
    ) {
        self.scope = scope
        self.removedRepos = removedRepos
        self.removedLanes = removedLanes
        self.removedSimulators = removedSimulators
        self.removedCaches = removedCaches
        self.keptShared = keptShared
        self.volumeFreeBeforeBytes = volumeFreeBeforeBytes
        self.volumeFreeAfterBytes = volumeFreeAfterBytes
        self.measuredFreedBytes = measuredFreedBytes
        self.estimatedRemovedBytes = estimatedRemovedBytes
    }
}

public enum Cleaner {
    public static func clean(
        root: String,
        config: UserConfig,
        cwd: String,
        repoDir: String? = nil,
        all: Bool = false,
        keepShared: Bool = false,
        confirmed: Bool = false,
        force: Bool = false,
        simctl: any SimctlRunning = LiveSimctlClient()
    ) throws(XCLaneError) -> CleanReport {
        guard confirmed else {
            let cmd = all
                ? "xclane clean --all\(keepShared ? " --keep-shared" : "") --yes"
                : "xclane clean\(keepShared ? " --keep-shared" : "") --yes"
            throw XCLaneError(
                .confirmationRequired,
                "Cleaning deletes cached lanes, dSYMs, snapshots, and build caches; pass `--yes` (or `confirm: true`) to proceed.",
                next: [NextAction(command: cmd, why: "confirm cleanup")]
            )
        }

        let fm = FileManager.default
        let targetDir = repoDir ?? cwd
        let scope = all ? "all" : "repo"

        if !force {
            let activePermits = PermitPool.activeHolders(root: root, maxConcurrent: config.maxConcurrent)
            if all {
                if !activePermits.isEmpty {
                    throw XCLaneError(
                        .slotsBusy,
                        "Cannot run `xclane clean --all` while \(activePermits.count) build permit(s) are active.",
                        hint: "Wait for active builds to finish or pass `--force` to override.",
                        retryable: true,
                        next: [NextAction(command: "xclane status", why: "inspect active permits")]
                    )
                }
            } else {
                let resolvedRepo = try GitClient.resolveRepo(from: targetDir, root: root)
                let matchingPermit = activePermits.contains { $0.owner.worktree == resolvedRepo.worktree }
                if matchingPermit || anySlotBusy(in: resolvedRepo) {
                    throw XCLaneError(
                        .slotsBusy,
                        "Cannot clean repository lanes while a build is active for \(resolvedRepo.worktree).",
                        hint: "Wait for the build to finish or pass `--force` to override.",
                        retryable: true,
                        next: [NextAction(command: "xclane status", why: "inspect active lanes and permits")]
                    )
                }
            }
        }

        let freeBefore = APFSStorageAccounting.volumeSpace(at: root)?.availableBytes
        var removedRepos: [String] = []
        var removedLanes = 0
        var removedSimulators: [String] = []
        var removedCaches: [String] = []
        var estimatedBytes: Int64 = 0

        if all {
            for item in Housekeeping.enumerateRepoDirs(in: root) {
                let entry = item.entry
                let path = item.path
                let record = item.record
                let repo = RepoIdentity(
                    worktree: record?.main ?? "",
                    main: record?.main ?? "",
                    dir: path
                )

                estimatedBytes += APFSStorageAccounting.measureDirectory(at: path)?.uniqueBytes ?? 0
                let slotNums = Housekeeping.existingSlotNumbers(in: repo)
                removedLanes += removeRepoSlotsAndCaches(repo: repo, slotNumbers: slotNums, force: force, removedCaches: &removedCaches)
                try? fm.removeItem(atPath: path)
                removedRepos.append(record?.main.isEmpty == false ? record!.main : entry)
            }

            if ProcessRunner.resolveExecutable("xcrun", env: ProcessInfo.processInfo.environment) != nil {
                let pool = SimulatorPool(root: root, config: config.simPool, simctl: simctl)
                if let sims = try? pool.list() {
                    let devicesRoot = URL(fileURLWithPath: XCLaneLayout.coreSimulatorDevicesDir())
                    for sim in sims {
                        let simDir = devicesRoot.appendingPathComponent(sim.udid).path
                        estimatedBytes += APFSStorageAccounting.measureDirectory(at: simDir)?.uniqueBytes ?? 0
                    }
                }
                if let pruned = try? pool.prune(idleDays: 0, nowEpochMs: Int64(Date().timeIntervalSince1970 * 1000)) {
                    removedSimulators = pruned
                }
                _ = pool.pruneOrphanLocks()
            }

            if !keepShared {
                let sharedSDK = XCLaneLayout.sharedSDKCachesDir(root: root)
                if fm.fileExists(atPath: sharedSDK) {
                    estimatedBytes += APFSStorageAccounting.measureDirectory(at: sharedSDK)?.uniqueBytes ?? 0
                    if (try? fm.removeItem(atPath: sharedSDK)) != nil {
                        removedCaches.append("shared-sdk")
                    }
                }
            }
        } else {
            let repo = try GitClient.resolveRepo(from: targetDir, root: root)
            if fm.fileExists(atPath: repo.dir) {
                let slotNums = Housekeeping.existingSlotNumbers(in: repo)
                if keepShared {
                    for n in slotNums {
                        estimatedBytes += APFSStorageAccounting.measureDirectory(at: repo.slotPaths(n).dir)?.uniqueBytes ?? 0
                    }
                    estimatedBytes += APFSStorageAccounting.measureDirectory(at: repo.logsDir)?.uniqueBytes ?? 0
                    removedLanes = removeRepoSlotsAndCaches(
                        repo: repo,
                        slotNumbers: slotNums,
                        force: force,
                        includeSharedCaches: false,
                        removedCaches: &removedCaches
                    )
                } else {
                    estimatedBytes += APFSStorageAccounting.measureDirectory(at: repo.dir)?.uniqueBytes ?? 0
                    removedLanes = removeRepoSlotsAndCaches(
                        repo: repo,
                        slotNumbers: slotNums,
                        force: force,
                        includeSharedCaches: true,
                        removedCaches: &removedCaches
                    )
                    try? fm.removeItem(atPath: repo.dir)
                    removedRepos.append(repo.main)
                }
            }
        }

        let freeAfter = APFSStorageAccounting.volumeSpace(at: root)?.availableBytes
        let measuredFreed: Int64
        if let before = freeBefore, let after = freeAfter {
            measuredFreed = max(0, after - before)
        } else {
            measuredFreed = 0
        }

        return CleanReport(
            scope: scope,
            removedRepos: removedRepos,
            removedLanes: removedLanes,
            removedSimulators: removedSimulators,
            removedCaches: removedCaches,
            keptShared: keepShared,
            volumeFreeBeforeBytes: freeBefore,
            volumeFreeAfterBytes: freeAfter,
            measuredFreedBytes: measuredFreed,
            estimatedRemovedBytes: estimatedBytes
        )
    }

    private static func anySlotBusy(in repo: RepoIdentity) -> Bool {
        for n in Housekeeping.existingSlotNumbers(in: repo) {
            if KernelLock.isHeld(lockPath: repo.slotPaths(n).lock) {
                return true
            }
        }
        return false
    }

    private static func removeRepoSlotsAndCaches(
        repo: RepoIdentity,
        slotNumbers: [Int],
        force: Bool,
        includeSharedCaches: Bool = true,
        removedCaches: inout [String]
    ) -> Int {
        let fm = FileManager.default
        var count = 0
        for n in slotNumbers {
            if force {
                if !repo.main.isEmpty, fm.fileExists(atPath: repo.main) {
                    GitClient.unlockWorktree(in: repo.main, slotSrc: repo.slotPaths(n).src)
                }
                if (try? fm.removeItem(atPath: repo.slotPaths(n).dir)) != nil {
                    count += 1
                }
            } else {
                if (try? Housekeeping.removeSlotAtomically(repo: repo, slotNumber: n)) == true {
                    count += 1
                }
            }
        }
        if !repo.main.isEmpty, fm.fileExists(atPath: repo.main) {
            try? GitClient.pruneWorktrees(in: repo.main)
        }

        var cacheSpecs: [(String, String)] = [
            ("logs", repo.logsDir),
        ]
        if includeSharedCaches {
            cacheSpecs.append(contentsOf: [
                ("dsym-cache", repo.dsymCacheDir),
                ("source-packages-snapshot", repo.sourcePackagesSnapshotDir),
                ("package-cache", repo.packageCacheDir),
                ("compilation-cache", repo.compilationCacheDir),
            ])
        }
        for (label, path) in cacheSpecs where fm.fileExists(atPath: path) {
            if (try? fm.removeItem(atPath: path)) != nil {
                removedCaches.append(label)
            }
        }
        return count
    }
}
