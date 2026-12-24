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
    self.includeIgnored =
      try c.decodeIfPresent([String].self, forKey: .includeIgnored) ?? ["*.xcconfig"]
  }
}

public struct PlatformSimConfig: Codable, Sendable, Equatable {
  public var deviceName: String?
  public var osVersion: String?

  public init(deviceName: String? = nil, osVersion: String? = nil) {
    self.deviceName = deviceName
    self.osVersion = osVersion
  }
}

public struct ProjectSimConfig: Codable, Sendable, Equatable {
  public var deviceName: String?
  public var osVersion: String?
  public var ios: PlatformSimConfig?
  public var watchos: PlatformSimConfig?
  public var tvos: PlatformSimConfig?
  public var visionos: PlatformSimConfig?

  public init(
    deviceName: String? = nil,
    osVersion: String? = nil,
    ios: PlatformSimConfig? = nil,
    watchos: PlatformSimConfig? = nil,
    tvos: PlatformSimConfig? = nil,
    visionos: PlatformSimConfig? = nil
  ) {
    self.deviceName = deviceName
    self.osVersion = osVersion
    self.ios = ios
    self.watchos = watchos
    self.tvos = tvos
    self.visionos = visionos
  }

  /// Resolves simulator defaults scoped strictly to `platform` so an iOS `deviceName`
  /// is never applied to watchOS / tvOS / visionOS schemes.
  public func resolved(forPlatform platform: String) -> (deviceName: String?, osVersion: String?) {
    let lower = platform.lowercased()
    if lower.contains("watch") {
      return (watchos?.deviceName, watchos?.osVersion)
    }
    if lower.contains("tv") {
      return (tvos?.deviceName, tvos?.osVersion)
    }
    if lower.contains("vision") || lower.contains("xr") {
      return (visionos?.deviceName, visionos?.osVersion)
    }
    if lower.contains("ios") || lower.contains("iphone") {
      return (ios?.deviceName ?? deviceName, ios?.osVersion ?? osVersion)
    }
    return (nil, nil)
  }
}

public struct LaneRoleConfig: Codable, Sendable, Equatable {
  public var lane: Int?
  public var scheme: String?
  public var configuration: String?
  public var platform: String?

  public init(
    lane: Int? = nil,
    scheme: String? = nil,
    configuration: String? = nil,
    platform: String? = nil
  ) {
    self.lane = lane
    self.scheme = scheme
    self.configuration = configuration
    self.platform = platform
  }

  public func matches(_ flavor: BuildFlavor) -> Bool {
    if let scheme, !scheme.isEmpty {
      guard let fScheme = flavor.scheme, fScheme.caseInsensitiveCompare(scheme) == .orderedSame
      else {
        return false
      }
    }
    if let configuration, !configuration.isEmpty {
      guard flavor.effectiveConfiguration.caseInsensitiveCompare(configuration) == .orderedSame
      else {
        return false
      }
    }
    if let platform, !platform.isEmpty {
      guard let reqFamily = BuildFlavor.normalizedSDKFamily(platform),
        let fFamily = BuildFlavor.normalizedSDKFamily(flavor.destinationFamily),
        reqFamily == fFamily
      else {
        return false
      }
    }
    return true
  }
}

public struct ProjectLanesConfig: Codable, Sendable, Equatable {
  public var roles: [LaneRoleConfig]

  public init(roles: [LaneRoleConfig] = []) {
    self.roles = roles
  }

  private enum CodingKeys: String, CodingKey {
    case roles
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    self.roles = try c.decodeIfPresent([LaneRoleConfig].self, forKey: .roles) ?? []
  }
}

public struct ProjectCacheConfig: Codable, Sendable, Equatable {
  public var compilationCache: Bool?
  public var compilationCacheLimitMB: Int?

  public init(compilationCache: Bool? = nil, compilationCacheLimitMB: Int? = nil) {
    self.compilationCache = compilationCache
    self.compilationCacheLimitMB = compilationCacheLimitMB
  }
}

public struct ProjectConfig: Codable, Sendable, Equatable {
  public static let fileName = ".xclane.json"

  public var prepare: [PrepareStepConfig]
  public var sync: SyncConfig
  public var sim: ProjectSimConfig?
  public var lanes: ProjectLanesConfig?
  public var cache: ProjectCacheConfig?

  public init(
    prepare: [PrepareStepConfig] = [],
    sync: SyncConfig = SyncConfig(),
    sim: ProjectSimConfig? = nil,
    lanes: ProjectLanesConfig? = nil,
    cache: ProjectCacheConfig? = nil
  ) {
    self.prepare = prepare
    self.sync = sync
    self.sim = sim
    self.lanes = lanes
    self.cache = cache
  }

  private enum CodingKeys: String, CodingKey {
    case prepare, sync, sim, lanes, cache
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    self.prepare = try c.decodeIfPresent([PrepareStepConfig].self, forKey: .prepare) ?? []
    self.sync = try c.decodeIfPresent(SyncConfig.self, forKey: .sync) ?? SyncConfig()
    self.sim = try c.decodeIfPresent(ProjectSimConfig.self, forKey: .sim)
    self.lanes = try c.decodeIfPresent(ProjectLanesConfig.self, forKey: .lanes)
    self.cache = try c.decodeIfPresent(ProjectCacheConfig.self, forKey: .cache)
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
    if let roles = decoded.lanes?.roles {
      for role in roles {
        if let lane = role.lane, lane < 1 {
          throw XCLaneError(
            .stateInvalid,
            "\(path): lanes.roles[].lane must be >= 1 (got \(lane))",
            details: ["path": path]
          )
        }
        let hasMatcher =
          (role.scheme?.isEmpty == false)
          || (role.configuration?.isEmpty == false)
          || (role.platform?.isEmpty == false)
        if !hasMatcher {
          throw XCLaneError(
            .stateInvalid,
            "\(path): lanes.roles entries require at least one of scheme, configuration, or platform",
            details: ["path": path]
          )
        }
      }
    }
    if let limitMB = decoded.cache?.compilationCacheLimitMB, limitMB < 0 {
      throw XCLaneError(
        .stateInvalid,
        "\(path): cache.compilationCacheLimitMB must be >= 0 (got \(limitMB))",
        details: ["path": path]
      )
    }
    return decoded
  }
}
