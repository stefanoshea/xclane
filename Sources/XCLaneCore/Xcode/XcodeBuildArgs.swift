import CryptoKit
import Foundation

public struct BuildFlavor: Codable, Sendable, Equatable {
    public let scheme: String?
    public let configuration: String?
    public let destinationFamily: String?
    public let actionClass: String
    public let keySettingsHash: String

    public var cacheKey: String {
        "\(scheme ?? "")|\(configuration ?? "")|\(destinationFamily ?? "")|\(actionClass)|\(keySettingsHash)"
    }

    public static func normalizedSDKFamily(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return nil }
        switch trimmed {
        case "ios simulator", "iphonesimulator":
            return "iphonesimulator"
        case "ios", "iphoneos":
            return "iphoneos"
        case "watchos simulator", "watchsimulator":
            return "watchsimulator"
        case "watchos":
            return "watchos"
        case "tvos simulator", "appletvsimulator":
            return "appletvsimulator"
        case "tvos", "appletvos":
            return "appletvos"
        case "visionos simulator", "xrsimulator":
            return "xrsimulator"
        case "visionos", "xros":
            return "xros"
        case "macos", "macosx", "mac catalyst", "maccatalyst":
            return "macosx"
        default:
            return trimmed
        }
    }

    /// Treats `build` and `test` actions as compatible warm flavors when scheme, configuration,
    /// destination family, and key build settings match, avoiding false rebuild warnings when
    /// running `test` immediately after `build` in the same slot.
    public func isEquivalent(to other: BuildFlavor) -> Bool {
        if self == other {
            return true
        }
        let compatibleActions: Set<String> = ["build", "test"]
        return compatibleActions.contains(actionClass)
            && compatibleActions.contains(other.actionClass)
            && scheme == other.scheme
            && configuration == other.configuration
            && destinationFamily == other.destinationFamily
            && keySettingsHash == other.keySettingsHash
    }

    public init(
        scheme: String?,
        configuration: String?,
        destinationFamily: String?,
        actionClass: String,
        keySettingsHash: String
    ) {
        self.scheme = scheme
        self.configuration = configuration
        self.destinationFamily = destinationFamily
        self.actionClass = actionClass
        self.keySettingsHash = keySettingsHash
    }

    public func transitionDescription(to current: BuildFlavor) -> String {
        if scheme != current.scheme {
            return "\(scheme ?? "none") -> \(current.scheme ?? "none")"
        }
        let prev = self
        func label(_ f: BuildFlavor) -> String {
            var parts: [String] = [f.scheme ?? "none"]
            if prev.configuration != current.configuration {
                parts.append(f.configuration ?? "default")
            }
            if prev.destinationFamily != current.destinationFamily {
                parts.append(f.destinationFamily ?? "any")
            }
            if prev.actionClass != current.actionClass {
                parts.append(f.actionClass)
            }
            if prev.keySettingsHash != current.keySettingsHash {
                parts.append("settings:\(f.keySettingsHash.isEmpty ? "none" : f.keySettingsHash)")
            }
            return parts.joined(separator: " ")
        }
        return "\(label(prev)) -> \(label(current))"
    }
}

public struct SimulatorDestinationRequest: Sendable, Equatable {
    public let argIndex: Int
    public let rawValue: String
    public let platform: String
    public let deviceName: String
    public let osVersion: String?

    public init(
        argIndex: Int,
        rawValue: String,
        platform: String,
        deviceName: String,
        osVersion: String?
    ) {
        self.argIndex = argIndex
        self.rawValue = rawValue
        self.platform = platform
        self.deviceName = deviceName
        self.osVersion = osVersion
    }
}

public struct ProductHandoutMapping: Sendable, Equatable {
    public let from: String
    public let to: String

    public init(from: String, to: String) {
        self.from = from
        self.to = to
    }
}

