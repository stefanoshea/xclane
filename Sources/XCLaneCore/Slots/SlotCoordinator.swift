import Foundation

public struct SlotInfo: Codable, Sendable, Equatable {
  public let slot: Int
  public let busy: Bool
  public let status: String
  public let holder: LockOwner?
  public let source: String?
  public let sourceMissing: Bool
  public let lastSourceExists: Bool
  public let reusable: Bool
  public let head: String?
  public let usedAtEpochMs: Int64?
  public let lastBuiltAtEpochMs: Int64?
  public let lastCommandSeconds: Double?
  public let lastCacheEnabled: Bool?
  public let buildFlavor: BuildFlavor?
  public let dirtyCount: Int
  public let sizeBytes: Int64?
  public let compilationCacheBytes: Int64?

  private enum CodingKeys: String, CodingKey {
    case slot = "lane"
    case busy
    case status
    case holder
    case source
    case sourceMissing
    case lastSourceExists
    case reusable
    case head
    case usedAtEpochMs
    case lastBuiltAtEpochMs
    case lastCommandSeconds
    case lastCacheEnabled
    case buildFlavor
    case dirtyCount
    case sizeBytes
    case compilationCacheBytes
  }

  public init(
    slot: Int,
    busy: Bool,
    status: String? = nil,
    holder: LockOwner?,
    source: String?,
    sourceMissing: Bool = false,
    lastSourceExists: Bool? = nil,
    reusable: Bool? = nil,
    head: String?,
    usedAtEpochMs: Int64?,
    lastBuiltAtEpochMs: Int64? = nil,
    lastCommandSeconds: Double? = nil,
    lastCacheEnabled: Bool? = nil,
    buildFlavor: BuildFlavor?,
    dirtyCount: Int,
    sizeBytes: Int64? = nil,
    compilationCacheBytes: Int64? = nil
  ) {
    self.slot = slot
    self.busy = busy
    self.status =
      status ?? (busy ? "busy" : (head == nil ? "cold" : (buildFlavor == nil ? "synced" : "warm")))
    self.holder = holder
    self.source = source
    self.sourceMissing = sourceMissing
    self.lastSourceExists =
      lastSourceExists ?? (source.map { !$0.isEmpty && !sourceMissing } ?? false)
    self.reusable = reusable ?? !busy
    self.head = head
    self.usedAtEpochMs = usedAtEpochMs
    self.lastBuiltAtEpochMs = lastBuiltAtEpochMs
    self.lastCommandSeconds = lastCommandSeconds
    self.lastCacheEnabled = lastCacheEnabled
    self.buildFlavor = buildFlavor
    self.dirtyCount = dirtyCount
    self.sizeBytes = sizeBytes
    self.compilationCacheBytes = compilationCacheBytes
  }
}

public struct StorageBreakdown: Codable, Sendable, Equatable {
  public let slotsPhysicalBytes: Int64
  public let cachePhysicalBytes: Int64
  public let compilationCachePhysicalBytes: Int64
  public let packageCachePhysicalBytes: Int64
  public let sourcePackagesSnapshotPhysicalBytes: Int64
  public let dsymCachePhysicalBytes: Int64
  public let otherCachePhysicalBytes: Int64
  public let laneCompilationCachePhysicalBytes: Int64
  public let sharedSDKCachePhysicalBytes: Int64
  public let logsPhysicalBytes: Int64
  public let simulatorsPhysicalBytes: Int64
  public let totalPhysicalBytes: Int64
  public let totalApparentBytes: Int64
  public let sharedCloneSavingsBytes: Int64

  private enum CodingKeys: String, CodingKey {
    case slotsPhysicalBytes = "lanesPhysicalBytes"
    case cachePhysicalBytes
    case compilationCachePhysicalBytes
    case packageCachePhysicalBytes
    case sourcePackagesSnapshotPhysicalBytes
    case dsymCachePhysicalBytes
    case otherCachePhysicalBytes
    case laneCompilationCachePhysicalBytes
    case sharedSDKCachePhysicalBytes
    case logsPhysicalBytes
    case simulatorsPhysicalBytes
    case totalPhysicalBytes
    case totalApparentBytes
    case sharedCloneSavingsBytes
  }

  public init(
    slotsPhysicalBytes: Int64,
    cachePhysicalBytes: Int64,
    compilationCachePhysicalBytes: Int64 = 0,
    packageCachePhysicalBytes: Int64 = 0,
    sourcePackagesSnapshotPhysicalBytes: Int64 = 0,
    dsymCachePhysicalBytes: Int64 = 0,
    otherCachePhysicalBytes: Int64? = nil,
    laneCompilationCachePhysicalBytes: Int64 = 0,
    sharedSDKCachePhysicalBytes: Int64 = 0,
    logsPhysicalBytes: Int64,
    simulatorsPhysicalBytes: Int64,
    totalApparentBytes: Int64? = nil,
    sharedCloneSavingsBytes: Int64 = 0
  ) {
    self.slotsPhysicalBytes = slotsPhysicalBytes
    self.cachePhysicalBytes = cachePhysicalBytes
    self.compilationCachePhysicalBytes = compilationCachePhysicalBytes
    self.packageCachePhysicalBytes = packageCachePhysicalBytes
    self.sourcePackagesSnapshotPhysicalBytes = sourcePackagesSnapshotPhysicalBytes
    self.dsymCachePhysicalBytes = dsymCachePhysicalBytes
    let knownCache =
      compilationCachePhysicalBytes
      + packageCachePhysicalBytes
      + sourcePackagesSnapshotPhysicalBytes
      + dsymCachePhysicalBytes
    self.otherCachePhysicalBytes =
      otherCachePhysicalBytes ?? max(0, cachePhysicalBytes - knownCache)
    self.laneCompilationCachePhysicalBytes = laneCompilationCachePhysicalBytes
    self.sharedSDKCachePhysicalBytes = sharedSDKCachePhysicalBytes
    self.logsPhysicalBytes = logsPhysicalBytes
    self.simulatorsPhysicalBytes = simulatorsPhysicalBytes
    let uniqueTotal =
      slotsPhysicalBytes + cachePhysicalBytes + sharedSDKCachePhysicalBytes + logsPhysicalBytes
      + simulatorsPhysicalBytes
    self.totalPhysicalBytes = uniqueTotal
    self.totalApparentBytes = totalApparentBytes ?? uniqueTotal
    self.sharedCloneSavingsBytes = sharedCloneSavingsBytes
  }
}

public struct StatusReport: Codable, Sendable, Equatable {
  public let root: String
  public let maxConcurrent: Int
  public let configuredSlots: Int
  public let activePermits: [PermitHolder]
  public let waiters: [WaiterInfo]
  public let gui: XcodeGUIStatus
  public let repoWorktree: String?
  public let knownRepos: [String]?
  public let slots: [SlotInfo]
  public let simulators: [ManagedSimulatorInfo]
  public let storage: StorageBreakdown?
  public let diskSpace: DiskSpaceInfo?
  public let warnings: [String]

  private enum CodingKeys: String, CodingKey {
    case root
    case maxConcurrent
    case configuredSlots = "configuredLanes"
    case activePermits
    case waiters
    case gui
    case repoWorktree
    case knownRepos
    case slots = "lanes"
    case simulators
    case storage
    case diskSpace
    case warnings
  }

  public init(
    root: String,
    maxConcurrent: Int,
    configuredSlots: Int,
    activePermits: [PermitHolder],
    waiters: [WaiterInfo] = [],
    gui: XcodeGUIStatus,
    repoWorktree: String?,
    knownRepos: [String]? = nil,
    slots: [SlotInfo],
    simulators: [ManagedSimulatorInfo],
    storage: StorageBreakdown? = nil,
    diskSpace: DiskSpaceInfo? = nil,
    warnings: [String] = []
  ) {
    self.root = root
    self.maxConcurrent = maxConcurrent
    self.configuredSlots = configuredSlots
    self.activePermits = activePermits
    self.waiters = waiters
    self.gui = gui
    self.repoWorktree = repoWorktree
    self.knownRepos = knownRepos
    self.slots = slots
    self.simulators = simulators
    self.storage = storage
    self.diskSpace = diskSpace
    self.warnings = warnings
  }
}

public struct DoctorCheck: Codable, Sendable, Equatable {
  public let name: String
  public let ok: Bool
  public let detail: String

  public init(name: String, ok: Bool, detail: String) {
    self.name = name
    self.ok = ok
    self.detail = detail
  }
}

public struct DoctorReport: Codable, Sendable, Equatable {
  public let ok: Bool
  public let configPath: String
  public let root: String
  public let checks: [DoctorCheck]
  public let envDiff: EnvDiffReport?
  public let profile: BuildProfileReport?

  public init(
    ok: Bool,
    configPath: String,
    root: String,
    checks: [DoctorCheck],
    envDiff: EnvDiffReport? = nil,
    profile: BuildProfileReport? = nil
  ) {
    self.ok = ok
    self.configPath = configPath
    self.root = root
    self.checks = checks
    self.envDiff = envDiff
    self.profile = profile
  }
}

public struct SlotWarmRequest: Sendable {
  public let cwd: String
  public let slot: Int?
  public let count: Int?
  public let all: Bool
  public let force: Bool
  public let ifIdle: Bool
  public let lowPriority: Bool
  public let waitSeconds: Int?
  public let noYield: Bool
  public let noCache: Bool
  public let forceCache: Bool
  public let enableIndexStore: Bool?
  public let noSharedSDKCaches: Bool
  public let fastAgent: Bool?
  public let stallTimeoutSeconds: Int?
  public let explicitArgs: [String]
  public let rawEnv: [String: String]

  public init(
    cwd: String,
    slot: Int? = nil,
    count: Int? = nil,
    all: Bool = false,
    force: Bool = false,
    ifIdle: Bool = false,
    lowPriority: Bool = true,
    waitSeconds: Int? = nil,
    noYield: Bool = false,
    noCache: Bool = false,
    forceCache: Bool = false,
    enableIndexStore: Bool? = nil,
    noSharedSDKCaches: Bool = false,
    fastAgent: Bool? = nil,
    stallTimeoutSeconds: Int? = nil,
    explicitArgs: [String] = [],
    rawEnv: [String: String] = ProcessInfo.processInfo.environment
  ) {
    self.cwd = cwd
    self.slot = slot
    self.count = count
    self.all = all
    self.force = force
    self.ifIdle = ifIdle
    self.lowPriority = lowPriority
    self.waitSeconds = waitSeconds
    self.noYield = noYield
    self.noCache = noCache
    self.forceCache = forceCache
    self.enableIndexStore = enableIndexStore
    self.noSharedSDKCaches = noSharedSDKCaches
    self.fastAgent = fastAgent
    self.stallTimeoutSeconds = stallTimeoutSeconds
    self.explicitArgs = explicitArgs
    self.rawEnv = rawEnv
  }
}

public struct SlotWarmEntry: Codable, Sendable, Equatable {
  public let slot: Int
  public let status: String
  public let durationSeconds: Double
  public let compiledSwiftFiles: Int?
  public let error: String?

  private enum CodingKeys: String, CodingKey {
    case slot = "lane"
    case status
    case durationSeconds
    case compiledSwiftFiles
    case error
  }

  public init(
    slot: Int,
    status: String,
    durationSeconds: Double = 0,
    compiledSwiftFiles: Int? = nil,
    error: String? = nil
  ) {
    self.slot = slot
    self.status = status
    self.durationSeconds = durationSeconds
    self.compiledSwiftFiles = compiledSwiftFiles
    self.error = error
  }
}

public struct SlotWarmReport: Codable, Sendable, Equatable {
  public let ok: Bool
  public let repoWorktree: String
  public let head: String
  public let warmArgs: [String]
  public let lowPriority: Bool
  public let skippedReason: String?
  public let entries: [SlotWarmEntry]

  public init(
    ok: Bool,
    repoWorktree: String,
    head: String,
    warmArgs: [String],
    lowPriority: Bool,
    skippedReason: String? = nil,
    entries: [SlotWarmEntry]
  ) {
    self.ok = ok
    self.repoWorktree = repoWorktree
    self.head = head
    self.warmArgs = warmArgs
    self.lowPriority = lowPriority
    self.skippedReason = skippedReason
    self.entries = entries
  }
}

public struct WarmSlotCandidate: Sendable, Equatable {
  public let slotNumber: Int
  public let state: SlotState
  public let busy: Bool

  public init(slotNumber: Int, state: SlotState, busy: Bool) {
    self.slotNumber = slotNumber
    self.state = state
    self.busy = busy
  }
}

public struct XcodeBuildRunRequest: Sendable {
  public let args: [String]
  public let cwd: String
  public let requestedSlot: Int?
  public let waitSeconds: Int?
  public let noYield: Bool
  public let noCache: Bool
  public let forceCache: Bool
  public let enableIndexStore: Bool?
  public let noSharedSDKCaches: Bool
  public let fastAgent: Bool?
  public let affected: Bool
  public let affectedBase: String?
  public let simSlot: Bool?
  public let simDevice: String?
  public let simOS: String?
  public let shards: Int?
  public let lowPriority: Bool
  public let productsDir: String?
  public let productsBundlesOnly: Bool
  public let productsFilter: [String]
  public let includeSimulatorDSYMs: Bool
  public let skipUITests: Bool
  public let stallTimeoutSeconds: Int?
  public let enumerationStallTimeoutSeconds: Int?
  public let jobId: String?
  public let rawEnv: [String: String]

  public init(
    args: [String],
    cwd: String,
    requestedSlot: Int? = nil,
    waitSeconds: Int? = nil,
    noYield: Bool = false,
    noCache: Bool = false,
    forceCache: Bool = false,
    enableIndexStore: Bool? = nil,
    noSharedSDKCaches: Bool = false,
    fastAgent: Bool? = nil,
    affected: Bool = false,
    affectedBase: String? = nil,
    simSlot: Bool? = nil,
    simDevice: String? = nil,
    simOS: String? = nil,
    shards: Int? = nil,
    lowPriority: Bool = false,
    productsDir: String? = nil,
    productsBundlesOnly: Bool = false,
    productsFilter: [String] = [],
    includeSimulatorDSYMs: Bool = false,
    skipUITests: Bool = false,
    stallTimeoutSeconds: Int? = nil,
    enumerationStallTimeoutSeconds: Int? = nil,
    jobId: String? = nil,
    rawEnv: [String: String] = ProcessInfo.processInfo.environment
  ) {
    self.args = args
    self.cwd = cwd
    self.requestedSlot = requestedSlot
    self.waitSeconds = waitSeconds
    self.noYield = noYield
    self.noCache = noCache
    self.forceCache = forceCache
    self.enableIndexStore = enableIndexStore
    self.noSharedSDKCaches = noSharedSDKCaches
    self.fastAgent = fastAgent
    self.affected = affected
    self.affectedBase = affectedBase
    self.simSlot = simSlot
    self.simDevice = simDevice
    self.simOS = simOS
    self.shards = shards
    self.lowPriority = lowPriority
    self.productsDir = productsDir
    self.productsBundlesOnly = productsBundlesOnly
    self.productsFilter = productsFilter
    self.includeSimulatorDSYMs = includeSimulatorDSYMs
    self.skipUITests = skipUITests
    self.stallTimeoutSeconds = stallTimeoutSeconds
    self.enumerationStallTimeoutSeconds = enumerationStallTimeoutSeconds
    self.jobId = jobId
    self.rawEnv = rawEnv
  }
}

public struct CommandRunRequest: Sendable {
  public let command: [String]
  public let cwd: String
  public let requestedSlot: Int?
  public let waitSeconds: Int?
  public let noYield: Bool
  public let noCache: Bool
  public let stallTimeoutSeconds: Int?
  public let jobId: String?
  public let rawEnv: [String: String]

  public init(
    command: [String],
    cwd: String,
    requestedSlot: Int? = nil,
    waitSeconds: Int? = nil,
    noYield: Bool = false,
    noCache: Bool = false,
    stallTimeoutSeconds: Int? = nil,
    jobId: String? = nil,
    rawEnv: [String: String] = ProcessInfo.processInfo.environment
  ) {
    self.command = command
    self.cwd = cwd
    self.requestedSlot = requestedSlot
    self.waitSeconds = waitSeconds
    self.noYield = noYield
    self.noCache = noCache
    self.stallTimeoutSeconds = stallTimeoutSeconds
    self.jobId = jobId
    self.rawEnv = rawEnv
  }
}

public struct SlotCoordinator: Sendable {
  public let root: String
  public let config: UserConfig
  public let configPath: String
  public let simctl: any SimctlRunning

  public init(
    root: String,
    config: UserConfig,
    configPath: String = "",
    simctl: any SimctlRunning = LiveSimctlClient()
  ) {
    self.root = root
    self.config = config
    self.configPath = configPath
    self.simctl = simctl
  }

  public static func loadDefault(
    env: [String: String] = ProcessInfo.processInfo.environment,
    home: String? = nil
  ) throws(XCLaneError) -> SlotCoordinator {
    let resolvedHome = home ?? XCLaneLayout.effectiveHome(env: env)
    let cfgPath = XCLaneLayout.configPath(env: env, home: resolvedHome)
    let cfg = try UserConfig.load(from: cfgPath)
    let root = XCLaneLayout.slotsRoot(env: env, home: resolvedHome, configured: cfg.root)
    return SlotCoordinator(root: root, config: cfg, configPath: cfgPath)
  }

