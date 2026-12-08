import Darwin
import Foundation
import XCLaneCore
import XCLaneMCP

@main
struct XCLaneCLI {
    static func main() async {
        let code = await run(argv: CommandLine.arguments)
        Darwin.exit(code)
    }

    static func run(argv: [String]) async -> Int32 {
        let wantsJSON = argv.contains("--json")
        do {
            let command = try CLIParser.parse(argv)
            return try await execute(command)
        } catch let error as XCLaneError {
            if wantsJSON {
                writeStdoutLine(error.jsonEnvelope())
            } else {
                writeStderrLine("error [\(error.code.rawValue)]: \(error.message)")
                if let hint = error.hint {
                    writeStderrLine("hint: \(hint)")
                }
            }
            return error.code.exitCode
        } catch {
            let wrapped = XCLaneError(.internalError, error.localizedDescription)
            if wantsJSON {
                writeStdoutLine(wrapped.jsonEnvelope())
            } else {
                writeStderrLine("error: \(error.localizedDescription)")
            }
            return wrapped.code.exitCode
        }
    }

    private static func execute(_ command: CLICommand) async throws -> Int32 {
        let cwd = FileManager.default.currentDirectoryPath
        let env = ProcessInfo.processInfo.environment
        let home = XCLaneLayout.effectiveHome(env: env)

        switch command {
        case .version:
            writeStdoutLine("xclane \(CLIParser.versionString)")
            return 0

        case .help(let topic):
            writeStdoutLine(CLIParser.helpText(topic: topic))
            return 0

        case .commands(let json):
            struct CommandInfo: Codable, Sendable {
                let name: String
                let summary: String
            }
            let list = [
                CommandInfo(name: "xcodebuild", summary: "Run xcodebuild inside a warm synchronized build lane"),
                CommandInfo(name: "run", summary: "Run an arbitrary command inside a warm build lane"),
                CommandInfo(name: "mcp", summary: "Start the built-in stdio MCP JSON-RPC 2.0 server"),
                CommandInfo(name: "status", summary: "Inspect active permits, Xcode GUI status, lanes, and simulators"),
                CommandInfo(name: "lanes", summary: "Manage repository build lanes (list, remove, prune, warm)"),
                CommandInfo(name: "clean", summary: "Clear build lanes, dSYMs, snapshots, simulators, and caches"),
                CommandInfo(name: "bench", summary: "Benchmark plain xcodebuild baseline against warm xclane lanes"),
                CommandInfo(name: "sim", summary: "Manage isolated simulator clones (list, lease, release, prune, slim)"),
                CommandInfo(name: "gui-lock", summary: "Acquire, release, or inspect Xcode GUI yield leases"),
                CommandInfo(name: "doctor", summary: "Check toolchain, config, build DB profile, and env stability"),
                CommandInfo(name: "commands", summary: "List available xclane subcommands"),
                CommandInfo(name: "plugin", summary: "Install or uninstall xclane integrations for Antigravity, Claude Code, and Codex"),
            ]
            if json {
                writeStdoutLine(SuccessEnvelope(data: list, summary: "\(list.count) commands").jsonString())
            } else {
                for item in list {
                    writeStdoutLine("\(item.name.padding(toLength: 12, withPad: " ", startingAt: 0)) \(item.summary)")
                }
            }
            return 0

        case .mcp:
            let server = XCLaneMCPServer(env: env, home: home, defaultCwd: cwd)
            await server.runStdioLoop()
            return 0

        case .xcodebuild(let opts):
            let coordinator = try SlotCoordinator.loadDefault(env: env, home: home)
            let effectiveCwd = resolveDir(opts.fromDir, against: cwd)
            let request = XcodeBuildRunRequest(
                args: opts.xcodebuildArgs,
                cwd: effectiveCwd,
                requestedSlot: opts.slot,
                waitSeconds: opts.waitSeconds,
                noYield: opts.noYield,
                noCache: opts.noCache,
                forceCache: opts.forceCache,
                enableIndexStore: opts.enableIndexStore,
                noSharedSDKCaches: opts.noSharedSDKCaches,
                fastAgent: opts.fastAgent,
                affected: opts.affected,
                affectedBase: opts.affectedBase,
                simSlot: opts.simSlot,
                simDevice: opts.simDevice,
                simOS: opts.simOS,
                shards: opts.shards,
                productsDir: opts.productsDir,
                includeSimulatorDSYMs: opts.includeSimulatorDSYMs,
                stallTimeoutSeconds: opts.stallTimeoutSeconds,
                rawEnv: env
            )
            let suppressOutput = opts.quiet || opts.json || opts.summary
            let summary = try await coordinator.runXcodebuild(
                request,
                onStdout: { data in
                    if !suppressOutput { FileHandle.standardOutput.write(data) }
                },
                onStderr: { data in
                    if !suppressOutput { FileHandle.standardError.write(data) }
                },
                onStatus: { msg in
                    if !opts.quiet { writeStderrLine("[xclane] \(msg)") }
                }
            )
            if opts.json {
                let envelope = SuccessEnvelope(
                    ok: summary.ok,
                    data: summary,
                    summary: summary.ok ? "Build succeeded" : "Build failed (exit \(summary.exitCode))"
                )
                writeStdoutLine(envelope.jsonString())
            } else if opts.summary {
                printCompactSummary(summary)
            }
            return summary.exitCode

        case .run(let opts):
            let coordinator = try SlotCoordinator.loadDefault(env: env, home: home)
            let effectiveCwd = resolveDir(opts.fromDir, against: cwd)
            let request = CommandRunRequest(
                command: opts.command,
                cwd: effectiveCwd,
                requestedSlot: opts.slot,
                waitSeconds: opts.waitSeconds,
                noYield: opts.noYield,
                noCache: opts.noCache,
                stallTimeoutSeconds: opts.stallTimeoutSeconds,
                rawEnv: env
            )
            let suppressOutput = opts.quiet || opts.json
            let summary = try await coordinator.runCommand(
                request,
                onStdout: { data in
                    if !suppressOutput { FileHandle.standardOutput.write(data) }
                },
                onStderr: { data in
                    if !suppressOutput { FileHandle.standardError.write(data) }
                },
                onStatus: { msg in
                    if !opts.quiet { writeStderrLine("[xclane] \(msg)") }
                }
            )
            if opts.json {
                let envelope = SuccessEnvelope(
                    ok: summary.ok,
                    data: summary,
                    summary: summary.ok ? "Command succeeded" : "Command failed (exit \(summary.exitCode))"
                )
                writeStdoutLine(envelope.jsonString())
            }
            return summary.exitCode

        case .status(let fromDir, let json, let sizes):
            let coordinator = try SlotCoordinator.loadDefault(env: env, home: home)
            let effectiveCwd = resolveDir(fromDir, against: cwd)
            let report = await coordinator.status(from: effectiveCwd, sizes: sizes)
            if json {
                writeStdoutLine(
                    SuccessEnvelope(
                        data: report,
                        summary: "Permits: \(report.activePermits.count)/\(report.maxConcurrent), GUI: \(report.gui.busy ? "busy" : "idle")"
                    ).jsonString()
                )
            } else {
                writeStdoutLine("xclane root: \(report.root)")
                writeStdoutLine("permits: \(report.activePermits.count)/\(report.maxConcurrent)")
                writeStdoutLine("xcode gui: \(report.gui.busy ? "busy (\(report.gui.reasons.joined(separator: "; ")))" : "idle")")
                if let wt = report.repoWorktree {
                    writeStdoutLine("repo: \(wt)")
                    for slot in report.slots {
                        writeStdoutLine("  " + formatSlotLine(slot))
                    }
                }
                if !report.simulators.isEmpty {
                    writeStdoutLine("simulators: \(report.simulators.count) managed")
                }
                if let disk = report.diskSpace {
                    writeStdoutLine("disk free: \(Housekeeping.formatByteSize(disk.availableBytes)) (\(String(format: "%.1f%%", disk.freePercent)) of \(Housekeeping.formatByteSize(disk.totalBytes)))")
                }
                for warning in report.warnings {
                    writeStderrLine("[xclane] warning: \(warning)")
                }
                if let storage = report.storage {
                    let mb = { (bytes: Int64) in (bytes + (512 * 1024)) / (1024 * 1024) }
                    var cacheParts = [
                        "compilation=\(mb(storage.compilationCachePhysicalBytes)) MB",
                        "packages=\(mb(storage.packageCachePhysicalBytes)) MB",
                        "sourcePackagesSnapshot=\(mb(storage.sourcePackagesSnapshotPhysicalBytes)) MB",
                        "dsym=\(mb(storage.dsymCachePhysicalBytes)) MB",
                    ]
                    if mb(storage.otherCachePhysicalBytes) > 0 {
                        cacheParts.append("other=\(mb(storage.otherCachePhysicalBytes)) MB")
                    }
                    let laneCasPart = storage.laneCompilationCachePhysicalBytes > 0
                        ? ", laneXcodeCache=\(mb(storage.laneCompilationCachePhysicalBytes)) MB"
                        : ""
                    let clonePart = storage.sharedCloneSavingsBytes > 0
                        ? " (apparent \(mb(storage.totalApparentBytes)) MB; APFS clones save \(mb(storage.sharedCloneSavingsBytes)) MB)"
                        : ""
                    writeStdoutLine(
                        "storage (deduplicated physical): lanes=\(mb(storage.slotsPhysicalBytes)) MB\(laneCasPart), cache=\(mb(storage.cachePhysicalBytes)) MB (\(cacheParts.joined(separator: ", "))), sharedSDK=\(mb(storage.sharedSDKCachePhysicalBytes)) MB, logs=\(mb(storage.logsPhysicalBytes)) MB, simulators=\(mb(storage.simulatorsPhysicalBytes)) MB, total=\(mb(storage.totalPhysicalBytes)) MB\(clonePart)"
                    )
                }
            }
            return 0

        case .slots(let sub):
            let coordinator = try SlotCoordinator.loadDefault(env: env, home: home)
            switch sub {
            case .list(let fromDir, let json, let sizes):
                let effectiveCwd = resolveDir(fromDir, against: cwd)
                let slots = try coordinator.listSlots(from: effectiveCwd, sizes: sizes)
                if json {
                    writeStdoutLine(SuccessEnvelope(data: slots, summary: "\(slots.count) lane(s)").jsonString())
                } else {
                    for slot in slots {
                        writeStdoutLine(formatSlotLine(slot))
                    }
                }
                return 0
            case .remove(let fromDir, let slotNumber, let all, let yes, let json):
                let effectiveCwd = resolveDir(fromDir, against: cwd)
                let removed = try coordinator.removeSlots(
                    from: effectiveCwd,
                    slotNumber: slotNumber,
                    all: all,
                    confirmed: yes
                )
                if json {
                    writeStdoutLine(SuccessEnvelope(data: removed, summary: "Removed lanes: \(removed)").jsonString())
                } else {
                    writeStdoutLine("Removed lane(s): \(removed.map(String.init).joined(separator: ", "))")
                }
                return 0
            case .prune(let json):
                let report = Housekeeping.sweepIfDue(root: coordinator.root, config: coordinator.config, force: true)
                    ?? HousekeepingReport()
                if json {
                    writeStdoutLine(SuccessEnvelope(data: report, summary: "Prune complete").jsonString())
                } else {
                    writeStdoutLine("Pruned \(report.removedOrphanRepos.count) orphan repo(s), \(report.expiredSlots.count) lane(s), \(report.rotatedLogs) old log(s), \(report.prunedCacheItems) stale cache item(s), \(report.prunedSimulators.count) simulator(s), \(report.prunedSimulatorLocks) orphan sim lock(s), \(report.prunedXCBuildDataCount) stale .xcbuilddata dir(s) (\(Housekeeping.formatByteSize(report.reclaimedXCBuildDataBytes)))")
                    if report.prunedDSYMCount > 0 {
                        writeStdoutLine("dSYM cache: pruned \(report.prunedDSYMCount) item(s) (\(Housekeeping.formatByteSize(report.reclaimedDSYMBytes)))")
                    }
                    if !report.prunedProductDirs.isEmpty {
                        writeStdoutLine("Stale product dirs: pruned \(report.prunedProductDirs.count) (\(Housekeeping.formatByteSize(report.reclaimedProductDirBytes)))")
                    }
                    if !report.evictedStorageLimitSlots.isEmpty {
                        writeStdoutLine("Storage limit evictions: cleared DerivedData on \(report.evictedStorageLimitSlots.joined(separator: ", ")) (\(Housekeeping.formatByteSize(report.reclaimedStorageLimitBytes)))")
                    }
                    if !report.releasedOrphanSlots.isEmpty || !report.prunedDerivedDataSlots.isEmpty {
                        writeStdoutLine("Orphan-worktree lanes: detached \(report.releasedOrphanSlots.count), cleared DerivedData on \(report.prunedDerivedDataSlots.count)")
                    }
                    let resetTag = report.compilationCacheReset ? " [RESET]" : ""
                    writeStdoutLine("Compilation cache: \(Housekeeping.formatByteSize(report.compilationCacheBytesBefore)) -> \(Housekeeping.formatByteSize(report.compilationCacheBytesAfter)) (limit: \(coordinator.config.compilationCacheLimitMB) MB/repo)\(resetTag)")
                    if report.laneCompilationCacheBytesBefore > 0 || report.laneCompilationCacheBytesAfter > 0 {
                        let laneResetTag = report.laneCompilationCacheReset ? " [RESET]" : ""
                        let perLaneLimit = SharedCacheManager.perLaneCompilationCacheLimitMB(config: coordinator.config)
                        writeStdoutLine("Lane Xcode compilation cache: \(Housekeeping.formatByteSize(report.laneCompilationCacheBytesBefore)) -> \(Housekeeping.formatByteSize(report.laneCompilationCacheBytesAfter)) (limit: \(perLaneLimit) MB/lane)\(laneResetTag)")
                    }
                    if !report.keptItems.isEmpty {
                        writeStdoutLine("Kept:")
                        for item in report.keptItems {
                            writeStdoutLine("  - \(item.label) (\(Housekeeping.formatByteSize(item.bytes))): \(item.reason)")
                        }
                    }
                    if let warn = report.diskSpace?.lowDiskWarning {
                        writeStderrLine("[xclane] warning: \(warn)")
                    }
                }
                return 0
            case .warm(let opts):
                let effectiveCwd = resolveDir(opts.fromDir, against: cwd)
                if opts.background {
                    let repo = try GitClient.resolveRepo(from: effectiveCwd, root: coordinator.root)
                    try FileManager.default.createDirectory(atPath: repo.logsDir, withIntermediateDirectories: true)
                    let ts = Int64(Date().timeIntervalSince1970 * 1000)
                    let logPath = URL(fileURLWithPath: repo.logsDir)
                        .appendingPathComponent("\(ts)-warm.log")
                        .path
                    FileManager.default.createFile(atPath: logPath, contents: nil)
                    guard let logHandle = FileHandle(forWritingAtPath: logPath) else {
                        throw XCLaneError(.internalError, "Could not open background warm log at \(logPath)")
                    }
                    defer { try? logHandle.close() }

                    var childArgs = ["lanes", "warm", "--from", effectiveCwd]
                    if let slot = opts.slot { childArgs += ["--lane", "\(slot)"] }
                    if let count = opts.count { childArgs += ["--count", "\(count)"] }
                    if opts.all { childArgs.append("--all") }
                    if opts.force { childArgs.append("--force") }
                    if opts.ifIdle { childArgs.append("--if-idle") }
                    childArgs.append(opts.lowPriority ? "--low-priority" : "--normal-priority")
                    if opts.forceCache { childArgs.append("--cache") }
                    if opts.noCache { childArgs.append("--no-cache") }
                    if let idx = opts.enableIndexStore {
                        childArgs.append(idx ? "--index-store" : "--no-index-store")
                    }
                    if opts.noSharedSDKCaches { childArgs.append("--no-shared-sdk-caches") }
                    if let fast = opts.fastAgent {
                        childArgs.append(fast ? "--fast-agent" : "--no-fast-agent")
                    }
                    if let wait = opts.waitSeconds { childArgs += ["--wait", "\(wait)"] }
                    if opts.noYield { childArgs.append("--no-yield") }
                    if let stall = opts.stallTimeoutSeconds { childArgs += ["--stall-timeout", "\(stall)"] }
                    if opts.quiet { childArgs.append("--quiet") }
                    if !opts.xcodebuildArgs.isEmpty {
                        childArgs.append("--")
                        childArgs.append(contentsOf: opts.xcodebuildArgs)
                    }

                    let proc = Process()
                    proc.executableURL = URL(fileURLWithPath: resolveCurrentExecutablePath(env: env))
                    proc.arguments = childArgs
                    proc.currentDirectoryURL = URL(fileURLWithPath: effectiveCwd)
                    proc.environment = env
                    proc.standardInput = FileHandle.nullDevice
                    proc.standardOutput = logHandle
                    proc.standardError = logHandle
                    try proc.run()

                    struct BackgroundWarmInfo: Codable, Sendable {
                        let background: Bool
                        let pid: Int32
                        let logPath: String
                    }
                    let info = BackgroundWarmInfo(
                        background: true,
                        pid: proc.processIdentifier,
                        logPath: logPath
                    )
                    if opts.json {
                        writeStdoutLine(
                            SuccessEnvelope(
                                data: info,
                                summary: "Started background lane warming (pid \(info.pid))"
                            ).jsonString()
                        )
                    } else {
                        writeStdoutLine("Started background lane warming (pid=\(info.pid), log=\(logPath))")
                    }
                    return 0
                }

                let warmReq = SlotWarmRequest(
                    cwd: effectiveCwd,
                    slot: opts.slot,
                    count: opts.count,
                    all: opts.all,
                    force: opts.force,
                    ifIdle: opts.ifIdle,
                    lowPriority: opts.lowPriority,
                    waitSeconds: opts.waitSeconds,
                    noYield: opts.noYield,
                    noCache: opts.noCache,
                    forceCache: opts.forceCache,
                    enableIndexStore: opts.enableIndexStore,
                    noSharedSDKCaches: opts.noSharedSDKCaches,
                    fastAgent: opts.fastAgent,
                    stallTimeoutSeconds: opts.stallTimeoutSeconds,
                    explicitArgs: opts.xcodebuildArgs,
                    rawEnv: env
                )
                let report = try await coordinator.warmSlots(
                    warmReq,
                    onStatus: { msg in
                        if !opts.quiet { writeStderrLine("[xclane] \(msg)") }
                    }
                )
                if opts.json {
                    let summaryText: String
                    if let skipped = report.skippedReason, report.entries.isEmpty {
                        summaryText = "Lane warming skipped (\(skipped))"
                    } else {
                        let warmedCount = report.entries.filter { $0.status == "warmed" }.count
                        summaryText = report.ok
                            ? "Warmed \(warmedCount) lane(s)"
                            : "Lane warming finished with errors"
                    }
                    writeStdoutLine(
                        SuccessEnvelope(
                            ok: report.ok,
                            data: report,
                            summary: summaryText
                        ).jsonString()
                    )
                } else {
                    if let skipped = report.skippedReason, report.entries.isEmpty {
                        writeStdoutLine("Lane warming skipped (\(skipped))")
                    } else {
                        for entry in report.entries {
                            let errSuffix = entry.error.map { " error=\($0)" } ?? ""
                            writeStdoutLine("lane \(entry.slot): \(entry.status) (\(String(format: "%.2fs", entry.durationSeconds)))\(errSuffix)")
                        }
                    }
                }
                return report.ok ? 0 : 1
            }

        case .clean(let opts):
            let coordinator = try SlotCoordinator.loadDefault(env: env, home: home)
            let effectiveCwd = resolveDir(opts.fromDir, against: cwd)
            let effectiveRepo = opts.repoDir.map { resolveDir($0, against: cwd) }
            let report = try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    do {
                        let res = try Cleaner.clean(
                            root: coordinator.root,
                            config: coordinator.config,
                            cwd: effectiveCwd,
                            repoDir: effectiveRepo,
                            all: opts.all,
                            keepShared: opts.keepShared,
                            confirmed: opts.yes,
                            force: opts.force
                        )
                        continuation.resume(returning: res)
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
            if opts.json {
                writeStdoutLine(
                    SuccessEnvelope(
                        data: report,
                        summary: "Cleaned \(report.removedLanes) lane(s); freed \(Housekeeping.formatByteSize(report.measuredFreedBytes)) (measured)"
                    ).jsonString()
                )
            } else {
                writeStdoutLine("Clean complete (scope=\(report.scope)):")
                writeStdoutLine("  removed repos:      \(report.removedRepos.isEmpty ? "0" : report.removedRepos.joined(separator: ", "))")
                writeStdoutLine("  removed lanes:      \(report.removedLanes)")
                writeStdoutLine("  removed simulators: \(report.removedSimulators.count)")
                writeStdoutLine("  removed caches:     \(report.removedCaches.isEmpty ? "none" : report.removedCaches.joined(separator: ", "))")
                writeStdoutLine("  freed (measured):   \(Housekeeping.formatByteSize(report.measuredFreedBytes)) (estimated: \(Housekeeping.formatByteSize(report.estimatedRemovedBytes)))")
            }
            return 0

        case .bench(let opts):
            let coordinator = try SlotCoordinator.loadDefault(env: env, home: home)
            let effectiveCwd = resolveDir(opts.fromDir, against: cwd)
            let report = try await BenchmarkRunner.run(
                coordinator: coordinator,
                cwd: effectiveCwd,
                xcodebuildArgs: opts.xcodebuildArgs,
                noYield: opts.noYield,
                fastAgent: opts.fastAgent,
                forceCache: opts.forceCache,
                noCache: opts.noCache,
                keepTemp: opts.keepTemp,
                rawEnv: env,
                onStatus: { msg in
                    if !opts.quiet { writeStderrLine("[xclane] \(msg)") }
                }
            )
            if opts.json {
                let sCold = report.speedupOverPlainCold.map { String(format: "%.2fx", $0) } ?? "-"
                writeStdoutLine(
                    SuccessEnvelope(
                        ok: report.ok,
                        data: report,
                        summary: "Benchmark complete (warm speedup vs plain cold: \(sCold))"
                    ).jsonString()
                )
            } else {
                writeStdoutLine("Benchmark (\(report.worktree)):")
                for c in report.cases {
                    let laneLabel = c.lane.map { "lane \($0)" } ?? "plain"
                    writeStdoutLine("  \(c.name.padding(toLength: 14, withPad: " ", startingAt: 0)) \(String(format: "%7.2fs", c.durationSeconds))  exit=\(c.exitCode)  \(laneLabel)  swift=\(c.compiledSwiftFiles)")
                }
                if let s = report.speedupOverPlainCold {
                    writeStdoutLine(String(format: "Speedup vs plain cold: %.2fx", s))
                }
                if let sNoop = report.speedupNoop {
                    writeStdoutLine(String(format: "No-op ratio (plain/xclane): %.2fx", sNoop))
                }
                if let td = report.tempDir {
                    writeStdoutLine("Kept temp DerivedData: \(td)")
                }
            }
            return report.ok ? 0 : 1

        case .sim(let sub):
            let coordinator = try SlotCoordinator.loadDefault(env: env, home: home)
            let pool = SimulatorPool(root: coordinator.root, config: coordinator.config.simPool)
            switch sub {
            case .list(let json):
                let sims = try pool.list()
                if json {
                    writeStdoutLine(SuccessEnvelope(data: sims, summary: "\(sims.count) simulator(s)").jsonString())
                } else if sims.isEmpty {
                    writeStdoutLine("No managed simulator clones.")
                } else {
                    for sim in sims {
                        writeStdoutLine("\(sim.udid)  \(sim.name)  [\(sim.busy ? "BUSY" : "idle")]")
                    }
                }
                return 0
            case .lease(let device, let osVersion, let waitSeconds, let json):
                let deviceName = device ?? coordinator.config.simPool.defaultDeviceName
                let lease = try await pool.lease(
                    deviceName: deviceName,
                    osVersion: osVersion,
                    label: "cli-lease",
                    waitSeconds: waitSeconds ?? coordinator.config.waitSeconds
                )
                defer { lease.release() }
                struct LeaseInfo: Codable, Sendable {
                    let udid: String
                    let name: String
                    let runtimeIdentifier: String
                }
                let info = LeaseInfo(udid: lease.udid, name: lease.name, runtimeIdentifier: lease.runtimeIdentifier)
                if json {
                    writeStdoutLine(SuccessEnvelope(data: info, summary: "Leased \(lease.name)").jsonString())
                } else {
                    writeStdoutLine("\(lease.udid) \(lease.name)")
                }
                return 0
            case .release(let udid, let json):
                try SimulatorPool.validateUDID(udid)
                // Kernel locks are owned by live processes; releasing by UDID removes stale owner metadata if unlocked.
                let lp = pool.lockPath(for: udid)
                let op = pool.ownerPath(for: udid)
                let stillHeld = KernelLock.isHeld(lockPath: lp)
                if !stillHeld {
                    try? FileManager.default.removeItem(atPath: op)
                }
                struct ReleaseInfo: Codable, Sendable {
                    let udid: String
                    let released: Bool
                }
                let info = ReleaseInfo(udid: udid, released: !stillHeld)
                if json {
                    writeStdoutLine(SuccessEnvelope(data: info, summary: stillHeld ? "Simulator lock held by active process" : "Released").jsonString())
                } else {
                    writeStdoutLine(stillHeld ? "Simulator \(udid) is still held by an active process" : "Released \(udid)")
                }
                return 0
            case .prune(let idleDays, let json):
                let removed = try pool.prune(idleDays: idleDays)
                if json {
                    writeStdoutLine(SuccessEnvelope(data: removed, summary: "Pruned \(removed.count) simulator(s)").jsonString())
                } else {
                    writeStdoutLine("Pruned \(removed.count) simulator clone(s)")
                }
                return 0
            case .slim(let udid, _, let json):
                if let udid {
                    try SimulatorPool.validateUDID(udid)
                }
                let results = try pool.slimManagedSimulators(udid: udid)
                if json {
                    writeStdoutLine(
                        SuccessEnvelope(
                            data: results,
                            summary: "Slimmed \(results.count) managed simulator clone(s)"
                        ).jsonString()
                    )
                } else if results.isEmpty {
                    writeStdoutLine("No managed simulator clones found to slim.")
                } else {
                    for res in results {
                        writeStdoutLine("\(res.name) (\(res.udid)): disabled \(res.disabledCount) service(s) (failed=\(res.failedCount))")
                    }
                }
                return 0
            }

        case .guiLock(let sub):
            let coordinator = try SlotCoordinator.loadDefault(env: env, home: home)
            switch sub {
            case .acquire(let id, let label, let ttlSeconds, let json):
                let lease = try XcodeGUIWatcher.acquireLease(
                    root: coordinator.root,
                    reason: label,
                    timeoutSeconds: ttlSeconds ?? coordinator.config.guiLeaseTimeoutSeconds,
                    id: id
                )
                if json {
                    writeStdoutLine(SuccessEnvelope(data: lease, summary: "Acquired GUI lease \(lease.id)").jsonString())
                } else {
                    writeStdoutLine("Acquired GUI lease \(lease.id) (\(lease.reason))")
                }
                return 0
            case .release(let id, let json):
                let count = try XcodeGUIWatcher.releaseLease(root: coordinator.root, id: id)
                struct ReleaseResult: Codable, Sendable {
                    let id: String
                    let removed: Int
                }
                let res = ReleaseResult(id: id, removed: count)
                if json {
                    writeStdoutLine(SuccessEnvelope(data: res, summary: "Released \(count) lease(s)").jsonString())
                } else {
                    writeStdoutLine("Released GUI lease \(id) (removed: \(count))")
                }
                return 0
            case .status(let json):
                let watcher = XcodeGUIWatcher(root: coordinator.root, config: coordinator.config)
                let status = await watcher.status(sampleProcessCPU: false)
                if json {
                    writeStdoutLine(SuccessEnvelope(data: status, summary: status.busy ? "Xcode GUI busy" : "Xcode GUI idle").jsonString())
                } else {
                    writeStdoutLine(status.busy ? "Xcode GUI busy: \(status.reasons.joined(separator: "; "))" : "Xcode GUI idle")
                }
                return 0
            }

        case .doctor(let fromDir, let json, let checkEnv, let profile):
            let coordinator = try SlotCoordinator.loadDefault(env: env, home: home)
            let effectiveCwd = resolveDir(fromDir, against: cwd)
            let report = await coordinator.doctor(
                from: effectiveCwd,
                checkEnv: checkEnv,
                profile: profile,
                rawEnv: env
            )
            if json {
                writeStdoutLine(SuccessEnvelope(data: report, summary: report.ok ? "All checks passed" : "Issues found").jsonString())
            } else {
                writeStdoutLine("Config: \(report.configPath)")
                writeStdoutLine("Root:   \(report.root)")
                for check in report.checks {
                    writeStdoutLine("  [\(check.ok ? "OK" : "FAIL")] \(check.name): \(check.detail)")
                }
                if let prof = report.profile {
                    writeStdoutLine("")
                    writeStdoutLine("Build profile (lane \(prof.slot)):")
                    writeStdoutLine("  build.db:    \(Housekeeping.formatByteSize(prof.buildDbSizeBytes)) (iteration=\(prof.iteration), rules=\(prof.totalRules), tasksInIter=\(prof.tasksInLatestIteration))")
                    writeStdoutLine("  XCBuildData: \(prof.xcbuilddataCount) dir(s), total=\(Housekeeping.formatByteSize(prof.xcbuilddataTotalBytes)), reclaimable=\(Housekeeping.formatByteSize(prof.reclaimableXCBuildDataBytes))")
                    if !prof.topSlowestTasks.isEmpty {
                        writeStdoutLine("  slowest tasks:")
                        for task in prof.topSlowestTasks.prefix(10) {
                            writeStdoutLine("    \(String(format: "%6.2fs", task.durationSeconds))  \(task.task)")
                        }
                    }
                    if !prof.recommendations.isEmpty {
                        writeStdoutLine("  recommendations:")
                        for rec in prof.recommendations {
                            writeStdoutLine("    - \(rec)")
                        }
                    }
                }
            }
            return report.ok ? 0 : 1

        case .plugin(let sub):
            switch sub {
            case .install(let sourceDir, let binaryDir, let pluginDir, let client, let skipBinary, let json):
                return try installPlugin(
                    sourceDir: sourceDir,
                    binaryDir: binaryDir,
                    pluginDir: pluginDir,
                    client: client,
                    skipBinary: skipBinary,
                    json: json,
                    home: home,
                    env: env
                )
            case .uninstall(let binaryDir, let pluginDir, let client, let removeBinary, let json):
                return try uninstallPlugin(
                    binaryDir: binaryDir,
                    pluginDir: pluginDir,
                    client: client,
                    removeBinary: removeBinary,
                    json: json,
                    home: home,
                    env: env
                )
            }
        }
    }

    private struct PluginSource {
        let path: String
        let label: String
        let tempDirToCleanup: String?
    }

    private static func installPlugin(
        sourceDir: String?,
        binaryDir: String?,
        pluginDir: String?,
        client: PluginClient,
        skipBinary: Bool,
        json: Bool,
        home: String,
        env: [String: String]
    ) throws(XCLaneError) -> Int32 {
        let fm = FileManager.default
        let pluginSource = try resolvePluginSource(override: sourceDir, home: home, env: env)
        defer {
            if let tempDir = pluginSource.tempDirToCleanup {
                try? fm.removeItem(atPath: tempDir)
            }
        }

        let currentExe = resolveCurrentExecutablePath(env: env)
        let homebrewBin = homebrewStableExecutablePath(currentExe: currentExe, fileManager: fm)

        var installedBinaryPath: String?
        if !skipBinary && !(binaryDir == nil && homebrewBin != nil) {
            let binDir = binaryDir.map { XCLaneLayout.expandTilde($0, home: home) }
                ?? URL(fileURLWithPath: home).appendingPathComponent(".local/bin").path
            let destBin = URL(fileURLWithPath: binDir).appendingPathComponent("xclane").path
            do {
                try fm.createDirectory(atPath: binDir, withIntermediateDirectories: true)
                if fm.fileExists(atPath: destBin), destBin != currentExe {
                    try fm.removeItem(atPath: destBin)
                }
                if destBin != currentExe {
                    try fm.copyItem(atPath: currentExe, toPath: destBin)
                    _ = Darwin.chmod(destBin, 0o755)
                }
                installedBinaryPath = destBin
            } catch {
                throw XCLaneError(
                    .internalError,
                    "Failed to install xclane binary to \(destBin): \(error.localizedDescription)",
                    details: ["destination": destBin]
                )
            }
        }

        let defaultLocalBin = URL(fileURLWithPath: home).appendingPathComponent(".local/bin/xclane").path
        let mcpCommand = installedBinaryPath
            ?? homebrewBin
            ?? ProcessRunner.resolveExecutable("xclane", env: env)
            ?? (fm.isExecutableFile(atPath: defaultLocalBin) ? defaultLocalBin : nil)
            ?? (fm.isExecutableFile(atPath: currentExe) ? currentExe : nil)
            ?? "xclane"

        let targets: [PluginClient] = (client == .all) ? [.antigravity, .claude, .codex] : [client]
        var installedDestinations: [String: String] = [:]

        for target in targets {
            switch target {
            case .antigravity:
                let dest = try installAntigravityPlugin(
                    sourceDir: pluginSource.path,
                    pluginDir: pluginDir,
                    mcpCommand: mcpCommand,
                    home: home
                )
                installedDestinations["antigravity"] = dest
            case .claude:
                let dest = try installClaudeCodeIntegration(
                    sourceDir: pluginSource.path,
                    mcpCommand: mcpCommand,
                    home: home
                )
                installedDestinations["claude"] = dest
            case .codex:
                let dest = try installCodexIntegration(
                    sourceDir: pluginSource.path,
                    mcpCommand: mcpCommand,
                    home: home
                )
                installedDestinations["codex"] = dest
            case .all:
                break
            }
        }

        let liveMcpPids = runningMcpServerPids()
        let restartHint: String? = liveMcpPids.isEmpty
            ? nil
            : "Detected running `xclane mcp` process(es) (PID \(liveMcpPids.map(String.init).joined(separator: ", "))); restart or reload your MCP client session so the updated xclane binary and tool schemas load."

        struct InstallResult: Codable, Sendable {
            let client: String
            let pluginSource: String
            let pluginDestination: String?
            let destinations: [String: String]
            let binaryPath: String?
            let runningMcpPids: [Int32]?
            let restartHint: String?
        }
        let result = InstallResult(
            client: client.rawValue,
            pluginSource: pluginSource.label,
            pluginDestination: installedDestinations["antigravity"] ?? installedDestinations.values.first,
            destinations: installedDestinations,
            binaryPath: installedBinaryPath,
            runningMcpPids: liveMcpPids.isEmpty ? nil : liveMcpPids,
            restartHint: restartHint
        )
        if json {
            writeStdoutLine(SuccessEnvelope(data: result, summary: "Installed xclane integration (\(client.rawValue))").jsonString())
        } else {
            for (name, dest) in installedDestinations.sorted(by: { $0.key < $1.key }) {
                writeStdoutLine("Installed \(name) integration to \(dest)")
            }
            if let bin = installedBinaryPath {
                writeStdoutLine("Installed binary to \(bin)")
            }
            if let restartHint {
                writeStderrLine("Notice: \(restartHint)")
            }
        }
        return 0
    }

    private static func runningMcpServerPids() -> [Int32] {
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/pgrep"),
              let out = try? ProcessRunner.runSync(
                  executable: "/usr/bin/pgrep",
                  arguments: ["-f", "(^|/)xclane[[:space:]]+mcp([[:space:]]|$)"]
              ),
              out.exitCode == 0
        else {
            return []
        }
        let selfPid = ProcessInfo.processInfo.processIdentifier
        return out.stdout
            .split(whereSeparator: \.isNewline)
            .compactMap { Int32($0.trimmingCharacters(in: .whitespaces)) }
            .filter { $0 != selfPid }
    }

    private static func installAntigravityPlugin(
        sourceDir: String,
        pluginDir: String?,
        mcpCommand: String,
        home: String
    ) throws(XCLaneError) -> String {
        let fm = FileManager.default
        let targetPluginDir = pluginDir.map { XCLaneLayout.expandTilde($0, home: home) }
            ?? URL(fileURLWithPath: home).appendingPathComponent(".gemini/config/plugins/xclane").path

        do {
            let parent = URL(fileURLWithPath: targetPluginDir).deletingLastPathComponent().path
            try fm.createDirectory(atPath: parent, withIntermediateDirectories: true)
            if fm.fileExists(atPath: targetPluginDir) {
                try fm.removeItem(atPath: targetPluginDir)
            }
            try fm.copyItem(atPath: sourceDir, toPath: targetPluginDir)
            let installedHook = URL(fileURLWithPath: targetPluginDir)
                .appendingPathComponent("hooks/xclane-hook.sh")
                .path
            if fm.fileExists(atPath: installedHook) {
                _ = Darwin.chmod(installedHook, 0o755)
            }
        } catch {
            throw XCLaneError(
                .internalError,
                "Failed to install Antigravity plugin to \(targetPluginDir): \(error.localizedDescription)",
                details: ["source": sourceDir, "destination": targetPluginDir]
            )
        }

        let mcpConfigPath = URL(fileURLWithPath: targetPluginDir)
            .appendingPathComponent("mcp_config.json")
            .path
        let mcpPayload: [String: Any] = [
            "mcpServers": [
                "xclane": [
                    "command": mcpCommand,
                    "args": ["mcp"],
                ]
            ]
        ]
        if let data = try? JSONSerialization.data(withJSONObject: mcpPayload, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) {
            try? data.write(to: URL(fileURLWithPath: mcpConfigPath), options: .atomic)
        }
        return targetPluginDir
    }

    private static func installClaudeCodeIntegration(
        sourceDir: String,
        mcpCommand: String,
        home: String
    ) throws(XCLaneError) -> String {
        let claudeDir = URL(fileURLWithPath: home).appendingPathComponent(".claude").path
        let skillDst = URL(fileURLWithPath: claudeDir).appendingPathComponent("skills/xclane/SKILL.md").path
        let hookDst = URL(fileURLWithPath: claudeDir).appendingPathComponent("hooks/xclane-hook.sh").path
        let settingsPath = URL(fileURLWithPath: claudeDir).appendingPathComponent("settings.json").path
        let claudeJSONPath = URL(fileURLWithPath: home).appendingPathComponent(".claude.json").path

        try copySkillAndHook(sourceDir: sourceDir, skillDst: skillDst, hookDst: hookDst)
        try upsertHooksJSON(
            at: settingsPath,
            hookCommand: hookDst,
            shellMatcher: "Bash",
            mcpMatcher: "mcp__xcode__.*",
            wrappedUnderHooksKey: true
        )
        try upsertMCPServersJSON(at: claudeJSONPath, mcpCommand: mcpCommand)
        return claudeDir
    }

    private static func installCodexIntegration(
        sourceDir: String,
        mcpCommand: String,
        home: String
    ) throws(XCLaneError) -> String {
        let codexDir = URL(fileURLWithPath: home).appendingPathComponent(".codex").path
        let skillDst = URL(fileURLWithPath: codexDir).appendingPathComponent("skills/xclane/SKILL.md").path
        let hookDst = URL(fileURLWithPath: codexDir).appendingPathComponent("hooks/xclane-hook.sh").path
        let hooksJSONPath = URL(fileURLWithPath: codexDir).appendingPathComponent("hooks.json").path
        let configTOMLPath = URL(fileURLWithPath: codexDir).appendingPathComponent("config.toml").path

        try copySkillAndHook(sourceDir: sourceDir, skillDst: skillDst, hookDst: hookDst)
        try upsertHooksJSON(
            at: hooksJSONPath,
            hookCommand: hookDst,
            shellMatcher: "Bash|shell|exec_command",
            mcpMatcher: "mcp__xcode__.*",
            wrappedUnderHooksKey: true
        )
        try upsertCodexTOMLMCP(at: configTOMLPath, mcpCommand: mcpCommand)
        return codexDir
    }

    private static func copySkillAndHook(sourceDir: String, skillDst: String, hookDst: String) throws(XCLaneError) {
        let fm = FileManager.default
        let skillSrc = URL(fileURLWithPath: sourceDir).appendingPathComponent("skills/xclane/SKILL.md").path
        let hookSrc = URL(fileURLWithPath: sourceDir).appendingPathComponent("hooks/xclane-hook.sh").path
        do {
            try fm.createDirectory(
                atPath: URL(fileURLWithPath: skillDst).deletingLastPathComponent().path,
                withIntermediateDirectories: true
            )
            if fm.fileExists(atPath: skillDst) { try fm.removeItem(atPath: skillDst) }
            try fm.copyItem(atPath: skillSrc, toPath: skillDst)

            try fm.createDirectory(
                atPath: URL(fileURLWithPath: hookDst).deletingLastPathComponent().path,
                withIntermediateDirectories: true
            )
            if fm.fileExists(atPath: hookDst) { try fm.removeItem(atPath: hookDst) }
            try fm.copyItem(atPath: hookSrc, toPath: hookDst)
            _ = Darwin.chmod(hookDst, 0o755)
        } catch {
            throw XCLaneError(
                .internalError,
                "Failed to copy xclane skill/hook: \(error.localizedDescription)",
                details: ["skill": skillDst, "hook": hookDst]
            )
        }
    }

    private static func stripXCLaneHookEntries(from entries: [[String: Any]]) -> [[String: Any]] {
        entries.filter { entry in
            guard let nested = entry["hooks"] as? [[String: Any]] else { return true }
            return !nested.contains { h in
                (h["command"] as? String)?.contains("xclane-hook.sh") == true
            }
        }
    }

    private static func stripXCLaneCodexSection(from existing: String) -> (keptLines: [String], removed: Bool) {
        var keptLines: [String] = []
        var skipping = false
        var removed = false
        for rawLine in existing.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = String(rawLine)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("[") {
                if trimmed == "[mcp_servers.xclane]" || trimmed.hasPrefix("[mcp_servers.xclane.") {
                    skipping = true
                    removed = true
                    continue
                } else {
                    skipping = false
                }
            }
            if skipping {
                removed = true
            } else {
                keptLines.append(line)
            }
        }
        while let last = keptLines.last, last.trimmingCharacters(in: .whitespaces).isEmpty {
            keptLines.removeLast()
        }
        return (keptLines, removed)
    }

