import Foundation
import Testing
@testable import XCLaneCore
@testable import XCLaneMCP

@Suite("XCLaneMCPServer JSON-RPC 2.0", .serialized)
struct MCPServerTests {
    private func makeIsolatedServer() -> (server: XCLaneMCPServer, tempDir: URL) {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("xclane-mcp-test-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        var env = ProcessInfo.processInfo.environment
        env["XCLANE_HOME"] = tempDir.appendingPathComponent("home").path
        env["XCLANE_CONFIG"] = tempDir.appendingPathComponent("config.json").path
        let server = XCLaneMCPServer(env: env, home: tempDir.path, defaultCwd: tempDir.path)
        return (server, tempDir)
    }

    private func decodeJSON(_ line: String) throws -> [String: JSONValue] {
        let data = try #require(line.data(using: .utf8))
        let val = try JSONDecoder().decode(JSONValue.self, from: data)
        return try #require(val.objectValue)
    }

    private func extractContentText(_ response: [String: JSONValue]) throws -> String {
        let contentVal = try #require(response["result"]?.objectValue?["content"])
        guard case .array(let items) = contentVal else {
            throw NSError(domain: "MCPServerTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "Expected array content"])
        }
        return try #require(items.first?.objectValue?["text"]?.stringValue)
    }

    @Test("Initialize negotiates 2024-11-05, 2025-03-26, and 2025-06-18 protocol versions")
    func initializeNegotiation() async throws {
        let (server, tempDir) = makeIsolatedServer()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let req2025 = #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"test","version":"1.0"}}}"#
        let respLine1 = try #require(await server.handleLine(req2025))
        let obj1 = try decodeJSON(respLine1)
        #expect(obj1["jsonrpc"] == .string("2.0"))
        #expect(obj1["id"] == .int(1))
        #expect(obj1["result"]?.objectValue?["protocolVersion"] == .string("2025-03-26"))

        let req202506 = #"{"jsonrpc":"2.0","id":3,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}"#
        let respLine3 = try #require(await server.handleLine(req202506))
        let obj3 = try decodeJSON(respLine3)
        #expect(obj3["result"]?.objectValue?["protocolVersion"] == .string("2025-06-18"))

        let req2024 = #"{"jsonrpc":"2.0","id":"init-2","method":"initialize","params":{"protocolVersion":"2024-11-05"}}"#
        let respLine2 = try #require(await server.handleLine(req2024))
        let obj2 = try decodeJSON(respLine2)
        #expect(obj2["id"] == .string("init-2"))
        #expect(obj2["result"]?.objectValue?["protocolVersion"] == .string("2024-11-05"))
    }

    @Test("notifications/initialized produces no response and ping returns empty object")
    func notificationAndPing() async throws {
        let (server, tempDir) = makeIsolatedServer()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let notif = #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#
        let notifResp = await server.handleLine(notif)
        #expect(notifResp == nil)

        let ping = #"{"jsonrpc":"2.0","id":42,"method":"ping"}"#
        let pingResp = try #require(await server.handleLine(ping))
        let obj = try decodeJSON(pingResp)
        #expect(obj["id"] == .int(42))
        #expect(obj["result"] == .object([:]))
    }

    @Test("tools/list exposes all 8 required xclane tools")
    func toolsListExposesAllEightTools() async throws {
        let (server, tempDir) = makeIsolatedServer()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let req = #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#
        let respLine = try #require(await server.handleLine(req))
        let obj = try decodeJSON(respLine)
        guard case .array(let tools) = obj["result"]?.objectValue?["tools"] else {
            Issue.record("Expected tools array")
            return
        }

        let names = Set(tools.compactMap { $0.objectValue?["name"]?.stringValue })
        #expect(names == [
            "xclane_build",
            "xclane_test",
            "xclane_run",
            "xclane_job",
            "xclane_status",
            "xclane_lanes",
            "xclane_sim",
            "xclane_doctor",
        ])
    }

    @Test("tools/call executes xclane_status and xclane_doctor cleanly")
    func toolsCallStatusAndDoctor() async throws {
        let (server, tempDir) = makeIsolatedServer()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let statusReq = #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"xclane_status","arguments":{}}}"#
        let statusLine = try #require(await server.handleLine(statusReq))
        let statusObj = try decodeJSON(statusLine)
        let statusResult = try #require(statusObj["result"]?.objectValue)
        #expect(statusResult["isError"] == .bool(false))
        guard case .array(let content) = statusResult["content"],
              let text = content.first?.objectValue?["text"]?.stringValue
        else {
            Issue.record("Missing text content in xclane_status result")
            return
        }
        #expect(text.contains(#""ok" : true"#))

        let doctorReq = #"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"xclane_doctor","arguments":{"checkEnv":true}}}"#
        let doctorLine = try #require(await server.handleLine(doctorReq))
        let doctorObj = try decodeJSON(doctorLine)
        let doctorResult = try #require(doctorObj["result"]?.objectValue)
        #expect(doctorResult["content"] != nil)
    }

