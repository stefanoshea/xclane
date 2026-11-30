import Foundation
import XCLaneCore

private final class ProgressTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var step = 0
    private var lastEmittedAt: ContinuousClock.Instant? = nil

    func next() -> Int {
        lock.lock()
        defer { lock.unlock() }
        step += 1
        lastEmittedAt = .now
        return step
    }

    func timeSinceLastEmission() -> Duration? {
        lock.lock()
        defer { lock.unlock() }
        guard let last = lastEmittedAt else { return nil }
        return ContinuousClock.now - last
    }
}

private final class ForegroundAttachState: @unchecked Sendable {
    private let lock = NSLock()
    private var detached = false

    func isDetached() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return detached
    }

    func detach() {
        lock.lock()
        detached = true
        lock.unlock()
    }
}

private struct BackgroundJobRecord: Sendable {
    let id: String
    let tool: String
    let cwd: String
    let startedAtEpochMs: Int64
    var finishedAtEpochMs: Int64?
    var state: String
    var recentStatus: [String]
    var logPath: String?
    var resultText: String?
    var rawResult: JSONValue?
    var isError: Bool
    var task: Task<Void, Never>?
}

private struct BackgroundJobSnapshot: Codable, Sendable {
    let jobId: String
    let tool: String
    let cwd: String
    let state: String
    let startedAtEpochMs: Int64
    let finishedAtEpochMs: Int64?
    let elapsedSeconds: Double
    let recentStatus: [String]
    let logPath: String?
    let isError: Bool
    let resultText: String?
}

private struct BackgroundJobListEntry: Codable, Sendable {
    let jobId: String
    let tool: String
    let cwd: String
    let state: String
    let startedAtEpochMs: Int64
    let finishedAtEpochMs: Int64?
    let elapsedSeconds: Double
    let isError: Bool
    let logPath: String?
    let lastStatus: String?
}

private struct JobLogResult: Codable, Sendable {
    let jobId: String
    let logPath: String
    let totalLines: Int
    let returnedLines: Int
    let lines: [String]
}

public final class XCLaneMCPServer: @unchecked Sendable {
    private static let maxRetainedFinishedJobs = 20

    public let serverName: String
    public let serverVersion: String
    public let env: [String: String]
    public let home: String
    public let defaultCwd: String
    public let progressHeartbeatInterval: Duration
    public let defaultSyncTimeoutSeconds: Int
    public let onNotification: (@Sendable (String) -> Void)?

    private let stdoutLock = NSLock()
    private let tasksLock = NSLock()
    private var activeTasks: [JSONRPCID: (token: UUID, isReadOnly: Bool, task: Task<Void, Never>)] = [:]
    private let jobsLock = NSLock()
    private var jobs: [String: BackgroundJobRecord] = [:]

    public init(
        serverName: String = "xclane",
        serverVersion: String = "0.6.0",
        env: [String: String] = ProcessInfo.processInfo.environment,
        home: String? = nil,
        defaultCwd: String = FileManager.default.currentDirectoryPath,
        progressHeartbeatInterval: Duration = .seconds(15),
        defaultSyncTimeoutSeconds: Int = 90,
        onNotification: (@Sendable (String) -> Void)? = nil
    ) {
        self.serverName = serverName
        self.serverVersion = serverVersion
        self.env = env
        self.home = home ?? XCLaneLayout.effectiveHome(env: env)
        self.defaultCwd = defaultCwd
        self.progressHeartbeatInterval = progressHeartbeatInterval
        self.defaultSyncTimeoutSeconds = max(0, defaultSyncTimeoutSeconds)
        self.onNotification = onNotification
    }

    /// Runs the newline-delimited JSON-RPC 2.0 stdio loop until EOF.
    /// Tool calls run concurrently so `xclane_status` and `notifications/cancelled` stay responsive during builds.
    /// Stdout is strictly reserved for JSON-RPC frames; all logs go to stderr.
    public func runStdioLoop() async {
        let lines = AsyncStream<String> { continuation in
            let thread = Thread {
                while let line = readLine(strippingNewline: true) {
                    let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        continuation.yield(trimmed)
                    }
                }
                continuation.finish()
            }
            thread.name = "xclane.mcp.stdin"
            thread.start()
        }

        for await line in lines {
            guard let data = line.data(using: .utf8) else {
                writeStdoutLine(
                    MCPProtocol.encodeResponse(
                        JSONRPCResponse(
                            id: .null,
                            error: JSONRPCError(code: JSONRPCError.parseErrorCode, message: "Invalid UTF-8 input")
                        )
                    )
                )
                continue
            }

            let request: JSONRPCRequest
            do {
                request = try JSONDecoder().decode(JSONRPCRequest.self, from: data)
            } catch {
                writeStdoutLine(
                    MCPProtocol.encodeResponse(
                        JSONRPCResponse(
                            id: .null,
                            error: JSONRPCError(
                                code: JSONRPCError.parseErrorCode,
                                message: "Parse error: \(error.localizedDescription)"
                            )
                        )
                    )
                )
                continue
            }

            if request.method == "notifications/cancelled" {
                _ = handleCancellation(params: request.params)
                continue
            }

            if request.method == "notifications/initialized" || request.id == nil {
                continue
            }

            guard let id = request.id else { continue }

            if request.method == "tools/call" {
                let token = UUID()
                let params = request.params
                let readOnly = Self.isReadOnlyToolCall(params: params)
                registerTask(for: id, token: token, isReadOnly: readOnly) { [weak self] in
                    guard let self else { return }
                    defer { self.removeTask(for: id, token: token) }
                    let response = await self.processToolsCall(id: id, params: params)
                    if !Task.isCancelled {
                        self.writeStdoutLine(response)
                    }
                }
            } else if let response = await handleDecodedRequest(request) {
                writeStdoutLine(response)
            }
        }

