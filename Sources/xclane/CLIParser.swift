import Foundation
import XCLaneCore

public struct XcodeBuildCommandOptions: Sendable, Equatable {
    public var fromDir: String?
    public var slot: Int?
    public var waitSeconds: Int?
    public var noYield: Bool
    public var noCache: Bool
    public var forceCache: Bool
    public var enableIndexStore: Bool?
    public var noSharedSDKCaches: Bool
    public var fastAgent: Bool?
    public var affected: Bool
    public var affectedBase: String?
    public var simSlot: Bool?
    public var simDevice: String?
    public var simOS: String?
    public var shards: Int?
    public var productsDir: String?
    public var includeSimulatorDSYMs: Bool
    public var json: Bool
    public var summary: Bool
    public var quiet: Bool
    public var stallTimeoutSeconds: Int?
    public var xcodebuildArgs: [String]

    public init(
        fromDir: String? = nil,
        slot: Int? = nil,
        waitSeconds: Int? = nil,
        noYield: Bool = false,
        noCache: Bool = false,
        forceCache: Bool = false,
        enableIndexStore: Bool? = nil,
        noSharedSDKCaches: Bool = false,
        fastAgent: Bool? = nil,
        affected: Bool = false,
        affectedBase: String? = nil,
        simSlot: Bool? = nil,
        simDevice: String? = nil,
        simOS: String? = nil,
        shards: Int? = nil,
        productsDir: String? = nil,
        includeSimulatorDSYMs: Bool = false,
        json: Bool = false,
        summary: Bool = false,
        quiet: Bool = false,
        stallTimeoutSeconds: Int? = nil,
        xcodebuildArgs: [String] = []
    ) {
        self.fromDir = fromDir
        self.slot = slot
        self.waitSeconds = waitSeconds
        self.noYield = noYield
        self.noCache = noCache
        self.forceCache = forceCache
        self.enableIndexStore = enableIndexStore
        self.noSharedSDKCaches = noSharedSDKCaches
        self.fastAgent = fastAgent
        self.affected = affected
        self.affectedBase = affectedBase
        self.simSlot = simSlot
        self.simDevice = simDevice
        self.simOS = simOS
        self.shards = shards
        self.productsDir = productsDir
        self.includeSimulatorDSYMs = includeSimulatorDSYMs
        self.json = json
        self.summary = summary
        self.quiet = quiet
        self.stallTimeoutSeconds = stallTimeoutSeconds
        self.xcodebuildArgs = xcodebuildArgs
    }
}

public struct RunCommandOptions: Sendable, Equatable {
    public var fromDir: String?
    public var slot: Int?
    public var waitSeconds: Int?
    public var noYield: Bool
    public var noCache: Bool
    public var json: Bool
    public var quiet: Bool
    public var stallTimeoutSeconds: Int?
    public var command: [String]

    public init(
        fromDir: String? = nil,
        slot: Int? = nil,
        waitSeconds: Int? = nil,
        noYield: Bool = false,
        noCache: Bool = false,
        json: Bool = false,
        quiet: Bool = false,
        stallTimeoutSeconds: Int? = nil,
        command: [String] = []
    ) {
        self.fromDir = fromDir
        self.slot = slot
        self.waitSeconds = waitSeconds
        self.noYield = noYield
        self.noCache = noCache
        self.json = json
        self.quiet = quiet
        self.stallTimeoutSeconds = stallTimeoutSeconds
        self.command = command
    }
}

public struct SlotsWarmOptions: Sendable, Equatable {
    public var fromDir: String?
    public var slot: Int?
    public var count: Int?
    public var all: Bool
    public var force: Bool
    public var ifIdle: Bool
    public var lowPriority: Bool
    public var background: Bool
    public var noCache: Bool
    public var forceCache: Bool
    public var enableIndexStore: Bool?
    public var noSharedSDKCaches: Bool
    public var fastAgent: Bool?
    public var waitSeconds: Int?
    public var noYield: Bool
    public var stallTimeoutSeconds: Int?
    public var json: Bool
    public var quiet: Bool
    public var xcodebuildArgs: [String]

    public init(
        fromDir: String? = nil,
        slot: Int? = nil,
        count: Int? = nil,
        all: Bool = false,
        force: Bool = false,
        ifIdle: Bool = false,
        lowPriority: Bool = true,
        background: Bool = false,
        noCache: Bool = false,
        forceCache: Bool = false,
        enableIndexStore: Bool? = nil,
        noSharedSDKCaches: Bool = false,
        fastAgent: Bool? = nil,
        waitSeconds: Int? = nil,
        noYield: Bool = false,
        stallTimeoutSeconds: Int? = nil,
        json: Bool = false,
        quiet: Bool = false,
        xcodebuildArgs: [String] = []
    ) {
        self.fromDir = fromDir
        self.slot = slot
        self.count = count
        self.all = all
        self.force = force
        self.ifIdle = ifIdle
        self.lowPriority = lowPriority
        self.background = background
        self.noCache = noCache
        self.forceCache = forceCache
        self.enableIndexStore = enableIndexStore
        self.noSharedSDKCaches = noSharedSDKCaches
        self.fastAgent = fastAgent
        self.waitSeconds = waitSeconds
        self.noYield = noYield
        self.stallTimeoutSeconds = stallTimeoutSeconds
        self.json = json
        self.quiet = quiet
        self.xcodebuildArgs = xcodebuildArgs
    }
}