public struct RewrittenXcodeBuildArgs: Sendable, Equatable {
    public let args: [String]
    public let cwd: String
    public let derivedDataAsked: String?
    public let handOut: [ProductHandoutMapping]
    public let flavor: BuildFlavor
    public let simulatorRequest: SimulatorDestinationRequest?
    public let explicitSimulatorUDID: String?
    public let isTestAction: Bool
    public let containerRelativePath: String?

    public init(
        args: [String],
        cwd: String,
        derivedDataAsked: String?,
        handOut: [ProductHandoutMapping],
        flavor: BuildFlavor,
        simulatorRequest: SimulatorDestinationRequest?,
        explicitSimulatorUDID: String? = nil,
        isTestAction: Bool,
        containerRelativePath: String? = nil
    ) {
        self.args = args
        self.cwd = cwd
        self.derivedDataAsked = derivedDataAsked
        self.handOut = handOut
        self.flavor = flavor
        self.simulatorRequest = simulatorRequest
        self.explicitSimulatorUDID = explicitSimulatorUDID
        self.isTestAction = isTestAction
        self.containerRelativePath = containerRelativePath
    }
}

public enum XcodeBuildArgs {
    public static let queryOnlyFlags: Set<String> = [
        "-list",
        "-showBuildSettings",
        "-showDestinations",
    ]

    public static let nonOptimizedActions: Set<String> = [
        "archive",
        "install",
        "exportArchive",
        "clean",
        "analyze",
    ]

    public static func isQueryOrNonBuildInvocation(_ args: [String]) -> Bool {
        if needsNoProject(args) || args.contains(where: { queryOnlyFlags.contains($0) }) {
            return true
        }
        let actions = extractActions(from: args)
        return actions.contains(where: { nonOptimizedActions.contains($0) })
    }

    private static let noProjectFlags: Set<String> = [
        "-help",
        "--help",
        "-usage",
        "-version",
        "-showsdks",
        "-license",
        "-runFirstLaunch",
        "-checkFirstLaunchStatus",
        "-downloadPlatform",
        "-downloadAllPlatforms",
        "-importPlatform",
        "-downloadComponent",
        "-importComponent",
        "-create-xcframework",
        "-exportArchive",
        "-exportNotarizedApp",
    ]

    private static let treeInputs: Set<String> = [
        "-project",
        "-workspace",
        "-xcconfig",
        "-exportOptionsPlist",
    ]

    private static let outsidePaths: Set<String> = [
        "-resultBundlePath",
        "-resultStreamPath",
        "-archivePath",
        "-exportPath",
        "-xctestrun",
        "-testProductsPath",
        "-test-enumeration-output-path",
        "-localizationPath",
        "-codesizeProfileOutputDir",
        "-importPath",
        "-authenticationKeyPath",
        "-packageCachePath",
        "-clonedSourcePackagesDirPath",
    ]

    private static let productSettings: Set<String> = [
        "SYMROOT",
        "DSTROOT",
        "BUILD_DIR",
        "BUILD_ROOT",
        "CONFIGURATION_BUILD_DIR",
    ]

    private static let valueTakingFlags: Set<String> = [
        "-project",
        "-target",
        "-workspace",
        "-scheme",
        "-configuration",
        "-xcconfig",
        "-sdk",
        "-arch",
        "-destination",
        "-destination-timeout",
        "-derivedDataPath",
        "-resultBundlePath",
        "-resultStreamPath",
        "-archivePath",
        "-exportPath",
        "-exportOptionsPlist",
        "-xctestrun",
        "-testProductsPath",
        "-testPlan",
        "-test-enumeration-style",
        "-test-enumeration-format",
        "-test-enumeration-output-path",
        "-localizationPath",
        "-codesizeProfileOutputDir",
        "-importPath",
        "-authenticationKeyPath",
        "-authenticationKeyID",
        "-authenticationKeyIssuerID",
        "-packageCachePath",
        "-clonedSourcePackagesDirPath",
        "-jobs",
        "-toolchain",
        "-scmProvider",
        "-parallel-testing-worker-count",
        "-maximum-concurrent-test-simulator-destinations",
        "-maximum-concurrent-test-device-destinations",
        "-test-iterations",
        "-test-timeouts-enabled",
        "-default-test-execution-time-allowance",
        "-maximum-test-execution-time-allowance",
        "-exportLanguage",
        "-only-testing",
        "-skip-testing",
        "-only-test-configuration",
        "-skip-test-configuration",
    ]