    private static func uninstallPlugin(
        binaryDir: String?,
        pluginDir: String?,
        client: PluginClient,
        removeBinary: Bool,
        json: Bool,
        home: String,
        env: [String: String]
    ) throws(XCLaneError) -> Int32 {
        let fm = FileManager.default
        let targets: [PluginClient] = (client == .all) ? [.antigravity, .claude, .codex] : [client]
        var removedDestinations: [String: String] = [:]
        var notes: [String] = []

        for target in targets {
            switch target {
            case .antigravity:
                if let removed = try uninstallAntigravityPlugin(pluginDir: pluginDir, home: home) {
                    removedDestinations["antigravity"] = removed
                }
            case .claude:
                if let removed = try uninstallClaudeCodeIntegration(home: home) {
                    removedDestinations["claude"] = removed
                }
            case .codex:
                if let removed = try uninstallCodexIntegration(home: home) {
                    removedDestinations["codex"] = removed
                }
            case .all:
                break
            }
        }

        var removedBinaryPath: String?
        if removeBinary {
            let currentExe = resolveCurrentExecutablePath(env: env)
            let homebrewBin = homebrewStableExecutablePath(currentExe: currentExe, fileManager: fm)
            if binaryDir == nil && homebrewBin != nil {
                notes.append("Homebrew-managed binary not removed; run 'brew uninstall xclane'")
            } else {
                let binDir = binaryDir.map { XCLaneLayout.expandTilde($0, home: home) }
                    ?? URL(fileURLWithPath: home).appendingPathComponent(".local/bin").path
                let targetBin = URL(fileURLWithPath: binDir).appendingPathComponent("xclane").path
                if fm.fileExists(atPath: targetBin) {
                    do {
                        try fm.removeItem(atPath: targetBin)
                        removedBinaryPath = targetBin
                    } catch {
                        throw XCLaneError(
                            .internalError,
                            "Failed to remove xclane binary at \(targetBin): \(error.localizedDescription)",
                            details: ["destination": targetBin]
                        )
                    }
                }
            }
        }

        struct UninstallResult: Codable, Sendable {
            let client: String
            let removedDestinations: [String: String]
            let removedBinaryPath: String?
            let notes: [String]
        }
        let result = UninstallResult(
            client: client.rawValue,
            removedDestinations: removedDestinations,
            removedBinaryPath: removedBinaryPath,
            notes: notes
        )
        let summary = removedDestinations.isEmpty && removedBinaryPath == nil
            ? "No xclane integrations found for \(client.rawValue)"
            : "Uninstalled xclane integration (\(client.rawValue))"
        if json {
            writeStdoutLine(SuccessEnvelope(data: result, summary: summary).jsonString())
        } else {
            if removedDestinations.isEmpty && removedBinaryPath == nil {
                writeStdoutLine("No xclane integrations found for \(client.rawValue)")
            } else {
                for (name, dest) in removedDestinations.sorted(by: { $0.key < $1.key }) {
                    writeStdoutLine("Removed \(name) integration from \(dest)")
                }
                if let bin = removedBinaryPath {
                    writeStdoutLine("Removed binary at \(bin)")
                }
            }
            for note in notes {
                writeStdoutLine("Note: \(note)")
            }
        }
        return 0
    }