public enum SlotsSubcommand: Sendable, Equatable {
    case list(fromDir: String?, json: Bool, sizes: Bool)
    case remove(fromDir: String?, slotNumber: Int?, all: Bool, yes: Bool, json: Bool)
    case prune(json: Bool)
    case warm(SlotsWarmOptions)
}

public enum SimSubcommand: Sendable, Equatable {
    case list(json: Bool)
    case lease(device: String?, osVersion: String?, waitSeconds: Int?, json: Bool)
    case release(udid: String, json: Bool)
    case prune(idleDays: Int?, json: Bool)
    case slim(udid: String?, all: Bool, json: Bool)
}

public enum GUILockSubcommand: Sendable, Equatable {
    case acquire(id: String, label: String, ttlSeconds: Int?, json: Bool)
    case release(id: String, json: Bool)
    case status(json: Bool)
}

public enum PluginClient: String, Codable, Sendable, CaseIterable {
    case antigravity
    case claude
    case codex
    case all
}

public enum PluginSubcommand: Sendable, Equatable {
    case install(
        sourceDir: String?,
        binaryDir: String?,
        pluginDir: String?,
        client: PluginClient,
        skipBinary: Bool,
        json: Bool
    )
    case uninstall(
        binaryDir: String?,
        pluginDir: String?,
        client: PluginClient,
        removeBinary: Bool,
        json: Bool
    )
}

public struct CleanCommandOptions: Sendable, Equatable {
    public var fromDir: String?
    public var repoDir: String?
    public var all: Bool
    public var keepShared: Bool
    public var yes: Bool
    public var force: Bool
    public var json: Bool

    public init(
        fromDir: String? = nil,
        repoDir: String? = nil,
        all: Bool = false,
        keepShared: Bool = false,
        yes: Bool = false,
        force: Bool = false,
        json: Bool = false
    ) {
        self.fromDir = fromDir
        self.repoDir = repoDir
        self.all = all
        self.keepShared = keepShared
        self.yes = yes
        self.force = force
        self.json = json
    }
}

public struct BenchCommandOptions: Sendable, Equatable {
    public var fromDir: String?
    public var noYield: Bool
    public var fastAgent: Bool?
    public var forceCache: Bool
    public var noCache: Bool
    public var keepTemp: Bool
    public var json: Bool
    public var quiet: Bool
    public var xcodebuildArgs: [String]

    public init(
        fromDir: String? = nil,
        noYield: Bool = false,
        fastAgent: Bool? = nil,
        forceCache: Bool = false,
        noCache: Bool = false,
        keepTemp: Bool = false,
        json: Bool = false,
        quiet: Bool = false,
        xcodebuildArgs: [String] = []
    ) {
        self.fromDir = fromDir
        self.noYield = noYield
        self.fastAgent = fastAgent
        self.forceCache = forceCache
        self.noCache = noCache
        self.keepTemp = keepTemp
        self.json = json
        self.quiet = quiet
        self.xcodebuildArgs = xcodebuildArgs
    }
}

public enum CLICommand: Sendable, Equatable {
    case xcodebuild(XcodeBuildCommandOptions)
    case run(RunCommandOptions)
    case mcp
    case status(fromDir: String?, json: Bool, sizes: Bool)
    case slots(SlotsSubcommand)
    case clean(CleanCommandOptions)
    case bench(BenchCommandOptions)
    case sim(SimSubcommand)
    case guiLock(GUILockSubcommand)
    case doctor(fromDir: String?, json: Bool, checkEnv: Bool, profile: Bool)
    case commands(json: Bool)
    case plugin(PluginSubcommand)
    case version
    case help(topic: String?)
}

public enum CLIParser {
    public static let versionString = "0.7.0"

