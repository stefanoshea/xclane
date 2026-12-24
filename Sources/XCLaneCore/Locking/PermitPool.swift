import Foundation

public struct PermitHolder: Codable, Sendable, Equatable {
  public let permit: Int
  public let owner: LockOwner

  public init(permit: Int, owner: LockOwner) {
    self.permit = permit
    self.owner = owner
  }
}

public final class HeldPermit: @unchecked Sendable {
  public let permit: Int
  private let lock: HeldLock

  init(permit: Int, lock: HeldLock) {
    self.permit = permit
    self.lock = lock
  }

  public func updateOwner(childPid: Int32?) {
    lock.updateOwner(childPid: childPid)
  }

  public func release() {
    lock.release()
  }
}

public enum PermitPool {
  public static func queueDir(root: String) -> String {
    URL(fileURLWithPath: XCLaneLayout.permitsDir(root: root))
      .appendingPathComponent("queue")
      .path
  }

  public static func lockPath(root: String, permit: Int) -> String {
    URL(fileURLWithPath: XCLaneLayout.permitsDir(root: root))
      .appendingPathComponent("permit-\(permit).lock")
      .path
  }

  public static func ownerPath(root: String, permit: Int) -> String {
    URL(fileURLWithPath: XCLaneLayout.permitsDir(root: root))
      .appendingPathComponent("permit-\(permit).owner.json")
      .path
  }

  public static func formatHolder(
    _ holder: PermitHolder, nowEpochMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
  ) -> String {
    var parts: [String] = []
    if let jobId = holder.owner.jobId, !jobId.isEmpty {
      parts.append(jobId)
    }
    if let childPid = holder.owner.childPid, childPid > 0 {
      parts.append("child \(childPid)")
    }
    parts.append(holder.owner.label)
    if holder.owner.sinceEpochMs > 0 {
      let elapsedSec = max(0, (nowEpochMs - holder.owner.sinceEpochMs) / 1000)
      parts.append("\(elapsedSec)s")
    }
    return "permit-\(holder.permit): pid \(holder.owner.pid) [\(parts.joined(separator: ", "))]"
  }

  public static func activeWaiters(root: String) -> [WaiterInfo] {
    WaitQueue.activeWaiters(in: queueDir(root: root))
  }

  public static func acquire(
    root: String,
    maxConcurrent: Int,
    waitSeconds: Int,
    label: String,
    worktree: String? = nil,
    jobId: String? = nil,
    beforeAttempt: (@Sendable () async throws -> Void)? = nil,
    isYieldBlocked: (@Sendable () async -> Bool)? = nil,
    onWaitMessage: (@Sendable (String) -> Void)? = nil
  ) async throws -> HeldPermit {
    let count = max(1, maxConcurrent)
    let qDir = queueDir(root: root)
    let deadlineUptime = MonotonicClock.uptimeSeconds() + Double(max(waitSeconds, 0))
    var attempt = 0
    var lastMessageUptime: Double? = nil

    // Yield to GUI before entering the FIFO permit queue so yielded callers do not stall head-of-line.
    if let beforeAttempt {
      try await beforeAttempt()
    }

    var ticket: WaitTicket? = nil
    defer { ticket?.release() }

    while true {
      try Task.checkCancellation()

      if isYieldBlocked == nil, attempt > 0, let beforeAttempt {
        try await beforeAttempt()
      }

      if ticket == nil {
        ticket = WaitQueue.enqueue(
          queueDir: qDir,
          kind: "permit",
          label: label,
          worktree: worktree,
          jobId: jobId,
          target: "permit"
        )
      }

      let ahead = ticket.map { WaitQueue.positionAhead(of: $0, in: qDir) } ?? 0
      let currentHolders = activeHolders(root: root, maxConcurrent: count)
      let busyCount = currentHolders.count
      let freeCount = max(0, count - busyCount)

      if ahead == 0 || ahead < freeCount {
        if let isYieldBlocked, await isYieldBlocked() {
          // Drop FIFO ticket while yielding to Xcode GUI so --no-yield callers behind us can proceed.
          ticket?.release()
          ticket = nil
          if let beforeAttempt {
            try await beforeAttempt()
          }
          continue
        }
        for n in 1...count {
          if let held = KernelLock.tryAcquire(
            lockPath: lockPath(root: root, permit: n),
            ownerPath: ownerPath(root: root, permit: n),
            label: label,
            worktree: worktree,
            jobId: jobId
          ) {
            return HeldPermit(permit: n, lock: held)
          }
        }
      }

      let nowUptime = MonotonicClock.uptimeSeconds()
      let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
      let holders = activeHolders(root: root, maxConcurrent: count)
      let holderSummary = holders.map { formatHolder($0, nowEpochMs: nowMs) }
        .joined(separator: ", ")

      if waitSeconds <= 0 || nowUptime >= deadlineUptime {
        let queuedSuffix = ahead > 0 ? " (\(ahead) waiter(s) ahead in FIFO queue)" : ""
        throw XCLaneError(
          .slotsBusy,
          "All \(count) machine-wide build permit(s) are busy\(holderSummary.isEmpty ? "" : ": \(holderSummary)")\(queuedSuffix)",
          hint: "Wait for an active build to finish or raise maxConcurrent in config.json.",
          details: [
            "maxConcurrent": "\(count)",
            "activeCount": "\(holders.count)",
            "queueAhead": "\(ahead)",
          ],
          next: [
            NextAction(
              command: "xclane status", why: "inspect active build permits, waiters, and lanes")
          ]
        )
      }

      if lastMessageUptime == nil || nowUptime - lastMessageUptime! >= 5.0 {
        let queuePart = ahead > 0 ? "; queue #\(ahead + 1)" : ""
        if holderSummary.isEmpty {
          onWaitMessage?("Waiting for permit (\(holders.count)/\(count) busy\(queuePart))...")
        } else {
          onWaitMessage?(
            "Waiting for permit (\(holders.count)/\(count) busy: \(holderSummary)\(queuePart))...")
        }
        lastMessageUptime = nowUptime
      }

      // Adaptive wait backoff: 100ms -> 150ms -> 250ms for responsive FIFO handoff
      let backoffMs: Int
      switch attempt {
      case 0..<3: backoffMs = 100
      case 3..<7: backoffMs = 150
      default: backoffMs = 250
      }
      attempt += 1

      let remainingMs = max(1, Int((deadlineUptime - nowUptime) * 1000))
      let sleepMs = min(backoffMs, remainingMs)
      try await Task.sleep(for: .milliseconds(sleepMs))
    }
  }

  public static func activeHolders(root: String, maxConcurrent: Int) -> [PermitHolder] {
    let count = max(1, maxConcurrent)
    var permitNumbers = Set(1...count)

    let dir = XCLaneLayout.permitsDir(root: root)
    if let entries = try? FileManager.default.contentsOfDirectory(atPath: dir) {
      for entry in entries where entry.hasPrefix("permit-") && entry.hasSuffix(".lock") {
        let middle = entry.dropFirst("permit-".count).dropLast(".lock".count)
        if let n = Int(middle), n >= 1 {
          permitNumbers.insert(n)
        }
      }
    }

    var holders: [PermitHolder] = []
    for n in permitNumbers.sorted() {
      if let owner = KernelLock.holder(
        lockPath: lockPath(root: root, permit: n),
        ownerPath: ownerPath(root: root, permit: n)
      ) {
        holders.append(PermitHolder(permit: n, owner: owner))
      }
    }
    return holders
  }
}
