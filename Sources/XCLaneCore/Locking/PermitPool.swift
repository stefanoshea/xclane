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

    public func release() {
        lock.release()
    }
}

public enum PermitPool {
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

    public static func acquire(
        root: String,
        maxConcurrent: Int,
        waitSeconds: Int,
        label: String,
        worktree: String? = nil,
        beforeAttempt: (@Sendable () async throws -> Void)? = nil,
        onWaitMessage: (@Sendable (String) -> Void)? = nil
    ) async throws -> HeldPermit {
        let count = max(1, maxConcurrent)
        let deadline = Date().addingTimeInterval(TimeInterval(max(waitSeconds, 0)))
        var attempt = 0
        var lastMessageAt: Date? = nil

        while true {
            if let beforeAttempt {
                try await beforeAttempt()
            }

            for n in 1...count {
                if let held = KernelLock.tryAcquire(
                    lockPath: lockPath(root: root, permit: n),
                    ownerPath: ownerPath(root: root, permit: n),
                    label: label,
                    worktree: worktree
                ) {
                    return HeldPermit(permit: n, lock: held)
                }
            }

            let now = Date()
            if waitSeconds <= 0 || now >= deadline {
                let holders = activeHolders(root: root, maxConcurrent: count)
                let holderSummary = holders.map { "permit-\($0.permit): pid \($0.owner.pid) (\($0.owner.label))" }
                    .joined(separator: ", ")
                throw XCLaneError(
                    .slotsBusy,
                    "All \(count) machine-wide build permit(s) are busy\(holderSummary.isEmpty ? "" : ": \(holderSummary)")",
                    hint: "Wait for an active build to finish or raise maxConcurrent in config.json.",
                    details: [
                        "maxConcurrent": "\(count)",
                        "activeCount": "\(holders.count)",
                    ],
                    next: [
                        NextAction(command: "xclane status", why: "inspect active build permits and slots")
                    ]
                )
            }

            if lastMessageAt == nil || now.timeIntervalSince(lastMessageAt!) >= 5.0 {
                onWaitMessage?("Waiting for one of \(count) machine-wide build permit(s)...")
                lastMessageAt = now
            }

            // Adaptive wait backoff: 100ms -> 250ms -> 500ms
            let backoffMs: Int
            switch attempt {
            case 0..<3: backoffMs = 100
            case 3..<7: backoffMs = 250
            default: backoffMs = 500
            }
            attempt += 1

            let remainingMs = max(1, Int(deadline.timeIntervalSince(Date()) * 1000))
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
