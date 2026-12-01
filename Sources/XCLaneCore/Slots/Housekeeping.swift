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

public struct HousekeepingReport: Codable, Sendable, Equatable {
    public let removedOrphanRepos: [String]
    public let expiredSlots: [String]
    public let releasedOrphanSlots: [String]
    public let prunedDerivedDataSlots: [String]
    public let rotatedLogs: Int
    public let prunedSimulators: [String]
    public let prunedCacheItems: Int
    public let compilationCacheBytesBefore: Int64
    public let compilationCacheBytesAfter: Int64
    public let compilationCacheReset: Bool
    public let compilationCacheDetails: [RepoCompilationCacheSweep]
    public let prunedXCBuildDataCount: Int
    public let reclaimedXCBuildDataBytes: Int64

    private enum CodingKeys: String, CodingKey {
        case removedOrphanRepos
        case expiredSlots = "expiredLanes"
        case releasedOrphanSlots = "releasedOrphanLanes"
        case prunedDerivedDataSlots = "prunedDerivedDataLanes"
        case rotatedLogs
        case prunedSimulators
        case prunedCacheItems
        case compilationCacheBytesBefore
        case compilationCacheBytesAfter
        case compilationCacheReset
        case compilationCacheDetails
        case prunedXCBuildDataCount
        case reclaimedXCBuildDataBytes
    }

    public init(
        removedOrphanRepos: [String] = [],
        expiredSlots: [String] = [],
        releasedOrphanSlots: [String] = [],
        prunedDerivedDataSlots: [String] = [],
        rotatedLogs: Int = 0,
        prunedSimulators: [String] = [],
        prunedCacheItems: Int = 0,
        compilationCacheBytesBefore: Int64 = 0,
        compilationCacheBytesAfter: Int64 = 0,
        compilationCacheReset: Bool = false,
        compilationCacheDetails: [RepoCompilationCacheSweep] = [],
        prunedXCBuildDataCount: Int = 0,
        reclaimedXCBuildDataBytes: Int64 = 0
    ) {
        self.removedOrphanRepos = removedOrphanRepos
        self.expiredSlots = expiredSlots
        self.releasedOrphanSlots = releasedOrphanSlots
        self.prunedDerivedDataSlots = prunedDerivedDataSlots
        self.rotatedLogs = rotatedLogs
        self.prunedSimulators = prunedSimulators
        self.prunedCacheItems = prunedCacheItems
        self.compilationCacheBytesBefore = compilationCacheBytesBefore
        self.compilationCacheBytesAfter = compilationCacheBytesAfter
        self.compilationCacheReset = compilationCacheReset
        self.compilationCacheDetails = compilationCacheDetails
        self.prunedXCBuildDataCount = prunedXCBuildDataCount
        self.reclaimedXCBuildDataBytes = reclaimedXCBuildDataBytes
    }
}

public enum Housekeeping {
    public static let sweepIntervalSeconds: TimeInterval = 86_400
    public static let excessSlotIdleMs: Int64 = 86_400_000
    public static let missingSourceDerivedDataIdleMs: Int64 = 86_400_000
    public static let compilationCacheHardResetMultiplier: Int64 = 2
    public static let maxLogsPerRepo = 20

    private static let reservedRootEntries: Set<String> = [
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

    public static func listKnownRepos(in root: String) -> [String] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(atPath: root) else {
            return []
        }
        var seen = Set<String>()
        var repos: [String] = []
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
            let name: String
            if let data = try? Data(contentsOf: URL(fileURLWithPath: recordPath)),
               let record = try? JSONDecoder().decode(RepoRecord.self, from: data),
               !record.main.isEmpty
            {
                name = record.main
            } else {
                name = entry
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
        var totalCacheBefore: Int64 = 0
        var totalCacheAfter: Int64 = 0
        var cacheDetails: [RepoCompilationCacheSweep] = []
        var prunedXCBuildDataCount = 0
        var reclaimedXCBuildDataBytes: Int64 = 0

        let entries = (try? fm.contentsOfDirectory(atPath: root)) ?? []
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

            // Prune stale cached dSYMs, orphan SourcePackages snapshot, and oversized compilation cache when no slot in this repo is held
            if !hasAnyHeldSlot(in: repoDir) {
                let maxDsymAgeDays = max(config.slotIdleDays, 14)
                prunedCacheItems += pruneStaleDSYMs(in: repoIdentity.dsymCacheDir, maxAgeDays: maxDsymAgeDays, now: now)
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

        // Prune idle simulator clones when simctl is available
        var prunedSims: [String] = []
        if ProcessRunner.resolveExecutable("xcrun", env: ProcessInfo.processInfo.environment) != nil {
            let pool = SimulatorPool(root: root, config: config.simPool)
            if let removed = try? pool.prune(idleDays: config.simPool.idleDays, nowEpochMs: nowMs) {
                prunedSims = removed
            }
        }

        return HousekeepingReport(
            removedOrphanRepos: removedOrphans,
            expiredSlots: expiredSlots,
            releasedOrphanSlots: releasedOrphanSlots,
            prunedDerivedDataSlots: prunedDerivedDataSlots,
            rotatedLogs: rotatedLogs,
            prunedSimulators: prunedSims,
            prunedCacheItems: prunedCacheItems,
            compilationCacheBytesBefore: totalCacheBefore,
            compilationCacheBytesAfter: totalCacheAfter,
            compilationCacheReset: cacheDetails.contains(where: \.reset),
            compilationCacheDetails: cacheDetails,
            prunedXCBuildDataCount: prunedXCBuildDataCount,
            reclaimedXCBuildDataBytes: reclaimedXCBuildDataBytes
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
        now: Date = Date()
    ) -> Int {
        guard maxAgeDays > 0 else { return 0 }
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(atPath: dsymCacheDir) else {
            return 0
        }
        let maxAgeSeconds = TimeInterval(maxAgeDays) * 86_400
        var removed = 0
        for entry in entries where entry.hasSuffix(".dSYM") {
            let full = URL(fileURLWithPath: dsymCacheDir).appendingPathComponent(entry).path
            if let attrs = try? fm.attributesOfItem(atPath: full),
               let mtime = attrs[.modificationDate] as? Date,
               now.timeIntervalSince(mtime) > maxAgeSeconds
            {
                if (try? fm.removeItem(atPath: full)) != nil {
                    removed += 1
                }
            }
        }
        return removed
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
        let fm = FileManager.default
        guard fm.fileExists(atPath: path) else { return nil }
        var total: Int64 = 0
        let keys: [URLResourceKey] = [
            .totalFileAllocatedSizeKey,
            .fileAllocatedSizeKey,
            .fileSizeKey,
            .isRegularFileKey,
            .isSymbolicLinkKey,
        ]
        if let enumerator = fm.enumerator(
            at: URL(fileURLWithPath: path),
            includingPropertiesForKeys: keys,
            options: []
        ) {
            for case let fileURL as URL in enumerator {
                if let vals = try? fileURL.resourceValues(forKeys: Set(keys)),
                   vals.isSymbolicLink != true,
                   vals.isRegularFile == true
                {
                    let allocated = vals.totalFileAllocatedSize ?? vals.fileAllocatedSize ?? vals.fileSize ?? 0
                    total += Int64(allocated)
                }
            }
        }
        return total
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