    public static func needsNoProject(_ args: [String]) -> Bool {
        for arg in args {
            if noProjectFlags.contains(arg) {
                return true
            }
        }
        return false
    }

    /// Extracts action verbs (such as `build`, `test`, `archive`, `clean`) while skipping
    /// option flags and their values so scheme/target names matching action words are ignored.
    public static func extractActions(from args: [String]) -> [String] {
        var actions: [String] = []
        var i = 0
        while i < args.count {
            let arg = args[i]
            if treeInputs.contains(arg) || outsidePaths.contains(arg) || valueTakingFlags.contains(arg),
               i + 1 < args.count
            {
                i += 2
                continue
            }
            if !arg.hasPrefix("-") && !arg.contains("=") {
                actions.append(arg)
            }
            i += 1
        }
        return actions
    }

    public static func rewrite(
        args: [String],
        cwd: String,
        worktree: String,
        slotSrc: String,
        slotDerivedData: String,
        defaultDestinationFamily: String? = nil
    ) -> RewrittenXcodeBuildArgs {
        let normCwd = normalizePath(cwd)
        let normWorktree = normalizePath(worktree)
        let normSlotSrc = normalizePath(slotSrc)
        let normDerivedData = normalizePath(slotDerivedData)

        let rewrittenCwd: String
        if let mapped = mapIfInsideWorktree(normCwd, worktree: normWorktree, slotSrc: normSlotSrc) {
            rewrittenCwd = mapped
        } else {
            rewrittenCwd = normSlotSrc
        }

        var output: [String] = []
        output.reserveCapacity(args.count + 2)

        var derivedDataAsked: String?
        var sawDerivedData = false
        var handOut: [ProductHandoutMapping] = []
        var simulatorRequest: SimulatorDestinationRequest?
        var explicitSimulatorUDID: String?

        var scheme: String?
        var configuration: String?
        var destinationFamily: String?
        var sdkValue: String?
        var containerRelativePath: String?
        var actions: [String] = []
        var keySettings: [String] = []

        var i = 0
        while i < args.count {
            let arg = args[i]

            if treeInputs.contains(arg), i + 1 < args.count {
                let rawValue = args[i + 1]
                let mapped = mapTreeInput(
                    rawValue,
                    cwd: normCwd,
                    worktree: normWorktree,
                    slotSrc: normSlotSrc
                )
                if arg == "-workspace" || arg == "-project" {
                    let containerID = relativeOrPath(mapped, root: normSlotSrc)
                    keySettings.append("\(arg)=\(containerID)")
                    if containerRelativePath == nil || arg == "-workspace" {
                        containerRelativePath = containerID
                    }
                }
                output.append(arg)
                output.append(mapped)
                i += 2
                continue
            }

            if outsidePaths.contains(arg), i + 1 < args.count {
                let rawValue = args[i + 1]
                let resolved = resolvePath(rawValue, against: normCwd)
                output.append(arg)
                output.append(resolved)
                i += 2
                continue
            }

            if arg == "-derivedDataPath", i + 1 < args.count {
                let rawValue = args[i + 1]
                derivedDataAsked = resolvePath(rawValue, against: normCwd)
                if !sawDerivedData {
                    output.append("-derivedDataPath")
                    output.append(normDerivedData)
                    sawDerivedData = true
                }
                i += 2
                continue
            }

            if arg == "-destination", i + 1 < args.count {
                let rawValue = args[i + 1]
                output.append(arg)
                let valueIndex = output.count
                output.append(rawValue)

                let parsed = parseDestination(rawValue)
                if destinationFamily == nil, let platform = parsed["platform"] {
                    destinationFamily = platform
                }
                if simulatorRequest == nil,
                   let req = extractSimulatorRequest(rawValue: rawValue, parsed: parsed, argIndex: valueIndex) {
                    simulatorRequest = req
                } else if explicitSimulatorUDID == nil,
                          parsed["platform"]?.localizedCaseInsensitiveContains("Simulator") == true,
                          let id = parsed["id"],
                          !id.isEmpty,
                          id.count <= 64,
                          id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") })
                {
                    explicitSimulatorUDID = id
                }
                i += 2
                continue
            }

            if arg == "-scheme", i + 1 < args.count {
                scheme = args[i + 1]
                output.append(arg)
                output.append(args[i + 1])
                i += 2
                continue
            }

            if arg == "-configuration", i + 1 < args.count {
                configuration = args[i + 1]
                output.append(arg)
                output.append(args[i + 1])
                i += 2
                continue
            }

            if arg == "-sdk", i + 1 < args.count {
                sdkValue = args[i + 1]
                keySettings.append("-sdk=\(args[i + 1])")
                output.append(arg)
                output.append(args[i + 1])
                i += 2
                continue
            }

            if arg == "-arch", i + 1 < args.count {
                keySettings.append("-arch=\(args[i + 1])")
                output.append(arg)
                output.append(args[i + 1])
                i += 2
                continue
            }

            if arg == "-toolchain", i + 1 < args.count {
                keySettings.append("-toolchain=\(args[i + 1])")
                output.append(arg)
                output.append(args[i + 1])
                i += 2
                continue
            }

            if arg.hasPrefix("-only-testing:@") {
                let rawPath = String(arg.dropFirst("-only-testing:@".count))
                let mapped = mapTreeInput(
                    rawPath,
                    cwd: normCwd,
                    worktree: normWorktree,
                    slotSrc: normSlotSrc
                )
                output.append("-only-testing:@\(mapped)")
                i += 1
                continue
            }

            if arg.hasPrefix("-skip-testing:@") {
                let rawPath = String(arg.dropFirst("-skip-testing:@".count))
                let mapped = mapTreeInput(
                    rawPath,
                    cwd: normCwd,
                    worktree: normWorktree,
                    slotSrc: normSlotSrc
                )
                output.append("-skip-testing:@\(mapped)")
                i += 1
                continue
            }

            if (arg == "-only-testing" || arg == "-skip-testing"), i + 1 < args.count {
                let nextVal = args[i + 1]
                output.append(arg)
                if nextVal.hasPrefix("@") {
                    let rawPath = String(nextVal.dropFirst())
                    let mapped = mapTreeInput(
                        rawPath,
                        cwd: normCwd,
                        worktree: normWorktree,
                        slotSrc: normSlotSrc
                    )
                    output.append("@\(mapped)")
                } else {
                    output.append(nextVal)
                }
                i += 2
                continue
            }

            if valueTakingFlags.contains(arg), i + 1 < args.count {
                output.append(arg)
                output.append(args[i + 1])
                i += 2
                continue
            }

            if !arg.hasPrefix("-"), let eqIdx = arg.firstIndex(of: "=") {
                let key = String(arg[..<eqIdx])
                let value = String(arg[arg.index(after: eqIdx)...])

                if productSettings.contains(key), !value.contains("$(") {
                    let hostDest = resolvePath(value, against: normCwd)
                    let slotDest = URL(fileURLWithPath: normDerivedData)
                        .appendingPathComponent("xclane-handout")
                        .appendingPathComponent(key)
                        .path
                    output.append("\(key)=\(slotDest)")
                    handOut.append(ProductHandoutMapping(from: slotDest, to: hostDest))
                } else {
                    output.append(arg)
                    keySettings.append(arg)
                }
                i += 1
                continue
            }

            if !arg.hasPrefix("-") {
                actions.append(arg)
            }
            output.append(arg)
            i += 1
        }

        if !sawDerivedData {
            output.append("-derivedDataPath")
            output.append(normDerivedData)
        }

        let isTestAction = actions.contains("test") || actions.contains("test-without-building")
        let actionClass = classifyActions(actions)
        let resolvedDestFamily = destinationFamily ?? sdkValue ?? defaultDestinationFamily
        let keySettingsHash = computeKeySettingsHash(keySettings)

        let flavor = BuildFlavor(
            scheme: scheme,
            configuration: configuration,
            destinationFamily: resolvedDestFamily,
            actionClass: actionClass,
            keySettingsHash: keySettingsHash
        )

        return RewrittenXcodeBuildArgs(
            args: output,
            cwd: rewrittenCwd,
            derivedDataAsked: derivedDataAsked,
            handOut: handOut,
            flavor: flavor,
            simulatorRequest: simulatorRequest,
            explicitSimulatorUDID: explicitSimulatorUDID,
            isTestAction: isTestAction,
            containerRelativePath: containerRelativePath
        )
    }