        // At stdin EOF: cancel long-running build/run tasks so child processes never orphan,
        // while letting fast read-only queries finish and flush their JSON-RPC replies.
        let (quickReadOnly, longRunning) = drainActiveTasks()
        let bgJobs = drainBackgroundJobs()
        for task in longRunning + bgJobs {
            task.cancel()
        }
        for task in quickReadOnly {
            await task.value
        }
        for task in longRunning + bgJobs {
            await task.value
        }
    }

    /// Processes a single newline-delimited JSON-RPC 2.0 request line and returns the response JSON string,
    /// or `nil` for notifications.
    public func handleLine(_ line: String) async -> String? {
        guard let data = line.data(using: .utf8) else {
            return MCPProtocol.encodeResponse(
                JSONRPCResponse(
                    id: .null,
                    error: JSONRPCError(code: JSONRPCError.parseErrorCode, message: "Invalid UTF-8 input")
                )
            )
        }

        let request: JSONRPCRequest
        do {
            request = try JSONDecoder().decode(JSONRPCRequest.self, from: data)
        } catch {
            return MCPProtocol.encodeResponse(
                JSONRPCResponse(
                    id: .null,
                    error: JSONRPCError(
                        code: JSONRPCError.parseErrorCode,
                        message: "Parse error: \(error.localizedDescription)"
                    )
                )
            )
        }

        if request.method == "notifications/cancelled" {
            _ = handleCancellation(params: request.params)
            return nil
        }

        if request.method == "notifications/initialized" {
            return nil
        }

        return await handleDecodedRequest(request)
    }

    @discardableResult
    public func cancelRequest(_ id: JSONRPCID) -> Bool {
        tasksLock.lock()
        let entry = activeTasks.removeValue(forKey: id)
        tasksLock.unlock()
        guard let entry else { return false }
        entry.task.cancel()
        return true
    }

    private func handleCancellation(params: [String: JSONValue]?) -> Bool {
        guard let rawID = params?["requestId"] else { return false }
        let targetID: JSONRPCID
        switch rawID {
        case .int(let i): targetID = .int(i)
        case .string(let s): targetID = .string(s)
        case .double(let d): targetID = .int(Int(d))
        default: return false
        }
        return cancelRequest(targetID)
    }

    private func registerTask(
        for id: JSONRPCID,
        token: UUID,
        isReadOnly: Bool,
        operation: @escaping @Sendable () async -> Void
    ) {
        tasksLock.lock()
        let task = Task.detached(operation: operation)
        activeTasks[id] = (token: token, isReadOnly: isReadOnly, task: task)
        tasksLock.unlock()
    }

    private func removeTask(for id: JSONRPCID, token: UUID) {
        tasksLock.lock()
        if activeTasks[id]?.token == token {
            activeTasks.removeValue(forKey: id)
        }
        tasksLock.unlock()
    }

    private func drainActiveTasks() -> (quickReadOnly: [Task<Void, Never>], longRunning: [Task<Void, Never>]) {
        tasksLock.lock()
        var quick: [Task<Void, Never>] = []
        var long: [Task<Void, Never>] = []
        for entry in activeTasks.values {
            if entry.isReadOnly {
                quick.append(entry.task)
            } else {
                long.append(entry.task)
            }
        }
        activeTasks.removeAll()
        tasksLock.unlock()
        return (quickReadOnly: quick, longRunning: long)
    }

    private static func isReadOnlyToolCall(params: [String: JSONValue]?) -> Bool {
        guard let name = params?["name"]?.stringValue else { return true }
        let args = params?["arguments"]?.objectValue ?? [:]
        switch name {
        case "xclane_status", "xclane_doctor":
            return true
        case "xclane_lanes", "xclane_slots", "xclane_sim":
            let action = args["action"]?.stringValue ?? "list"
            return action == "list"
        case "xclane_job":
            let action = args["action"]?.stringValue ?? "status"
            return action == "status" || action == "list" || action == "log"
        default:
            return false
        }
    }

    private func handleDecodedRequest(_ request: JSONRPCRequest) async -> String? {
        guard let id = request.id else {
            return nil
        }

        switch request.method {
        case "initialize":
            let requestedVersion = request.params?["protocolVersion"]?.stringValue
            let negotiated = MCPProtocol.negotiateProtocolVersion(requestedVersion)
            let result: JSONValue = .object([
                "protocolVersion": .string(negotiated),
                "capabilities": .object([
                    "tools": .object(["listChanged": .bool(false)])
                ]),
                "serverInfo": .object([
                    "name": .string(serverName),
                    "version": .string(serverVersion),
                ]),
            ])
            return MCPProtocol.encodeResponse(JSONRPCResponse(id: id, result: result))

        case "ping":
            return MCPProtocol.encodeResponse(JSONRPCResponse(id: id, result: .object([:])))

        case "tools/list":
            let result: JSONValue = .object([
                "tools": .array(Self.toolDefinitions())
            ])
            return MCPProtocol.encodeResponse(JSONRPCResponse(id: id, result: result))

        case "tools/call":
            return await processToolsCall(id: id, params: request.params)

        default:
            return MCPProtocol.encodeResponse(
                JSONRPCResponse(
                    id: id,
                    error: JSONRPCError(
                        code: JSONRPCError.methodNotFoundCode,
                        message: "Method not found: \(request.method)"
                    )
                )
            )
        }
    }

    private func processToolsCall(id: JSONRPCID, params: [String: JSONValue]?) async -> String {
        guard let toolName = params?["name"]?.stringValue else {
            return MCPProtocol.encodeResponse(
                JSONRPCResponse(
                    id: id,
                    error: JSONRPCError(
                        code: JSONRPCError.invalidParamsCode,
                        message: "Missing required parameter 'name'"
                    )
                )
            )
        }
        let args = params?["arguments"]?.objectValue ?? [:]
        let progressToken = params?["_meta"]?.objectValue?["progressToken"]
        let result = await dispatchTool(name: toolName, arguments: args, progressToken: progressToken)
        return MCPProtocol.encodeResponse(JSONRPCResponse(id: id, result: result))
    }

    // MARK: - Tool Dispatch

    private func dispatchTool(
        name: String,
        arguments: [String: JSONValue],
        progressToken: JSONValue?,
        forceForeground: Bool = false,
        statusObserver: (@Sendable (String) -> Void)? = nil
    ) async -> JSONValue {
        do {
            let coordinator = try SlotCoordinator.loadDefault(env: env, home: home)
            let cwd = arguments["cwd"]?.stringValue ?? defaultCwd

            let isBackgroundEligible = (name == "xclane_build"
                || name == "xclane_test"
                || name == "xclane_run"
                || ((name == "xclane_lanes" || name == "xclane_slots") && arguments["action"]?.stringValue == "warm"))

            if !forceForeground, isBackgroundEligible {
                let explicitBackground = arguments["background"]?.boolValue
                if explicitBackground == true {
                    let snapshot = startBackgroundJob(name: name, cwd: cwd, arguments: arguments)
                    let envelope = SuccessEnvelope(
                        data: snapshot,
                        summary: "Started background \(name) job \(snapshot.jobId)"
                    )
                    return MCPProtocol.toolResult(text: envelope.jsonString(pretty: true), isError: false)
                }

                let syncTimeout = min(
                    max(0, arguments["syncTimeoutSeconds"]?.intValue ?? defaultSyncTimeoutSeconds),
                    86_400
                )
                if explicitBackground == nil && syncTimeout > 0 {
                    return await runWithAutoBackground(
                        name: name,
                        cwd: cwd,
                        arguments: arguments,
                        syncTimeoutSeconds: syncTimeout,
                        progressToken: progressToken
                    )
                }
            }

            let tracker = ProgressTracker()

            let statusEmitter: @Sendable (String) -> Void = { [weak self] msg in
                self?.writeStderrLine("[xclane] \(msg)")
                statusObserver?(msg)
                if let progressToken {
                    self?.emitProgressNotification(progressToken: progressToken, tracker: tracker, message: msg)
                }
            }

            let heartbeatTask = startHeartbeatTask(
                toolName: name,
                progressToken: progressToken,
                tracker: tracker
            )
            defer { heartbeatTask?.cancel() }

            switch name {
            case "xclane_build":
                return try await handleXcodebuildTool(
                    coordinator: coordinator,
                    cwd: cwd,
                    arguments: arguments,
                    defaultAction: "build",
                    onStatus: statusEmitter
                )
            case "xclane_test":
                return try await handleXcodebuildTool(
                    coordinator: coordinator,
                    cwd: cwd,
                    arguments: arguments,
                    defaultAction: "test",
                    onStatus: statusEmitter
                )
            case "xclane_run":
                return try await handleRunTool(
                    coordinator: coordinator,
                    cwd: cwd,
                    arguments: arguments,
                    onStatus: statusEmitter
                )
            case "xclane_job":
                return try await handleJobTool(coordinator: coordinator, arguments: arguments)
            case "xclane_status":
                let sizes = arguments["sizes"]?.boolValue ?? false
                let report = await coordinator.status(from: cwd, sizes: sizes)
                let storageSuffix = report.storage.map { ", Storage: \($0.totalPhysicalBytes / (1024 * 1024)) MB" } ?? ""
                let summary: String
                if report.repoWorktree == nil {
                    summary = "Permits: \(report.activePermits.count)/\(report.maxConcurrent), GUI: \(report.gui.busy ? "busy" : "idle"), Lanes: N/A (not in a git repo; pass cwd; known repos: \(report.knownRepos?.count ?? 0))\(storageSuffix)"
                } else {
                    summary = "Permits: \(report.activePermits.count)/\(report.maxConcurrent), GUI: \(report.gui.busy ? "busy" : "idle"), Lanes: \(report.slots.count)\(storageSuffix)"
                }
                let envelope = SuccessEnvelope(
                    data: report,
                    summary: summary
                )
                return MCPProtocol.toolResult(text: envelope.jsonString(pretty: true), isError: false)
            case "xclane_lanes", "xclane_slots":
                return try await handleSlotsTool(coordinator: coordinator, cwd: cwd, arguments: arguments, onStatus: statusEmitter)
            case "xclane_sim":
                return try await handleSimTool(coordinator: coordinator, arguments: arguments)
            case "xclane_doctor":
                let checkEnv = arguments["checkEnv"]?.boolValue ?? false
                let profile = arguments["profile"]?.boolValue ?? false
                let report = await coordinator.doctor(from: cwd, checkEnv: checkEnv, profile: profile, rawEnv: env)
                let envelope = SuccessEnvelope(
                    data: report,
                    summary: report.ok ? "All doctor checks passed" : "Some doctor checks reported issues"
                )
                return MCPProtocol.toolResult(text: envelope.jsonString(pretty: true), isError: !report.ok)
            default:
                let err = XCLaneError(.usageError, "Unknown tool: \(name)")
                return MCPProtocol.toolResult(text: err.jsonEnvelope(), isError: true)
            }
        } catch let error as XCLaneError {
            return MCPProtocol.toolResult(text: error.jsonEnvelope(), isError: true)
        } catch {
            let err = XCLaneError(.internalError, error.localizedDescription)
            return MCPProtocol.toolResult(text: err.jsonEnvelope(), isError: true)
        }
    }

    private func handleXcodebuildTool(
        coordinator: SlotCoordinator,
        cwd: String,
        arguments: [String: JSONValue],
        defaultAction: String,
        onStatus: @escaping @Sendable (String) -> Void
    ) async throws -> JSONValue {
        var args: [String] = []
        if let project = arguments["project"]?.stringValue {
            args.append(contentsOf: ["-project", project])
        }
        if let workspace = arguments["workspace"]?.stringValue {
            args.append(contentsOf: ["-workspace", workspace])
        }
        if let scheme = arguments["scheme"]?.stringValue {
            args.append(contentsOf: ["-scheme", scheme])
        }
        if let configuration = arguments["configuration"]?.stringValue {
            args.append(contentsOf: ["-configuration", configuration])
        }
        if let destination = arguments["destination"]?.stringValue {
            args.append(contentsOf: ["-destination", destination])
        }
        if let testPlan = arguments["testPlan"]?.stringValue {
            args.append(contentsOf: ["-testPlan", testPlan])
        }
        if let onlyTesting = arguments["onlyTesting"]?.stringArrayValue {
            for target in onlyTesting {
                args.append("-only-testing:\(target)")
            }
        }
        if let skipTesting = arguments["skipTesting"]?.stringArrayValue {
            for target in skipTesting {
                args.append("-skip-testing:\(target)")
            }
        }
        if let extra = arguments["extraArgs"]?.stringArrayValue {
            args.append(contentsOf: extra)
        }
        if let action = arguments["action"]?.stringValue {
            args.append(action)
        } else {
            let knownActions: Set<String> = [
                "build", "test", "test-without-building", "build-for-testing",
                "archive", "analyze", "install", "clean",
            ]
            if !args.contains(where: { knownActions.contains($0) }) {
                args.append(defaultAction)
            }
        }

        let affectedBase = arguments["affectedBase"]?.stringValue
        let affected = (arguments["affected"]?.boolValue ?? false) || (affectedBase?.isEmpty == false)
        let request = XcodeBuildRunRequest(
            args: args,
            cwd: cwd,
            requestedSlot: arguments["lane"]?.intValue ?? arguments["slot"]?.intValue,
            waitSeconds: arguments["waitSeconds"]?.intValue,
            noYield: arguments["noYield"]?.boolValue ?? false,
            noCache: arguments["noCache"]?.boolValue ?? false,
            forceCache: arguments["cache"]?.boolValue ?? false,
            enableIndexStore: arguments["indexStore"]?.boolValue,
            noSharedSDKCaches: arguments["noSharedSDKCaches"]?.boolValue ?? false,
            fastAgent: arguments["fastAgent"]?.boolValue,
            affected: affected,
            affectedBase: affectedBase,
            simSlot: arguments["simLane"]?.boolValue ?? arguments["simSlot"]?.boolValue,
            simDevice: arguments["simDevice"]?.stringValue,
            simOS: arguments["simOS"]?.stringValue,
            shards: arguments["shards"]?.intValue,
            productsDir: arguments["productsDir"]?.stringValue,
            stallTimeoutSeconds: arguments["stallTimeoutSeconds"]?.intValue,
            rawEnv: env
        )

        let summary = try await coordinator.runXcodebuild(
            request,
            onStdout: { _ in },
            onStderr: { _ in },
            onStatus: onStatus
        )

        let envelope = SuccessEnvelope(
            ok: summary.ok,
            data: summary,
            summary: summary.ok
                ? "xcodebuild \(defaultAction) succeeded on lane \(summary.slot) in \(String(format: "%.1fs", summary.durationSeconds))"
                : "xcodebuild \(defaultAction) failed (exit \(summary.exitCode)) with \(summary.errors.count) error(s)"
        )
        return MCPProtocol.toolResult(text: envelope.jsonString(pretty: true), isError: !summary.ok)
    }

    private func handleRunTool(
        coordinator: SlotCoordinator,
        cwd: String,
        arguments: [String: JSONValue],
        onStatus: @escaping @Sendable (String) -> Void
    ) async throws -> JSONValue {
        guard let command = arguments["command"]?.stringArrayValue, !command.isEmpty else {
            throw XCLaneError(.usageError, "`xclane_run` requires a non-empty `command` string array")
        }

        let request = CommandRunRequest(
            command: command,
            cwd: cwd,
            requestedSlot: arguments["lane"]?.intValue ?? arguments["slot"]?.intValue,
            waitSeconds: arguments["waitSeconds"]?.intValue,
            noYield: arguments["noYield"]?.boolValue ?? false,
            noCache: arguments["noCache"]?.boolValue ?? false,
            stallTimeoutSeconds: arguments["stallTimeoutSeconds"]?.intValue,
            rawEnv: env
        )

        let summary = try await coordinator.runCommand(
            request,
            onStdout: { _ in },
            onStderr: { _ in },
            onStatus: onStatus
        )
        let envelope = SuccessEnvelope(
            ok: summary.ok,
            data: summary,
            summary: summary.ok
                ? "Command succeeded on lane \(summary.slot)"
                : "Command failed (exit \(summary.exitCode))"
        )
        return MCPProtocol.toolResult(text: envelope.jsonString(pretty: true), isError: !summary.ok)
    }

    private func handleSlotsTool(
        coordinator: SlotCoordinator,
        cwd: String,
        arguments: [String: JSONValue],
        onStatus: @escaping @Sendable (String) -> Void
    ) async throws -> JSONValue {
        let action = arguments["action"]?.stringValue ?? "list"
        switch action {
        case "list":
            let sizes = arguments["sizes"]?.boolValue ?? false
            let slots = try coordinator.listSlots(from: cwd, sizes: sizes)
            let envelope = SuccessEnvelope(data: slots, summary: "\(slots.count) lane(s)")
            return MCPProtocol.toolResult(text: envelope.jsonString(pretty: true), isError: false)
        case "remove":
            let removed = try coordinator.removeSlots(
                from: cwd,
                slotNumber: arguments["lane"]?.intValue ?? arguments["slot"]?.intValue,
                all: arguments["all"]?.boolValue ?? false,
                confirmed: arguments["confirm"]?.boolValue ?? false
            )
            let envelope = SuccessEnvelope(data: removed, summary: "Removed lane(s): \(removed)")
            return MCPProtocol.toolResult(text: envelope.jsonString(pretty: true), isError: false)
        case "prune":
            let report = Housekeeping.sweepIfDue(root: coordinator.root, config: coordinator.config, force: true)
                ?? HousekeepingReport()
            let before = Housekeeping.formatByteSize(report.compilationCacheBytesBefore)
            let after = Housekeeping.formatByteSize(report.compilationCacheBytesAfter)
            let envelope = SuccessEnvelope(
                data: report,
                summary: "Housekeeping sweep complete (compilation cache: \(before) -> \(after))"
            )
            return MCPProtocol.toolResult(text: envelope.jsonString(pretty: true), isError: false)
        case "warm":
            var explicitArgs: [String] = []
            if let project = arguments["project"]?.stringValue {
                explicitArgs.append(contentsOf: ["-project", project])
            }
            if let workspace = arguments["workspace"]?.stringValue {
                explicitArgs.append(contentsOf: ["-workspace", workspace])
            }
            if let scheme = arguments["scheme"]?.stringValue {
                explicitArgs.append(contentsOf: ["-scheme", scheme])
            }
            if let configuration = arguments["configuration"]?.stringValue {
                explicitArgs.append(contentsOf: ["-configuration", configuration])
            }
            if let destination = arguments["destination"]?.stringValue {
                explicitArgs.append(contentsOf: ["-destination", destination])
            }
            if let extra = arguments["extraArgs"]?.stringArrayValue {
                explicitArgs.append(contentsOf: extra)
            }
            if !explicitArgs.isEmpty {
                let knownActions: Set<String> = [
                    "build", "test", "test-without-building", "build-for-testing",
                    "archive", "analyze", "install", "clean",
                ]
                if !explicitArgs.contains(where: { knownActions.contains($0) }) {
                    explicitArgs.append("build")
                }
            }
            let warmReq = SlotWarmRequest(
                cwd: cwd,
                slot: arguments["lane"]?.intValue ?? arguments["slot"]?.intValue,
                count: arguments["count"]?.intValue,
                all: arguments["all"]?.boolValue ?? false,
                force: arguments["force"]?.boolValue ?? false,
                ifIdle: arguments["ifIdle"]?.boolValue ?? false,
                lowPriority: arguments["lowPriority"]?.boolValue ?? true,
                waitSeconds: arguments["waitSeconds"]?.intValue,
                noYield: arguments["noYield"]?.boolValue ?? false,
                noCache: arguments["noCache"]?.boolValue ?? false,
                forceCache: arguments["cache"]?.boolValue ?? false,
                enableIndexStore: arguments["indexStore"]?.boolValue,
                noSharedSDKCaches: arguments["noSharedSDKCaches"]?.boolValue ?? false,
                fastAgent: arguments["fastAgent"]?.boolValue,
                stallTimeoutSeconds: arguments["stallTimeoutSeconds"]?.intValue,
                explicitArgs: explicitArgs,
                rawEnv: env
            )
            let report = try await coordinator.warmSlots(warmReq, onStatus: onStatus)
            let warmedCount = report.entries.filter { $0.status == "warmed" }.count
            let summaryText: String
            if let skipped = report.skippedReason, report.entries.isEmpty {
                summaryText = "Lane warming skipped (\(skipped))"
            } else {
                summaryText = report.ok ? "Warmed \(warmedCount) lane(s)" : "Lane warming finished with errors"
            }
            let envelope = SuccessEnvelope(ok: report.ok, data: report, summary: summaryText)
            return MCPProtocol.toolResult(text: envelope.jsonString(pretty: true), isError: !report.ok)
        default:
            throw XCLaneError(.usageError, "Unknown lanes action: \(action) (expected list, remove, prune, or warm)")
        }
    }

    private func handleSimTool(
        coordinator: SlotCoordinator,
        arguments: [String: JSONValue]
    ) async throws -> JSONValue {
        let pool = SimulatorPool(root: coordinator.root, config: coordinator.config.simPool)
        let action = arguments["action"]?.stringValue ?? "list"
        switch action {
        case "list":
            let sims = try pool.list()
            let envelope = SuccessEnvelope(data: sims, summary: "\(sims.count) managed simulator clone(s)")
            return MCPProtocol.toolResult(text: envelope.jsonString(pretty: true), isError: false)
        case "prune":
            let removed = try pool.prune(idleDays: arguments["idleDays"]?.intValue)
            let envelope = SuccessEnvelope(data: removed, summary: "Pruned \(removed.count) simulator clone(s)")
            return MCPProtocol.toolResult(text: envelope.jsonString(pretty: true), isError: false)
        case "slim":
            let udid = arguments["udid"]?.stringValue
            if let udid {
                try SimulatorPool.validateUDID(udid)
            }
            let results = try pool.slimManagedSimulators(udid: udid)
            let envelope = SuccessEnvelope(
                data: results,
                summary: "Slimmed \(results.count) managed simulator clone(s)"
            )
            return MCPProtocol.toolResult(text: envelope.jsonString(pretty: true), isError: false)
        default:
            throw XCLaneError(.usageError, "Unknown sim action: \(action) (expected list, prune, or slim)")
        }
    }

    private func handleJobTool(
        coordinator: SlotCoordinator,
        arguments: [String: JSONValue]
    ) async throws -> JSONValue {
        let action = arguments["action"]?.stringValue ?? "status"
        switch action {
        case "list":
            let limit = min(max(arguments["limit"]?.intValue ?? 20, 1), 100)
            let entries = listJobEntries(limit: limit)
            let envelope = SuccessEnvelope(data: entries, summary: "\(entries.count) background job(s)")
            return MCPProtocol.toolResult(text: envelope.jsonString(pretty: true), isError: false)
        case "status":
            guard let jobId = arguments["jobId"]?.stringValue, !jobId.isEmpty else {
                throw XCLaneError(.usageError, "`xclane_job` action=status requires `jobId`")
            }
            guard let snapshot = getJobSnapshot(jobId: jobId) else {
                throw XCLaneError(.usageError, "Unknown background jobId: \(jobId)")
            }
            let envelope = SuccessEnvelope(
                data: snapshot,
                summary: "Job \(jobId): \(snapshot.state) (\(String(format: "%.1fs", snapshot.elapsedSeconds)))"
            )
            return MCPProtocol.toolResult(text: envelope.jsonString(pretty: true), isError: false)
        case "log":
            guard let jobId = arguments["jobId"]?.stringValue, !jobId.isEmpty else {
                throw XCLaneError(.usageError, "`xclane_job` action=log requires `jobId`")
            }
            guard let snapshot = getJobSnapshot(jobId: jobId) else {
                throw XCLaneError(.usageError, "Unknown background jobId: \(jobId)")
            }
            guard let rawLogPath = snapshot.logPath, !rawLogPath.isEmpty else {
                throw XCLaneError(.usageError, "No log file recorded yet for job \(jobId)")
            }
            let canonicalRoot = URL(fileURLWithPath: coordinator.root)
                .resolvingSymlinksInPath()
                .standardizedFileURL
                .path
            let canonicalLogURL = URL(fileURLWithPath: rawLogPath)
                .resolvingSymlinksInPath()
                .standardizedFileURL
            let canonicalLogPath = canonicalLogURL.path
            guard canonicalRoot != "/",
                  canonicalLogPath.hasPrefix(canonicalRoot + "/")
            else {
                throw XCLaneError(.usageError, "Job log path is outside xclane root")
            }
            let relativeComponents = canonicalLogPath
                .dropFirst(canonicalRoot.count + 1)
                .split(separator: "/")
            guard relativeComponents.count == 3,
                  relativeComponents[1] == "logs",
                  relativeComponents[2].hasSuffix(".log")
            else {
                throw XCLaneError(.usageError, "Job log path must point to a log file under xclane repo logs/")
            }
            let resourceValues = try? URL(fileURLWithPath: canonicalLogPath)
                .resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard resourceValues?.isSymbolicLink != true,
                  resourceValues?.isRegularFile == true
            else {
                throw XCLaneError(.usageError, "Job log path must be a regular file at \(canonicalLogPath)")
            }
            let grep = arguments["grep"]?.stringValue
            let tailLimit = min(max(arguments["tailLines"]?.intValue ?? 80, 1), 500)
            let streamed = try Self.readTailLines(
                atPath: canonicalLogPath,
                grep: grep,
                tailLimit: tailLimit
            )
            let result = JobLogResult(
                jobId: jobId,
                logPath: canonicalLogPath,
                totalLines: streamed.totalLines,
                returnedLines: streamed.lines.count,
                lines: streamed.lines
            )
            let envelope = SuccessEnvelope(
                data: result,
                summary: "Job \(jobId) log: \(streamed.lines.count) line(s) returned (of \(streamed.totalLines))"
            )
            return MCPProtocol.toolResult(text: envelope.jsonString(pretty: true), isError: false)
        case "wait":
            guard let jobId = arguments["jobId"]?.stringValue, !jobId.isEmpty else {
                throw XCLaneError(.usageError, "`xclane_job` action=wait requires `jobId`")
            }
            let maxWait = min(max(arguments["timeoutSeconds"]?.intValue ?? 30, 1), 120)
            let deadline = ContinuousClock.now + .seconds(maxWait)
            var current: BackgroundJobSnapshot
            while true {
                guard let snap = getJobSnapshot(jobId: jobId) else {
                    throw XCLaneError(.usageError, "Unknown background jobId: \(jobId)")
                }
                current = snap
                if snap.state != "running" || ContinuousClock.now >= deadline || Task.isCancelled {
                    break
                }
                try? await Task.sleep(for: .milliseconds(150))
            }
            let envelope = SuccessEnvelope(
                data: current,
                summary: "Job \(jobId): \(current.state) (\(String(format: "%.1fs", current.elapsedSeconds)))"
            )
            return MCPProtocol.toolResult(text: envelope.jsonString(pretty: true), isError: false)
        case "cancel":
            guard let jobId = arguments["jobId"]?.stringValue, !jobId.isEmpty else {
                throw XCLaneError(.usageError, "`xclane_job` action=cancel requires `jobId`")
            }
            guard let snapshot = cancelJob(jobId: jobId) else {
                throw XCLaneError(.usageError, "Unknown background jobId: \(jobId)")
            }
            let envelope = SuccessEnvelope(
                data: snapshot,
                summary: "Cancelled background job \(jobId)"
            )
            return MCPProtocol.toolResult(text: envelope.jsonString(pretty: true), isError: false)
        default:
            throw XCLaneError(.usageError, "Unknown job action: \(action) (expected status, wait, list, log, or cancel)")
        }
    }

    private enum JobWaitStatus {
        case running
        case completed(JSONValue)
        case cancelled
    }

    private func emitProgressNotification(
        progressToken: JSONValue,
        tracker: ProgressTracker,
        message: String
    ) {
        let step = tracker.next()
        let notif = JSONRPCNotification(
            method: "notifications/progress",
            params: .object([
                "progressToken": progressToken,
                "progress": .int(step),
                "message": .string(message),
            ])
        )
        emitNotification(MCPProtocol.encodeNotification(notif))
    }

    private func startHeartbeatTask(
        toolName: String,
        progressToken: JSONValue?,
        tracker: ProgressTracker,
        attachState: ForegroundAttachState? = nil
    ) -> Task<Void, Never>? {
        let shouldHeartbeat = progressToken != nil
            && (toolName == "xclane_build" || toolName == "xclane_test" || toolName == "xclane_run")
        guard shouldHeartbeat, let progressToken else { return nil }
        let startedAt = ContinuousClock.now
        let interval = progressHeartbeatInterval
        return Task.detached { [weak self] in
            while !Task.isCancelled && !(attachState?.isDetached() ?? false) {
                try? await Task.sleep(for: interval)
                if Task.isCancelled || (attachState?.isDetached() ?? false) { break }
                if let sinceLast = tracker.timeSinceLastEmission(), sinceLast < interval {
                    continue
                }
                let elapsedSec = Int((ContinuousClock.now - startedAt).components.seconds)
                self?.emitProgressNotification(
                    progressToken: progressToken,
                    tracker: tracker,
                    message: "Still running \(toolName) (\(elapsedSec)s)..."
                )
            }
        }
    }

    private func runWithAutoBackground(
        name: String,
        cwd: String,
        arguments: [String: JSONValue],
        syncTimeoutSeconds: Int,
        progressToken: JSONValue?
    ) async -> JSONValue {
        let attachState = ForegroundAttachState()
        let tracker = ProgressTracker()
        let heartbeatTask = startHeartbeatTask(
            toolName: name,
            progressToken: progressToken,
            tracker: tracker,
            attachState: attachState
        )
        defer {
            attachState.detach()
            heartbeatTask?.cancel()
        }

        let snapshot = startBackgroundJob(
            name: name,
            cwd: cwd,
            arguments: arguments,
            statusForwarder: { [weak self] msg in
                guard !attachState.isDetached(), let progressToken else { return }
                self?.emitProgressNotification(progressToken: progressToken, tracker: tracker, message: msg)
            }
        )

        let clampedTimeout = min(max(1, syncTimeoutSeconds), 86_400)
        let deadline = ContinuousClock.now + .seconds(clampedTimeout)
        while true {
            if Task.isCancelled {
                _ = cancelJob(jobId: snapshot.jobId)
                return MCPProtocol.toolResult(
                    text: XCLaneError(.internalError, "Tool call cancelled").jsonEnvelope(),
                    isError: true
                )
            }
            switch getJobWaitStatus(jobId: snapshot.jobId) {
            case .completed(let result):
                return result
            case .cancelled:
                return MCPProtocol.toolResult(
                    text: XCLaneError(.internalError, "Background job \(snapshot.jobId) was cancelled").jsonEnvelope(),
                    isError: true
                )
            case .running:
                break
            }
            if ContinuousClock.now >= deadline {
                break
            }
            try? await Task.sleep(for: .milliseconds(100))
        }

        let current = getJobSnapshot(jobId: snapshot.jobId) ?? snapshot
        let envelope = SuccessEnvelope(
            data: current,
            summary: "Still running after \(clampedTimeout)s — moved to background job \(snapshot.jobId); poll with xclane_job(action: \"wait\", jobId: \"\(snapshot.jobId)\")"
        )
        return MCPProtocol.toolResult(text: envelope.jsonString(pretty: true), isError: false)
    }

    private func startBackgroundJob(
        name: String,
        cwd: String,
        arguments: [String: JSONValue],
        statusForwarder: (@Sendable (String) -> Void)? = nil
    ) -> BackgroundJobSnapshot {
        let jobId = "job-" + UUID().uuidString.prefix(8).lowercased()
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)

        jobsLock.lock()
        let record = BackgroundJobRecord(
            id: jobId,
            tool: name,
            cwd: cwd,
            startedAtEpochMs: nowMs,
            finishedAtEpochMs: nil,
            state: "running",
            recentStatus: ["Started \(name) in background"],
            logPath: nil,
            resultText: nil,
            rawResult: nil,
            isError: false,
            task: nil
        )
        jobs[jobId] = record
        let task = Task.detached { [weak self] in
            guard let self else { return }
            let result = await self.dispatchTool(
                name: name,
                arguments: arguments,
                progressToken: nil,
                forceForeground: true,
                statusObserver: { [weak self] msg in
                    self?.appendJobStatus(jobId: jobId, message: msg)
                    statusForwarder?(msg)
                }
            )
            self.finishJob(jobId: jobId, result: result)
        }
        jobs[jobId]?.task = task
        let snapshot = makeJobSnapshot(jobs[jobId]!, nowMs: nowMs)
        jobsLock.unlock()
        return snapshot
    }

    private func appendJobStatus(jobId: String, message: String) {
        let parsedLogPath = Self.extractLogPath(fromStatusMessage: message)
        jobsLock.lock()
        if var rec = jobs[jobId] {
            rec.recentStatus.append(message)
            if rec.recentStatus.count > 20 {
                rec.recentStatus.removeFirst(rec.recentStatus.count - 20)
            }
            if rec.logPath == nil, let parsedLogPath {
                rec.logPath = parsedLogPath
            }
            jobs[jobId] = rec
        }
        jobsLock.unlock()
    }

    private func finishJob(jobId: String, result: JSONValue) {
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let isErr = result.objectValue?["isError"]?.boolValue ?? false
        var text: String? = nil
        if case .array(let content) = result.objectValue?["content"] {
            text = content.first?.objectValue?["text"]?.stringValue
        }
        let parsedLogPath = Self.extractLogPath(fromResultText: text)

        jobsLock.lock()
        if var rec = jobs[jobId] {
            if rec.state != "cancelled" {
                rec.state = isErr ? "failed" : "completed"
            }
            rec.finishedAtEpochMs = rec.finishedAtEpochMs ?? nowMs
            rec.resultText = text
            rec.rawResult = result
            rec.isError = isErr
            if rec.logPath == nil, let parsedLogPath {
                rec.logPath = parsedLogPath
            }
            rec.task = nil
            jobs[jobId] = rec
        }
        pruneFinishedJobsLocked()
        jobsLock.unlock()
    }

    private func getJobWaitStatus(jobId: String) -> JobWaitStatus {
        jobsLock.lock()
        defer { jobsLock.unlock() }
        guard let rec = jobs[jobId] else { return .cancelled }
        if rec.state == "running" {
            return .running
        }
        if let result = rec.rawResult {
            return .completed(result)
        }
        if rec.state == "cancelled" {
            return .cancelled
        }
        return .running
    }

    private func getJobSnapshot(jobId: String) -> BackgroundJobSnapshot? {
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        jobsLock.lock()
        defer { jobsLock.unlock() }
        guard let rec = jobs[jobId] else { return nil }
        return makeJobSnapshot(rec, nowMs: nowMs)
    }

    private func listJobEntries(limit: Int) -> [BackgroundJobListEntry] {
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        jobsLock.lock()
        defer { jobsLock.unlock() }
        return jobs.values
            .sorted { $0.startedAtEpochMs > $1.startedAtEpochMs }
            .prefix(limit)
            .map { rec in
                let endMs = rec.finishedAtEpochMs ?? nowMs
                let elapsed = max(0.0, Double(endMs - rec.startedAtEpochMs) / 1000.0)
                return BackgroundJobListEntry(
                    jobId: rec.id,
                    tool: rec.tool,
                    cwd: rec.cwd,
                    state: rec.state,
                    startedAtEpochMs: rec.startedAtEpochMs,
                    finishedAtEpochMs: rec.finishedAtEpochMs,
                    elapsedSeconds: elapsed,
                    isError: rec.isError,
                    logPath: rec.logPath,
                    lastStatus: rec.recentStatus.last
                )
            }
    }

    private func pruneFinishedJobsLocked() {
        let finished = jobs.values
            .filter { $0.state != "running" }
            .sorted { ($0.finishedAtEpochMs ?? $0.startedAtEpochMs) > ($1.finishedAtEpochMs ?? $1.startedAtEpochMs) }
        guard finished.count > Self.maxRetainedFinishedJobs else { return }
        for old in finished.dropFirst(Self.maxRetainedFinishedJobs) {
            jobs.removeValue(forKey: old.id)
        }
    }

    private static func readTailLines(
        atPath path: String,
        grep: String?,
        tailLimit: Int
    ) throws(XCLaneError) -> (totalLines: Int, lines: [String]) {
        guard let handle = FileHandle(forReadingAtPath: path) else {
            throw XCLaneError(.usageError, "Could not open log file at \(path)")
        }
        defer { try? handle.close() }

        let activeGrep = (grep?.isEmpty == false) ? grep : nil
        var totalLines = 0
        var ring: [String] = []
        ring.reserveCapacity(tailLimit + 1)
        var pendingBytes = Data()
        let newline: UInt8 = 0x0A
        let carriageReturn: UInt8 = 0x0D

        func processLineBytes(_ lineData: Data) {
            totalLines += 1
            var slice = lineData
            if slice.last == carriageReturn {
                slice = slice.dropLast()
            }
            let line = String(decoding: slice, as: UTF8.self)
            if let activeGrep, !line.localizedCaseInsensitiveContains(activeGrep) {
                return
            }
            ring.append(line)
            if ring.count > tailLimit {
                ring.removeFirst(ring.count - tailLimit)
            }
        }

        while true {
            let chunk: Data
            do {
                chunk = try handle.read(upToCount: 65_536) ?? Data()
            } catch {
                throw XCLaneError(.usageError, "Could not read log file at \(path): \(error.localizedDescription)")
            }
            if chunk.isEmpty {
                break
            }
            pendingBytes.append(chunk)
            var searchStart = pendingBytes.startIndex
            while let nlIndex = pendingBytes[searchStart...].firstIndex(of: newline) {
                processLineBytes(pendingBytes[searchStart..<nlIndex])
                searchStart = pendingBytes.index(after: nlIndex)
            }
            if searchStart > pendingBytes.startIndex {
                pendingBytes.removeSubrange(pendingBytes.startIndex..<searchStart)
            }
        }
        if !pendingBytes.isEmpty {
            processLineBytes(pendingBytes)
        }
        return (totalLines, ring)
    }

    private static func extractLogPath(fromStatusMessage message: String) -> String? {
        let matchedPrefix: String?
        if message.contains(": running xcodebuild (log: ") {
            matchedPrefix = ": running xcodebuild (log: "
        } else if message.contains(": running command (log: ") {
            matchedPrefix = ": running command (log: "
        } else {
            matchedPrefix = nil
        }
        guard let prefix = matchedPrefix,
              let start = message.range(of: prefix)
        else {
            return nil
        }
        let rest = message[start.upperBound...]
        guard let end = rest.lastIndex(of: ")") else { return nil }
        let path = String(rest[..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
        return path.isEmpty ? nil : path
    }

    private static func extractLogPath(fromResultText text: String?) -> String? {
        guard let text,
              let data = text.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let dataObj = json["data"] as? [String: Any],
              let logPath = dataObj["logPath"] as? String,
              !logPath.isEmpty
        else {
            return nil
        }
        return logPath
    }

    private func cancelJob(jobId: String) -> BackgroundJobSnapshot? {
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        jobsLock.lock()
        guard var rec = jobs[jobId] else {
            jobsLock.unlock()
            return nil
        }
        let task = rec.task
        if rec.state == "running" {
            rec.state = "cancelled"
            rec.finishedAtEpochMs = nowMs
            rec.recentStatus.append("Cancelled via xclane_job")
            if rec.recentStatus.count > 20 {
                rec.recentStatus.removeFirst(rec.recentStatus.count - 20)
            }
        }
        rec.task = nil
        jobs[jobId] = rec
        pruneFinishedJobsLocked()
        let snapshot = makeJobSnapshot(rec, nowMs: nowMs)
        jobsLock.unlock()
        task?.cancel()
        return snapshot
    }

    private func drainBackgroundJobs() -> [Task<Void, Never>] {
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        jobsLock.lock()
        defer { jobsLock.unlock() }
        var tasks: [Task<Void, Never>] = []
        for (id, var rec) in jobs {
            if let task = rec.task {
                tasks.append(task)
                rec.task = nil
            }
            if rec.state == "running" {
                rec.state = "cancelled"
                rec.finishedAtEpochMs = nowMs
            }
            jobs[id] = rec
        }
        return tasks
    }

    private func makeJobSnapshot(_ rec: BackgroundJobRecord, nowMs: Int64) -> BackgroundJobSnapshot {
        let endMs = rec.finishedAtEpochMs ?? nowMs
        let elapsed = max(0.0, Double(endMs - rec.startedAtEpochMs) / 1000.0)
        return BackgroundJobSnapshot(
            jobId: rec.id,
            tool: rec.tool,
            cwd: rec.cwd,
            state: rec.state,
            startedAtEpochMs: rec.startedAtEpochMs,
            finishedAtEpochMs: rec.finishedAtEpochMs,
            elapsedSeconds: elapsed,
            recentStatus: rec.recentStatus,
            logPath: rec.logPath,
            isError: rec.isError,
            resultText: rec.resultText
        )
    }

    // MARK: - Tool Schemas

    public static func toolDefinitions() -> [JSONValue] {
        [
            toolDef(
                name: "xclane_build",
                description: "Run an xcodebuild build in a warm synchronized xclane build lane with shared caches and Xcode GUI yield. First cold build warms the lane; subsequent builds across worktrees run incrementally.",
                properties: [
                    "cwd": prop("string", "Working directory inside the target git worktree"),
                    "project": prop("string", "Path to .xcodeproj"),
                    "workspace": prop("string", "Path to .xcworkspace"),
                    "scheme": prop("string", "Xcode scheme name"),
                    "configuration": prop("string", "Build configuration (e.g. Debug, Release)"),
                    "destination": prop("string", "xcodebuild -destination specifier"),
                    "action": prop("string", "xcodebuild action (default: build; e.g. archive, analyze, build-for-testing)"),
                    "extraArgs": arrayProp("Additional xcodebuild arguments"),
                    "lane": prop("integer", "Pin to a specific lane number"),
                    "waitSeconds": prop("integer", "Maximum seconds to wait for GUI yield, permit, or lane"),
                    "stallTimeoutSeconds": prop("integer", "Kill stalled build after N idle seconds (0 disables)"),
                    "noYield": prop("boolean", "Bypass Xcode GUI yield gate"),
                    "cache": prop("boolean", "Enable shared LLVM compilation cache (CAS)"),
                    "noCache": prop("boolean", "Force-disable compilation cache"),
                    "indexStore": prop("boolean", "Keep compiler index store enabled (default false)"),
                    "noSharedSDKCaches": prop("boolean", "Disable shared Apple SDK module and stat caches"),
                    "fastAgent": prop("boolean", "Skip dSYMs, debug dylib, stdlib copy & product validation"),
                    "productsDir": prop("string", "Clone built products and remapped dSYMs to this directory"),
                    "background": prop("boolean", "Run asynchronously in the background and return a jobId immediately (poll with xclane_job). Set false to disable auto-backgrounding"),
                    "syncTimeoutSeconds": prop("integer", "Auto-background after N seconds when background is omitted (default: 90; 0 disables)"),
                ]
            ),
            toolDef(
                name: "xclane_test",
                description: "Run xcodebuild test in a warm xclane build lane with automatic isolated simulator clone leasing and parsed test results.",
                properties: [
                    "cwd": prop("string", "Working directory inside the target git worktree"),
                    "project": prop("string", "Path to .xcodeproj"),
                    "workspace": prop("string", "Path to .xcworkspace"),
                    "scheme": prop("string", "Xcode scheme name"),
                    "configuration": prop("string", "Build configuration"),
                    "destination": prop("string", "xcodebuild -destination specifier"),
                    "testPlan": prop("string", "Xcode test plan name"),
                    "onlyTesting": arrayProp("Test identifiers to include (-only-testing:<id>)"),
                    "skipTesting": arrayProp("Test identifiers to exclude (-skip-testing:<id>)"),
                    "extraArgs": arrayProp("Additional xcodebuild arguments"),
                    "lane": prop("integer", "Pin to a specific lane number"),
                    "waitSeconds": prop("integer", "Maximum seconds to wait for GUI yield, permit, lane, or simulator"),
                    "stallTimeoutSeconds": prop("integer", "Kill stalled test run after N idle seconds (0 disables)"),
                    "simLane": prop("boolean", "Explicitly enable/disable simulator clone leasing"),
                    "simDevice": prop("string", "Override simulator device name"),
                    "simOS": prop("string", "Override simulator OS version"),
                    "shards": prop("integer", "Build once (build-for-testing) and fan tests across N isolated simulator clones in parallel"),
                    "noYield": prop("boolean", "Bypass Xcode GUI yield gate"),
                    "cache": prop("boolean", "Enable shared LLVM compilation cache (CAS)"),
                    "noCache": prop("boolean", "Force-disable compilation cache"),
                    "indexStore": prop("boolean", "Keep compiler index store enabled (default false)"),
                    "noSharedSDKCaches": prop("boolean", "Disable shared Apple SDK module and stat caches"),
                    "fastAgent": prop("boolean", "Skip dSYMs, debug dylib, stdlib copy & product validation"),
                    "affected": prop("boolean", "Run only test targets impacted by git changes (via PIFCache)"),
                    "affectedBase": prop("string", "Compare changes against git ref (implies affected=true)"),
                    "background": prop("boolean", "Run asynchronously in the background and return a jobId immediately (poll with xclane_job). Set false to disable auto-backgrounding"),
                    "syncTimeoutSeconds": prop("integer", "Auto-background after N seconds when background is omitted (default: 90; 0 disables)"),
                ]
            ),
            toolDef(
                name: "xclane_run",
                description: "Run an arbitrary command inside a warm synchronized xclane build lane.",
                properties: [
                    "cwd": prop("string", "Working directory inside the target git worktree"),
                    "command": arrayProp("Command and arguments to execute"),
                    "lane": prop("integer", "Pin to a specific lane number"),
                    "waitSeconds": prop("integer", "Maximum seconds to wait for GUI yield, permit, or lane"),
                    "stallTimeoutSeconds": prop("integer", "Kill stalled command after N idle seconds (0 disables)"),
                    "noYield": prop("boolean", "Bypass Xcode GUI yield gate"),
                    "background": prop("boolean", "Run asynchronously in the background and return a jobId immediately (poll with xclane_job). Set false to disable auto-backgrounding"),
                    "syncTimeoutSeconds": prop("integer", "Auto-background after N seconds when background is omitted (default: 90; 0 disables)"),
                ],
                required: ["command"]
            ),
            toolDef(
                name: "xclane_job",
                description: "Inspect, wait on, list, read logs from, or cancel background jobs launched explicitly or auto-backgrounded from xclane_build, xclane_test, xclane_run, or xclane_lanes(warm).",
                properties: [
                    "action": prop("string", "Action to perform: status, wait, list, log, or cancel (default: status)"),
                    "jobId": prop("string", "Background job ID returned by a background/auto-backgrounded call"),
                    "timeoutSeconds": prop("integer", "Max seconds for action=wait to block before returning current state (1-120, default: 30)"),
                    "limit": prop("integer", "Maximum jobs returned for action=list (1-100, default: 20)"),
                    "tailLines": prop("integer", "Trailing log lines to return for action=log (1-500, default: 80)"),
                    "grep": prop("string", "Case-insensitive substring filter applied before tailing lines for action=log"),
                ]
            ),
            toolDef(
                name: "xclane_status",
                description: "Inspect active machine-wide permits, Xcode GUI yield status, repo build lanes, and managed simulator clones.",
                properties: [
                    "cwd": prop("string", "Working directory to resolve repo lanes"),
                    "sizes": prop("boolean", "Include disk size calculation for each lane"),
                ]
            ),
            toolDef(
                name: "xclane_lanes",
                description: "List, remove, prune, or pre-warm build lanes for a repository.",
                properties: [
                    "cwd": prop("string", "Working directory inside the target git repo"),
                    "action": prop("string", "Action to perform: list, remove, prune, or warm"),
                    "lane": prop("integer", "Lane number to remove (action=remove) or warm (action=warm)"),
                    "count": prop("integer", "Maximum number of lanes to warm (action=warm, default: 1)"),
                    "all": prop("boolean", "Remove all lanes (action=remove) or warm all eligible idle lanes (action=warm)"),
                    "confirm": prop("boolean", "Confirm destructive lane removal"),
                    "sizes": prop("boolean", "Include disk size calculation (action=list)"),
                    "force": prop("boolean", "Re-warm lanes even if already warm at HEAD (action=warm)"),
                    "ifIdle": prop("boolean", "Skip warming if builds or Xcode GUI are active (action=warm)"),
                    "lowPriority": prop("boolean", "Throttle warming CPU/I/O with utility QoS (action=warm, default: true)"),
                    "waitSeconds": prop("integer", "Max seconds to wait for GUI yield/permit/lane (action=warm)"),
                    "stallTimeoutSeconds": prop("integer", "Kill stalled warm build after N idle seconds"),
                    "noYield": prop("boolean", "Bypass Xcode GUI yield gate (action=warm)"),
                    "cache": prop("boolean", "Enable shared LLVM compilation cache (CAS) (action=warm)"),
                    "noCache": prop("boolean", "Force-disable compilation cache (action=warm)"),
                    "indexStore": prop("boolean", "Keep compiler index store enabled when warming (action=warm)"),
                    "noSharedSDKCaches": prop("boolean", "Disable shared Apple SDK module and stat caches when warming (action=warm)"),
                    "fastAgent": prop("boolean", "Enable fast-agent build settings when warming (action=warm)"),
                    "project": prop("string", "Optional .xcodeproj path when overriding replay args (action=warm)"),
                    "workspace": prop("string", "Optional .xcworkspace path when overriding replay args (action=warm)"),
                    "scheme": prop("string", "Optional scheme name when overriding replay args (action=warm)"),
                    "configuration": prop("string", "Optional configuration when overriding replay args (action=warm)"),
                    "destination": prop("string", "Optional destination when overriding replay args (action=warm)"),
                    "extraArgs": arrayProp("Additional xcodebuild arguments for action=warm"),
                    "background": prop("boolean", "Run action=warm asynchronously and return a jobId (poll with xclane_job). Set false to disable auto-backgrounding"),
                    "syncTimeoutSeconds": prop("integer", "Auto-background after N seconds when background is omitted (default: 90; 0 disables)"),
                ]
            ),
            toolDef(
                name: "xclane_sim",
                description: "List, prune, or slim xclane-managed simulator clones.",
                properties: [
                    "action": prop("string", "Action to perform: list, prune, or slim"),
                    "idleDays": prop("integer", "Idle days threshold for prune"),
                    "udid": prop("string", "Managed simulator UDID to slim (action=slim; omit to slim all managed clones)"),
                ]
            ),
            toolDef(
                name: "xclane_doctor",
                description: "Run xclane environment, toolchain, configuration, build-profile, and env-stability diagnostics.",
                properties: [
                    "cwd": prop("string", "Working directory to inspect"),
                    "checkEnv": prop("boolean", "Compare sanitized environment against last build"),
                    "profile": prop("boolean", "Profile latest build.db task timings and .xcbuilddata bloat"),
                ]
            ),
        ]
    }

    private static func toolDef(
        name: String,
        description: String,
        properties: [String: JSONValue],
        required: [String] = []
    ) -> JSONValue {
        var schema: [String: JSONValue] = [
            "type": .string("object"),
            "properties": .object(properties),
        ]
        if !required.isEmpty {
            schema["required"] = .array(required.map { .string($0) })
        }
        return .object([
            "name": .string(name),
            "description": .string(description),
            "inputSchema": .object(schema),
        ])
    }

    private static func prop(_ type: String, _ description: String) -> JSONValue {
        .object([
            "type": .string(type),
            "description": .string(description),
        ])
    }

    private static func arrayProp(_ description: String) -> JSONValue {
        .object([
            "type": .string("array"),
            "items": .object(["type": .string("string")]),
            "description": .string(description),
        ])
    }

    private func emitNotification(_ line: String) {
        if let onNotification {
            onNotification(line)
        } else {
            writeStdoutLine(line)
        }
    }

    private func writeStdoutLine(_ line: String) {
        guard let data = (line + "\n").data(using: .utf8) else { return }
        stdoutLock.lock()
        FileHandle.standardOutput.write(data)
        stdoutLock.unlock()
    }

    private func writeStderrLine(_ line: String) {
        if let data = (line + "\n").data(using: .utf8) {
            FileHandle.standardError.write(data)
        }
    }
}
