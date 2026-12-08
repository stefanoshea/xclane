import Darwin
import Foundation

public struct SimulatorLease: Sendable {
    public let udid: String
    public let name: String
    public let runtimeIdentifier: String
    public let isBooted: Bool
    public let lock: HeldLock

    public init(
        udid: String,
        name: String,
        runtimeIdentifier: String,
        isBooted: Bool = false,
        lock: HeldLock
    ) {
        self.udid = udid
        self.name = name
        self.runtimeIdentifier = runtimeIdentifier
        self.isBooted = isBooted
        self.lock = lock
    }

    public func release() {
        lock.release()
    }
}

public struct ManagedSimulatorInfo: Codable, Sendable, Equatable {
    public let udid: String
    public let name: String
    public let baselineName: String
    public let runtimeIdentifier: String
    public let lastUsedEpochMs: Int64
    public let busy: Bool
    public let holder: LockOwner?

    public init(
        udid: String,
        name: String,
        baselineName: String,
        runtimeIdentifier: String,
        lastUsedEpochMs: Int64,
        busy: Bool,
        holder: LockOwner?
    ) {
        self.udid = udid
        self.name = name
        self.baselineName = baselineName
        self.runtimeIdentifier = runtimeIdentifier
        self.lastUsedEpochMs = lastUsedEpochMs
        self.busy = busy
        self.holder = holder
    }
}

public struct SimulatorPool: Sendable {
    private struct RegistryEntry: Codable, Sendable, Equatable {
        var udid: String
        var name: String
        var baselineName: String
        var runtimeIdentifier: String
        var lastUsedEpochMs: Int64
    }

    private struct Registry: Codable, Sendable, Equatable {
        var simulators: [RegistryEntry]
    }

    public let root: String
    public let config: SimPoolConfig
    public let simctl: any SimctlRunning

    public init(
        root: String,
        config: SimPoolConfig = SimPoolConfig(),
        simctl: any SimctlRunning = LiveSimctlClient()
    ) {
        self.root = root
        self.config = config
        self.simctl = simctl
    }

    public var simulatorsDir: String {
        XCLaneLayout.simulatorsDir(root: root)
    }

    public var registryPath: String {
        URL(fileURLWithPath: simulatorsDir).appendingPathComponent("registry.json").path
    }

    public func lockPath(for udid: String) -> String {
        URL(fileURLWithPath: simulatorsDir).appendingPathComponent("sim-\(udid).lock").path
    }

    public func ownerPath(for udid: String) -> String {
        URL(fileURLWithPath: simulatorsDir).appendingPathComponent("sim-\(udid).owner.json").path
    }

