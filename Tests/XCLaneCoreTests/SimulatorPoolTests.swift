import Foundation
import Testing
@testable import XCLaneCore

private final class MockSimctlClient: SimctlRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var devices: [SimctlDevice]
    private var runtimes: [SimctlRuntime]
    private var cloneCounter = 0
    var failCloneOnce = false
    private(set) var clonedCalls: [(udid: String, newName: String)] = []
    private(set) var createdCalls: [(name: String, deviceTypeIdentifier: String, runtimeIdentifier: String)] = []
    private(set) var deletedUDIDs: [String] = []
    private(set) var bootedUDIDs: [String] = []
    private(set) var shutdownUDIDs: [String] = []
    private(set) var listDevicesCallCount = 0

    init(devices: [SimctlDevice], runtimes: [SimctlRuntime]) {
        self.devices = devices
        self.runtimes = runtimes
    }

    func listDevices() throws(XCLaneError) -> [SimctlDevice] {
        lock.lock()
        defer { lock.unlock() }
        listDevicesCallCount += 1
        return devices
    }

    func listRuntimes() throws(XCLaneError) -> [SimctlRuntime] {
        lock.lock()
        defer { lock.unlock() }
        return runtimes
    }

    func clone(udid: String, newName: String) throws(XCLaneError) -> String {
        lock.lock()
        defer { lock.unlock() }
        if failCloneOnce {
            failCloneOnce = false
            throw XCLaneError(
                .simulatorUnavailable,
                "xcrun simctl clone failed (exit 149): Unable to clone device in current state: Booted"
            )
        }
        guard let source = devices.first(where: { $0.udid == udid }) else {
            throw XCLaneError(.simulatorUnavailable, "Unknown device \(udid)")
        }
        guard source.state.localizedCaseInsensitiveCompare("Shutdown") == .orderedSame else {
            throw XCLaneError(
                .simulatorUnavailable,
                "xcrun simctl clone failed (exit 149): Unable to clone device in current state: \(source.state)"
            )
        }
        cloneCounter += 1
        let newUDID = "CLONE-UDID-\(cloneCounter)"
        clonedCalls.append((udid, newName))
        devices.append(
            SimctlDevice(
                udid: newUDID,
                name: newName,
                state: "Shutdown",
                isAvailable: true,
                runtimeIdentifier: source.runtimeIdentifier,
                deviceTypeIdentifier: source.deviceTypeIdentifier
            )
        )
        return newUDID
    }

    func create(
        name: String,
        deviceTypeIdentifier: String,
        runtimeIdentifier: String
    ) throws(XCLaneError) -> String {
        lock.lock()
        defer { lock.unlock() }
        cloneCounter += 1
        let newUDID = "CREATED-UDID-\(cloneCounter)"
        createdCalls.append((name, deviceTypeIdentifier, runtimeIdentifier))
        devices.append(
            SimctlDevice(
                udid: newUDID,
                name: name,
                state: "Shutdown",
                isAvailable: true,
                runtimeIdentifier: runtimeIdentifier,
                deviceTypeIdentifier: deviceTypeIdentifier
            )
        )
        return newUDID
    }

    func boot(udid: String) throws(XCLaneError) {
        lock.lock()
        defer { lock.unlock() }
        bootedUDIDs.append(udid)
        if let idx = devices.firstIndex(where: { $0.udid == udid }) {
            let old = devices[idx]
            devices[idx] = SimctlDevice(
                udid: old.udid,
                name: old.name,
                state: "Booted",
                isAvailable: old.isAvailable,
                runtimeIdentifier: old.runtimeIdentifier,
                deviceTypeIdentifier: old.deviceTypeIdentifier
            )
        }
    }

    func shutdown(udid: String) throws(XCLaneError) {
        lock.lock()
        defer { lock.unlock() }
        shutdownUDIDs.append(udid)
    }

    func delete(udid: String) throws(XCLaneError) {
        lock.lock()
        defer { lock.unlock() }
        deletedUDIDs.append(udid)
        devices.removeAll { $0.udid == udid }
    }

    func bootedUDIDsSnapshot() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return bootedUDIDs
    }
}

