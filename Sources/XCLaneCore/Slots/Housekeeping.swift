import Darwin
import Foundation

public struct RepoRecord: Codable, Sendable, Equatable {
    public let main: String
    public let updatedAtEpochMs: Int64

    public init(main: String, updatedAtEpochMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) {
        self.main = main
        self.updatedAtEpochMs = updatedAtEpochMs
    }
}

public struct RepoCompilationCacheSweep: Codable, Sendable, Equatable {
    public let repoDir: String
    public let beforeBytes: Int64
    public let afterBytes: Int64
    public let pruned: Bool
    public let reset: Bool

    public init(
        repoDir: String,
        beforeBytes: Int64,
        afterBytes: Int64,
        pruned: Bool,
        reset: Bool
    ) {
        self.repoDir = repoDir
        self.beforeBytes = beforeBytes
        self.afterBytes = afterBytes
        self.pruned = pruned
        self.reset = reset
    }
}

public struct RetainedStorageItem: Codable, Sendable, Equatable {
    public let label: String
    public let bytes: Int64
    public let reason: String

    public init(label: String, bytes: Int64, reason: String) {
        self.label = label
        self.bytes = bytes
        self.reason = reason
    }
}

public struct DiskSpaceInfo: Codable, Sendable, Equatable {
    public let availableBytes: Int64
    public let totalBytes: Int64
    public let freePercent: Double
    public let lowDiskWarning: String?

    public init(
        availableBytes: Int64,
        totalBytes: Int64,
        freePercent: Double,
        lowDiskWarning: String? = nil
    ) {
        self.availableBytes = availableBytes
        self.totalBytes = totalBytes
        self.freePercent = freePercent
        self.lowDiskWarning = lowDiskWarning
    }
}

public struct HousekeepingReport: Codable, Sendable, Equatable {
    public let removedOrphanRepos: [String]
    public let expiredSlots: [String]
    public let releasedOrphanSlots: [String]
    public let prunedDerivedDataSlots: [String]
    public let rotatedLogs: Int
    public let prunedSimulators: [String]
    public let prunedSimulatorLocks: Int
    public let prunedCacheItems: Int
    public let prunedDSYMCount: Int
    public let reclaimedDSYMBytes: Int64
    public let compilationCacheBytesBefore: Int64
    public let compilationCacheBytesAfter: Int64
    public let compilationCacheReset: Bool
    public let compilationCacheDetails: [RepoCompilationCacheSweep]
    public let laneCompilationCacheBytesBefore: Int64
    public let laneCompilationCacheBytesAfter: Int64
    public let laneCompilationCacheReset: Bool
    public let prunedXCBuildDataCount: Int
    public let reclaimedXCBuildDataBytes: Int64
    public let prunedProductDirs: [String]
    public let reclaimedProductDirBytes: Int64
    public let evictedStorageLimitSlots: [String]
    public let reclaimedStorageLimitBytes: Int64
    public let keptItems: [RetainedStorageItem]
    public let diskSpace: DiskSpaceInfo?

    private enum CodingKeys: String, CodingKey {
        case removedOrphanRepos
        case expiredSlots = "expiredLanes"
        case releasedOrphanSlots = "releasedOrphanLanes"
        case prunedDerivedDataSlots = "prunedDerivedDataLanes"
        case rotatedLogs
        case prunedSimulators
        case prunedSimulatorLocks
        case prunedCacheItems
        case prunedDSYMCount
        case reclaimedDSYMBytes
        case compilationCacheBytesBefore
        case compilationCacheBytesAfter
        case compilationCacheReset
        case compilationCacheDetails
        case laneCompilationCacheBytesBefore
        case laneCompilationCacheBytesAfter
        case laneCompilationCacheReset
        case prunedXCBuildDataCount
        case reclaimedXCBuildDataBytes
        case prunedProductDirs
        case reclaimedProductDirBytes
        case evictedStorageLimitSlots = "evictedStorageLimitLanes"
        case reclaimedStorageLimitBytes
        case keptItems
        case diskSpace
    }

    public init(
        removedOrphanRepos: [String] = [],
        expiredSlots: [String] = [],
        releasedOrphanSlots: [String] = [],
        prunedDerivedDataSlots: [String] = [],
        rotatedLogs: Int = 0,
        prunedSimulators: [String] = [],
        prunedSimulatorLocks: Int = 0,
        prunedCacheItems: Int = 0,
        prunedDSYMCount: Int = 0,
        reclaimedDSYMBytes: Int64 = 0,
        compilationCacheBytesBefore: Int64 = 0,
        compilationCacheBytesAfter: Int64 = 0,
        compilationCacheReset: Bool = false,
        compilationCacheDetails: [RepoCompilationCacheSweep] = [],
        laneCompilationCacheBytesBefore: Int64 = 0,
        laneCompilationCacheBytesAfter: Int64 = 0,
        laneCompilationCacheReset: Bool = false,
        prunedXCBuildDataCount: Int = 0,
        reclaimedXCBuildDataBytes: Int64 = 0,
        prunedProductDirs: [String] = [],
        reclaimedProductDirBytes: Int64 = 0,
        evictedStorageLimitSlots: [String] = [],
        reclaimedStorageLimitBytes: Int64 = 0,
        keptItems: [RetainedStorageItem] = [],
        diskSpace: DiskSpaceInfo? = nil
    ) {
        self.removedOrphanRepos = removedOrphanRepos
        self.expiredSlots = expiredSlots
        self.releasedOrphanSlots = releasedOrphanSlots
        self.prunedDerivedDataSlots = prunedDerivedDataSlots
        self.rotatedLogs = rotatedLogs
        self.prunedSimulators = prunedSimulators
        self.prunedSimulatorLocks = prunedSimulatorLocks
        self.prunedCacheItems = prunedCacheItems
        self.prunedDSYMCount = prunedDSYMCount
        self.reclaimedDSYMBytes = reclaimedDSYMBytes
        self.compilationCacheBytesBefore = compilationCacheBytesBefore
        self.compilationCacheBytesAfter = compilationCacheBytesAfter
        self.compilationCacheReset = compilationCacheReset
        self.compilationCacheDetails = compilationCacheDetails
        self.laneCompilationCacheBytesBefore = laneCompilationCacheBytesBefore
        self.laneCompilationCacheBytesAfter = laneCompilationCacheBytesAfter
        self.laneCompilationCacheReset = laneCompilationCacheReset
        self.prunedXCBuildDataCount = prunedXCBuildDataCount
        self.reclaimedXCBuildDataBytes = reclaimedXCBuildDataBytes
        self.prunedProductDirs = prunedProductDirs
        self.reclaimedProductDirBytes = reclaimedProductDirBytes
        self.evictedStorageLimitSlots = evictedStorageLimitSlots
        self.reclaimedStorageLimitBytes = reclaimedStorageLimitBytes
        self.keptItems = keptItems
        self.diskSpace = diskSpace
    }
}