  /// Runs `xcodebuild` inside a warm synchronized build slot following the fixed lock order.
  public func runXcodebuild(
    _ request: XcodeBuildRunRequest,
    onStdout: @escaping @Sendable (Data) -> Void,
    onStderr: @escaping @Sendable (Data) -> Void,
    onStatus: (@Sendable (String) -> Void)? = nil
  ) async throws -> BuildSummary {
    let startTime = MonotonicClock.uptimeSeconds()
    let buildStartDate = Date()

    // Fast-path for project-independent xcodebuild flags (-version, -showsdks, -help, etc.)
    if XcodeBuildArgs.needsNoProject(request.args) {
      let env = EnvSanitizer.sanitize(request.rawEnv, config: config.env, cwd: request.cwd)
      let out = try await ProcessRunner.runStreaming(
        argv: ["xcodebuild"] + request.args,
        cwd: request.cwd,
        env: env,
        stallTimeoutSeconds: request.stallTimeoutSeconds ?? config.stallTimeoutSeconds,
        onStdout: onStdout,
        onStderr: onStderr
      )
      let parsed = DiagnosticParser.parse(output: out.stdout + "\n" + out.stderr)
      let failureTail: [String]? =
        (out.exitCode != 0 && parsed.errors.isEmpty && !parsed.tailLines.isEmpty)
        ? parsed.tailLines
        : nil
      return BuildSummary(
        ok: out.exitCode == 0,
        exitCode: out.exitCode,
        slot: 0,
        durationSeconds: max(0, MonotonicClock.uptimeSeconds() - startTime),
        syncedFiles: 0,
        compiledSwiftFiles: parsed.compiledSwiftFiles,
        errors: parsed.errors,
        warnings: parsed.warnings,
        warningBreakdown: DiagnosticParser.classifyWarnings(parsed.warnings, repoWorktree: nil),
        tests: parsed.tests,
        failureTail: failureTail
      )
    }

    let setup = try await Self.resolveRepoHeadAndStatus(
      cwd: request.cwd,
      root: root
    )
    let repo = setup.repo
    let head = setup.head
    let currentDirty = setup.dirty
    let projectConfig = try ProjectConfig.load(repoRoot: repo.worktree)

    if let productsDir = request.productsDir {
      let resolved = resolvePath(productsDir, against: request.cwd)
      try ProductHandout.checkProductsDestination(resolved)
    }

    var effectiveConfig = config
    if let projectCAS = projectConfig.cache?.compilationCache {
      effectiveConfig.enableCompilationCache = projectCAS
    }
    if let projectCASLimit = projectConfig.cache?.compilationCacheLimitMB {
      effectiveConfig.compilationCacheLimitMB = projectCASLimit
    }

    let schemeName = XcodeBuildArgs.extractScheme(from: request.args)
    let containerRel = XcodeBuildArgs.extractContainerPath(from: request.args)
    let schemeInfo: SchemeInfo? =
      if let schemeName {
        try? await Self.runBlockingOffPool {
          SchemeInspector.inspect(
            scheme: schemeName, repoRoot: repo.worktree, containerRelativePath: containerRel)
        }.get()
      } else {
        nil
      }

    let prepared = prepareEffectiveArgs(
      rawArgs: request.args,
      simDevice: request.simDevice,
      simOS: request.simOS,
      simSlot: request.simSlot,
      projectConfig: projectConfig,
      schemeInfo: schemeInfo
    )
    let effectiveInputArgs = prepared.args
    let willAutoLeaseSimulator = prepared.willAutoLeaseSimulator
    let defaultDestFamily = prepared.defaultDestinationFamily
    let isPhysicalOrNonSim = prepared.isPhysicalOrNonSim
    let rawActionsForConfig = XcodeBuildArgs.extractActions(from: effectiveInputArgs)
    let configActionClass: String =
      rawActionsForConfig.contains("archive") || rawActionsForConfig.contains("install")
      ? "archive"
      : (prepared.isTestLike ? "test" : "build")
    let defaultConfig = schemeInfo?.defaultConfiguration(forActionClass: configActionClass)

    let argsWithCache = SharedCacheManager.injectCacheArgs(
      into: effectiveInputArgs,
      repo: repo,
      config: effectiveConfig,
      disableCache: request.noCache,
      forceCache: request.forceCache,
      createDirectories: false
    )
    let currentCacheEnabled =
      !request.noCache && argsWithCache.contains("COMPILATION_CACHE_ENABLE_CACHING=YES")
    let argsWithOpt = SharedCacheManager.injectOptimizationArgs(
      into: argsWithCache,
      root: root,
      config: effectiveConfig,
      enableIndexStore: request.enableIndexStore,
      disableSharedSDKCaches: request.noSharedSDKCaches,
      fastAgent: request.fastAgent,
      willAutoLeaseSimulator: willAutoLeaseSimulator,
      createDirectories: false
    )

    let previewRewritten = XcodeBuildArgs.rewrite(
      args: argsWithOpt,
      cwd: request.cwd,
      worktree: repo.worktree,
      slotSrc: repo.worktree,
      slotDerivedData: "/tmp/xclane-preview-dd",
      defaultDestinationFamily: defaultDestFamily,
      defaultConfiguration: defaultConfig
    )

    let effectiveWait = request.waitSeconds ?? config.waitSeconds
    let shouldYield = !request.noYield && config.yieldToXcodeGUI

    // 1) Daily housekeeping sweep + low-disk check
    if let diskInfo = Housekeeping.checkDiskSpace(at: root, config: config),
      let warning = diskInfo.lowDiskWarning
    {
      onStatus?("⚠️ \(warning)")
    }
    let didResetCache = await runDailySweepAndReport(
      repo: repo,
      reportCacheEvents: currentCacheEnabled,
      onStatus: onStatus
    )
    let setupEnd = MonotonicClock.uptimeSeconds()
    try Task.checkCancellation()

    // 2) Xcode GUI Yield Gate
    let guiWatcher = XcodeGUIWatcher(root: root, config: config)
    if shouldYield {
      try await guiWatcher.waitUntilIdle(waitSeconds: effectiveWait, onWaitMessage: onStatus)
    }

    // 3) Acquire machine-wide permit (re-checking GUI yield before each attempt)
    let beforeAttempt: (@Sendable () async throws -> Void)? =
      shouldYield
      ? { @Sendable () async throws -> Void in
        try await guiWatcher.waitUntilIdle(waitSeconds: effectiveWait, onWaitMessage: onStatus)
      }
      : nil
    let isYieldBlocked: (@Sendable () async -> Bool)? =
      shouldYield
      ? { @Sendable () async -> Bool in
        await guiWatcher.status().busy
      }
      : nil
    let permit = try await PermitPool.acquire(
      root: root,
      maxConcurrent: config.maxConcurrent,
      waitSeconds: effectiveWait,
      label: "xcodebuild",
      worktree: repo.worktree,
      jobId: request.jobId,
      beforeAttempt: beforeAttempt,
      isYieldBlocked: isYieldBlocked,
      onWaitMessage: onStatus
    )
    defer { permit.release() }
    try Task.checkCancellation()

    // 4) Acquire best free repo slot via SlotSelector + KernelLock (with FIFO WaitQueue)
    let (slotPaths, slotLock, initialState) = try await acquireSlot(
      repo: repo,
      head: head,
      flavor: previewRewritten.flavor,
      currentDirtyPaths: currentDirty,
      laneRoles: projectConfig.lanes?.roles ?? [],
      requestedSlot: request.requestedSlot,
      waitSeconds: effectiveWait,
      label: "xcodebuild",
      jobId: request.jobId,
      onWaitMessage: onStatus
    )
    defer { slotLock.release() }
    try Task.checkCancellation()
    let acquireEnd = MonotonicClock.uptimeSeconds()
    let acquireLabel =
      initialState.head == nil
      ? "cold"
      : (initialState.buildFlavor == nil ? "synced, not built" : "warm")
    onStatus?("Lane \(slotPaths.n) acquired (\(acquireLabel))")

    // 5) Ensure locked detached git worktree, sync files, save state, run PrepareRunner
    let isWarmSlot = (initialState.head != nil)
    let previousFlavor = initialState.buildFlavor
    if !isWarmSlot || !currentDirty.isEmpty || initialState.source != repo.worktree {
      onStatus?("Lane \(slotPaths.n): syncing worktree...")
    }
    Housekeeping.recordRepo(repo)
    let isFreshCheckout = try GitClient.ensureDetachedWorktree(
      repoWorktree: repo.worktree,
      slotSrc: slotPaths.src,
      head: head,
      cleanUntracked: !isWarmSlot
    )
    let checkoutEnd = MonotonicClock.uptimeSeconds()

    var state = initialState
    let sameWorktree = (state.source == repo.worktree)
    let syncResult = try WorktreeMirror.syncInto(
      worktree: repo.worktree,
      head: head,
      slotSrc: slotPaths.src,
      files: &state.files,
      includeIgnored: projectConfig.sync.includeIgnored,
      sameWorktree: sameWorktree,
      precomputedDirty: currentDirty,
      precomputedUntracked: setup.untracked,
      precomputedTrackedOIDs: setup.trackedOIDs,
      precomputedSubmodules: setup.submodules,
      precomputedSrcStats: setup.srcStats,
      freshCheckoutAtHead: isFreshCheckout,
      stagedPaths: setup.stagedPaths
    )
    let postSyncNs = WorktreeMirror.currentRealtimeNs()

    state.source = repo.worktree
    state.head = head
    state.usedAtEpochMs = Int64(Date().timeIntervalSince1970 * 1000)
    state.dirtyPaths = Array(currentDirty).sorted()
    try state.saveMetadata(to: slotPaths.state)
    if syncResult.manifestMutated || !FileManager.default.fileExists(atPath: slotPaths.manifest) {
      try SlotState.saveManifest(state.files, to: slotPaths.manifest)
    }

    let rewritten = XcodeBuildArgs.rewrite(
      args: argsWithOpt,
      cwd: request.cwd,
      worktree: repo.worktree,
      slotSrc: slotPaths.src,
      slotDerivedData: slotPaths.derivedData,
      defaultDestinationFamily: defaultDestFamily,
      defaultConfiguration: defaultConfig
    )

    if let previousFlavor, !previousFlavor.isEquivalent(to: rewritten.flavor) {
      let flavorChangeDesc = previousFlavor.transitionDescription(to: rewritten.flavor)
      onStatus?(
        "Lane \(slotPaths.n): switched build flavor (\(flavorChangeDesc)); shared modules may rebuild"
      )
      if let prevCache = initialState.lastCacheEnabled, prevCache != currentCacheEnabled {
        onStatus?(
          "Lane \(slotPaths.n): switched cache mode (\(prevCache ? "--cache" : "default") -> \(currentCacheEnabled ? "--cache" : "default")); full rebuild expected — stick to one cache mode per repo to avoid duplicate DerivedData"
        )
      }
    }

    // Never pass XCLANE_WORKTREE into xcodebuild (Xcode hashes env into build plans),
    // and compare env stability before adding lane-specific XCLANE_LANE/XCLANE_SLOT/XCLANE_DERIVED_DATA.
    var env = EnvSanitizer.sanitize(request.rawEnv, config: config.env, cwd: rewritten.cwd)
    env.removeValue(forKey: "XCLANE_WORKTREE")
    var envForDiff = env
    envForDiff.removeValue(forKey: "PWD")
    _ = EnvSanitizer.diffFromLast(
      sanitizedEnv: envForDiff,
      statePath: XCLaneLayout.lastEnvPath(root: root),
      recordCurrent: true
    )
    env["XCLANE_LANE"] = "\(slotPaths.n)"
    env["XCLANE_SLOT"] = "\(slotPaths.n)"
    env["XCLANE_DERIVED_DATA"] = slotPaths.derivedData
    let syncEnd = MonotonicClock.uptimeSeconds()

    let checkoutElapsed = max(0, checkoutEnd - acquireEnd)
    let syncElapsed = max(0, syncEnd - checkoutEnd)
    if isWarmSlot {
      onStatus?(
        "Lane \(slotPaths.n): synced \(syncResult.copied) changed file(s) (\(syncResult.skippedStatHit) stat-skipped, \(syncResult.skippedOIDHit) OID-skipped) in \(String(format: "%.2fs", syncElapsed))"
      )
    } else {
      onStatus?(
        "Lane \(slotPaths.n): initialized cold lane checkout in \(String(format: "%.2fs", checkoutElapsed)); initial sync copied \(syncResult.copied) file(s) (\(syncResult.skippedContentMatch) verified against fresh checkout) in \(String(format: "%.2fs", syncElapsed))"
      )
    }

    let prepareResult = try PrepareRunner.runIfNeeded(
      slotSrc: slotPaths.src,
      projectConfig: projectConfig,
      env: env,
      state: &state,
      onLog: onStatus
    )
    if !prepareResult.executed.isEmpty {
      try state.saveMetadata(to: slotPaths.state)
    }
    let prepareEnd = MonotonicClock.uptimeSeconds()
    try Task.checkCancellation()

    // 6) Bootstrap shared SourcePackages, inject shared cache args, acquire simulator lease
    let hasExplicitClonedSourcePackages = SharedCacheManager.hasExplicitClonedSourcePackagesDirPath(
      in: rewritten.args)
    let bootstrapResult: SourcePackagesBootstrapResult
    if hasExplicitClonedSourcePackages {
      bootstrapResult = SourcePackagesBootstrapResult()
    } else {
      let slotCount = config.slots
      let containerRelPath = rewritten.containerRelativePath
      bootstrapResult = try await Self.runBlockingOffPool {
        SharedCacheManager.bootstrapSourcePackagesIfNeeded(
          repo: repo,
          targetSlot: slotPaths,
          slotCount: slotCount,
          containerRelPath: containerRelPath
        )
      }.get()
    }
    if bootstrapResult.bootstrapped, let desc = bootstrapResult.sourceDescription {
      onStatus?("Lane \(slotPaths.n): bootstrapped SourcePackages from \(desc)")
    }
    if let donorHash = bootstrapResult.donorPackageResolvedHash, state.packageResolvedHash == nil {
      state.packageResolvedHash = donorHash
    }

    let (pkgHash, pkgRevs): (String?, Set<String>) =
      hasExplicitClonedSourcePackages
      ? (nil, [])
      : SharedCacheManager.computePackageResolvedHash(
        in: slotPaths.src,
        containerRelPath: rewritten.containerRelativePath,
        slotCwd: rewritten.cwd
      )

    var finalArgs = SharedCacheManager.injectSlotPrefixMappings(
      into: rewritten.args,
      slotDir: slotPaths.dir
    )
    SharedCacheManager.ensureCacheDirectories(
      for: finalArgs,
      repo: repo,
      config: effectiveConfig,
      disableCache: request.noCache,
      forceCache: request.forceCache
    )
    SharedCacheManager.ensureSharedSDKCacheDirectories(
      for: finalArgs,
      root: root,
      config: effectiveConfig,
      disableSharedSDKCaches: request.noSharedSDKCaches
    )

    var hints: [String] = []
    var resolvedAffectedTargets: [String]? = nil
    let callerSpecifiedOnlyTesting = finalArgs.contains(where: {
      $0 == "-only-testing" || $0.hasPrefix("-only-testing:")
    })
    if request.affected && rewritten.isTestAction && !callerSpecifiedOnlyTesting {
      if let changed = try GitClient.changedPaths(
        in: repo.worktree,
        baseRef: request.affectedBase,
        currentDirty: currentDirty
      ) {
        if let graph = loadPIFGraphForRepo(repo: repo, primarySlot: slotPaths, currentHead: head) {
          let impact = graph.affectedTargets(forChangedPaths: changed)
          if !impact.requiresFullTestFallback {
            resolvedAffectedTargets = impact.affectedTestTargets
            if impact.affectedTestTargets.isEmpty {
              onStatus?(
                "Lane \(slotPaths.n): --affected found 0 impacted test target(s) across \(changed.count) changed file(s); skipping test execution"
              )
              let endTime = MonotonicClock.uptimeSeconds()
              let emptyTimings = BuildTimings(
                setupSeconds: max(0, setupEnd - startTime),
                acquireSeconds: max(0, acquireEnd - setupEnd),
                checkoutSeconds: checkoutElapsed,
                syncSeconds: syncElapsed,
                prepareSeconds: max(0, prepareEnd - syncEnd),
                bootstrapSeconds: max(0, endTime - prepareEnd),
                commandSeconds: 0,
                writeBackSeconds: 0,
                finalizeSeconds: 0,
                handoutSeconds: 0
              )
              return BuildSummary(
                ok: true,
                exitCode: 0,
                slot: slotPaths.n,
                durationSeconds: max(0, endTime - startTime),
                syncedFiles: syncResult.copied,
                compiledSwiftFiles: 0,
                warningsComplete: true,
                cacheReset: didResetCache ? true : nil,
                timings: emptyTimings,
                tests: TestSummary(passed: 0, failed: 0, skipped: 0, failures: []),
                affectedTargets: []
              )
            }
            for target in impact.affectedTestTargets {
              finalArgs.append("-only-testing:\(target)")
            }
            onStatus?(
              "Lane \(slotPaths.n): --affected running \(impact.affectedTestTargets.count) impacted test target(s): \(impact.affectedTestTargets.joined(separator: ", "))"
            )
          } else {
            onStatus?(
              "Lane \(slotPaths.n): --affected falling back to full tests (\(impact.fallbackReason ?? "graph unavailable"))"
            )
          }
        } else {
          onStatus?(
            "Lane \(slotPaths.n): --affected found no PIFCache yet; running full test suite")
        }
      } else {
        onStatus?(
          "Lane \(slotPaths.n): --affected falling back to full tests (no previous commit for HEAD~1)"
        )
      }
    }

    // UI test target awareness when -only-testing narrows to unit tests without -testPlan.
    let hasTestPlan = XcodeBuildArgs.extractTestPlan(from: finalArgs) != nil
    if rewritten.isTestAction && !hasTestPlan && (callerSpecifiedOnlyTesting || request.skipUITests)
    {
      let onlyTargets = Set(XcodeBuildArgs.extractOnlyTestingTargets(from: finalArgs))
      let skipTargets = Set(XcodeBuildArgs.extractSkipTestingTargets(from: finalArgs))
      let uiTargets = schemeInfo?.uiTestTargets ?? []
      let unreferencedUITargets = uiTargets.filter {
        !onlyTargets.contains($0) && !skipTargets.contains($0)
      }
      if !unreferencedUITargets.isEmpty {
        if request.skipUITests {
          for target in unreferencedUITargets {
            finalArgs.append("-skip-testing:\(target)")
          }
          onStatus?(
            "Lane \(slotPaths.n): skipping UI test target(s): \(unreferencedUITargets.joined(separator: ", "))"
          )
        } else {
          let skipFlags = unreferencedUITargets.map { "-skip-testing:\($0)" }.joined(separator: " ")
          let planNote =
            (schemeInfo?.testPlans.isEmpty == false)
            ? " or select a unit-only test plan (\(schemeInfo!.testPlans.joined(separator: ", ")))"
            : ""
          hints.append(
            "Scheme includes UI test target(s) (\(unreferencedUITargets.joined(separator: ", "))) that xcodebuild may still build and sign; pass \(skipFlags) or `--skip-ui-tests`\(planNote) to speed up unit test runs."
          )
        }
      }
    }

    let resolutionReason = SharedCacheManager.evaluatePackageResolution(
      args: finalArgs,
      slotDerivedData: slotPaths.derivedData,
      currentResolvedHash: pkgHash,
      currentRevisions: pkgRevs,
      recordedResolvedHash: state.packageResolvedHash,
      bootstrappedFromXcode: bootstrapResult.fromXcodeDerivedData
    )
    switch resolutionReason {
    case .skipOffline:
      finalArgs.append(contentsOf: [
        "-skipPackageUpdates", "-onlyUsePackageVersionsFromResolvedFile",
      ])
    case .formatChanged:
      onStatus?(
        "Lane \(slotPaths.n): package hash format changed; resolving Swift packages once...")
    case .coldSlot:
      onStatus?("Lane \(slotPaths.n): resolving Swift packages from network (cold lane)...")
    case .resolvedChanged:
      onStatus?(
        "Lane \(slotPaths.n): resolving Swift packages from network (Package.resolved changed)...")
    case .callerOverride, .noResolvedFile:
      break
    }

    var simLease: SimulatorLease?
    defer { simLease?.release() }

    let isShardedTest =
      (request.shards ?? 1) > 1
      && rewritten.isTestAction
      && request.simSlot != false
      && rewritten.explicitSimulatorUDID == nil
      && !(isPhysicalOrNonSim && request.simSlot != true)

    if isShardedTest, let requestedShards = request.shards {
      return try await runShardedTests(
        requestedShards: requestedShards,
        request: request,
        repo: repo,
        projectConfig: projectConfig,
        schemeInfo: schemeInfo,
        slotPaths: slotPaths,
        isWarmSlot: isWarmSlot,
        initialState: initialState,
        state: state,
        syncResult: syncResult,
        postSyncNs: postSyncNs,
        rewritten: rewritten,
        previousFlavor: previousFlavor,
        currentCacheEnabled: currentCacheEnabled,
        didResetCache: didResetCache,
        affectedTargets: resolvedAffectedTargets,
        hints: hints,
        finalArgs: finalArgs,
        env: env,
        effectiveWait: effectiveWait,
        startTime: startTime,
        buildStartDate: buildStartDate,
        setupEnd: setupEnd,
        acquireEnd: acquireEnd,
        checkoutElapsed: checkoutElapsed,
        syncElapsed: syncElapsed,
        syncEnd: syncEnd,
        prepareEnd: prepareEnd,
        onChildSpawn: { childPID in
          permit.updateOwner(childPid: childPID)
          slotLock.updateOwner(childPid: childPID)
        },
        onStdout: onStdout,
        onStderr: onStderr,
        onStatus: onStatus
      )
    }

    if (request.shards ?? 1) > 1,
      rewritten.isTestAction,
      request.simSlot != false,
      let explicitUDID = rewritten.explicitSimulatorUDID
    {
      onStatus?(
        "Lane \(slotPaths.n): explicit simulator id=\(explicitUDID) specified; running single-simulator test instead of sharding"
      )
    }

    let hasAnyDestination = finalArgs.contains("-destination")
    let wantsSimLease: Bool
    if isPhysicalOrNonSim && request.simSlot != true {
      wantsSimLease = false
      onStatus?(
        "Lane \(slotPaths.n): physical/non-simulator destination detected; skipping simulator clone lease"
      )
    } else {
      wantsSimLease = Self.shouldLeaseSimulator(
        simSlot: request.simSlot,
        simDevice: request.simDevice,
        hasSimulatorRequest: rewritten.simulatorRequest != nil,
        isTestAction: rewritten.isTestAction,
        hasAnyDestination: hasAnyDestination,
        autoLease: config.simPool.autoLease
      )
    }

    if wantsSimLease {
      let pool = SimulatorPool(root: root, config: config.simPool, simctl: simctl)
      if let simReq = rewritten.simulatorRequest {
        let explicitDestName = simReq.deviceName.isEmpty ? nil : simReq.deviceName
        let explicitDestOS = (simReq.osVersion?.isEmpty == false) ? simReq.osVersion : nil
        let platformDefaults = projectConfig.sim?.resolved(forPlatform: simReq.platform)
        let fallbackConfigName =
          simReq.platform.localizedCaseInsensitiveContains("iOS")
          ? config.simPool.defaultDeviceName
          : nil
        let deviceName =
          request.simDevice ?? explicitDestName ?? platformDefaults?.deviceName
          ?? fallbackConfigName
        let osVersion = request.simOS ?? explicitDestOS ?? platformDefaults?.osVersion
        onStatus?("Lane \(slotPaths.n): leasing simulator (\(simReq.platform))...")
        let lease = try await pool.lease(
          deviceName: deviceName,
          platform: simReq.platform,
          osVersion: osVersion,
          label: "xcodebuild-lane-\(slotPaths.n)",
          worktree: repo.worktree,
          jobId: request.jobId,
          waitSeconds: effectiveWait,
          onWaitMessage: onStatus
        )
        simLease = lease
        finalArgs = XcodeBuildArgs.replacingDestination(
          in: finalArgs,
          at: simReq.argIndex,
          platform: simReq.platform,
          udid: lease.udid
        )
        onStatus?("Lane \(slotPaths.n): leased simulator \(lease.name) (\(lease.udid))")
      } else if !hasAnyDestination {
        let targetPlatform: String = {
          if let p = schemeInfo?.platform, p.localizedCaseInsensitiveContains("Simulator") {
            return p
          }
          return "iOS Simulator"
        }()
        let platformDefaults = projectConfig.sim?.resolved(forPlatform: targetPlatform)
        let fallbackConfigName =
          targetPlatform.localizedCaseInsensitiveContains("iOS")
          ? config.simPool.defaultDeviceName
          : nil
        let deviceName =
          request.simDevice ?? platformDefaults?.deviceName ?? fallbackConfigName
        let osVersion = request.simOS ?? platformDefaults?.osVersion
        onStatus?("Lane \(slotPaths.n): leasing simulator (\(targetPlatform))...")
        let lease = try await pool.lease(
          deviceName: deviceName,
          platform: targetPlatform,
          osVersion: osVersion,
          label: "xcodebuild-lane-\(slotPaths.n)",
          worktree: repo.worktree,
          jobId: request.jobId,
          waitSeconds: effectiveWait,
          onWaitMessage: onStatus
        )
        simLease = lease
        finalArgs.append(contentsOf: [
          "-destination", "platform=\(targetPlatform),id=\(lease.udid)",
        ])
        onStatus?("Lane \(slotPaths.n): leased simulator \(lease.name) (\(lease.udid))")
      }
    } else if request.simSlot != false,
      rewritten.isTestAction,
      let explicitUDID = rewritten.explicitSimulatorUDID
    {
      let pool = SimulatorPool(root: root, config: config.simPool, simctl: simctl)
      onStatus?("Lane \(slotPaths.n): locking explicit simulator \(explicitUDID)...")
      let lease = try await pool.leaseExplicit(
        udid: explicitUDID,
        label: "xcodebuild-lane-\(slotPaths.n)",
        worktree: repo.worktree,
        jobId: request.jobId,
        waitSeconds: effectiveWait,
        onWaitMessage: onStatus
      )
      simLease = lease
      onStatus?("Lane \(slotPaths.n): locked explicit simulator \(explicitUDID)")
    } else if request.simSlot != false,
      let simReq = rewritten.simulatorRequest
    {
      // Disambiguate named simulator destinations for non-test builds without cloning,
      // booting, or locking (prevents xcodebuild exit 70 when multiple baselines match).
      let pool = SimulatorPool(root: root, config: config.simPool, simctl: simctl)
      let explicitDestOS = (simReq.osVersion?.isEmpty == false) ? simReq.osVersion : nil
      let explicitDestName = simReq.deviceName.isEmpty ? nil : simReq.deviceName
      let platformDefaults = projectConfig.sim?.resolved(forPlatform: simReq.platform)
      let fallbackConfigName =
        simReq.platform.localizedCaseInsensitiveContains("iOS")
        ? config.simPool.defaultDeviceName
        : nil
      let deviceName =
        request.simDevice ?? explicitDestName ?? platformDefaults?.deviceName ?? fallbackConfigName
      let osVersion =
        request.simOS ?? explicitDestOS
        ?? (explicitDestName == nil ? platformDefaults?.osVersion : nil)
      if let baseline = try? pool.resolveBaselineDevice(
        deviceName: deviceName,
        platform: simReq.platform,
        osVersion: osVersion
      ) {
        finalArgs = XcodeBuildArgs.replacingDestination(
          in: finalArgs,
          at: simReq.argIndex,
          platform: simReq.platform,
          udid: baseline.udid
        )
      }
    }

    if rewritten.isTestAction, let lease = simLease, !lease.isBooted {
      let udid = lease.udid
      let prebootPool = SimulatorPool(root: root, config: config.simPool, simctl: simctl)
      DispatchQueue.global(qos: .utility).async {
        prebootPool.prebootIfNeeded(udid: udid)
      }
    }

    let activePermitCount = Self.activeXcodeBuildPermitCount(
      root: root, maxConcurrent: config.maxConcurrent)
    let effectiveConcurrency = request.lowPriority ? max(2, activePermitCount) : activePermitCount
    let (cappedArgs, cappedJobs) = Self.injectConcurrencyJobCapIfNeeded(
      into: finalArgs,
      activePermitCount: effectiveConcurrency,
      processorCount: ProcessInfo.processInfo.activeProcessorCount
    )
    finalArgs = cappedArgs
    if let cappedJobs {
      onStatus?(
        "Lane \(slotPaths.n): capping -jobs to \(cappedJobs) (\(effectiveConcurrency)x concurrency cap)"
      )
    }

    // 7) Run xcodebuild with OutputPathMapper, log tee, env sanitization, and stall watchdog
    let logPath = makeLogPath(in: repo.logsDir, slot: slotPaths.n, label: "xcodebuild")
    let mapper = OutputPathMapper(slotSrc: slotPaths.src, worktree: repo.worktree)
    let stallTimeout = request.stallTimeoutSeconds ?? config.stallTimeoutSeconds
    let xcodebuildArgv =
      request.lowPriority
      ? ProcessRunner.wrapLowPriority(argv: ["xcodebuild"] + finalArgs, env: env)
      : ["xcodebuild"] + finalArgs
    onStatus?("Lane \(slotPaths.n): running xcodebuild (log: \(logPath))")
    let bootstrapEnd = MonotonicClock.uptimeSeconds()

    let diagnosticAccumulator = DiagnosticParser.StreamAccumulator()
    let processOut = try await ProcessRunner.runStreaming(
      argv: xcodebuildArgv,
      cwd: rewritten.cwd,
      env: env,
      mapper: mapper,
      logPath: logPath,
      stallTimeoutSeconds: stallTimeout,
      collectOutput: false,
      onSpawn: { childPID in
        permit.updateOwner(childPid: childPID)
        slotLock.updateOwner(childPid: childPID)
      },
      onMappedLine: { diagnosticAccumulator.consume(line: $0) },
      onStdout: onStdout,
      onStderr: onStderr
    )
    let commandEnd = MonotonicClock.uptimeSeconds()

    // 8) Write-back & product handout + UUID-cached dSYMs
    let writeBackResult =
      (try? WorktreeMirror.writeBack(
        slotSrc: slotPaths.src,
        worktree: repo.worktree,
        files: &state.files,
        terminatedBySignal: processOut.terminatedBySignal,
        submodules: syncResult.submodules,
        untrackedSinceNs: postSyncNs
      )) ?? WriteBackResult()
    if !writeBackResult.returned.isEmpty || !writeBackResult.deleted.isEmpty
      || !writeBackResult.conflicts.isEmpty
    {
      onStatus?(
        "Lane \(slotPaths.n): write-back returned=\(writeBackResult.returned.count) deleted=\(writeBackResult.deleted.count) conflicts=\(writeBackResult.conflicts.count)"
      )
    }
    let writeBackEnd = MonotonicClock.uptimeSeconds()

    let parsed = diagnosticAccumulator.finish()
    if !parsed.suiteDurations.isEmpty {
      TestTimingsStore.mergeAndSave(observed: parsed.suiteDurations, to: repo.testTimingsPath)
    }
    if processOut.exitCode != 0 && currentCacheEnabled && !parsed.cacheWarnings.isEmpty {
      hints.append(
        "Build failed with shared compilation cache (CAS) warnings; retry with `--no-cache` or run `xclane clean --stale-caches --yes`."
      )
    }

    let flavorKey = rewritten.flavor.cacheKey
    let prevFlavorCompiled = initialState.flavorCompiledCounts[flavorKey]
    let buildMeta = Self.evaluateBuildMetadata(
      isWarmSlot: isWarmSlot,
      actionClass: rewritten.flavor.actionClass,
      previousFlavor: previousFlavor,
      currentFlavor: rewritten.flavor,
      previousFlavorCompiledCount: prevFlavorCompiled,
      compiledSwiftFiles: parsed.compiledSwiftFiles
    )

    let manifestChanged =
      !writeBackResult.returned.isEmpty
      || !writeBackResult.deleted.isEmpty
      || writeBackResult.manifestMutated
    if manifestChanged {
      try? SlotState.saveManifest(state.files, to: slotPaths.manifest)
    }

    finalizeSlotStateAfterBuild(
      buildSucceeded: processOut.exitCode == 0,
      state: &state,
      slotPaths: slotPaths,
      repo: repo,
      rewritten: rewritten,
      rawArgs: request.args,
      cwd: request.cwd,
      currentCacheEnabled: currentCacheEnabled,
      commandSeconds: max(0, commandEnd - bootstrapEnd),
      compiledSwiftFiles: parsed.compiledSwiftFiles,
      prevFlavorCompiled: prevFlavorCompiled,
      writeBackChanged: !writeBackResult.returned.isEmpty || !writeBackResult.deleted.isEmpty
    )
    let finalizeEnd = MonotonicClock.uptimeSeconds()

    var handedOutProducts: [String] = []
    if processOut.exitCode == 0 {
      let includeDSYMs = shouldIncludeDSYMs(
        rewritten: rewritten, includeSimulatorDSYMs: request.includeSimulatorDSYMs)
      let handoutOptions = ProductHandoutOptions(
        activeSubdir: ProductHandout.activeProductsSubdirName(for: rewritten.flavor),
        bundlesOnly: request.productsBundlesOnly,
        filterPatterns: request.productsFilter,
        skipDSYMs: !includeDSYMs,
        modifiedAfter: buildStartDate
      )
      if let productsDir = request.productsDir {
        let dest = resolvePath(productsDir, against: request.cwd)
        handedOutProducts.append(
          contentsOf: handOutProducts(
            from: URL(fileURLWithPath: slotPaths.derivedData).appendingPathComponent(
              "Build/Products"
            ).path,
            to: dest,
            useCloneProducts: true,
            derivedData: slotPaths.derivedData,
            slotSrc: slotPaths.src,
            repo: repo,
            includeDSYMs: includeDSYMs,
            options: handoutOptions
          ))
      }
      if let ddAsked = rewritten.derivedDataAsked {
        let destProducts = URL(fileURLWithPath: ddAsked)
          .appendingPathComponent("Build")
          .appendingPathComponent("Products")
          .path
        handedOutProducts.append(
          contentsOf: handOutProducts(
            from: URL(fileURLWithPath: slotPaths.derivedData).appendingPathComponent(
              "Build/Products"
            ).path,
            to: destProducts,
            useCloneProducts: true,
            derivedData: slotPaths.derivedData,
            slotSrc: slotPaths.src,
            repo: repo,
            includeDSYMs: includeDSYMs,
            options: handoutOptions
          ))
      }
      for mapping in rewritten.handOut {
        if FileManager.default.fileExists(atPath: mapping.from) {
          handedOutProducts.append(
            contentsOf: handOutProducts(
              from: mapping.from,
              to: mapping.to,
              useCloneProducts: false,
              derivedData: slotPaths.derivedData,
              slotSrc: slotPaths.src,
              repo: repo,
              includeDSYMs: includeDSYMs
            ))
        }
      }
    }
    let endTime = MonotonicClock.uptimeSeconds()

    // 9) Populate BuildSummary
    let timings = BuildTimings(
      setupSeconds: max(0, setupEnd - startTime),
      acquireSeconds: max(0, acquireEnd - setupEnd),
      checkoutSeconds: checkoutElapsed,
      syncSeconds: syncElapsed,
      prepareSeconds: max(0, prepareEnd - syncEnd),
      bootstrapSeconds: max(0, bootstrapEnd - prepareEnd),
      commandSeconds: max(0, commandEnd - bootstrapEnd),
      writeBackSeconds: max(0, writeBackEnd - commandEnd),
      finalizeSeconds: max(0, finalizeEnd - writeBackEnd),
      handoutSeconds: max(0, endTime - finalizeEnd)
    )

    let warningsNote: String? =
      buildMeta.warningsComplete
      ? nil
      : "Warnings may be incomplete because this incremental build recompiled fewer Swift files than a full build."
    let failureTail: [String]? =
      (processOut.exitCode != 0 && parsed.errors.isEmpty && !parsed.tailLines.isEmpty)
      ? parsed.tailLines
      : nil
    let warningBreakdown = DiagnosticParser.classifyWarnings(
      parsed.warnings, repoWorktree: repo.worktree)

    return BuildSummary(
      ok: processOut.exitCode == 0,
      exitCode: processOut.exitCode,
      slot: slotPaths.n,
      durationSeconds: max(0, endTime - startTime),
      syncedFiles: syncResult.copied,
      compiledSwiftFiles: parsed.compiledSwiftFiles,
      simulator: simLease.map { "\($0.name) (\($0.udid))" },
      errors: parsed.errors,
      warnings: parsed.warnings,
      warningBreakdown: warningBreakdown,
      warningsComplete: buildMeta.warningsComplete,
      flavorSwitched: buildMeta.flavorSwitched,
      previousFlavor: buildMeta.previousFlavor,
      cacheWarnings: parsed.cacheWarnings,
      cacheReset: didResetCache ? true : nil,
      timings: timings,
      tests: parsed.tests,
      affectedTargets: resolvedAffectedTargets,
      products: handedOutProducts,
      logPath: logPath,
      warningsNote: warningsNote,
      failureTail: failureTail,
      hints: hints.isEmpty ? nil : hints
    )
  }