    public static func parse(_ argv: [String]) throws(XCLaneError) -> CLICommand {
        let args = Array(argv.dropFirst())
        guard let first = args.first else {
            return .help(topic: nil)
        }

        let rest = Array(args.dropFirst())
        switch first {
        case "--version", "-V", "version":
            return .version
        case "--help", "-h", "help":
            return .help(topic: rest.first)
        case "xcodebuild":
            if wantsHelpBeforePassthrough(
                rest,
                valueFlags: [
                    "--from", "--lane", "--slot", "--wait", "--sim-device", "--sim-os", "--shards",
                    "--products", "--products-to", "--stall-timeout", "--affected-base",
                ],
                boolFlags: [
                    "--no-wait", "--no-yield", "--cache", "--no-cache",
                    "--index-store", "--no-index-store", "--no-shared-sdk-caches",
                    "--fast-agent", "--no-fast-agent", "--affected", "--include-simulator-dsyms",
                    "--sim-lane", "--no-sim-lane", "--sim-slot", "--no-sim-slot", "--json", "--summary", "--quiet",
                ]
            ) {
                return .help(topic: "xcodebuild")
            }
            return .xcodebuild(try parseXcodebuild(rest))
        case "run":
            if wantsHelpBeforePassthrough(
                rest,
                valueFlags: ["--from", "--lane", "--slot", "--wait", "--stall-timeout"],
                boolFlags: ["--no-wait", "--no-yield", "--no-cache", "--json", "--quiet"]
            ) {
                return .help(topic: "run")
            }
            return .run(try parseRun(rest))
        case "mcp":
            if rest.contains("--help") || rest.contains("-h") {
                return .help(topic: "mcp")
            }
            return .mcp
        case "status":
            if rest.contains("--help") || rest.contains("-h") {
                return .help(topic: "status")
            }
            var fromDir: String?
            var json = false
            var sizes = false
            var i = 0
            while i < rest.count {
                let arg = rest[i]
                switch arg {
                case "--from": fromDir = try parseStringValue(args: rest, index: &i, flag: "--from")
                case "--json": json = true
                case "--sizes": sizes = true
                default:
                    throw XCLaneError(.usageError, "Unknown option for status: \(arg)")
                }
                i += 1
            }
            return .status(fromDir: fromDir, json: json, sizes: sizes)
        case "lanes", "slots":
            if let sub = rest.first, sub == "warm" {
                let warmRest = Array(rest.dropFirst())
                if wantsHelpBeforePassthrough(
                    warmRest,
                    valueFlags: ["--from", "--lane", "--slot", "--count", "--wait", "--stall-timeout"],
                    boolFlags: [
                        "--all", "--force", "--if-idle", "--low-priority", "--normal-priority",
                        "--background", "--cache", "--no-cache",
                        "--index-store", "--no-index-store", "--no-shared-sdk-caches", "--fast-agent", "--no-fast-agent",
                        "--no-wait", "--no-yield", "--json", "--quiet",
                    ]
                ) {
                    return .help(topic: "lanes")
                }
            } else if rest.contains("--help") || rest.contains("-h") {
                return .help(topic: "lanes")
            }
            return .slots(try parseSlots(rest))
        case "sim":
            if rest.contains("--help") || rest.contains("-h") {
                return .help(topic: "sim")
            }
            return .sim(try parseSim(rest))
        case "gui-lock":
            if rest.contains("--help") || rest.contains("-h") {
                return .help(topic: "gui-lock")
            }
            return .guiLock(try parseGUILock(rest))
        case "doctor":
            if rest.contains("--help") || rest.contains("-h") {
                return .help(topic: "doctor")
            }
            var fromDir: String?
            var json = false
            var checkEnv = false
            var profile = false
            var i = 0
            while i < rest.count {
                let arg = rest[i]
                switch arg {
                case "--from": fromDir = try parseStringValue(args: rest, index: &i, flag: "--from")
                case "--json": json = true
                case "--env": checkEnv = true
                case "--profile": profile = true
                default:
                    throw XCLaneError(.usageError, "Unknown option for doctor: \(arg)")
                }
                i += 1
            }
            return .doctor(fromDir: fromDir, json: json, checkEnv: checkEnv, profile: profile)
        case "commands":
            if rest.contains("--help") || rest.contains("-h") {
                return .help(topic: "commands")
            }
            var json = false
            for arg in rest {
                if arg == "--json" {
                    json = true
                } else {
                    throw XCLaneError(.usageError, "Unknown option for commands: \(arg)")
                }
            }
            return .commands(json: json)
        case "plugin":
            if rest.contains("--help") || rest.contains("-h") {
                return .help(topic: "plugin")
            }
            return .plugin(try parsePlugin(rest))
        case "clean":
            if rest.contains("--help") || rest.contains("-h") {
                return .help(topic: "clean")
            }
            return .clean(try parseClean(rest))
        case "bench":
            if wantsHelpBeforePassthrough(
                rest,
                valueFlags: ["--from"],
                boolFlags: [
                    "--no-yield", "--fast-agent", "--no-fast-agent",
                    "--cache", "--no-cache", "--keep-temp", "--json", "--quiet",
                ]
            ) {
                return .help(topic: "bench")
            }
            return .bench(try parseBench(rest))
        default:
            throw XCLaneError(
                .usageError,
                "Unknown command: \(first)",
                hint: "Run `xclane --help` or `xclane commands --json` to see available commands.",
                next: [NextAction(command: "xclane --help", why: "show usage")]
            )
        }
    }

    private static func parseXcodebuild(_ args: [String]) throws(XCLaneError) -> XcodeBuildCommandOptions {
        var opts = XcodeBuildCommandOptions()
        var i = 0
        while i < args.count {
            let arg = args[i]
            if arg == "--" {
                opts.xcodebuildArgs.append(contentsOf: args[(i + 1)...])
                break
            }
            switch arg {
            case "--from":
                opts.fromDir = try parseStringValue(args: args, index: &i, flag: "--from")
            case "--lane", "--slot":
                opts.slot = try parseIntValue(args: args, index: &i, flag: arg, min: 1)
            case "--wait":
                opts.waitSeconds = try parseIntValue(args: args, index: &i, flag: "--wait", min: 0)
            case "--no-wait":
                opts.waitSeconds = 0
            case "--no-yield":
                opts.noYield = true
            case "--cache":
                opts.forceCache = true
                opts.noCache = false
            case "--no-cache":
                opts.noCache = true
                opts.forceCache = false
            case "--index-store":
                opts.enableIndexStore = true
            case "--no-index-store":
                opts.enableIndexStore = false
            case "--no-shared-sdk-caches":
                opts.noSharedSDKCaches = true
            case "--fast-agent":
                opts.fastAgent = true
            case "--no-fast-agent":
                opts.fastAgent = false
            case "--affected":
                opts.affected = true
            case "--affected-base":
                opts.affected = true
                opts.affectedBase = try parseStringValue(args: args, index: &i, flag: "--affected-base")
            case "--sim-lane", "--sim-slot":
                opts.simSlot = true
            case "--no-sim-lane", "--no-sim-slot":
                opts.simSlot = false
            case "--sim-device":
                opts.simDevice = try parseStringValue(args: args, index: &i, flag: "--sim-device")
            case "--sim-os":
                opts.simOS = try parseStringValue(args: args, index: &i, flag: "--sim-os")
            case "--shards":
                opts.shards = try parseIntValue(args: args, index: &i, flag: "--shards", min: 1, max: 16)
            case "--products", "--products-to":
                opts.productsDir = try parseStringValue(args: args, index: &i, flag: arg)
            case "--include-simulator-dsyms":
                opts.includeSimulatorDSYMs = true
            case "--json":
                opts.json = true
            case "--summary":
                opts.summary = true
            case "--quiet":
                opts.quiet = true
            case "--stall-timeout":
                opts.stallTimeoutSeconds = try parseIntValue(args: args, index: &i, flag: "--stall-timeout", min: 0)
            default:
                opts.xcodebuildArgs.append(contentsOf: args[i...])
                i = args.count
                continue
            }
            i += 1
        }
        return opts
    }

