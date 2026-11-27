import Darwin
import Foundation

public struct LockOwner: Codable, Sendable, Equatable {
    public let pid: Int32
    public let label: String
    public let sinceEpochMs: Int64
    public let worktree: String?

    public init(pid: Int32, label: String, sinceEpochMs: Int64, worktree: String? = nil) {
        self.pid = pid
        self.label = label
        self.sinceEpochMs = sinceEpochMs
        self.worktree = worktree
    }
}

/// Exclusive advisory kernel lock backed by `flock(2)`.
/// Lock files are never unlinked on release so concurrent lockers never race across inodes.
public final class HeldLock: @unchecked Sendable {
    private let stateLock = NSLock()
    private var fd: Int32
    public let lockPath: String
    public let ownerPath: String

    init(fd: Int32, lockPath: String, ownerPath: String) {
        self.fd = fd
        self.lockPath = lockPath
        self.ownerPath = ownerPath
    }

    deinit {
        release()
    }

    public func release() {
        stateLock.lock()
        let currentFD = fd
        fd = -1
        stateLock.unlock()

        guard currentFD >= 0 else { return }
        try? FileManager.default.removeItem(atPath: ownerPath)
        _ = flock(currentFD, LOCK_UN)
        _ = Darwin.close(currentFD)
    }
}

public enum KernelLock {
    public static func tryAcquire(
        lockPath: String,
        ownerPath: String,
        label: String,
        worktree: String? = nil,
        pid: Int32 = getpid(),
        nowEpochMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) -> HeldLock? {
        let parent = URL(fileURLWithPath: lockPath).deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)

        let fd = Darwin.open(lockPath, O_CREAT | O_RDWR | O_CLOEXEC, 0o644)
        guard fd >= 0 else { return nil }

        if flock(fd, LOCK_EX | LOCK_NB) != 0 {
            _ = Darwin.close(fd)
            return nil
        }

        let owner = LockOwner(pid: pid, label: label, sinceEpochMs: nowEpochMs, worktree: worktree)
        writeOwnerAtomically(owner, to: ownerPath)
        return HeldLock(fd: fd, lockPath: lockPath, ownerPath: ownerPath)
    }

    public static func isHeld(lockPath: String) -> Bool {
        guard FileManager.default.fileExists(atPath: lockPath) else { return false }
        let fd = Darwin.open(lockPath, O_RDWR | O_CLOEXEC, 0o644)
        guard fd >= 0 else { return false }
        if flock(fd, LOCK_EX | LOCK_NB) == 0 {
            _ = flock(fd, LOCK_UN)
            _ = Darwin.close(fd)
            return false
        }
        let err = errno
        _ = Darwin.close(fd)
        return err == EWOULDBLOCK || err == EAGAIN
    }

    public static func holder(lockPath: String, ownerPath: String) -> LockOwner? {
        guard isHeld(lockPath: lockPath) else { return nil }
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: ownerPath)) else {
            return LockOwner(pid: 0, label: "active lock", sinceEpochMs: 0)
        }
        return (try? JSONDecoder().decode(LockOwner.self, from: data))
            ?? LockOwner(pid: 0, label: "active lock", sinceEpochMs: 0)
    }

    private static func writeOwnerAtomically(_ owner: LockOwner, to ownerPath: String) {
        let ownerURL = URL(fileURLWithPath: ownerPath)
        let parent = ownerURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(owner) else { return }
        let tmpURL = parent.appendingPathComponent(
            "\(ownerURL.lastPathComponent).tmp.\(getpid()).\(UUID().uuidString.prefix(8))"
        )
        do {
            try data.write(to: tmpURL, options: .atomic)
            _ = Darwin.rename(tmpURL.path, ownerURL.path)
        } catch {
            try? FileManager.default.removeItem(at: tmpURL)
        }
    }
}