  /// Runs an arbitrary command inside a warm synchronized build slot following the fixed lock order.
  public func runCommand(
    _ request: CommandRunRequest,
    onStdout: @escaping @Sendable (Data) -> Void,
    onStderr: @escaping @Sendable (Data) -> Void,
    onStatus: (@Sendable (String) -> Void)? = nil
  ) async throws -> BuildSummary {
    guard !request.command.isEmpty else {
      throw XCLaneError(.usageError, "No command provided to run")
    }

    let startTime = MonotonicClock.uptimeSeconds()
    let setup = try await Self.resolveRepoHeadAndStatus(
      cwd: request.cwd,
      root: root
    )
    let repo = setup.repo
    let head = setup.head
    let currentDirty = setup.dirty
    let projectConfig = try ProjectConfig.load(repoRoot: repo.worktree)

    let effectiveWait = request.waitSeconds ?? config.waitSeconds
    let shouldYield = !request.noYield && config.yieldToXcodeGUI

    // 1) Daily housekeeping sweep
    _ = await runDailySweepAndReport(repo: repo, reportCacheEvents: false, onStatus: onStatus)
    let setupEnd = MonotonicClock.uptimeSeconds()
    try Task.checkCancellation()

    // 2) Xcode GUI Yield Gate
    let guiWatcher = XcodeGUIWatcher(root: root, config: config)
    if shouldYield {
      try await guiWatcher.waitUntilIdle(waitSeconds: effectiveWait, onWaitMessage: onStatus)
    }

    // 3) Machine-wide permit
    let cmdLabel = request.command[0]
    let beforeAttempt: (@Sendable () async throws -> Void)? =
      shouldYield
      ? { @Sendable () async throws -> Void in
        try await guiWatcher.waitUntilIdle(waitSeconds: effectiveWait, onWaitMessage: onStatus)
      }
      : nil
    let isYieldBlocked: (@Sendable () async -> Bool)? =
      shouldYield
      ? { @Sendable () async -> Bool in
        await guiWatcher.status().busy
      }
      : nil
    let permit = try await PermitPool.acquire(
      root: root,
      maxConcurrent: config.maxConcurrent,
      waitSeconds: effectiveWait,
      label: cmdLabel,
      worktree: repo.worktree,
      jobId: request.jobId,
      beforeAttempt: beforeAttempt,
      isYieldBlocked: isYieldBlocked,
      onWaitMessage: onStatus
    )
    defer { permit.release() }
    try Task.checkCancellation()

    // 4) Best free slot
    let (slotPaths, slotLock, initialState) = try await acquireSlot(
      repo: repo,
      head: head,
      flavor: nil,
      currentDirtyPaths: currentDirty,
      laneRoles: projectConfig.lanes?.roles ?? [],
      requestedSlot: request.requestedSlot,
      waitSeconds: effectiveWait,
      label: cmdLabel,
      jobId: request.jobId,
      onWaitMessage: onStatus
    )
    defer { slotLock.release() }
    try Task.checkCancellation()
    let acquireEnd = MonotonicClock.uptimeSeconds()

    // 5) Worktree + mirror + prepare
    Housekeeping.recordRepo(repo)
    let isFreshCheckout = try GitClient.ensureDetachedWorktree(
      repoWorktree: repo.worktree,
      slotSrc: slotPaths.src,
      head: head,
      cleanUntracked: initialState.head == nil
    )
    let checkoutEnd = MonotonicClock.uptimeSeconds()

    var state = initialState
    let sameWorktree = (state.source == repo.worktree)
    let syncResult = try WorktreeMirror.syncInto(
      worktree: repo.worktree,
      head: head,
      slotSrc: slotPaths.src,
      files: &state.files,
      includeIgnored: projectConfig.sync.includeIgnored,
      sameWorktree: sameWorktree,
      precomputedDirty: currentDirty,
      precomputedUntracked: setup.untracked,
      precomputedTrackedOIDs: setup.trackedOIDs,
      precomputedSubmodules: setup.submodules,
      precomputedSrcStats: setup.srcStats,
      freshCheckoutAtHead: isFreshCheckout,
      stagedPaths: setup.stagedPaths
    )
    let postSyncNs = WorktreeMirror.currentRealtimeNs()

    state.source = repo.worktree
    state.head = head
    state.usedAtEpochMs = Int64(Date().timeIntervalSince1970 * 1000)
    state.dirtyPaths = Array(currentDirty).sorted()
    try state.saveMetadata(to: slotPaths.state)
    if syncResult.manifestMutated || !FileManager.default.fileExists(atPath: slotPaths.manifest) {
      try SlotState.saveManifest(state.files, to: slotPaths.manifest)
    }

    let slotCwd = mapSubpath(request.cwd, from: repo.worktree, to: slotPaths.src)
    var env = EnvSanitizer.sanitize(request.rawEnv, config: config.env, cwd: slotCwd)
    env["XCLANE_LANE"] = "\(slotPaths.n)"
    env["XCLANE_SLOT"] = "\(slotPaths.n)"
    env["XCLANE_DERIVED_DATA"] = slotPaths.derivedData
    env["XCLANE_WORKTREE"] = repo.worktree
    let syncEnd = MonotonicClock.uptimeSeconds()

    let prepareResult = try PrepareRunner.runIfNeeded(
      slotSrc: slotPaths.src,
      projectConfig: projectConfig,
      env: env,
      state: &state,
      onLog: onStatus
    )
    if !prepareResult.executed.isEmpty {
      try state.saveMetadata(to: slotPaths.state)
    }
    let prepareEnd = MonotonicClock.uptimeSeconds()
    try Task.checkCancellation()

    // 6) Run streaming command
    let logPath = makeLogPath(in: repo.logsDir, slot: slotPaths.n, label: "run")
    onStatus?("Lane \(slotPaths.n): running command (log: \(logPath))")
    let mapper = OutputPathMapper(slotSrc: slotPaths.src, worktree: repo.worktree)
    let stallTimeout = request.stallTimeoutSeconds ?? config.stallTimeoutSeconds
    let bootstrapEnd = MonotonicClock.uptimeSeconds()

    let processOut = try await ProcessRunner.runStreaming(
      argv: request.command,
      cwd: slotCwd,
      env: env,
      mapper: mapper,
      logPath: logPath,
      stallTimeoutSeconds: stallTimeout,
      onSpawn: { childPID in
        permit.updateOwner(childPid: childPID)
        slotLock.updateOwner(childPid: childPID)
      },
      onStdout: onStdout,
      onStderr: onStderr
    )
    let commandEnd = MonotonicClock.uptimeSeconds()

    // 7) Write-back
    let writeBackResult =
      (try? WorktreeMirror.writeBack(
        slotSrc: slotPaths.src,
        worktree: repo.worktree,
        files: &state.files,
        terminatedBySignal: processOut.terminatedBySignal,
        submodules: syncResult.submodules,
        untrackedSinceNs: postSyncNs
      )) ?? WriteBackResult()
    let writeBackEnd = MonotonicClock.uptimeSeconds()
    if !writeBackResult.returned.isEmpty
      || !writeBackResult.deleted.isEmpty
      || writeBackResult.manifestMutated
    {
      try? SlotState.saveManifest(state.files, to: slotPaths.manifest)
      state.usedAtEpochMs = Int64(Date().timeIntervalSince1970 * 1000)
      if state.lastCommandSeconds == nil {
        state.lastCommandSeconds = max(0, commandEnd - bootstrapEnd)
      }
      try? state.saveMetadata(to: slotPaths.state)
    } else if state.lastCommandSeconds == nil {
      state.lastCommandSeconds = max(0, commandEnd - bootstrapEnd)
      try? state.saveMetadata(to: slotPaths.state)
    }

    let parsed = DiagnosticParser.parse(output: processOut.stdout + "\n" + processOut.stderr)
    let endTime = MonotonicClock.uptimeSeconds()
    let timings = BuildTimings(
      setupSeconds: max(0, setupEnd - startTime),
      acquireSeconds: max(0, acquireEnd - setupEnd),
      checkoutSeconds: max(0, checkoutEnd - acquireEnd),
      syncSeconds: max(0, syncEnd - checkoutEnd),
      prepareSeconds: max(0, prepareEnd - syncEnd),
      bootstrapSeconds: max(0, bootstrapEnd - prepareEnd),
      commandSeconds: max(0, commandEnd - bootstrapEnd),
      writeBackSeconds: max(0, writeBackEnd - commandEnd),
      finalizeSeconds: max(0, endTime - writeBackEnd)
    )
    let failureTail: [String]? =
      (processOut.exitCode != 0 && parsed.errors.isEmpty && !parsed.tailLines.isEmpty)
      ? parsed.tailLines
      : nil
    return BuildSummary(
      ok: processOut.exitCode == 0,
      exitCode: processOut.exitCode,
      slot: slotPaths.n,
      durationSeconds: max(0, endTime - startTime),
      syncedFiles: syncResult.copied,
      compiledSwiftFiles: parsed.compiledSwiftFiles,
      errors: parsed.errors,
      warnings: parsed.warnings,
      warningBreakdown: DiagnosticParser.classifyWarnings(
        parsed.warnings, repoWorktree: repo.worktree),
      cacheWarnings: parsed.cacheWarnings,
      timings: timings,
      tests: parsed.tests,
      logPath: logPath,
      failureTail: failureTail
    )
  }

