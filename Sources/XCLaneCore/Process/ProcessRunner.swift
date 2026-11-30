import Darwin
import Foundation

public protocol LineMapping: Sendable {
    func mapLine(_ line: String) -> String
}

public struct ProcessOutput: Sendable, Equatable {
    public let exitCode: Int32
    public let terminatedBySignal: Int32?
    public let stdout: String
    public let stderr: String

    public init(
        exitCode: Int32,
        terminatedBySignal: Int32? = nil,
        stdout: String,
        stderr: String
    ) {
        self.exitCode = exitCode
        self.terminatedBySignal = terminatedBySignal
        self.stdout = stdout
        self.stderr = stderr
    }
}

public enum ProcessRunner {
    public static let defaultSignalGracePeriodSeconds: Double = 5.0

    public static func resolveExecutable(_ name: String, env: [String: String]) -> String? {
        guard !name.isEmpty else { return nil }
        let fm = FileManager.default

        func isExecutableFile(_ path: String) -> Bool {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: path, isDirectory: &isDir), !isDir.boolValue else {
                return false
            }
            return fm.isExecutableFile(atPath: path)
        }

        if name.contains("/") {
            return isExecutableFile(name) ? name : nil
        }

        let pathValue = env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        for dir in pathValue.split(separator: ":", omittingEmptySubsequences: false) {
            let dirStr = dir.isEmpty ? "." : String(dir)
            let candidate = URL(fileURLWithPath: dirStr).appendingPathComponent(name).path
            if isExecutableFile(candidate) {
                return candidate
            }
        }
        return nil
    }

    public static func wrapLowPriority(argv: [String], env: [String: String]) -> [String] {
        guard let taskpolicy = resolveExecutable("/usr/sbin/taskpolicy", env: env) else {
            return argv
        }
        return [taskpolicy, "-c", "utility", "-d", "throttle"] + argv
    }

    public static func runSync(
        executable: String,
        arguments: [String],
        cwd: String? = nil,
        env: [String: String]? = nil
    ) throws(XCLaneError) -> ProcessOutput {
        let effectiveEnv = env ?? ProcessInfo.processInfo.environment
        guard let resolved = resolveExecutable(executable, env: effectiveEnv) else {
            throw XCLaneError(
                .toolMissing,
                "Executable not found: \(executable)",
                details: ["executable": executable]
            )
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: resolved)
        process.arguments = arguments
        if let cwd {
            process.currentDirectoryURL = URL(fileURLWithPath: cwd)
        }
        process.environment = effectiveEnv

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        do {
            try process.run()
        } catch {
            throw XCLaneError(
                .internalError,
                "Failed to launch \(executable): \(error.localizedDescription)",
                details: ["executable": resolved]
            )
        }

        let stdoutBox = LockedDataBox()
        let stderrBox = LockedDataBox()
        let group = DispatchGroup()

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            let data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
            stdoutBox.set(data)
            group.leave()
        }

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            let data = stderrPipe.fileHandleForReading.readDataToEndOfFile()
            stderrBox.set(data)
            group.leave()
        }

        process.waitUntilExit()
        group.wait()

        let stdoutStr = String(decoding: stdoutBox.get(), as: UTF8.self)
        let stderrStr = String(decoding: stderrBox.get(), as: UTF8.self)

        if process.terminationReason == .uncaughtSignal {
            let sig = process.terminationStatus
            return ProcessOutput(
                exitCode: 128 + sig,
                terminatedBySignal: sig,
                stdout: stdoutStr,
                stderr: stderrStr
            )
        }
        return ProcessOutput(
            exitCode: process.terminationStatus,
            terminatedBySignal: nil,
            stdout: stdoutStr,
            stderr: stderrStr
        )
    }

    public static func runStreaming(
        argv: [String],
        cwd: String,
        env: [String: String],
        mapper: LineMapping? = nil,
        logPath: String? = nil,
        stallTimeoutSeconds: Int = 0,
        processInspector: ProcessInspecting = DarwinProcessInspector(),
        forwardSignals: Bool = true,
        signalGracePeriodSeconds: Double = defaultSignalGracePeriodSeconds,
        collectOutput: Bool = true,
        onSpawn: (@Sendable (Int32) -> Void)? = nil,
        onMappedLine: (@Sendable (String) -> Void)? = nil,
        onStdout: @escaping @Sendable (Data) -> Void,
        onStderr: @escaping @Sendable (Data) -> Void
    ) async throws -> ProcessOutput {
        guard let executable = argv.first, !executable.isEmpty else {
            throw XCLaneError(.usageError, "Command argv cannot be empty")
        }
        guard let resolved = resolveExecutable(executable, env: env) else {
            throw XCLaneError(
                .toolMissing,
                "Executable not found: \(executable)",
                details: ["executable": executable]
            )
        }

        let logWriter: LockedLogWriter?
        if let logPath {
            logWriter = try LockedLogWriter(path: logPath)
        } else {
            logWriter = nil
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: resolved)
        process.arguments = Array(argv.dropFirst())
        process.currentDirectoryURL = URL(fileURLWithPath: cwd)
        process.environment = env

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let activity = ActivityTracker()
        let stdoutStream = LineBufferedStream(
            mapper: mapper,
            logWriter: logWriter,
            activity: activity,
            collectOutput: collectOutput,
            onMappedLine: onMappedLine,
            emit: onStdout
        )
        let stderrStream = LineBufferedStream(
            mapper: mapper,
            logWriter: logWriter,
            activity: activity,
            collectOutput: collectOutput,
            onMappedLine: onMappedLine,
            emit: onStderr
        )

        let ioGroup = DispatchGroup()
        let exitGate = ProcessExitGate()
        process.terminationHandler = { _ in
            exitGate.markExited()
        }

        do {
            try process.run()
        } catch {
            process.terminationHandler = nil
            logWriter?.close()
            throw XCLaneError(
                .internalError,
                "Failed to launch \(executable): \(error.localizedDescription)",
                details: ["executable": resolved]
            )
        }

        let childPID = process.processIdentifier
        onSpawn?(childPID)

        // Signal forwarding for SIGINT, SIGTERM, SIGHUP
        let signalForwarder: SignalForwarder? = forwardSignals
            ? SignalForwarder(
                childPID: childPID,
                processInspector: processInspector,
                gracePeriodSeconds: signalGracePeriodSeconds,
                isRootExited: { exitGate.hasExitedSnapshot() }
            )
            : nil

        // Drain stdout & stderr concurrently
        ioGroup.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            let handle = stdoutPipe.fileHandleForReading
            while true {
                let chunk = handle.availableData
                if chunk.isEmpty { break }
                stdoutStream.append(chunk)
            }
            stdoutStream.flush()
            ioGroup.leave()
        }

        ioGroup.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            let handle = stderrPipe.fileHandleForReading
            while true {
                let chunk = handle.availableData
                if chunk.isEmpty { break }
                stderrStream.append(chunk)
            }
            stderrStream.flush()
            ioGroup.leave()
        }

        // Stall watchdog
        let stallFlag = LockedBoolBox()
        let watchdogTask: Task<Void, Never>?
        if stallTimeoutSeconds > 0 {
            let timeoutSec = Double(stallTimeoutSeconds)
            let requiredConsecutiveSamples = timeoutSec >= 10.0 ? 2 : 1
            watchdogTask = Task.detached {
                let pollIntervalMs: UInt64 = timeoutSec <= 3.0 ? 200 : 500
                var consecutiveStalledSamples = 0
                while !Task.isCancelled && process.isRunning {
                    try? await Task.sleep(for: .milliseconds(pollIntervalMs))
                    if Task.isCancelled || !process.isRunning { break }

                    let idleSeconds = activity.secondsSinceLastOutput()
                    if idleSeconds < timeoutSec {
                        consecutiveStalledSamples = 0
                        continue
                    }

                    // Sample child process-tree CPU delta over 500ms
                    let snap1 = processInspector.listProcesses()
                    let sampleStart = ContinuousClock.now

                    try? await Task.sleep(for: .milliseconds(500))
                    if Task.isCancelled || !process.isRunning { break }

                    // Re-check if output arrived during the sample window
                    if activity.secondsSinceLastOutput() < timeoutSec {
                        consecutiveStalledSamples = 0
                        continue
                    }

                    let elapsed = ContinuousClock.now - sampleStart
                    let elapsedNs = max(
                        Double(elapsed.components.seconds) * 1_000_000_000.0
                            + Double(elapsed.components.attoseconds) / 1_000_000_000.0,
                        1.0
                    )
                    let snap2 = processInspector.listProcesses()
                    let (deltaCPUNs, treeChanged) = Self.analyzeProcessTreeActivity(
                        rootPID: childPID,
                        before: snap1,
                        after: snap2,
                        inspector: processInspector
                    )
                    let cpuPercent = (Double(deltaCPUNs) / elapsedNs) * 100.0

                    if treeChanged || cpuPercent >= 1.0 {
                        consecutiveStalledSamples = 0
                        continue
                    }

                    consecutiveStalledSamples += 1
                    if consecutiveStalledSamples >= requiredConsecutiveSamples {
                        stallFlag.set(true)
                        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                            DispatchQueue.global(qos: .userInitiated).async {
                                Self.terminateProcessTree(
                                    rootPID: childPID,
                                    inspector: processInspector,
                                    gracePeriodSeconds: 0.5,
                                    isRootExited: { exitGate.hasExitedSnapshot() }
                                )
                                cont.resume()
                            }
                        }
                        break
                    }
                }
            }
        } else {
            watchdogTask = nil
        }

        // Wait for process exit cooperatively without calling blocking NSConcreteTask.waitUntilExit()
        await withTaskCancellationHandler {
            await exitGate.wait()
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                ioGroup.notify(queue: DispatchQueue.global(qos: .userInitiated)) {
                    continuation.resume()
                }
            }
        } onCancel: {
            DispatchQueue.global(qos: .userInitiated).async {
                Self.terminateProcessTree(
                    rootPID: childPID,
                    inspector: processInspector,
                    gracePeriodSeconds: signalGracePeriodSeconds,
                    isRootExited: { exitGate.hasExitedSnapshot() }
                )
            }
        }

        watchdogTask?.cancel()
        signalForwarder?.stop()
        logWriter?.close()

        if stallFlag.get() {
            throw XCLaneError(
                .buildStalled,
                "Process produced no output for \(stallTimeoutSeconds)s and child CPU delta was < 1%",
                hint: "Inspect the build log or increase stallTimeoutSeconds in config.json.",
                details: [
                    "pid": "\(childPID)",
                    "stallTimeoutSeconds": "\(stallTimeoutSeconds)",
                    "executable": executable,
                ],
                next: [
                    NextAction(command: "xclane status", why: "inspect slot and build status")
                ]
            )
        }

        let stdoutStr = stdoutStream.collectedString()
        let stderrStr = stderrStream.collectedString()
        let forwardedSig = signalForwarder?.lastForwardedSignal()

        if process.terminationReason == .uncaughtSignal {
            let sig = process.terminationStatus
            return ProcessOutput(
                exitCode: 128 + sig,
                terminatedBySignal: sig,
                stdout: stdoutStr,
                stderr: stderrStr
            )
        }

        if let sig = forwardedSig, process.terminationStatus != 0 {
            return ProcessOutput(
                exitCode: process.terminationStatus,
                terminatedBySignal: sig,
                stdout: stdoutStr,
                stderr: stderrStr
            )
        }

        return ProcessOutput(
            exitCode: process.terminationStatus,
            terminatedBySignal: nil,
            stdout: stdoutStr,
            stderr: stderrStr
        )
    }

    static func analyzeProcessTreeActivity(
        rootPID: Int32,
        before: [ProcessSnapshot],
        after: [ProcessSnapshot],
        inspector: ProcessInspecting = DarwinProcessInspector()
    ) -> (deltaCPUNs: UInt64, treeChanged: Bool) {
        let beforePIDs = inspector.descendantPIDs(of: rootPID, in: before)
        let afterPIDs = inspector.descendantPIDs(of: rootPID, in: after)
        let beforeByPID = Dictionary(before.map { ($0.pid, $0) }, uniquingKeysWith: { _, latest in latest })
        let afterByPID = Dictionary(after.map { ($0.pid, $0) }, uniquingKeysWith: { _, latest in latest })

        let treeChanged = beforePIDs != afterPIDs
        var deltaCPUNs: UInt64 = 0
        for pid in afterPIDs {
            guard let afterSnap = afterByPID[pid] else { continue }
            if let beforeSnap = beforeByPID[pid] {
                if afterSnap.totalCPUTimeNs >= beforeSnap.totalCPUTimeNs {
                    deltaCPUNs &+= (afterSnap.totalCPUTimeNs - beforeSnap.totalCPUTimeNs)
                }
            } else {
                // Newly spawned descendant contributes its accumulated CPU time so far.
                deltaCPUNs &+= afterSnap.totalCPUTimeNs
            }
        }
        return (deltaCPUNs: deltaCPUNs, treeChanged: treeChanged)
    }

    static func simulateForwardedSignal(_ sig: Int32, forChildPID childPID: Int32? = nil) {
        SignalRegistry.shared.dispatch(signal: sig, forChildPID: childPID)
    }

    static func terminateProcessTree(
        rootPID: Int32,
        inspector: ProcessInspecting,
        gracePeriodSeconds: Double = defaultSignalGracePeriodSeconds,
        isRootExited: (@Sendable () -> Bool)? = nil
    ) {
        let trackedPIDs = inspector.descendantPIDs(of: rootPID)
        gracefulTerminate(
            rootPID: rootPID,
            signal: SIGTERM,
            trackedPIDs: trackedPIDs,
            inspector: inspector,
            gracePeriodSeconds: gracePeriodSeconds,
            isRootExited: isRootExited ?? { false }
        )
    }

    fileprivate static func gracefulTerminate(
        rootPID: Int32,
        signal: Int32,
        trackedPIDs: Set<Int32>,
        inspector: any ProcessInspecting,
        gracePeriodSeconds: Double,
        isRootExited: @Sendable () -> Bool,
        shouldAbort: (@Sendable () -> Bool)? = nil
    ) {
        if shouldAbort?() == true {
            return
        }
        if rootPID > 0, !isRootExited() {
            _ = Darwin.kill(rootPID, signal)
        }
        if gracePeriodSeconds > 0 {
            let deadline = ContinuousClock.now.advanced(by: .milliseconds(Int64(gracePeriodSeconds * 1000)))
            while ContinuousClock.now < deadline {
                if shouldAbort?() == true {
                    return
                }
                let allPIDs = trackedPIDs.union(inspector.descendantPIDs(of: rootPID))
                let anyAlive = allPIDs.contains { pid in
                    pid > 0 && !(pid == rootPID && isRootExited()) && inspector.isProcessAlive(pid)
                }
                if !anyAlive {
                    return
                }
                usleep(50_000)
            }
        }
        if shouldAbort?() == true {
            return
        }
        escalateRemainingPIDs(
            rootPID: rootPID,
            trackedPIDs: trackedPIDs,
            inspector: inspector,
            isRootExited: isRootExited,
            shouldAbort: shouldAbort
        )
    }

    fileprivate static func escalateRemainingPIDs(
        rootPID: Int32,
        trackedPIDs: Set<Int32>,
        inspector: any ProcessInspecting,
        isRootExited: @Sendable () -> Bool,
        shouldAbort: (@Sendable () -> Bool)? = nil
    ) {
        if shouldAbort?() == true {
            return
        }
        let allPIDs = trackedPIDs.union(inspector.descendantPIDs(of: rootPID))
        let alive = allPIDs.filter { pid in
            pid > 0 && !(pid == rootPID && isRootExited()) && inspector.isProcessAlive(pid)
        }
        guard !alive.isEmpty else { return }
        for pid in alive {
            _ = Darwin.kill(pid, SIGTERM)
        }
        for _ in 0..<8 {
            if shouldAbort?() == true {
                return
            }
            if !alive.contains(where: { pid in
                !(pid == rootPID && isRootExited()) && inspector.isProcessAlive(pid)
            }) {
                return
            }
            usleep(25_000)
        }
        if shouldAbort?() == true {
            return
        }
        for pid in alive {
            if !(pid == rootPID && isRootExited()) && inspector.isProcessAlive(pid) {
                _ = Darwin.kill(pid, SIGKILL)
            }
        }
    }
}

