import Darwin
import Foundation
import Testing
@testable import XCLaneCore
@testable import XCLaneMCP

@Suite("v0.5.1 Dogfooding Fixes", .serialized)
struct V051DogfoodFixesTests {
    private func makeTempDir(_ label: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("xclane-v051-\(label)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeGitRepo(at dir: URL, configJSON: String? = nil, configName: String = ".xclane.json") throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("let x = 1\n".utf8).write(to: dir.appendingPathComponent("App.swift"))
        if let configJSON {
            try Data(configJSON.utf8).write(to: dir.appendingPathComponent(configName))
        }
        _ = try ProcessRunner.runSync(executable: "git", arguments: ["init", "-b", "main"], cwd: dir.path)
        _ = try ProcessRunner.runSync(executable: "git", arguments: ["config", "user.email", "test@example.com"], cwd: dir.path)
        _ = try ProcessRunner.runSync(executable: "git", arguments: ["config", "user.name", "Test"], cwd: dir.path)
        _ = try ProcessRunner.runSync(executable: "git", arguments: ["add", "."], cwd: dir.path)
        _ = try ProcessRunner.runSync(executable: "git", arguments: ["commit", "-m", "init"], cwd: dir.path)
    }

    private func decodeJSON(_ line: String) throws -> [String: JSONValue] {
        let data = try #require(line.data(using: .utf8))
        let val = try JSONDecoder().decode(JSONValue.self, from: data)
        return try #require(val.objectValue)
    }

    private func extractContentText(_ response: [String: JSONValue]) throws -> String {
        let contentVal = try #require(response["result"]?.objectValue?["content"])
        guard case .array(let items) = contentVal else {
            throw NSError(domain: "V051Tests", code: 1)
        }
        return try #require(items.first?.objectValue?["text"]?.stringValue)
    }

    // MARK: - 1. Diagnostics: Project/Signing Errors & Failure Tail

    @Test("DiagnosticParser extracts project/signing errors without line numbers, bare errors, and tail lines")
    func parsesProjectSigningAndBareErrorsAndTailLines() {
        var lines: [String] = []
        for idx in 1...40 {
            lines.append("Building step \(idx)")
        }
        lines.append("Failure in Foo.swift: error: should not match prose as file path")
        lines.append("/Users/dev/App/App.xcodeproj: error: Provisioning profile \"Dev\" doesn't include My Mac.")
        lines.append("Info.plist: warning: Missing CFBundleDisplayName")
        lines.append("    error: Signing for \"App\" requires a development team.")
        lines.append("** BUILD FAILED **")

        let parsed = DiagnosticParser.parse(output: lines.joined(separator: "\n"))
        #expect(parsed.errors.count == 2)
        #expect(parsed.errors[0].file == "/Users/dev/App/App.xcodeproj")
        #expect(parsed.errors[0].line == nil)
        #expect(parsed.errors[0].message.contains("Provisioning profile"))
        #expect(parsed.errors[1].file == nil)
        #expect(parsed.errors[1].message.contains("requires a development team"))

        #expect(parsed.warnings.count == 1)
        #expect(parsed.warnings[0].file == "Info.plist")
        #expect(parsed.warnings[0].line == nil)

        #expect(parsed.tailLines.count == 30)
        #expect(parsed.tailLines.last == "** BUILD FAILED **")
    }

    @Test("SlotCoordinator populates failureTail on zero-error failures and warningsNote on partial incremental builds")
    func failureTailAndWarningsNoteOnRun() async throws {
        let tempDir = try makeTempDir("failure-tail")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let rootDir = tempDir.appendingPathComponent("xclane-root")
        let repoDir = tempDir.appendingPathComponent("repo")
        try makeGitRepo(at: repoDir)

        let coordinator = SlotCoordinator(
            root: rootDir.path,
            config: UserConfig(slots: 1, maxConcurrent: 1, yieldToXcodeGUI: false),
            configPath: tempDir.appendingPathComponent("config.json").path
        )

        let summary = try await coordinator.runCommand(
            CommandRunRequest(
                command: ["/bin/sh", "-c", "echo line-one; echo silent-fail-detail; exit 42"],
                cwd: repoDir.path,
                noYield: true
            ),
            onStdout: { _ in },
            onStderr: { _ in }
        )
        #expect(!summary.ok)
        #expect(summary.exitCode == 42)
        #expect(summary.errors.isEmpty)
        let tail = try #require(summary.failureTail)
        #expect(tail.contains("silent-fail-detail"))

        let withNote = BuildSummary(
            ok: true,
            exitCode: 0,
            slot: 1,
            durationSeconds: 1.0,
            syncedFiles: 0,
            compiledSwiftFiles: 0,
            warningsComplete: false,
            warningsNote: "Incremental build skipped unchanged targets"
        )
        let aggregated = TestSharder.aggregate(buildSummary: withNote, shardSummaries: [], totalDuration: 1.0)
        #expect(aggregated.warningsNote == "Incremental build skipped unchanged targets")
    }

    // MARK: - 2 & 3. Optimization Args, Sim Defaults & Flavor Reuse

    @Test("injectOptimizationArgs narrows arch on concrete simulator destinations and willAutoLeaseSimulator")
    func singleArchOnAllSimulatorDestinations() {
        let root = "/tmp/xclane-test-root"
        let cfg = UserConfig()

        let concreteSimArgs = ["-scheme", "App", "-destination", "platform=iOS Simulator,id=1234", "build"]
        let concreteOut = SharedCacheManager.injectOptimizationArgs(
            into: concreteSimArgs,
            root: root,
            config: cfg,
            createDirectories: false
        )
        #if arch(arm64)
        #expect(concreteOut.contains("ONLY_ACTIVE_ARCH=YES"))
        #expect(concreteOut.contains("ARCHS=arm64"))
        #endif

        let watchSimArgs = ["-scheme", "WatchExt", "-destination", "platform=watchOS Simulator,name=Apple Watch", "build"]
        let watchOut = SharedCacheManager.injectOptimizationArgs(
            into: watchSimArgs,
            root: root,
            config: cfg,
            createDirectories: false
        )
        #if arch(arm64)
        #expect(watchOut.contains("ONLY_ACTIVE_ARCH=YES"))
        #endif

        let autoLeaseOut = SharedCacheManager.injectOptimizationArgs(
            into: ["-scheme", "App", "test"],
            root: root,
            config: cfg,
            willAutoLeaseSimulator: true,
            createDirectories: false
        )
        #if arch(arm64)
        #expect(autoLeaseOut.contains("ONLY_ACTIVE_ARCH=YES"))
        #expect(autoLeaseOut.contains("ARCHS=arm64"))
        #endif

        let macOut = SharedCacheManager.injectOptimizationArgs(
            into: ["-scheme", "MacApp", "-destination", "platform=macOS", "build"],
            root: root,
            config: cfg,
            createDirectories: false
        )
        #expect(!macOut.contains("ARCHS=arm64"))
    }

    @Test("SlotCoordinator applies .xclane.json sim defaults to build, keeps build->test flavor warm, and checks .xcbay.json & knownRepos")
    func buildSimDefaultsFlavorAndStatusDoctor() async throws {
        let tempDir = try makeTempDir("coord-sim-flavor")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let rootDir = tempDir.appendingPathComponent("xclane-root")
        let repoDir = tempDir.appendingPathComponent("repo")
        try makeGitRepo(
            at: repoDir,
            configJSON: #"{"sim":{"deviceName":"iPhone 18 Pro","osVersion":"27.2"}}"#
        )

        let binDir = tempDir.appendingPathComponent("stub-bin")
        try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
        let argsLog = tempDir.appendingPathComponent("args.log")
        let stubPath = binDir.appendingPathComponent("xcodebuild")
        let stubScript = """
        #!/bin/sh
        printf '%s\\n' "$*" >> "\(argsLog.path)"
        echo "** BUILD SUCCEEDED **"
        exit 0
        """
        try Data(stubScript.utf8).write(to: stubPath)
        _ = Darwin.chmod(stubPath.path, 0o755)

        var rawEnv = ProcessInfo.processInfo.environment
        rawEnv["PATH"] = "\(binDir.path):\(rawEnv["PATH"] ?? "/usr/bin:/bin")"

        let mockSim = V051MockSimctl()
        let coordinator = SlotCoordinator(
            root: rootDir.path,
            config: UserConfig(
                slots: 2,
                maxConcurrent: 2,
                yieldToXcodeGUI: false,
                simPool: SimPoolConfig(autoLease: true, maxClones: 2, idleDays: 7)
            ),
            configPath: tempDir.appendingPathComponent("config.json").path,
            simctl: mockSim
        )

        // 1. Build without -destination injects baseline iPhone 18 Pro simulator + arm64 arch
        let buildSummary = try await coordinator.runXcodebuild(
            XcodeBuildRunRequest(
                args: ["-workspace", "App.xcworkspace", "-scheme", "App", "build"],
                cwd: repoDir.path,
                noYield: true,
                rawEnv: rawEnv
            ),
            onStdout: { _ in },
            onStderr: { _ in }
        )
        #expect(buildSummary.ok)

        // 2. Subsequent test without -destination reuses same slot without false flavorSwitched warning
        let testStatusCollector = V051LockedMessages()
        let testSummary = try await coordinator.runXcodebuild(
            XcodeBuildRunRequest(
                args: ["-workspace", "App.xcworkspace", "-scheme", "App", "test"],
                cwd: repoDir.path,
                noYield: true,
                rawEnv: rawEnv
            ),
            onStdout: { _ in },
            onStderr: { _ in },
            onStatus: { testStatusCollector.append($0) }
        )
        #expect(testSummary.ok)
        #expect(testSummary.slot == buildSummary.slot)
        #expect(testSummary.flavorSwitched == false)
        #expect(!testStatusCollector.snapshot().contains { $0.contains("switched build flavor") })

        let loggedLines = try String(contentsOf: argsLog, encoding: .utf8)
            .split(whereSeparator: \.isNewline)
            .map(String.init)
        #expect(loggedLines.count == 2)
        #expect(loggedLines[0].contains("platform=iOS Simulator,id=BASELINE-PRO"))
        #expect(loggedLines[1].contains("platform=iOS Simulator,id=CLONE-UDID-1"))
        #if arch(arm64)
        #expect(loggedLines[0].contains("ONLY_ACTIVE_ARCH=YES"))
        #expect(loggedLines[1].contains("ONLY_ACTIVE_ARCH=YES"))
        #endif

        // 3. Explicit -sdk iphoneos must not get simulator destination injected
        let deviceBuild = try await coordinator.runXcodebuild(
            XcodeBuildRunRequest(
                args: ["-workspace", "App.xcworkspace", "-scheme", "App", "-sdk", "iphoneos", "build"],
                cwd: repoDir.path,
                noYield: true,
                rawEnv: rawEnv
            ),
            onStdout: { _ in },
            onStderr: { _ in }
        )
        #expect(deviceBuild.ok)
        let afterDeviceLines = try String(contentsOf: argsLog, encoding: .utf8)
            .split(whereSeparator: \.isNewline)
            .map(String.init)
        #expect(!afterDeviceLines[2].contains("iOS Simulator"))

        // 4. Status outside a git repo reports knownRepos
        let outsideStatus = await coordinator.status(from: tempDir.path)
        #expect(outsideStatus.repoWorktree == nil)
        #expect(outsideStatus.slots.isEmpty)
        let known = try #require(outsideStatus.knownRepos)
        #expect(!known.isEmpty)

        // 5. Doctor notices legacy .xcbay.json when .xclane.json is missing, and suppresses when .xclane.json exists
        let legacyRepo = tempDir.appendingPathComponent("legacy-repo")
        try makeGitRepo(
            at: legacyRepo,
            configJSON: #"{"sim":{"deviceName":"iPhone 18 Pro"}}"#,
            configName: ".xcbay.json"
        )
        let legacyDoctor = await coordinator.doctor(from: legacyRepo.path, rawEnv: rawEnv)
        let legacyCheck = legacyDoctor.checks.first { $0.name == "legacy_project_config" }
        #expect(legacyCheck != nil)
        #expect(legacyCheck?.ok == true)

        try Data("{}".utf8).write(to: legacyRepo.appendingPathComponent(".xclane.json"))
        let suppressedDoctor = await coordinator.doctor(from: legacyRepo.path, rawEnv: rawEnv)
        #expect(suppressedDoctor.checks.first { $0.name == "legacy_project_config" } == nil)

        // 6. Configuration change sets flavorSwitched=true
        let releaseSummary = try await coordinator.runXcodebuild(
            XcodeBuildRunRequest(
                args: ["-workspace", "App.xcworkspace", "-scheme", "App", "-configuration", "Release", "build"],
                cwd: repoDir.path,
                noYield: true,
                rawEnv: rawEnv
            ),
            onStdout: { _ in },
            onStderr: { _ in }
        )
        #expect(releaseSummary.ok)
        #expect(releaseSummary.flavorSwitched == true)

        // 7. Partial incremental build sets warningsComplete=false and non-nil warningsNote;
        //    warmSlots reuses .xclane.json sim defaults cleanly without flavor mismatch
        let incRepo = tempDir.appendingPathComponent("inc-repo")
        try makeGitRepo(at: incRepo, configJSON: #"{"sim":{"deviceName":"iPhone 18 Pro","osVersion":"27.2"}}"#)
        let countStubDir = tempDir.appendingPathComponent("count-stub")
        try FileManager.default.createDirectory(at: countStubDir, withIntermediateDirectories: true)
        let modeFile = tempDir.appendingPathComponent("mode.txt")
        try Data("full\n".utf8).write(to: modeFile)
        let countStub = countStubDir.appendingPathComponent("xcodebuild")
        let countScript = """
        #!/bin/sh
        MODE=$(cat "\(modeFile.path)" 2>/dev/null || echo full)
        if [ "$MODE" = "full" ]; then
          echo "SwiftCompile normal arm64 /tmp/A.swift (in target 'App' from project 'App')"
          echo "SwiftCompile normal arm64 /tmp/B.swift (in target 'App' from project 'App')"
          echo "** BUILD SUCCEEDED **"
          exit 0
        elif [ "$MODE" = "noop" ]; then
          echo "** BUILD SUCCEEDED **"
          exit 0
        else
          echo "Provisioning step aborted cleanly"
          echo "** BUILD FAILED **"
          exit 65
        fi
        """
        try Data(countScript.utf8).write(to: countStub)
        _ = Darwin.chmod(countStub.path, 0o755)
        var incEnv = rawEnv
        incEnv["PATH"] = "\(countStubDir.path):\(ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin")"

        let fullRun = try await coordinator.runXcodebuild(
            XcodeBuildRunRequest(args: ["-scheme", "App", "build"], cwd: incRepo.path, requestedSlot: 1, noYield: true, rawEnv: incEnv),
            onStdout: { _ in },
            onStderr: { _ in }
        )
        #expect(fullRun.compiledSwiftFiles == 2)
        #expect(fullRun.warningsComplete == true)
        #expect(fullRun.warningsNote == nil)

        try Data("noop\n".utf8).write(to: modeFile)
        let noopRun = try await coordinator.runXcodebuild(
            XcodeBuildRunRequest(args: ["-scheme", "App", "build"], cwd: incRepo.path, requestedSlot: 1, noYield: true, rawEnv: incEnv),
            onStdout: { _ in },
            onStderr: { _ in }
        )
        #expect(noopRun.warningsComplete == false)
        #expect(noopRun.warningsNote != nil)

        // warmSlots sees slot 1 as already_warm matching .xclane.json sim flavor
        let warmReport = try await coordinator.warmSlots(
            SlotWarmRequest(cwd: incRepo.path, slot: 1, noYield: true, rawEnv: incEnv)
        )
        #expect(warmReport.entries.first(where: { $0.slot == 1 })?.status == "already_warm")

        // Sharded build-for-testing failure with 0 parsed errors populates failureTail
        try Data("fail\n".utf8).write(to: modeFile)
        let shardedFail = try await coordinator.runXcodebuild(
            XcodeBuildRunRequest(args: ["-scheme", "App", "test"], cwd: incRepo.path, requestedSlot: 1, noYield: true, shards: 2, rawEnv: incEnv),
            onStdout: { _ in },
            onStderr: { _ in }
        )
        #expect(!shardedFail.ok)
        #expect(shardedFail.errors.isEmpty)
        #expect(shardedFail.failureTail?.contains("** BUILD FAILED **") == true)
    }

    // MARK: - 4 & 5. MCP Auto-Backgrounding, Job Cap, Compact List, Job Log, Status

    @Test("MCP auto-backgrounds after syncTimeoutSeconds, finishes fast calls inline, bounds list, and serves xclane_job log")
    func mcpAutoBackgroundJobListAndLog() async throws {
        let tempDir = try makeTempDir("mcp-v051")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let repoDir = tempDir.appendingPathComponent("repo")
        try makeGitRepo(at: repoDir)

        var env = ProcessInfo.processInfo.environment
        env["XCLANE_HOME"] = tempDir.appendingPathComponent("home").path
        env["XCLANE_CONFIG"] = tempDir.appendingPathComponent("config.json").path

        let server = XCLaneMCPServer(
            env: env,
            home: tempDir.path,
            defaultCwd: tempDir.path,
            defaultSyncTimeoutSeconds: 1
        )

        // 1. Outside repo status message explains missing cwd & shows known repos
        let statusReq = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"xclane_status","arguments":{"cwd":"\#(tempDir.path)"}}}"#
        let statusResp = try decodeJSON(try #require(await server.handleLine(statusReq)))
        let statusEnv = try decodeJSON(try extractContentText(statusResp))
        let summaryStr = try #require(statusEnv["summary"]?.stringValue)
        #expect(summaryStr.contains("Slots: N/A"))
        #expect(summaryStr.contains("known repos:"))

        // 2. Fast call returns synchronously (does not auto-background)
        let fastReq = #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"xclane_run","arguments":{"cwd":"\#(repoDir.path)","command":["/bin/sh","-c","echo sync-ok-marker; echo second-line"],"noYield":true,"syncTimeoutSeconds":10}}}"#
        let fastResp = try decodeJSON(try #require(await server.handleLine(fastReq)))
        let fastText = try extractContentText(fastResp)
        let fastEnv = try decodeJSON(fastText)
        #expect(fastEnv["data"]?.objectValue?["exitCode"] == .int(0))
        #expect(fastEnv["data"]?.objectValue?["jobId"] == nil)

        // 3. Slow call auto-backgrounds after syncTimeoutSeconds: 1
        let slowReq = #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"xclane_run","arguments":{"cwd":"\#(repoDir.path)","command":["/bin/sh","-c","echo slow-start; /bin/sleep 2; echo slow-finish"],"noYield":true,"syncTimeoutSeconds":1}}}"#
        let slowResp = try decodeJSON(try #require(await server.handleLine(slowReq)))
        #expect(slowResp["result"]?.objectValue?["isError"] == .bool(false))
        let slowEnv = try decodeJSON(try extractContentText(slowResp))
        #expect(slowEnv["summary"]?.stringValue?.contains("Still running after 1s") == true)
        let jobId = try #require(slowEnv["data"]?.objectValue?["jobId"]?.stringValue)

        // Wait for auto-backgrounded job to complete
        let waitReq = #"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"xclane_job","arguments":{"action":"wait","jobId":"\#(jobId)","timeoutSeconds":30}}}"#
        let waitResp = try decodeJSON(try #require(await server.handleLine(waitReq)))
        let waitEnv = try decodeJSON(try extractContentText(waitResp))
        #expect(waitEnv["data"]?.objectValue?["state"] == .string("completed"))

        // 4. xclane_job action=log reads log with grep and tailLines
        let logReq = #"{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"xclane_job","arguments":{"action":"log","jobId":"\#(jobId)","grep":"SLOW-FINISH","tailLines":5}}}"#
        let logResp = try decodeJSON(try #require(await server.handleLine(logReq)))
        #expect(logResp["result"]?.objectValue?["isError"] == .bool(false))
        let logEnv = try decodeJSON(try extractContentText(logResp))
        let lines = logEnv["data"]?.objectValue?["lines"]?.stringArrayValue ?? []
        #expect(lines.count == 1)
        #expect(lines[0].contains("slow-finish"))

        // 5. Run 23 quick jobs and confirm list omits resultText and finished job retention is capped at 20
        for idx in 10..<33 {
            let req = #"{"jsonrpc":"2.0","id":\#(idx),"method":"tools/call","params":{"name":"xclane_run","arguments":{"cwd":"\#(repoDir.path)","command":["/bin/echo","job-\#(idx)"],"noYield":true}}}"#
            _ = await server.handleLine(req)
        }
        let listReq = #"{"jsonrpc":"2.0","id":99,"method":"tools/call","params":{"name":"xclane_job","arguments":{"action":"list","limit":50}}}"#
        let listResp = try decodeJSON(try #require(await server.handleLine(listReq)))
        let listEnv = try decodeJSON(try extractContentText(listResp))
        guard case .array(let items) = listEnv["data"] else {
            Issue.record("Expected array data from xclane_job list")
            return
        }
        #expect(items.count == 20)
        for item in items {
            #expect(item.objectValue?["resultText"] == nil)
        }

        // 6. syncTimeoutSeconds: 0 and background: false stay synchronous even when > defaultSyncTimeoutSeconds (1s)
        let syncZeroReq = #"{"jsonrpc":"2.0","id":100,"method":"tools/call","params":{"name":"xclane_run","arguments":{"cwd":"\#(repoDir.path)","command":["/bin/sh","-c","/bin/sleep 1; echo zero-timeout-sync"],"noYield":true,"syncTimeoutSeconds":0}}}"#
        let syncZeroResp = try decodeJSON(try #require(await server.handleLine(syncZeroReq)))
        let syncZeroEnv = try decodeJSON(try extractContentText(syncZeroResp))
        #expect(syncZeroEnv["data"]?.objectValue?["exitCode"] == .int(0))
        #expect(syncZeroEnv["data"]?.objectValue?["jobId"] == nil)

        let bgFalseReq = #"{"jsonrpc":"2.0","id":101,"method":"tools/call","params":{"name":"xclane_run","arguments":{"cwd":"\#(repoDir.path)","command":["/bin/sh","-c","/bin/sleep 1; echo bg-false-sync"],"noYield":true,"background":false}}}"#
        let bgFalseResp = try decodeJSON(try #require(await server.handleLine(bgFalseReq)))
        let bgFalseEnv = try decodeJSON(try extractContentText(bgFalseResp))
        #expect(bgFalseEnv["data"]?.objectValue?["exitCode"] == .int(0))
        #expect(bgFalseEnv["data"]?.objectValue?["jobId"] == nil)
    }

    @Test("MCP auto-backgrounded wait exits cleanly as error when cancelled via xclane_job cancel")
    func mcpAutoBackgroundUnwindsPromptlyOnCancel() async throws {
        let tempDir = try makeTempDir("mcp-cancel-race")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let repoDir = tempDir.appendingPathComponent("repo")
        try makeGitRepo(at: repoDir)

        var env = ProcessInfo.processInfo.environment
        env["XCLANE_HOME"] = tempDir.appendingPathComponent("home").path
        env["XCLANE_CONFIG"] = tempDir.appendingPathComponent("config.json").path

        let server = XCLaneMCPServer(
            env: env,
            home: tempDir.path,
            defaultCwd: tempDir.path,
            defaultSyncTimeoutSeconds: 30
        )

        let callTask = Task {
            let req = #"{"jsonrpc":"2.0","id":200,"method":"tools/call","params":{"name":"xclane_run","arguments":{"cwd":"\#(repoDir.path)","command":["/bin/sleep","30"],"noYield":true}}}"#
            return await server.handleLine(req)
        }

        // Poll xclane_job list until the job appears, then cancel it while runWithAutoBackground is still waiting
        var foundJobId: String?
        for _ in 0..<40 {
            let listReq = #"{"jsonrpc":"2.0","id":201,"method":"tools/call","params":{"name":"xclane_job","arguments":{"action":"list"}}}"#
            if let listLine = await server.handleLine(listReq),
               let listObj = try? decodeJSON(listLine),
               let listText = try? extractContentText(listObj),
               let listEnv = try? decodeJSON(listText),
               case .array(let arr) = listEnv["data"],
               let jid = arr.first?.objectValue?["jobId"]?.stringValue
            {
                foundJobId = jid
                break
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        let jobId = try #require(foundJobId)

        let cancelReq = #"{"jsonrpc":"2.0","id":202,"method":"tools/call","params":{"name":"xclane_job","arguments":{"action":"cancel","jobId":"\#(jobId)"}}}"#
        _ = await server.handleLine(cancelReq)

        let callRespLine = try #require(await callTask.value)
        let callObj = try decodeJSON(callRespLine)
        #expect(callObj["result"]?.objectValue?["isError"] == .bool(true))
    }

    @Test("MCP xclane_job action=log rejects symlinked logs pointing outside xclane root")
    func mcpJobLogRejectsOutsideRootSymlink() async throws {
        let tempDir = try makeTempDir("mcp-log-sec")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let repoDir = tempDir.appendingPathComponent("repo")
        try makeGitRepo(at: repoDir)

        let outsideSecret = tempDir.appendingPathComponent("outside-secret.txt")
        try Data("TOP_SECRET\n".utf8).write(to: outsideSecret)

        var env = ProcessInfo.processInfo.environment
        let homeRoot = tempDir.appendingPathComponent("home")
        env["XCLANE_HOME"] = homeRoot.path
        env["XCLANE_CONFIG"] = tempDir.appendingPathComponent("config.json").path

        let server = XCLaneMCPServer(env: env, home: tempDir.path, defaultCwd: tempDir.path)

        let runReq = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"xclane_run","arguments":{"cwd":"\#(repoDir.path)","command":["/bin/echo","ok"],"noYield":true}}}"#
        let runResp = try decodeJSON(try #require(await server.handleLine(runReq)))
        let runEnv = try decodeJSON(try extractContentText(runResp))
        let realLogPath = try #require(runEnv["data"]?.objectValue?["logPath"]?.stringValue)

        // Replace log file with a symlink outside root
        try FileManager.default.removeItem(atPath: realLogPath)
        try FileManager.default.createSymbolicLink(atPath: realLogPath, withDestinationPath: outsideSecret.path)

        let listReq = #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"xclane_job","arguments":{"action":"list"}}}"#
        let listResp = try decodeJSON(try #require(await server.handleLine(listReq)))
        let listEnv = try decodeJSON(try extractContentText(listResp))
        guard case .array(let items) = listEnv["data"],
              let jobId = items.first?.objectValue?["jobId"]?.stringValue
        else {
            Issue.record("Missing jobId from list")
            return
        }

        let logReq = #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"xclane_job","arguments":{"action":"log","jobId":"\#(jobId)"}}}"#
        let logResp = try decodeJSON(try #require(await server.handleLine(logReq)))
        #expect(logResp["result"]?.objectValue?["isError"] == .bool(true))
    }
}

private final class V051MockSimctl: SimctlRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var devices: [SimctlDevice] = [
        SimctlDevice(
            udid: "BASELINE-PRO",
            name: "iPhone 18 Pro",
            state: "Shutdown",
            isAvailable: true,
            runtimeIdentifier: "com.apple.CoreSimulator.SimRuntime.iOS-27-2",
            deviceTypeIdentifier: "com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro"
        )
    ]
    private var cloneSeq = 0

    func listDevices() throws(XCLaneError) -> [SimctlDevice] {
        lock.lock()
        defer { lock.unlock() }
        return devices
    }

    func listRuntimes() throws(XCLaneError) -> [SimctlRuntime] {
        [
            SimctlRuntime(
                identifier: "com.apple.CoreSimulator.SimRuntime.iOS-27-2",
                name: "iOS 27.2",
                version: "27.2",
                platform: "iOS",
                isAvailable: true
            )
        ]
    }

    func clone(udid: String, newName: String) throws(XCLaneError) -> String {
        lock.lock()
        defer { lock.unlock() }
        cloneSeq += 1
        let clonedUDID = "CLONE-UDID-\(cloneSeq)"
        devices.append(
            SimctlDevice(
                udid: clonedUDID,
                name: newName,
                state: "Shutdown",
                isAvailable: true,
                runtimeIdentifier: "com.apple.CoreSimulator.SimRuntime.iOS-27-2",
                deviceTypeIdentifier: "com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro"
            )
        )
        return clonedUDID
    }

    func create(name: String, deviceTypeIdentifier: String, runtimeIdentifier: String) throws(XCLaneError) -> String {
        try clone(udid: "BASELINE-PRO", newName: name)
    }

    func boot(udid: String) throws(XCLaneError) {}
    func shutdown(udid: String) throws(XCLaneError) {}
    func delete(udid: String) throws(XCLaneError) {}
}

private final class V051LockedMessages: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String] = []

    func append(_ message: String) {
        lock.lock()
        values.append(message)
        lock.unlock()
    }

    func snapshot() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return values
    }
}