  public func status(from cwd: String, sizes: Bool = false) async -> StatusReport {
    let permits = PermitPool.activeHolders(root: root, maxConcurrent: config.maxConcurrent)
    let permitWaiters = PermitPool.activeWaiters(root: root)
    let guiWatcher = XcodeGUIWatcher(root: root, config: config)
    let guiStatus = await guiWatcher.status(sampleProcessCPU: false)

    let coordinator = self
    let snapshot = try? await Self.runBlockingOffPool { () -> StatusReport in
      let repo = try? GitClient.resolveRepo(from: cwd, root: coordinator.root)
      // Always fetch slot metadata without sizes first so APFSStorageAccounting walks each lane once.
      var slots: [SlotInfo] =
        if let repo {
          (try? coordinator.listSlots(for: repo, sizes: false)) ?? []
        } else {
          []
        }
      var allWaiters = permitWaiters
      if let repo {
        let laneQueue = URL(fileURLWithPath: repo.slotsDir).appendingPathComponent("queue").path
        allWaiters.append(contentsOf: WaitQueue.activeWaiters(in: laneQueue))
      }

      let simPool = SimulatorPool(
        root: coordinator.root, config: coordinator.config.simPool, simctl: coordinator.simctl)
      let sims = (try? simPool.list()) ?? []
      let diskSpace = Housekeeping.checkDiskSpace(at: coordinator.root, config: coordinator.config)
      var warnings: [String] = diskSpace?.lowDiskWarning.map { [$0] } ?? []

      let storage: StorageBreakdown?
      if sizes {
        var buckets: [APFSStorageAccounting.BucketInput] = []
        if let repo {
          for slot in slots {
            let paths = repo.slotPaths(slot.slot)
            let laneCasDir = SharedCacheManager.laneCompilationCacheDir(for: paths)
            buckets.append(
              .init(
                key: "lane:\(slot.slot)",
                path: paths.dir,
                excludingSubpaths: [laneCasDir]
              ))
            buckets.append(.init(key: "lane-cas:\(slot.slot)", path: laneCasDir))
          }
          buckets.append(.init(key: "cache:compilation", path: repo.compilationCacheDir))
          buckets.append(.init(key: "cache:packages", path: repo.packageCacheDir))
          buckets.append(.init(key: "cache:snapshot", path: repo.sourcePackagesSnapshotDir))
          buckets.append(.init(key: "cache:dsym", path: repo.dsymCacheDir))
          buckets.append(
            .init(
              key: "cache:other",
              path: repo.cacheDir,
              excludingSubpaths: [
                repo.compilationCacheDir,
                repo.packageCacheDir,
                repo.sourcePackagesSnapshotDir,
                repo.dsymCacheDir,
              ]
            ))
          buckets.append(.init(key: "logs", path: repo.logsDir))
        }
        buckets.append(
          .init(key: "sharedSDK", path: XCLaneLayout.sharedSDKCachesDir(root: coordinator.root)))
        let devicesRoot = URL(fileURLWithPath: XCLaneLayout.coreSimulatorDevicesDir())
        for sim in sims {
          buckets.append(
            .init(
              key: "sim:\(sim.udid)",
              path: devicesRoot.appendingPathComponent(sim.udid).path
            ))
        }

        let measurement = APFSStorageAccounting.measure(buckets: buckets)
        let fm = FileManager.default
        var laneCasTotal: Int64 = 0
        if let repo {
          slots = slots.map { slot in
            let paths = repo.slotPaths(slot.slot)
            let dirExists = fm.fileExists(atPath: paths.dir)
            let laneCasDir = SharedCacheManager.laneCompilationCacheDir(for: paths)
            let laneCasExists = fm.fileExists(atPath: laneCasDir)
            let laneCasBytes: Int64? =
              laneCasExists ? (measurement.uniqueByBucket["lane-cas:\(slot.slot)"] ?? 0) : nil
            if let laneCasBytes {
              laneCasTotal += laneCasBytes
            }
            let uniqueLaneBytes: Int64? =
              dirExists
              ? ((measurement.uniqueByBucket["lane:\(slot.slot)"] ?? 0) + (laneCasBytes ?? 0))
              : nil
            return SlotInfo(
              slot: slot.slot,
              busy: slot.busy,
              status: slot.status,
              holder: slot.holder,
              source: slot.source,
              sourceMissing: slot.sourceMissing,
              lastSourceExists: slot.lastSourceExists,
              reusable: slot.reusable,
              head: slot.head,
              usedAtEpochMs: slot.usedAtEpochMs,
              lastBuiltAtEpochMs: slot.lastBuiltAtEpochMs,
              lastCommandSeconds: slot.lastCommandSeconds,
              lastCacheEnabled: slot.lastCacheEnabled,
              buildFlavor: slot.buildFlavor,
              dirtyCount: slot.dirtyCount,
              sizeBytes: uniqueLaneBytes,
              compilationCacheBytes: laneCasBytes
            )
          }
        }

        let slotsBytes = slots.compactMap(\.sizeBytes).reduce(0, +)
        let compilationCacheBytes = measurement.uniqueByBucket["cache:compilation"] ?? 0
        let packageCacheBytes = measurement.uniqueByBucket["cache:packages"] ?? 0
        let sourcePackagesSnapshotBytes = measurement.uniqueByBucket["cache:snapshot"] ?? 0
        let dsymCacheBytes = measurement.uniqueByBucket["cache:dsym"] ?? 0
        let otherCacheBytes = measurement.uniqueByBucket["cache:other"] ?? 0
        let cacheBytes =
          compilationCacheBytes
          + packageCacheBytes
          + sourcePackagesSnapshotBytes
          + dsymCacheBytes
          + otherCacheBytes
        if let repo {
          let projCfg = try? ProjectConfig.load(repoRoot: repo.worktree)
          warnings.append(
            contentsOf: Housekeeping.unusedCacheWarnings(
              repo: repo,
              slots: slots,
              config: coordinator.config,
              projectConfig: projCfg,
              compilationCacheBytes: compilationCacheBytes,
              dsymCacheBytes: dsymCacheBytes
            ))
        }
        let logsBytes = measurement.uniqueByBucket["logs"] ?? 0
        let simsBytes = sims.reduce(Int64(0)) { acc, sim in
          acc + (measurement.uniqueByBucket["sim:\(sim.udid)"] ?? 0)
        }
        let sharedSDKBytes = measurement.uniqueByBucket["sharedSDK"] ?? 0
        storage = StorageBreakdown(
          slotsPhysicalBytes: slotsBytes,
          cachePhysicalBytes: cacheBytes,
          compilationCachePhysicalBytes: compilationCacheBytes,
          packageCachePhysicalBytes: packageCacheBytes,
          sourcePackagesSnapshotPhysicalBytes: sourcePackagesSnapshotBytes,
          dsymCachePhysicalBytes: dsymCacheBytes,
          otherCachePhysicalBytes: otherCacheBytes,
          laneCompilationCachePhysicalBytes: laneCasTotal,
          sharedSDKCachePhysicalBytes: sharedSDKBytes,
          logsPhysicalBytes: logsBytes,
          simulatorsPhysicalBytes: simsBytes,
          totalApparentBytes: measurement.totalApparentBytes,
          sharedCloneSavingsBytes: measurement.sharedCloneSavingsBytes
        )
      } else {
        storage = nil
      }

      let knownRepos: [String]? =
        (repo == nil) ? Housekeeping.listKnownRepos(in: coordinator.root) : nil

      return StatusReport(
        root: coordinator.root,
        maxConcurrent: coordinator.config.maxConcurrent,
        configuredSlots: coordinator.config.slots,
        activePermits: permits,
        waiters: allWaiters,
        gui: guiStatus,
        repoWorktree: repo?.worktree,
        knownRepos: knownRepos,
        slots: slots,
        simulators: sims,
        storage: storage,
        diskSpace: diskSpace,
        warnings: warnings
      )
    }.get()

    return snapshot
      ?? StatusReport(
        root: root,
        maxConcurrent: config.maxConcurrent,
        configuredSlots: config.slots,
        activePermits: permits,
        waiters: permitWaiters,
        gui: guiStatus,
        repoWorktree: nil,
        slots: [],
        simulators: []
      )
  }

  public func listSlots(from cwd: String, sizes: Bool = false) throws(XCLaneError) -> [SlotInfo] {
    let repo = try GitClient.resolveRepo(from: cwd, root: root)
    return try listSlots(for: repo, sizes: sizes)
  }

  public func listSlots(for repo: RepoIdentity, sizes: Bool = false) throws(XCLaneError)
    -> [SlotInfo]
  {
    var numbers = Set(1...max(1, config.slots))
    numbers.formUnion(Housekeeping.existingSlotNumbers(in: repo))
    let sortedNumbers = numbers.sorted()

    let fm = FileManager.default
    let measurement: APFSStorageAccounting.StorageMeasurement?
    if sizes {
      var buckets: [APFSStorageAccounting.BucketInput] = []
      for n in sortedNumbers {
        let paths = repo.slotPaths(n)
        let laneCasDir = SharedCacheManager.laneCompilationCacheDir(for: paths)
        buckets.append(
          .init(
            key: "lane:\(n)",
            path: paths.dir,
            excludingSubpaths: [laneCasDir]
          ))
        buckets.append(.init(key: "lane-cas:\(n)", path: laneCasDir))
      }
      measurement = APFSStorageAccounting.measure(buckets: buckets)
    } else {
      measurement = nil
    }

    return sortedNumbers.map { n in
      let paths = repo.slotPaths(n)
      let state = SlotState.loadMetadata(from: paths.state)
      let busy = KernelLock.isHeld(lockPath: paths.lock)
      let holder = busy ? KernelLock.holder(lockPath: paths.lock, ownerPath: paths.owner) : nil
      let sourceMissing = state.source.map { !$0.isEmpty && !fm.fileExists(atPath: $0) } ?? false
      let laneCasDir = SharedCacheManager.laneCompilationCacheDir(for: paths)
      let laneCasBytes: Int64? =
        sizes && fm.fileExists(atPath: laneCasDir)
        ? (measurement?.uniqueByBucket["lane-cas:\(n)"] ?? 0)
        : nil
      let sizeBytes: Int64? =
        sizes && fm.fileExists(atPath: paths.dir)
        ? ((measurement?.uniqueByBucket["lane:\(n)"] ?? 0) + (laneCasBytes ?? 0))
        : nil

      return SlotInfo(
        slot: n,
        busy: busy,
        holder: holder,
        source: state.source,
        sourceMissing: sourceMissing,
        head: state.head,
        usedAtEpochMs: state.usedAtEpochMs,
        lastBuiltAtEpochMs: state.lastBuiltAtEpochMs,
        lastCommandSeconds: state.lastCommandSeconds,
        lastCacheEnabled: state.lastCacheEnabled,
        buildFlavor: state.buildFlavor,
        dirtyCount: state.dirtyPaths.count,
        sizeBytes: sizeBytes,
        compilationCacheBytes: laneCasBytes
      )
    }
  }

  public func removeSlots(
    from cwd: String,
    slotNumber: Int?,
    all: Bool,
    confirmed: Bool
  ) throws(XCLaneError) -> [Int] {
    guard confirmed else {
      throw XCLaneError(
        .confirmationRequired,
        "Removing build lanes deletes DerivedData caches; pass `--yes` (or `confirm: true`) to proceed.",
        next: [
          NextAction(
            command: "xclane lanes remove \(all ? "--all" : "\(slotNumber ?? 1)") --yes",
            why: "confirm lane removal")
        ]
      )
    }

    let repo = try GitClient.resolveRepo(from: cwd, root: root)
    if all {
      let existing = Housekeeping.existingSlotNumbers(in: repo)
      var removed: [Int] = []
      for n in existing {
        if try Housekeeping.removeSlotAtomically(repo: repo, slotNumber: n) {
          removed.append(n)
        }
      }
      return removed
    }

    guard let slotNumber else {
      throw XCLaneError(.usageError, "Specify a lane number or --all")
    }
    let existed = try Housekeeping.removeSlotAtomically(repo: repo, slotNumber: slotNumber)
    if !existed {
      throw XCLaneError(.slotNotFound, "Lane \(slotNumber) does not exist for this repository")
    }
    return [slotNumber]
  }