private final class LockedDataBox: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func set(_ newData: Data) {
        lock.lock()
        data = newData
        lock.unlock()
    }

    func get() -> Data {
        lock.lock()
        defer { lock.unlock() }
        return data
    }
}

private final class LockedBoolBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    func set(_ newValue: Bool) {
        lock.lock()
        value = newValue
        lock.unlock()
    }

    func get() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

private final class ActivityTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var lastOutput: ContinuousClock.Instant = .now

    func touch() {
        lock.lock()
        lastOutput = .now
        lock.unlock()
    }

    func secondsSinceLastOutput() -> Double {
        lock.lock()
        let last = lastOutput
        lock.unlock()
        let duration = ContinuousClock.now - last
        return Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }
}

private final class LockedLogWriter: @unchecked Sendable {
    private let lock = NSLock()
    private var handle: FileHandle?

    init(path: String) throws(XCLaneError) {
        let url = URL(fileURLWithPath: path)
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            FileManager.default.createFile(atPath: path, contents: nil)
            self.handle = try FileHandle(forWritingTo: url)
        } catch {
            throw XCLaneError(
                .internalError,
                "Could not open log file at \(path): \(error.localizedDescription)",
                details: ["path": path]
            )
        }
    }

    func write(_ data: Data) {
        guard !data.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        if let handle {
            try? handle.write(contentsOf: data)
        }
    }

    func close() {
        lock.lock()
        let current = handle
        handle = nil
        lock.unlock()
        try? current?.close()
    }
}