    private static func parseRun(_ args: [String]) throws(XCLaneError) -> RunCommandOptions {
        var opts = RunCommandOptions()
        var i = 0
        while i < args.count {
            let arg = args[i]
            if arg == "--" {
                opts.command = Array(args[(i + 1)...])
                break
            }
            switch arg {
            case "--from":
                opts.fromDir = try parseStringValue(args: args, index: &i, flag: "--from")
            case "--lane", "--slot":
                opts.slot = try parseIntValue(args: args, index: &i, flag: arg, min: 1)
            case "--wait":
                opts.waitSeconds = try parseIntValue(args: args, index: &i, flag: "--wait", min: 0)
            case "--no-wait":
                opts.waitSeconds = 0
            case "--no-yield":
                opts.noYield = true
            case "--no-cache":
                opts.noCache = true
            case "--json":
                opts.json = true
            case "--quiet":
                opts.quiet = true
            case "--stall-timeout":
                opts.stallTimeoutSeconds = try parseIntValue(args: args, index: &i, flag: "--stall-timeout", min: 0)
            default:
                opts.command = Array(args[i...])
                i = args.count
                continue
            }
            i += 1
        }
        if opts.command.isEmpty {
            throw XCLaneError(
                .usageError,
                "`xclane run` requires a command after `--`",
                hint: "Example: xclane run -- swift test"
            )
        }
        return opts
    }

    private static func parseSlots(_ args: [String]) throws(XCLaneError) -> SlotsSubcommand {
        guard let sub = args.first else {
            return .list(fromDir: nil, json: false, sizes: false)
        }
        let rest = Array(args.dropFirst())
        switch sub {
        case "list":
            var fromDir: String?
            var json = false
            var sizes = false
            var i = 0
            while i < rest.count {
                let arg = rest[i]
                switch arg {
                case "--from": fromDir = try parseStringValue(args: rest, index: &i, flag: "--from")
                case "--json": json = true
                case "--sizes": sizes = true
                default: throw XCLaneError(.usageError, "Unknown option for `lanes list`: \(arg)")
                }
                i += 1
            }
            return .list(fromDir: fromDir, json: json, sizes: sizes)
        case "remove":
            var fromDir: String?
            var slotNumber: Int?
            var all = false
            var yes = false
            var json = false
            var i = 0
            while i < rest.count {
                let arg = rest[i]
                switch arg {
                case "--from": fromDir = try parseStringValue(args: rest, index: &i, flag: "--from")
                case "--all": all = true
                case "--yes", "-y", "--confirm": yes = true
                case "--json": json = true
                case "--lane", "--slot":
                    slotNumber = try parseIntValue(args: rest, index: &i, flag: arg, min: 1)
                default:
                    if let n = Int(arg), n >= 1, slotNumber == nil {
                        slotNumber = n
                    } else {
                        throw XCLaneError(.usageError, "Unknown option for `lanes remove`: \(arg)")
                    }
                }
                i += 1
            }
            if !all && slotNumber == nil {
                throw XCLaneError(
                    .usageError,
                    "`lanes remove` requires a lane number or `--all`",
                    hint: "Example: xclane lanes remove 1 --yes"
                )
            }
            return .remove(fromDir: fromDir, slotNumber: slotNumber, all: all, yes: yes, json: json)
        case "prune":
            var json = false
            for arg in rest {
                if arg == "--json" {
                    json = true
                } else {
                    throw XCLaneError(.usageError, "Unknown option for `lanes prune`: \(arg)")
                }
            }
            return .prune(json: json)
        case "warm":
            var opts = SlotsWarmOptions()
            var i = 0
            while i < rest.count {
                let arg = rest[i]
                if arg == "--" {
                    opts.xcodebuildArgs.append(contentsOf: rest[(i + 1)...])
                    break
                }
                switch arg {
                case "--from":
                    opts.fromDir = try parseStringValue(args: rest, index: &i, flag: "--from")
                case "--lane", "--slot":
                    opts.slot = try parseIntValue(args: rest, index: &i, flag: arg, min: 1, max: 16)
                case "--count":
                    opts.count = try parseIntValue(args: rest, index: &i, flag: "--count", min: 1, max: 16)
                case "--all":
                    opts.all = true
                case "--force":
                    opts.force = true
                case "--if-idle":
                    opts.ifIdle = true
                case "--low-priority":
                    opts.lowPriority = true
                case "--normal-priority":
                    opts.lowPriority = false
                case "--background":
                    opts.background = true
                case "--cache":
                    opts.forceCache = true
                    opts.noCache = false
                case "--no-cache":
                    opts.noCache = true
                    opts.forceCache = false
                case "--index-store":
                    opts.enableIndexStore = true
                case "--no-index-store":
                    opts.enableIndexStore = false
                case "--no-shared-sdk-caches":
                    opts.noSharedSDKCaches = true
                case "--fast-agent":
                    opts.fastAgent = true
                case "--no-fast-agent":
                    opts.fastAgent = false
                case "--wait":
                    opts.waitSeconds = try parseIntValue(args: rest, index: &i, flag: "--wait", min: 0)
                case "--no-wait":
                    opts.waitSeconds = 0
                case "--no-yield":
                    opts.noYield = true
                case "--stall-timeout":
                    opts.stallTimeoutSeconds = try parseIntValue(args: rest, index: &i, flag: "--stall-timeout", min: 0)
                case "--json":
                    opts.json = true
                case "--quiet":
                    opts.quiet = true
                default:
                    throw XCLaneError(.usageError, "Unknown option for `lanes warm`: \(arg)")
                }
                i += 1
            }
            return .warm(opts)
        default:
            throw XCLaneError(.usageError, "Unknown lanes subcommand: \(sub)", hint: "Use list, remove, prune, or warm.")
        }
    }