  public static func selectSlotsToWarm(
    candidates: [WarmSlotCandidate],
    targetSlot: Int?,
    count: Int?,
    all: Bool,
    force: Bool,
    currentHead: String,
    targetFlavor: BuildFlavor?
  ) -> (toWarm: [Int], skipped: [SlotWarmEntry]) {
    func isAlreadyWarm(_ c: WarmSlotCandidate) -> Bool {
      guard let slotHead = c.state.head, slotHead == currentHead else { return false }
      if let targetFlavor, let slotFlavor = c.state.buildFlavor {
        return slotFlavor.isEquivalent(to: targetFlavor)
      }
      return targetFlavor == nil && c.state.buildFlavor == nil
    }

    if let targetSlot {
      guard let candidate = candidates.first(where: { $0.slotNumber == targetSlot }) else {
        return ([targetSlot], [])
      }
      if candidate.busy {
        return ([], [SlotWarmEntry(slot: targetSlot, status: "skipped_busy")])
      }
      if !force && isAlreadyWarm(candidate) {
        return ([], [SlotWarmEntry(slot: targetSlot, status: "already_warm")])
      }
      return ([targetSlot], [])
    }

    var skipped: [SlotWarmEntry] = []
    var eligible: [WarmSlotCandidate] = []
    for candidate in candidates.sorted(by: { $0.slotNumber < $1.slotNumber }) {
      if candidate.busy {
        skipped.append(SlotWarmEntry(slot: candidate.slotNumber, status: "skipped_busy"))
        continue
      }
      if !force && isAlreadyWarm(candidate) {
        skipped.append(SlotWarmEntry(slot: candidate.slotNumber, status: "already_warm"))
        continue
      }
      eligible.append(candidate)
    }

    // Order cold slots first (lowest slot number first), then stale warm slots (oldest usedAt first)
    eligible.sort { lhs, rhs in
      let lCold = lhs.state.head == nil
      let rCold = rhs.state.head == nil
      if lCold != rCold {
        return lCold
      }
      if lCold {
        return lhs.slotNumber < rhs.slotNumber
      }
      let lUsed = lhs.state.usedAtEpochMs ?? 0
      let rUsed = rhs.state.usedAtEpochMs ?? 0
      if lUsed != rUsed {
        return lUsed < rUsed
      }
      return lhs.slotNumber < rhs.slotNumber
    }

    let limit = all ? eligible.count : max(1, count ?? 1)
    let toWarm = Array(eligible.prefix(limit).map(\.slotNumber))
    return (toWarm, skipped)
  }

  public func warmSlots(
    _ request: SlotWarmRequest,
    onStatus: (@Sendable (String) -> Void)? = nil
  ) async throws -> SlotWarmReport {
    let setup = try await Self.resolveRepoHeadAndStatus(cwd: request.cwd, root: root)
    let repo = setup.repo
    let head = setup.head

    func checkIdleSkipReason() async -> String? {
      guard request.ifIdle else { return nil }
      let active = PermitPool.activeHolders(root: root, maxConcurrent: config.maxConcurrent)
      if !active.isEmpty {
        return "active_builds"
      }
      if !request.noYield {
        let watcher = XcodeGUIWatcher(root: root, config: config)
        let gui = await watcher.status(sampleProcessCPU: true)
        if gui.busy {
          return "xcode_gui_busy"
        }
      }
      return nil
    }

    // Resolve args cleanly first so `--if-idle` callers still validate or skip appropriately,
    // OR check idle right away if no explicit args or stored args are checked.
    let slotNumbers = Array(1...max(1, config.slots))
    let metadataList: [(slotNumber: Int, state: SlotState)] = slotNumbers.map { n in
      (n, SlotState.loadMetadata(from: repo.slotPaths(n).state))
    }

    let rawWarmArgs: [String]
    if !request.explicitArgs.isEmpty {
      rawWarmArgs = request.explicitArgs
    } else {
      let newest =
        metadataList
        .filter { !($0.state.lastBuildArgs ?? []).isEmpty }
        .sorted { ($0.state.usedAtEpochMs ?? 0) > ($1.state.usedAtEpochMs ?? 0) }
        .first
      guard let foundArgs = newest?.state.lastBuildArgs, !foundArgs.isEmpty else {
        throw XCLaneError(
          .usageError,
          "No previous build found to replay for repository \(repo.worktree)",
          hint:
            "Pass xcodebuild arguments after `--`, e.g. `xclane lanes warm -- -scheme App -destination 'generic/platform=iOS Simulator' build`."
        )
      }
      rawWarmArgs = foundArgs
    }

    let projectConfig = (try? ProjectConfig.load(repoRoot: repo.worktree)) ?? ProjectConfig()
    var effectiveConfig = config
    if let projectCAS = projectConfig.cache?.compilationCache {
      effectiveConfig.enableCompilationCache = projectCAS
    }
    if let projectCASLimit = projectConfig.cache?.compilationCacheLimitMB {
      effectiveConfig.compilationCacheLimitMB = projectCASLimit
    }

    let warmSchemeName = XcodeBuildArgs.extractScheme(from: rawWarmArgs)
    let warmContainerRel = XcodeBuildArgs.extractContainerPath(from: rawWarmArgs)
    let warmSchemeInfo: SchemeInfo? =
      if let warmSchemeName {
        try? await Self.runBlockingOffPool {
          SchemeInspector.inspect(
            scheme: warmSchemeName, repoRoot: repo.worktree, containerRelativePath: warmContainerRel
          )
        }.get()
      } else {
        nil
      }

    let rawWarmActions = XcodeBuildArgs.extractActions(from: rawWarmArgs)
    let warmSimSlot: Bool? =
      (rawWarmActions.contains("test") || rawWarmActions.contains("test-without-building"))
      ? false : nil

    let effectiveWarm = prepareEffectiveArgs(
      rawArgs: rawWarmArgs,
      simDevice: nil,
      simOS: nil,
      simSlot: warmSimSlot,
      projectConfig: projectConfig,
      schemeInfo: warmSchemeInfo
    )
    let warmRawActions = XcodeBuildArgs.extractActions(from: effectiveWarm.args)
    let warmActionClass: String =
      warmRawActions.contains("archive") || warmRawActions.contains("install")
      ? "archive"
      : (effectiveWarm.isTestLike ? "test" : "build")
    let warmDefaultConfig = warmSchemeInfo?.defaultConfiguration(forActionClass: warmActionClass)

    let argsWithCache = SharedCacheManager.injectCacheArgs(
      into: effectiveWarm.args,
      repo: repo,
      config: effectiveConfig,
      disableCache: request.noCache,
      forceCache: request.forceCache,
      createDirectories: false
    )
    let argsWithOptimizations = SharedCacheManager.injectOptimizationArgs(
      into: argsWithCache,
      root: root,
      config: effectiveConfig,
      enableIndexStore: request.enableIndexStore,
      disableSharedSDKCaches: request.noSharedSDKCaches,
      fastAgent: request.fastAgent,
      willAutoLeaseSimulator: effectiveWarm.willAutoLeaseSimulator,
      createDirectories: false
    )
    let previewRewritten = XcodeBuildArgs.rewrite(
      args: argsWithOptimizations,
      cwd: request.cwd,
      worktree: repo.worktree,
      slotSrc: repo.worktree,
      slotDerivedData: "/tmp/xclane-warm-preview",
      defaultDestinationFamily: effectiveWarm.defaultDestinationFamily,
      defaultConfiguration: warmDefaultConfig
    )

    if let skipReason = await checkIdleSkipReason() {
      onStatus?("Skipping lane pre-warming (\(skipReason))")
      return SlotWarmReport(
        ok: true,
        repoWorktree: repo.worktree,
        head: head,
        warmArgs: rawWarmArgs,
        lowPriority: request.lowPriority,
        skippedReason: skipReason,
        entries: []
      )
    }

    let candidates: [WarmSlotCandidate] = metadataList.map { item in
      let paths = repo.slotPaths(item.slotNumber)
      let busy = KernelLock.isHeld(lockPath: paths.lock)
      return WarmSlotCandidate(slotNumber: item.slotNumber, state: item.state, busy: busy)
    }

    let selection = Self.selectSlotsToWarm(
      candidates: candidates,
      targetSlot: request.slot,
      count: request.count,
      all: request.all,
      force: request.force,
      currentHead: head,
      targetFlavor: previewRewritten.flavor
    )

    var entries = selection.skipped
    if selection.toWarm.isEmpty {
      onStatus?("No lanes require warming")
      return SlotWarmReport(
        ok: true,
        repoWorktree: repo.worktree,
        head: head,
        warmArgs: rawWarmArgs,
        lowPriority: request.lowPriority,
        skippedReason: nil,
        entries: entries
      )
    }

    var overallOK = true
    var stopReason: String?

    for targetSlot in selection.toWarm {
      if let skipReason = await checkIdleSkipReason() {
        onStatus?("Stopping lane pre-warming before lane \(targetSlot) (\(skipReason))")
        stopReason = skipReason
        entries.append(SlotWarmEntry(slot: targetSlot, status: "skipped_idle"))
        break
      }

      onStatus?(
        "Pre-warming lane \(targetSlot)\(request.lowPriority ? " (low-priority utility QoS)" : "")..."
      )
      let warmStart = Date()
      do {
        let summary = try await runXcodebuild(
          XcodeBuildRunRequest(
            args: rawWarmArgs,
            cwd: request.cwd,
            requestedSlot: targetSlot,
            waitSeconds: request.ifIdle ? 0 : request.waitSeconds,
            noYield: request.noYield,
            noCache: request.noCache,
            forceCache: request.forceCache,
            enableIndexStore: request.enableIndexStore,
            noSharedSDKCaches: request.noSharedSDKCaches,
            fastAgent: request.fastAgent,
            simSlot: warmSimSlot,
            lowPriority: request.lowPriority,
            stallTimeoutSeconds: request.stallTimeoutSeconds,
            rawEnv: request.rawEnv
          ),
          onStdout: { _ in },
          onStderr: { _ in },
          onStatus: onStatus
        )
        let entryStatus = summary.ok ? "warmed" : "failed"
        if !summary.ok {
          overallOK = false
        }
        entries.append(
          SlotWarmEntry(
            slot: targetSlot,
            status: entryStatus,
            durationSeconds: summary.durationSeconds,
            compiledSwiftFiles: summary.compiledSwiftFiles,
            error: summary.ok ? nil : "xcodebuild exited with code \(summary.exitCode)"
          )
        )
      } catch let err as XCLaneError {
        if request.ifIdle && (err.code == .slotsBusy || err.code == .xcodeGUIBusy) {
          stopReason = err.code == .xcodeGUIBusy ? "xcode_gui_busy" : "lanes_busy"
          entries.append(
            SlotWarmEntry(
              slot: targetSlot, status: "skipped_idle",
              durationSeconds: Date().timeIntervalSince(warmStart)))
          break
        }
        overallOK = false
        entries.append(
          SlotWarmEntry(
            slot: targetSlot,
            status: "failed",
            durationSeconds: Date().timeIntervalSince(warmStart),
            error: err.message
          )
        )
      }
    }

    entries.sort { $0.slot < $1.slot }
    return SlotWarmReport(
      ok: overallOK,
      repoWorktree: repo.worktree,
      head: head,
      warmArgs: rawWarmArgs,
      lowPriority: request.lowPriority,
      skippedReason: stopReason,
      entries: entries
    )
  }

  public func doctor(
    from cwd: String,
    checkEnv: Bool = false,
    profile: Bool = false,
    rawEnv: [String: String] = ProcessInfo.processInfo.environment
  ) async -> DoctorReport {
    var checks: [DoctorCheck] = []

    // 1. git
    if let gitPath = ProcessRunner.resolveExecutable("git", env: rawEnv) {
      checks.append(DoctorCheck(name: "git", ok: true, detail: gitPath))
    } else {
      checks.append(DoctorCheck(name: "git", ok: false, detail: "git not found on PATH"))
    }

    // 2. xcodebuild
    if let xbPath = ProcessRunner.resolveExecutable("xcodebuild", env: rawEnv) {
      checks.append(DoctorCheck(name: "xcodebuild", ok: true, detail: xbPath))
    } else {
      checks.append(
        DoctorCheck(name: "xcodebuild", ok: false, detail: "xcodebuild not found on PATH"))
    }

    // 3. xcrun / simctl
    if let xcrunPath = ProcessRunner.resolveExecutable("xcrun", env: rawEnv) {
      checks.append(DoctorCheck(name: "xcrun", ok: true, detail: xcrunPath))
    } else {
      checks.append(DoctorCheck(name: "xcrun", ok: false, detail: "xcrun not found on PATH"))
    }

    // 4. Root directory writable
    let fm = FileManager.default
    do {
      try fm.createDirectory(atPath: root, withIntermediateDirectories: true)
      let writable = fm.isWritableFile(atPath: root)
      checks.append(DoctorCheck(name: "root_dir", ok: writable, detail: root))
    } catch {
      checks.append(DoctorCheck(name: "root_dir", ok: false, detail: error.localizedDescription))
    }

    // 5. Git repository check
    if let repo = try? GitClient.resolveRepo(from: cwd, root: root) {
      checks.append(DoctorCheck(name: "git_repo", ok: true, detail: repo.worktree))
      let legacyConfigPath = URL(fileURLWithPath: repo.worktree).appendingPathComponent(
        ".xcbay.json"
      ).path
      let currentConfigPath = URL(fileURLWithPath: repo.worktree).appendingPathComponent(
        ProjectConfig.fileName
      ).path
      if FileManager.default.fileExists(atPath: legacyConfigPath),
        !FileManager.default.fileExists(atPath: currentConfigPath)
      {
        checks.append(
          DoctorCheck(
            name: "legacy_project_config",
            ok: true,
            detail:
              "Found legacy .xcbay.json without \(ProjectConfig.fileName); rename to \(ProjectConfig.fileName) so project defaults (e.g. sim) are loaded."
          )
        )
      }

      let coordinator = self
      let cacheWarnings: [String] =
        (try? await Self.runBlockingOffPool { () -> [String] in
          let projCfg = try? ProjectConfig.load(repoRoot: repo.worktree)
          let repoSlots = (try? coordinator.listSlots(for: repo, sizes: false)) ?? []
          let casBytes = Housekeeping.directoryPhysicalSizeBytes(at: repo.compilationCacheDir) ?? 0
          let dsymBytes = Housekeeping.directoryPhysicalSizeBytes(at: repo.dsymCacheDir) ?? 0
          return Housekeeping.unusedCacheWarnings(
            repo: repo,
            slots: repoSlots,
            config: coordinator.config,
            projectConfig: projCfg,
            compilationCacheBytes: casBytes,
            dsymCacheBytes: dsymBytes
          )
        }.get()) ?? []
      checks.append(
        DoctorCheck(
          name: "stale_caches",
          ok: true,
          detail: cacheWarnings.isEmpty
            ? "No oversized unused caches detected"
            : cacheWarnings.joined(separator: " | ")
        )
      )
    } else {
      checks.append(
        DoctorCheck(name: "git_repo", ok: true, detail: "Not currently inside a git repo (\(cwd))"))
    }

    // 6. GUI status
    let guiWatcher = XcodeGUIWatcher(root: root, config: config)
    let gui = await guiWatcher.status(sampleProcessCPU: false)
    checks.append(
      DoctorCheck(
        name: "xcode_gui",
        ok: true,
        detail: gui.busy ? "busy: \(gui.reasons.joined(separator: "; "))" : "idle"
      )
    )

    var envForDiff = EnvSanitizer.sanitize(rawEnv, config: config.env, cwd: cwd)
    envForDiff.removeValue(forKey: "PWD")
    envForDiff.removeValue(forKey: "XCLANE_WORKTREE")
    envForDiff.removeValue(forKey: "XCLANE_LANE")
    envForDiff.removeValue(forKey: "XCLANE_SLOT")
    envForDiff.removeValue(forKey: "XCLANE_DERIVED_DATA")

    var envDiff: EnvDiffReport?
    if checkEnv {
      envDiff = EnvSanitizer.diffFromLast(
        sanitizedEnv: envForDiff,
        statePath: XCLaneLayout.lastEnvPath(root: root),
        recordCurrent: false
      )
      checks.append(
        DoctorCheck(
          name: "env_stability",
          ok: envDiff?.isClean ?? true,
          detail: (envDiff?.isClean ?? true)
            ? "Sanitized environment matches last build"
            : "Changed: \(envDiff?.changedKeys.joined(separator: ",") ?? "")"
        )
      )
    }

    var profileReport: BuildProfileReport?
    if profile {
      if let repo = try? GitClient.resolveRepo(from: cwd, root: root) {
        let candidateSlots = (1...max(1, config.slots)).map { n -> (Int, String, Int64) in
          let paths = repo.slotPaths(n)
          let state = SlotState.loadMetadata(from: paths.state)
          return (n, paths.derivedData, state.usedAtEpochMs ?? 0)
        }.sorted { lhs, rhs in
          if lhs.2 != rhs.2 { return lhs.2 > rhs.2 }
          return lhs.0 < rhs.0
        }
        for candidate in candidateSlots {
          let dbPath = URL(fileURLWithPath: candidate.1)
            .appendingPathComponent("Build/Intermediates.noindex/XCBuildData/build.db")
            .path
          if FileManager.default.fileExists(atPath: dbPath) {
            profileReport = BuildDBProfiler.profile(
              slotNumber: candidate.0,
              derivedDataPath: candidate.1
            )
            break
          }
        }
        if let report = profileReport {
          let reclaimableMB = report.reclaimableXCBuildDataBytes / (1024 * 1024)
          checks.append(
            DoctorCheck(
              name: "build_profile",
              ok: true,
              detail:
                "Lane \(report.slot): \(report.tasksInLatestIteration) tasks (iter \(report.iteration)), \(report.xcbuilddataCount) .xcbuilddata dirs (\(reclaimableMB) MB reclaimable)"
            )
          )
        } else {
          checks.append(
            DoctorCheck(
              name: "build_profile",
              ok: true,
              detail: "No XCBuildData/build.db found yet for repository \(repo.worktree)"
            )
          )
        }
      } else {
        checks.append(
          DoctorCheck(
            name: "build_profile",
            ok: true,
            detail: "Skipped build_profile (not inside a git repository)"
          )
        )
      }
    }

    let allOK = checks.allSatisfy(\.ok)
    return DoctorReport(
      ok: allOK,
      configPath: configPath,
      root: root,
      checks: checks,
      envDiff: envDiff,
      profile: profileReport
    )
  }

  // MARK: - Internal Helpers

  static func isEquivalentBuildFlavor(_ lhs: BuildFlavor, _ rhs: BuildFlavor) -> Bool {
    lhs.isEquivalent(to: rhs)
  }

