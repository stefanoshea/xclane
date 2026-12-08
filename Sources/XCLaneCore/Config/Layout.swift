import CryptoKit
import Foundation

public struct RepoIdentity: Sendable, Equatable {
    public let worktree: String
    public let main: String
    public let dir: String

    public init(worktree: String, main: String, dir: String) {
        self.worktree = worktree
        self.main = main
        self.dir = dir
    }

    public var repoRecordPath: String {
        URL(fileURLWithPath: dir).appendingPathComponent("repo.json").path
    }

    public var logsDir: String {
        URL(fileURLWithPath: dir).appendingPathComponent("logs").path
    }

    public var cacheDir: String {
        URL(fileURLWithPath: dir).appendingPathComponent("cache").path
    }

    public var packageCacheDir: String {
        URL(fileURLWithPath: cacheDir).appendingPathComponent("package-cache").path
    }

    public var compilationCacheDir: String {
        URL(fileURLWithPath: cacheDir).appendingPathComponent("compilation-cache").path
    }

    public var dsymCacheDir: String {
        URL(fileURLWithPath: cacheDir).appendingPathComponent("dsym-cache").path
    }

    public var testTimingsPath: String {
        URL(fileURLWithPath: cacheDir).appendingPathComponent("test-timings.json").path
    }

    public var sourcePackagesSnapshotDir: String {
        URL(fileURLWithPath: cacheDir).appendingPathComponent("source-packages-snapshot").path
    }

    public var sourcePackagesSnapshotMetaPath: String {
        URL(fileURLWithPath: cacheDir).appendingPathComponent("source-packages-snapshot.json").path
    }

    public var sourcePackagesSnapshotLockPath: String {
        URL(fileURLWithPath: cacheDir).appendingPathComponent("source-packages-snapshot.lock").path
    }

    public var sourcePackagesSnapshotOwnerPath: String {
        URL(fileURLWithPath: cacheDir).appendingPathComponent("source-packages-snapshot.owner.json").path
    }

    public var slotsDir: String {
        URL(fileURLWithPath: dir).appendingPathComponent("slots").path
    }

    public func slotPaths(_ n: Int) -> SlotPaths {
        let slotDir = URL(fileURLWithPath: slotsDir).appendingPathComponent("\(n)").path
        return SlotPaths(n: n, dir: slotDir)
    }
}

public struct SlotPaths: Sendable, Equatable {
    public let n: Int
    public let dir: String
    public let src: String
    public let derivedData: String
    public let state: String
    public let manifest: String
    public let lock: String
    public let owner: String

    public init(n: Int, dir: String) {
        self.n = n
        self.dir = dir
        let base = URL(fileURLWithPath: dir)
        self.src = base.appendingPathComponent("src").path
        self.derivedData = base.appendingPathComponent("DerivedData").path
        self.state = base.appendingPathComponent("state.json").path
        self.manifest = base.appendingPathComponent("manifest.json").path
        self.lock = base.appendingPathComponent("slot.lock").path
        self.owner = base.appendingPathComponent("owner.json").path
    }
}

public enum XCLaneLayout {
    public static func effectiveHome(env: [String: String] = ProcessInfo.processInfo.environment) -> String {
        if let home = env["HOME"], !home.isEmpty {
            return home == "~" ? NSHomeDirectory() : home
        }
        return NSHomeDirectory()
    }

    public static func configPath(env: [String: String], home: String) -> String {
        if let override = env["XCLANE_CONFIG"], !override.isEmpty {
            return expandTilde(override, home: home)
        }
        let xdg = env["XDG_CONFIG_HOME"].flatMap { $0.isEmpty ? nil : expandTilde($0, home: home) }
            ?? URL(fileURLWithPath: home).appendingPathComponent(".config").path
        return URL(fileURLWithPath: xdg)
            .appendingPathComponent("xclane")
            .appendingPathComponent("config.json")
            .path
    }

    public static func slotsRoot(env: [String: String], home: String, configured: String?) -> String {
        if let override = env["XCLANE_HOME"], !override.isEmpty {
            return expandTilde(override, home: home)
        }
        if let configured, !configured.isEmpty {
            return expandTilde(configured, home: home)
        }
        return URL(fileURLWithPath: home)
            .appendingPathComponent("Library/Developer/xclane")
            .path
    }

    public static func expandTilde(_ path: String, home: String) -> String {
        if path == "~" { return home }
        if path.hasPrefix("~/") {
            return URL(fileURLWithPath: home).appendingPathComponent(String(path.dropFirst(2))).path
        }
        return path
    }

    public static func repoDir(root: String, main: String) -> String {
        let name = URL(fileURLWithPath: main).lastPathComponent
        let digest = SHA256.hash(data: Data(main.utf8))
        let shortHex = digest.prefix(4).map { String(format: "%02x", $0) }.joined()
        return URL(fileURLWithPath: root).appendingPathComponent("\(name)-\(shortHex)").path
    }

    public static func permitsDir(root: String) -> String {
        URL(fileURLWithPath: root).appendingPathComponent("permits").path
    }

    public static func guiLeasesDir(root: String) -> String {
        URL(fileURLWithPath: root).appendingPathComponent("gui-leases").path
    }

    public static func simulatorsDir(root: String) -> String {
        URL(fileURLWithPath: root).appendingPathComponent("simulators").path
    }

    public static func coreSimulatorDevicesDir(home: String = effectiveHome()) -> String {
        URL(fileURLWithPath: home)
            .appendingPathComponent("Library/Developer/CoreSimulator/Devices")
            .path
    }

    public static func sharedSDKCachesDir(root: String) -> String {
        URL(fileURLWithPath: root).appendingPathComponent("shared-sdk").path
    }

    public static func sweptStampPath(root: String) -> String {
        URL(fileURLWithPath: root).appendingPathComponent(".swept").path
    }

    public static func lastEnvPath(root: String) -> String {
        URL(fileURLWithPath: root).appendingPathComponent(".last-env.json").path
    }
}