private final class LineBufferedStream: @unchecked Sendable {
    private let lock = NSLock()
    private var pending = Data()
    private var collected = Data()
    private let mapper: LineMapping?
    private let logWriter: LockedLogWriter?
    private let activity: ActivityTracker
    private let collectOutput: Bool
    private let onMappedLine: (@Sendable (String) -> Void)?
    private let emit: @Sendable (Data) -> Void

    init(
        mapper: LineMapping?,
        logWriter: LockedLogWriter?,
        activity: ActivityTracker,
        collectOutput: Bool,
        onMappedLine: (@Sendable (String) -> Void)?,
        emit: @escaping @Sendable (Data) -> Void
    ) {
        self.mapper = mapper
        self.logWriter = logWriter
        self.activity = activity
        self.collectOutput = collectOutput
        self.onMappedLine = onMappedLine
        self.emit = emit
    }

    func append(_ chunk: Data) {
        guard !chunk.isEmpty else { return }
        activity.touch()

        var toEmit: [(data: Data, line: String)] = []
        lock.lock()
        pending.append(chunk)
        var cursor = pending.startIndex
        while cursor < pending.endIndex,
              let newlineIndex = pending[cursor...].firstIndex(of: 0x0A)
        {
            let lineData = pending[cursor..<newlineIndex]
            cursor = pending.index(after: newlineIndex)
            let line = String(decoding: lineData, as: UTF8.self)
            let mappedLine = mapper?.mapLine(line) ?? line
            let outData = Data((mappedLine + "\n").utf8)
            if collectOutput {
                collected.append(outData)
            }
            toEmit.append((data: outData, line: mappedLine))
        }
        if cursor > pending.startIndex {
            pending.removeSubrange(pending.startIndex..<cursor)
        }
        lock.unlock()

        for item in toEmit {
            logWriter?.write(item.data)
            onMappedLine?(item.line)
            emit(item.data)
        }
    }

