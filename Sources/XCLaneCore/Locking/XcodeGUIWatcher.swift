import Darwin
import Foundation

public struct ProcessSnapshot: Sendable, Equatable {
    public let pid: Int32
    public let ppid: Int32
    public let name: String
    public let path: String
    public let totalCPUTimeNs: UInt64

    public init(
        pid: Int32,
        ppid: Int32,
        name: String,
        path: String = "",
        totalCPUTimeNs: UInt64 = 0
    ) {
        self.pid = pid
        self.ppid = ppid
        self.name = name
        self.path = path
        self.totalCPUTimeNs = totalCPUTimeNs
    }
}

public protocol ProcessInspecting: Sendable {
    func listProcesses() -> [ProcessSnapshot]
    func isProcessAlive(_ pid: Int32) -> Bool
}

public extension ProcessInspecting {
    func descendantPIDs(of rootPID: Int32, in snapshots: [ProcessSnapshot]? = nil) -> Set<Int32> {
        let procs = snapshots ?? listProcesses()
        var childrenByParent: [Int32: [Int32]] = [:]
        for proc in procs {
            childrenByParent[proc.ppid, default: []].append(proc.pid)
        }
        var result: Set<Int32> = [rootPID]
        var queue: [Int32] = [rootPID]
        while let current = queue.popLast() {
            if let children = childrenByParent[current] {
                for child in children where result.insert(child).inserted {
                    queue.append(child)
                }
            }
        }
        return result
    }
}

public struct DarwinProcessInspector: ProcessInspecting, Sendable {
    public init() {}

    public func isProcessAlive(_ pid: Int32) -> Bool {
        guard pid > 0 else { return false }
        if Darwin.kill(pid, 0) == 0 {
            return true
        }
        return errno == EPERM
    }

    public func listProcesses() -> [ProcessSnapshot] {
        let estimatedCount = proc_listallpids(nil, 0)
        guard estimatedCount > 0 else { return [] }

        let capacity = Int(estimatedCount) + 64
        var pids = [pid_t](repeating: 0, count: capacity)
        let bufferSize = Int32(capacity * MemoryLayout<pid_t>.stride)
        let actualCount = pids.withUnsafeMutableBytes { rawBuf -> Int32 in
            proc_listallpids(rawBuf.baseAddress, bufferSize)
        }
        guard actualCount > 0 else { return [] }

        var timebase = mach_timebase_info_data_t(numer: 1, denom: 1)
        mach_timebase_info(&timebase)
        let numer = UInt64(timebase.numer)
        let denom = max(UInt64(timebase.denom), 1)

        var snapshots: [ProcessSnapshot] = []
        snapshots.reserveCapacity(Int(actualCount))

        let bsdSize = Int32(MemoryLayout<proc_bsdinfo>.stride)
        let taskSize = Int32(MemoryLayout<proc_taskinfo>.stride)
        let pathBufSize = Int(MAXPATHLEN) * 4

        for i in 0..<Int(actualCount) {
            let pid = pids[i]
            guard pid > 0 else { continue }

            var bsdInfo = proc_bsdinfo()
            let bsdRet = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsdInfo, bsdSize)
            guard bsdRet == bsdSize else { continue }

            var taskInfo = proc_taskinfo()
            let taskRet = proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &taskInfo, taskSize)
            let totalCPUTimeNs: UInt64
            if taskRet == taskSize {
                let rawTicks = taskInfo.pti_total_user &+ taskInfo.pti_total_system
                totalCPUTimeNs = (rawTicks / denom) &* numer &+ ((rawTicks % denom) &* numer) / denom
            } else {
                totalCPUTimeNs = 0
            }

            var pathBuf = [UInt8](repeating: 0, count: pathBufSize)
            let pathLen = pathBuf.withUnsafeMutableBytes { raw -> Int32 in
                proc_pidpath(pid, raw.baseAddress, UInt32(pathBufSize))
            }
            let fullPath: String
            if pathLen > 0 {
                fullPath = String(decoding: pathBuf.prefix(Int(pathLen)), as: UTF8.self)
            } else {
                fullPath = ""
            }

            let procName: String
            if !fullPath.isEmpty {
                procName = URL(fileURLWithPath: fullPath).lastPathComponent
            } else {
                procName = withUnsafeBytes(of: bsdInfo.pbi_name) { raw -> String in
                    let bytes = raw.bindMemory(to: CChar.self)
                    let length = bytes.firstIndex(of: 0) ?? bytes.count
                    return String(decoding: raw.prefix(length), as: UTF8.self)
                }
            }