    public func lease(
        deviceName: String? = nil,
        platform: String = "iOS Simulator",
        osVersion: String? = nil,
        label: String = "xclane",
        worktree: String? = nil,
        waitSeconds: Int = 60,
        nowEpochMs: @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }
    ) async throws(XCLaneError) -> SimulatorLease {
        let baseline = try resolveBaselineDevice(
            deviceName: deviceName,
            platform: platform,
            osVersion: osVersion
        )

        let deadlineMs = nowEpochMs() + Int64(max(waitSeconds, 0)) * 1000
        let lockDeadlineMs = max(deadlineMs, nowEpochMs() + 30_000)
        let backoffScheduleNs: [UInt64] = [100_000_000, 250_000_000, 500_000_000]
        var attempt = 0

        while true {
            if let acquired = try await tryAcquireOrClone(
                baseline: baseline,
                label: label,
                worktree: worktree,
                nowMs: nowEpochMs(),
                lockDeadlineMs: lockDeadlineMs,
                nowEpochMs: nowEpochMs
            ) {
                return acquired
            }

            let now = nowEpochMs()
            if now >= deadlineMs || waitSeconds <= 0 {
                throw XCLaneError(
                    .simulatorUnavailable,
                    "All \(config.maxClones) simulator clone(s) for \(baseline.name) (\(baseline.runtimeIdentifier)) are busy",
                    hint: "Wait for an active test run to finish, increase simPool.maxClones, or run `xclane sim list`.",
                    details: [
                        "deviceName": baseline.name,
                        "runtimeIdentifier": baseline.runtimeIdentifier,
                        "maxClones": "\(config.maxClones)",
                    ],
                    next: [NextAction(command: "xclane sim list", why: "inspect leased simulator clones")]
                )
            }

            let sleepNs = backoffScheduleNs[min(attempt, backoffScheduleNs.count - 1)]
            attempt += 1
            try? await Task.sleep(nanoseconds: sleepNs)
            if Task.isCancelled {
                throw XCLaneError(
                    .simulatorUnavailable,
                    "Cancelled while waiting for simulator \(baseline.name)",
                    retryable: false
                )
            }
        }
    }

    public func leaseMultiple(
        count: Int,
        deviceName: String? = nil,
        osVersion: String? = nil,
        platform: String = "iOS Simulator",
        label: String = "xcodebuild-shard",
        worktree: String? = nil,
        waitSeconds: Int = 3600,
        nowEpochMs: @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }
    ) async throws(XCLaneError) -> [SimulatorLease] {
        let targetCount = max(1, min(count, config.maxClones))
        let firstLease = try await lease(
            deviceName: deviceName,
            platform: platform,
            osVersion: osVersion,
            label: label,
            worktree: worktree,
            waitSeconds: waitSeconds,
            nowEpochMs: nowEpochMs
        )
        guard targetCount > 1 else {
            return [firstLease]
        }

        var leases: [SimulatorLease] = [firstLease]
        do {
            let baseline = try resolveBaselineDevice(
                deviceName: deviceName,
                platform: platform,
                osVersion: osVersion
            )
            for _ in 1..<targetCount {
                let nowMs = nowEpochMs()
                let extra = try await tryAcquireOrClone(
                    baseline: baseline,
                    label: label,
                    worktree: worktree,
                    nowMs: nowMs,
                    lockDeadlineMs: nowMs + 30_000,
                    nowEpochMs: nowEpochMs
                )
                guard let extra else {
                    break
                }
                leases.append(extra)
            }
            return leases
        } catch {
            for lease in leases {
                lease.release()
            }
            throw error
        }
    }

    public static func validateUDID(_ udid: String) throws(XCLaneError) {
        guard !udid.isEmpty,
              udid.count <= 64,
              udid.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") })
        else {
            throw XCLaneError(
                .usageError,
                "Invalid simulator UDID '\(udid)' (allowed: 1-64 ASCII letters, digits, '-')",
                details: ["udid": udid]
            )
        }
    }

    public func leaseExplicit(
        udid: String,
        label: String = "xclane",
        worktree: String? = nil,
        waitSeconds: Int = 60,
        nowEpochMs: @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }
    ) async throws(XCLaneError) -> SimulatorLease {
        try Self.validateUDID(udid)
        let fm = FileManager.default
        if !fm.fileExists(atPath: simulatorsDir) {
            do {
                try fm.createDirectory(atPath: simulatorsDir, withIntermediateDirectories: true)
            } catch {
                throw XCLaneError(
                    .internalError,
                    "Could not create simulators directory: \(error.localizedDescription)",
                    details: ["path": simulatorsDir]
                )
            }
        }

        let deadlineMs = nowEpochMs() + Int64(max(waitSeconds, 0)) * 1000
        let backoffScheduleNs: [UInt64] = [100_000_000, 250_000_000, 500_000_000]
        var attempt = 0

        while true {
            if let held = KernelLock.tryAcquire(
                lockPath: lockPath(for: udid),
                ownerPath: ownerPath(for: udid),
                label: label,
                worktree: worktree,
                nowEpochMs: nowEpochMs()
            ) {
                return SimulatorLease(
                    udid: udid,
                    name: udid,
                    runtimeIdentifier: "",
                    lock: held
                )
            }

            let now = nowEpochMs()
            if now >= deadlineMs || waitSeconds <= 0 {
                throw XCLaneError(
                    .simulatorUnavailable,
                    "Explicit simulator destination \(udid) is currently in use by another build",
                    hint: "Wait for the active test run to finish or run `xclane status`.",
                    details: ["udid": udid],
                    next: [NextAction(command: "xclane status", why: "inspect active simulator locks")]
                )
            }

            let sleepNs = backoffScheduleNs[min(attempt, backoffScheduleNs.count - 1)]
            attempt += 1
            try? await Task.sleep(nanoseconds: sleepNs)
            if Task.isCancelled {
                throw XCLaneError(
                    .simulatorUnavailable,
                    "Cancelled while waiting for explicit simulator \(udid)",
                    retryable: false
                )
            }
        }
    }

    public func prebootIfNeeded(udid: String) {
        try? simctl.boot(udid: udid)
    }

    public func prebootAll(_ leases: [SimulatorLease]) {
        for lease in leases where !lease.isBooted {
            let udid = lease.udid
            let pool = self
            DispatchQueue.global(qos: .utility).async {
                pool.prebootIfNeeded(udid: udid)
            }
        }
    }

    public func list() throws(XCLaneError) -> [ManagedSimulatorInfo] {
        let registry = loadRegistry()
        guard !registry.simulators.isEmpty else {
            return []
        }
        let liveUDIDs = (try? Set(simctl.listDevices().map(\.udid)))

        return registry.simulators
            .filter { entry in
                guard let liveUDIDs else { return true }
                return liveUDIDs.contains(entry.udid)
            }
            .map { entry in
                let lp = lockPath(for: entry.udid)
                let op = ownerPath(for: entry.udid)
                let busy = KernelLock.isHeld(lockPath: lp)
                let holder = busy ? KernelLock.holder(lockPath: lp, ownerPath: op) : nil
                return ManagedSimulatorInfo(
                    udid: entry.udid,
                    name: entry.name,
                    baselineName: entry.baselineName,
                    runtimeIdentifier: entry.runtimeIdentifier,
                    lastUsedEpochMs: entry.lastUsedEpochMs,
                    busy: busy,
                    holder: holder
                )
            }
    }

    @discardableResult
    public func prune(
        idleDays: Int? = nil,
        nowEpochMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) throws(XCLaneError) -> [String] {
        try pruneWithLockMetrics(idleDays: idleDays, nowEpochMs: nowEpochMs).removedSimulators
    }

    @discardableResult
    public func pruneWithLockMetrics(
        idleDays: Int? = nil,
        nowEpochMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) throws(XCLaneError) -> (removedSimulators: [String], prunedOrphanLocks: Int) {
        let days = idleDays ?? config.idleDays
        let cutoffMs = nowEpochMs - Int64(max(days, 0)) * 86_400_000

        return try withRegistryLock { () throws(XCLaneError) -> (removedSimulators: [String], prunedOrphanLocks: Int) in
            var registry = loadRegistry()
            if registry.simulators.isEmpty {
                let orphanLocks = pruneOrphanLocksLocked(registeredUDIDs: [])
                return ([], orphanLocks)
            }
            let liveUDIDs = try? Set(simctl.listDevices().map(\.udid))
            var removed: [String] = []
            var kept: [RegistryEntry] = []

            for entry in registry.simulators {
                let lp = lockPath(for: entry.udid)
                let op = ownerPath(for: entry.udid)
                if let liveUDIDs, !liveUDIDs.contains(entry.udid) {
                    if !KernelLock.isHeld(lockPath: lp) {
                        try? FileManager.default.removeItem(atPath: op)
                        try? FileManager.default.removeItem(atPath: lp)
                    }
                    removed.append(entry.udid)
                    continue
                }

                let isIdleEnough = days == 0 || entry.lastUsedEpochMs < cutoffMs
                guard isIdleEnough else {
                    kept.append(entry)
                    continue
                }

                guard let held = KernelLock.tryAcquire(
                    lockPath: lp,
                    ownerPath: op,
                    label: "xclane-sim-prune"
                ) else {
                    // Currently in use — keep it
                    kept.append(entry)
                    continue
                }

                var didDelete = false
                do {
                    try? simctl.shutdown(udid: entry.udid)
                    try simctl.delete(udid: entry.udid)
                    didDelete = true
                } catch {
                    didDelete = false
                }
                held.release()

                if didDelete {
                    if !KernelLock.isHeld(lockPath: lp) {
                        try? FileManager.default.removeItem(atPath: op)
                        try? FileManager.default.removeItem(atPath: lp)
                    }
                    removed.append(entry.udid)
                } else {
                    // If delete failed, keep entry so it isn't orphaned in registry
                    kept.append(entry)
                }
            }

            registry.simulators = kept
            saveRegistry(registry)
            let orphanLocks = pruneOrphanLocksLocked(registeredUDIDs: Set(kept.map(\.udid)))
            return (removed, orphanLocks)
        }
    }

    /// Removes `sim-<UDID>.lock` and `sim-<UDID>.owner.json` files whose UDID is not in
    /// `registry.json` and is not currently locked by a live process.
    @discardableResult
    public func pruneOrphanLocks() -> Int {
        let fm = FileManager.default
        guard fm.fileExists(atPath: simulatorsDir) else {
            return 0
        }
        return (try? withRegistryLock { () throws(XCLaneError) -> Int in
            let registry = loadRegistry()
            let registered = Set(registry.simulators.map(\.udid))
            return pruneOrphanLocksLocked(registeredUDIDs: registered)
        }) ?? 0
    }

    private func pruneOrphanLocksLocked(registeredUDIDs: Set<String>) -> Int {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(atPath: simulatorsDir) else {
            return 0
        }
        var orphanUDIDs = Set<String>()
        for name in entries where name.hasPrefix("sim-") {
            if name.hasSuffix(".lock") {
                let udid = String(name.dropFirst(4).dropLast(5))
                if !udid.isEmpty && !registeredUDIDs.contains(udid) {
                    orphanUDIDs.insert(udid)
                }
            } else if name.hasSuffix(".owner.json") {
                let udid = String(name.dropFirst(4).dropLast(11))
                if !udid.isEmpty && !registeredUDIDs.contains(udid) {
                    orphanUDIDs.insert(udid)
                }
            }
        }
        var removedCount = 0
        for udid in orphanUDIDs.sorted() {
            let lp = lockPath(for: udid)
            let op = ownerPath(for: udid)
            guard !KernelLock.isHeld(lockPath: lp) else {
                continue
            }
            var deletedForUDID = false
            for path in [lp, op] where fm.fileExists(atPath: path) {
                if (try? fm.removeItem(atPath: path)) != nil {
                    deletedForUDID = true
                }
            }
            if deletedForUDID {
                removedCount += 1
            }
        }
        return removedCount
    }

    // MARK: - Private

    private func tryAcquireOrClone(
        baseline: SimctlDevice,
        label: String,
        worktree: String?,
        nowMs: Int64,
        lockDeadlineMs: Int64,
        nowEpochMs: @Sendable () -> Int64
    ) async throws(XCLaneError) -> SimulatorLease? {
        let acquired: (lease: SimulatorLease, pendingSlim: (udid: String, name: String)?)? = try await withRegistryLockAsync(
            deadlineMs: lockDeadlineMs,
            nowEpochMs: nowEpochMs
        ) { () throws(XCLaneError) -> (SimulatorLease, (String, String)?)? in
            let liveDevices = try simctl.listDevices()
            let stateByUDID = Dictionary(
                liveDevices.map { ($0.udid, $0.state) },
                uniquingKeysWith: { first, _ in first }
            )
            let liveUDIDs = Set(stateByUDID.keys)

            var registry = loadRegistry()
            // Reconcile out clones that were deleted externally
            registry.simulators.removeAll { !liveUDIDs.contains($0.udid) }

            func isBooted(_ udid: String) -> Bool {
                stateByUDID[udid]?.localizedCaseInsensitiveCompare("Booted") == .orderedSame
            }

            let matching = registry.simulators
                .filter {
                    $0.baselineName == baseline.name
                        && $0.runtimeIdentifier == baseline.runtimeIdentifier
                }
                .sorted { lhs, rhs in
                    let lBooted = isBooted(lhs.udid)
                    let rBooted = isBooted(rhs.udid)
                    if lBooted != rBooted {
                        return lBooted
                    }
                    return lhs.lastUsedEpochMs > rhs.lastUsedEpochMs // MRU first
                }

            for entry in matching {
                if let held = KernelLock.tryAcquire(
                    lockPath: lockPath(for: entry.udid),
                    ownerPath: ownerPath(for: entry.udid),
                    label: label,
                    worktree: worktree,
                    nowEpochMs: nowMs
                ) {
                    if let idx = registry.simulators.firstIndex(where: { $0.udid == entry.udid }) {
                        registry.simulators[idx].lastUsedEpochMs = nowMs
                    }
                    saveRegistry(registry)
                    return (
                        SimulatorLease(
                            udid: entry.udid,
                            name: entry.name,
                            runtimeIdentifier: entry.runtimeIdentifier,
                            isBooted: isBooted(entry.udid),
                            lock: held
                        ),
                        nil
                    )
                }
            }

            // None free — clone if under cap
            if matching.count < config.maxClones {
                let existingNames = Set(matching.map(\.name))
                var index = 1
                while existingNames.contains("xclane-\(baseline.name)-\(index)") {
                    index += 1
                }
                let cloneName = "xclane-\(baseline.name)-\(index)"
                let newUDID = try provisionManagedSimulator(from: baseline, name: cloneName)

                guard let held = KernelLock.tryAcquire(
                    lockPath: lockPath(for: newUDID),
                    ownerPath: ownerPath(for: newUDID),
                    label: label,
                    worktree: worktree,
                    nowEpochMs: nowMs
                ) else {
                    throw XCLaneError(
                        .simulatorUnavailable,
                        "Failed to lock newly cloned simulator \(cloneName) (\(newUDID))"
                    )
                }

                let newEntry = RegistryEntry(
                    udid: newUDID,
                    name: cloneName,
                    baselineName: baseline.name,
                    runtimeIdentifier: baseline.runtimeIdentifier,
                    lastUsedEpochMs: nowMs
                )
                registry.simulators.append(newEntry)
                saveRegistry(registry)

                let lease = SimulatorLease(
                    udid: newUDID,
                    name: cloneName,
                    runtimeIdentifier: baseline.runtimeIdentifier,
                    isBooted: false,
                    lock: held
                )
                return (lease, config.slimClones ? (newUDID, cloneName) : nil)
            }

            saveRegistry(registry)
            return nil
        }

        if let slimTarget = acquired?.pendingSlim {
            let client = simctl
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                DispatchQueue.global(qos: .userInitiated).async {
                    _ = try? SimulatorSlimmer.slim(udid: slimTarget.udid, name: slimTarget.name, simctl: client)
                    cont.resume()
                }
            }
        }
        return acquired?.lease
    }

    private func provisionManagedSimulator(
        from baseline: SimctlDevice,
        name: String
    ) throws(XCLaneError) -> String {
        let isShutdown = baseline.state.localizedCaseInsensitiveCompare("Shutdown") == .orderedSame
        let deviceTypeID = (baseline.deviceTypeIdentifier?.isEmpty == false) ? baseline.deviceTypeIdentifier : nil

        let newUDID: String
        if isShutdown {
            do {
                newUDID = try simctl.clone(udid: baseline.udid, newName: name)
            } catch {
                if let deviceTypeID {
                    newUDID = try simctl.create(
                        name: name,
                        deviceTypeIdentifier: deviceTypeID,
                        runtimeIdentifier: baseline.runtimeIdentifier
                    )
                } else {
                    throw error
                }
            }
        } else if let deviceTypeID {
            newUDID = try simctl.create(
                name: name,
                deviceTypeIdentifier: deviceTypeID,
                runtimeIdentifier: baseline.runtimeIdentifier
            )
        } else {
            newUDID = try simctl.clone(udid: baseline.udid, newName: name)
        }

        return newUDID
    }

    public func slimManagedSimulators(
        udid targetUDID: String? = nil,
        label: String = "xclane-slim"
    ) throws(XCLaneError) -> [SimulatorSlimResult] {
        let entries: [RegistryEntry] = try withRegistryLock { () throws(XCLaneError) -> [RegistryEntry] in
            let registry = loadRegistry()
            if let targetUDID {
                guard let match = registry.simulators.first(where: { $0.udid == targetUDID }) else {
                    throw XCLaneError(
                        .simulatorUnavailable,
                        "Simulator \(targetUDID) is not an xclane-managed clone; refusing to modify unmanaged simulators.",
                        hint: "Run `xclane sim list` to inspect managed clones."
                    )
                }
                return [match]
            }
            return registry.simulators.sorted { $0.name < $1.name }
        }

        var results: [SimulatorSlimResult] = []
        for entry in entries {
            guard let held = KernelLock.tryAcquire(
                lockPath: lockPath(for: entry.udid),
                ownerPath: ownerPath(for: entry.udid),
                label: label
            ) else {
                if targetUDID != nil {
                    throw XCLaneError(
                        .simulatorUnavailable,
                        "Managed simulator \(entry.name) (\(entry.udid)) is currently busy",
                        retryable: true
                    )
                }
                continue
            }
            defer { held.release() }

            let res = try SimulatorSlimmer.slim(udid: entry.udid, name: entry.name, simctl: simctl)
            results.append(res)
        }
        return results
    }

    func resolveBaselineDevice(
        deviceName: String?,
        platform: String,
        osVersion: String?
    ) throws(XCLaneError) -> SimctlDevice {
        let devices = try simctl.listDevices().filter(\.isAvailable)
        let runtimes = try simctl.listRuntimes().filter(\.isAvailable)

        let targetPlatformPrefix = platformKeyword(from: platform)
        let matchingRuntimes = runtimes
            .filter { rt in
                let matchesPlatform: Bool
                if let rtPlatform = rt.platform {
                    matchesPlatform = rtPlatform.localizedCaseInsensitiveCompare(targetPlatformPrefix) == .orderedSame
                } else {
                    matchesPlatform = rt.identifier.localizedCaseInsensitiveContains(targetPlatformPrefix)
                        || rt.name.localizedCaseInsensitiveContains(targetPlatformPrefix)
                }
                guard matchesPlatform else { return false }
                if let osVersion, !osVersion.isEmpty {
                    return rt.version == osVersion || rt.version.hasPrefix(osVersion + ".")
                }
                return true
            }
            .sorted { compareVersions($0.version, $1.version) == .orderedDescending }

        let runtimeOrder = Dictionary(
            matchingRuntimes.enumerated().map { ($0.element.identifier, $0.offset) },
            uniquingKeysWith: { first, _ in first }
        )
        let runtimeVersionByID = Dictionary(
            matchingRuntimes.map { ($0.identifier, $0.version) },
            uniquingKeysWith: { first, _ in first }
        )

        let normalizedRequested = deviceName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let requestedName = (normalizedRequested?.isEmpty == false) ? normalizedRequested : nil

        let candidates = devices.filter { dev in
            guard !dev.name.hasPrefix("xclane-") else { return false }
            let matchesName: Bool
            if let requestedName {
                matchesName = dev.name.localizedCaseInsensitiveCompare(requestedName) == .orderedSame
            } else {
                matchesName = true
            }
            return matchesName
                && (matchingRuntimes.isEmpty
                    ? dev.runtimeIdentifier.localizedCaseInsensitiveContains(targetPlatformPrefix)
                    : runtimeOrder[dev.runtimeIdentifier] != nil)
        }

        func defaultDeviceTier(_ name: String) -> Int {
            let lower = name.lowercased()
            if lower.contains("iphone") && lower.contains("pro") {
                return 0
            }
            if lower.contains("iphone") {
                return 1
            }
            return 2
        }

        let sorted = candidates.sorted { lhs, rhs in
            if let lVer = runtimeVersionByID[lhs.runtimeIdentifier],
               let rVer = runtimeVersionByID[rhs.runtimeIdentifier]
            {
                let cmp = compareVersions(lVer, rVer)
                if cmp != .orderedSame {
                    return cmp == .orderedDescending
                }
            } else {
                let lRank = runtimeOrder[lhs.runtimeIdentifier] ?? Int.max
                let rRank = runtimeOrder[rhs.runtimeIdentifier] ?? Int.max
                if lRank != rRank { return lRank < rRank }
            }
            if requestedName == nil {
                let lTier = defaultDeviceTier(lhs.name)
                let rTier = defaultDeviceTier(rhs.name)
                if lTier != rTier { return lTier < rTier }
            }
            let lShutdown = lhs.state.localizedCaseInsensitiveCompare("Shutdown") == .orderedSame
            let rShutdown = rhs.state.localizedCaseInsensitiveCompare("Shutdown") == .orderedSame
            if lShutdown != rShutdown { return lShutdown }
            let lRank = runtimeOrder[lhs.runtimeIdentifier] ?? Int.max
            let rRank = runtimeOrder[rhs.runtimeIdentifier] ?? Int.max
            if lRank != rRank { return lRank < rRank }
            if lhs.runtimeIdentifier != rhs.runtimeIdentifier {
                return lhs.runtimeIdentifier > rhs.runtimeIdentifier
            }
            return lhs.udid < rhs.udid
        }

        guard let best = sorted.first else {
            let label = requestedName.map { "named '\($0)' " } ?? ""
            throw XCLaneError(
                .simulatorUnavailable,
                "No available baseline simulator \(label)for \(platform)"
                    + (osVersion.map { " (OS \($0))" } ?? ""),
                hint: "Run `xcrun simctl list devices available` to check installed simulators.",
                details: [
                    "deviceName": requestedName ?? "",
                    "platform": platform,
                ]
            )
        }
        return best
    }

    private func platformKeyword(from platform: String) -> String {
        let trimmed = platform
            .replacingOccurrences(of: "Simulator", with: "", options: .caseInsensitive)
            .trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? "iOS" : trimmed
    }

    private func compareVersions(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let lParts = lhs.split(separator: ".").map { Int($0) ?? 0 }
        let rParts = rhs.split(separator: ".").map { Int($0) ?? 0 }
        let count = max(lParts.count, rParts.count)
        for i in 0..<count {
            let l = i < lParts.count ? lParts[i] : 0
            let r = i < rParts.count ? rParts[i] : 0
            if l < r { return .orderedAscending }
            if l > r { return .orderedDescending }
        }
        return .orderedSame
    }

    private func withRegistryLock<T>(
        waitSeconds: Int = 30,
        _ body: () throws(XCLaneError) -> T
    ) throws(XCLaneError) -> T {
        let regLockPath = URL(fileURLWithPath: simulatorsDir).appendingPathComponent("registry.lock").path
        let regOwnerPath = URL(fileURLWithPath: simulatorsDir).appendingPathComponent("registry.owner.json").path
        let deadline = Date().addingTimeInterval(TimeInterval(max(waitSeconds, 1)))

        var held: HeldLock?
        while true {
            if let lock = KernelLock.tryAcquire(
                lockPath: regLockPath,
                ownerPath: regOwnerPath,
                label: "xclane-sim-registry"
            ) {
                held = lock
                break
            }
            if Date() >= deadline {
                break
            }
            usleep(25_000) // 25ms
        }

        guard let lock = held else {
            throw XCLaneError(
                .simulatorUnavailable,
                "Timed out waiting for simulator registry lock",
                retryable: true
            )
        }
        defer { lock.release() }
        return try body()
    }

    private func withRegistryLockAsync<T>(
        deadlineMs: Int64,
        nowEpochMs: @Sendable () -> Int64,
        _ body: () throws(XCLaneError) -> T
    ) async throws(XCLaneError) -> T {
        let regLockPath = URL(fileURLWithPath: simulatorsDir).appendingPathComponent("registry.lock").path
        let regOwnerPath = URL(fileURLWithPath: simulatorsDir).appendingPathComponent("registry.owner.json").path

        var held: HeldLock?
        while true {
            if let lock = KernelLock.tryAcquire(
                lockPath: regLockPath,
                ownerPath: regOwnerPath,
                label: "xclane-sim-registry"
            ) {
                held = lock
                break
            }
            if nowEpochMs() >= deadlineMs {
                break
            }
            try? await Task.sleep(nanoseconds: 50_000_000)
            if Task.isCancelled {
                throw XCLaneError(
                    .simulatorUnavailable,
                    "Cancelled while waiting for simulator registry lock",
                    retryable: false
                )
            }
        }

        guard let lock = held else {
            throw XCLaneError(
                .simulatorUnavailable,
                "Timed out waiting for simulator registry lock",
                retryable: true
            )
        }
        defer { lock.release() }
        return try body()
    }

    private func loadRegistry() -> Registry {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: registryPath)),
              let decoded = try? JSONDecoder().decode(Registry.self, from: data)
        else {
            return Registry(simulators: [])
        }
        return decoded
    }

    private func saveRegistry(_ registry: Registry) {
        let dirURL = URL(fileURLWithPath: simulatorsDir)
        try? FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(registry) else { return }
        let tmpURL = dirURL.appendingPathComponent("registry.json.tmp.\(getpid())")
        do {
            try data.write(to: tmpURL, options: .atomic)
            _ = Darwin.rename(tmpURL.path, registryPath)
        } catch {
            try? FileManager.default.removeItem(at: tmpURL)
        }
    }
}
