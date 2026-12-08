import Foundation

public struct SimPoolConfig: Codable, Sendable, Equatable {
    public var autoLease: Bool
    public var maxClones: Int
    public var defaultDeviceName: String?
    public var idleDays: Int
    public var slimClones: Bool

    public init(
        autoLease: Bool = true,
        maxClones: Int = 3,
        defaultDeviceName: String? = nil,
        idleDays: Int = 3,
        slimClones: Bool = false
    ) {
        self.autoLease = autoLease
        self.maxClones = maxClones
        self.defaultDeviceName = defaultDeviceName
        self.idleDays = idleDays
        self.slimClones = slimClones
    }

    private enum CodingKeys: String, CodingKey {
        case autoLease, maxClones, defaultDeviceName, idleDays, slimClones
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.autoLease = try c.decodeIfPresent(Bool.self, forKey: .autoLease) ?? true
        self.maxClones = try c.decodeIfPresent(Int.self, forKey: .maxClones) ?? 3
        self.defaultDeviceName = try c.decodeIfPresent(String.self, forKey: .defaultDeviceName)
        self.idleDays = try c.decodeIfPresent(Int.self, forKey: .idleDays) ?? 3
        self.slimClones = try c.decodeIfPresent(Bool.self, forKey: .slimClones) ?? false
    }
}

public enum EnvMode: String, Codable, Sendable, Equatable {
    case strip
    case allowlist
}

public struct EnvConfig: Codable, Sendable, Equatable {
    public var mode: EnvMode
    public var keep: [String]
    public var strip: [String]

    public init(mode: EnvMode = .strip, keep: [String] = [], strip: [String] = []) {
        self.mode = mode
        self.keep = keep
        self.strip = strip
    }

    private enum CodingKeys: String, CodingKey {
        case mode, keep, strip
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.mode = try c.decodeIfPresent(EnvMode.self, forKey: .mode) ?? .strip
        self.keep = try c.decodeIfPresent([String].self, forKey: .keep) ?? []
        self.strip = try c.decodeIfPresent([String].self, forKey: .strip) ?? []
    }
}

public struct UserConfig: Codable, Sendable, Equatable {
    public var slots: Int
    public var maxConcurrent: Int
    public var waitSeconds: Int
    public var warmSlotWaitSeconds: Int
    public var stallTimeoutSeconds: Int
    public var yieldToXcodeGUI: Bool
    public var guiLeaseTimeoutSeconds: Int
    public var externalGuiLocks: [String]
    public var enableCompilationCache: Bool
    public var compilationCacheLimitMB: Int
    public var dsymCacheLimitMB: Int
    public var includeSimulatorDSYMs: Bool
    public var maxStorageGB: Int?
    public var lowDiskWarningGB: Int
    public var lowDiskWarningPercent: Int
    public var productDirIdleDays: Int
    public var sharePackageCache: Bool
    public var disableIndexStore: Bool
    public var shareSDKCaches: Bool
    public var singleArchSimulator: Bool
    public var fastAgentMode: Bool
    public var slotIdleDays: Int
    public var root: String?
    public var simPool: SimPoolConfig
    public var env: EnvConfig

    public init(
        slots: Int = 3,
        maxConcurrent: Int = 3,
        waitSeconds: Int = 3600,
        warmSlotWaitSeconds: Int = 60,
        stallTimeoutSeconds: Int = 300,
        yieldToXcodeGUI: Bool = true,
        guiLeaseTimeoutSeconds: Int = 600,
        externalGuiLocks: [String] = [],
        enableCompilationCache: Bool = false,
        compilationCacheLimitMB: Int = 10_240,
        dsymCacheLimitMB: Int = 5_120,
        includeSimulatorDSYMs: Bool = false,
        maxStorageGB: Int? = nil,
        lowDiskWarningGB: Int = 30,
        lowDiskWarningPercent: Int = 10,
        productDirIdleDays: Int = 7,
        sharePackageCache: Bool = true,
        disableIndexStore: Bool = true,
        shareSDKCaches: Bool = true,
        singleArchSimulator: Bool = true,
        fastAgentMode: Bool = false,
        slotIdleDays: Int = 30,
        root: String? = nil,
        simPool: SimPoolConfig = SimPoolConfig(),
        env: EnvConfig = EnvConfig()
    ) {
        self.slots = slots
        self.maxConcurrent = maxConcurrent
        self.waitSeconds = waitSeconds
        self.warmSlotWaitSeconds = warmSlotWaitSeconds
        self.stallTimeoutSeconds = stallTimeoutSeconds
        self.yieldToXcodeGUI = yieldToXcodeGUI
        self.guiLeaseTimeoutSeconds = guiLeaseTimeoutSeconds
        self.externalGuiLocks = externalGuiLocks
        self.enableCompilationCache = enableCompilationCache
        self.compilationCacheLimitMB = compilationCacheLimitMB
        self.dsymCacheLimitMB = dsymCacheLimitMB
        self.includeSimulatorDSYMs = includeSimulatorDSYMs
        self.maxStorageGB = maxStorageGB
        self.lowDiskWarningGB = lowDiskWarningGB
        self.lowDiskWarningPercent = lowDiskWarningPercent
        self.productDirIdleDays = productDirIdleDays
        self.sharePackageCache = sharePackageCache
        self.disableIndexStore = disableIndexStore
        self.shareSDKCaches = shareSDKCaches
        self.singleArchSimulator = singleArchSimulator
        self.fastAgentMode = fastAgentMode
        self.slotIdleDays = slotIdleDays
        self.root = root
        self.simPool = simPool
        self.env = env
    }