    private static func uninstallAntigravityPlugin(pluginDir: String?, home: String) throws(XCLaneError) -> String? {
        let fm = FileManager.default
        let targetPluginDir = pluginDir.map { XCLaneLayout.expandTilde($0, home: home) }
            ?? URL(fileURLWithPath: home).appendingPathComponent(".gemini/config/plugins/xclane").path
        guard fm.fileExists(atPath: targetPluginDir) else {
            return nil
        }
        do {
            try fm.removeItem(atPath: targetPluginDir)
            return targetPluginDir
        } catch {
            throw XCLaneError(
                .internalError,
                "Failed to remove Antigravity plugin at \(targetPluginDir): \(error.localizedDescription)",
                details: ["destination": targetPluginDir]
            )
        }
    }

    private static func uninstallClaudeCodeIntegration(home: String) throws(XCLaneError) -> String? {
        let claudeDir = URL(fileURLWithPath: home).appendingPathComponent(".claude").path
        let skillDst = URL(fileURLWithPath: claudeDir).appendingPathComponent("skills/xclane/SKILL.md").path
        let hookDst = URL(fileURLWithPath: claudeDir).appendingPathComponent("hooks/xclane-hook.sh").path
        let settingsPath = URL(fileURLWithPath: claudeDir).appendingPathComponent("settings.json").path
        let claudeJSONPath = URL(fileURLWithPath: home).appendingPathComponent(".claude.json").path

        let removedFiles = try removeSkillAndHook(skillDst: skillDst, hookDst: hookDst)
        let removedSettingsHooks = try stripXCLaneHooksJSON(at: settingsPath)
        let removedMCP = try removeMCPServerJSON(at: claudeJSONPath)
        return (removedFiles || removedSettingsHooks || removedMCP) ? claudeDir : nil
    }