  private func prepareEffectiveArgs(
    rawArgs: [String],
    simDevice: String?,
    simOS: String?,
    simSlot: Bool?,
    projectConfig: ProjectConfig,
    schemeInfo: SchemeInfo? = nil
  ) -> (
    args: [String], isTestLike: Bool, willAutoLeaseSimulator: Bool,
    isPhysicalOrNonSim: Bool, defaultDestinationFamily: String?
  ) {
    var effectiveInputArgs = rawArgs
    let hasExplicitDest = effectiveInputArgs.contains("-destination")
    let hasExplicitSDK = effectiveInputArgs.contains("-sdk")
    let rawActions = XcodeBuildArgs.extractActions(from: effectiveInputArgs)
    let isTestLike = rawActions.contains("test") || rawActions.contains("test-without-building")
    let isQueryOrNonBuild = XcodeBuildArgs.isQueryOrNonBuildInvocation(effectiveInputArgs)
    let isPhysicalOrNonSim = XcodeBuildArgs.targetsPhysicalDeviceOrNonSimulator(effectiveInputArgs)
    let detectedPlatform = schemeInfo?.platform

    if !hasExplicitDest,
      !hasExplicitSDK,
      !isTestLike,
      !isQueryOrNonBuild,
      simSlot != false
    {
      let targetPlatform: String? = {
        if let p = detectedPlatform {
          return p
        }
        if simDevice != nil || projectConfig.sim != nil {
          return "iOS Simulator"
        }
        return nil
      }()

      if let targetPlatform, targetPlatform.localizedCaseInsensitiveContains("Simulator") {
        let platformDefaults = projectConfig.sim?.resolved(forPlatform: targetPlatform)
        if let explicitName = simDevice, !explicitName.isEmpty {
          var destParts = ["platform=\(targetPlatform)", "name=\(explicitName)"]
          if let devOS = simOS ?? platformDefaults?.osVersion, !devOS.isEmpty {
            destParts.append("OS=\(devOS)")
          }
          effectiveInputArgs.append(contentsOf: ["-destination", destParts.joined(separator: ",")])
        } else if projectConfig.sim != nil || detectedPlatform != nil {
          effectiveInputArgs.append(contentsOf: [
            "-destination", "generic/platform=\(targetPlatform)",
          ])
        }
      }
    }

    let willAutoLeaseSimulator: Bool
    if isPhysicalOrNonSim && simSlot != true {
      willAutoLeaseSimulator = false
    } else {
      willAutoLeaseSimulator = Self.shouldLeaseSimulator(
        simSlot: simSlot,
        simDevice: simDevice,
        hasSimulatorRequest: false,
        isTestAction: isTestLike,
        hasAnyDestination: effectiveInputArgs.contains("-destination") || hasExplicitSDK,
        autoLease: config.simPool.autoLease
      )
    }
    let defaultDestFamily: String? = {
      if willAutoLeaseSimulator {
        if let p = detectedPlatform, p.localizedCaseInsensitiveContains("Simulator") {
          return p
        }
        return "iOS Simulator"
      }
      return nil
    }()
    return (
      args: effectiveInputArgs,
      isTestLike: isTestLike,
      willAutoLeaseSimulator: willAutoLeaseSimulator,
      isPhysicalOrNonSim: isPhysicalOrNonSim,
      defaultDestinationFamily: defaultDestFamily
    )
  }

  static func evaluateBuildMetadata(
    isWarmSlot: Bool,
    actionClass: String,
    previousFlavor: BuildFlavor?,
    currentFlavor: BuildFlavor,
    previousFlavorCompiledCount: Int?,
    compiledSwiftFiles: Int
  ) -> (warningsComplete: Bool, flavorSwitched: Bool, previousFlavor: BuildFlavor?) {
    let flavorSwitched = previousFlavor.map { !$0.isEquivalent(to: currentFlavor) } ?? false
    let prevReported = flavorSwitched ? previousFlavor : nil
    let warningsComplete: Bool
    if !isWarmSlot || actionClass == "clean" || previousFlavorCompiledCount == nil {
      warningsComplete = true
    } else if let prev = previousFlavorCompiledCount, prev > 0, compiledSwiftFiles >= prev {
      warningsComplete = true
    } else {
      warningsComplete = false
    }
    return (
      warningsComplete: warningsComplete,
      flavorSwitched: flavorSwitched,
      previousFlavor: prevReported
    )
  }

  static func shouldLeaseSimulator(
    simSlot: Bool?,
    simDevice: String?,
    hasSimulatorRequest: Bool,
    isTestAction: Bool,
    hasAnyDestination: Bool,
    autoLease: Bool
  ) -> Bool {
    if let explicit = simSlot {
      return explicit
    }
    if simDevice != nil {
      return true
    }
    if hasSimulatorRequest {
      return autoLease && isTestAction
    }
    return autoLease && isTestAction && !hasAnyDestination
  }

  private struct RepoSetupSnapshot: Sendable {
    let repo: RepoIdentity
    let head: String
    let dirty: Set<String>
    let untracked: [String]?
    let trackedOIDs: [String: String]?
    let submodules: [String]?
    let srcStats: [String: FileStatRecord]?
    let stagedPaths: Set<String>
  }

  private static func runBlockingOffPool<T: Sendable>(
    _ body: @escaping @Sendable () throws -> T
  ) async -> Result<T, Error> {
    await withCheckedContinuation { continuation in
      DispatchQueue.global(qos: .userInitiated).async {
        continuation.resume(returning: Result { try body() })
      }
    }
  }

  private static func resolveRepoHeadAndStatus(
    cwd: String,
    root: String
  ) async throws -> RepoSetupSnapshot {
    let gitMarker = URL(fileURLWithPath: cwd).appendingPathComponent(".git").path
    if FileManager.default.fileExists(atPath: gitMarker) {
      async let repoHeadTask = runBlockingOffPool {
        try GitClient.resolveRepoAndHead(from: cwd, root: root)
      }
      async let untrackedTask = runBlockingOffPool {
        try GitClient.listUntrackedTopLevel(in: cwd)
      }
      async let stagedTask = runBlockingOffPool {
        try GitClient.stagedPaths(in: cwd)
      }

      let indexSnap = GitIndexReader.read(worktree: cwd)
      let (repo, head) = try await repoHeadTask.get()
      if let indexSnap {
        let staged = try await stagedTask.get()
        let untracked = try await untrackedTask.get()
        var dirty = indexSnap.unstagedDirty
        dirty.formUnion(staged)
        dirty.formUnion(untracked)
        return RepoSetupSnapshot(
          repo: repo,
          head: head,
          dirty: dirty,
          untracked: untracked,
          trackedOIDs: indexSnap.trackedOIDs,
          submodules: [],
          srcStats: indexSnap.srcStats,
          stagedPaths: staged
        )
      }
      let staged = (try? await stagedTask.get()) ?? []
      let status = try GitClient.worktreeStatus(in: repo.worktree)
      return RepoSetupSnapshot(
        repo: repo,
        head: head,
        dirty: status.dirty,
        untracked: status.untracked,
        trackedOIDs: nil,
        submodules: nil,
        srcStats: nil,
        stagedPaths: staged
      )
    }

    let (repo, head) = try GitClient.resolveRepoAndHead(from: cwd, root: root)
    let worktree = repo.worktree
    async let untrackedTask = runBlockingOffPool {
      try GitClient.listUntrackedTopLevel(in: worktree)
    }
    async let stagedTask = runBlockingOffPool {
      try GitClient.stagedPaths(in: worktree)
    }

    if let indexSnap = GitIndexReader.read(worktree: worktree) {
      let staged = try await stagedTask.get()
      let untracked = try await untrackedTask.get()
      var dirty = indexSnap.unstagedDirty
      dirty.formUnion(staged)
      dirty.formUnion(untracked)
      return RepoSetupSnapshot(
        repo: repo,
        head: head,
        dirty: dirty,
        untracked: untracked,
        trackedOIDs: indexSnap.trackedOIDs,
        submodules: [],
        srcStats: indexSnap.srcStats,
        stagedPaths: staged
      )
    }

    let staged = (try? await stagedTask.get()) ?? []
    let status = try GitClient.worktreeStatus(in: worktree)
    return RepoSetupSnapshot(
      repo: repo,
      head: head,
      dirty: status.dirty,
      untracked: status.untracked,
      trackedOIDs: nil,
      submodules: nil,
      srcStats: nil,
      stagedPaths: staged
    )
  }

  static func activeXcodeBuildPermitCount(root: String, maxConcurrent: Int) -> Int {
    max(
      1,
      PermitPool.activeHolders(root: root, maxConcurrent: maxConcurrent)
        .filter { $0.owner.label == "xcodebuild" }
        .count
    )
  }

  static func injectConcurrencyJobCapIfNeeded(
    into args: [String],
    activePermitCount: Int,
    processorCount: Int
  ) -> (args: [String], cappedJobs: Int?) {
    guard activePermitCount > 1 else {
      return (args, nil)
    }
    if args.contains("-jobs")
      || args.contains(where: {
        $0.hasPrefix("IDEBuildOperationMaxNumberOfConcurrentCompileTasks=")
      })
    {
      return (args, nil)
    }
    let jobs = max(2, processorCount / activePermitCount)
    return (args + ["-jobs", "\(jobs)"], jobs)
  }

  // MARK: - Private Helpers

  private func runDailySweepAndReport(
    repo: RepoIdentity,
    reportCacheEvents: Bool,
    onStatus: (@Sendable (String) -> Void)?
  ) async -> Bool {
    let rootPath = root
    let cfg = config
    let sweepReport =
      (try? await Self.runBlockingOffPool {
        Housekeeping.sweepIfDue(root: rootPath, config: cfg)
      }.get()) ?? nil
    // Enforce total storage cap (rate-limited to hourly) even when daily housekeeping was skipped.
    if sweepReport == nil {
      let eviction = try? await Self.runBlockingOffPool {
        Housekeeping.enforceStorageLimitIfDue(root: rootPath, config: cfg, intervalSeconds: 3600)
      }.get()
      if let eviction, !eviction.evictedSlots.isEmpty {
        onStatus?(
          "Storage cap enforced: cleared DerivedData on \(eviction.evictedSlots.joined(separator: ", ")) (\(Housekeeping.formatByteSize(eviction.reclaimedBytes)) reclaimed)"
        )
      }
    }
    guard reportCacheEvents else { return false }
    let normRepoDir = URL(fileURLWithPath: repo.dir).standardizedFileURL.path
    let resolvedRepoDir = URL(fileURLWithPath: repo.dir).resolvingSymlinksInPath()
      .standardizedFileURL.path
    guard
      let detail = sweepReport?.compilationCacheDetails.first(where: {
        $0.repoDir == normRepoDir || $0.repoDir == resolvedRepoDir
      })
    else {
      return false
    }
    if detail.reset {
      onStatus?(
        "Housekeeping reset oversized shared compilation cache (\(Housekeeping.formatByteSize(detail.beforeBytes)) -> \(Housekeeping.formatByteSize(detail.afterBytes)))"
      )
      return true
    }
    if detail.pruned {
      onStatus?(
        "Housekeeping pruned shared compilation cache (\(Housekeeping.formatByteSize(detail.beforeBytes)) -> \(Housekeeping.formatByteSize(detail.afterBytes)))"
      )
    }
    return false
  }

  private func finalizeSlotStateAfterBuild(
    buildSucceeded: Bool,
    state: inout SlotState,
    slotPaths: SlotPaths,
    repo: RepoIdentity,
    rewritten: RewrittenXcodeBuildArgs,
    rawArgs: [String],
    cwd: String,
    currentCacheEnabled: Bool,
    commandSeconds: Double,
    compiledSwiftFiles: Int,
    prevFlavorCompiled: Int?,
    writeBackChanged: Bool
  ) {
    if buildSucceeded {
      state.buildFlavor = rewritten.flavor
      state.lastCommandSeconds = commandSeconds
      state.lastBuiltAtEpochMs = Int64(Date().timeIntervalSince1970 * 1000)
      state.lastCacheEnabled = currentCacheEnabled

      let flavorKey = rewritten.flavor.cacheKey
      if prevFlavorCompiled == nil || compiledSwiftFiles > (prevFlavorCompiled ?? -1) {
        state.flavorCompiledCounts[flavorKey] = compiledSwiftFiles
      }
      if let canonicalWarm = XcodeBuildArgs.canonicalWarmArgs(
        from: rawArgs,
        cwd: cwd,
        worktree: repo.worktree
      ), state.lastBuildArgs != canonicalWarm {
        state.lastBuildArgs = canonicalWarm
      }
      if !SharedCacheManager.hasExplicitClonedSourcePackagesDirPath(in: rewritten.args) {
        let postPkg = SharedCacheManager.computePackageResolvedHash(
          in: slotPaths.src,
          containerRelPath: rewritten.containerRelativePath,
          slotCwd: rewritten.cwd
        )
        if let postHash = postPkg.hash, state.packageResolvedHash != postHash {
          state.packageResolvedHash = postHash
        }
        SharedCacheManager.refreshSourcePackagesSnapshotIfNeeded(
          repo: repo,
          sourceSlot: slotPaths,
          packageResolvedHash: postPkg.hash
        )
      }
    }
    if buildSucceeded || writeBackChanged {
      state.usedAtEpochMs = Int64(Date().timeIntervalSince1970 * 1000)
      try? state.saveMetadata(to: slotPaths.state)
    }
    // Keep at most 2 .xcbuilddata bundles per lane and opportunistically rotate oversized/old logs.
    _ = Housekeeping.pruneStaleXCBuildData(in: slotPaths.derivedData, keep: 2)
    let maxLogBytes: Int64? = config.logLimitMB > 0 ? Int64(config.logLimitMB) * 1024 * 1024 : nil
    let maxLogAgeDays: Int? = config.logRetentionDays > 0 ? config.logRetentionDays : nil
    _ = Housekeeping.rotateLogs(
      in: repo.logsDir,
      keep: Housekeeping.maxLogsPerRepo,
      maxBytes: maxLogBytes,
      maxAgeDays: maxLogAgeDays,
      protectNewerThanSeconds: 600
    )
  }