    private enum CodingKeys: String, CodingKey {
        case slots = "lanes"
        case maxConcurrent
        case waitSeconds
        case warmSlotWaitSeconds = "warmLaneWaitSeconds"
        case stallTimeoutSeconds
        case yieldToXcodeGUI
        case guiLeaseTimeoutSeconds
        case externalGuiLocks
        case enableCompilationCache
        case compilationCacheLimitMB
        case dsymCacheLimitMB
        case includeSimulatorDSYMs
        case maxStorageGB
        case lowDiskWarningGB
        case lowDiskWarningPercent
        case productDirIdleDays
        case sharePackageCache
        case disableIndexStore
        case shareSDKCaches
        case singleArchSimulator
        case fastAgentMode
        case slotIdleDays = "laneIdleDays"
        case root
        case simPool
        case env
    }

    private enum LegacyCodingKeys: String, CodingKey {
        case slots
        case warmSlotWaitSeconds
        case slotIdleDays
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let legacy = try decoder.container(keyedBy: LegacyCodingKeys.self)
        self.slots = try c.decodeIfPresent(Int.self, forKey: .slots)
            ?? legacy.decodeIfPresent(Int.self, forKey: .slots)
            ?? 3
        self.maxConcurrent = try c.decodeIfPresent(Int.self, forKey: .maxConcurrent) ?? 3
        self.waitSeconds = try c.decodeIfPresent(Int.self, forKey: .waitSeconds) ?? 3600
        self.warmSlotWaitSeconds = try c.decodeIfPresent(Int.self, forKey: .warmSlotWaitSeconds)
            ?? legacy.decodeIfPresent(Int.self, forKey: .warmSlotWaitSeconds)
            ?? 60
        self.stallTimeoutSeconds = try c.decodeIfPresent(Int.self, forKey: .stallTimeoutSeconds) ?? 300
        self.yieldToXcodeGUI = try c.decodeIfPresent(Bool.self, forKey: .yieldToXcodeGUI) ?? true
        self.guiLeaseTimeoutSeconds = try c.decodeIfPresent(Int.self, forKey: .guiLeaseTimeoutSeconds) ?? 600
        self.externalGuiLocks = try c.decodeIfPresent([String].self, forKey: .externalGuiLocks) ?? []
        self.enableCompilationCache = try c.decodeIfPresent(Bool.self, forKey: .enableCompilationCache) ?? false
        self.compilationCacheLimitMB = try c.decodeIfPresent(Int.self, forKey: .compilationCacheLimitMB) ?? 10_240
        self.dsymCacheLimitMB = try c.decodeIfPresent(Int.self, forKey: .dsymCacheLimitMB) ?? 5_120
        self.includeSimulatorDSYMs = try c.decodeIfPresent(Bool.self, forKey: .includeSimulatorDSYMs) ?? false
        self.maxStorageGB = try c.decodeIfPresent(Int.self, forKey: .maxStorageGB)
        self.lowDiskWarningGB = try c.decodeIfPresent(Int.self, forKey: .lowDiskWarningGB) ?? 30
        self.lowDiskWarningPercent = try c.decodeIfPresent(Int.self, forKey: .lowDiskWarningPercent) ?? 10
        self.productDirIdleDays = try c.decodeIfPresent(Int.self, forKey: .productDirIdleDays) ?? 7
        self.sharePackageCache = try c.decodeIfPresent(Bool.self, forKey: .sharePackageCache) ?? true
        self.disableIndexStore = try c.decodeIfPresent(Bool.self, forKey: .disableIndexStore) ?? true
        self.shareSDKCaches = try c.decodeIfPresent(Bool.self, forKey: .shareSDKCaches) ?? true
        self.singleArchSimulator = try c.decodeIfPresent(Bool.self, forKey: .singleArchSimulator) ?? true
        self.fastAgentMode = try c.decodeIfPresent(Bool.self, forKey: .fastAgentMode) ?? false
        self.slotIdleDays = try c.decodeIfPresent(Int.self, forKey: .slotIdleDays)
            ?? legacy.decodeIfPresent(Int.self, forKey: .slotIdleDays)
            ?? 30
        self.root = try c.decodeIfPresent(String.self, forKey: .root)
        self.simPool = try c.decodeIfPresent(SimPoolConfig.self, forKey: .simPool) ?? SimPoolConfig()
        self.env = try c.decodeIfPresent(EnvConfig.self, forKey: .env) ?? EnvConfig()
    }