            snapshots.append(
                ProcessSnapshot(
                    pid: pid,
                    ppid: Int32(bsdInfo.pbi_ppid),
                    name: procName,
                    path: fullPath,
                    totalCPUTimeNs: totalCPUTimeNs
                )
            )
        }

        return snapshots
    }
}

public struct GUILease: Codable, Sendable, Equatable {
    public let id: String
    public let pid: Int32
    public let reason: String
    public let acquiredAtEpochMs: Int64
    public let expiresAtEpochMs: Int64

    public init(
        id: String,
        pid: Int32,
        reason: String,
        acquiredAtEpochMs: Int64,
        expiresAtEpochMs: Int64
    ) {
        self.id = id
        self.pid = pid
        self.reason = reason
        self.acquiredAtEpochMs = acquiredAtEpochMs
        self.expiresAtEpochMs = expiresAtEpochMs
    }
}

public struct XcodeGUIStatus: Codable, Sendable, Equatable {
    public let busy: Bool
    public let reasons: [String]
    public let activeLeases: [GUILease]
    public let activeExternalLocks: [String]
    public let activeBuildTools: [String]
    public let xcbBuildServiceCPU: Double?

    public init(
        busy: Bool,
        reasons: [String],
        activeLeases: [GUILease] = [],
        activeExternalLocks: [String] = [],
        activeBuildTools: [String] = [],
        xcbBuildServiceCPU: Double? = nil
    ) {
        self.busy = busy
        self.reasons = reasons
        self.activeLeases = activeLeases
        self.activeExternalLocks = activeExternalLocks
        self.activeBuildTools = activeBuildTools
        self.xcbBuildServiceCPU = xcbBuildServiceCPU
    }
}

public struct XcodeGUIWatcher: Sendable {
    public static let activeBuildToolNames: Set<String> = [
        "swift-frontend",
        "swiftc",
        "clang",
        "clang++",
        "ld",
        "ibtool",
        "actool",
        "dsymutil",
    ]

    public static let xcbBuildServiceCPUThresholdPercent: Double = 15.0
    public static let xcbBuildServiceSampleMs: UInt64 = 150

    public let root: String
    public let config: UserConfig
    public let processInspector: any ProcessInspecting
    public let currentPID: Int32

    public init(
        root: String,
        config: UserConfig,
        processInspector: any ProcessInspecting = DarwinProcessInspector(),
        currentPID: Int32 = getpid()
    ) {
        self.root = root
        self.config = config
        self.processInspector = processInspector
        self.currentPID = currentPID
    }