  private func runShardedTests(
    requestedShards: Int,
    request: XcodeBuildRunRequest,
    repo: RepoIdentity,
    projectConfig: ProjectConfig,
    schemeInfo: SchemeInfo?,
    slotPaths: SlotPaths,
    isWarmSlot: Bool,
    initialState: SlotState,
    state initialMutState: SlotState,
    syncResult: SyncResult,
    postSyncNs: Int64,
    rewritten: RewrittenXcodeBuildArgs,
    previousFlavor: BuildFlavor?,
    currentCacheEnabled: Bool,
    didResetCache: Bool,
    affectedTargets: [String]?,
    hints: [String],
    finalArgs: [String],
    env: [String: String],
    effectiveWait: Int,
    startTime: Double,
    buildStartDate: Date,
    setupEnd: Double,
    acquireEnd: Double,
    checkoutElapsed: Double,
    syncElapsed: Double,
    syncEnd: Double,
    prepareEnd: Double,
    onChildSpawn: (@Sendable (Int32) -> Void)? = nil,
    onStdout: @escaping @Sendable (Data) -> Void,
    onStderr: @escaping @Sendable (Data) -> Void,
    onStatus: (@Sendable (String) -> Void)?
  ) async throws -> BuildSummary {
    var state = initialMutState
    let pool = SimulatorPool(root: root, config: config.simPool, simctl: simctl)
    let destPlatform =
      rewritten.simulatorRequest?.platform
      ?? XcodeBuildArgs.extractDestinationPlatform(from: finalArgs)
      ?? ((schemeInfo?.platform?.localizedCaseInsensitiveContains("Simulator") == true)
        ? schemeInfo!.platform! : "iOS Simulator")
    let explicitDestName = rewritten.simulatorRequest.flatMap {
      $0.deviceName.isEmpty ? nil : $0.deviceName
    }
    let explicitDestOS = rewritten.simulatorRequest.flatMap {
      ($0.osVersion?.isEmpty == false) ? $0.osVersion : nil
    }
    let platformDefaults = projectConfig.sim?.resolved(forPlatform: destPlatform)
    let fallbackConfigName =
      destPlatform.localizedCaseInsensitiveContains("iOS")
      ? config.simPool.defaultDeviceName
      : nil
    let deviceName =
      request.simDevice ?? explicitDestName ?? platformDefaults?.deviceName ?? fallbackConfigName
    let osVersion = request.simOS ?? explicitDestOS ?? platformDefaults?.osVersion

    let cappedShards = min(requestedShards, config.simPool.maxClones)
    if requestedShards > config.simPool.maxClones {
      onStatus?(
        "Lane \(slotPaths.n): requested \(requestedShards) shards capped to simPool.maxClones (\(config.simPool.maxClones))"
      )
    }

    onStatus?(
      "Lane \(slotPaths.n): leasing \(cappedShards) simulator(s) for sharding (\(destPlatform))...")
    let shardLeases = try await pool.leaseMultiple(
      count: cappedShards,
      deviceName: deviceName,
      osVersion: osVersion,
      platform: destPlatform,
      label: "xcodebuild-lane-\(slotPaths.n)-shard",
      worktree: repo.worktree,
      jobId: request.jobId,
      waitSeconds: effectiveWait,
      onWaitMessage: onStatus
    )
    defer {
      for lease in shardLeases {
        lease.release()
      }
    }

    onStatus?(
      "Lane \(slotPaths.n): leased \(shardLeases.count) simulator(s) for parallel sharding: \(shardLeases.map { "\($0.name) (\($0.udid))" }.joined(separator: ", "))"
    )
    pool.prebootAll(shardLeases)

    // Phase 1: build-for-testing once on primary leased destination
    var buildArgs = finalArgs
    if let simReq = rewritten.simulatorRequest {
      buildArgs = XcodeBuildArgs.replacingDestination(
        in: buildArgs,
        at: simReq.argIndex,
        platform: destPlatform,
        udid: shardLeases[0].udid
      )
    } else if let destIdx = buildArgs.firstIndex(of: "-destination"), destIdx + 1 < buildArgs.count
    {
      buildArgs[destIdx + 1] = "platform=\(destPlatform),id=\(shardLeases[0].udid)"
    } else {
      buildArgs.append(contentsOf: [
        "-destination", "platform=\(destPlatform),id=\(shardLeases[0].udid)",
      ])
    }
    buildArgs = TestSharder.buildForTestingArgs(from: buildArgs)

    let activePermitCount = Self.activeXcodeBuildPermitCount(
      root: root, maxConcurrent: config.maxConcurrent)
    let effectiveConcurrency = request.lowPriority ? max(2, activePermitCount) : activePermitCount
    let (cappedBuildArgs, cappedJobs) = Self.injectConcurrencyJobCapIfNeeded(
      into: buildArgs,
      activePermitCount: effectiveConcurrency,
      processorCount: ProcessInfo.processInfo.activeProcessorCount
    )
    buildArgs = cappedBuildArgs
    if let cappedJobs {
      onStatus?(
        "Lane \(slotPaths.n): capping -jobs to \(cappedJobs) (\(effectiveConcurrency)x concurrency cap)"
      )
    }

    let mapper = OutputPathMapper(slotSrc: slotPaths.src, worktree: repo.worktree)
    let stallTimeout = request.stallTimeoutSeconds ?? config.stallTimeoutSeconds
    let buildLogPath = makeLogPath(in: repo.logsDir, slot: slotPaths.n, label: "xcodebuild")
    let buildArgv =
      request.lowPriority
      ? ProcessRunner.wrapLowPriority(argv: ["xcodebuild"] + buildArgs, env: env)
      : ["xcodebuild"] + buildArgs
    onStatus?("Lane \(slotPaths.n): shard phase 1/3 build-for-testing (log: \(buildLogPath))")
    let bootstrapEnd = MonotonicClock.uptimeSeconds()
    let buildPhaseStartDate = Date()

    let buildAccumulator = DiagnosticParser.StreamAccumulator()
    let buildOut = try await ProcessRunner.runStreaming(
      argv: buildArgv,
      cwd: rewritten.cwd,
      env: env,
      mapper: mapper,
      logPath: buildLogPath,
      stallTimeoutSeconds: stallTimeout,
      collectOutput: false,
      onSpawn: onChildSpawn,
      onMappedLine: { buildAccumulator.consume(line: $0) },
      onStdout: onStdout,
      onStderr: onStderr
    )
    let buildParsed = buildAccumulator.finish()

    if buildOut.exitCode != 0 {
      let commandEnd = MonotonicClock.uptimeSeconds()
      let wb =
        (try? WorktreeMirror.writeBack(
          slotSrc: slotPaths.src,
          worktree: repo.worktree,
          files: &state.files,
          terminatedBySignal: buildOut.terminatedBySignal,
          submodules: syncResult.submodules,
          untrackedSinceNs: postSyncNs
        )) ?? WriteBackResult()
      let writeBackEnd = MonotonicClock.uptimeSeconds()
      let flavorKey = rewritten.flavor.cacheKey
      let buildMeta = Self.evaluateBuildMetadata(
        isWarmSlot: isWarmSlot,
        actionClass: rewritten.flavor.actionClass,
        previousFlavor: previousFlavor,
        currentFlavor: rewritten.flavor,
        previousFlavorCompiledCount: initialState.flavorCompiledCounts[flavorKey],
        compiledSwiftFiles: buildParsed.compiledSwiftFiles
      )
      if !wb.returned.isEmpty || !wb.deleted.isEmpty || wb.manifestMutated {
        try? SlotState.saveManifest(state.files, to: slotPaths.manifest)
      }
      finalizeSlotStateAfterBuild(
        buildSucceeded: false,
        state: &state,
        slotPaths: slotPaths,
        repo: repo,
        rewritten: rewritten,
        rawArgs: request.args,
        cwd: request.cwd,
        currentCacheEnabled: currentCacheEnabled,
        commandSeconds: max(0, commandEnd - bootstrapEnd),
        compiledSwiftFiles: buildParsed.compiledSwiftFiles,
        prevFlavorCompiled: initialState.flavorCompiledCounts[flavorKey],
        writeBackChanged: !wb.returned.isEmpty || !wb.deleted.isEmpty
      )
      let endTime = MonotonicClock.uptimeSeconds()
      let buildWarningsNote: String? =
        buildMeta.warningsComplete
        ? nil
        : "Warnings may be incomplete because this incremental build recompiled fewer Swift files than a full build."
      let buildFailureTail: [String]? =
        (buildParsed.errors.isEmpty && !buildParsed.tailLines.isEmpty)
        ? buildParsed.tailLines
        : nil
      return BuildSummary(
        ok: false,
        exitCode: buildOut.exitCode,
        slot: slotPaths.n,
        durationSeconds: max(0, endTime - startTime),
        syncedFiles: syncResult.copied,
        compiledSwiftFiles: buildParsed.compiledSwiftFiles,
        simulator: shardLeases.first.map { "\($0.name) (\($0.udid))" },
        errors: buildParsed.errors,
        warnings: buildParsed.warnings,
        warningBreakdown: DiagnosticParser.classifyWarnings(
          buildParsed.warnings, repoWorktree: repo.worktree),
        warningsComplete: buildMeta.warningsComplete,
        flavorSwitched: buildMeta.flavorSwitched,
        previousFlavor: buildMeta.previousFlavor,
        cacheWarnings: buildParsed.cacheWarnings,
        cacheReset: didResetCache ? true : nil,
        timings: BuildTimings(
          setupSeconds: max(0, setupEnd - startTime),
          acquireSeconds: max(0, acquireEnd - setupEnd),
          checkoutSeconds: checkoutElapsed,
          syncSeconds: syncElapsed,
          prepareSeconds: max(0, prepareEnd - syncEnd),
          bootstrapSeconds: max(0, bootstrapEnd - prepareEnd),
          commandSeconds: max(0, commandEnd - bootstrapEnd),
          writeBackSeconds: max(0, writeBackEnd - commandEnd),
          finalizeSeconds: max(0, endTime - writeBackEnd),
          handoutSeconds: 0
        ),
        tests: buildParsed.tests,
        affectedTargets: affectedTargets,
        logPath: buildLogPath,
        warningsNote: buildWarningsNote,
        failureTail: buildFailureTail,
        hints: hints.isEmpty ? nil : hints
      )
    }

    // Phase 2: Locate .xctestrun and enumerate tests (shorter timeout + retry + single-sim fallback)
    let explicitXCTestRun: String? = {
      if let idx = finalArgs.firstIndex(of: "-xctestrun"), idx + 1 < finalArgs.count {
        return finalArgs[idx + 1]
      }
      return nil
    }()
    let testPlan = XcodeBuildArgs.extractTestPlan(from: finalArgs)
    guard
      let xctestrunPath = explicitXCTestRun
        ?? TestSharder.locateXCTestRun(
          in: slotPaths.derivedData,
          scheme: rewritten.flavor.scheme,
          testPlan: testPlan,
          modifiedAfter: buildPhaseStartDate
        )
    else {
      throw XCLaneError(
        .internalError,
        "Could not locate generated .xctestrun bundle in \(slotPaths.derivedData)/Build/Products after build-for-testing"
      )
    }

    let shardRunDir = URL(fileURLWithPath: slotPaths.derivedData)
      .appendingPathComponent("xclane-shards")
      .appendingPathComponent(
        "run-\(Int64(Date().timeIntervalSince1970 * 1000))-\(UUID().uuidString.prefix(6))"
      )
      .path
    try FileManager.default.createDirectory(atPath: shardRunDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(atPath: shardRunDir) }

    let enumOutPath = URL(fileURLWithPath: shardRunDir).appendingPathComponent(
      "enumerated-tests.json"
    ).path
    let enumStallTimeout =
      request.enumerationStallTimeoutSeconds
      ?? (stallTimeout > 0 ? min(stallTimeout, 60) : 60)
    let enumLogPath = makeLogPath(in: repo.logsDir, slot: slotPaths.n, label: "xcodebuild-enum")

    var enumeratedTests: [String]? = nil
    let enumLeaseOrder =
      shardLeases.count > 1 ? [shardLeases[0], shardLeases[1]] : [shardLeases[0]]
    for (attemptIdx, lease) in enumLeaseOrder.enumerated() {
      try? FileManager.default.removeItem(atPath: enumOutPath)
      let attemptArgs = TestSharder.enumerationArgs(
        xctestrunPath: xctestrunPath,
        destinationPlatform: destPlatform,
        simulatorUDID: lease.udid,
        outputPath: enumOutPath,
        originalArgs: finalArgs
      )
      let attemptLabel =
        attemptIdx == 0
        ? "shard phase 2/3 enumerating tests"
        : "shard phase 2/3 retrying test enumeration on \(lease.name)"
      onStatus?("Lane \(slotPaths.n): \(attemptLabel) (log: \(enumLogPath))")

      do {
        let enumOut = try await ProcessRunner.runStreaming(
          argv: ["xcodebuild"] + attemptArgs,
          cwd: rewritten.cwd,
          env: env,
          mapper: mapper,
          logPath: enumLogPath,
          stallTimeoutSeconds: enumStallTimeout,
          collectOutput: true,
          onSpawn: onChildSpawn,
          onStdout: { _ in },
          onStderr: { _ in }
        )
        if enumOut.exitCode == 0,
          FileManager.default.fileExists(atPath: enumOutPath),
          let enumData = try? Data(contentsOf: URL(fileURLWithPath: enumOutPath)),
          let parsedTests = try? TestSharder.parseEnumeratedTests(from: enumData)
        {
          enumeratedTests = parsedTests
          break
        }
      } catch let err as XCLaneError where err.code == .buildStalled {
        onStatus?(
          "Lane \(slotPaths.n): test enumeration stalled after \(enumStallTimeout)s on \(lease.name)"
        )
      }
    }

    var shardFailureTail: [String]?
    var shardSummaries: [TestShardSummary] = []
    var observedDurations: [String: Double] = [:]
    var runHints = hints

    if let enumeratedTests {
      let shardPlans = TestSharder.partition(
        tests: enumeratedTests,
        shardCount: shardLeases.count,
        suiteDurations: TestTimingsStore.load(from: repo.testTimingsPath)
      )

      if shardPlans.isEmpty {
        onStatus?("Lane \(slotPaths.n): enumeration found 0 enabled tests; skipping shard workers")
      } else {
        if shardPlans.count < shardLeases.count {
          for idx in shardPlans.count..<shardLeases.count {
            shardLeases[idx].release()
          }
        }

        onStatus?(
          "Lane \(slotPaths.n): shard phase 3/3 running \(enumeratedTests.count) test(s) across \(shardPlans.count) simulator shard(s)..."
        )

        var responseFiles: [String] = []
        responseFiles.reserveCapacity(shardPlans.count)
        for plan in shardPlans {
          let respPath = URL(fileURLWithPath: shardRunDir)
            .appendingPathComponent("shard-\(plan.shardIndex).txt")
            .path
          try Data((plan.tests.joined(separator: "\n") + "\n").utf8).write(
            to: URL(fileURLWithPath: respPath))
          responseFiles.append(respPath)
        }

        let shardResults = try await withThrowingTaskGroup(
          of: (TestShardSummary, [String: Double], [String]).self
        ) { group in
          for (idx, plan) in shardPlans.enumerated() {
            let lease = shardLeases[idx]
            let responseFilePath = responseFiles[idx]
            let workerArgs = TestSharder.shardWorkerArgs(
              xctestrunPath: xctestrunPath,
              destinationPlatform: destPlatform,
              simulatorUDID: lease.udid,
              responseFilePath: responseFilePath,
              shardIndex: plan.shardIndex,
              originalArgs: finalArgs
            )
            let workerArgv =
              request.lowPriority
              ? ProcessRunner.wrapLowPriority(argv: ["xcodebuild"] + workerArgs, env: env)
              : ["xcodebuild"] + workerArgs
            let shardLogPath = makeLogPath(
              in: repo.logsDir,
              slot: slotPaths.n,
              label: "xcodebuild-shard\(plan.shardIndex)"
            )

            group.addTask {
              let shardStart = MonotonicClock.uptimeSeconds()
              let acc = DiagnosticParser.StreamAccumulator()
              let out = try await ProcessRunner.runStreaming(
                argv: workerArgv,
                cwd: rewritten.cwd,
                env: env,
                mapper: mapper,
                logPath: shardLogPath,
                stallTimeoutSeconds: stallTimeout,
                collectOutput: false,
                onSpawn: onChildSpawn,
                onMappedLine: { acc.consume(line: $0) },
                onStdout: onStdout,
                onStderr: onStderr
              )
              let parsed = acc.finish()
              let summary = TestShardSummary(
                shard: plan.shardIndex,
                simulator: lease.udid,
                simulatorName: lease.name,
                testCount: plan.tests.count,
                passed: parsed.tests?.passed ?? 0,
                failed: parsed.tests?.failed ?? 0,
                skipped: parsed.tests?.skipped ?? 0,
                exitCode: out.exitCode,
                durationSeconds: max(0, MonotonicClock.uptimeSeconds() - shardStart),
                logPath: shardLogPath,
                failures: parsed.tests?.failures ?? []
              )
              return (summary, parsed.suiteDurations, parsed.tailLines)
            }
          }

          var collected: [(TestShardSummary, [String: Double], [String])] = []
          for try await item in group {
            collected.append(item)
          }
          return collected.sorted { $0.0.shard < $1.0.shard }
        }
        shardSummaries = shardResults.map(\.0)
        if buildParsed.errors.isEmpty {
          shardFailureTail =
            shardResults.first {
              $0.0.exitCode != 0 && $0.0.failures.isEmpty && !$0.2.isEmpty
            }?.2
        }
        for (_, durations, _) in shardResults {
          for (suite, dur) in durations {
            observedDurations[suite] = dur
          }
        }
        if !observedDurations.isEmpty {
          TestTimingsStore.mergeAndSave(observed: observedDurations, to: repo.testTimingsPath)
        }
      }
    } else {
      // Automatic fallback to single-simulator test-without-building after enumeration stalls/fails.
      for idx in 1..<shardLeases.count {
        shardLeases[idx].release()
      }
      let primaryLease = shardLeases[0]
      onStatus?(
        "Lane \(slotPaths.n): shard test enumeration failed/stalled; falling back to single-simulator test-without-building on \(primaryLease.name)"
      )
      runHints.append(
        "Shard test enumeration stalled or failed (see \(enumLogPath)); fell back automatically to single-simulator `test-without-building`."
      )

      var fallbackArgs = [
        "-xctestrun", xctestrunPath,
        "-destination", "platform=\(destPlatform),id=\(primaryLease.udid)",
      ]
      let forwardedFlags: Set<String> = [
        "-only-testing", "-skip-testing",
        "-only-test-configuration", "-skip-test-configuration",
        "-resultBundlePath", "-test-iterations",
        "-test-timeouts-enabled", "-default-test-execution-time-allowance",
        "-maximum-test-execution-time-allowance",
      ]
      var fi = 0
      while fi < finalArgs.count {
        let arg = finalArgs[fi]
        if arg.hasPrefix("-only-testing:") || arg.hasPrefix("-skip-testing:") {
          fallbackArgs.append(arg)
          fi += 1
          continue
        }
        if forwardedFlags.contains(arg), fi + 1 < finalArgs.count {
          fallbackArgs.append(arg)
          fallbackArgs.append(finalArgs[fi + 1])
          fi += 2
          continue
        }
        fi += 1
      }
      fallbackArgs.append("test-without-building")

      let fallbackLogPath = makeLogPath(
        in: repo.logsDir, slot: slotPaths.n, label: "xcodebuild-fallback")
      let fallbackArgv =
        request.lowPriority
        ? ProcessRunner.wrapLowPriority(argv: ["xcodebuild"] + fallbackArgs, env: env)
        : ["xcodebuild"] + fallbackArgs
      let fallbackStart = MonotonicClock.uptimeSeconds()
      let acc = DiagnosticParser.StreamAccumulator()
      let out = try await ProcessRunner.runStreaming(
        argv: fallbackArgv,
        cwd: rewritten.cwd,
        env: env,
        mapper: mapper,
        logPath: fallbackLogPath,
        stallTimeoutSeconds: stallTimeout,
        collectOutput: false,
        onSpawn: onChildSpawn,
        onMappedLine: { acc.consume(line: $0) },
        onStdout: onStdout,
        onStderr: onStderr
      )
      let parsed = acc.finish()
      if !parsed.suiteDurations.isEmpty {
        TestTimingsStore.mergeAndSave(observed: parsed.suiteDurations, to: repo.testTimingsPath)
      }
      let summary = TestShardSummary(
        shard: 1,
        simulator: primaryLease.udid,
        simulatorName: primaryLease.name,
        testCount: (parsed.tests?.passed ?? 0) + (parsed.tests?.failed ?? 0)
          + (parsed.tests?.skipped ?? 0),
        passed: parsed.tests?.passed ?? 0,
        failed: parsed.tests?.failed ?? 0,
        skipped: parsed.tests?.skipped ?? 0,
        exitCode: out.exitCode,
        durationSeconds: max(0, MonotonicClock.uptimeSeconds() - fallbackStart),
        logPath: fallbackLogPath,
        failures: parsed.tests?.failures ?? []
      )
      shardSummaries = [summary]
      if buildParsed.errors.isEmpty && out.exitCode != 0 && summary.failures.isEmpty
        && !parsed.tailLines.isEmpty
      {
        shardFailureTail = parsed.tailLines
      }
    }

    let commandEnd = MonotonicClock.uptimeSeconds()

    // Finalize write-back, slot state, and product handouts
    let writeBackResult =
      (try? WorktreeMirror.writeBack(
        slotSrc: slotPaths.src,
        worktree: repo.worktree,
        files: &state.files,
        terminatedBySignal: nil,
        submodules: syncResult.submodules,
        untrackedSinceNs: postSyncNs
      )) ?? WriteBackResult()
    if !writeBackResult.returned.isEmpty || !writeBackResult.deleted.isEmpty
      || !writeBackResult.conflicts.isEmpty
    {
      onStatus?(
        "Lane \(slotPaths.n): write-back returned=\(writeBackResult.returned.count) deleted=\(writeBackResult.deleted.count) conflicts=\(writeBackResult.conflicts.count)"
      )
    }
    let writeBackEnd = MonotonicClock.uptimeSeconds()

    let allShardsOK = shardSummaries.allSatisfy { $0.exitCode == 0 }
    let flavorKey = rewritten.flavor.cacheKey
    let prevFlavorCompiled = initialState.flavorCompiledCounts[flavorKey]
    let buildMeta = Self.evaluateBuildMetadata(
      isWarmSlot: isWarmSlot,
      actionClass: rewritten.flavor.actionClass,
      previousFlavor: previousFlavor,
      currentFlavor: rewritten.flavor,
      previousFlavorCompiledCount: prevFlavorCompiled,
      compiledSwiftFiles: buildParsed.compiledSwiftFiles
    )

    if !writeBackResult.returned.isEmpty || !writeBackResult.deleted.isEmpty
      || writeBackResult.manifestMutated
    {
      try? SlotState.saveManifest(state.files, to: slotPaths.manifest)
    }

    finalizeSlotStateAfterBuild(
      buildSucceeded: allShardsOK,
      state: &state,
      slotPaths: slotPaths,
      repo: repo,
      rewritten: rewritten,
      rawArgs: request.args,
      cwd: request.cwd,
      currentCacheEnabled: currentCacheEnabled,
      commandSeconds: max(0, commandEnd - bootstrapEnd),
      compiledSwiftFiles: buildParsed.compiledSwiftFiles,
      prevFlavorCompiled: prevFlavorCompiled,
      writeBackChanged: !writeBackResult.returned.isEmpty || !writeBackResult.deleted.isEmpty
    )
    let finalizeEnd = MonotonicClock.uptimeSeconds()

    var handedOutProducts: [String] = []
    if allShardsOK, let productsDir = request.productsDir {
      let includeDSYMs = shouldIncludeDSYMs(
        rewritten: rewritten, includeSimulatorDSYMs: request.includeSimulatorDSYMs)
      let handoutOptions = ProductHandoutOptions(
        activeSubdir: ProductHandout.activeProductsSubdirName(for: rewritten.flavor),
        bundlesOnly: request.productsBundlesOnly,
        filterPatterns: request.productsFilter,
        skipDSYMs: !includeDSYMs,
        modifiedAfter: buildStartDate
      )
      let dest = resolvePath(productsDir, against: request.cwd)
      handedOutProducts.append(
        contentsOf: handOutProducts(
          from: URL(fileURLWithPath: slotPaths.derivedData).appendingPathComponent("Build/Products")
            .path,
          to: dest,
          useCloneProducts: true,
          derivedData: slotPaths.derivedData,
          slotSrc: slotPaths.src,
          repo: repo,
          includeDSYMs: includeDSYMs,
          options: handoutOptions
        ))
    }
    let endTime = MonotonicClock.uptimeSeconds()

    let baseWarningsNote: String? =
      buildMeta.warningsComplete
      ? nil
      : "Warnings may be incomplete because this incremental build recompiled fewer Swift files than a full build."
    let baseSummary = BuildSummary(
      ok: true,
      exitCode: 0,
      slot: slotPaths.n,
      durationSeconds: max(0, endTime - startTime),
      syncedFiles: syncResult.copied,
      compiledSwiftFiles: buildParsed.compiledSwiftFiles,
      simulator: shardLeases.first.map { "\($0.name) (\($0.udid))" },
      errors: buildParsed.errors,
      warnings: buildParsed.warnings,
      warningBreakdown: DiagnosticParser.classifyWarnings(
        buildParsed.warnings, repoWorktree: repo.worktree),
      warningsComplete: buildMeta.warningsComplete,
      flavorSwitched: buildMeta.flavorSwitched,
      previousFlavor: buildMeta.previousFlavor,
      cacheWarnings: buildParsed.cacheWarnings,
      cacheReset: didResetCache ? true : nil,
      timings: BuildTimings(
        setupSeconds: max(0, setupEnd - startTime),
        acquireSeconds: max(0, acquireEnd - setupEnd),
        checkoutSeconds: checkoutElapsed,
        syncSeconds: syncElapsed,
        prepareSeconds: max(0, prepareEnd - syncEnd),
        bootstrapSeconds: max(0, bootstrapEnd - prepareEnd),
        commandSeconds: max(0, commandEnd - bootstrapEnd),
        writeBackSeconds: max(0, writeBackEnd - commandEnd),
        finalizeSeconds: max(0, finalizeEnd - writeBackEnd),
        handoutSeconds: max(0, endTime - finalizeEnd)
      ),
      affectedTargets: affectedTargets,
      products: handedOutProducts,
      logPath: buildLogPath,
      warningsNote: baseWarningsNote,
      failureTail: shardFailureTail,
      hints: runHints.isEmpty ? nil : runHints
    )

    return TestSharder.aggregate(
      buildSummary: baseSummary,
      shardSummaries: shardSummaries,
      totalDuration: max(0, endTime - startTime)
    )
  }