    public static func replacingDestination(
        in args: [String],
        at index: Int,
        platform: String,
        udid: String
    ) -> [String] {
        guard args.indices.contains(index) else { return args }
        var updated = args
        updated[index] = "platform=\(platform),id=\(udid)"
        return updated
    }

    public static func extractDestinationPlatform(from args: [String]) -> String? {
        var i = 0
        while i < args.count {
            if args[i] == "-destination", i + 1 < args.count {
                let raw = args[i + 1]
                let parsed = parseDestination(raw)
                if let platform = parsed["platform"], !platform.isEmpty {
                    return platform
                }
                if let generic = parsed["generic/platform"], !generic.isEmpty {
                    return generic
                }
            }
            i += 1
        }
        return nil
    }

    public static func extractTestPlan(from args: [String]) -> String? {
        var i = 0
        while i < args.count {
            if args[i] == "-testPlan", i + 1 < args.count {
                return args[i + 1]
            }
            i += 1
        }
        return nil
    }

    /// Normalizes a previous `xcodebuild` argument list into a portable replay command
    /// suitable for warming another build slot in the background (`xclane slots warm`).
    public static func canonicalWarmArgs(
        from rawArgs: [String],
        cwd: String,
        worktree: String
    ) -> [String]? {
        guard !rawArgs.isEmpty, !needsNoProject(rawArgs) else {
            return nil
        }

        let normCwd = normalizePath(cwd)
        let normWorktree = normalizePath(worktree)

        let strippedValueFlags: Set<String> = [
            "-derivedDataPath",
            "-resultBundlePath",
            "-resultStreamPath",
            "-only-testing",
            "-skip-testing",
            "-xctestrun",
            "-test-enumeration-style",
            "-test-enumeration-format",
            "-test-enumeration-output-path",
            "-jobs",
            "-parallel-testing-worker-count",
            "-maximum-parallel-testing-workers",
            "-maximum-concurrent-test-simulator-destinations",
        ]
        let strippedSingleFlags: Set<String> = [
            "-enumerate-tests",
            "-parallel-testing-enabled",
        ]
        let strippedSettingPrefixes = [
            "COMPILATION_CACHE_ENABLE_CACHING=",
            "COMPILATION_CACHE_ENABLE_PLUGIN=",
            "COMPILATION_CACHE_REMOTE_SERVICE_PATH=",
            "COMPILATION_CACHE_PATH=",
            "SWIFT_OTHER_PREFIX_MAPPINGS=",
            "CLANG_OTHER_PREFIX_MAPPINGS=",
        ]

        var normalized: [String] = []
        var actions: [String] = []
        var sawBuildForTesting = false
        var i = 0

        while i < rawArgs.count {
            let arg = rawArgs[i]

            if arg == "-parallel-testing-enabled", i + 1 < rawArgs.count {
                i += 2
                continue
            }
            if strippedSingleFlags.contains(arg) {
                i += 1
                continue
            }
            if arg.hasPrefix("-only-testing:") || arg.hasPrefix("-skip-testing:") {
                i += 1
                continue
            }
            if strippedValueFlags.contains(arg) {
                i += (i + 1 < rawArgs.count) ? 2 : 1
                continue
            }
            if strippedSettingPrefixes.contains(where: { arg.hasPrefix($0) }) {
                i += 1
                continue
            }

            if (arg == "-project" || arg == "-workspace" || arg == "-xcconfig"), i + 1 < rawArgs.count {
                let rawVal = rawArgs[i + 1]
                let resolved = resolvePath(rawVal, against: normCwd)
                let portable: String
                if let mappedInWt = relativeToWorktreeIfInside(resolved, worktree: normWorktree) {
                    portable = mappedInWt
                } else {
                    portable = resolved
                }
                normalized.append(arg)
                normalized.append(portable)
                i += 2
                continue
            }

            if arg == "-destination", i + 1 < rawArgs.count {
                let rawDest = rawArgs[i + 1]
                let parsed = parseDestination(rawDest)
                normalized.append(arg)
                if let platform = parsed["platform"],
                   platform.localizedCaseInsensitiveContains("Simulator"),
                   let id = parsed["id"], !id.isEmpty
                {
                    normalized.append("generic/platform=\(platform)")
                } else {
                    normalized.append(rawDest)
                }
                i += 2
                continue
            }

            if valueTakingFlags.contains(arg), i + 1 < rawArgs.count {
                normalized.append(arg)
                normalized.append(rawArgs[i + 1])
                i += 2
                continue
            }

            if !arg.hasPrefix("-"), !arg.contains("=") {
                actions.append(arg)
                if arg == "clean" || arg == "archive" || arg == "install" {
                    return nil
                }
                if arg == "test" || arg == "test-without-building" {
                    if !sawBuildForTesting {
                        normalized.append("build-for-testing")
                        sawBuildForTesting = true
                    }
                    i += 1
                    continue
                }
                if arg == "build-for-testing" {
                    sawBuildForTesting = true
                }
            }

            normalized.append(arg)
            i += 1
        }

        if actions.contains("clean") || actions.contains("archive") {
            return nil
        }
        return normalized.isEmpty ? nil : normalized
    }