    private static func parseSim(_ args: [String]) throws(XCLaneError) -> SimSubcommand {
        guard let sub = args.first else {
            return .list(json: false)
        }
        let rest = Array(args.dropFirst())
        switch sub {
        case "list":
            var json = false
            for arg in rest {
                if arg == "--json" {
                    json = true
                } else {
                    throw XCLaneError(.usageError, "Unknown option for `sim list`: \(arg)")
                }
            }
            return .list(json: json)
        case "lease":
            var device: String?
            var osVersion: String?
            var waitSeconds: Int?
            var json = false
            var i = 0
            while i < rest.count {
                let arg = rest[i]
                switch arg {
                case "--device":
                    device = try parseStringValue(args: rest, index: &i, flag: "--device")
                case "--os":
                    osVersion = try parseStringValue(args: rest, index: &i, flag: "--os")
                case "--wait":
                    waitSeconds = try parseIntValue(args: rest, index: &i, flag: "--wait", min: 0)
                case "--json":
                    json = true
                default:
                    throw XCLaneError(.usageError, "Unknown option for `sim lease`: \(arg)")
                }
                i += 1
            }
            return .lease(device: device, osVersion: osVersion, waitSeconds: waitSeconds, json: json)
        case "release":
            var udid: String?
            var json = false
            var i = 0
            while i < rest.count {
                let arg = rest[i]
                switch arg {
                case "--udid":
                    udid = try parseStringValue(args: rest, index: &i, flag: "--udid")
                case "--json":
                    json = true
                default:
                    if udid == nil && !arg.hasPrefix("-") {
                        udid = arg
                    } else {
                        throw XCLaneError(.usageError, "Unknown option for `sim release`: \(arg)")
                    }
                }
                i += 1
            }
            guard let udid, !udid.isEmpty else {
                throw XCLaneError(.usageError, "`sim release` requires a simulator UDID")
            }
            return .release(udid: udid, json: json)
        case "prune":
            var idleDays: Int?
            var json = false
            var i = 0
            while i < rest.count {
                let arg = rest[i]
                switch arg {
                case "--idle-days":
                    idleDays = try parseIntValue(args: rest, index: &i, flag: "--idle-days", min: 0)
                case "--json":
                    json = true
                default:
                    throw XCLaneError(.usageError, "Unknown option for `sim prune`: \(arg)")
                }
                i += 1
            }
            return .prune(idleDays: idleDays, json: json)
        case "slim":
            var udid: String?
            var all = false
            var json = false
            var i = 0
            while i < rest.count {
                let arg = rest[i]
                switch arg {
                case "--udid":
                    udid = try parseStringValue(args: rest, index: &i, flag: "--udid")
                case "--all":
                    all = true
                case "--json":
                    json = true
                default:
                    if udid == nil && !arg.hasPrefix("-") {
                        udid = arg
                    } else {
                        throw XCLaneError(.usageError, "Unknown option for `sim slim`: \(arg)")
                    }
                }
                i += 1
            }
            if all && udid != nil {
                throw XCLaneError(
                    .usageError,
                    "Specify either a simulator UDID or `--all`, not both."
                )
            }
            if !all && (udid == nil || udid?.isEmpty == true) {
                throw XCLaneError(
                    .usageError,
                    "`sim slim` requires a simulator UDID or `--all`",
                    hint: "Example: xclane sim slim --all"
                )
            }
            return .slim(udid: udid, all: all, json: json)
        default:
            throw XCLaneError(.usageError, "Unknown sim subcommand: \(sub)", hint: "Use list, lease, release, prune, or slim.")
        }
    }