  private func acquireSlot(
    repo: RepoIdentity,
    head: String,
    flavor: BuildFlavor?,
    currentDirtyPaths: Set<String>,
    laneRoles: [LaneRoleConfig] = [],
    requestedSlot: Int?,
    waitSeconds: Int,
    label: String,
    jobId: String? = nil,
    onWaitMessage: (@Sendable (String) -> Void)?
  ) async throws -> (SlotPaths, HeldLock, SlotState) {
    let deadlineUptime = MonotonicClock.uptimeSeconds() + Double(max(waitSeconds, 0))
    let qDir = URL(fileURLWithPath: repo.slotsDir).appendingPathComponent("queue").path
    var ticket: WaitTicket? = nil
    defer { ticket?.release() }

    var attempt = 0
    var lastMessageUptime: Double?
    var warmWaitStartUptime: Double?

    func nextBackoffMs() -> Int {
      let backoffMs: Int
      switch attempt {
      case 0..<3: backoffMs = 100
      case 3..<7: backoffMs = 150
      default: backoffMs = 250
      }
      attempt += 1
      return backoffMs
    }

    func describeHolder(for slotNumber: Int) -> String {
      let paths = repo.slotPaths(slotNumber)
      guard let owner = KernelLock.holder(lockPath: paths.lock, ownerPath: paths.owner) else {
        return "busy"
      }
      var parts: [String] = ["pid \(owner.pid)"]
      if let jid = owner.jobId, !jid.isEmpty { parts.append(jid) }
      if let cpid = owner.childPid, cpid > 0 { parts.append("child \(cpid)") }
      parts.append(owner.label)
      if owner.sinceEpochMs > 0 {
        let elapsed = max(
          0, (Int64(Date().timeIntervalSince1970 * 1000) - owner.sinceEpochMs) / 1000)
        parts.append("\(elapsed)s")
      }
      return parts.joined(separator: ", ")
    }

    func freeSlotCount() -> Int {
      var free = 0
      for n in 1...max(1, config.slots) where !KernelLock.isHeld(lockPath: repo.slotPaths(n).lock) {
        free += 1
      }
      return free
    }

    func waitersAhead(matching targets: Set<String>) -> Int {
      if let ticket {
        return WaitQueue.positionAhead(of: ticket, in: qDir, matchingTargets: targets)
      }
      return WaitQueue.countWaiters(in: qDir, matchingTargets: targets)
    }

    while true {
      try Task.checkCancellation()

      var queueSuffix = ""
      if let requestedSlot {
        let paths = repo.slotPaths(requestedSlot)
        let target = "lane-\(requestedSlot)"
        let sameTargetAhead = waitersAhead(matching: [target])
        let inAutoPool = requestedSlot <= max(1, config.slots)
        let blockingAnyAhead = inAutoPool ? waitersAhead(matching: ["any"]) : 0
        let freeCount = inAutoPool ? freeSlotCount() : 0
        let mayAcquirePinned =
          sameTargetAhead == 0
          && (!inAutoPool || blockingAnyAhead == 0 || blockingAnyAhead < freeCount)

        if mayAcquirePinned {
          if let held = KernelLock.tryAcquire(
            lockPath: paths.lock,
            ownerPath: paths.owner,
            label: label,
            worktree: repo.worktree,
            jobId: jobId
          ) {
            let state = SlotState.loadWithManifest(
              statePath: paths.state, manifestPath: paths.manifest)
            return (paths, held, state)
          }
        }
        if sameTargetAhead + blockingAnyAhead > 0 {
          queueSuffix = "; queue #\(sameTargetAhead + blockingAnyAhead + 1)"
        }
        if ticket == nil && waitSeconds > 0 {
          ticket = WaitQueue.enqueue(
            queueDir: qDir,
            kind: "lane",
            label: label,
            worktree: repo.worktree,
            jobId: jobId,
            target: target
          )
        }
      } else {
        let anyAhead = waitersAhead(matching: ["any"])
        let freeCount = freeSlotCount()
        let mayAcquireAny = (anyAhead == 0 || anyAhead < freeCount)
        if anyAhead > 0 {
          queueSuffix = "; queue #\(anyAhead + 1)"
        }

        if mayAcquireAny {
          let slotCount = max(1, config.slots)
          let ranked = try await Self.runBlockingOffPool {
            let localFM = FileManager.default
            let candidates = (1...slotCount).map { n -> SlotCandidate in
              let paths = repo.slotPaths(n)
              let state = SlotState.loadMetadata(from: paths.state)
              let missing =
                state.source.map { !$0.isEmpty && !localFM.fileExists(atPath: $0) } ?? false
              return SlotCandidate(slotNumber: n, state: state, sourceMissing: missing)
            }
            return SlotSelector.rankSlots(
              candidates: candidates,
              worktree: repo.worktree,
              head: head,
              flavor: flavor,
              currentDirtyPaths: currentDirtyPaths,
              laneRoles: laneRoles,
              diffFilesBetween: { fromHead, toHead in
                (try? GitClient.diffNames(in: repo.worktree, from: fromHead, to: toHead)) ?? []
              }
            )
          }.get()

          func isWaitWorthy(_ slot: RankedSlot) -> Bool {
            flavor != nil && slot.tier <= 1 && slot.state.buildFlavor != nil
          }

          let bestBusyIndex = ranked.firstIndex { slot in
            isWaitWorthy(slot) && KernelLock.isHeld(lockPath: repo.slotPaths(slot.slotNumber).lock)
          }

          let prefixLimit = bestBusyIndex ?? ranked.count
          for idx in 0..<prefixLimit {
            let slot = ranked[idx]
            if waitersAhead(matching: ["lane-\(slot.slotNumber)"]) > 0 {
              continue
            }
            let paths = repo.slotPaths(slot.slotNumber)
            if let held = KernelLock.tryAcquire(
              lockPath: paths.lock,
              ownerPath: paths.owner,
              label: label,
              worktree: repo.worktree,
              jobId: jobId
            ) {
              let state = SlotState.loadWithManifest(
                statePath: paths.state, manifestPath: paths.manifest)
              return (paths, held, state)
            }
          }

          if let bestBusyIndex {
            let bestBusy = ranked[bestBusyIndex]
            let tail = ranked[(bestBusyIndex + 1)...]
            let firstFree = tail.first { slot in
              !KernelLock.isHeld(lockPath: repo.slotPaths(slot.slotNumber).lock)
                && waitersAhead(matching: ["lane-\(slot.slotNumber)"]) == 0
            }
            let noWaitFreeTierCeiling = (flavor != nil) ? 1 : 0

            if let firstFree, firstFree.tier <= noWaitFreeTierCeiling {
              for slot in tail where slot.tier <= noWaitFreeTierCeiling {
                if waitersAhead(matching: ["lane-\(slot.slotNumber)"]) > 0 {
                  continue
                }
                let paths = repo.slotPaths(slot.slotNumber)
                if let held = KernelLock.tryAcquire(
                  lockPath: paths.lock,
                  ownerPath: paths.owner,
                  label: label,
                  worktree: repo.worktree,
                  jobId: jobId
                ) {
                  let state = SlotState.loadWithManifest(
                    statePath: paths.state, manifestPath: paths.manifest)
                  return (paths, held, state)
                }
              }
            }

            if let firstFree, firstFree.tier > noWaitFreeTierCeiling {
              let maxWarmWait = Double(min(config.warmSlotWaitSeconds, max(waitSeconds, 0)))
              let effectiveWarmWait: Double
              if maxWarmWait <= 0 {
                effectiveWarmWait = 0
              } else if let lastCmd = bestBusy.state.lastCommandSeconds, lastCmd > 0 {
                effectiveWarmWait = min(maxWarmWait, max(1.0, ceil(lastCmd * 1.2)))
              } else {
                effectiveWarmWait = maxWarmWait
              }

              let nowUptime = MonotonicClock.uptimeSeconds()
              if effectiveWarmWait > 0 {
                let waitOrigin = warmWaitStartUptime ?? nowUptime
                warmWaitStartUptime = waitOrigin
                let warmDeadline = min(deadlineUptime, waitOrigin + effectiveWarmWait)
                if nowUptime < warmDeadline {
                  if lastMessageUptime == nil || nowUptime - lastMessageUptime! >= 5.0 {
                    let holderDesc = describeHolder(for: bestBusy.slotNumber)
                    if let lastCmd = bestBusy.state.lastCommandSeconds, lastCmd > 0 {
                      onWaitMessage?(
                        "Waiting for warm lane \(bestBusy.slotNumber) (\(holderDesc); last build \(Int(round(lastCmd)))s, up to \(Int(round(effectiveWarmWait)))s)..."
                      )
                    } else {
                      onWaitMessage?(
                        "Waiting for warm lane \(bestBusy.slotNumber) (\(holderDesc); up to \(Int(round(effectiveWarmWait)))s)..."
                      )
                    }
                    lastMessageUptime = nowUptime
                  }

                  let backoffMs = nextBackoffMs()
                  let remainingWarmMs = max(1, Int((warmDeadline - nowUptime) * 1000))
                  try await Task.sleep(for: .milliseconds(min(backoffMs, remainingWarmMs)))
                  continue
                }
              }

              for slot in tail {
                if waitersAhead(matching: ["lane-\(slot.slotNumber)"]) > 0 {
                  continue
                }
                let paths = repo.slotPaths(slot.slotNumber)
                if let held = KernelLock.tryAcquire(
                  lockPath: paths.lock,
                  ownerPath: paths.owner,
                  label: label,
                  worktree: repo.worktree,
                  jobId: jobId
                ) {
                  let state = SlotState.loadWithManifest(
                    statePath: paths.state, manifestPath: paths.manifest)
                  if slot.state.head == nil {
                    onWaitMessage?(
                      "Lane \(bestBusy.slotNumber) busy; using cold lane \(slot.slotNumber) (expect a full build)"
                    )
                  } else if slot.state.buildFlavor == nil {
                    onWaitMessage?(
                      "Lane \(bestBusy.slotNumber) busy; using synced lane \(slot.slotNumber) (not built yet; expect a full build)"
                    )
                  } else {
                    onWaitMessage?(
                      "Lane \(bestBusy.slotNumber) busy; using lane \(slot.slotNumber) (different flavor)"
                    )
                  }
                  return (paths, held, state)
                }
              }
            }
          }
        }

        if ticket == nil && waitSeconds > 0 {
          ticket = WaitQueue.enqueue(
            queueDir: qDir,
            kind: "lane",
            label: label,
            worktree: repo.worktree,
            jobId: jobId,
            target: "any"
          )
        }
      }

      let nowUptime = MonotonicClock.uptimeSeconds()
      if waitSeconds <= 0 || nowUptime >= deadlineUptime {
        let holderSummary: String
        if let requestedSlot {
          holderSummary = " (held by \(describeHolder(for: requestedSlot)))"
        } else {
          holderSummary = ""
        }
        throw XCLaneError(
          .slotsBusy,
          requestedSlot != nil
            ? "Requested lane \(requestedSlot!) is busy\(holderSummary)"
            : "All \(config.slots) build lane(s) for this repo are busy",
          hint: "Wait for an active build to finish or increase `lanes` in config.json.",
          next: [NextAction(command: "xclane lanes list", why: "inspect active lane holders")]
        )
      }

      if lastMessageUptime == nil || nowUptime - lastMessageUptime! >= 5.0 {
        if let requestedSlot {
          onWaitMessage?(
            "Waiting for lane \(requestedSlot) (held by \(describeHolder(for: requestedSlot))\(queueSuffix))..."
          )
        } else {
          onWaitMessage?("Waiting for a free build lane\(queueSuffix)...")
        }
        lastMessageUptime = nowUptime
      }

      let backoffMs = nextBackoffMs()
      let remainingMs = max(1, Int((deadlineUptime - nowUptime) * 1000))
      try await Task.sleep(for: .milliseconds(min(backoffMs, remainingMs)))
    }
  }

  private func makeLogPath(in logsDir: String, slot: Int, label: String) -> String {
    try? FileManager.default.createDirectory(atPath: logsDir, withIntermediateDirectories: true)
    let ts = Int64(Date().timeIntervalSince1970 * 1000)
    return URL(fileURLWithPath: logsDir)
      .appendingPathComponent("\(ts)-lane\(slot)-\(label).log")
      .path
  }

  private func mapSubpath(_ cwd: String, from worktree: String, to slotSrc: String) -> String {
    let normCwd = URL(fileURLWithPath: cwd).resolvingSymlinksInPath().standardizedFileURL.path
    let normWt = URL(fileURLWithPath: worktree).resolvingSymlinksInPath().standardizedFileURL.path
    if normCwd == normWt {
      return slotSrc
    }
    let prefix = normWt.hasSuffix("/") ? normWt : normWt + "/"
    if normCwd.hasPrefix(prefix) {
      let rel = String(normCwd.dropFirst(prefix.count))
      return URL(fileURLWithPath: slotSrc).appendingPathComponent(rel).path
    }
    return slotSrc
  }

  private func resolvePath(_ raw: String, against base: String) -> String {
    if raw.hasPrefix("/") {
      return URL(fileURLWithPath: raw).standardizedFileURL.path
    }
    return URL(fileURLWithPath: base).appendingPathComponent(raw).standardizedFileURL.path
  }

  private func loadPIFGraphForRepo(repo: RepoIdentity, primarySlot: SlotPaths, currentHead: String)
    -> PIFGraph?
  {
    if let direct = PIFGraph.load(from: primarySlot.derivedData, slotSrc: primarySlot.src) {
      return direct
    }
    let candidates = (1...max(1, config.slots))
      .filter { $0 != primarySlot.n }
      .map { n -> (n: Int, paths: SlotPaths, state: SlotState) in
        let paths = repo.slotPaths(n)
        return (n, paths, SlotState.loadMetadata(from: paths.state))
      }
      .sorted { lhs, rhs in
        let lhsHeadMatch = lhs.state.head == currentHead
        let rhsHeadMatch = rhs.state.head == currentHead
        if lhsHeadMatch != rhsHeadMatch { return lhsHeadMatch }
        let lhsUsed = lhs.state.usedAtEpochMs ?? 0
        let rhsUsed = rhs.state.usedAtEpochMs ?? 0
        if lhsUsed != rhsUsed { return lhsUsed > rhsUsed }
        return lhs.n < rhs.n
      }
    for candidate in candidates {
      if let graph = PIFGraph.load(from: candidate.paths.derivedData, slotSrc: candidate.paths.src)
      {
        return graph
      }
    }
    return nil
  }

  private func shouldIncludeDSYMs(
    rewritten: RewrittenXcodeBuildArgs,
    includeSimulatorDSYMs: Bool
  ) -> Bool {
    let isSimulator =
      rewritten.flavor.destinationFamily?
      .localizedCaseInsensitiveContains("simulator") == true
    return !isSimulator || includeSimulatorDSYMs || config.includeSimulatorDSYMs
  }

  private func handOutProducts(
    from sourceDir: String,
    to destinationDir: String,
    useCloneProducts: Bool,
    derivedData: String,
    slotSrc: String,
    repo: RepoIdentity,
    includeDSYMs: Bool,
    options: ProductHandoutOptions? = nil
  ) -> [String] {
    let copied: [String]?
    if useCloneProducts {
      copied = try? ProductHandout.cloneProducts(
        derivedData: derivedData,
        destination: destinationDir,
        skipDSYMs: !includeDSYMs,
        options: options
      )
    } else {
      copied = try? ProductHandout.mergeProducts(
        from: sourceDir,
        to: destinationDir,
        skipDSYMs: !includeDSYMs
      )
    }
    guard let copied else { return [] }
    if includeDSYMs {
      embedDebugSymbolsIfAllowed(
        productsDir: destinationDir,
        slotSrc: slotSrc,
        repo: repo
      )
    }
    return copied
  }

  private func embedDebugSymbolsIfAllowed(
    productsDir: String,
    slotSrc: String,
    repo: RepoIdentity
  ) {
    ProductHandout.embedDebugSymbols(
      productsDir: productsDir,
      slotSrc: slotSrc,
      worktree: repo.worktree,
      dsymCacheDir: repo.dsymCacheDir
    )
    _ = Housekeeping.pruneStaleDSYMsWithMetrics(
      in: repo.dsymCacheDir,
      maxAgeDays: max(config.slotIdleDays, 14),
      limitMB: config.dsymCacheLimitMB,
      now: Date()
    )
  }
}
