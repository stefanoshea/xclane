import Foundation

public struct PrepareStepConfig: Codable, Sendable, Equatable {
    public let name: String
    public let run: [String]
    public let inputs: [String]
    public let outputs: [String]

    public init(name: String, run: [String], inputs: [String], outputs: [String] = []) {
        self.name = name
        self.run = run
        self.inputs = inputs
        self.outputs = outputs
    }

    private enum CodingKeys: String, CodingKey {
        case name, run, inputs, outputs
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.name = try c.decode(String.self, forKey: .name)
        self.run = try c.decode([String].self, forKey: .run)
        self.inputs = try c.decode([String].self, forKey: .inputs)
        self.outputs = try c.decodeIfPresent([String].self, forKey: .outputs) ?? []
    }
}

public struct SyncConfig: Codable, Sendable, Equatable {
    public var includeIgnored: [String]

    public init(includeIgnored: [String] = ["*.xcconfig"]) {
        self.includeIgnored = includeIgnored
    }

    private enum CodingKeys: String, CodingKey {
        case includeIgnored
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.includeIgnored = try c.decodeIfPresent([String].self, forKey: .includeIgnored) ?? ["*.xcconfig"]
    }
}

public struct ProjectSimConfig: Codable, Sendable, Equatable {
    public var deviceName: String?
    public var osVersion: String?

    public init(deviceName: String? = nil, osVersion: String? = nil) {
        self.deviceName = deviceName
        self.osVersion = osVersion
    }
}

public struct ProjectConfig: Codable, Sendable, Equatable {
    public static let fileName = ".xclane.json"

    public var prepare: [PrepareStepConfig]
    public var sync: SyncConfig
    public var sim: ProjectSimConfig?

    public init(
        prepare: [PrepareStepConfig] = [],
        sync: SyncConfig = SyncConfig(),
        sim: ProjectSimConfig? = nil
    ) {
        self.prepare = prepare
        self.sync = sync
        self.sim = sim
    }

    private enum CodingKeys: String, CodingKey {
        case prepare, sync, sim
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.prepare = try c.decodeIfPresent([PrepareStepConfig].self, forKey: .prepare) ?? []
        self.sync = try c.decodeIfPresent(SyncConfig.self, forKey: .sync) ?? SyncConfig()
        self.sim = try c.decodeIfPresent(ProjectSimConfig.self, forKey: .sim)
    }

    public static func load(repoRoot: String) throws(XCLaneError) -> ProjectConfig {
        let path = URL(fileURLWithPath: repoRoot).appendingPathComponent(fileName).path
        guard FileManager.default.fileExists(atPath: path) else {
            return ProjectConfig()
        }
        let data: Data
        do {
            data = try Data(contentsOf: URL(fileURLWithPath: path))
        } catch {
            throw XCLaneError(
                .stateInvalid,
                "Could not read \(path): \(error.localizedDescription)",
                details: ["path": path]
            )
        }
        let decoded: ProjectConfig
        do {
            decoded = try JSONDecoder().decode(ProjectConfig.self, from: data)
        } catch {
            throw XCLaneError(
                .stateInvalid,
                "\(path) is not a valid project config: \(error.localizedDescription)",
                details: ["path": path],
                next: [NextAction(command: "xclane doctor", why: "validate config syntax")]
            )
        }
        for step in decoded.prepare {
            if step.name.isEmpty || step.run.isEmpty || step.inputs.isEmpty {
                throw XCLaneError(
                    .stateInvalid,
                    "\(path): prepare steps require non-empty name, run, and inputs",
                    details: ["path": path]
                )
            }
        }
        return decoded
    }
}