    private static func relativeToWorktreeIfInside(_ absolutePath: String, worktree: String) -> String? {
        for wtVariant in privatePathVariants(worktree) {
            if absolutePath == wtVariant {
                return "."
            }
            let prefix = wtVariant == "/" ? "/" : wtVariant + "/"
            if absolutePath.hasPrefix(prefix) {
                return String(absolutePath.dropFirst(prefix.count))
            }
        }
        return nil
    }

    // MARK: - Helpers

    private static func normalizePath(_ path: String) -> String {
        let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
        if standardized.count > 1, standardized.hasSuffix("/") {
            return String(standardized.dropLast())
        }
        return standardized
    }

    private static func resolvePath(_ raw: String, against base: String) -> String {
        if raw.hasPrefix("/") {
            return normalizePath(raw)
        }
        let combined = URL(fileURLWithPath: base).appendingPathComponent(raw).standardizedFileURL.path
        if combined.count > 1, combined.hasSuffix("/") {
            return String(combined.dropLast())
        }
        return combined
    }

    private static func mapTreeInput(
        _ raw: String,
        cwd: String,
        worktree: String,
        slotSrc: String
    ) -> String {
        let resolved = resolvePath(raw, against: cwd)
        if let mapped = mapIfInsideWorktree(resolved, worktree: worktree, slotSrc: slotSrc) {
            return mapped
        }
        return resolved
    }

