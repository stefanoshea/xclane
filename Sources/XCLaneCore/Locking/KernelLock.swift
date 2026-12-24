import Darwin
import Foundation

public struct LockOwner: Codable, Sendable, Equatable {
  public let pid: Int32
  public let label: String
  public let sinceEpochMs: Int64
  public let worktree: String?
  public let childPid: Int32?
  public let jobId: String?

  public init(
    pid: Int32,
    label: String,
    sinceEpochMs: Int64,
    worktree: String? = nil,
    childPid: Int32? = nil,
    jobId: String? = nil
  ) {
    self.pid = pid
    self.label = label
    self.sinceEpochMs = sinceEpochMs
    self.worktree = worktree
    self.childPid = childPid
    self.jobId = jobId
  }
}

/// Exclusive advisory kernel lock backed by `flock(2)`.
/// Lock files are never unlinked on release so concurrent lockers never race across inodes.
public final class HeldLock: @unchecked Sendable {
  private let stateLock = NSLock()
  private var fd: Int32
  private var owner: LockOwner
  public let lockPath: String
  public let ownerPath: String

  init(fd: Int32, lockPath: String, ownerPath: String, owner: LockOwner) {
    self.fd = fd
    self.lockPath = lockPath
    self.ownerPath = ownerPath
    self.owner = owner
  }

  deinit {
    release()
  }

  public func currentOwner() -> LockOwner {
    stateLock.lock()
    defer { stateLock.unlock() }
    return owner
  }

  public func updateOwner(childPid: Int32? = nil, jobId: String? = nil) {
    stateLock.lock()
    defer { stateLock.unlock() }
    guard fd >= 0 else { return }
    let updated = LockOwner(
      pid: owner.pid,
      label: owner.label,
      sinceEpochMs: owner.sinceEpochMs,
      worktree: owner.worktree,
      childPid: childPid ?? owner.childPid,
      jobId: jobId ?? owner.jobId
    )
    owner = updated
    KernelLock.writeJSONAtomically(updated, to: ownerPath)
  }

  public func release() {
    stateLock.lock()
    let currentFD = fd
    fd = -1
    if currentFD >= 0 {
      try? FileManager.default.removeItem(atPath: ownerPath)
    }
    stateLock.unlock()

    guard currentFD >= 0 else { return }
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
    childPid: Int32? = nil,
    jobId: String? = nil,
    nowEpochMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
    writeOwner: Bool = true,
    verifyUnlinked: Bool = false
  ) -> HeldLock? {
    let parent = URL(fileURLWithPath: lockPath).deletingLastPathComponent()
    try? FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)

    let fd = Darwin.open(lockPath, O_CREAT | O_RDWR | O_CLOEXEC, 0o644)
    guard fd >= 0 else { return nil }

    if flock(fd, LOCK_EX | LOCK_NB) != 0 {
      _ = Darwin.close(fd)
      return nil
    }

    if verifyUnlinked {
      var fdStat = stat()
      var pathStat = stat()
      let ok =
        fstat(fd, &fdStat) == 0
        && stat(lockPath, &pathStat) == 0
        && fdStat.st_ino == pathStat.st_ino
        && fdStat.st_dev == pathStat.st_dev
      if !ok {
        _ = flock(fd, LOCK_UN)
        _ = Darwin.close(fd)
        return nil
      }
    }

    let owner = LockOwner(
      pid: pid,
      label: label,
      sinceEpochMs: nowEpochMs,
      worktree: worktree,
      childPid: childPid,
      jobId: jobId
    )
    if writeOwner {
      writeJSONAtomically(owner, to: ownerPath)
    }
    return HeldLock(fd: fd, lockPath: lockPath, ownerPath: ownerPath, owner: owner)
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

  static func writeJSONAtomically<T: Encodable>(_ value: T, to path: String) {
    let targetURL = URL(fileURLWithPath: path)
    let parent = targetURL.deletingLastPathComponent()
    try? FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
    guard let data = try? JSONEncoder().encode(value) else { return }
    let tmpURL = parent.appendingPathComponent(
      "\(targetURL.lastPathComponent).tmp.\(getpid()).\(UUID().uuidString.prefix(8))"
    )
    do {
      try data.write(to: tmpURL)
      _ = Darwin.rename(tmpURL.path, targetURL.path)
    } catch {
      try? FileManager.default.removeItem(at: tmpURL)
    }
  }
}