    public static func load(from path: String) throws(XCLaneError) -> UserConfig {
        guard FileManager.default.fileExists(atPath: path) else {
            return UserConfig()
        }
        let data: Data
        do {
            data = try Data(contentsOf: URL(fileURLWithPath: path))
        } catch {
            throw XCLaneError(
                .stateInvalid,
                "Could not read config at \(path): \(error.localizedDescription)",
                details: ["path": path],
                next: [NextAction(command: "xclane doctor", why: "inspect configuration and environment health")]
            )
        }
        let decoded: UserConfig
        do {
            decoded = try JSONDecoder().decode(UserConfig.self, from: data)
        } catch {
            throw XCLaneError(
                .stateInvalid,
                "\(path) is not a valid xclane config: \(error.localizedDescription)",
                details: ["path": path],
                next: [NextAction(command: "xclane doctor", why: "inspect configuration errors")]
            )
        }
        try decoded.validate(path: path)
        return decoded
    }

    public func validate(path: String) throws(XCLaneError) {
        if !(1...16).contains(slots) {
            throw XCLaneError(.stateInvalid, "\(path): lanes must be between 1 and 16 (got \(slots))", details: ["path": path])
        }
        if !(1...32).contains(maxConcurrent) {
            throw XCLaneError(.stateInvalid, "\(path): maxConcurrent must be between 1 and 32 (got \(maxConcurrent))", details: ["path": path])
        }
        if waitSeconds < 0 {
            throw XCLaneError(.stateInvalid, "\(path): waitSeconds must be >= 0", details: ["path": path])
        }
        if warmSlotWaitSeconds < 0 {
            throw XCLaneError(.stateInvalid, "\(path): warmLaneWaitSeconds must be >= 0", details: ["path": path])
        }
        if stallTimeoutSeconds < 0 {
            throw XCLaneError(.stateInvalid, "\(path): stallTimeoutSeconds must be >= 0", details: ["path": path])
        }
        if guiLeaseTimeoutSeconds < 1 {
            throw XCLaneError(.stateInvalid, "\(path): guiLeaseTimeoutSeconds must be >= 1", details: ["path": path])
        }
        if !(1...16).contains(simPool.maxClones) {
            throw XCLaneError(.stateInvalid, "\(path): simPool.maxClones must be between 1 and 16", details: ["path": path])
        }
        if simPool.idleDays < 0 {
            throw XCLaneError(.stateInvalid, "\(path): simPool.idleDays must be >= 0", details: ["path": path])
        }
        if compilationCacheLimitMB < 0 {
            throw XCLaneError(.stateInvalid, "\(path): compilationCacheLimitMB must be >= 0", details: ["path": path])
        }
        if dsymCacheLimitMB < 0 {
            throw XCLaneError(.stateInvalid, "\(path): dsymCacheLimitMB must be >= 0", details: ["path": path])
        }
        if let maxStorageGB, maxStorageGB < 0 {
            throw XCLaneError(.stateInvalid, "\(path): maxStorageGB must be >= 0", details: ["path": path])
        }
        if lowDiskWarningGB < 0 {
            throw XCLaneError(.stateInvalid, "\(path): lowDiskWarningGB must be >= 0", details: ["path": path])
        }
        if !(0...100).contains(lowDiskWarningPercent) {
            throw XCLaneError(.stateInvalid, "\(path): lowDiskWarningPercent must be between 0 and 100", details: ["path": path])
        }
        if productDirIdleDays < 0 {
            throw XCLaneError(.stateInvalid, "\(path): productDirIdleDays must be >= 0", details: ["path": path])
        }
        if slotIdleDays < 0 {
            throw XCLaneError(.stateInvalid, "\(path): laneIdleDays must be >= 0", details: ["path": path])
        }
        if let root, root.isEmpty {
            throw XCLaneError(.stateInvalid, "\(path): root cannot be empty", details: ["path": path])
        }
    }
}