    private static func relativeOrPath(_ path: String, root: String) -> String {
        let prefix = root == "/" ? "/" : root + "/"
        if path.hasPrefix(prefix) {
            return String(path.dropFirst(prefix.count))
        }
        return path
    }

    private static func mapIfInsideWorktree(
        _ absolutePath: String,
        worktree: String,
        slotSrc: String
    ) -> String? {
        for wtVariant in privatePathVariants(worktree) {
            if absolutePath == wtVariant {
                return slotSrc
            }
            let prefix = wtVariant == "/" ? "/" : wtVariant + "/"
            if absolutePath.hasPrefix(prefix) {
                let rel = String(absolutePath.dropFirst(prefix.count))
                return URL(fileURLWithPath: slotSrc).appendingPathComponent(rel).path
            }
        }
        return nil
    }

    private static func privatePathVariants(_ path: String) -> [String] {
        var variants = [path]
        if path.hasPrefix("/private/var/") || path == "/private/var"
            || path.hasPrefix("/private/tmp/") || path == "/private/tmp"
            || path.hasPrefix("/private/etc/") || path == "/private/etc"
        {
            variants.append(String(path.dropFirst("/private".count)))
        } else if path.hasPrefix("/var/") || path == "/var"
            || path.hasPrefix("/tmp/") || path == "/tmp"
            || path.hasPrefix("/etc/") || path == "/etc"
        {
            variants.append("/private" + path)
        }
        return variants
    }