    @Test("Invalid JSON, unknown method, and unknown tool return structured errors")
    func errorHandling() async throws {
        let (server, tempDir) = makeIsolatedServer()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let parseLine = try #require(await server.handleLine("{bad json"))
        let parseObj = try decodeJSON(parseLine)
        #expect(parseObj["error"]?.objectValue?["code"] == .int(JSONRPCError.parseErrorCode))

        let methodLine = try #require(await server.handleLine(#"{"jsonrpc":"2.0","id":9,"method":"nonexistent"}"#))
        let methodObj = try decodeJSON(methodLine)
        #expect(methodObj["error"]?.objectValue?["code"] == .int(JSONRPCError.methodNotFoundCode))

        let unknownTool = #"{"jsonrpc":"2.0","id":10,"method":"tools/call","params":{"name":"does_not_exist","arguments":{}}}"#
        let toolLine = try #require(await server.handleLine(unknownTool))
        let toolObj = try decodeJSON(toolLine)
        #expect(toolObj["result"]?.objectValue?["isError"] == .bool(true))
    }

    @Test("xclane_build and xclane_test advertise full schemas including testPlan, onlyTesting, skipTesting, waitSeconds, and stallTimeoutSeconds")
    func buildAndTestSchemasAreComplete() async throws {
        let (server, tempDir) = makeIsolatedServer()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let req = #"{"jsonrpc":"2.0","id":20,"method":"tools/list"}"#
        let respLine = try #require(await server.handleLine(req))
        let obj = try decodeJSON(respLine)
        guard case .array(let tools) = obj["result"]?.objectValue?["tools"] else {
            Issue.record("Expected tools array")
            return
        }

        let byName = Dictionary(uniqueKeysWithValues: tools.compactMap { tool -> (String, [String: JSONValue])? in
            guard let o = tool.objectValue, let n = o["name"]?.stringValue else { return nil }
            return (n, o)
        })

        let buildProps = try #require(byName["xclane_build"]?["inputSchema"]?.objectValue?["properties"]?.objectValue)
        #expect(buildProps["waitSeconds"] != nil)
        #expect(buildProps["stallTimeoutSeconds"] != nil)
        #expect(buildProps["background"] != nil)

        let testProps = try #require(byName["xclane_test"]?["inputSchema"]?.objectValue?["properties"]?.objectValue)
        #expect(testProps["testPlan"] != nil)
        #expect(testProps["onlyTesting"] != nil)
        #expect(testProps["skipTesting"] != nil)
        #expect(testProps["shards"] != nil)
        #expect(testProps["waitSeconds"] != nil)
        #expect(testProps["stallTimeoutSeconds"] != nil)
        #expect(testProps["background"] != nil)

        let lanesProps = try #require(byName["xclane_lanes"]?["inputSchema"]?.objectValue?["properties"]?.objectValue)
        #expect(lanesProps["lane"] != nil)
        #expect(lanesProps["count"] != nil)
        #expect(lanesProps["force"] != nil)
        #expect(lanesProps["ifIdle"] != nil)
        #expect(lanesProps["lowPriority"] != nil)
        #expect(lanesProps["background"] != nil)

        let runProps = try #require(byName["xclane_run"]?["inputSchema"]?.objectValue?["properties"]?.objectValue)
        #expect(runProps["background"] != nil)

        let jobProps = try #require(byName["xclane_job"]?["inputSchema"]?.objectValue?["properties"]?.objectValue)
        #expect(jobProps["action"] != nil)
        #expect(jobProps["jobId"] != nil)
        #expect(jobProps["timeoutSeconds"] != nil)
    }

    @Test("notifications/cancelled returns nil, JSONRPCID is Hashable, and notifications/progress encodes cleanly")
    func cancellationAndProgressNotifications() async throws {
        let (server, tempDir) = makeIsolatedServer()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let cancelNotif = #"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":999}}"#
        let resp = await server.handleLine(cancelNotif)
        #expect(resp == nil)

        let idSet: Set<JSONRPCID> = [.int(1), .string("abc"), .null]
        #expect(idSet.count == 3)

        let notif = JSONRPCNotification(
            method: "notifications/progress",
            params: .object([
                "progressToken": .string("tok-1"),
                "progress": .int(2),
                "message": .string("Slot 1 acquired"),
            ])
        )
        let encoded = MCPProtocol.encodeNotification(notif)
        let decoded = try decodeJSON(encoded)
        #expect(decoded["jsonrpc"] == .string("2.0"))
        #expect(decoded["method"] == .string("notifications/progress"))
        #expect(decoded["params"]?.objectValue?["progressToken"] == .string("tok-1"))
        #expect(decoded["params"]?.objectValue?["progress"] == .int(2))
    }