    private static func parseGUILock(_ args: [String]) throws(XCLaneError) -> GUILockSubcommand {
        guard let sub = args.first else {
            return .status(json: false)
        }
        let rest = Array(args.dropFirst())
        switch sub {
        case "acquire":
            var id: String?
            var label = "XcodeGUI"
            var ttlSeconds: Int?
            var json = false
            var i = 0
            while i < rest.count {
                let arg = rest[i]
                switch arg {
                case "--id":
                    id = try parseStringValue(args: rest, index: &i, flag: "--id")
                case "--label":
                    label = try parseStringValue(args: rest, index: &i, flag: "--label")
                case "--ttl":
                    ttlSeconds = try parseIntValue(args: rest, index: &i, flag: "--ttl", min: 1)
                case "--json":
                    json = true
                default:
                    throw XCLaneError(.usageError, "Unknown option for `gui-lock acquire`: \(arg)")
                }
                i += 1
            }
            guard let id, !id.isEmpty else {
                throw XCLaneError(.usageError, "`gui-lock acquire` requires `--id <lease-id>`")
            }
            return .acquire(id: id, label: label, ttlSeconds: ttlSeconds, json: json)
        case "release":
            var id: String?
            var json = false
            var i = 0
            while i < rest.count {
                let arg = rest[i]
                switch arg {
                case "--id":
                    id = try parseStringValue(args: rest, index: &i, flag: "--id")
                case "--json":
                    json = true
                default:
                    if id == nil && !arg.hasPrefix("-") {
                        id = arg
                    } else {
                        throw XCLaneError(.usageError, "Unknown option for `gui-lock release`: \(arg)")
                    }
                }
                i += 1
            }
            guard let id, !id.isEmpty else {
                throw XCLaneError(.usageError, "`gui-lock release` requires `--id <lease-id>`")
            }
            return .release(id: id, json: json)
        case "status":
            var json = false
            for arg in rest {
                if arg == "--json" {
                    json = true
                } else {
                    throw XCLaneError(.usageError, "Unknown option for `gui-lock status`: \(arg)")
                }
            }
            return .status(json: json)
        default:
            throw XCLaneError(.usageError, "Unknown gui-lock subcommand: \(sub)", hint: "Use acquire, release, or status.")
        }
    }

    private static func parsePlugin(_ args: [String]) throws(XCLaneError) -> PluginSubcommand {
        guard let sub = args.first else {
            throw XCLaneError(.usageError, "`plugin` requires a subcommand (install or uninstall)")
        }
        let rest = Array(args.dropFirst())
        switch sub {
        case "install":
            var sourceDir: String?
            var binaryDir: String?
            var pluginDir: String?
            var client: PluginClient = .antigravity
            var skipBinary = false
            var json = false
            var i = 0
            while i < rest.count {
                let arg = rest[i]
                switch arg {
                case "--source-dir":
                    sourceDir = try parseStringValue(args: rest, index: &i, flag: "--source-dir")
                case "--binary-dir":
                    binaryDir = try parseStringValue(args: rest, index: &i, flag: "--binary-dir")
                case "--plugin-dir":
                    pluginDir = try parseStringValue(args: rest, index: &i, flag: "--plugin-dir")
                case "--client":
                    let raw = try parseStringValue(args: rest, index: &i, flag: "--client")
                    guard let parsed = PluginClient(rawValue: raw.lowercased()) else {
                        throw XCLaneError(
                            .usageError,
                            "Unknown client '\(raw)' (expected antigravity, claude, codex, or all)"
                        )
                    }
                    client = parsed
                case "--skip-binary":
                    skipBinary = true
                case "--json":
                    json = true
                default:
                    throw XCLaneError(.usageError, "Unknown option for `plugin install`: \(arg)")
                }
                i += 1
            }
            return .install(
                sourceDir: sourceDir,
                binaryDir: binaryDir,
                pluginDir: pluginDir,
                client: client,
                skipBinary: skipBinary,
                json: json
            )
        case "uninstall":
            var binaryDir: String?
            var pluginDir: String?
            var client: PluginClient = .antigravity
            var removeBinary = false
            var json = false
            var i = 0
            while i < rest.count {
                let arg = rest[i]
                switch arg {
                case "--binary-dir":
                    binaryDir = try parseStringValue(args: rest, index: &i, flag: "--binary-dir")
                case "--plugin-dir":
                    pluginDir = try parseStringValue(args: rest, index: &i, flag: "--plugin-dir")
                case "--client":
                    let raw = try parseStringValue(args: rest, index: &i, flag: "--client")
                    guard let parsed = PluginClient(rawValue: raw.lowercased()) else {
                        throw XCLaneError(
                            .usageError,
                            "Unknown client '\(raw)' (expected antigravity, claude, codex, or all)"
                        )
                    }
                    client = parsed
                case "--remove-binary":
                    removeBinary = true
                case "--json":
                    json = true
                default:
                    throw XCLaneError(.usageError, "Unknown option for `plugin uninstall`: \(arg)")
                }
                i += 1
            }
            return .uninstall(
                binaryDir: binaryDir,
                pluginDir: pluginDir,
                client: client,
                removeBinary: removeBinary,
                json: json
            )
        default:
            throw XCLaneError(.usageError, "Unknown plugin subcommand: \(sub)", hint: "Use `xclane plugin install` or `xclane plugin uninstall`.")
        }
    }

