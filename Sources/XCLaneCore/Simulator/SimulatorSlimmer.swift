import Foundation

public struct SimulatorSlimResult: Codable, Sendable, Equatable {
    public let udid: String
    public let name: String
    public let disabledCount: Int
    public let disabledServices: [String]
    public let failedCount: Int

    public init(
        udid: String,
        name: String,
        disabledCount: Int,
        disabledServices: [String],
        failedCount: Int
    ) {
        self.udid = udid
        self.name = name
        self.disabledCount = disabledCount
        self.disabledServices = disabledServices
        self.failedCount = failedCount
    }
}

public enum SimulatorSlimmer {
    /// Background simulator daemons verified safe to disable in CoreSimulator clones without impacting XCTest or Swift Testing.
    public static let safeDisablePatterns: [String] = [
        "posterboard",
        "siri",
        "assistant",
        "corespotlight",
        "spotlight",
        "searchparty",
        "parsec",
        "photoanalysis",
        "mediaanalysis",
        "cloudphoto",
        "cloudd",
        "icloud",
        "bird",
        "triald",
        "biome",
        "duetexpertd",
        "coreduetd",
        "suggestd",
        "knowledge-agent",
        "contextstored",
        "chronocore",
        "chrono",
        "widgetkit",
        "proactive",
        "tipsd",
        "news",
        "weather",
        "stocks",
        "health",
        "fitness",
        "passd",
        "akd",
        "appleaccount",
        "amsaccount",
        "itunesstored",
        "appstored",
        "homed",
        "findmy",
        "fmfd",
        "routined",
        "calaccessd",
        "remindd",
        "contacts",
        "usagetracking",
        "screentime",
        "analyticsd",
        "osanalytics",
        "gamecenter",
        "transparencyd",
        "replayd",
        "imagent",
        "rapportd",
        "sharingd",
        "nearbyd",
        "callservicesd",
        "voicemail",
        "mobilemail",
        "syncdefaultsd",
        "chronod",
    ]

    /// Critical simulator services that must never be disabled.
    /// Note: `gamed` (`com.apple.gamed`) is explicitly protected because disabling it causes a ~10s XPC stall during test host launch.
    public static let neverDisableSubstrings: [String] = [
        "gamed",
        "springboard",
        "backboard",
        "uikit",
        "testmanager",
        "xctest",
        "installd",
        "containermanager",
        "securityd",
        "trustd",
        "mdnsresponder",
        "configd",
        "notifyd",
        "syslog",
        "launchd",
        "runningboard",
        "frontboard",
        "mobileactivation",
        "coreservices",
        "lsd",
        "cfprefsd",
        "usereventagent",
        "simulatorbridge",
        "assetsd",
        "mediaserverd",
    ]

    public static func selectServicesToDisable(from services: [String]) -> [String] {
        var selected = Set<String>()
        for label in services {
            let low = label.lowercased()
            guard low.hasPrefix("com.apple.") else { continue }
            if neverDisableSubstrings.contains(where: { low.contains($0) }) {
                continue
            }
            if safeDisablePatterns.contains(where: { low.contains($0) }) {
                selected.insert(label)
            }
        }
        return selected.sorted()
    }

    public static func slim(
        udid: String,
        name: String,
        simctl: any SimctlRunning
    ) throws(XCLaneError) -> SimulatorSlimResult {
        try simctl.boot(udid: udid)
        var shutdownDone = false
        defer {
            if !shutdownDone {
                try? simctl.shutdown(udid: udid)
            }
        }

        try simctl.bootStatus(udid: udid)
        let services = try simctl.listServices(udid: udid)
        let targets = selectServicesToDisable(from: services)

        var disabled: [String] = []
        var failedCount = 0
        for svc in targets {
            do {
                try simctl.disableService(udid: udid, service: svc)
                disabled.append(svc)
            } catch {
                failedCount += 1
            }
        }

        shutdownDone = true
        try simctl.shutdown(udid: udid)
        return SimulatorSlimResult(
            udid: udid,
            name: name,
            disabledCount: disabled.count,
            disabledServices: disabled,
            failedCount: failedCount
        )
    }
}