    private static func uninstallCodexIntegration(home: String) throws(XCLaneError) -> String? {
        let codexDir = URL(fileURLWithPath: home).appendingPathComponent(".codex").path
        let skillDst = URL(fileURLWithPath: codexDir).appendingPathComponent("skills/xclane/SKILL.md").path
        let hookDst = URL(fileURLWithPath: codexDir).appendingPathComponent("hooks/xclane-hook.sh").path
        let hooksJSONPath = URL(fileURLWithPath: codexDir).appendingPathComponent("hooks.json").path
        let configTOMLPath = URL(fileURLWithPath: codexDir).appendingPathComponent("config.toml").path

        let removedFiles = try removeSkillAndHook(skillDst: skillDst, hookDst: hookDst)
        let removedHooks = try stripXCLaneHooksJSON(at: hooksJSONPath)
        let removedTOML = try removeCodexTOMLMCP(at: configTOMLPath)
        return (removedFiles || removedHooks || removedTOML) ? codexDir : nil
    }

    private static func removeSkillAndHook(skillDst: String, hookDst: String) throws(XCLaneError) -> Bool {
        let fm = FileManager.default
        var removedAny = false
        do {
            if fm.fileExists(atPath: skillDst) {
                try fm.removeItem(atPath: skillDst)
                removedAny = true
            }
            let skillDir = URL(fileURLWithPath: skillDst).deletingLastPathComponent().path
            if fm.fileExists(atPath: skillDir),
               let contents = try? fm.contentsOfDirectory(atPath: skillDir),
               contents.isEmpty {
                try? fm.removeItem(atPath: skillDir)
            }
            if fm.fileExists(atPath: hookDst) {
                try fm.removeItem(atPath: hookDst)
                removedAny = true
            }
        } catch {
            throw XCLaneError(
                .internalError,
                "Failed to remove xclane skill/hook: \(error.localizedDescription)",
                details: ["skill": skillDst, "hook": hookDst]
            )
        }
        return removedAny
    }