    func flush() {
        var remaining: (data: Data, line: String)? = nil
        lock.lock()
        if !pending.isEmpty {
            let line = String(decoding: pending, as: UTF8.self)
            pending.removeAll(keepingCapacity: false)
            let mappedLine = mapper?.mapLine(line) ?? line
            let outData = Data(mappedLine.utf8)
            if collectOutput {
                collected.append(outData)
            }
            remaining = (data: outData, line: mappedLine)
        }
        lock.unlock()

        if let remaining {
            logWriter?.write(remaining.data)
            onMappedLine?(remaining.line)
            emit(remaining.data)
        }
    }

    func collectedString() -> String {
        lock.lock()
        defer { lock.unlock() }
        return String(decoding: collected, as: UTF8.self)
    }
}

private final class ProcessExitGate: @unchecked Sendable {
    private let lock = NSLock()
    private var hasExited = false
    private var continuation: CheckedContinuation<Void, Never>?

    func markExited() {
        lock.lock()
        hasExited = true
        let cont = continuation
        continuation = nil
        lock.unlock()
        cont?.resume()
    }

    func wait() async {
        if checkExited() { return }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            installOrResume(cont)
        }
    }

    func hasExitedSnapshot() -> Bool {
        checkExited()
    }

    private func checkExited() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return hasExited
    }

    private func installOrResume(_ cont: CheckedContinuation<Void, Never>) {
        lock.lock()
        if hasExited {
            lock.unlock()
            cont.resume()
            return
        }
        continuation = cont
        lock.unlock()
    }
}

