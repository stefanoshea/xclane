import Foundation

public struct SlotInfo: Codable, Sendable, Equatable {
    public let slot: Int
    public let busy: Bool
    public let holder: LockOwner?
    public let source: String?
    public let head: String?
    public let usedAtEpochMs: Int64?
    public let buildFlavor: BuildFlavor?
    public let dirtyCount: Int
    public let sizeBytes: Int64?

    public init(
        slot: Int,
        busy: Bool,
        holder: LockOwner?,
        source: String?,
        head: String?,
        usedAtEpochMs: Int64?,
        buildFlavor: BuildFlavor?,
        dirtyCount: Int,
        sizeBytes: Int64? = nil
    ) {
        self.slot = slot
        self.busy = busy
        self.holder = holder
        self.source = source
        self.head = head
        self.usedAtEpochMs = usedAtEpochMs
        self.buildFlavor = buildFlavor
        self.dirtyCount = dirtyCount
        self.sizeBytes = sizeBytes
    }
}

public struct StorageBreakdown: Codable, Sendable, Equatable {
    public let slotsPhysicalBytes: Int64
    public let cachePhysicalBytes: Int64
    public let compilationCachePhysicalBytes: Int64
    public let packageCachePhysicalBytes: Int64
    public let logsPhysicalBytes: Int64
    public let simulatorsPhysicalBytes: Int64
    public let totalPhysicalBytes: Int64

    public init(
        slotsPhysicalBytes: Int64,
        cachePhysicalBytes: Int64,
        compilationCachePhysicalBytes: Int64 = 0,
        packageCachePhysicalBytes: Int64 = 0,
        logsPhysicalBytes: Int64,
        simulatorsPhysicalBytes: Int64
    ) {
        self.slotsPhysicalBytes = slotsPhysicalBytes
        self.cachePhysicalBytes = cachePhysicalBytes
        self.compilationCachePhysicalBytes = compilationCachePhysicalBytes
        self.packageCachePhysicalBytes = packageCachePhysicalBytes
        self.logsPhysicalBytes = logsPhysicalBytes
        self.simulatorsPhysicalBytes = simulatorsPhysicalBytes
        self.totalPhysicalBytes = slotsPhysicalBytes + cachePhysicalBytes + logsPhysicalBytes + simulatorsPhysicalBytes
    }
}

public struct StatusReport: Codable, Sendable, Equatable {
    public let root: String
    public let maxConcurrent: Int
    public let configuredSlots: Int
    public let activePermits: [PermitHolder]
    public let gui: XcodeGUIStatus
    public let repoWorktree: String?
    public let slots: [SlotInfo]
    public let simulators: [ManagedSimulatorInfo]
    public let storage: StorageBreakdown?

