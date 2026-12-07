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

    private func extractStructuredContent(_ response: [String: JSONValue]) throws -> [String: JSONValue] {
        try #require(response["result"]?.objectValue?["structuredContent"]?.objectValue)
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
        let text = try extractContentText(statusObj)
        #expect(text.contains("### XCLane Status"))
        let structured = try extractStructuredContent(statusObj)
        #expect(structured["ok"] == .bool(true))
        #expect(structured["tool"] == .string("xclane_status"))

        let doctorReq = #"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"xclane_doctor","arguments":{"checkEnv":true}}}"#
        let doctorLine = try #require(await server.handleLine(doctorReq))
        let doctorObj = try decodeJSON(doctorLine)
        let doctorResult = try #require(doctorObj["result"]?.objectValue)
        #expect(doctorResult["content"] != nil)
        #expect(doctorResult["structuredContent"] != nil)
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
        #expect(startText.contains("Started background xclane_run"))
        let startEnvelope = try extractStructuredContent(startResp)
        let jobId = try #require(startEnvelope["data"]?.objectValue?["jobId"]?.stringValue)

        let listReq = #"{"jsonrpc":"2.0","id":31,"method":"tools/call","params":{"name":"xclane_job","arguments":{"action":"list"}}}"#
        let listResp = try decodeJSON(try #require(await server.handleLine(listReq)))
        let listText = try extractContentText(listResp)
        #expect(listText.contains(jobId))

        let waitReq = #"{"jsonrpc":"2.0","id":32,"method":"tools/call","params":{"name":"xclane_job","arguments":{"action":"wait","jobId":"\#(jobId)","timeoutSeconds":60}}}"#
        let waitResp = try decodeJSON(try #require(await server.handleLine(waitReq)))
        let waitEnvelope = try extractStructuredContent(waitResp)
        #expect(waitEnvelope["data"]?.objectValue?["state"] == .string("completed"))
        #expect(waitEnvelope["data"]?.objectValue?["isError"] == .bool(false))

        // Launch a sleeping job and cancel it via xclane_job action=cancel
        let sleepReq = #"{"jsonrpc":"2.0","id":33,"method":"tools/call","params":{"name":"xclane_run","arguments":{"cwd":"\#(repoArg)","command":["/bin/sleep","60"],"background":true,"noYield":true}}}"#
        let sleepResp = try decodeJSON(try #require(await server.handleLine(sleepReq)))
        let sleepJobId = try #require(try extractStructuredContent(sleepResp)["data"]?.objectValue?["jobId"]?.stringValue)

        let cancelReq = #"{"jsonrpc":"2.0","id":34,"method":"tools/call","params":{"name":"xclane_job","arguments":{"action":"cancel","jobId":"\#(sleepJobId)"}}}"#
        let cancelResp = try decodeJSON(try #require(await server.handleLine(cancelReq)))
        let cancelEnvelope = try extractStructuredContent(cancelResp)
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
            let warmEnvelope = try extractStructuredContent(warmResp)
            let jobId = try #require(warmEnvelope["data"]?.objectValue?["jobId"]?.stringValue)

            let waitReq = #"{"jsonrpc":"2.0","id":41,"method":"tools/call","params":{"name":"xclane_job","arguments":{"action":"wait","jobId":"\#(jobId)","timeoutSeconds":30}}}"#
            let waitResp = try decodeJSON(try #require(await server.handleLine(waitReq)))
            let waitEnvelope = try extractStructuredContent(waitResp)
            #expect(waitEnvelope["data"]?.objectValue?["state"] == .string("completed"))
            let resultText = try #require(waitEnvelope["data"]?.objectValue?["resultText"]?.stringValue)
            #expect(resultText.contains("xcode_gui_busy"))
            let inner = try #require(waitEnvelope["data"]?.objectValue?["structuredResult"]?.objectValue)
            #expect(inner["data"]?.objectValue?["skippedReason"] == .string("xcode_gui_busy"))
        }
    }

    @Test("Initialize advertises resources & logging; resources/list & resources/read serve MCP App HTML and support override")
    func resourcesAndAppMetadata() async throws {
        let (server, tempDir) = makeIsolatedServer()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let initReq = #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}"#
        let initObj = try decodeJSON(try #require(await server.handleLine(initReq)))
        let caps = try #require(initObj["result"]?.objectValue?["capabilities"]?.objectValue)
        #expect(caps["tools"] != nil)
        #expect(caps["resources"] != nil)
        #expect(caps["logging"] != nil)

        let resListReq = #"{"jsonrpc":"2.0","id":2,"method":"resources/list"}"#
        let resListObj = try decodeJSON(try #require(await server.handleLine(resListReq)))
        guard case .array(let resources) = resListObj["result"]?.objectValue?["resources"],
              let firstRes = resources.first?.objectValue
        else {
            Issue.record("Expected resources array")
            return
        }
        #expect(firstRes["uri"] == .string(XCLaneMCPServer.uiResourceURI))
        #expect(firstRes["mimeType"] == .string(XCLaneMCPServer.uiResourceMimeType))
        #expect(firstRes["_meta"]?.objectValue?["ui"]?.objectValue?["prefersBorder"] == .bool(false))

        let resReadReq = #"{"jsonrpc":"2.0","id":3,"method":"resources/read","params":{"uri":"ui://xclane/app.html"}}"#
        let resReadObj = try decodeJSON(try #require(await server.handleLine(resReadReq)))
        guard case .array(let contents) = resReadObj["result"]?.objectValue?["contents"],
              let item = contents.first?.objectValue,
              let html = item["text"]?.stringValue
        else {
            Issue.record("Expected contents array from resources/read")
            return
        }
        #expect(item["uri"] == .string(XCLaneMCPServer.uiResourceURI))
        #expect(item["mimeType"] == .string(XCLaneMCPServer.uiResourceMimeType))
        #expect(html.contains("<!doctype html>"))
        #expect(html.contains("XCLane"))

        // Verify XCLANE_MCP_APP_HTML override path works
        let customHTMLPath = tempDir.appendingPathComponent("custom.html")
        try Data("<!doctype html><html><body>custom-xclane-ui</body></html>".utf8).write(to: customHTMLPath)
        var customEnv = server.env
        customEnv["XCLANE_MCP_APP_HTML"] = customHTMLPath.path
        let customServer = XCLaneMCPServer(env: customEnv, home: tempDir.path, defaultCwd: tempDir.path)
        let customRead = try decodeJSON(try #require(await customServer.handleLine(resReadReq)))
        if case .array(let customContents) = customRead["result"]?.objectValue?["contents"] {
            #expect(customContents.first?.objectValue?["text"] == .string("<!doctype html><html><body>custom-xclane-ui</body></html>"))
        } else {
            Issue.record("Missing custom contents")
        }

        // Verify toolDefinitions carry title, annotations, and _meta UI metadata
        let listReq = #"{"jsonrpc":"2.0","id":4,"method":"tools/list"}"#
        let listObj = try decodeJSON(try #require(await server.handleLine(listReq)))
        guard case .array(let tools) = listObj["result"]?.objectValue?["tools"] else {
            Issue.record("Expected tools array")
            return
        }
        for toolVal in tools {
            let tool = try #require(toolVal.objectValue)
            #expect(tool["title"]?.stringValue?.isEmpty == false)
            #expect(tool["annotations"]?.objectValue?["readOnlyHint"] != nil)
            #expect(tool["_meta"]?.objectValue?["ui"]?.objectValue?["resourceUri"] == .string(XCLaneMCPServer.uiResourceURI))
            #expect(tool["_meta"]?.objectValue?["ui/resourceUri"] == .string(XCLaneMCPServer.uiResourceURI))
            if tool["name"] == .string("xclane_status") {
                let entrypoints = tool["_meta"]?.objectValue?["com.google.antigravity/ui"]?.objectValue?["entrypoints"]
                #expect(entrypoints != nil)
            }
        }
    }

    @Test("logging/setLevel gates notifications/message emission")
    func loggingSetLevelGatesNotifications() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("xclane-mcp-log-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let repoDir = tempDir.appendingPathComponent("repo")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        try Data("let a = 1\n".utf8).write(to: repoDir.appendingPathComponent("A.swift"))
        _ = try ProcessRunner.runSync(executable: "git", arguments: ["init", "-b", "main"], cwd: repoDir.path)
        _ = try ProcessRunner.runSync(executable: "git", arguments: ["config", "user.email", "test@example.com"], cwd: repoDir.path)
        _ = try ProcessRunner.runSync(executable: "git", arguments: ["config", "user.name", "Test"], cwd: repoDir.path)
        _ = try ProcessRunner.runSync(executable: "git", arguments: ["add", "."], cwd: repoDir.path)
        _ = try ProcessRunner.runSync(executable: "git", arguments: ["commit", "-m", "init"], cwd: repoDir.path)

        var env = ProcessInfo.processInfo.environment
        env["XCLANE_HOME"] = tempDir.appendingPathComponent("home").path
        env["XCLANE_CONFIG"] = tempDir.appendingPathComponent("config.json").path

        final class CapturedNotifs: @unchecked Sendable {
            private let lock = NSLock()
            private var items: [String] = []
            func append(_ s: String) { lock.lock(); items.append(s); lock.unlock() }
            func all() -> [String] { lock.lock(); defer { lock.unlock() }; return items }
        }
        let captured = CapturedNotifs()
        let server = XCLaneMCPServer(
            env: env,
            home: tempDir.path,
            defaultCwd: tempDir.path,
            onNotification: { captured.append($0) }
        )

        // Before logging/setLevel, no notifications/message should be emitted
        let run1 = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"xclane_run","arguments":{"cwd":"\#(repoDir.path)","command":["/bin/echo","hi"],"noYield":true}}}"#
        _ = await server.handleLine(run1)
        let beforeLogs = captured.all().filter { $0.contains("notifications/message") }
        #expect(beforeLogs.isEmpty)

        // Set log level to info -> info notifications should arrive
        let setInfo = #"{"jsonrpc":"2.0","id":2,"method":"logging/setLevel","params":{"level":"info"}}"#
        let setResp = try decodeJSON(try #require(await server.handleLine(setInfo)))
        #expect(setResp["result"] == .object([:]))

        let run2 = #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"xclane_run","arguments":{"cwd":"\#(repoDir.path)","command":["/bin/echo","hi2"],"noYield":true}}}"#
        _ = await server.handleLine(run2)
        let afterInfoLogs = captured.all().filter { $0.contains("notifications/message") }
        #expect(!afterInfoLogs.isEmpty)
    }

    @Test("XcodeBuildProgressParser extracts targets, compiles, test counts, errors, and throttles")
    func xcodeBuildProgressParserExtractsMilestones() {
        final class Collector: @unchecked Sendable {
            private let lock = NSLock()
            private var list: [String] = []
            func push(_ s: String) { lock.lock(); list.append(s); lock.unlock() }
            func all() -> [String] { lock.lock(); defer { lock.unlock() }; return list }
        }
        let collector = Collector()
        let parser = XcodeBuildProgressParser(minEmitInterval: .seconds(60)) { msg in
            collector.push(msg)
        }

        let sample = """
        === BUILD TARGET MyCore OF PROJECT MyApp WITH CONFIGURATION Debug ===
        SwiftCompile normal arm64 /tmp/Foo.swift
        SwiftCompile normal arm64 /tmp/Bar.swift
        /tmp/Foo.swift:42:9: error: cannot find 'missingVar' in scope
        Test Suite 'MyTests' started at 2026-12-05
        Test Case '-[MyTests testAlpha]' passed (0.012 seconds).
        Test Case '-[MyTests testBeta]' failed (0.020 seconds).
        ** BUILD FAILED **
        """
        parser.feed(Data(sample.utf8))
        parser.finish()

        let msgs = collector.all()
        #expect(msgs.contains("Building target MyCore"))
        #expect(msgs.contains("Compiling Foo.swift (1 file)"))
        // Bar.swift was throttled because minEmitInterval=60s
        #expect(!msgs.contains("Compiling Bar.swift (2 files)"))
        #expect(msgs.contains("Error in Foo.swift:42: cannot find 'missingVar' in scope"))
        #expect(msgs.contains("Running suite MyTests"))
        #expect(msgs.contains("Test failed: -[MyTests testBeta] (1 passed, 1 failed)"))
        #expect(msgs.contains("Build failed"))
    }

    @Test("initialize instructions, prompts/list+get, xclane:// resources/templates, and anthropic/openai _meta hints")
    func claudeAndCodexExtras() async throws {
        let (server, tempDir) = makeIsolatedServer()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let repoDir = tempDir.appendingPathComponent("repo")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        try Data("let a = 1\n".utf8).write(to: repoDir.appendingPathComponent("A.swift"))
        _ = try ProcessRunner.runSync(executable: "git", arguments: ["init", "-b", "main"], cwd: repoDir.path)
        _ = try ProcessRunner.runSync(executable: "git", arguments: ["config", "user.email", "test@example.com"], cwd: repoDir.path)
        _ = try ProcessRunner.runSync(executable: "git", arguments: ["config", "user.name", "Test"], cwd: repoDir.path)
        _ = try ProcessRunner.runSync(executable: "git", arguments: ["add", "."], cwd: repoDir.path)
        _ = try ProcessRunner.runSync(executable: "git", arguments: ["commit", "-m", "init"], cwd: repoDir.path)

        // 1. initialize instructions and prompts capability
        let initReq = #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}"#
        let initObj = try decodeJSON(try #require(await server.handleLine(initReq)))
        let initRes = try #require(initObj["result"]?.objectValue)
        #expect(initRes["capabilities"]?.objectValue?["prompts"] != nil)
        let instructions = try #require(initRes["instructions"]?.stringValue)
        #expect(instructions.contains("xclane_build"))
        #expect(instructions.contains("fastAgent"))

        // 2. prompts/list and prompts/get
        let promptsListObj = try decodeJSON(try #require(await server.handleLine(#"{"jsonrpc":"2.0","id":2,"method":"prompts/list"}"#)))
        guard case .array(let promptItems) = promptsListObj["result"]?.objectValue?["prompts"] else {
            Issue.record("Expected prompts array")
            return
        }
        let promptNames = Set(promptItems.compactMap { $0.objectValue?["name"]?.stringValue })
        #expect(promptNames == ["build", "test", "fix-build", "status", "doctor"])

        let getReq = #"{"jsonrpc":"2.0","id":3,"method":"prompts/get","params":{"name":"test","arguments":{"scheme":"AppScheme","shards":"3","affected":"true"}}}"#
        let getObj = try decodeJSON(try #require(await server.handleLine(getReq)))
        guard case .array(let msgs) = getObj["result"]?.objectValue?["messages"],
              let promptText = msgs.first?.objectValue?["content"]?.objectValue?["text"]?.stringValue
        else {
            Issue.record("Missing messages in prompts/get")
            return
        }
        #expect(promptText.contains("AppScheme"))
        #expect(promptText.contains("shards: 3"))
        #expect(promptText.contains("affected: true"))

        let badPromptObj = try decodeJSON(try #require(await server.handleLine(#"{"jsonrpc":"2.0","id":4,"method":"prompts/get","params":{"name":"nonexistent"}}"#)))
        #expect(badPromptObj["error"]?.objectValue?["code"] == .int(JSONRPCError.invalidParamsCode))

        // 3. tools/list _meta hints (anthropic/alwaysLoad & openai/toolInvocation)
        let toolsObj = try decodeJSON(try #require(await server.handleLine(#"{"jsonrpc":"2.0","id":5,"method":"tools/list"}"#)))
        guard case .array(let tools) = toolsObj["result"]?.objectValue?["tools"] else {
            Issue.record("Expected tools array")
            return
        }
        for toolVal in tools {
            let tool = try #require(toolVal.objectValue)
            let name = try #require(tool["name"]?.stringValue)
            let meta = try #require(tool["_meta"]?.objectValue)
            #expect(meta["openai/toolInvocation/invoking"]?.stringValue?.isEmpty == false)
            #expect(meta["openai/toolInvocation/invoked"]?.stringValue?.isEmpty == false)
            if name == "xclane_build" || name == "xclane_test" || name == "xclane_status" {
                #expect(meta["anthropic/alwaysLoad"] == .bool(true))
            } else {
                #expect(meta["anthropic/alwaysLoad"] == nil)
            }
        }

        // 4. resources/list & resources/templates/list
        let resListObj = try decodeJSON(try #require(await server.handleLine(#"{"jsonrpc":"2.0","id":6,"method":"resources/list"}"#)))
        guard case .array(let resArr) = resListObj["result"]?.objectValue?["resources"] else {
            Issue.record("Expected resources array")
            return
        }
        let uris = Set(resArr.compactMap { $0.objectValue?["uri"]?.stringValue })
        #expect(uris == [
            XCLaneMCPServer.uiResourceURI,
            XCLaneMCPServer.statusResourceURI,
            XCLaneMCPServer.jobsResourceURI,
            XCLaneMCPServer.doctorResourceURI,
        ])

        let tmplObj = try decodeJSON(try #require(await server.handleLine(#"{"jsonrpc":"2.0","id":7,"method":"resources/templates/list"}"#)))
        guard case .array(let tmpls) = tmplObj["result"]?.objectValue?["resourceTemplates"] else {
            Issue.record("Expected resourceTemplates array")
            return
        }
        #expect(tmpls.first?.objectValue?["uriTemplate"] == .string(XCLaneMCPServer.jobLogTemplateURI))

        // 5. Read static/live data resources + run a job and read its log template + check maxResultSizeChars
        for resURI in [XCLaneMCPServer.statusResourceURI, XCLaneMCPServer.jobsResourceURI, XCLaneMCPServer.doctorResourceURI] {
            let readReq = #"{"jsonrpc":"2.0","id":8,"method":"resources/read","params":{"uri":"\#(resURI)"}}"#
            let readObj = try decodeJSON(try #require(await server.handleLine(readReq)))
            guard case .array(let contents) = readObj["result"]?.objectValue?["contents"],
                  let text = contents.first?.objectValue?["text"]?.stringValue
            else {
                Issue.record("Missing contents for \(resURI)")
                return
            }
            #expect(!text.isEmpty)
        }

        let runReq = #"{"jsonrpc":"2.0","id":9,"method":"tools/call","params":{"name":"xclane_run","arguments":{"cwd":"\#(repoDir.path)","command":["/bin/sh","-c","echo template-log-marker"],"noYield":true}}}"#
        let runObj = try decodeJSON(try #require(await server.handleLine(runReq)))
        #expect(runObj["result"]?.objectValue?["_meta"]?.objectValue?["anthropic/maxResultSizeChars"] == .int(200_000))

        let jobListObj = try decodeJSON(try #require(await server.handleLine(#"{"jsonrpc":"2.0","id":10,"method":"tools/call","params":{"name":"xclane_job","arguments":{"action":"list"}}}"#)))
        let jobListData = try extractStructuredContent(jobListObj)["data"]
        guard case .array(let jobsArr) = jobListData,
              let jobId = jobsArr.first?.objectValue?["jobId"]?.stringValue
        else {
            Issue.record("Expected recorded job in list")
            return
        }

        let jobLogObj = try decodeJSON(try #require(await server.handleLine(#"{"jsonrpc":"2.0","id":11,"method":"tools/call","params":{"name":"xclane_job","arguments":{"action":"log","jobId":"\#(jobId)"}}}"#)))
        #expect(jobLogObj["result"]?.objectValue?["_meta"]?.objectValue?["anthropic/maxResultSizeChars"] == .int(200_000))

        let jobStatusObj = try decodeJSON(try #require(await server.handleLine(#"{"jsonrpc":"2.0","id":14,"method":"tools/call","params":{"name":"xclane_job","arguments":{"action":"status","jobId":"\#(jobId)"}}}"#)))
        #expect(jobStatusObj["result"]?.objectValue?["_meta"]?.objectValue?["anthropic/maxResultSizeChars"] == .int(200_000))

        let jobWaitObj = try decodeJSON(try #require(await server.handleLine(#"{"jsonrpc":"2.0","id":15,"method":"tools/call","params":{"name":"xclane_job","arguments":{"action":"wait","jobId":"\#(jobId)","timeoutSeconds":5}}}"#)))
        #expect(jobWaitObj["result"]?.objectValue?["_meta"]?.objectValue?["anthropic/maxResultSizeChars"] == .int(200_000))

        let resLogObj = try decodeJSON(try #require(await server.handleLine(#"{"jsonrpc":"2.0","id":12,"method":"resources/read","params":{"uri":"xclane://jobs/\#(jobId)/log"}}"#)))
        guard case .array(let logContents) = resLogObj["result"]?.objectValue?["contents"],
              let logText = logContents.first?.objectValue?["text"]?.stringValue
        else {
            Issue.record("Missing job log contents via resources/read")
            return
        }
        #expect(logText.contains("template-log-marker"))

        let badResObj = try decodeJSON(try #require(await server.handleLine(#"{"jsonrpc":"2.0","id":13,"method":"resources/read","params":{"uri":"xclane://jobs/does-not-exist/log"}}"#)))
        #expect(badResObj["error"]?.objectValue?["code"] == .int(JSONRPCError.invalidParamsCode))
    }

    @Test("XcodeBuildProgressParser keeps interleaved stdout/stderr chunks isolated and formatter preserves shard UDID and logPath")
    func interleavedStreamsAndShardMarkdown() {
        final class Collector: @unchecked Sendable {
            private let lock = NSLock()
            private var list: [String] = []
            func push(_ s: String) { lock.lock(); list.append(s); lock.unlock() }
            func all() -> [String] { lock.lock(); defer { lock.unlock() }; return list }
        }
        let collector = Collector()
        let parser = XcodeBuildProgressParser(minEmitInterval: .zero) { collector.push($0) }

        parser.feed(Data("=== BUILD TARGET AppCore ".utf8), stream: .stdout)
        parser.feed(Data("/tmp/Broken.swift:12:5: ".utf8), stream: .stderr)
        parser.feed(Data("OF PROJECT App WITH CONFIGURATION Debug ===\n".utf8), stream: .stdout)
        parser.feed(Data("error: missing return\n".utf8), stream: .stderr)
        parser.finish()

        let msgs = collector.all()
        #expect(msgs.contains("Building target AppCore"))
        #expect(msgs.contains("Error in Broken.swift:12: missing return"))

        let summary = BuildSummary(
            ok: false,
            exitCode: 65,
            slot: 1,
            durationSeconds: 12.0,
            syncedFiles: 1,
            compiledSwiftFiles: 3,
            shards: [
                TestShardSummary(
                    shard: 1,
                    simulator: "UDID-SHARD-1",
                    simulatorName: "iPhone 18 Pro #1",
                    testCount: 10,
                    passed: 9,
                    failed: 1,
                    skipped: 0,
                    exitCode: 65,
                    durationSeconds: 4.5,
                    logPath: "/tmp/shard1.log"
                )
            ]
        )
        let md = MCPMarkdownFormatter.formatBuildSummary(summary, summary: "Tests failed")
        #expect(md.contains("UDID-SHARD-1"))
        #expect(md.contains("exit `65`"))
        #expect(md.contains("/tmp/shard1.log"))
    }
}
