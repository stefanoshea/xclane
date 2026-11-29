import Darwin
import Foundation

public enum TestTimingsStore {
    public static func load(from path: String) -> [String: Double] {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
              let decoded = try? JSONDecoder().decode([String: Double].self, from: data)
        else {
            return [:]
        }
        return decoded
    }

    public static func mergeAndSave(
        observed: [String: Double],
        to path: String
    ) {
        guard !observed.isEmpty else { return }
        let url = URL(fileURLWithPath: path)
        let parent = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)

        let lockPath = parent.appendingPathComponent("test-timings.lock").path
        let ownerPath = parent.appendingPathComponent("test-timings.owner.json").path
        let deadline = Date().addingTimeInterval(5.0)
        var held: HeldLock?
        while Date() < deadline {
            if let lock = KernelLock.tryAcquire(
                lockPath: lockPath,
                ownerPath: ownerPath,
                label: "xclane-test-timings"
            ) {
                held = lock
                break
            }
            usleep(10_000)
        }
        guard let lock = held else { return }
        defer { lock.release() }

        var current = load(from: path)
        for (suite, newDuration) in observed where newDuration > 0 {
            if let old = current[suite], old > 0 {
                current[suite] = (0.7 * newDuration) + (0.3 * old)
            } else {
                current[suite] = newDuration
            }
        }
        saveAtomically(current, to: url)
    }

    private static func saveAtomically(_ timings: [String: Double], to url: URL) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(timings) else { return }
        try? data.write(to: url, options: .atomic)
    }
}
