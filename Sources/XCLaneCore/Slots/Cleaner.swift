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
    staleCaches: Bool = false,
    confirmed: Bool = false,
    force: Bool = false,
    simctl: any SimctlRunning = LiveSimctlClient()
  ) throws(XCLaneError) -> CleanReport {
    guard confirmed else {
      let cmd: String
      if staleCaches {
        cmd = all ? "xclane clean --stale-caches --all --yes" : "xclane clean --stale-caches --yes"
      } else {
        cmd =
          all
          ? "xclane clean --all\(keepShared ? " --keep-shared" : "") --yes"
          : "xclane clean\(keepShared ? " --keep-shared" : "") --yes"
      }
      throw XCLaneError(
        .confirmationRequired,
        "Cleaning deletes cached lanes, dSYMs, snapshots, and build caches; pass `--yes` (or `confirm: true`) to proceed.",
        next: [NextAction(command: cmd, why: "confirm cleanup")]
      )
    }

    let fm = FileManager.default
    let targetDir = repoDir ?? cwd

    if staleCaches {
      return try cleanStaleCaches(
        root: root,
        config: config,
        targetDir: targetDir,
        all: all,
        keepShared: keepShared,
        force: force
      )
    }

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
        removedLanes += removeRepoSlotsAndCaches(
          repo: repo, slotNumbers: slotNums, force: force, removedCaches: &removedCaches)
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
        if let pruned = try? pool.prune(
          idleDays: 0, nowEpochMs: Int64(Date().timeIntervalSince1970 * 1000))
        {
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
            estimatedBytes +=
              APFSStorageAccounting.measureDirectory(at: repo.slotPaths(n).dir)?.uniqueBytes ?? 0
          }
          estimatedBytes +=
            APFSStorageAccounting.measureDirectory(at: repo.logsDir)?.uniqueBytes ?? 0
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

  private static func cleanStaleCaches(
    root: String,
    config: UserConfig,
    targetDir: String,
    all: Bool,
    keepShared: Bool,
    force: Bool
  ) throws(XCLaneError) -> CleanReport {
    let fm = FileManager.default
    let scope = all ? "stale-caches-all" : "stale-caches"
    let freeBefore = APFSStorageAccounting.volumeSpace(at: root)?.availableBytes
    var removedRepos: [String] = []
    var removedCaches: [String] = []
    var estimatedBytes: Int64 = 0

    let repos: [RepoIdentity]
    if all {
      repos = Housekeeping.enumerateRepoDirs(in: root).map { item in
        RepoIdentity(
          worktree: item.record?.main ?? "", main: item.record?.main ?? "", dir: item.path)
      }
    } else {
      repos = [try GitClient.resolveRepo(from: targetDir, root: root)]
    }

    let maxLogBytes: Int64? = config.logLimitMB > 0 ? Int64(config.logLimitMB) * 1024 * 1024 : nil
    let maxLogAgeDays: Int? = config.logRetentionDays > 0 ? config.logRetentionDays : nil
    let activePermits = PermitPool.activeHolders(root: root, maxConcurrent: config.maxConcurrent)

    for repo in repos {
      guard fm.fileExists(atPath: repo.dir) else { continue }
      let removedCachesStart = removedCaches.count
      let slotNums = Housekeeping.existingSlotNumbers(in: repo)
      let slotStates = slotNums.map { SlotState.loadMetadata(from: repo.slotPaths($0).state) }
      let cfgRoot = repo.worktree.isEmpty ? repo.main : repo.worktree
      let projCfg = cfgRoot.isEmpty ? nil : (try? ProjectConfig.load(repoRoot: cfgRoot))
      let casEnabled = (projCfg?.cache?.compilationCache ?? config.enableCompilationCache)
      let anyLaneUsedCAS = slotStates.contains { $0.lastCacheEnabled == true }
      let permitBusy = activePermits.contains { holder in
        guard let wt = holder.owner.worktree, !wt.isEmpty else { return false }
        return wt == repo.worktree || wt == repo.main
      }
      let repoBusy = Housekeeping.hasAnyHeldSlot(in: repo.dir) || permitBusy

      if !repoBusy || force {
        if (!casEnabled && !anyLaneUsedCAS) || force {
          if fm.fileExists(atPath: repo.compilationCacheDir) {
            let bytes =
              APFSStorageAccounting.measureDirectory(at: repo.compilationCacheDir)?.uniqueBytes ?? 0
            if (try? fm.removeItem(atPath: repo.compilationCacheDir)) != nil {
              estimatedBytes += bytes
              removedCaches.append("compilation-cache")
            }
          }
        }
        if fm.fileExists(atPath: repo.dsymCacheDir) {
          if !config.includeSimulatorDSYMs || force {
            let bytes =
              APFSStorageAccounting.measureDirectory(at: repo.dsymCacheDir)?.uniqueBytes ?? 0
            if (try? fm.removeItem(atPath: repo.dsymCacheDir)) != nil {
              estimatedBytes += bytes
              removedCaches.append("dsym-cache")
            }
          } else {
            let swept = Housekeeping.pruneStaleDSYMsWithMetrics(
              in: repo.dsymCacheDir, maxAgeDays: 7, limitMB: config.dsymCacheLimitMB)
            if swept.removedCount > 0 {
              estimatedBytes += swept.reclaimedBytes
              removedCaches.append("dsym-cache (pruned \(swept.removedCount))")
            }
          }
        }
      }

      // Prune stale .xcbuilddata bundles on unlocked lanes while keeping warm lanes intact.
      for n in slotNums {
        let paths = repo.slotPaths(n)
        guard
          let held = KernelLock.tryAcquire(
            lockPath: paths.lock,
            ownerPath: paths.owner,
            label: "xclane-clean-stale"
          )
        else {
          continue
        }
        defer { held.release() }
        let xcbd = Housekeeping.pruneStaleXCBuildData(in: paths.derivedData, keep: 1)
        if xcbd.prunedCount > 0 {
          estimatedBytes += xcbd.reclaimedBytes
          removedCaches.append("xcbuilddata (lane \(n): \(xcbd.prunedCount))")
        }
      }

      // Rotate logs using configured limits while preserving recent logs.
      let rotated = Housekeeping.rotateLogs(
        in: repo.logsDir,
        keep: Housekeeping.maxLogsPerRepo,
        maxBytes: maxLogBytes,
        maxAgeDays: maxLogAgeDays,
        protectNewerThanSeconds: 600
      )
      if rotated > 0 {
        removedCaches.append("logs (\(rotated) rotated)")
      }

      let repoLabel = repo.main.isEmpty ? repo.dir : repo.main
      if removedCaches.count > removedCachesStart && !repoLabel.isEmpty {
        removedRepos.append(repoLabel)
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
      removedLanes: 0,
      removedSimulators: [],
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
      ("logs", repo.logsDir)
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