    public init(
        root: String,
        maxConcurrent: Int,
        configuredSlots: Int,
        activePermits: [PermitHolder],
        gui: XcodeGUIStatus,
        repoWorktree: String?,
        slots: [SlotInfo],
        simulators: [ManagedSimulatorInfo],
        storage: StorageBreakdown? = nil
    ) {
        self.root = root
        self.maxConcurrent = maxConcurrent
        self.configuredSlots = configuredSlots
        self.activePermits = activePermits
        self.gui = gui
        self.repoWorktree = repoWorktree
        self.slots = slots
        self.simulators = simulators
        self.storage = storage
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

    public init(
        ok: Bool,
        configPath: String,
        root: String,
        checks: [DoctorCheck],
        envDiff: EnvDiffReport? = nil
    ) {
        self.ok = ok
        self.configPath = configPath
        self.root = root
        self.checks = checks
        self.envDiff = envDiff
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
    public let simSlot: Bool?
    public let simDevice: String?
    public let simOS: String?
    public let productsDir: String?
    public let stallTimeoutSeconds: Int?
    public let rawEnv: [String: String]

    public init(
        args: [String],
        cwd: String,
        requestedSlot: Int? = nil,
        waitSeconds: Int? = nil,
        noYield: Bool = false,
        noCache: Bool = false,
        forceCache: Bool = false,
        simSlot: Bool? = nil,
        simDevice: String? = nil,
        simOS: String? = nil,
        productsDir: String? = nil,
        stallTimeoutSeconds: Int? = nil,
        rawEnv: [String: String] = ProcessInfo.processInfo.environment
    ) {
        self.args = args
        self.cwd = cwd
        self.requestedSlot = requestedSlot
        self.waitSeconds = waitSeconds
        self.noYield = noYield
        self.noCache = noCache
        self.forceCache = forceCache
        self.simSlot = simSlot
        self.simDevice = simDevice
        self.simOS = simOS
        self.productsDir = productsDir
        self.stallTimeoutSeconds = stallTimeoutSeconds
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
    public let rawEnv: [String: String]

    public init(
        command: [String],
        cwd: String,
        requestedSlot: Int? = nil,
        waitSeconds: Int? = nil,
        noYield: Bool = false,
        noCache: Bool = false,
        stallTimeoutSeconds: Int? = nil,
        rawEnv: [String: String] = ProcessInfo.processInfo.environment
    ) {
        self.command = command
        self.cwd = cwd
        self.requestedSlot = requestedSlot
        self.waitSeconds = waitSeconds
        self.noYield = noYield
        self.noCache = noCache
        self.stallTimeoutSeconds = stallTimeoutSeconds
        self.rawEnv = rawEnv
    }
}

public struct SlotCoordinator: Sendable {
    public let root: String
    public let config: UserConfig
    public let configPath: String

    public init(root: String, config: UserConfig, configPath: String = "") {
        self.root = root
        self.config = config
        self.configPath = configPath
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
        let startTime = Date()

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
            return BuildSummary(
                ok: out.exitCode == 0,
                exitCode: out.exitCode,
                slot: 0,
                durationSeconds: Date().timeIntervalSince(startTime),
                syncedFiles: 0,
                compiledSwiftFiles: parsed.compiledSwiftFiles,
                errors: parsed.errors,
                warnings: parsed.warnings,
                tests: parsed.tests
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

        let argsWithCache = SharedCacheManager.injectCacheArgs(
            into: request.args,
            repo: repo,
            config: config,
            disableCache: request.noCache,
            forceCache: request.forceCache,
            createDirectories: false
        )

        let previewRewritten = XcodeBuildArgs.rewrite(
            args: argsWithCache,
            cwd: request.cwd,
            worktree: repo.worktree,
            slotSrc: repo.worktree,
            slotDerivedData: "/tmp/xclane-preview-dd"
        )

        let effectiveWait = request.waitSeconds ?? config.waitSeconds
        let shouldYield = !request.noYield && config.yieldToXcodeGUI

        // 1) Daily housekeeping sweep
        Housekeeping.sweepIfDue(root: root, config: config)
        let setupEnd = Date()

        // 2) Xcode GUI Yield Gate
        let guiWatcher = XcodeGUIWatcher(root: root, config: config)
        if shouldYield {
            try await guiWatcher.waitUntilIdle(waitSeconds: effectiveWait, onWaitMessage: onStatus)
        }

        // 3) Acquire machine-wide permit (re-checking GUI yield before each attempt)
        let beforeAttempt: (@Sendable () async throws -> Void)? = shouldYield
            ? { @Sendable () async throws -> Void in
                try await guiWatcher.waitUntilIdle(waitSeconds: effectiveWait, onWaitMessage: onStatus)
            }
            : nil
        let permit = try await PermitPool.acquire(
            root: root,
            maxConcurrent: config.maxConcurrent,
            waitSeconds: effectiveWait,
            label: "xcodebuild",
            worktree: repo.worktree,
            beforeAttempt: beforeAttempt,
            onWaitMessage: onStatus
        )
        defer { permit.release() }

        // 4) Acquire best free repo slot via SlotSelector + KernelLock
        let (slotPaths, slotLock, initialState) = try await acquireSlot(
            repo: repo,
            head: head,
            flavor: previewRewritten.flavor,
            currentDirtyPaths: currentDirty,
            requestedSlot: request.requestedSlot,
            waitSeconds: effectiveWait,
            label: "xcodebuild",
            onWaitMessage: onStatus
        )
        defer { slotLock.release() }
        let acquireEnd = Date()
        onStatus?("Slot \(slotPaths.n) acquired (\(initialState.head == nil ? "cold" : "warm"))")

        // 5) Ensure locked detached git worktree, sync files, save state, run PrepareRunner
        let isWarmSlot = (initialState.head != nil)
        let previousFlavor = initialState.buildFlavor
        Housekeeping.recordRepo(repo)
        let isFreshCheckout = try GitClient.ensureDetachedWorktree(
            repoWorktree: repo.worktree,
            slotSrc: slotPaths.src,
            head: head,
            cleanUntracked: !isWarmSlot
        )
        let checkoutEnd = Date()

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
        state.buildFlavor = previewRewritten.flavor
        try state.saveMetadata(to: slotPaths.state)
        if syncResult.manifestMutated || !FileManager.default.fileExists(atPath: slotPaths.manifest) {
            try SlotState.saveManifest(state.files, to: slotPaths.manifest)
        }

        let rewritten = XcodeBuildArgs.rewrite(
            args: argsWithCache,
            cwd: request.cwd,
            worktree: repo.worktree,
            slotSrc: slotPaths.src,
            slotDerivedData: slotPaths.derivedData
        )

        if let previousFlavor, previousFlavor != rewritten.flavor {
            let flavorChangeDesc = previousFlavor.transitionDescription(to: rewritten.flavor)
            onStatus?(
                "Slot \(slotPaths.n): switched build flavor (\(flavorChangeDesc)); shared modules may rebuild"
            )
        }

        // Never pass XCLANE_WORKTREE into xcodebuild (Xcode hashes env into build plans),
        // and compare env stability before adding slot-specific XCLANE_SLOT/XCLANE_DERIVED_DATA.
        var env = EnvSanitizer.sanitize(request.rawEnv, config: config.env, cwd: rewritten.cwd)
        env.removeValue(forKey: "XCLANE_WORKTREE")
        var envForDiff = env
        envForDiff.removeValue(forKey: "PWD")
        _ = EnvSanitizer.diffFromLast(
            sanitizedEnv: envForDiff,
            statePath: XCLaneLayout.lastEnvPath(root: root),
            recordCurrent: true
        )
        env["XCLANE_SLOT"] = "\(slotPaths.n)"
        env["XCLANE_DERIVED_DATA"] = slotPaths.derivedData
        let syncEnd = Date()

        let checkoutElapsed = checkoutEnd.timeIntervalSince(acquireEnd)
        let syncElapsed = syncEnd.timeIntervalSince(checkoutEnd)
        if isWarmSlot {
            onStatus?(
                "Slot \(slotPaths.n): synced \(syncResult.copied) changed file(s) (\(syncResult.skippedStatHit) stat-skipped, \(syncResult.skippedOIDHit) OID-skipped) in \(String(format: "%.2fs", syncElapsed))"
            )
        } else {
            onStatus?(
                "Slot \(slotPaths.n): initialized cold slot checkout in \(String(format: "%.2fs", checkoutElapsed)); initial sync copied \(syncResult.copied) file(s) (\(syncResult.skippedContentMatch) verified against fresh checkout) in \(String(format: "%.2fs", syncElapsed))"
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
        let prepareEnd = Date()

        // 6) Bootstrap shared SourcePackages, inject shared cache args, acquire simulator lease
        let bootstrapResult = SharedCacheManager.bootstrapSourcePackagesIfNeeded(
            repo: repo,
            targetSlot: slotPaths,
            slotCount: config.slots,
            containerRelPath: rewritten.containerRelativePath
        )
        if bootstrapResult.bootstrapped, let desc = bootstrapResult.sourceDescription {
            onStatus?("Slot \(slotPaths.n): bootstrapped SourcePackages from \(desc)")
        }
        if let donorHash = bootstrapResult.donorPackageResolvedHash, state.packageResolvedHash == nil {
            state.packageResolvedHash = donorHash
        }

        let (pkgHash, pkgRevs) = SharedCacheManager.computePackageResolvedHash(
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
            config: config,
            disableCache: request.noCache,
            forceCache: request.forceCache
        )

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
            finalArgs.append(contentsOf: ["-skipPackageUpdates", "-onlyUsePackageVersionsFromResolvedFile"])
        case .formatChanged:
            onStatus?("Slot \(slotPaths.n): package hash format changed; resolving Swift packages once...")
        case .coldSlot:
            onStatus?("Slot \(slotPaths.n): resolving Swift packages from network (cold slot)...")
        case .resolvedChanged:
            onStatus?("Slot \(slotPaths.n): resolving Swift packages from network (Package.resolved changed)...")
        case .callerOverride, .noResolvedFile:
            break
        }

        var simLease: SimulatorLease?
        defer { simLease?.release() }

        let hasAnyDestination = finalArgs.contains("-destination")
        let wantsSimLease = Self.shouldLeaseSimulator(
            simSlot: request.simSlot,
            simDevice: request.simDevice,
            hasSimulatorRequest: rewritten.simulatorRequest != nil,
            isTestAction: rewritten.isTestAction,
            hasAnyDestination: hasAnyDestination,
            autoLease: config.simPool.autoLease
        )

        if wantsSimLease {
            let pool = SimulatorPool(root: root, config: config.simPool)
            if let simReq = rewritten.simulatorRequest {
                let explicitDestName = simReq.deviceName.isEmpty ? nil : simReq.deviceName
                let explicitDestOS = (simReq.osVersion?.isEmpty == false) ? simReq.osVersion : nil
                let deviceName = request.simDevice ?? explicitDestName ?? projectConfig.sim?.deviceName ?? config.simPool.defaultDeviceName
                let osVersion = request.simOS ?? explicitDestOS ?? projectConfig.sim?.osVersion
                let lease = try await pool.lease(
                    deviceName: deviceName,
                    platform: simReq.platform,
                    osVersion: osVersion,
                    label: "xcodebuild-slot-\(slotPaths.n)",
                    worktree: repo.worktree,
                    waitSeconds: effectiveWait
                )
                simLease = lease
                finalArgs = XcodeBuildArgs.replacingDestination(
                    in: finalArgs,
                    at: simReq.argIndex,
                    platform: simReq.platform,
                    udid: lease.udid
                )
                onStatus?("Slot \(slotPaths.n): leased simulator \(lease.name) (\(lease.udid))")
            } else if !hasAnyDestination {
                let deviceName = request.simDevice ?? projectConfig.sim?.deviceName ?? config.simPool.defaultDeviceName
                let osVersion = request.simOS ?? projectConfig.sim?.osVersion
                let lease = try await pool.lease(
                    deviceName: deviceName,
                    platform: "iOS Simulator",
                    osVersion: osVersion,
                    label: "xcodebuild-slot-\(slotPaths.n)",
                    worktree: repo.worktree,
                    waitSeconds: effectiveWait
                )
                simLease = lease
                finalArgs.append(contentsOf: ["-destination", "platform=iOS Simulator,id=\(lease.udid)"])
                onStatus?("Slot \(slotPaths.n): leased simulator \(lease.name) (\(lease.udid))")
            }
        } else if request.simSlot != false,
                  rewritten.isTestAction,
                  let explicitUDID = rewritten.explicitSimulatorUDID
        {
            let pool = SimulatorPool(root: root, config: config.simPool)
            let lease = try await pool.leaseExplicit(
                udid: explicitUDID,
                label: "xcodebuild-slot-\(slotPaths.n)",
                worktree: repo.worktree,
                waitSeconds: effectiveWait
            )
            simLease = lease
            onStatus?("Slot \(slotPaths.n): locked explicit simulator \(explicitUDID)")
        } else if request.simSlot != false,
                  let simReq = rewritten.simulatorRequest
        {
            // Disambiguate named simulator destinations for non-test builds without cloning,
            // booting, or locking (prevents xcodebuild exit 70 when multiple baselines match).
            let pool = SimulatorPool(root: root, config: config.simPool)
            let explicitDestOS = (simReq.osVersion?.isEmpty == false) ? simReq.osVersion : nil
            let explicitDestName = simReq.deviceName.isEmpty ? nil : simReq.deviceName
            let deviceName = request.simDevice ?? explicitDestName ?? projectConfig.sim?.deviceName ?? config.simPool.defaultDeviceName
            let osVersion = request.simOS ?? explicitDestOS ?? (explicitDestName == nil ? projectConfig.sim?.osVersion : nil)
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
            let prebootPool = SimulatorPool(root: root, config: config.simPool)
            Task.detached(priority: .utility) {
                prebootPool.prebootIfNeeded(udid: udid)
            }
        }

        let activePermitCount = Self.activeXcodeBuildPermitCount(root: root, maxConcurrent: config.maxConcurrent)
        let (cappedArgs, cappedJobs) = Self.injectConcurrencyJobCapIfNeeded(
            into: finalArgs,
            activePermitCount: activePermitCount,
            processorCount: ProcessInfo.processInfo.activeProcessorCount
        )
        finalArgs = cappedArgs
        if let cappedJobs {
            onStatus?("Slot \(slotPaths.n): capping -jobs to \(cappedJobs) (\(activePermitCount) concurrent xcodebuild permits active)")
        }

        // 7) Run xcodebuild with OutputPathMapper, log tee, env sanitization, and stall watchdog
        let logPath = makeLogPath(in: repo.logsDir, slot: slotPaths.n, label: "xcodebuild")
        let mapper = OutputPathMapper(slotSrc: slotPaths.src, worktree: repo.worktree)
        let stallTimeout = request.stallTimeoutSeconds ?? config.stallTimeoutSeconds
        onStatus?("Slot \(slotPaths.n): running xcodebuild (log: \(logPath))")
        let bootstrapEnd = Date()

        let diagnosticAccumulator = DiagnosticParser.StreamAccumulator()
        let processOut = try await ProcessRunner.runStreaming(
            argv: ["xcodebuild"] + finalArgs,
            cwd: rewritten.cwd,
            env: env,
            mapper: mapper,
            logPath: logPath,
            stallTimeoutSeconds: stallTimeout,
            collectOutput: false,
            onMappedLine: { diagnosticAccumulator.consume(line: $0) },
            onStdout: onStdout,
            onStderr: onStderr
        )
        let commandEnd = Date()

        // 8) Write-back & product handout + UUID-cached dSYMs
        let writeBackResult = (try? WorktreeMirror.writeBack(
            slotSrc: slotPaths.src,
            worktree: repo.worktree,
            files: &state.files,
            terminatedBySignal: processOut.terminatedBySignal,
            submodules: syncResult.submodules,
            untrackedSinceNs: postSyncNs
        )) ?? WriteBackResult()
        if !writeBackResult.returned.isEmpty || !writeBackResult.deleted.isEmpty || !writeBackResult.conflicts.isEmpty {
            onStatus?(
                "Slot \(slotPaths.n): write-back returned=\(writeBackResult.returned.count) deleted=\(writeBackResult.deleted.count) conflicts=\(writeBackResult.conflicts.count)"
            )
        }
        let writeBackEnd = Date()

        let parsed = diagnosticAccumulator.finish()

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

        let manifestChanged = !writeBackResult.returned.isEmpty
            || !writeBackResult.deleted.isEmpty
            || writeBackResult.manifestMutated
        if manifestChanged {
            try? SlotState.saveManifest(state.files, to: slotPaths.manifest)
        }

        var postBuildStateChanged = !writeBackResult.returned.isEmpty || !writeBackResult.deleted.isEmpty
        if processOut.exitCode == 0 {
            let postPkg = SharedCacheManager.computePackageResolvedHash(
                in: slotPaths.src,
                containerRelPath: rewritten.containerRelativePath,
                slotCwd: rewritten.cwd
            )
            if let postHash = postPkg.hash, state.packageResolvedHash != postHash {
                state.packageResolvedHash = postHash
                postBuildStateChanged = true
            }
            if prevFlavorCompiled == nil || parsed.compiledSwiftFiles > (prevFlavorCompiled ?? -1) {
                state.flavorCompiledCounts[flavorKey] = parsed.compiledSwiftFiles
                postBuildStateChanged = true
            }
            SharedCacheManager.refreshSourcePackagesSnapshotIfNeeded(
                repo: repo,
                sourceSlot: slotPaths,
                packageResolvedHash: postPkg.hash
            )
        }
        if postBuildStateChanged {
            state.usedAtEpochMs = Int64(Date().timeIntervalSince1970 * 1000)
            try? state.saveMetadata(to: slotPaths.state)
        }
        let finalizeEnd = Date()

        var handedOutProducts: [String] = []
        if processOut.exitCode == 0 {
            if let productsDir = request.productsDir {
                let dest = resolvePath(productsDir, against: request.cwd)
                if let cloned = try? ProductHandout.cloneProducts(derivedData: slotPaths.derivedData, destination: dest) {
                    handedOutProducts.append(contentsOf: cloned)
                    ProductHandout.embedDebugSymbols(
                        productsDir: dest,
                        slotSrc: slotPaths.src,
                        worktree: repo.worktree,
                        dsymCacheDir: repo.dsymCacheDir
                    )
                }
            }
            if let ddAsked = rewritten.derivedDataAsked {
                let destProducts = URL(fileURLWithPath: ddAsked)
                    .appendingPathComponent("Build")
                    .appendingPathComponent("Products")
                    .path
                if let cloned = try? ProductHandout.cloneProducts(
                    derivedData: slotPaths.derivedData,
                    destination: destProducts
                ) {
                    handedOutProducts.append(contentsOf: cloned)
                    ProductHandout.embedDebugSymbols(
                        productsDir: destProducts,
                        slotSrc: slotPaths.src,
                        worktree: repo.worktree,
                        dsymCacheDir: repo.dsymCacheDir
                    )
                }
            }
            for mapping in rewritten.handOut {
                if FileManager.default.fileExists(atPath: mapping.from),
                   let merged = try? ProductHandout.mergeProducts(from: mapping.from, to: mapping.to)
                {
                    handedOutProducts.append(contentsOf: merged)
                    ProductHandout.embedDebugSymbols(
                        productsDir: mapping.to,
                        slotSrc: slotPaths.src,
                        worktree: repo.worktree,
                        dsymCacheDir: repo.dsymCacheDir
                    )
                }
            }
        }
        let endTime = Date()

        // 9) Populate BuildSummary
        let timings = BuildTimings(
            setupSeconds: setupEnd.timeIntervalSince(startTime),
            acquireSeconds: acquireEnd.timeIntervalSince(setupEnd),
            checkoutSeconds: checkoutElapsed,
            syncSeconds: syncElapsed,
            prepareSeconds: prepareEnd.timeIntervalSince(syncEnd),
            bootstrapSeconds: bootstrapEnd.timeIntervalSince(prepareEnd),
            commandSeconds: commandEnd.timeIntervalSince(bootstrapEnd),
            writeBackSeconds: writeBackEnd.timeIntervalSince(commandEnd),
            finalizeSeconds: finalizeEnd.timeIntervalSince(writeBackEnd),
            handoutSeconds: endTime.timeIntervalSince(finalizeEnd)
        )

        return BuildSummary(
            ok: processOut.exitCode == 0,
            exitCode: processOut.exitCode,
            slot: slotPaths.n,
            durationSeconds: endTime.timeIntervalSince(startTime),
            syncedFiles: syncResult.copied,
            compiledSwiftFiles: parsed.compiledSwiftFiles,
            simulator: simLease.map { "\($0.name) (\($0.udid))" },
            errors: parsed.errors,
            warnings: parsed.warnings,
            warningsComplete: buildMeta.warningsComplete,
            flavorSwitched: buildMeta.flavorSwitched,
            previousFlavor: buildMeta.previousFlavor,
            cacheWarnings: parsed.cacheWarnings,
            timings: timings,
            tests: parsed.tests,
            products: handedOutProducts,
            logPath: logPath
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

        let startTime = Date()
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
        Housekeeping.sweepIfDue(root: root, config: config)
        let setupEnd = Date()

        // 2) Xcode GUI Yield Gate
        let guiWatcher = XcodeGUIWatcher(root: root, config: config)
        if shouldYield {
            try await guiWatcher.waitUntilIdle(waitSeconds: effectiveWait, onWaitMessage: onStatus)
        }

        // 3) Machine-wide permit
        let cmdLabel = request.command[0]
        let beforeAttempt: (@Sendable () async throws -> Void)? = shouldYield
            ? { @Sendable () async throws -> Void in
                try await guiWatcher.waitUntilIdle(waitSeconds: effectiveWait, onWaitMessage: onStatus)
            }
            : nil
        let permit = try await PermitPool.acquire(
            root: root,
            maxConcurrent: config.maxConcurrent,
            waitSeconds: effectiveWait,
            label: cmdLabel,
            worktree: repo.worktree,
            beforeAttempt: beforeAttempt,
            onWaitMessage: onStatus
        )
        defer { permit.release() }

        // 4) Best free slot
        let (slotPaths, slotLock, initialState) = try await acquireSlot(
            repo: repo,
            head: head,
            flavor: nil,
            currentDirtyPaths: currentDirty,
            requestedSlot: request.requestedSlot,
            waitSeconds: effectiveWait,
            label: cmdLabel,
            onWaitMessage: onStatus
        )
        defer { slotLock.release() }
        let acquireEnd = Date()

        // 5) Worktree + mirror + prepare
        Housekeeping.recordRepo(repo)
        let isFreshCheckout = try GitClient.ensureDetachedWorktree(
            repoWorktree: repo.worktree,
            slotSrc: slotPaths.src,
            head: head,
            cleanUntracked: initialState.head == nil
        )
        let checkoutEnd = Date()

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
        env["XCLANE_SLOT"] = "\(slotPaths.n)"
        env["XCLANE_DERIVED_DATA"] = slotPaths.derivedData
        env["XCLANE_WORKTREE"] = repo.worktree
        let syncEnd = Date()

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
        let prepareEnd = Date()

        // 6) Run streaming command
        let logPath = makeLogPath(in: repo.logsDir, slot: slotPaths.n, label: "run")
        let mapper = OutputPathMapper(slotSrc: slotPaths.src, worktree: repo.worktree)
        let stallTimeout = request.stallTimeoutSeconds ?? config.stallTimeoutSeconds
        let bootstrapEnd = Date()

        let processOut = try await ProcessRunner.runStreaming(
            argv: request.command,
            cwd: slotCwd,
            env: env,
            mapper: mapper,
            logPath: logPath,
            stallTimeoutSeconds: stallTimeout,
            onStdout: onStdout,
            onStderr: onStderr
        )
        let commandEnd = Date()

        // 7) Write-back
        let writeBackResult = (try? WorktreeMirror.writeBack(
            slotSrc: slotPaths.src,
            worktree: repo.worktree,
            files: &state.files,
            terminatedBySignal: processOut.terminatedBySignal,
            submodules: syncResult.submodules,
            untrackedSinceNs: postSyncNs
        )) ?? WriteBackResult()
        let writeBackEnd = Date()
        if !writeBackResult.returned.isEmpty
            || !writeBackResult.deleted.isEmpty
            || writeBackResult.manifestMutated
        {
            try? SlotState.saveManifest(state.files, to: slotPaths.manifest)
            state.usedAtEpochMs = Int64(Date().timeIntervalSince1970 * 1000)
            try? state.saveMetadata(to: slotPaths.state)
        }

        let parsed = DiagnosticParser.parse(output: processOut.stdout + "\n" + processOut.stderr)
        let endTime = Date()
        let timings = BuildTimings(
            setupSeconds: setupEnd.timeIntervalSince(startTime),
            acquireSeconds: acquireEnd.timeIntervalSince(setupEnd),
            checkoutSeconds: checkoutEnd.timeIntervalSince(acquireEnd),
            syncSeconds: syncEnd.timeIntervalSince(checkoutEnd),
            prepareSeconds: prepareEnd.timeIntervalSince(syncEnd),
            bootstrapSeconds: bootstrapEnd.timeIntervalSince(prepareEnd),
            commandSeconds: commandEnd.timeIntervalSince(bootstrapEnd),
            writeBackSeconds: writeBackEnd.timeIntervalSince(commandEnd),
            finalizeSeconds: endTime.timeIntervalSince(writeBackEnd)
        )
        return BuildSummary(
            ok: processOut.exitCode == 0,
            exitCode: processOut.exitCode,
            slot: slotPaths.n,
            durationSeconds: endTime.timeIntervalSince(startTime),
            syncedFiles: syncResult.copied,
            compiledSwiftFiles: parsed.compiledSwiftFiles,
            errors: parsed.errors,
            warnings: parsed.warnings,
            cacheWarnings: parsed.cacheWarnings,
            timings: timings,
            tests: parsed.tests,
            logPath: logPath
        )
    }

    public func status(from cwd: String, sizes: Bool = false) async -> StatusReport {
        let permits = PermitPool.activeHolders(root: root, maxConcurrent: config.maxConcurrent)
        let guiWatcher = XcodeGUIWatcher(root: root, config: config)
        let guiStatus = await guiWatcher.status(sampleProcessCPU: false)

        let repo = try? GitClient.resolveRepo(from: cwd, root: root)
        let slots: [SlotInfo]
        if let repo {
            slots = (try? listSlots(for: repo, sizes: sizes)) ?? []
        } else {
            slots = []
        }

        let simPool = SimulatorPool(root: root, config: config.simPool)
        let sims = (try? simPool.list()) ?? []

        let storage: StorageBreakdown?
        if sizes {
            let slotsBytes = slots.compactMap(\.sizeBytes).reduce(0, +)
            let cacheBytes = repo.flatMap { Housekeeping.directoryPhysicalSizeBytes(at: $0.cacheDir) } ?? 0
            let compilationCacheBytes = repo.flatMap { Housekeeping.directoryPhysicalSizeBytes(at: $0.compilationCacheDir) } ?? 0
            let packageCacheBytes = repo.flatMap { Housekeeping.directoryPhysicalSizeBytes(at: $0.packageCacheDir) } ?? 0
            let logsBytes = repo.flatMap { Housekeeping.directoryPhysicalSizeBytes(at: $0.logsDir) } ?? 0
            let devicesRoot = URL(fileURLWithPath: XCLaneLayout.effectiveHome())
                .appendingPathComponent("Library/Developer/CoreSimulator/Devices")
            let simsBytes = sims.reduce(Int64(0)) { acc, sim in
                let simDir = devicesRoot.appendingPathComponent(sim.udid).path
                return acc + (Housekeeping.directoryPhysicalSizeBytes(at: simDir) ?? 0)
            }
            storage = StorageBreakdown(
                slotsPhysicalBytes: slotsBytes,
                cachePhysicalBytes: cacheBytes,
                compilationCachePhysicalBytes: compilationCacheBytes,
                packageCachePhysicalBytes: packageCacheBytes,
                logsPhysicalBytes: logsBytes,
                simulatorsPhysicalBytes: simsBytes
            )
        } else {
            storage = nil
        }

        return StatusReport(
            root: root,
            maxConcurrent: config.maxConcurrent,
            configuredSlots: config.slots,
            activePermits: permits,
            gui: guiStatus,
            repoWorktree: repo?.worktree,
            slots: slots,
            simulators: sims,
            storage: storage
        )
    }

    public func listSlots(from cwd: String, sizes: Bool = false) throws(XCLaneError) -> [SlotInfo] {
        let repo = try GitClient.resolveRepo(from: cwd, root: root)
        return try listSlots(for: repo, sizes: sizes)
    }

    public func listSlots(for repo: RepoIdentity, sizes: Bool = false) throws(XCLaneError) -> [SlotInfo] {
        var numbers = Set(1...max(1, config.slots))
        numbers.formUnion(Housekeeping.existingSlotNumbers(in: repo))

        return numbers.sorted().map { n in
            let paths = repo.slotPaths(n)
            let state = SlotState.loadMetadata(from: paths.state)
            let busy = KernelLock.isHeld(lockPath: paths.lock)
            let holder = busy ? KernelLock.holder(lockPath: paths.lock, ownerPath: paths.owner) : nil
            let sizeBytes: Int64? = sizes ? Housekeeping.directoryPhysicalSizeBytes(at: paths.dir) : nil

            return SlotInfo(
                slot: n,
                busy: busy,
                holder: holder,
                source: state.source,
                head: state.head,
                usedAtEpochMs: state.usedAtEpochMs,
                buildFlavor: state.buildFlavor,
                dirtyCount: state.dirtyPaths.count,
                sizeBytes: sizeBytes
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
                "Removing build slots deletes DerivedData caches; pass `--yes` (or `confirm: true`) to proceed.",
                next: [NextAction(command: "xclane slots remove \(all ? "--all" : "\(slotNumber ?? 1)") --yes", why: "confirm slot removal")]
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
            throw XCLaneError(.usageError, "Specify a slot number or --all")
        }
        let existed = try Housekeeping.removeSlotAtomically(repo: repo, slotNumber: slotNumber)
        if !existed {
            throw XCLaneError(.slotNotFound, "Slot \(slotNumber) does not exist for this repository")
        }
        return [slotNumber]
    }

    public func doctor(
        from cwd: String,
        checkEnv: Bool = false,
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
            checks.append(DoctorCheck(name: "xcodebuild", ok: false, detail: "xcodebuild not found on PATH"))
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
        } else {
            checks.append(DoctorCheck(name: "git_repo", ok: true, detail: "Not currently inside a git repo (\(cwd))"))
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

        let allOK = checks.allSatisfy(\.ok)
        return DoctorReport(
            ok: allOK,
            configPath: configPath,
            root: root,
            checks: checks,
            envDiff: envDiff
        )
    }

    // MARK: - Internal Helpers

    static func evaluateBuildMetadata(
        isWarmSlot: Bool,
        actionClass: String,
        previousFlavor: BuildFlavor?,
        currentFlavor: BuildFlavor,
        previousFlavorCompiledCount: Int?,
        compiledSwiftFiles: Int
    ) -> (warningsComplete: Bool, flavorSwitched: Bool, previousFlavor: BuildFlavor?) {
        let flavorSwitched = (previousFlavor != nil && previousFlavor != currentFlavor)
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
            || args.contains(where: { $0.hasPrefix("IDEBuildOperationMaxNumberOfConcurrentCompileTasks=") })
        {
            return (args, nil)
        }
        let jobs = max(2, processorCount / activePermitCount)
        return (args + ["-jobs", "\(jobs)"], jobs)
    }

    // MARK: - Private Helpers

    private func acquireSlot(
        repo: RepoIdentity,
        head: String,
        flavor: BuildFlavor?,
        currentDirtyPaths: Set<String>,
        requestedSlot: Int?,
        waitSeconds: Int,
        label: String,
        onWaitMessage: (@Sendable (String) -> Void)?
    ) async throws -> (SlotPaths, HeldLock, SlotState) {
        let deadline = Date().addingTimeInterval(TimeInterval(max(waitSeconds, 0)))
        var attempt = 0
        var lastMessageAt: Date?

        while true {
            let orderedSlots: [Int]
            if let requestedSlot {
                orderedSlots = [requestedSlot]
            } else {
                let candidates = (1...max(1, config.slots)).map { n -> SlotCandidate in
                    let paths = repo.slotPaths(n)
                    return SlotCandidate(slotNumber: n, state: SlotState.loadMetadata(from: paths.state))
                }
                orderedSlots = SlotSelector.orderSlots(
                    candidates: candidates,
                    worktree: repo.worktree,
                    head: head,
                    flavor: flavor,
                    currentDirtyPaths: currentDirtyPaths,
                    diffFilesBetween: { fromHead, toHead in
                        (try? GitClient.diffNames(in: repo.worktree, from: fromHead, to: toHead)) ?? []
                    }
                )
            }

            for n in orderedSlots {
                let paths = repo.slotPaths(n)
                if let held = KernelLock.tryAcquire(
                    lockPath: paths.lock,
                    ownerPath: paths.owner,
                    label: label,
                    worktree: repo.worktree
                ) {
                    let state = SlotState.loadWithManifest(statePath: paths.state, manifestPath: paths.manifest)
                    return (paths, held, state)
                }
            }

            let now = Date()
            if waitSeconds <= 0 || now >= deadline {
                throw XCLaneError(
                    .slotsBusy,
                    requestedSlot != nil
                        ? "Requested slot \(requestedSlot!) is busy"
                        : "All \(config.slots) build slot(s) for this repo are busy",
                    hint: "Wait for an active build to finish or increase `slots` in config.json.",
                    next: [NextAction(command: "xclane slots list", why: "inspect active slot holders")]
                )
            }

            if lastMessageAt == nil || now.timeIntervalSince(lastMessageAt!) >= 5.0 {
                onWaitMessage?("Waiting for a free build slot...")
                lastMessageAt = now
            }

            let backoffMs: Int
            switch attempt {
            case 0..<3: backoffMs = 100
            case 3..<7: backoffMs = 250
            default: backoffMs = 500
            }
            attempt += 1

            let remainingMs = max(1, Int(deadline.timeIntervalSince(Date()) * 1000))
            try await Task.sleep(for: .milliseconds(min(backoffMs, remainingMs)))
        }
    }

    private func makeLogPath(in logsDir: String, slot: Int, label: String) -> String {
        try? FileManager.default.createDirectory(atPath: logsDir, withIntermediateDirectories: true)
        let ts = Int64(Date().timeIntervalSince1970 * 1000)
        return URL(fileURLWithPath: logsDir)
            .appendingPathComponent("\(ts)-slot\(slot)-\(label).log")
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
}