@Suite("SimulatorPool")
struct SimulatorPoolTests {
    private func makeFixture(maxClones: Int = 2) -> (
        root: URL,
        mock: MockSimctlClient,
        pool: SimulatorPool
    ) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("xclane-simpool-test-\(UUID().uuidString)")
        let runtime27 = SimctlRuntime(
            identifier: "com.apple.CoreSimulator.SimRuntime.iOS-27-0",
            name: "iOS 27.0",
            version: "27.0",
            platform: "iOS",
            isAvailable: true
        )
        let runtime26 = SimctlRuntime(
            identifier: "com.apple.CoreSimulator.SimRuntime.iOS-26-2",
            name: "iOS 26.2",
            version: "26.2",
            platform: "iOS",
            isAvailable: true
        )
        let baseline27 = SimctlDevice(
            udid: "BASE-IOS27-IPHONE",
            name: "iPhone 18 Pro",
            state: "Shutdown",
            isAvailable: true,
            runtimeIdentifier: runtime27.identifier
        )
        let baseline26 = SimctlDevice(
            udid: "BASE-IOS26-IPHONE",
            name: "iPhone 18 Pro",
            state: "Shutdown",
            isAvailable: true,
            runtimeIdentifier: runtime26.identifier
        )
        let mock = MockSimctlClient(
            devices: [baseline26, baseline27],
            runtimes: [runtime26, runtime27]
        )
        let pool = SimulatorPool(
            root: root.path,
            config: SimPoolConfig(autoLease: true, maxClones: maxClones, idleDays: 7),
            simctl: mock
        )
        return (root, mock, pool)
    }

    @Test("lazily clones baseline, reuses MRU free clone, and enforces maxClones cap")
    func lazyCloneMRUAndCap() async throws {
        let (root, mock, pool) = makeFixture(maxClones: 2)
        defer { try? FileManager.default.removeItem(at: root) }

        // First lease clones baseline (newest runtime iOS 27.0)
        let lease1 = try await pool.lease(
            deviceName: "iPhone 18 Pro",
            platform: "iOS Simulator",
            waitSeconds: 0,
            nowEpochMs: { 1_000_000 }
        )
        #expect(lease1.name == "xclane-iPhone 18 Pro-1")
        #expect(lease1.runtimeIdentifier == "com.apple.CoreSimulator.SimRuntime.iOS-27-0")
        #expect(mock.clonedCalls.count == 1)

        // Second concurrent lease clones a second device
        let lease2 = try await pool.lease(
            deviceName: "iPhone 18 Pro",
            platform: "iOS Simulator",
            waitSeconds: 0,
            nowEpochMs: { 2_000_000 }
        )
        #expect(lease2.name == "xclane-iPhone 18 Pro-2")
        #expect(mock.clonedCalls.count == 2)

        // Third concurrent lease at cap=2 with waitSeconds=0 throws simulatorUnavailable
        do {
            _ = try await pool.lease(
                deviceName: "iPhone 18 Pro",
                platform: "iOS Simulator",
                waitSeconds: 0
            )
            Issue.record("Expected simulatorUnavailable when pool is at cap")
        } catch {
            #expect(error.code == .simulatorUnavailable)
        }

        // Release both; next lease should prefer MRU (lease2 had timestamp 2_000_000 > 1_000_000)
        lease1.release()
        lease2.release()

        let lease3 = try await pool.lease(
            deviceName: "iPhone 18 Pro",
            platform: "iOS Simulator",
            waitSeconds: 0,
            nowEpochMs: { 3_000_000 }
        )
        #expect(lease3.udid == lease2.udid)
        #expect(mock.clonedCalls.count == 2)
        lease3.release()
    }

    @Test("list reports busy status and prune removes idle expired clones only")
    func listAndPrune() async throws {
        let (root, mock, pool) = makeFixture(maxClones: 2)
        defer { try? FileManager.default.removeItem(at: root) }

        let dayMs: Int64 = 86_400_000
        let t0: Int64 = 1_700_000_000_000

        let lease1 = try await pool.lease(
            deviceName: "iPhone 18 Pro",
            waitSeconds: 0,
            nowEpochMs: { t0 }
        )
        let lease2 = try await pool.lease(
            deviceName: "iPhone 18 Pro",
            waitSeconds: 0,
            nowEpochMs: { t0 }
        )

        let listedWhileBusy = try pool.list()
        #expect(listedWhileBusy.count == 2)
        #expect(listedWhileBusy.allSatisfy { $0.busy })

        // Release lease1; keep lease2 held
        lease1.release()

        // Prune 10 days later with idleDays=7: lease1 should be deleted, lease2 (busy) kept
        let pruned = try pool.prune(idleDays: 7, nowEpochMs: t0 + 10 * dayMs)
        #expect(pruned == [lease1.udid])
        #expect(mock.deletedUDIDs == [lease1.udid])

        let remaining = try pool.list()
        #expect(remaining.count == 1)
        #expect(remaining[0].udid == lease2.udid)
        #expect(remaining[0].busy)

        lease2.release()
    }

    @Test("throws simulatorUnavailable when requested baseline does not exist")
    func missingBaselineThrows() async {
        let (root, _, pool) = makeFixture(maxClones: 2)
        defer { try? FileManager.default.removeItem(at: root) }

        do {
            _ = try await pool.lease(
                deviceName: "iPhone 99 Ultra",
                platform: "iOS Simulator",
                waitSeconds: 0
            )
            Issue.record("Expected simulatorUnavailable for unknown device")
        } catch {
            #expect(error.code == .simulatorUnavailable)
        }
    }

    @Test("prefers Shutdown baseline over Booted baseline at the same runtime")
    func prefersShutdownOverBooted() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("xclane-simpool-shutdown-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }

        let runtime27 = SimctlRuntime(
            identifier: "com.apple.CoreSimulator.SimRuntime.iOS-27-0",
            name: "iOS 27.0",
            version: "27.0",
            platform: "iOS",
            isAvailable: true
        )
        let bootedDevice = SimctlDevice(
            udid: "AAA-BOOTED",
            name: "iPhone 18 Pro",
            state: "Booted",
            isAvailable: true,
            runtimeIdentifier: runtime27.identifier,
            deviceTypeIdentifier: "com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro"
        )
        let shutdownDevice = SimctlDevice(
            udid: "ZZZ-SHUTDOWN",
            name: "iPhone 18 Pro",
            state: "Shutdown",
            isAvailable: true,
            runtimeIdentifier: runtime27.identifier,
            deviceTypeIdentifier: "com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro"
        )
        let mock = MockSimctlClient(devices: [bootedDevice, shutdownDevice], runtimes: [runtime27])
        let pool = SimulatorPool(
            root: root.path,
            config: SimPoolConfig(autoLease: true, maxClones: 2, idleDays: 7),
            simctl: mock
        )

        let lease = try await pool.lease(
            deviceName: "iPhone 18 Pro",
            platform: "iOS Simulator",
            waitSeconds: 0
        )
        #expect(mock.clonedCalls.count == 1)
        #expect(mock.clonedCalls.first?.udid == "ZZZ-SHUTDOWN")
        #expect(mock.createdCalls.isEmpty)
        lease.release()
    }

    @Test("falls back to simctl create when all matching baselines are Booted")
    func fallsBackToCreateWhenAllBooted() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("xclane-simpool-booted-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }

        let runtime27 = SimctlRuntime(
            identifier: "com.apple.CoreSimulator.SimRuntime.iOS-27-0",
            name: "iOS 27.0",
            version: "27.0",
            platform: "iOS",
            isAvailable: true
        )
        let bootedOnly = SimctlDevice(
            udid: "ONLY-BOOTED",
            name: "iPhone 18 Pro",
            state: "Booted",
            isAvailable: true,
            runtimeIdentifier: runtime27.identifier,
            deviceTypeIdentifier: "com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro"
        )
        let mock = MockSimctlClient(devices: [bootedOnly], runtimes: [runtime27])
        let pool = SimulatorPool(
            root: root.path,
            config: SimPoolConfig(autoLease: true, maxClones: 2, idleDays: 7),
            simctl: mock
        )

        let lease = try await pool.lease(
            deviceName: "iPhone 18 Pro",
            platform: "iOS Simulator",
            waitSeconds: 0
        )
        #expect(lease.udid == "CREATED-UDID-1")
        #expect(mock.clonedCalls.isEmpty)
        #expect(mock.createdCalls.count == 1)
        #expect(mock.createdCalls.first?.deviceTypeIdentifier == "com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro")
        lease.release()
    }

    @Test("falls back to simctl create if clone fails on Shutdown baseline")
    func fallsBackToCreateWhenCloneFails() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("xclane-simpool-clone-fallback-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }

        let runtime27 = SimctlRuntime(
            identifier: "com.apple.CoreSimulator.SimRuntime.iOS-27-0",
            name: "iOS 27.0",
            version: "27.0",
            platform: "iOS",
            isAvailable: true
        )
        let baseline = SimctlDevice(
            udid: "BASE-SHUTDOWN",
            name: "iPhone 18 Pro",
            state: "Shutdown",
            isAvailable: true,
            runtimeIdentifier: runtime27.identifier,
            deviceTypeIdentifier: "com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro"
        )
        let mock = MockSimctlClient(devices: [baseline], runtimes: [runtime27])
        mock.failCloneOnce = true
        let pool = SimulatorPool(
            root: root.path,
            config: SimPoolConfig(autoLease: true, maxClones: 2, idleDays: 7),
            simctl: mock
        )

        let lease = try await pool.lease(
            deviceName: "iPhone 18 Pro",
            platform: "iOS Simulator",
            waitSeconds: 0
        )
        #expect(lease.udid == "CREATED-UDID-1")
        #expect(mock.createdCalls.count == 1)
        lease.release()
    }

    @Test("leaseExplicit acquires exclusive lock on explicit UDID without mutating registry")
    func explicitUDIDExclusiveLock() async throws {
        let (root, _, pool) = makeFixture(maxClones: 2)
        defer { try? FileManager.default.removeItem(at: root) }

        let targetUDID = "EXPLICIT-UDID-1234"
        let lease1 = try await pool.leaseExplicit(
            udid: targetUDID,
            label: "slot-1",
            worktree: "/tmp/wt1",
            waitSeconds: 0
        )
        #expect(lease1.udid == targetUDID)
        #expect(try pool.list().isEmpty)

        do {
            _ = try await pool.leaseExplicit(
                udid: targetUDID,
                label: "slot-2",
                worktree: "/tmp/wt2",
                waitSeconds: 0
            )
            Issue.record("Expected simulatorUnavailable when explicit UDID is already locked")
        } catch {
            #expect(error.code == .simulatorUnavailable)
        }

        lease1.release()

        let lease2 = try await pool.leaseExplicit(
            udid: targetUDID,
            label: "slot-2",
            worktree: "/tmp/wt2",
            waitSeconds: 0
        )
        #expect(lease2.udid == targetUDID)
        lease2.release()
    }

    @Test("prune removes externally deleted simulator clones from registry")
    func pruneRemovesExternallyDeletedClones() async throws {
        let (root, mock, pool) = makeFixture(maxClones: 2)
        defer { try? FileManager.default.removeItem(at: root) }

        let lease = try await pool.lease(
            deviceName: "iPhone 18 Pro",
            platform: "iOS Simulator",
            waitSeconds: 0
        )
        let clonedUDID = lease.udid
        lease.release()

        // Externally delete the simulator outside xclane
        try mock.delete(udid: clonedUDID)

        // Even with idleDays: 30, prune should purge dead entries from registry.json
        let removed = try pool.prune(idleDays: 30)
        #expect(removed == [clonedUDID])
        let regData = try Data(contentsOf: URL(fileURLWithPath: pool.registryPath))
        let regText = String(decoding: regData, as: UTF8.self)
        #expect(!regText.contains(clonedUDID))
    }

    @Test("lease with nil deviceName automatically picks newest available iPhone Pro baseline")
    func leaseNilDevicePicksNewestIPhonePro() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("xclane-simpool-auto-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }

        let rt26 = SimctlRuntime(identifier: "com.apple.CoreSimulator.SimRuntime.iOS-26-0", name: "iOS 26.0", version: "26.0", platform: "iOS", isAvailable: true)
        let rt27 = SimctlRuntime(identifier: "com.apple.CoreSimulator.SimRuntime.iOS-27-0", name: "iOS 27.0", version: "27.0", platform: "iOS", isAvailable: true)
        let devOldPro = SimctlDevice(udid: "OLD-PRO", name: "iPhone 17 Pro", state: "Shutdown", isAvailable: true, runtimeIdentifier: rt26.identifier)
        let devNewStd = SimctlDevice(udid: "NEW-STD", name: "iPhone 19", state: "Shutdown", isAvailable: true, runtimeIdentifier: rt27.identifier)
        let devNewPro = SimctlDevice(udid: "NEW-PRO", name: "iPhone 19 Pro", state: "Shutdown", isAvailable: true, runtimeIdentifier: rt27.identifier)

        let mock = MockSimctlClient(devices: [devOldPro, devNewStd, devNewPro], runtimes: [rt26, rt27])
        let pool = SimulatorPool(root: root.path, config: SimPoolConfig(autoLease: true, maxClones: 2, idleDays: 7), simctl: mock)

        let lease = try await pool.lease(deviceName: nil, platform: "iOS Simulator", waitSeconds: 0)
        #expect(mock.clonedCalls.first?.udid == "NEW-PRO")
        #expect(lease.name == "xclane-iPhone 19 Pro-1")
        lease.release()
    }

    @Test("prefers idle Booted clone over more-recently-used Shutdown clone and preboots when requested")
    func prefersBootedCloneAndPreboots() async throws {
        let (root, mock, pool) = makeFixture(maxClones: 2)
        defer { try? FileManager.default.removeItem(at: root) }

        let lease1 = try await pool.lease(
            deviceName: "iPhone 18 Pro",
            platform: "iOS Simulator",
            waitSeconds: 0,
            nowEpochMs: { 1_000_000 }
        )
        #expect(!lease1.isBooted)
        pool.prebootIfNeeded(udid: lease1.udid)
        #expect(mock.bootedUDIDs == [lease1.udid])

        // Lease a second clone later (more recent, Shutdown)
        let lease2 = try await pool.lease(
            deviceName: "iPhone 18 Pro",
            platform: "iOS Simulator",
            waitSeconds: 0,
            nowEpochMs: { 2_000_000 }
        )
        #expect(!lease2.isBooted)

        lease1.release()
        lease2.release()

        // Next lease should pick Booted lease1 over Shutdown MRU lease2
        let lease3 = try await pool.lease(
            deviceName: "iPhone 18 Pro",
            platform: "iOS Simulator",
            waitSeconds: 0,
            nowEpochMs: { 3_000_000 }
        )
        #expect(lease3.udid == lease1.udid)
        #expect(lease3.isBooted)
        lease3.release()
    }

    @Test("prefers iPhone Pro across distinct runtimes sharing the same OS version")
    func prefersIPhoneProAcrossEqualVersionRuntimes() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("xclane-simpool-equalver-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }

        let rtA = SimctlRuntime(identifier: "com.apple.CoreSimulator.SimRuntime.iOS-27-2-A", name: "iOS 27.2", version: "27.2", platform: "iOS", isAvailable: true)
        let rtB = SimctlRuntime(identifier: "com.apple.CoreSimulator.SimRuntime.iOS-27-2-B", name: "iOS 27.2", version: "27.2", platform: "iOS", isAvailable: true)
        let devDuo = SimctlDevice(udid: "DEV-DUO", name: "iPhone Duo", state: "Shutdown", isAvailable: true, runtimeIdentifier: rtA.identifier)
        let devPro = SimctlDevice(udid: "DEV-PRO", name: "iPhone 18 Pro", state: "Shutdown", isAvailable: true, runtimeIdentifier: rtB.identifier)

        let mock = MockSimctlClient(devices: [devDuo, devPro], runtimes: [rtA, rtB])
        let pool = SimulatorPool(root: root.path, config: SimPoolConfig(autoLease: true, maxClones: 2, idleDays: 7), simctl: mock)

        let lease = try await pool.lease(deviceName: nil, platform: "iOS Simulator", waitSeconds: 0)
        #expect(mock.clonedCalls.first?.udid == "DEV-PRO")
        #expect(lease.name == "xclane-iPhone 18 Pro-1")
        lease.release()
    }

    @Test("list skips simctl when registry is empty")
    func listSkipsSimctlWhenRegistryIsEmpty() throws {
        let (root, mock, pool) = makeFixture()
        defer { try? FileManager.default.removeItem(at: root) }

        let result = try pool.list()
        #expect(result.isEmpty)
        #expect(mock.listDevicesCallCount == 0)
    }

    @Test("leaseMultiple acquires N distinct clones capped to maxClones and handles partial contention non-blockingly")
    func leaseMultipleAcquiresDistinctClonesAndHandlesContention() async throws {
        let (root, mock, pool) = makeFixture(maxClones: 2)
        defer { try? FileManager.default.removeItem(at: root) }

        // Request 3 when maxClones == 2 -> returns 2 distinct UDIDs
        let leases = try await pool.leaseMultiple(
            count: 3,
            deviceName: "iPhone 18 Pro",
            platform: "iOS Simulator",
            waitSeconds: 0
        )
        #expect(leases.count == 2)
        #expect(Set(leases.map(\.udid)).count == 2)

        pool.prebootAll(leases)
        let deadline = Date().addingTimeInterval(15.0)
        while Set(mock.bootedUDIDsSnapshot()) != Set(leases.map(\.udid)) && Date() < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(Set(mock.bootedUDIDsSnapshot()) == Set(leases.map(\.udid)))

        // Release 1 clone while keeping the other held -> partial leaseMultiple gets remaining 1 non-blockingly
        leases[0].release()
        let partial = try await pool.leaseMultiple(
            count: 2,
            deviceName: "iPhone 18 Pro",
            platform: "iOS Simulator",
            waitSeconds: 0
        )
        #expect(partial.count == 1)
        #expect(partial[0].udid == leases[0].udid)

        partial[0].release()
        leases[1].release()
    }
}
