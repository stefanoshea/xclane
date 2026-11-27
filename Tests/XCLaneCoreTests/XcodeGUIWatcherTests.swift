import Foundation
import Testing
@testable import XCLaneCore

private final class MockProcessInspector: ProcessInspecting, @unchecked Sendable {
    private let lock = NSLock()
    private var sequences: [[ProcessSnapshot]]
    private var index = 0
    private let alivePIDs: Set<Int32>

    init(sequences: [[ProcessSnapshot]], alivePIDs: Set<Int32> = []) {
        self.sequences = sequences
        self.alivePIDs = alivePIDs
    }

    func listProcesses() -> [ProcessSnapshot] {
        lock.lock()
        defer { lock.unlock() }
        guard !sequences.isEmpty else { return [] }
        let snap = sequences[min(index, sequences.count - 1)]
        if index + 1 < sequences.count {
            index += 1
        }
        return snap
    }

    func isProcessAlive(_ pid: Int32) -> Bool {
        alivePIDs.contains(pid)
    }
}

private struct PrefixMapper: LineMapping {
    let prefix: String
    func mapLine(_ line: String) -> String {
        prefix + line
    }
}

@Suite("XcodeGUIWatcher and ProcessRunner")
struct XcodeGUIWatcherTests {
    private func makeTempDir(_ label: String) throws -> String {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("xclane-gui-tests-\(label)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.path
    }

    @Test("Idle Xcode and idle XCBBuildService do not false-positive")
    func idleXcodeIsNotBusy() async throws {
        let root = try makeTempDir("idle")
        defer { try? FileManager.default.removeItem(atPath: root) }

        let snap1 = [
            ProcessSnapshot(pid: 100, ppid: 1, name: "Xcode", path: "/Applications/Xcode.app/Contents/MacOS/Xcode", totalCPUTimeNs: 1_000_000),
            ProcessSnapshot(pid: 200, ppid: 100, name: "XCBBuildService", path: "/Applications/Xcode.app/Contents/SharedFrameworks/XCBuild.framework/XCBBuildService", totalCPUTimeNs: 5_000_000),
        ]
        // Delta of 1ms over 150ms (~0.6% CPU) -> well below 15% threshold
        let snap2 = [
            ProcessSnapshot(pid: 100, ppid: 1, name: "Xcode", path: "/Applications/Xcode.app/Contents/MacOS/Xcode", totalCPUTimeNs: 1_000_000),
            ProcessSnapshot(pid: 200, ppid: 100, name: "XCBBuildService", path: "/Applications/Xcode.app/Contents/SharedFrameworks/XCBuild.framework/XCBBuildService", totalCPUTimeNs: 6_000_000),
        ]

        let watcher = XcodeGUIWatcher(
            root: root,
            config: UserConfig(),
            processInspector: MockProcessInspector(sequences: [snap1, snap2]),
            currentPID: 999
        )

        let status = await watcher.status(sampleProcessCPU: true)
        #expect(!status.busy)
        #expect(status.reasons.isEmpty)
        #expect((status.xcbBuildServiceCPU ?? 0) < 15.0)
    }

    @Test("Active Xcode XCBBuildService (>15% CPU) reports busy")
    func activeXCBBuildServiceIsBusy() async throws {
        let root = try makeTempDir("active-xcb")
        defer { try? FileManager.default.removeItem(atPath: root) }

        let snap1 = [
            ProcessSnapshot(pid: 100, ppid: 1, name: "Xcode", path: "/Applications/Xcode.app/Contents/MacOS/Xcode", totalCPUTimeNs: 1_000_000),
            ProcessSnapshot(pid: 200, ppid: 100, name: "XCBBuildService", path: "/Applications/Xcode.app/XCBBuildService", totalCPUTimeNs: 5_000_000),
        ]
        // Delta of 60.0s multi-core CPU time over ~150ms wall sample (resilient even under 40s+ parallel CI runner scheduling stalls)
        let snap2 = [
            ProcessSnapshot(pid: 100, ppid: 1, name: "Xcode", path: "/Applications/Xcode.app/Contents/MacOS/Xcode", totalCPUTimeNs: 1_000_000),
            ProcessSnapshot(pid: 200, ppid: 100, name: "XCBBuildService", path: "/Applications/Xcode.app/XCBBuildService", totalCPUTimeNs: 60_005_000_000),
        ]

        let watcher = XcodeGUIWatcher(
            root: root,
            config: UserConfig(),
            processInspector: MockProcessInspector(sequences: [snap1, snap2]),
            currentPID: 999
        )

        let status = await watcher.status(sampleProcessCPU: true)
        #expect(status.busy)
        #expect((status.xcbBuildServiceCPU ?? 0) > 15.0)
    }

    @Test("Xcode-owned compiler tool reports busy, while currentPID descendant is ignored")
    func compilerToolOwnership() async throws {
        let root = try makeTempDir("tools")
        defer { try? FileManager.default.removeItem(atPath: root) }

        // Owned by currentPID (999) -> should NOT trigger GUI busy
        let ownBuildSnap = [
            ProcessSnapshot(pid: 999, ppid: 1, name: "xclane"),
            ProcessSnapshot(pid: 1000, ppid: 999, name: "xcodebuild"),
            ProcessSnapshot(pid: 1001, ppid: 1000, name: "swift-frontend"),
        ]
        let ownWatcher = XcodeGUIWatcher(
            root: root,
            config: UserConfig(),
            processInspector: MockProcessInspector(sequences: [ownBuildSnap]),
            currentPID: 999
        )
        let ownStatus = await ownWatcher.status(sampleProcessCPU: false)
        #expect(!ownStatus.busy)

        // Owned by Xcode (100) -> SHOULD trigger GUI busy
        let xcodeBuildSnap = [
            ProcessSnapshot(pid: 100, ppid: 1, name: "Xcode", path: "/Applications/Xcode.app/Contents/MacOS/Xcode"),
            ProcessSnapshot(pid: 200, ppid: 100, name: "XCBBuildService"),
            ProcessSnapshot(pid: 201, ppid: 200, name: "swift-frontend"),
        ]
        let xcodeWatcher = XcodeGUIWatcher(
            root: root,
            config: UserConfig(),
            processInspector: MockProcessInspector(sequences: [xcodeBuildSnap]),
            currentPID: 999
        )
        let xcodeStatus = await xcodeWatcher.status(sampleProcessCPU: false)
        #expect(xcodeStatus.busy)
        #expect(xcodeStatus.activeBuildTools == ["swift-frontend[201]"])

        // Owned by headless Xcode Service.app (xcrun mcp-server)
        let idleServiceSnap1 = [
            ProcessSnapshot(pid: 300, ppid: 1, name: "Xcode Service", path: "/Applications/Xcode.app/Contents/Developer/Library/Xcode/Agents/Xcode Service.app/Contents/MacOS/Xcode Service", totalCPUTimeNs: 1_000_000),
            ProcessSnapshot(pid: 301, ppid: 300, name: "SWBBuildService", totalCPUTimeNs: 5_000_000),
        ]
        let idleServiceSnap2 = [
            ProcessSnapshot(pid: 300, ppid: 1, name: "Xcode Service", path: "/Applications/Xcode.app/Contents/Developer/Library/Xcode/Agents/Xcode Service.app/Contents/MacOS/Xcode Service", totalCPUTimeNs: 1_000_000),
            ProcessSnapshot(pid: 301, ppid: 300, name: "SWBBuildService", totalCPUTimeNs: 6_000_000),
        ]
        let idleServiceWatcher = XcodeGUIWatcher(
            root: root,
            config: UserConfig(),
            processInspector: MockProcessInspector(sequences: [idleServiceSnap1, idleServiceSnap2]),
            currentPID: 999
        )
        #expect(!(await idleServiceWatcher.status(sampleProcessCPU: true)).busy)

        let activeServiceSnap = [
            ProcessSnapshot(pid: 300, ppid: 1, name: "Xcode Service", path: "/Applications/Xcode.app/Contents/Developer/Library/Xcode/Agents/Xcode Service.app/Contents/MacOS/Xcode Service"),
            ProcessSnapshot(pid: 301, ppid: 300, name: "SWBBuildService"),
            ProcessSnapshot(pid: 302, ppid: 301, name: "swift-frontend"),
        ]
        let activeServiceWatcher = XcodeGUIWatcher(
            root: root,
            config: UserConfig(),
            processInspector: MockProcessInspector(sequences: [activeServiceSnap]),
            currentPID: 999
        )
        let serviceStatus = await activeServiceWatcher.status(sampleProcessCPU: false)
        #expect(serviceStatus.busy)
        #expect(serviceStatus.activeBuildTools == ["swift-frontend[302]"])
    }

    @Test("GUI leases and external GUI locks trigger busy and clear on release")
    func leasesAndExternalLocks() async throws {
        let root = try makeTempDir("leases")
        defer { try? FileManager.default.removeItem(atPath: root) }

        let extLockPath = "\(root)/external.lock"
        let extOwnerPath = "\(root)/external.owner"
        var config = UserConfig()
        config.externalGuiLocks = [extLockPath]

        let watcher = XcodeGUIWatcher(
            root: root,
            config: config,
            processInspector: MockProcessInspector(sequences: [[]]),
            currentPID: 999
        )

        #expect(!(await watcher.status(sampleProcessCPU: false)).busy)

        // Acquire GUI lease
        let lease = try XcodeGUIWatcher.acquireLease(root: root, reason: "MCP build", timeoutSeconds: 60)
        let statusWithLease = await watcher.status(sampleProcessCPU: false)
        #expect(statusWithLease.busy)
        #expect(statusWithLease.activeLeases.count == 1)

        // Release GUI lease
        let removed = try XcodeGUIWatcher.releaseLease(root: root, id: lease.id)
        #expect(removed == 1)
        #expect(!(await watcher.status(sampleProcessCPU: false)).busy)

        // External flock-held lock
        let held = try #require(KernelLock.tryAcquire(lockPath: extLockPath, ownerPath: extOwnerPath, label: "ext"))
        let statusWithExt = await watcher.status(sampleProcessCPU: false)
        #expect(statusWithExt.busy)
        #expect(statusWithExt.activeExternalLocks == [extLockPath])
        held.release()
        #expect(!(await watcher.status(sampleProcessCPU: false)).busy)
    }

    @Test("Duplicate PIDs in ProcessSnapshot do not crash GUI watcher")
    func duplicatePIDsInProcessSnapshotAreSafe() async throws {
        let root = try makeTempDir("dup-pids")
        defer { try? FileManager.default.removeItem(atPath: root) }

        let dupSnap1 = [
            ProcessSnapshot(pid: 100, ppid: 1, name: "Xcode", path: "/Applications/Xcode.app/Contents/MacOS/Xcode", totalCPUTimeNs: 1_000_000),
            ProcessSnapshot(pid: 200, ppid: 100, name: "XCBBuildService", path: "/Applications/Xcode.app/XCBBuildService", totalCPUTimeNs: 5_000_000),
            ProcessSnapshot(pid: 200, ppid: 100, name: "XCBBuildService", path: "/Applications/Xcode.app/XCBBuildService", totalCPUTimeNs: 5_000_000),
        ]
        let dupSnap2 = [
            ProcessSnapshot(pid: 100, ppid: 1, name: "Xcode", path: "/Applications/Xcode.app/Contents/MacOS/Xcode", totalCPUTimeNs: 1_000_000),
            ProcessSnapshot(pid: 200, ppid: 100, name: "XCBBuildService", path: "/Applications/Xcode.app/XCBBuildService", totalCPUTimeNs: 6_000_000),
            ProcessSnapshot(pid: 200, ppid: 100, name: "XCBBuildService", path: "/Applications/Xcode.app/XCBBuildService", totalCPUTimeNs: 6_000_000),
        ]

        let watcher = XcodeGUIWatcher(
            root: root,
            config: UserConfig(),
            processInspector: MockProcessInspector(sequences: [dupSnap1, dupSnap2]),
            currentPID: 999
        )
        let status = await watcher.status(sampleProcessCPU: true)
        #expect(!status.busy)
    }

    @Test("ProcessRunner.runStreaming maps lines, tees log, and detects stalled child")
    func processRunnerStreamingAndStall() async throws {
        let dir = try makeTempDir("runner")
        defer { try? FileManager.default.removeItem(atPath: dir) }

        let logPath = "\(dir)/build.log"
        let collected = LockedBuffer()

        let out = try await ProcessRunner.runStreaming(
            argv: ["/bin/sh", "-c", "echo line1; echo line2"],
            cwd: dir,
            env: ProcessInfo.processInfo.environment,
            mapper: PrefixMapper(prefix: "MAP:"),
            logPath: logPath,
            stallTimeoutSeconds: 0,
            forwardSignals: false,
            onStdout: { collected.append($0) },
            onStderr: { _ in }
        )

        #expect(out.exitCode == 0)
        #expect(out.stdout == "MAP:line1\nMAP:line2\n")
        #expect(collected.string() == "MAP:line1\nMAP:line2\n")
        let logContent = try String(contentsOfFile: logPath, encoding: .utf8)
        #expect(logContent == "MAP:line1\nMAP:line2\n")

        // Stall detection test: child sleeps silently for 10s, timeout is 1s
        do {
            _ = try await ProcessRunner.runStreaming(
                argv: ["/bin/sleep", "10"],
                cwd: dir,
                env: ProcessInfo.processInfo.environment,
                stallTimeoutSeconds: 1,
                processInspector: DarwinProcessInspector(),
                forwardSignals: false,
                onStdout: { _ in },
                onStderr: { _ in }
            )
            Issue.record("Expected buildStalled error")
        } catch let error as XCLaneError {
            #expect(error.code == .buildStalled)
        }
    }
}

private final class LockedBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func append(_ chunk: Data) {
        lock.lock()
        data.append(chunk)
        lock.unlock()
    }

    func string() -> String {
        lock.lock()
        defer { lock.unlock() }
        return String(decoding: data, as: UTF8.self)
    }
}