private final class SignalRegistry: @unchecked Sendable {
    static let shared = SignalRegistry()

    private struct Entry {
        let childPID: Int32
        let inspector: any ProcessInspecting
        let gracePeriodSeconds: Double
        let isRootExited: @Sendable () -> Bool
        let onSignal: @Sendable (Int32) -> Void
        var signalCount: Int = 0
        var cancelGraceFlag: LockedBoolBox? = nil
    }

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "xclane.signal-forwarder")
    private let escalationQueue = DispatchQueue(label: "xclane.signal-escalation", attributes: .concurrent)
    private var entries: [UUID: Entry] = [:]
    private var sources: [DispatchSourceSignal] = []
    private var previousHandlers: [(Int32, sig_t?)] = []

    func register(
        childPID: Int32,
        inspector: any ProcessInspecting,
        gracePeriodSeconds: Double,
        isRootExited: @escaping @Sendable () -> Bool,
        onSignal: @escaping @Sendable (Int32) -> Void
    ) -> UUID {
        let token = UUID()
        lock.lock()
        let shouldInstall = entries.isEmpty
        entries[token] = Entry(
            childPID: childPID,
            inspector: inspector,
            gracePeriodSeconds: gracePeriodSeconds,
            isRootExited: isRootExited,
            onSignal: onSignal
        )
        if shouldInstall {
            for sig in [SIGINT, SIGTERM, SIGHUP] {
                let prev = Darwin.signal(sig, SIG_IGN)
                previousHandlers.append((sig, prev))
                let source = DispatchSource.makeSignalSource(signal: sig, queue: queue)
                source.setEventHandler { [weak self] in
                    self?.dispatch(signal: sig)
                }
                source.resume()
                sources.append(source)
            }
        }
        lock.unlock()
        return token
    }

    func unregister(token: UUID) {
        lock.lock()
        let removed = entries.removeValue(forKey: token)
        removed?.cancelGraceFlag?.set(true)
        guard entries.isEmpty else {
            lock.unlock()
            return
        }
        let activeSources = sources
        let handlers = previousHandlers
        sources = []
        previousHandlers = []
        lock.unlock()

        for source in activeSources {
            source.cancel()
        }
        for (sig, prev) in handlers {
            if let prev {
                _ = Darwin.signal(sig, prev)
            } else {
                _ = Darwin.signal(sig, SIG_DFL)
            }
        }
    }

    private func isRegistered(_ token: UUID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return entries[token] != nil
    }

    fileprivate func dispatch(signal sig: Int32, forChildPID targetChildPID: Int32? = nil) {
        lock.lock()
        var snapshot: [(token: UUID, entry: Entry, isFirstSignal: Bool, cancelFlag: LockedBoolBox)] = []
        for token in Array(entries.keys) {
            guard var entry = entries[token] else { continue }
            if let targetChildPID, entry.childPID != targetChildPID {
                continue
            }
            entry.signalCount += 1
            let isFirst = entry.signalCount == 1
            if isFirst {
                let flag = LockedBoolBox()
                entry.cancelGraceFlag = flag
                entries[token] = entry
                snapshot.append((token, entry, true, flag))
            } else {
                entry.cancelGraceFlag?.set(true)
                let flag = entry.cancelGraceFlag ?? LockedBoolBox()
                entries[token] = entry
                snapshot.append((token, entry, false, flag))
            }
        }
        lock.unlock()

        for item in snapshot {
            let entry = item.entry
            entry.onSignal(sig)
            let token = item.token

            if item.isFirstSignal {
                let grace = entry.gracePeriodSeconds
                let cancelFlag = item.cancelFlag
                escalationQueue.async { [weak self] in
                    guard let self, self.isRegistered(token) else { return }
                    let trackedPIDs = entry.inspector.descendantPIDs(of: entry.childPID)
                    ProcessRunner.gracefulTerminate(
                        rootPID: entry.childPID,
                        signal: sig,
                        trackedPIDs: trackedPIDs,
                        inspector: entry.inspector,
                        gracePeriodSeconds: grace,
                        isRootExited: entry.isRootExited,
                        shouldAbort: { cancelFlag.get() || !self.isRegistered(token) }
                    )
                }
            } else {
                escalationQueue.async { [weak self] in
                    guard let self, self.isRegistered(token) else { return }
                    let trackedPIDs = entry.inspector.descendantPIDs(of: entry.childPID)
                    ProcessRunner.escalateRemainingPIDs(
                        rootPID: entry.childPID,
                        trackedPIDs: trackedPIDs,
                        inspector: entry.inspector,
                        isRootExited: entry.isRootExited,
                        shouldAbort: { !self.isRegistered(token) }
                    )
                }
            }
        }
    }
}