    private static func stripXCLaneHooksJSON(at path: String) throws(XCLaneError) -> Bool {
        guard FileManager.default.fileExists(atPath: path) else {
            return false
        }
        var root = try loadJSONObjectStrict(at: path)
        guard var hooksDict = root["hooks"] as? [String: Any] else {
            return false
        }
        var modified = false
        for eventKey in ["PreToolUse", "PostToolUse"] {
            guard let existing = hooksDict[eventKey] as? [[String: Any]] else { continue }
            let filtered = stripXCLaneHookEntries(from: existing)
            if filtered.count != existing.count {
                modified = true
                if filtered.isEmpty {
                    hooksDict.removeValue(forKey: eventKey)
                } else {
                    hooksDict[eventKey] = filtered
                }
            }
        }
        guard modified else { return false }
        if hooksDict.isEmpty {
            root.removeValue(forKey: "hooks")
        } else {
            root["hooks"] = hooksDict
        }
        try writeJSONObjectAtomically(root, to: path)
        return true
    }

    private static func removeMCPServerJSON(at path: String) throws(XCLaneError) -> Bool {
        guard FileManager.default.fileExists(atPath: path) else {
            return false
        }
        var root = try loadJSONObjectStrict(at: path)
        guard var mcpServers = root["mcpServers"] as? [String: Any],
              mcpServers.removeValue(forKey: "xclane") != nil else {
            return false
        }
        root["mcpServers"] = mcpServers
        try writeJSONObjectAtomically(root, to: path)
        return true
    }