    @Test("ProcessRunner.analyzeProcessTreeActivity handles exiting, new, and stagnant descendant processes")
    func analyzeProcessTreeActivityHandlesTreeChurn() {
        let rootPID: Int32 = 100

        // Case 1: High-CPU child exits between snap1 & snap2 while surviving child advances CPU
        let before1 = [
            ProcessSnapshot(pid: 100, ppid: 1, name: "xcodebuild", totalCPUTimeNs: 10_000_000),
            ProcessSnapshot(pid: 101, ppid: 100, name: "SWBBuildService", totalCPUTimeNs: 20_000_000),
            ProcessSnapshot(pid: 102, ppid: 101, name: "swift-frontend", totalCPUTimeNs: 900_000_000),
            ProcessSnapshot(pid: 103, ppid: 101, name: "swift-frontend", totalCPUTimeNs: 50_000_000),
        ]
        let after1 = [
            ProcessSnapshot(pid: 100, ppid: 1, name: "xcodebuild", totalCPUTimeNs: 10_000_000),
            ProcessSnapshot(pid: 101, ppid: 100, name: "SWBBuildService", totalCPUTimeNs: 21_000_000),
            ProcessSnapshot(pid: 103, ppid: 101, name: "swift-frontend", totalCPUTimeNs: 180_000_000),
        ]
        let res1 = ProcessRunner.analyzeProcessTreeActivity(rootPID: rootPID, before: before1, after: after1)
        #expect(res1.deltaCPUNs == 131_000_000)
        #expect(res1.treeChanged)

        // Case 2: New descendant spawns with 0ns yet -> treeChanged == true prevents false stall
        let before2 = [
            ProcessSnapshot(pid: 100, ppid: 1, name: "xcodebuild", totalCPUTimeNs: 10_000_000),
            ProcessSnapshot(pid: 101, ppid: 100, name: "SWBBuildService", totalCPUTimeNs: 20_000_000),
        ]
        let after2 = [
            ProcessSnapshot(pid: 100, ppid: 1, name: "xcodebuild", totalCPUTimeNs: 10_000_000),
            ProcessSnapshot(pid: 101, ppid: 100, name: "SWBBuildService", totalCPUTimeNs: 20_000_000),
            ProcessSnapshot(pid: 104, ppid: 101, name: "swift-frontend", totalCPUTimeNs: 0),
        ]
        let res2 = ProcessRunner.analyzeProcessTreeActivity(rootPID: rootPID, before: before2, after: after2)
        #expect(res2.deltaCPUNs == 0)
        #expect(res2.treeChanged)

        // Case 3: Unchanged stagnant process tree reports 0 CPU delta and treeChanged == false
        let res3 = ProcessRunner.analyzeProcessTreeActivity(rootPID: rootPID, before: before2, after: before2)
        #expect(res3.deltaCPUNs == 0)
        #expect(!res3.treeChanged)
    }