private final class SignalForwarder: @unchecked Sendable {
    private let lock = NSLock()
    private let token: UUID
    private var forwardedSignal: Int32? = nil
    private var stopped = false

    init(
        childPID: Int32,
        processInspector: ProcessInspecting,
        gracePeriodSeconds: Double = ProcessRunner.defaultSignalGracePeriodSeconds,
        isRootExited: @escaping @Sendable () -> Bool = { false }
    ) {
        let box = LockedSignalBox()
        self.signalBox = box
        self.token = SignalRegistry.shared.register(
            childPID: childPID,
            inspector: processInspector,
            gracePeriodSeconds: gracePeriodSeconds,
            isRootExited: isRootExited,
            onSignal: { sig in
                box.record(sig)
            }
        )
    }

    private let signalBox: LockedSignalBox

    func lastForwardedSignal() -> Int32? {
        signalBox.get()
    }

    func stop() {
        lock.lock()
        let alreadyStopped = stopped
        stopped = true
        lock.unlock()
        guard !alreadyStopped else { return }
        SignalRegistry.shared.unregister(token: token)
    }
}

private final class LockedSignalBox: @unchecked Sendable {
    private let lock = NSLock()
    private var sig: Int32? = nil

    func record(_ newSig: Int32) {
        lock.lock()
        if sig == nil {
            sig = newSig
        }
        lock.unlock()
    }

    func get() -> Int32? {
        lock.lock()
        defer { lock.unlock() }
        return sig
    }
}