    private static func removeCodexTOMLMCP(at path: String) throws(XCLaneError) -> Bool {
        guard FileManager.default.fileExists(atPath: path) else {
            return false
        }
        let existing: String
        do {
            existing = try String(contentsOfFile: path, encoding: .utf8)
        } catch {
            throw XCLaneError(
                .stateInvalid,
                "Could not read existing Codex config at \(path): \(error.localizedDescription)",
                details: ["path": path]
            )
        }
        let stripped = stripXCLaneCodexSection(from: existing)
        guard stripped.removed else { return false }
        let updated = stripped.keptLines.isEmpty ? "" : stripped.keptLines.joined(separator: "\n") + "\n"
        do {
            try Data(updated.utf8).write(to: URL(fileURLWithPath: path), options: .atomic)
        } catch {
            throw XCLaneError(
                .internalError,
                "Failed to update Codex config at \(path): \(error.localizedDescription)",
                details: ["path": path]
            )
        }
        return true
    }

    private static func upsertHooksJSON(
        at path: String,
        hookCommand: String,
        shellMatcher: String,
        mcpMatcher: String,
        wrappedUnderHooksKey: Bool
    ) throws(XCLaneError) {
        var root = try loadJSONObjectStrict(at: path)
        var hooksDict: [String: Any]
        if wrappedUnderHooksKey {
            hooksDict = (root["hooks"] as? [String: Any]) ?? [:]
        } else {
            hooksDict = root
        }

        func makeEntry(matcher: String) -> [String: Any] {
            [
                "matcher": matcher,
                "hooks": [
                    [
                        "type": "command",
                        "command": hookCommand,
                        "timeout": 10,
                    ]
                ],
            ]
        }

        var pre = stripXCLaneHookEntries(from: (hooksDict["PreToolUse"] as? [[String: Any]]) ?? [])
        pre.append(makeEntry(matcher: shellMatcher))
        pre.append(makeEntry(matcher: mcpMatcher))
        hooksDict["PreToolUse"] = pre

        var post = stripXCLaneHookEntries(from: (hooksDict["PostToolUse"] as? [[String: Any]]) ?? [])
        post.append(makeEntry(matcher: mcpMatcher))
        hooksDict["PostToolUse"] = post

        if wrappedUnderHooksKey {
            root["hooks"] = hooksDict
        } else {
            root = hooksDict
        }
        try writeJSONObjectAtomically(root, to: path)
    }