    public static func validateLeaseID(_ id: String) throws(XCLaneError) {
        guard !id.isEmpty,
              id.count <= 128,
              id != ".",
              id != "..",
              !id.contains(".."),
              id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "_" || $0 == "-") })
        else {
            throw XCLaneError(
                .usageError,
                "Invalid GUI lease id '\(id)' (allowed: 1-128 ASCII letters, digits, '.', '_', '-'; no '..' or '/')",
                details: ["id": id]
            )
        }
    }

    public static func acquireLease(
        root: String,
        reason: String = "manual",
        timeoutSeconds: Int = 600,
        pid: Int32 = getpid(),
        id: String? = nil,
        nowEpochMs: Int64? = nil
    ) throws(XCLaneError) -> GUILease {
        if let id {
            try validateLeaseID(id)
        }
        let leasesDir = XCLaneLayout.guiLeasesDir(root: root)
        do {
            try FileManager.default.createDirectory(atPath: leasesDir, withIntermediateDirectories: true)
        } catch {
            throw XCLaneError(
                .internalError,
                "Could not create gui-leases directory at \(leasesDir): \(error.localizedDescription)",
                details: ["path": leasesDir]
            )
        }

        let now = nowEpochMs ?? Int64(Date().timeIntervalSince1970 * 1000)
        let leaseID = id ?? UUID().uuidString.lowercased()
        let expires = now + Int64(max(timeoutSeconds, 1)) * 1000
        let lease = GUILease(
            id: leaseID,
            pid: pid,
            reason: reason,
            acquiredAtEpochMs: now,
            expiresAtEpochMs: expires
        )

        let leaseURL = URL(fileURLWithPath: leasesDir).appendingPathComponent("\(leaseID).json")
        let tmpURL = URL(fileURLWithPath: leasesDir)
            .appendingPathComponent("\(leaseID).json.tmp.\(getpid()).\(UUID().uuidString.prefix(8))")
        do {
            let data = try JSONEncoder().encode(lease)
            try data.write(to: tmpURL, options: .atomic)
            if Darwin.rename(tmpURL.path, leaseURL.path) != 0 {
                let err = errno
                try? FileManager.default.removeItem(at: tmpURL)
                throw XCLaneError(
                    .internalError,
                    "Failed to commit GUI lease \(leaseID): errno \(err)",
                    details: ["path": leaseURL.path]
                )
            }
        } catch let xcErr as XCLaneError {
            throw xcErr
        } catch {
            try? FileManager.default.removeItem(at: tmpURL)
            throw XCLaneError(
                .internalError,
                "Failed to write GUI lease \(leaseID): \(error.localizedDescription)",
                details: ["path": leaseURL.path]
            )
        }

        return lease
    }

    @discardableResult
    public static func releaseLease(root: String, id: String? = nil) throws(XCLaneError) -> Int {
        if let id {
            try validateLeaseID(id)
        }
        let leasesDir = XCLaneLayout.guiLeasesDir(root: root)
        let fm = FileManager.default
        guard fm.fileExists(atPath: leasesDir) else { return 0 }

        if let id {
            let path = URL(fileURLWithPath: leasesDir).appendingPathComponent("\(id).json").path
            guard fm.fileExists(atPath: path) else { return 0 }
            do {
                try fm.removeItem(atPath: path)
                return 1
            } catch {
                throw XCLaneError(
                    .internalError,
                    "Failed to remove GUI lease \(id): \(error.localizedDescription)",
                    details: ["path": path]
                )
            }
        }

        let entries = (try? fm.contentsOfDirectory(atPath: leasesDir)) ?? []
        var removed = 0
        for entry in entries where entry.hasSuffix(".json") {
            let path = URL(fileURLWithPath: leasesDir).appendingPathComponent(entry).path
            if (try? fm.removeItem(atPath: path)) != nil {
                removed += 1
            }
        }
        return removed
    }

    public static func activeLeases(
        root: String,
        nowEpochMs: Int64? = nil,
        pruneExpired: Bool = true
    ) -> [GUILease] {
        let leasesDir = XCLaneLayout.guiLeasesDir(root: root)
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(atPath: leasesDir) else {
            return []
        }
        let now = nowEpochMs ?? Int64(Date().timeIntervalSince1970 * 1000)
        var active: [GUILease] = []
        for entry in entries.sorted() where entry.hasSuffix(".json") {
            let path = URL(fileURLWithPath: leasesDir).appendingPathComponent(entry).path
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
                  let lease = try? JSONDecoder().decode(GUILease.self, from: data)
            else {
                continue
            }
            if lease.expiresAtEpochMs > now {
                active.append(lease)
            } else if pruneExpired {
                try? fm.removeItem(atPath: path)
            }
        }
        return active
    }

    public func status(sampleProcessCPU: Bool = true) async -> XcodeGUIStatus {
        var reasons: [String] = []

        // (a) Non-expired gui-leases/*.json
        let leases = Self.activeLeases(root: root, pruneExpired: true)
        for lease in leases {
            reasons.append("GUI lease active (\(lease.id): \(lease.reason))")
        }

        // (b) External GUI locks (flock or recent non-empty file)
        let home = XCLaneLayout.effectiveHome()
        let now = Date()
        var activeExternal: [String] = []
        for rawLockPath in config.externalGuiLocks {
            let lockPath = XCLaneLayout.expandTilde(rawLockPath, home: home)
            if KernelLock.isHeld(lockPath: lockPath) {
                activeExternal.append(lockPath)
                reasons.append("External GUI lock held: \(lockPath)")
                continue
            }
            if let attrs = try? FileManager.default.attributesOfItem(atPath: lockPath),
               let size = attrs[.size] as? NSNumber,
               size.int64Value > 0,
               let mtime = attrs[.modificationDate] as? Date,
               now.timeIntervalSince(mtime) <= Double(config.guiLeaseTimeoutSeconds)
            {
                activeExternal.append(lockPath)
                reasons.append("External GUI lock file active: \(lockPath)")
            }
        }

        // (c) Process tree inspection: Xcode-owned build tools or active XCBBuildService
        let firstSnapshot = processInspector.listProcesses()
        let byPID = Dictionary(firstSnapshot.map { ($0.pid, $0) }, uniquingKeysWith: { _, latest in latest })

        func isDescendantOf(_ pid: Int32, matching predicate: (ProcessSnapshot) -> Bool) -> Bool {
            var cursor = byPID[pid]?.ppid ?? 0
            var visited: Set<Int32> = [pid]
            while cursor > 1 && visited.insert(cursor).inserted {
                guard let parent = byPID[cursor] else { break }
                if predicate(parent) {
                    return true
                }
                cursor = parent.ppid
            }
            return false
        }

        func isXcodeProcess(_ snap: ProcessSnapshot) -> Bool {
            snap.name == "Xcode"
                || snap.path.hasSuffix("/Xcode.app/Contents/MacOS/Xcode")
                || snap.name == "Xcode Service"
                || snap.path.hasSuffix("/Xcode Service.app/Contents/MacOS/Xcode Service")
        }

        func isOwnedByCurrentProcess(_ pid: Int32) -> Bool {
            pid == currentPID || isDescendantOf(pid) { $0.pid == currentPID }
        }

        var activeTools: [String] = []
        var xcodeBuildServices: [ProcessSnapshot] = []

        for proc in firstSnapshot {
            if isOwnedByCurrentProcess(proc.pid) {
                continue
            }
            if Self.activeBuildToolNames.contains(proc.name),
               isDescendantOf(proc.pid, matching: isXcodeProcess)
            {
                activeTools.append("\(proc.name)[\(proc.pid)]")
            } else if (proc.name == "XCBBuildService" || proc.name == "SWBBuildService"),
                      isDescendantOf(proc.pid, matching: isXcodeProcess)
            {
                xcodeBuildServices.append(proc)
            }
        }

        if !activeTools.isEmpty {
            activeTools.sort()
            reasons.append("Xcode GUI build tools active: \(activeTools.joined(separator: ", "))")
        }

        var xcbCPU: Double? = nil
        if sampleProcessCPU, !xcodeBuildServices.isEmpty {
            let startWall = ContinuousClock.now
            try? await Task.sleep(for: .milliseconds(Self.xcbBuildServiceSampleMs))
            let elapsed = ContinuousClock.now - startWall
            let elapsedNs = max(
                Double(elapsed.components.seconds) * 1_000_000_000.0
                    + Double(elapsed.components.attoseconds) / 1_000_000_000.0,
                1.0
            )
            let secondSnapshot = processInspector.listProcesses()
            let secondByPID = Dictionary(secondSnapshot.map { ($0.pid, $0) }, uniquingKeysWith: { _, latest in latest })

            var totalDeltaNs: UInt64 = 0
            for service in xcodeBuildServices {
                if let after = secondByPID[service.pid], after.totalCPUTimeNs >= service.totalCPUTimeNs {
                    totalDeltaNs &+= (after.totalCPUTimeNs - service.totalCPUTimeNs)
                }
            }
            let percent = (Double(totalDeltaNs) / elapsedNs) * 100.0
            xcbCPU = percent
            if percent > Self.xcbBuildServiceCPUThresholdPercent {
                reasons.append(String(format: "Xcode build service active (%.1f%% CPU)", percent))
            }
        }

        return XcodeGUIStatus(
            busy: !reasons.isEmpty,
            reasons: reasons,
            activeLeases: leases,
            activeExternalLocks: activeExternal,
            activeBuildTools: activeTools,
            xcbBuildServiceCPU: xcbCPU
        )
    }

    public func waitUntilIdle(
        waitSeconds: Int,
        onWaitMessage: (@Sendable (String) -> Void)? = nil
    ) async throws(XCLaneError) {
        let deadline = Date().addingTimeInterval(TimeInterval(max(waitSeconds, 0)))
        var attempt = 0
        var lastMessageAt: Date? = nil

        while true {
            let current = await status(sampleProcessCPU: true)
            if !current.busy {
                return
            }

            let now = Date()
            if waitSeconds <= 0 || now >= deadline {
                throw XCLaneError(
                    .xcodeGUIBusy,
                    "Xcode GUI is busy: \(current.reasons.joined(separator: "; "))",
                    hint: "Wait for Xcode to finish building, pass --no-yield, or release manual GUI leases with `xclane gui-lock release`.",
                    details: ["reasons": current.reasons.joined(separator: "; ")],
                    next: [
                        NextAction(command: "xclane gui-lock status", why: "inspect why Xcode GUI yield is active"),
                        NextAction(command: "xclane status", why: "check slot and permit availability"),
                    ]
                )
            }

            if lastMessageAt == nil || now.timeIntervalSince(lastMessageAt!) >= 5.0 {
                onWaitMessage?("Waiting for Xcode GUI to become idle (\(current.reasons.joined(separator: "; ")))...")
                lastMessageAt = now
            }

            let backoffMs: Int
            switch attempt {
            case 0..<2: backoffMs = 500
            case 2..<5: backoffMs = 1000
            default: backoffMs = 2000
            }
            attempt += 1

            let remainingMs = max(1, Int(deadline.timeIntervalSince(Date()) * 1000))
            let sleepMs = min(backoffMs, remainingMs)
            do {
                try await Task.sleep(for: .milliseconds(sleepMs))
            } catch {
                throw XCLaneError(.xcodeGUIBusy, "Cancelled while waiting for Xcode GUI to become idle")
            }
        }
    }
}
