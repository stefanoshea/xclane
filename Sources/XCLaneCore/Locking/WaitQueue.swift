import Darwin
import Foundation

public struct WaiterInfo: Codable, Sendable, Equatable {
  public let id: String
  public let kind: String
  public let pid: Int32
  public let jobId: String?
  public let label: String
  public let worktree: String?
  public let target: String?
  public let enqueuedAtEpochMs: Int64

  public init(
    id: String,
    kind: String,
    pid: Int32,
    jobId: String? = nil,
    label: String,
    worktree: String? = nil,
    target: String? = nil,
    enqueuedAtEpochMs: Int64
  ) {
    self.id = id
    self.kind = kind
    self.pid = pid
    self.jobId = jobId
    self.label = label
    self.worktree = worktree
    self.target = target
    self.enqueuedAtEpochMs = enqueuedAtEpochMs
  }
}

/// Exclusive FIFO wait-queue ticket backed by a unique `flock(2)` lock file.
/// Because each ticket has a unique filename, unlinking on release is safe and crashed
/// processes are automatically pruned when other callers scan the queue.
public final class WaitTicket: @unchecked Sendable {
  private let stateLock = NSLock()
  private var lock: HeldLock?
  public let fileName: String
  public let lockPath: String
  public let infoPath: String
  public let info: WaiterInfo

  init(lock: HeldLock, fileName: String, lockPath: String, infoPath: String, info: WaiterInfo) {
    self.lock = lock
    self.fileName = fileName
    self.lockPath = lockPath
    self.infoPath = infoPath
    self.info = info
  }

  deinit {
    release()
  }

  public func release() {
    stateLock.lock()
    let currentLock = lock
    lock = nil
    stateLock.unlock()

    guard let currentLock else { return }
    try? FileManager.default.removeItem(atPath: infoPath)
    currentLock.release()
    try? FileManager.default.removeItem(atPath: lockPath)
  }
}

public enum WaitQueue {
  private static let lockSuffix = ".waiter.lock"
  private static let infoSuffix = ".waiter.json"

  public static func enqueue(
    queueDir: String,
    kind: String,
    label: String,
    worktree: String? = nil,
    jobId: String? = nil,
    target: String? = nil,
    pid: Int32 = getpid(),
    nowEpochMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
  ) -> WaitTicket? {
    let fm = FileManager.default
    try? fm.createDirectory(atPath: queueDir, withIntermediateDirectories: true)

    let paddedMs = String(format: "%016lld", max(0, nowEpochMs))
    let paddedPID = String(format: "%08d", max(0, pid))
    let dirURL = URL(fileURLWithPath: queueDir)

    for _ in 0..<3 {
      let shortID = UUID().uuidString.prefix(8).lowercased()
      let baseName = "\(paddedMs)-\(paddedPID)-\(shortID)"
      let lockFileName = baseName + lockSuffix
      let lockPath = dirURL.appendingPathComponent(lockFileName).path
      let infoPath = dirURL.appendingPathComponent(baseName + infoSuffix).path

      guard
        let held = KernelLock.tryAcquire(
          lockPath: lockPath,
          ownerPath: infoPath,
          label: label,
          worktree: worktree,
          pid: pid,
          jobId: jobId,
          nowEpochMs: nowEpochMs,
          writeOwner: false,
          verifyUnlinked: true
        )
      else {
        continue
      }

      let info = WaiterInfo(
        id: baseName,
        kind: kind,
        pid: pid,
        jobId: jobId,
        label: label,
        worktree: worktree,
        target: target,
        enqueuedAtEpochMs: nowEpochMs
      )
      KernelLock.writeJSONAtomically(info, to: infoPath)

      return WaitTicket(
        lock: held,
        fileName: lockFileName,
        lockPath: lockPath,
        infoPath: infoPath,
        info: info
      )
    }

    return nil
  }

  public static func activeWaiters(in queueDir: String) -> [WaiterInfo] {
    let fm = FileManager.default
    guard let entries = try? fm.contentsOfDirectory(atPath: queueDir) else {
      return []
    }

    let dirURL = URL(fileURLWithPath: queueDir)
    var waiters: [WaiterInfo] = []
    let lockFiles = entries.filter { $0.hasSuffix(lockSuffix) }.sorted()

    for fileName in lockFiles {
      let baseName = String(fileName.dropLast(lockSuffix.count))
      let lockPath = dirURL.appendingPathComponent(fileName).path
      let infoPath = dirURL.appendingPathComponent(baseName + infoSuffix).path

      if !KernelLock.isHeld(lockPath: lockPath) {
        try? fm.removeItem(atPath: infoPath)
        try? fm.removeItem(atPath: lockPath)
        continue
      }

      if let data = try? Data(contentsOf: URL(fileURLWithPath: infoPath)),
        let info = try? JSONDecoder().decode(WaiterInfo.self, from: data)
      {
        waiters.append(info)
      } else {
        waiters.append(
          WaiterInfo(
            id: baseName,
            kind: "unknown",
            pid: 0,
            label: "waiting",
            enqueuedAtEpochMs: 0
          )
        )
      }
    }

    // Clean up orphaned .waiter.json files without a matching .waiter.lock
    let liveBases = Set(lockFiles.map { String($0.dropLast(lockSuffix.count)) })
    for entry in entries where entry.hasSuffix(infoSuffix) {
      let baseName = String(entry.dropLast(infoSuffix.count))
      if !liveBases.contains(baseName) {
        try? fm.removeItem(atPath: dirURL.appendingPathComponent(entry).path)
      }
    }

    return waiters
  }

  public static func positionAhead(
    of ticket: WaitTicket,
    in queueDir: String,
    matchingTargets: Set<String>? = nil
  ) -> Int {
    countLiveTickets(
      in: queueDir,
      beforeFileName: ticket.fileName,
      matchingTargets: matchingTargets
    )
  }

  public static func countWaiters(
    in queueDir: String,
    matchingTargets: Set<String>? = nil
  ) -> Int {
    countLiveTickets(
      in: queueDir,
      beforeFileName: nil,
      matchingTargets: matchingTargets
    )
  }

  private static func countLiveTickets(
    in queueDir: String,
    beforeFileName: String?,
    matchingTargets: Set<String>?
  ) -> Int {
    let fm = FileManager.default
    guard let entries = try? fm.contentsOfDirectory(atPath: queueDir) else {
      return 0
    }

    let dirURL = URL(fileURLWithPath: queueDir)
    var count = 0
    for fileName in entries where fileName.hasSuffix(lockSuffix) {
      if let beforeFileName, fileName >= beforeFileName {
        continue
      }
      let baseName = String(fileName.dropLast(lockSuffix.count))
      let lockPath = dirURL.appendingPathComponent(fileName).path
      let infoPath = dirURL.appendingPathComponent(baseName + infoSuffix).path
      if KernelLock.isHeld(lockPath: lockPath) {
        if let matchingTargets {
          if let data = try? Data(contentsOf: URL(fileURLWithPath: infoPath)),
            let info = try? JSONDecoder().decode(WaiterInfo.self, from: data),
            let target = info.target
          {
            if matchingTargets.contains(target) {
              count += 1
            }
          } else {
            count += 1
          }
        } else {
          count += 1
        }
      } else {
        try? fm.removeItem(atPath: infoPath)
        try? fm.removeItem(atPath: lockPath)
      }
    }
    return count
  }
}