    private static func upsertMCPServersJSON(at path: String, mcpCommand: String) throws(XCLaneError) {
        var root = try loadJSONObjectStrict(at: path)
        var mcpServers = (root["mcpServers"] as? [String: Any]) ?? [:]
        mcpServers["xclane"] = [
            "command": mcpCommand,
            "args": ["mcp"],
        ]
        root["mcpServers"] = mcpServers
        try writeJSONObjectAtomically(root, to: path)
    }

    private static func upsertCodexTOMLMCP(at path: String, mcpCommand: String) throws(XCLaneError) {
        let escapedCmd = mcpCommand
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let newSection = """
        [mcp_servers.xclane]
        command = "\(escapedCmd)"
        args = ["mcp"]
        """

        let existing = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        let keptLines = stripXCLaneCodexSection(from: existing).keptLines

        let updated: String
        if keptLines.isEmpty {
            updated = newSection + "\n"
        } else {
            updated = keptLines.joined(separator: "\n") + "\n\n" + newSection + "\n"
        }

        do {
            try FileManager.default.createDirectory(
                atPath: URL(fileURLWithPath: path).deletingLastPathComponent().path,
                withIntermediateDirectories: true
            )
            try Data(updated.utf8).write(to: URL(fileURLWithPath: path), options: .atomic)
        } catch {
            throw XCLaneError(
                .internalError,
                "Failed to update Codex config at \(path): \(error.localizedDescription)",
                details: ["path": path]
            )
        }
    }

