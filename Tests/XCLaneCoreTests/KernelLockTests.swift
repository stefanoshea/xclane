import Foundation
import Testing
@testable import XCLaneCore

@Suite("KernelLock and PermitPool")
struct KernelLockTests {
    private func makeTempDir(_ label: String) throws -> String {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("xclane-lock-tests-\(label)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.path
    }

    @Test("KernelLock mutual exclusion, owner metadata, and release")
    func kernelLockMutualExclusion() throws {
        let dir = try makeTempDir("mutex")
        defer { try? FileManager.default.removeItem(atPath: dir) }

        let lockPath = "\(dir)/slot.lock"
        let ownerPath = "\(dir)/owner.json"

        #expect(!KernelLock.isHeld(lockPath: lockPath))
        #expect(KernelLock.holder(lockPath: lockPath, ownerPath: ownerPath) == nil)

        let lock1 = try #require(
            KernelLock.tryAcquire(
                lockPath: lockPath,
                ownerPath: ownerPath,
                label: "build-1",
                worktree: "/tmp/wt1"
            )
        )
        #expect(KernelLock.isHeld(lockPath: lockPath))
        let owner = try #require(KernelLock.holder(lockPath: lockPath, ownerPath: ownerPath))
        #expect(owner.label == "build-1")
        #expect(owner.worktree == "/tmp/wt1")
        #expect(owner.pid == getpid())

        // Second acquisition must fail while first is held
        let lock2 = KernelLock.tryAcquire(
            lockPath: lockPath,
            ownerPath: ownerPath,
            label: "build-2"
        )
        #expect(lock2 == nil)

        // Release frees the lock without unlinking lockPath
        lock1.release()
        #expect(!KernelLock.isHeld(lockPath: lockPath))
        #expect(FileManager.default.fileExists(atPath: lockPath))
        #expect(!FileManager.default.fileExists(atPath: ownerPath))

        let lock3 = KernelLock.tryAcquire(
            lockPath: lockPath,
            ownerPath: ownerPath,
            label: "build-3"
        )
        #expect(lock3 != nil)
        lock3?.release()
    }

    @Test("PermitPool enforces maxConcurrent and times out with slotsBusy")
    func permitPoolEnforcesLimit() async throws {
        let root = try makeTempDir("permits")
        defer { try? FileManager.default.removeItem(atPath: root) }

        let p1 = try await PermitPool.acquire(
            root: root,
            maxConcurrent: 2,
            waitSeconds: 0,
            label: "job-1"
        )
        let p2 = try await PermitPool.acquire(
            root: root,
            maxConcurrent: 2,
            waitSeconds: 0,
            label: "job-2"
        )
        defer {
            p1.release()
            p2.release()
        }

        #expect(p1.permit != p2.permit)
        let holders = PermitPool.activeHolders(root: root, maxConcurrent: 2)
        #expect(holders.count == 2)
        #expect(Set(holders.map(\.owner.label)) == ["job-1", "job-2"])

        do {
            _ = try await PermitPool.acquire(
                root: root,
                maxConcurrent: 2,
                waitSeconds: 0,
                label: "job-3"
            )
            Issue.record("Expected slotsBusy error")
        } catch let error as XCLaneError {
            #expect(error.code == .slotsBusy)
        }
    }

    @Test("PermitPool waits and succeeds when permit is released, and invokes beforeAttempt")
    func permitPoolWaitsAndCallsBeforeAttempt() async throws {
        let root = try makeTempDir("permit-wait")
        defer { try? FileManager.default.removeItem(atPath: root) }

        let p1 = try await PermitPool.acquire(
            root: root,
            maxConcurrent: 1,
            waitSeconds: 0,
            label: "first"
        )
        defer { p1.release() }

        let counter = AttemptCounter()
        let p2 = try await PermitPool.acquire(
            root: root,
            maxConcurrent: 1,
            waitSeconds: 15,
            label: "second",
            beforeAttempt: {
                if counter.increment() == 2 {
                    p1.release()
                }
            }
        )
        p2.release()

        #expect(p2.permit == 1)
        #expect(counter.value >= 2)
    }
}

private final class AttemptCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    @discardableResult
    func increment() -> Int {
        lock.lock()
        count += 1
        let updated = count
        lock.unlock()
        return updated
    }

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
}