    private static func parseClean(_ args: [String]) throws(XCLaneError) -> CleanCommandOptions {
        var opts = CleanCommandOptions()
        var i = 0
        while i < args.count {
            let arg = args[i]
            switch arg {
            case "--from":
                opts.fromDir = try parseStringValue(args: args, index: &i, flag: "--from")
            case "--repo":
                opts.repoDir = try parseStringValue(args: args, index: &i, flag: "--repo")
            case "--all":
                opts.all = true
            case "--keep-shared":
                opts.keepShared = true
            case "--yes", "-y", "--confirm":
                opts.yes = true
            case "--force":
                opts.force = true
            case "--json":
                opts.json = true
            default:
                throw XCLaneError(.usageError, "Unknown option for `clean`: \(arg)")
            }
            i += 1
        }
        return opts
    }

    private static func parseBench(_ args: [String]) throws(XCLaneError) -> BenchCommandOptions {
        var opts = BenchCommandOptions()
        var i = 0
        while i < args.count {
            let arg = args[i]
            if arg == "--" {
                opts.xcodebuildArgs.append(contentsOf: args[(i + 1)...])
                break
            }
            switch arg {
            case "--from":
                opts.fromDir = try parseStringValue(args: args, index: &i, flag: "--from")
            case "--no-yield":
                opts.noYield = true
            case "--fast-agent":
                opts.fastAgent = true
            case "--no-fast-agent":
                opts.fastAgent = false
            case "--cache":
                opts.forceCache = true
                opts.noCache = false
            case "--no-cache":
                opts.noCache = true
                opts.forceCache = false
            case "--keep-temp":
                opts.keepTemp = true
            case "--json":
                opts.json = true
            case "--quiet":
                opts.quiet = true
            default:
                opts.xcodebuildArgs.append(contentsOf: args[i...])
                i = args.count
                continue
            }
            i += 1
        }
        return opts
    }

    private static func parseIntValue(
        args: [String],
        index: inout Int,
        flag: String,
        min: Int,
        max: Int? = nil
    ) throws(XCLaneError) -> Int {
        guard index + 1 < args.count else {
            throw XCLaneError(.usageError, "\(flag) requires an integer value")
        }
        index += 1
        guard let val = Int(args[index]), val >= min, (max == nil || val <= max!) else {
            let rangeDesc = max.map { "\(min)...\($0)" } ?? ">= \(min)"
            throw XCLaneError(.usageError, "\(flag) must be an integer \(rangeDesc) (got \(args[index]))")
        }
        return val
    }

    private static func parseStringValue(
        args: [String],
        index: inout Int,
        flag: String
    ) throws(XCLaneError) -> String {
        guard index + 1 < args.count else {
            throw XCLaneError(.usageError, "\(flag) requires a value")
        }
        index += 1
        return args[index]
    }

    private static func wantsHelpBeforePassthrough(
        _ args: [String],
        valueFlags: Set<String>,
        boolFlags: Set<String>
    ) -> Bool {
        var i = 0
        while i < args.count {
            let arg = args[i]
            if arg == "--" {
                return false
            }
            if arg == "--help" || arg == "-h" {
                return true
            }
            if valueFlags.contains(arg) {
                i += 2
                continue
            }
            if boolFlags.contains(arg) {
                i += 1
                continue
            }
            return false
        }
        return false
    }