public enum Housekeeping {
    public static let sweepIntervalSeconds: TimeInterval = 86_400
    public static let excessSlotIdleMs: Int64 = 86_400_000
    public static let missingSourceDerivedDataIdleMs: Int64 = 86_400_000
    public static let compilationCacheHardResetMultiplier: Int64 = 2
    public static let maxLogsPerRepo = 20

    static let reservedRootEntries: Set<String> = [
        "permits",
        "gui-leases",
        "simulators",
        "shared-sdk",
        ".swept",
        ".last-env.json",
    ]

    public static func recordRepo(_ repo: RepoIdentity) {
        let record = RepoRecord(main: repo.main)
        let url = URL(fileURLWithPath: repo.repoRecordPath)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(record) {
            try? data.write(to: url, options: .atomic)
        }
    }

    static func enumerateRepoDirs(in root: String) -> [(entry: String, path: String, record: RepoRecord?)] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(atPath: root) else {
            return []
        }
        var results: [(entry: String, path: String, record: RepoRecord?)] = []
        for entry in entries.sorted() {
            if reservedRootEntries.contains(entry) || entry.hasPrefix(".") {
                continue
            }
            let repoDir = URL(fileURLWithPath: root).appendingPathComponent(entry).path
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: repoDir, isDirectory: &isDir), isDir.boolValue else {
                continue
            }
            let recordPath = URL(fileURLWithPath: repoDir).appendingPathComponent("repo.json").path
            let record = (try? Data(contentsOf: URL(fileURLWithPath: recordPath)))
                .flatMap { try? JSONDecoder().decode(RepoRecord.self, from: $0) }
            results.append((entry, repoDir, record))
        }
        return results
    }

    public static func listKnownRepos(in root: String) -> [String] {
        var seen = Set<String>()
        var repos: [String] = []
        for item in enumerateRepoDirs(in: root) {
            let name: String
            if let record = item.record, !record.main.isEmpty {
                name = record.main
            } else {
                name = item.entry
            }
            if seen.insert(name).inserted {
                repos.append(name)
            }
        }
        return repos.sorted()
    }

    @discardableResult
    public static func sweepIfDue(
        root: String,
        config: UserConfig,
        force: Bool = false,
        now: Date = Date()
    ) -> HousekeepingReport? {
        let fm = FileManager.default
        let stampPath = XCLaneLayout.sweptStampPath(root: root)

        if !force,
           let attrs = try? fm.attributesOfItem(atPath: stampPath),
           let mtime = attrs[.modificationDate] as? Date,
           now.timeIntervalSince(mtime) < sweepIntervalSeconds
        {
            return nil
        }

        try? fm.createDirectory(atPath: root, withIntermediateDirectories: true)
        try? Data("\(Int64(now.timeIntervalSince1970))\n".utf8)
            .write(to: URL(fileURLWithPath: stampPath), options: .atomic)

        let nowMs = Int64(now.timeIntervalSince1970 * 1000)
        var removedOrphans: [String] = []
        var expiredSlots: [String] = []
        var releasedOrphanSlots: [String] = []
        var prunedDerivedDataSlots: [String] = []
        var rotatedLogs = 0
        var prunedCacheItems = 0
        var prunedDSYMCount = 0
        var reclaimedDSYMBytes: Int64 = 0
        var totalCacheBefore: Int64 = 0
        var totalCacheAfter: Int64 = 0
        var cacheDetails: [RepoCompilationCacheSweep] = []
        var totalLaneCacheBefore: Int64 = 0
        var totalLaneCacheAfter: Int64 = 0
        var laneCacheReset = false
        var prunedXCBuildDataCount = 0
        var reclaimedXCBuildDataBytes: Int64 = 0
        var prunedProductDirs: [String] = []
        var reclaimedProductDirBytes: Int64 = 0

        for item in enumerateRepoDirs(in: root) {
            let entry = item.entry
            let repoDir = item.path
            let record = item.record

            if let record, !fm.fileExists(atPath: record.main) {
                if !hasAnyHeldSlot(in: repoDir) {
                    try? fm.removeItem(atPath: repoDir)
                    removedOrphans.append(entry)
                    continue
                }
            }

            // Expire excess slots (n > config.slots, idle > 24h) and dormant active slots (idle > slotIdleDays)
            let repoIdentity = RepoIdentity(
                worktree: record?.main ?? "",
                main: record?.main ?? "",
                dir: repoDir
            )
            let slotNumbers = existingSlotNumbers(in: repoIdentity)
            let dormantMs: Int64? = config.slotIdleDays > 0 ? Int64(config.slotIdleDays) * 86_400_000 : nil
            for n in slotNumbers {
                let paths = repoIdentity.slotPaths(n)
                let state = SlotState.loadMetadata(from: paths.state)
                if n > config.slots {
                    let lastUsed = state.usedAtEpochMs ?? 0
                    if nowMs - lastUsed > excessSlotIdleMs {
                        if (try? removeSlotAtomically(repo: repoIdentity, slotNumber: n)) == true {
                            expiredSlots.append("\(entry)#\(n)")
                        }
                        continue
                    }
                } else if let dormantMs, let lastUsed = state.usedAtEpochMs, lastUsed > 0, nowMs - lastUsed > dormantMs {
                    if (try? removeSlotAtomically(repo: repoIdentity, slotNumber: n)) == true {
                        expiredSlots.append("\(entry)#\(n)")
                    }
                    continue
                }

                // Detach slots whose linked worktree was deleted, and clear stale DerivedData after 24h idle.
                let sourceMissingPrecheck: Bool = {
                    if let src = state.source, !src.isEmpty {
                        return !fm.fileExists(atPath: src)
                    }
                    return false
                }()
                let unownedDerivedDataPrecheck = (state.source == nil && state.head != nil && fm.fileExists(atPath: paths.derivedData))
                if sourceMissingPrecheck || unownedDerivedDataPrecheck {
                    if let held = KernelLock.tryAcquire(
                        lockPath: paths.lock,
                        ownerPath: paths.owner,
                        label: "xclane-housekeeping-orphan-wt"
                    ) {
                        defer { held.release() }
                        var updated = SlotState.loadMetadata(from: paths.state)
                        if let src = updated.source, !src.isEmpty {
                            // Re-validate under lock in case another build rebound this slot concurrently.
                            guard !fm.fileExists(atPath: src) else {
                                continue
                            }
                            updated.source = nil
                            let lastUsed = updated.usedAtEpochMs ?? 0
                            if lastUsed > 0,
                               nowMs - lastUsed > missingSourceDerivedDataIdleMs,
                               clearSlotDerivedData(paths: paths, state: &updated, fileManager: fm)
                            {
                                prunedDerivedDataSlots.append("\(entry)#\(n)")
                            }
                            try? updated.saveMetadata(to: paths.state)
                            releasedOrphanSlots.append("\(entry)#\(n)")
                        } else if updated.head != nil {
                            let lastUsed = updated.usedAtEpochMs ?? 0
                            if lastUsed > 0,
                               nowMs - lastUsed > missingSourceDerivedDataIdleMs,
                               clearSlotDerivedData(paths: paths, state: &updated, fileManager: fm)
                            {
                                try? updated.saveMetadata(to: paths.state)
                                prunedDerivedDataSlots.append("\(entry)#\(n)")
                            }
                        }
                    }
                }
            }

            // Prune stale cached dSYMs (by age and LRU size cap), orphan SourcePackages snapshot, and oversized compilation cache when no slot in this repo is held
            if !hasAnyHeldSlot(in: repoDir) {
                let maxDsymAgeDays = max(config.slotIdleDays, 14)
                let dsymSweep = pruneStaleDSYMsWithMetrics(
                    in: repoIdentity.dsymCacheDir,
                    maxAgeDays: maxDsymAgeDays,
                    limitMB: config.dsymCacheLimitMB,
                    now: now
                )
                prunedDSYMCount += dsymSweep.removedCount
                reclaimedDSYMBytes += dsymSweep.reclaimedBytes
                prunedCacheItems += dsymSweep.removedCount
                if existingSlotNumbers(in: repoIdentity).isEmpty {
                    prunedCacheItems += pruneOrphanSourcePackagesSnapshot(in: repoIdentity)
                }
                let casMetrics = pruneCompilationCacheWithMetrics(
                    in: repoIdentity.compilationCacheDir,
                    limitMB: config.compilationCacheLimitMB
                )
                prunedCacheItems += casMetrics.pruned
                totalCacheBefore += casMetrics.beforeBytes
                totalCacheAfter += casMetrics.afterBytes
                if casMetrics.pruned > 0 || casMetrics.reset {
                    let normRepoDir = URL(fileURLWithPath: repoDir).standardizedFileURL.path
                    cacheDetails.append(
                        RepoCompilationCacheSweep(
                            repoDir: normRepoDir,
                            beforeBytes: casMetrics.beforeBytes,
                            afterBytes: casMetrics.afterBytes,
                            pruned: casMetrics.pruned > 0,
                            reset: casMetrics.reset
                        )
                    )
                }
            } else {
                let currentCasBytes = directoryPhysicalSizeBytes(at: repoIdentity.compilationCacheDir) ?? 0
                totalCacheBefore += currentCasBytes
                totalCacheAfter += currentCasBytes
            }

            let laneCasMetrics = pruneLaneCompilationCaches(repo: repoIdentity, config: config)
            totalLaneCacheBefore += laneCasMetrics.beforeBytes
            totalLaneCacheAfter += laneCasMetrics.afterBytes
            if laneCasMetrics.reset {
                laneCacheReset = true
            }
            prunedCacheItems += laneCasMetrics.prunedCount

            if config.productDirIdleDays > 0 {
                let prodSweep = pruneStaleProductDirs(repo: repoIdentity, idleDays: config.productDirIdleDays, now: now)
                prunedProductDirs.append(contentsOf: prodSweep.prunedDirs)
                reclaimedProductDirBytes += prodSweep.reclaimedBytes
            }

            for n in existingSlotNumbers(in: repoIdentity) {
                let paths = repoIdentity.slotPaths(n)
                guard let held = KernelLock.tryAcquire(
                    lockPath: paths.lock,
                    ownerPath: paths.owner,
                    label: "xclane-housekeeping-xcbd"
                ) else {
                    continue
                }
                defer { held.release() }
                let xcbd = pruneStaleXCBuildData(in: paths.derivedData)
                prunedXCBuildDataCount += xcbd.prunedCount
                reclaimedXCBuildDataBytes += xcbd.reclaimedBytes
            }

            // Rotate logs (keep newest 20)
            rotatedLogs += rotateLogs(in: repoIdentity.logsDir, keep: maxLogsPerRepo)
        }

        // Prune stale shared Apple SDK cache entries when no build permit is held
        let maxSharedSDKAgeDays = max(config.slotIdleDays, 14)
        prunedCacheItems += pruneStaleSharedSDKCaches(
            root: root,
            maxAgeDays: maxSharedSDKAgeDays,
            maxConcurrent: config.maxConcurrent,
            now: now
        )

        // Prune idle simulator clones & orphan sim locks when simctl is available
        var prunedSims: [String] = []
        var prunedSimLocks = 0
        if ProcessRunner.resolveExecutable("xcrun", env: ProcessInfo.processInfo.environment) != nil {
            let pool = SimulatorPool(root: root, config: config.simPool)
            if let simSweep = try? pool.pruneWithLockMetrics(idleDays: config.simPool.idleDays, nowEpochMs: nowMs) {
                prunedSims = simSweep.removedSimulators
                prunedSimLocks = simSweep.prunedOrphanLocks
            } else {
                prunedSimLocks = pool.pruneOrphanLocks()
            }
        }

        var evictedStorageLimitSlots: [String] = []
        var reclaimedStorageLimitBytes: Int64 = 0
        if let maxStorageBytes = effectiveMaxStorageBytes(root: root, config: config) {
            let eviction = enforceStorageLimit(root: root, config: config, limitBytes: maxStorageBytes)
            evictedStorageLimitSlots = eviction.evictedSlots
            reclaimedStorageLimitBytes = eviction.reclaimedBytes
        }

        let keptItems = collectKeptItems(root: root, config: config, now: now)
        let diskSpace = checkDiskSpace(at: root, config: config)

        return HousekeepingReport(
            removedOrphanRepos: removedOrphans,
            expiredSlots: expiredSlots,
            releasedOrphanSlots: releasedOrphanSlots,
            prunedDerivedDataSlots: prunedDerivedDataSlots,
            rotatedLogs: rotatedLogs,
            prunedSimulators: prunedSims,
            prunedSimulatorLocks: prunedSimLocks,
            prunedCacheItems: prunedCacheItems,
            prunedDSYMCount: prunedDSYMCount,
            reclaimedDSYMBytes: reclaimedDSYMBytes,
            compilationCacheBytesBefore: totalCacheBefore,
            compilationCacheBytesAfter: totalCacheAfter,
            compilationCacheReset: cacheDetails.contains(where: \.reset),
            compilationCacheDetails: cacheDetails,
            laneCompilationCacheBytesBefore: totalLaneCacheBefore,
            laneCompilationCacheBytesAfter: totalLaneCacheAfter,
            laneCompilationCacheReset: laneCacheReset,
            prunedXCBuildDataCount: prunedXCBuildDataCount,
            reclaimedXCBuildDataBytes: reclaimedXCBuildDataBytes,
            prunedProductDirs: prunedProductDirs,
            reclaimedProductDirBytes: reclaimedProductDirBytes,
            evictedStorageLimitSlots: evictedStorageLimitSlots,
            reclaimedStorageLimitBytes: reclaimedStorageLimitBytes,
            keptItems: keptItems,
            diskSpace: diskSpace
        )
    }

    static func activeXCBuildDataDirName(in xcbdURL: URL, fm: FileManager) -> String? {
        guard let entries = try? fm.contentsOfDirectory(
            at: xcbdURL,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }
        let dirs = entries.filter { $0.pathExtension == "xcbuilddata" }
        guard !dirs.isEmpty else { return nil }
        let dirNames = Set(dirs.map(\.lastPathComponent))

        let priorURL = xcbdURL.appendingPathComponent("prior-build-descriptions.txt")
        if let raw = try? String(contentsOf: priorURL, encoding: .utf8) {
            for candidateHash in raw.split(whereSeparator: \.isNewline).reversed() {
                let candidateName = "\(candidateHash.trimmingCharacters(in: .whitespacesAndNewlines)).xcbuilddata"
                if dirNames.contains(candidateName) {
                    return candidateName
                }
            }
        }

        let statePlistURL = xcbdURL.appendingPathComponent("build-state.plist")
        if let plistData = try? Data(contentsOf: statePlistURL),
           let plist = try? PropertyListSerialization.propertyList(from: plistData, options: [], format: nil) as? [String: Any],
           let activeID = plist["lastBuildDescriptionID"] as? String
        {
            let trimmed = activeID.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                let candidateName = trimmed.hasSuffix(".xcbuilddata") ? trimmed : "\(trimmed).xcbuilddata"
                if dirNames.contains(candidateName) {
                    return candidateName
                }
            }
        }

        return dirs.sorted { lhs, rhs in
            let lm = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let rm = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return lm > rm
        }.first?.lastPathComponent
    }

    @discardableResult
    public static func pruneStaleXCBuildData(
        in derivedDataPath: String
    ) -> (prunedCount: Int, reclaimedBytes: Int64) {
        let fm = FileManager.default
        let xcbdURL = URL(fileURLWithPath: derivedDataPath)
            .appendingPathComponent("Build")
            .appendingPathComponent("Intermediates.noindex")
            .appendingPathComponent("XCBuildData")
        guard fm.fileExists(atPath: xcbdURL.path),
              let activeName = activeXCBuildDataDirName(in: xcbdURL, fm: fm),
              let entries = try? fm.contentsOfDirectory(
                  at: xcbdURL,
                  includingPropertiesForKeys: nil,
                  options: [.skipsHiddenFiles]
              )
        else {
            return (0, 0)
        }

        var pruned = 0
        var reclaimed: Int64 = 0
        for item in entries where item.pathExtension == "xcbuilddata" && item.lastPathComponent != activeName {
            let size = directoryPhysicalSizeBytes(at: item.path) ?? 0
            if (try? fm.removeItem(at: item)) != nil {
                pruned += 1
                reclaimed += size
            }
        }
        return (pruned, reclaimed)
    }

    @discardableResult
    public static func removeSlotAtomically(
        repo: RepoIdentity,
        slotNumber: Int
    ) throws(XCLaneError) -> Bool {
        let paths = repo.slotPaths(slotNumber)
        let fm = FileManager.default
        guard fm.fileExists(atPath: paths.dir) else {
            return false
        }

        guard let held = KernelLock.tryAcquire(
            lockPath: paths.lock,
            ownerPath: paths.owner,
            label: "xclane-remove-slot"
        ) else {
            throw XCLaneError(
                .slotsBusy,
                "Lane \(slotNumber) is currently locked by an active process",
                details: ["lane": "\(slotNumber)"]
            )
        }
        defer { held.release() }

        if !repo.main.isEmpty, fm.fileExists(atPath: repo.main) {
            GitClient.unlockWorktree(in: repo.main, slotSrc: paths.src)
        }

        let parent = URL(fileURLWithPath: paths.dir).deletingLastPathComponent()
        let graveyard = parent.appendingPathComponent(".removed-\(slotNumber)-\(UUID().uuidString)").path

        if Darwin.rename(paths.dir, graveyard) != 0 {
            let err = errno
            throw XCLaneError(
                .internalError,
                "Failed to atomically move lane \(slotNumber) for removal: \(String(cString: strerror(err)))",
                details: ["lane": "\(slotNumber)", "path": paths.dir]
            )
        }

        try? fm.removeItem(atPath: graveyard)

        if !repo.main.isEmpty, fm.fileExists(atPath: repo.main) {
            try? GitClient.pruneWorktrees(in: repo.main)
        }

        return true
    }

    public static func existingSlotNumbers(in repo: RepoIdentity) -> [Int] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(atPath: repo.slotsDir) else {
            return []
        }
        return entries.compactMap { Int($0) }.filter { $0 >= 1 }.sorted()
    }

    public static func rotateLogs(in logsDir: String, keep: Int = maxLogsPerRepo) -> Int {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(atPath: logsDir) else {
            return 0
        }
        let logFiles: [(path: String, mtime: Date)] = entries.compactMap { name in
            guard name.hasSuffix(".log") else { return nil }
            let full = URL(fileURLWithPath: logsDir).appendingPathComponent(name).path
            let mtime = (try? fm.attributesOfItem(atPath: full)[.modificationDate] as? Date) ?? .distantPast
            return (full, mtime)
        }
        guard logFiles.count > keep else { return 0 }
        let sorted = logFiles.sorted { $0.mtime > $1.mtime }
        var deleted = 0
        for item in sorted.dropFirst(keep) {
            if (try? fm.removeItem(atPath: item.path)) != nil {
                deleted += 1
            }
        }
        return deleted
    }

    public static func pruneStaleDSYMs(
        in dsymCacheDir: String,
        maxAgeDays: Int,
        limitMB: Int = 0,
        now: Date = Date()
    ) -> Int {
        pruneStaleDSYMsWithMetrics(
            in: dsymCacheDir,
            maxAgeDays: maxAgeDays,
            limitMB: limitMB,
            now: now
        ).removedCount
    }

    @discardableResult
    public static func pruneStaleDSYMsWithMetrics(
        in dsymCacheDir: String,
        maxAgeDays: Int,
        limitMB: Int = 0,
        now: Date = Date()
    ) -> (removedCount: Int, reclaimedBytes: Int64) {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(atPath: dsymCacheDir) else {
            return (0, 0)
        }
        struct DSYMEntry {
            let path: String
            let mtime: Date
            let bytes: Int64
        }

        var dsyms: [DSYMEntry] = []
        for entry in entries where entry.hasSuffix(".dSYM") {
            let full = URL(fileURLWithPath: dsymCacheDir).appendingPathComponent(entry).path
            let mtime = (try? fm.attributesOfItem(atPath: full)[.modificationDate] as? Date) ?? .distantPast
            // Use apparentBytes so cached dSYMs still trigger LRU eviction even when clones live in productsDir.
            let bytes = APFSStorageAccounting.measureDirectory(at: full)?.apparentBytes ?? 0
            dsyms.append(DSYMEntry(path: full, mtime: mtime, bytes: bytes))
        }

        var removed = 0
        var reclaimed: Int64 = 0
        var kept: [DSYMEntry] = []
        let maxAgeSeconds = maxAgeDays > 0 ? TimeInterval(maxAgeDays) * 86_400 : nil

        for item in dsyms {
            if let maxAgeSeconds, now.timeIntervalSince(item.mtime) > maxAgeSeconds {
                if (try? fm.removeItem(atPath: item.path)) != nil {
                    removed += 1
                    reclaimed += item.bytes
                    continue
                }
            }
            kept.append(item)
        }

        if limitMB > 0 {
            let limitBytes = Int64(limitMB) * 1024 * 1024
            var totalRemaining = kept.reduce(Int64(0)) { $0 + $1.bytes }
            if totalRemaining > limitBytes {
                let oldestFirst = kept.sorted { lhs, rhs in
                    if lhs.mtime != rhs.mtime {
                        return lhs.mtime < rhs.mtime
                    }
                    return lhs.path < rhs.path
                }
                for item in oldestFirst where totalRemaining > limitBytes {
                    if (try? fm.removeItem(atPath: item.path)) != nil {
                        removed += 1
                        reclaimed += item.bytes
                        totalRemaining -= item.bytes
                    }
                }
            }
        }

        return (removed, reclaimed)
    }

    @discardableResult
    public static func pruneLaneCompilationCaches(
        repo: RepoIdentity,
        config: UserConfig
    ) -> (beforeBytes: Int64, afterBytes: Int64, reset: Bool, prunedCount: Int) {
        let fm = FileManager.default
        let perLaneLimitMB = SharedCacheManager.perLaneCompilationCacheLimitMB(config: config)
        let limitBytes = perLaneLimitMB > 0 ? Int64(perLaneLimitMB) * 1024 * 1024 : 0
        var totalBefore: Int64 = 0
        var totalAfter: Int64 = 0
        var anyReset = false
        var prunedCount = 0

        for n in existingSlotNumbers(in: repo) {
            let paths = repo.slotPaths(n)
            let casDir = SharedCacheManager.laneCompilationCacheDir(for: paths)
            guard fm.fileExists(atPath: casDir) else { continue }

            let initial = directoryPhysicalSizeBytes(at: casDir) ?? 0
            totalBefore += initial

            guard limitBytes > 0, initial > limitBytes else {
                totalAfter += initial
                continue
            }

            guard let held = KernelLock.tryAcquire(
                lockPath: paths.lock,
                ownerPath: paths.owner,
                label: "xclane-hk-lane-cas"
            ) else {
                totalAfter += initial
                continue
            }
            defer { held.release() }

            var casMetrics = pruneCompilationCacheWithMetrics(in: casDir, limitMB: perLaneLimitMB)
            if casMetrics.afterBytes > limitBytes {
                if let contents = try? fm.contentsOfDirectory(atPath: casDir) {
                    var cleared = false
                    for entry in contents {
                        let full = URL(fileURLWithPath: casDir).appendingPathComponent(entry).path
                        if (try? fm.removeItem(atPath: full)) != nil {
                            cleared = true
                        }
                    }
                    if cleared {
                        let afterClear = directoryPhysicalSizeBytes(at: casDir) ?? 0
                        casMetrics = (1, true, casMetrics.beforeBytes, afterClear)
                    }
                }
            }

            totalAfter += casMetrics.afterBytes
            if casMetrics.reset { anyReset = true }
            prunedCount += casMetrics.pruned
        }

        return (totalBefore, totalAfter, anyReset, prunedCount)
    }

    @discardableResult
    public static func pruneStaleProductDirs(
        repo: RepoIdentity,
        idleDays: Int,
        now: Date = Date()
    ) -> (prunedDirs: [String], reclaimedBytes: Int64) {
        guard idleDays > 0 else { return ([], 0) }
        let fm = FileManager.default
        let cutoffSeconds = TimeInterval(idleDays) * 86_400
        let repoName = URL(fileURLWithPath: repo.dir).lastPathComponent
        var prunedDirs: [String] = []
        var reclaimedBytes: Int64 = 0

        for n in existingSlotNumbers(in: repo) {
            let paths = repo.slotPaths(n)
            let productsURL = URL(fileURLWithPath: paths.derivedData)
                .appendingPathComponent("Build")
                .appendingPathComponent("Products")
            guard fm.fileExists(atPath: productsURL.path) else { continue }

            guard let held = KernelLock.tryAcquire(
                lockPath: paths.lock,
                ownerPath: paths.owner,
                label: "xclane-hk-products"
            ) else {
                continue
            }
            defer { held.release() }

            let state = SlotState.loadMetadata(from: paths.state)
            let activeFamily = BuildFlavor.normalizedSDKFamily(state.buildFlavor?.destinationFamily)
            let activeConfig = state.buildFlavor?.configuration?.lowercased()
            let activeDirName: String? = {
                if let activeFamily {
                    return "\(activeConfig ?? "debug")-\(activeFamily)"
                }
                return nil
            }()

            guard let children = try? fm.contentsOfDirectory(
                at: productsURL,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
            ) else {
                continue
            }

            let candidateDirs = children.filter { url in
                guard let vals = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                      vals.isSymbolicLink != true,
                      vals.isDirectory == true
                else {
                    return false
                }
                return url.lastPathComponent.contains("-")
            }
            guard candidateDirs.count > 1 else { continue }

            for dirURL in candidateDirs {
                let nameLower = dirURL.lastPathComponent.lowercased()
                if let activeDirName, nameLower == activeDirName {
                    continue
                }
                if let activeFamily, nameLower.hasSuffix("-\(activeFamily)") {
                    continue
                }
                guard let newest = newestModificationDate(at: dirURL, fileManager: fm),
                      now.timeIntervalSince(newest) > cutoffSeconds
                else {
                    continue
                }
                let size = directoryPhysicalSizeBytes(at: dirURL.path) ?? 0
                if (try? fm.removeItem(at: dirURL)) != nil {
                    prunedDirs.append("\(repoName)#\(n)/\(dirURL.lastPathComponent)")
                    reclaimedBytes += size
                }
            }
        }

        return (prunedDirs, reclaimedBytes)
    }

    public static func checkDiskSpace(
        at path: String,
        config: UserConfig,
        overrideAvailableBytes: Int64? = nil,
        overrideTotalBytes: Int64? = nil
    ) -> DiskSpaceInfo? {
        let space: (availableBytes: Int64, totalBytes: Int64)?
        if let avail = overrideAvailableBytes, let total = overrideTotalBytes {
            space = (avail, total)
        } else {
            space = APFSStorageAccounting.volumeSpace(at: path)
        }
        guard let space, space.totalBytes > 0 else { return nil }

        let freePercent = (Double(space.availableBytes) / Double(space.totalBytes)) * 100.0
        let gbThresholdBytes = Int64(config.lowDiskWarningGB) * 1024 * 1024 * 1024
        let belowGB = config.lowDiskWarningGB > 0 && space.availableBytes < gbThresholdBytes
        let belowPct = config.lowDiskWarningPercent > 0 && freePercent < Double(config.lowDiskWarningPercent)

        let warning: String?
        if belowGB || belowPct {
            let pctStr = String(format: "%.1f%%", freePercent)
            warning = "Low disk space: \(formatByteSize(space.availableBytes)) free (\(pctStr) of \(formatByteSize(space.totalBytes))). Run `xclane lanes prune` or `xclane clean` to reclaim space."
        } else {
            warning = nil
        }

        return DiskSpaceInfo(
            availableBytes: space.availableBytes,
            totalBytes: space.totalBytes,
            freePercent: freePercent,
            lowDiskWarning: warning
        )
    }

    public static func effectiveMaxStorageBytes(
        root: String,
        config: UserConfig
    ) -> Int64? {
        if let configured = config.maxStorageGB {
            if configured <= 0 { return nil }
            return Int64(configured) * 1024 * 1024 * 1024
        }
        guard let totalBytes = APFSStorageAccounting.volumeSpace(at: root)?.totalBytes,
              totalBytes > 0
        else {
            return nil
        }
        let derived = Int64(Double(totalBytes) * 0.15)
        let floorBytes: Int64 = 40 * 1024 * 1024 * 1024
        let capBytes: Int64 = 150 * 1024 * 1024 * 1024
        return min(capBytes, max(floorBytes, derived))
    }

    @discardableResult
    public static func enforceStorageLimit(
        root: String,
        config: UserConfig,
        limitBytes: Int64
    ) -> (evictedSlots: [String], reclaimedBytes: Int64) {
        guard limitBytes > 0 else { return ([], 0) }
        let pool = SimulatorPool(root: root, config: config.simPool)
        let sims = (try? pool.list()) ?? []
        let buckets = allStorageBuckets(root: root, sims: sims)
        let measurement = APFSStorageAccounting.measure(buckets: buckets)
        var currentTotal = measurement.totalUniqueBytes
        guard currentTotal > limitBytes else { return ([], 0) }

        struct EvictionCandidate {
            let label: String
            let paths: SlotPaths
            let usedAtEpochMs: Int64
        }

        let fm = FileManager.default
        var candidates: [EvictionCandidate] = []
        for item in enumerateRepoDirs(in: root) {
            let entry = item.entry
            let repoDir = item.path
            let repo = RepoIdentity(worktree: "", main: "", dir: repoDir)
            for n in existingSlotNumbers(in: repo) {
                let paths = repo.slotPaths(n)
                guard fm.fileExists(atPath: paths.derivedData), !KernelLock.isHeld(lockPath: paths.lock) else {
                    continue
                }
                let state = SlotState.loadMetadata(from: paths.state)
                candidates.append(
                    EvictionCandidate(
                        label: "\(entry)#\(n)",
                        paths: paths,
                        usedAtEpochMs: state.usedAtEpochMs ?? 0
                    )
                )
            }
        }

        candidates.sort { lhs, rhs in
            if lhs.usedAtEpochMs != rhs.usedAtEpochMs {
                return lhs.usedAtEpochMs < rhs.usedAtEpochMs
            }
            return lhs.label < rhs.label
        }

        var evicted: [String] = []
        var reclaimed: Int64 = 0

        for candidate in candidates {
            guard currentTotal > limitBytes else { break }
            guard let held = KernelLock.tryAcquire(
                lockPath: candidate.paths.lock,
                ownerPath: candidate.paths.owner,
                label: "xclane-storage-limit-evict"
            ) else {
                continue
            }
            defer { held.release() }

            var state = SlotState.loadMetadata(from: candidate.paths.state)
            let ddSize = directoryPhysicalSizeBytes(at: candidate.paths.derivedData) ?? 0
            if clearSlotDerivedData(paths: candidate.paths, state: &state, fileManager: fm) {
                try? state.saveMetadata(to: candidate.paths.state)
                evicted.append(candidate.label)
                reclaimed += ddSize
                currentTotal = max(0, currentTotal - ddSize)
            }
        }

        return (evicted, reclaimed)
    }

    static func allStorageBuckets(root: String, sims: [ManagedSimulatorInfo]) -> [APFSStorageAccounting.BucketInput] {
        var buckets: [APFSStorageAccounting.BucketInput] = []
        for item in enumerateRepoDirs(in: root) {
            let entry = item.entry
            let repoDir = item.path
            let repo = RepoIdentity(worktree: "", main: "", dir: repoDir)
            for n in existingSlotNumbers(in: repo) {
                buckets.append(.init(key: "repo:\(entry):lane:\(n)", path: repo.slotPaths(n).dir))
            }
            buckets.append(.init(key: "repo:\(entry):compilation", path: repo.compilationCacheDir))
            buckets.append(.init(key: "repo:\(entry):packages", path: repo.packageCacheDir))
            buckets.append(.init(key: "repo:\(entry):snapshot", path: repo.sourcePackagesSnapshotDir))
            buckets.append(.init(key: "repo:\(entry):dsym", path: repo.dsymCacheDir))
            buckets.append(.init(key: "repo:\(entry):logs", path: repo.logsDir))
        }
        buckets.append(.init(key: "sharedSDK", path: XCLaneLayout.sharedSDKCachesDir(root: root)))
        let devicesRoot = URL(fileURLWithPath: XCLaneLayout.coreSimulatorDevicesDir())
        for sim in sims {
            buckets.append(.init(
                key: "sim:\(sim.udid)",
                path: devicesRoot.appendingPathComponent(sim.udid).path
            ))
        }
        return buckets
    }

    public static func collectKeptItems(
        root: String,
        config: UserConfig,
        now: Date = Date()
    ) -> [RetainedStorageItem] {
        let pool = SimulatorPool(root: root, config: config.simPool)
        let sims = (try? pool.list()) ?? []
        let measurement = APFSStorageAccounting.measure(buckets: allStorageBuckets(root: root, sims: sims))

        var items: [RetainedStorageItem] = []
        for item in enumerateRepoDirs(in: root) {
            let entry = item.entry
            let repoDir = item.path
            let repo = RepoIdentity(worktree: "", main: "", dir: repoDir)

            for n in existingSlotNumbers(in: repo) {
                let bytes = measurement.uniqueByBucket["repo:\(entry):lane:\(n)"] ?? 0
                if bytes > 0 {
                    let paths = repo.slotPaths(n)
                    let busy = KernelLock.isHeld(lockPath: paths.lock)
                    let state = SlotState.loadMetadata(from: paths.state)
                    let reason: String
                    if busy {
                        reason = "busy (active lock)"
                    } else if let used = state.usedAtEpochMs, used > 0 {
                        let ageDays = max(0, Int(now.timeIntervalSince1970 - Double(used) / 1000.0) / 86_400)
                        reason = "used \(ageDays)d ago (laneIdleDays \(config.slotIdleDays))"
                    } else {
                        reason = "idle lane"
                    }
                    items.append(RetainedStorageItem(label: "\(entry) lane \(n)", bytes: bytes, reason: reason))

                    let laneCasDir = SharedCacheManager.laneCompilationCacheDir(for: paths)
                    if let laneCasBytes = directoryPhysicalSizeBytes(at: laneCasDir), laneCasBytes > 0 {
                        let perLaneMB = SharedCacheManager.perLaneCompilationCacheLimitMB(config: config)
                        let casReason = perLaneMB > 0
                            ? "lane-local Xcode compilation cache (limit \(perLaneMB) MB/lane)"
                            : "lane-local Xcode compilation cache (unlimited)"
                        items.append(RetainedStorageItem(label: "\(entry) lane \(n) Xcode compilation cache", bytes: laneCasBytes, reason: casReason))
                    }
                }
            }

            let dsymBytes = measurement.uniqueByBucket["repo:\(entry):dsym"] ?? 0
            if dsymBytes > 0 {
                let ageDays = max(config.slotIdleDays, 14)
                let limitNote = config.dsymCacheLimitMB > 0 ? "\(config.dsymCacheLimitMB) MB limit, " : ""
                items.append(RetainedStorageItem(
                    label: "\(entry) dsym-cache",
                    bytes: dsymBytes,
                    reason: "within \(limitNote)\(ageDays)d retention"
                ))
            }

            let snapBytes = measurement.uniqueByBucket["repo:\(entry):snapshot"] ?? 0
            if snapBytes > 0 {
                items.append(RetainedStorageItem(
                    label: "\(entry) source-packages-snapshot",
                    bytes: snapBytes,
                    reason: "shared APFS clone baseline for lanes"
                ))
            }

            let casBytes = measurement.uniqueByBucket["repo:\(entry):compilation"] ?? 0
            if casBytes > 0 {
                let casReason = config.compilationCacheLimitMB > 0
                    ? "within \(config.compilationCacheLimitMB) MB limit"
                    : "unlimited"
                items.append(RetainedStorageItem(
                    label: "\(entry) compilation-cache",
                    bytes: casBytes,
                    reason: casReason
                ))
            }
        }

        let sharedSDKBytes = measurement.uniqueByBucket["sharedSDK"] ?? 0
        if sharedSDKBytes > 0 {
            items.append(RetainedStorageItem(
                label: "shared-sdk",
                bytes: sharedSDKBytes,
                reason: "shared SDK caches within \(max(config.slotIdleDays, 14))d retention"
            ))
        }

        let simsTotal = sims.reduce(Int64(0)) { acc, sim in
            acc + (measurement.uniqueByBucket["sim:\(sim.udid)"] ?? 0)
        }
        if simsTotal > 0 {
            items.append(RetainedStorageItem(
                label: "simulators (\(sims.count))",
                bytes: simsTotal,
                reason: "idleDays \(config.simPool.idleDays)"
            ))
        }

        return Array(items.sorted { lhs, rhs in
            if lhs.bytes != rhs.bytes { return lhs.bytes > rhs.bytes }
            return lhs.label < rhs.label
        }.prefix(12))
    }

    @discardableResult
    public static func pruneOrphanSourcePackagesSnapshot(in repo: RepoIdentity) -> Int {
        let fm = FileManager.default
        let hasSnapshot = fm.fileExists(atPath: repo.sourcePackagesSnapshotDir)
        let hasMeta = fm.fileExists(atPath: repo.sourcePackagesSnapshotMetaPath)
        guard hasSnapshot || hasMeta else { return 0 }

        guard let held = KernelLock.tryAcquire(
            lockPath: repo.sourcePackagesSnapshotLockPath,
            ownerPath: repo.sourcePackagesSnapshotOwnerPath,
            label: "xclane-hk-sp-snapshot"
        ) else {
            return 0
        }
        defer { held.release() }

        // Re-validate under lock so concurrent lane creation or direct callers cannot delete an active snapshot.
        guard !hasAnyHeldSlot(in: repo.dir), existingSlotNumbers(in: repo).isEmpty else {
            return 0
        }

        var removedAny = false
        for path in [repo.sourcePackagesSnapshotDir, repo.sourcePackagesSnapshotMetaPath] {
            if fm.fileExists(atPath: path), (try? fm.removeItem(atPath: path)) != nil {
                removedAny = true
            }
        }
        return removedAny ? 1 : 0
    }

    @discardableResult
    public static func pruneStaleSharedSDKCaches(
        root: String,
        maxAgeDays: Int,
        maxConcurrent: Int,
        now: Date = Date()
    ) -> Int {
        guard maxAgeDays > 0,
              PermitPool.activeHolders(root: root, maxConcurrent: maxConcurrent).isEmpty
        else {
            return 0
        }

        let fm = FileManager.default
        let sharedRoot = URL(fileURLWithPath: XCLaneLayout.sharedSDKCachesDir(root: root))
        guard fm.fileExists(atPath: sharedRoot.path),
              (try? sharedRoot.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true
        else {
            return 0
        }

        let maxAgeSeconds = TimeInterval(maxAgeDays) * 86_400
        var removed = 0

        for subdir in SharedCacheManager.sharedSDKCacheSubdirNames {
            let dirURL = sharedRoot.appendingPathComponent(subdir)
            guard (try? dirURL.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true,
                  let children = try? fm.contentsOfDirectory(
                      at: dirURL,
                      includingPropertiesForKeys: [.contentModificationDateKey, .isDirectoryKey, .isSymbolicLinkKey],
                      options: []
                  )
            else {
                continue
            }

            for childURL in children {
                guard let newest = newestModificationDate(at: childURL, fileManager: fm),
                      now.timeIntervalSince(newest) > maxAgeSeconds
                else {
                    continue
                }
                guard PermitPool.activeHolders(root: root, maxConcurrent: maxConcurrent).isEmpty else {
                    return removed
                }
                if (try? fm.removeItem(at: childURL)) != nil {
                    removed += 1
                }
            }
        }
        return removed
    }

    private static func newestModificationDate(at url: URL, fileManager fm: FileManager) -> Date? {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .isDirectoryKey, .isSymbolicLinkKey]
        guard let rootVals = try? url.resourceValues(forKeys: keys),
              rootVals.isSymbolicLink != true
        else {
            return nil
        }

        var newest: Date? = rootVals.contentModificationDate
        if rootVals.isDirectory == true,
           let enumerator = fm.enumerator(
               at: url,
               includingPropertiesForKeys: [.contentModificationDateKey, .isSymbolicLinkKey],
               options: []
           )
        {
            for case let itemURL as URL in enumerator {
                guard let vals = try? itemURL.resourceValues(forKeys: [.contentModificationDateKey, .isSymbolicLinkKey]),
                      vals.isSymbolicLink != true,
                      let mtime = vals.contentModificationDate
                else {
                    continue
                }
                newest = newest.map { max($0, mtime) } ?? mtime
            }
        }
        return newest
    }

    public static func formatByteSize(_ bytes: Int64) -> String {
        let gb = Double(1024 * 1024 * 1024)
        let mb = Double(1024 * 1024)
        if Double(bytes) >= gb {
            return String(format: "%.2f GB", Double(bytes) / gb)
        }
        if Double(bytes) >= mb {
            return String(format: "%.1f MB", Double(bytes) / mb)
        }
        return "\(bytes) B"
    }

    @discardableResult
    public static func pruneCompilationCacheWithMetrics(
        in cacheDir: String,
        limitMB: Int
    ) -> (pruned: Int, reset: Bool, beforeBytes: Int64, afterBytes: Int64) {
        let fm = FileManager.default
        let initialSize = directoryPhysicalSizeBytes(at: cacheDir) ?? 0
        guard limitMB > 0, fm.fileExists(atPath: cacheDir) else {
            return (0, false, initialSize, initialSize)
        }

        let limitBytes = Int64(limitMB) * 1024 * 1024
        guard initialSize > limitBytes else {
            return (0, false, initialSize, initialSize)
        }

        if let xcrunPath = ProcessRunner.resolveExecutable("xcrun", env: ProcessInfo.processInfo.environment) {
            _ = try? ProcessRunner.runSync(
                executable: xcrunPath,
                arguments: ["llvm-cas", "--cas=\(cacheDir)", "--prune"]
            )
        }

        let afterPruneSize = directoryPhysicalSizeBytes(at: cacheDir) ?? 0
        let hardResetThreshold = limitBytes.multipliedReportingOverflow(by: compilationCacheHardResetMultiplier).overflow
            ? Int64.max
            : limitBytes * compilationCacheHardResetMultiplier
        var didReset = false
        if afterPruneSize > hardResetThreshold {
            if let entries = try? fm.contentsOfDirectory(atPath: cacheDir) {
                for entry in entries {
                    let full = URL(fileURLWithPath: cacheDir).appendingPathComponent(entry).path
                    if (try? fm.removeItem(atPath: full)) != nil {
                        didReset = true
                    }
                }
            }
        }

        let finalSize = directoryPhysicalSizeBytes(at: cacheDir) ?? 0
        let pruned = (didReset || finalSize < initialSize) ? 1 : 0
        return (pruned, didReset, initialSize, finalSize)
    }

    public static func directoryPhysicalSizeBytes(at path: String) -> Int64? {
        APFSStorageAccounting.measureDirectory(at: path)?.uniqueBytes
    }

    @discardableResult
    private static func clearSlotDerivedData(
        paths: SlotPaths,
        state: inout SlotState,
        fileManager fm: FileManager
    ) -> Bool {
        guard fm.fileExists(atPath: paths.derivedData) else {
            return false
        }
        try? fm.removeItem(atPath: paths.derivedData)
        state.buildFlavor = nil
        state.flavorCompiledCounts = [:]
        state.lastBuiltAtEpochMs = nil
        state.lastCacheEnabled = nil
        state.packageResolvedHash = nil
        return true
    }

    private static func hasAnyHeldSlot(in repoDir: String) -> Bool {
        let slotsDir = URL(fileURLWithPath: repoDir).appendingPathComponent("slots").path
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: slotsDir) else {
            return false
        }
        for entry in entries {
            let lockPath = URL(fileURLWithPath: slotsDir)
                .appendingPathComponent(entry)
                .appendingPathComponent("slot.lock")
                .path
            if KernelLock.isHeld(lockPath: lockPath) {
                return true
            }
        }
        return false
    }
}