    @Test("background xclane_run integrates with xclane_job list, wait, and cancel")
    func backgroundJobLifecycle() async throws {
        let (server, tempDir) = makeIsolatedServer()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let repoDir = tempDir.appendingPathComponent("repo")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        try Data("hello".utf8).write(to: repoDir.appendingPathComponent("file.txt"))
        _ = try ProcessRunner.runSync(executable: "git", arguments: ["init"], cwd: repoDir.path)
        _ = try ProcessRunner.runSync(executable: "git", arguments: ["config", "user.email", "test@example.com"], cwd: repoDir.path)
        _ = try ProcessRunner.runSync(executable: "git", arguments: ["config", "user.name", "Test"], cwd: repoDir.path)
        _ = try ProcessRunner.runSync(executable: "git", arguments: ["add", "."], cwd: repoDir.path)
        _ = try ProcessRunner.runSync(executable: "git", arguments: ["commit", "-m", "init"], cwd: repoDir.path)

        let repoArg = repoDir.path
        let startReq = #"{"jsonrpc":"2.0","id":30,"method":"tools/call","params":{"name":"xclane_run","arguments":{"cwd":"\#(repoArg)","command":["/bin/sh","-c","echo bg-ok"],"background":true,"noYield":true}}}"#
        let startResp = try decodeJSON(try #require(await server.handleLine(startReq)))
        let startText = try extractContentText(startResp)
        let startEnvelope = try decodeJSON(startText)
        let jobId = try #require(startEnvelope["data"]?.objectValue?["jobId"]?.stringValue)

        let listReq = #"{"jsonrpc":"2.0","id":31,"method":"tools/call","params":{"name":"xclane_job","arguments":{"action":"list"}}}"#
        let listResp = try decodeJSON(try #require(await server.handleLine(listReq)))
        let listText = try extractContentText(listResp)
        #expect(listText.contains(jobId))

        let waitReq = #"{"jsonrpc":"2.0","id":32,"method":"tools/call","params":{"name":"xclane_job","arguments":{"action":"wait","jobId":"\#(jobId)","timeoutSeconds":60}}}"#
        let waitResp = try decodeJSON(try #require(await server.handleLine(waitReq)))
        let waitText = try extractContentText(waitResp)
        let waitEnvelope = try decodeJSON(waitText)
        #expect(waitEnvelope["data"]?.objectValue?["state"] == .string("completed"))
        #expect(waitEnvelope["data"]?.objectValue?["isError"] == .bool(false))

        // Launch a sleeping job and cancel it via xclane_job action=cancel
        let sleepReq = #"{"jsonrpc":"2.0","id":33,"method":"tools/call","params":{"name":"xclane_run","arguments":{"cwd":"\#(repoArg)","command":["/bin/sleep","60"],"background":true,"noYield":true}}}"#
        let sleepResp = try decodeJSON(try #require(await server.handleLine(sleepReq)))
        let sleepText = try extractContentText(sleepResp)
        let sleepJobId = try #require(try decodeJSON(sleepText)["data"]?.objectValue?["jobId"]?.stringValue)

        let cancelReq = #"{"jsonrpc":"2.0","id":34,"method":"tools/call","params":{"name":"xclane_job","arguments":{"action":"cancel","jobId":"\#(sleepJobId)"}}}"#
        let cancelResp = try decodeJSON(try #require(await server.handleLine(cancelReq)))
        let cancelText = try extractContentText(cancelResp)
        let cancelEnvelope = try decodeJSON(cancelText)
        #expect(cancelEnvelope["data"]?.objectValue?["state"] == .string("cancelled"))
    }

    @Test("xclane_lanes (and legacy xclane_slots) action=warm supports ifIdle and background job execution")
    func slotsWarmToolSupportsIfIdleAndBackground() async throws {
        let (server, tempDir) = makeIsolatedServer()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let repoDir = tempDir.appendingPathComponent("repo")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        try Data("let x = 1\n".utf8).write(to: repoDir.appendingPathComponent("App.swift"))
        _ = try ProcessRunner.runSync(executable: "git", arguments: ["init", "-b", "main"], cwd: repoDir.path)
        _ = try ProcessRunner.runSync(executable: "git", arguments: ["config", "user.email", "test@example.com"], cwd: repoDir.path)
        _ = try ProcessRunner.runSync(executable: "git", arguments: ["config", "user.name", "Test"], cwd: repoDir.path)
        _ = try ProcessRunner.runSync(executable: "git", arguments: ["add", "."], cwd: repoDir.path)
        _ = try ProcessRunner.runSync(executable: "git", arguments: ["commit", "-m", "init"], cwd: repoDir.path)

        let homeRoot = tempDir.appendingPathComponent("home").path
        let lease = try XcodeGUIWatcher.acquireLease(root: homeRoot, reason: "MCP warm skip", timeoutSeconds: 30)
        defer { _ = try? XcodeGUIWatcher.releaseLease(root: homeRoot, id: lease.id) }

        for toolName in ["xclane_lanes", "xclane_slots"] {
            let warmReq = #"{"jsonrpc":"2.0","id":40,"method":"tools/call","params":{"name":"\#(toolName)","arguments":{"action":"warm","cwd":"\#(repoDir.path)","scheme":"App","ifIdle":true,"background":true}}}"#
            let warmResp = try decodeJSON(try #require(await server.handleLine(warmReq)))
            let warmEnvelope = try decodeJSON(try extractContentText(warmResp))
            let jobId = try #require(warmEnvelope["data"]?.objectValue?["jobId"]?.stringValue)

            let waitReq = #"{"jsonrpc":"2.0","id":41,"method":"tools/call","params":{"name":"xclane_job","arguments":{"action":"wait","jobId":"\#(jobId)","timeoutSeconds":30}}}"#
            let waitResp = try decodeJSON(try #require(await server.handleLine(waitReq)))
            let waitEnvelope = try decodeJSON(try extractContentText(waitResp))
            #expect(waitEnvelope["data"]?.objectValue?["state"] == .string("completed"))
            let resultText = try #require(waitEnvelope["data"]?.objectValue?["resultText"]?.stringValue)
            let inner = try decodeJSON(resultText)
            #expect(inner["data"]?.objectValue?["skippedReason"] == .string("xcode_gui_busy"))
        }
    }
}