    public static func helpText(topic: String? = nil) -> String {
        switch topic {
        case "xcodebuild":
            return """
            Usage: xclane xcodebuild [options] [--] <xcodebuild args...>

            Options:
              --from <dir>            Worktree directory (defaults to current directory)
              --lane <n>              Pin to a specific lane number (alias: --slot)
              --wait <seconds>        Max wait time for permit/lane/GUI yield
              --no-wait               Fail immediately if busy
              --no-yield              Do not yield to Xcode GUI builds
              --cache                 Enable shared LLVM compilation cache (CAS) for this build
              --no-cache              Force-disable compilation cache for this build
              --index-store           Keep compiler index store enabled (overrides default-off)
              --no-index-store        Force-disable compiler index store
              --no-shared-sdk-caches  Disable shared Apple SDK module & stat caches
              --fast-agent            Skip dSYMs, debug dylib, stdlib copy & product validation
              --no-fast-agent         Disable fast-agent mode even if enabled in config
              --affected              Run only test targets impacted by git changes (via PIFCache)
              --affected-base <ref>   Compare changes against git <ref> (implies --affected)
              --sim-lane              Force leasing an isolated simulator clone (alias: --sim-slot)
              --no-sim-lane           Disable automatic simulator clone leasing (alias: --no-sim-slot)
              --sim-device <name>     Override simulator device name
              --sim-os <version>      Override simulator OS version
              --shards <n>            Build once (build-for-testing) and fan tests across N simulators
              --products-to <dir>     Clone built products and remapped dSYMs to <dir>
              --include-simulator-dsyms
                                      Include dSYM handout & cache for simulator builds
              --stall-timeout <secs>  Kill stalled build after N idle seconds (0 disables)
              --summary               Print compact build summary instead of raw xcodebuild logs
              --json                  Output structured BuildSummary JSON envelope
              --quiet                 Suppress streaming xcodebuild output
            """
        case "run":
            return """
            Usage: xclane run [options] -- <command...>

            Run an arbitrary command inside a warm synchronized lane worktree.

            Options:
              --from <dir>            Worktree directory (defaults to current directory)
              --lane <n>              Pin to a specific lane number (alias: --slot)
              --wait <seconds>        Max wait time for permit/lane/GUI yield
              --no-wait               Fail immediately if busy
              --no-yield              Do not yield to Xcode GUI builds
              --no-cache              Disable shared compilation cache
              --stall-timeout <secs>  Kill stalled command after N idle seconds (0 disables)
              --json                  Output structured JSON envelope
              --quiet                 Suppress streaming output
            """
        case "lanes", "slots":
            return """
            Usage: xclane lanes <subcommand> [options]

            Subcommands:
              list [--from <dir>] [--sizes] [--json]
              remove <n>|--all [--from <dir>] [--yes] [--json]
              prune [--json]
              warm [options] [-- <xcodebuild args...>]
                --from <dir>          Worktree directory (defaults to current directory)
                --lane <n>            Warm a specific lane number (alias: --slot)
                --count <n>           Maximum lanes to warm (default: 1)
                --all                 Warm all idle non-warm lanes
                --force               Re-warm lanes even if already warm at HEAD
                --if-idle             Skip warming if any build or Xcode GUI is active
                --low-priority        Throttle CPU/I/O with utility QoS (default)
                --normal-priority     Run warming without utility QoS throttling
                --background          Detach warming into a background process and return PID
                --cache / --no-cache  Override shared CAS compilation cache
                --index-store / --no-index-store / --no-shared-sdk-caches
                --fast-agent / --no-fast-agent
                --wait <secs> / --no-wait / --no-yield / --stall-timeout <secs>
                --json / --quiet
            """
        case "sim":
            return """
            Usage: xclane sim <subcommand> [options]

            Subcommands:
              list [--json]
              lease [--device <name>] [--os <version>] [--wait <seconds>] [--json]
              release <udid> [--json]
              prune [--idle-days <n>] [--json]
              slim [<udid> | --all] [--json]
            """
        case "doctor":
            return """
            Usage: xclane doctor [options]

            Options:
              --from <dir>            Worktree directory (defaults to current directory)
              --env                   Check sanitized environment stability against last build
              --profile               Profile latest build.db task timings and .xcbuilddata bloat
              --json                  Output structured DoctorReport JSON envelope
            """
        case "gui-lock":
            return """
            Usage: xclane gui-lock <subcommand> [options]

            Subcommands:
              status [--json]
              acquire --id <lease-id> [--label <reason>] [--ttl <seconds>] [--json]
              release --id <lease-id> [--json]
            """
        case "plugin":
            return """
            Usage: xclane plugin <subcommand> [options]

            Subcommands:
              install [options]
                --client <target>       antigravity (default), claude, codex, or all
                --source-dir <dir>      Plugin source directory
                --binary-dir <dir>      Destination for xclane binary (default: ~/.local/bin)
                --plugin-dir <dir>      Destination for Antigravity plugin files (default: ~/.gemini/config/plugins/xclane)
                --skip-binary           Install client integrations only
                --json                  Output structured JSON envelope

              uninstall [options]
                --client <target>       antigravity (default), claude, codex, or all
                --binary-dir <dir>      Location of binary when --remove-binary is set (default: ~/.local/bin)
                --plugin-dir <dir>      Antigravity plugin directory to remove (default: ~/.gemini/config/plugins/xclane)
                --remove-binary         Also remove ~/.local/bin/xclane (Homebrew installs use `brew uninstall`)
                --json                  Output structured JSON envelope
            """
        case "clean":
            return """
            Usage: xclane clean [options]

            Clear cached lanes, dSYMs, snapshots, package caches, simulators, and shared SDK caches.
            Waits/refuses when builds are active unless --force is specified.

            Options:
              --from <dir>            Worktree directory (defaults to current directory)
              --repo <dir>            Repository worktree directory to clean
              --all                   Clean all repositories, managed simulators, and shared caches
              --keep-shared           With --all, retain shared-sdk caches across repos
              --yes, -y               Confirm destructive cleanup
              --force                 Override active permit / lock checks
              --json                  Output structured CleanReport JSON envelope
            """
        case "bench":
            return """
            Usage: xclane bench [options] [--] <xcodebuild args...>

            Benchmark plain xcodebuild (temporary DerivedData) against warm xclane build & no-op rebuilds.

            Options:
              --from <dir>            Worktree directory (defaults to current directory)
              --no-yield              Do not yield to Xcode GUI builds
              --cache / --no-cache    Override shared CAS compilation cache
              --fast-agent / --no-fast-agent
              --keep-temp             Retain temporary plain DerivedData directory after benchmarking
              --json                  Output structured BenchReport JSON envelope
              --quiet                 Suppress progress messages
            """
        default:
            return """
            xclane \(versionString) — Warm build lane orchestrator, simulator pool, and MCP server for Xcode

            Usage:
              xclane xcodebuild [opts] <args...>
              xclane run [opts] -- <cmd...>
              xclane mcp
              xclane status [--json] [--sizes]
              xclane lanes list|remove|prune|warm
              xclane clean [--repo <dir> | --all] [--keep-shared] [--yes] [--force] [--json]
              xclane bench [--from <dir>] [--cache] [--fast-agent] [--json] [--] <args...>
              xclane sim list|lease|release|prune|slim
              xclane gui-lock acquire|release|status
              xclane doctor [--json] [--env] [--profile]
              xclane commands [--json]
              xclane plugin install|uninstall [--client antigravity|claude|codex|all]
              xclane --version
              xclane --help
            """
        }
    }
}