    private static func parseDestination(_ value: String) -> [String: String] {
        var result: [String: String] = [:]
        for part in value.split(separator: ",") {
            let trimmed = part.trimmingCharacters(in: .whitespaces)
            guard let eq = trimmed.firstIndex(of: "=") else { continue }
            let rawKey = String(trimmed[..<eq]).trimmingCharacters(in: .whitespaces)
            let val = String(trimmed[trimmed.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            if rawKey.hasPrefix("generic/") {
                let normalizedKey = String(rawKey.dropFirst("generic/".count))
                result["generic"] = "1"
                result[normalizedKey] = val
            } else {
                result[rawKey] = val
            }
        }
        return result
    }

    private static func extractSimulatorRequest(
        rawValue: String,
        parsed: [String: String],
        argIndex: Int
    ) -> SimulatorDestinationRequest? {
        guard let platform = parsed["platform"],
              platform.localizedCaseInsensitiveContains("Simulator")
        else {
            return nil
        }
        if let id = parsed["id"], !id.isEmpty {
            return nil
        }
        guard let name = parsed["name"], !name.isEmpty else {
            return nil
        }
        if name.lowercased().hasPrefix("any ") {
            return nil
        }
        let osVersion = parsed["OS"].flatMap { val -> String? in
            if val.isEmpty || val.lowercased() == "latest" { return nil }
            return val
        }
        return SimulatorDestinationRequest(
            argIndex: argIndex,
            rawValue: rawValue,
            platform: platform,
            deviceName: name,
            osVersion: osVersion
        )
    }

    private static func classifyActions(_ actions: [String]) -> String {
        if actions.contains("test") || actions.contains("test-without-building") || actions.contains("build-for-testing") {
            return "test"
        }
        if actions.contains("archive") {
            return "archive"
        }
        if actions.contains("analyze") {
            return "analyze"
        }
        if actions.contains("install") {
            return "install"
        }
        if actions == ["clean"] {
            return "clean"
        }
        return "build"
    }

    private static func computeKeySettingsHash(_ settings: [String]) -> String {
        guard !settings.isEmpty else { return "" }
        let joined = settings.sorted().joined(separator: "\n")
        let digest = SHA256.hash(data: Data(joined.utf8))
        return digest.prefix(6).map { String(format: "%02x", $0) }.joined()
    }
}