    private static func loadJSONObjectStrict(at path: String) throws(XCLaneError) -> [String: Any] {
        guard FileManager.default.fileExists(atPath: path) else {
            return [:]
        }
        let data: Data
        do {
            data = try Data(contentsOf: URL(fileURLWithPath: path))
        } catch {
            throw XCLaneError(
                .stateInvalid,
                "Could not read existing config at \(path): \(error.localizedDescription)",
                details: ["path": path]
            )
        }
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw XCLaneError(
                .stateInvalid,
                "Existing config at \(path) is not valid JSON; refusing to overwrite it",
                hint: "Fix the JSON syntax in \(path) and re-run `xclane plugin install`.",
                details: ["path": path]
            )
        }
        return obj
    }

    private static func writeJSONObjectAtomically(_ obj: [String: Any], to path: String) throws(XCLaneError) {
        do {
            try FileManager.default.createDirectory(
                atPath: URL(fileURLWithPath: path).deletingLastPathComponent().path,
                withIntermediateDirectories: true
            )
            let data = try JSONSerialization.data(
                withJSONObject: obj,
                options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            )
            try data.write(to: URL(fileURLWithPath: path), options: .atomic)
        } catch {
            throw XCLaneError(
                .internalError,
                "Failed to write config JSON at \(path): \(error.localizedDescription)",
                details: ["path": path]
            )
        }
    }

    private static func resolveCurrentExecutablePath(env: [String: String]) -> String {
        let arg0 = CommandLine.arguments.first ?? "xclane"
        let resolved = ProcessRunner.resolveExecutable(arg0, env: env)
            ?? Bundle.main.executablePath
            ?? arg0
        return URL(fileURLWithPath: resolved).resolvingSymlinksInPath().path
    }

    private static func homebrewStableExecutablePath(currentExe: String, fileManager fm: FileManager) -> String? {
        if currentExe.hasPrefix("/opt/homebrew/Cellar/xclane/") && fm.isExecutableFile(atPath: "/opt/homebrew/bin/xclane") {
            return "/opt/homebrew/bin/xclane"
        }
        if currentExe.hasPrefix("/usr/local/Cellar/xclane/") && fm.isExecutableFile(atPath: "/usr/local/bin/xclane") {
            return "/usr/local/bin/xclane"
        }
        return nil
    }

    private static func resolvePluginSource(override: String?, home: String, env: [String: String]) throws(XCLaneError) -> PluginSource {
        let fm = FileManager.default
        if let override {
            let expanded = XCLaneLayout.expandTilde(override, home: home)
            let manifest = URL(fileURLWithPath: expanded).appendingPathComponent("plugin.json").path
            if fm.fileExists(atPath: manifest) {
                return PluginSource(path: expanded, label: expanded, tempDirToCleanup: nil)
            }
            throw XCLaneError(.usageError, "No plugin.json found in --source-dir: \(expanded)")
        }

        let exeURL = URL(fileURLWithPath: resolveCurrentExecutablePath(env: env))
        let exeDir = exeURL.deletingLastPathComponent()
        let cwdURL = URL(fileURLWithPath: fm.currentDirectoryPath)

        let candidates = [
            cwdURL.appendingPathComponent("plugin").path,
            exeDir.appendingPathComponent("plugin").path,
            exeDir.deletingLastPathComponent().appendingPathComponent("share/xclane/plugin").path,
            exeDir.deletingLastPathComponent().appendingPathComponent("plugin").path,
            exeDir.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("plugin").path,
            exeDir.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("plugin").path,
        ]
        for candidate in candidates {
            let manifest = URL(fileURLWithPath: candidate).appendingPathComponent("plugin.json").path
            if fm.fileExists(atPath: manifest) {
                return PluginSource(path: candidate, label: candidate, tempDirToCleanup: nil)
            }
        }

        let tempDir = fm.temporaryDirectory
            .appendingPathComponent("xclane-embedded-plugin-\(UUID().uuidString)")
            .path
        do {
            try EmbeddedPluginAssets.materialize(to: tempDir)
            return PluginSource(path: tempDir, label: "embedded", tempDirToCleanup: tempDir)
        } catch {
            try? fm.removeItem(atPath: tempDir)
            throw error
        }
    }

    private static func resolveDir(_ override: String?, against cwd: String) -> String {
        guard let override, !override.isEmpty else { return cwd }
        if override.hasPrefix("/") {
            return URL(fileURLWithPath: override).standardizedFileURL.path
        }
        return URL(fileURLWithPath: cwd).appendingPathComponent(override).standardizedFileURL.path
    }

    private static func printCompactSummary(_ summary: BuildSummary) {
        let statusText = summary.ok ? "SUCCEEDED" : "FAILED (exit \(summary.exitCode))"
        writeStdoutLine("xclane \(statusText) | lane \(summary.slot) | \(String(format: "%.2fs", summary.durationSeconds)) | synced: \(summary.syncedFiles) | swiftCompile: \(summary.compiledSwiftFiles)")
        if let sim = summary.simulator {
            writeStdoutLine("simulator: \(sim)")
        }
        if let affected = summary.affectedTargets {
            let desc = affected.isEmpty ? "none (0 impacted targets)" : affected.joined(separator: ", ")
            writeStdoutLine("affected targets: \(desc)")
        }
        if let tests = summary.tests {
            writeStdoutLine("tests: \(tests.passed) passed, \(tests.failed) failed, \(tests.skipped) skipped")
            for failure in tests.failures.prefix(10) {
                let loc = failure.file.map { "\($0):\(failure.line ?? 0): " } ?? ""
                writeStdoutLine("  [FAIL] \(failure.testName): \(loc)\(failure.message)")
            }
        }
        if let shards = summary.shards, !shards.isEmpty {
            writeStdoutLine("shards (\(shards.count)):")
            for shard in shards {
                let simDesc = shard.simulatorName ?? shard.simulator
                writeStdoutLine("  shard \(shard.shard) [\(simDesc)]: tests=\(shard.testCount) passed=\(shard.passed) failed=\(shard.failed) (\(String(format: "%.2fs", shard.durationSeconds)))")
            }
        }
        if !summary.errors.isEmpty {
            writeStdoutLine("errors (\(summary.errors.count)):")
            for err in summary.errors.prefix(10) {
                let loc = err.file.map { "\($0):\(err.line ?? 0): " } ?? ""
                writeStdoutLine("  \(loc)\(err.message)")
            }
        } else if !summary.ok, let tail = summary.failureTail, !tail.isEmpty {
            writeStdoutLine("failure tail (\(tail.count) lines):")
            for line in tail {
                writeStdoutLine("  \(line)")
            }
        }
        if summary.flavorSwitched == true {
            let prevHash = summary.previousFlavor?.keySettingsHash ?? ""
            let hashSuffix = prevHash.isEmpty ? "" : " settings=\(prevHash)"
            writeStdoutLine("flavor switched: previous scheme=\(summary.previousFlavor?.scheme ?? "none")\(hashSuffix)")
        }
        if summary.warningCount > 0 {
            writeStdoutLine("warnings: \(summary.warningCount)")
            if summary.warningsComplete == false, let note = summary.warningsNote {
                writeStdoutLine("warnings note: \(note)")
            }
        } else if summary.warningsComplete == false {
            writeStdoutLine("warnings: \(summary.warningsNote ?? "0 (incremental build; unchanged targets not re-checked)")")
        }
        if !summary.cacheWarnings.isEmpty {
            writeStdoutLine("cache warnings: \(summary.cacheWarnings.count)")
        }
        if summary.cacheReset == true {
            writeStdoutLine("cache reset: true (shared compilation cache exceeded 2x limit and was reset)")
        }
        if let t = summary.timings {
            writeStdoutLine(String(
                format: "timings: setup=%.2fs acquire=%.2fs checkout=%.2fs sync=%.2fs prepare=%.2fs bootstrap=%.2fs cmd=%.2fs writeBack=%.2fs finalize=%.2fs handout=%.2fs",
                t.setupSeconds, t.acquireSeconds, t.checkoutSeconds, t.syncSeconds, t.prepareSeconds,
                t.bootstrapSeconds, t.commandSeconds, t.writeBackSeconds, t.finalizeSeconds, t.handoutSeconds
            ))
        }
        if let logPath = summary.logPath {
            writeStdoutLine("log: \(logPath)")
        }
    }

    private static func formatSlotLine(_ slot: SlotInfo, now: Date = Date()) -> String {
        let stateDesc: String
        if slot.busy {
            if let scheme = slot.buildFlavor?.scheme, !scheme.isEmpty {
                let mode = (slot.lastCacheEnabled == true) ? " --cache" : ""
                stateDesc = "BUSY (\(scheme)\(mode))"
            } else {
                stateDesc = "BUSY"
            }
        } else if slot.status == "cold" {
            stateDesc = "cold"
        } else if slot.status == "synced" {
            stateDesc = "synced, not built"
        } else {
            var parts: [String] = []
            if let scheme = slot.buildFlavor?.scheme, !scheme.isEmpty {
                let mode = (slot.lastCacheEnabled == true) ? " --cache" : ""
                parts.append("\(scheme)\(mode)")
            } else if slot.lastCacheEnabled == true {
                parts.append("--cache")
            }
            if let ageMs = slot.lastBuiltAtEpochMs ?? slot.usedAtEpochMs {
                parts.append(formatRelativeAge(epochMs: ageMs, now: now))
            }
            stateDesc = parts.isEmpty ? "warm" : "warm (\(parts.joined(separator: ", ")))"
        }
        let laneCacheDesc = slot.compilationCacheBytes.map { ", cache=\($0 / (1024 * 1024)) MB" } ?? ""
        let sizeStr = slot.sizeBytes.map { " (\($0 / (1024 * 1024)) MB\(laneCacheDesc))" } ?? ""
        let sourceStr: String
        if let src = slot.source, !src.isEmpty {
            sourceStr = src + (slot.sourceMissing ? " (source missing)" : "")
        } else if slot.head != nil {
            sourceStr = "- (free)"
        } else {
            sourceStr = "-"
        }
        return "lane \(slot.slot): \(stateDesc)\(sizeStr) source=\(sourceStr)"
    }

    private static func formatRelativeAge(epochMs: Int64, now: Date = Date()) -> String {
        let elapsed = max(0, Int(now.timeIntervalSince1970) - Int(epochMs / 1000))
        if elapsed < 60 { return "just now" }
        if elapsed < 3600 { return "\(elapsed / 60)m ago" }
        if elapsed < 86_400 { return "\(elapsed / 3600)h ago" }
        return "\(elapsed / 86_400)d ago"
    }

    private static func writeStdoutLine(_ line: String) {
        if let data = (line + "\n").data(using: .utf8) {
            FileHandle.standardOutput.write(data)
        }
    }

    private static func writeStderrLine(_ line: String) {
        if let data = (line + "\n").data(using: .utf8) {
            FileHandle.standardError.write(data)
        }
    }
}
