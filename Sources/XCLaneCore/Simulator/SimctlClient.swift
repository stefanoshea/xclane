import Foundation

public struct SimctlDevice: Codable, Sendable, Equatable {
    public let udid: String
    public let name: String
    public let state: String
    public let isAvailable: Bool
    public let runtimeIdentifier: String
    public let deviceTypeIdentifier: String?

    public init(
        udid: String,
        name: String,
        state: String,
        isAvailable: Bool,
        runtimeIdentifier: String,
        deviceTypeIdentifier: String? = nil
    ) {
        self.udid = udid
        self.name = name
        self.state = state
        self.isAvailable = isAvailable
        self.runtimeIdentifier = runtimeIdentifier
        self.deviceTypeIdentifier = deviceTypeIdentifier
    }
}

public struct SimctlRuntime: Codable, Sendable, Equatable {
    public let identifier: String
    public let name: String
    public let version: String
    public let platform: String?
    public let isAvailable: Bool

    public init(
        identifier: String,
        name: String,
        version: String,
        platform: String? = nil,
        isAvailable: Bool
    ) {
        self.identifier = identifier
        self.name = name
        self.version = version
        self.platform = platform
        self.isAvailable = isAvailable
    }
}

public protocol SimctlRunning: Sendable {
    func listDevices() throws(XCLaneError) -> [SimctlDevice]
    func listRuntimes() throws(XCLaneError) -> [SimctlRuntime]
    func clone(udid: String, newName: String) throws(XCLaneError) -> String
    func create(name: String, deviceTypeIdentifier: String, runtimeIdentifier: String) throws(XCLaneError) -> String
    func boot(udid: String) throws(XCLaneError)
    func bootStatus(udid: String) throws(XCLaneError)
    func listServices(udid: String) throws(XCLaneError) -> [String]
    func disableService(udid: String, service: String) throws(XCLaneError)
    func shutdown(udid: String) throws(XCLaneError)
    func delete(udid: String) throws(XCLaneError)
}

public extension SimctlRunning {
    func bootStatus(udid: String) throws(XCLaneError) {}
    func listServices(udid: String) throws(XCLaneError) -> [String] { [] }
    func disableService(udid: String, service: String) throws(XCLaneError) {}
}

public struct LiveSimctlClient: SimctlRunning, Sendable {
    public let xcrunPath: String

    public init(xcrunPath: String = "/usr/bin/xcrun") {
        self.xcrunPath = xcrunPath
    }

    public func listDevices() throws(XCLaneError) -> [SimctlDevice] {
        let output = try runSimctl(["list", "devices", "available", "-j"])

        struct RawDevice: Decodable {
            let udid: String
            let name: String
            let state: String
            let isAvailable: Bool?
            let deviceTypeIdentifier: String?
        }
        struct Response: Decodable {
            let devices: [String: [RawDevice]]
        }

        let decoded: Response
        do {
            decoded = try JSONDecoder().decode(Response.self, from: Data(output.stdout.utf8))
        } catch {
            throw XCLaneError(
                .simulatorUnavailable,
                "Failed to parse simctl devices JSON: \(error.localizedDescription)"
            )
        }

        var devices: [SimctlDevice] = []
        for (runtimeId, list) in decoded.devices.sorted(by: { $0.key < $1.key }) {
            for item in list {
                devices.append(
                    SimctlDevice(
                        udid: item.udid,
                        name: item.name,
                        state: item.state,
                        isAvailable: item.isAvailable ?? true,
                        runtimeIdentifier: runtimeId,
                        deviceTypeIdentifier: item.deviceTypeIdentifier
                    )
                )
            }
        }
        return devices
    }

    public func listRuntimes() throws(XCLaneError) -> [SimctlRuntime] {
        let output = try runSimctl(["list", "runtimes", "available", "-j"])

        struct RawRuntime: Decodable {
            let identifier: String
            let name: String
            let version: String
            let platform: String?
            let isAvailable: Bool?
        }
        struct Response: Decodable {
            let runtimes: [RawRuntime]
        }

        let decoded: Response
        do {
            decoded = try JSONDecoder().decode(Response.self, from: Data(output.stdout.utf8))
        } catch {
            throw XCLaneError(
                .simulatorUnavailable,
                "Failed to parse simctl runtimes JSON: \(error.localizedDescription)"
            )
        }

        return decoded.runtimes.map {
            SimctlRuntime(
                identifier: $0.identifier,
                name: $0.name,
                version: $0.version,
                platform: $0.platform,
                isAvailable: $0.isAvailable ?? true
            )
        }
    }

    public func clone(udid: String, newName: String) throws(XCLaneError) -> String {
        let output = try runSimctl(["clone", udid, newName])
        let newUDID = output.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !newUDID.isEmpty else {
            throw XCLaneError(
                .simulatorUnavailable,
                "simctl clone returned empty UDID for \(udid) -> \(newName)"
            )
        }
        return newUDID
    }

    public func create(
        name: String,
        deviceTypeIdentifier: String,
        runtimeIdentifier: String
    ) throws(XCLaneError) -> String {
        let output = try runSimctl(["create", name, deviceTypeIdentifier, runtimeIdentifier])
        let newUDID = output.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !newUDID.isEmpty else {
            throw XCLaneError(
                .simulatorUnavailable,
                "simctl create returned empty UDID for \(name)"
            )
        }
        return newUDID
    }

    public func boot(udid: String) throws(XCLaneError) {
        let output = try ProcessRunner.runSync(
            executable: xcrunPath,
            arguments: ["simctl", "boot", udid]
        )
        if output.exitCode == 0 {
            return
        }
        // Already booted is not an error
        if output.stderr.localizedCaseInsensitiveContains("current state: Booted") {
            return
        }
        throw XCLaneError(
            .simulatorUnavailable,
            "simctl boot \(udid) failed: \(output.stderr.trimmingCharacters(in: .whitespacesAndNewlines))",
            details: ["udid": udid]
        )
    }

    public func bootStatus(udid: String) throws(XCLaneError) {
        _ = try runSimctl(["bootstatus", udid, "-b"])
    }

    public func listServices(udid: String) throws(XCLaneError) -> [String] {
        let output = try runSimctl(["spawn", udid, "launchctl", "list"])
        var labels: [String] = []
        let lines = output.stdout.split(whereSeparator: \.isNewline)
        for line in lines.dropFirst() {
            let cols = line.split(separator: "\t", omittingEmptySubsequences: false)
            if cols.count >= 3 {
                let label = cols[2].trimmingCharacters(in: .whitespaces)
                if !label.isEmpty {
                    labels.append(label)
                }
            }
        }
        return labels
    }

    public func disableService(udid: String, service: String) throws(XCLaneError) {
        _ = try runSimctl(["spawn", udid, "launchctl", "disable", "system/\(service)"])
    }

    public func shutdown(udid: String) throws(XCLaneError) {
        let output = try ProcessRunner.runSync(
            executable: xcrunPath,
            arguments: ["simctl", "shutdown", udid]
        )
        if output.exitCode == 0 {
            return
        }
        // Already shut down is not an error
        if output.stderr.localizedCaseInsensitiveContains("current state: Shutdown") {
            return
        }
        throw XCLaneError(
            .simulatorUnavailable,
            "simctl shutdown \(udid) failed: \(output.stderr.trimmingCharacters(in: .whitespacesAndNewlines))",
            details: ["udid": udid]
        )
    }

    public func delete(udid: String) throws(XCLaneError) {
        _ = try runSimctl(["delete", udid])
    }

    private func runSimctl(_ args: [String]) throws(XCLaneError) -> ProcessOutput {
        let output = try ProcessRunner.runSync(
            executable: xcrunPath,
            arguments: ["simctl"] + args
        )
        guard output.exitCode == 0 else {
            let stderr = output.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw XCLaneError(
                .simulatorUnavailable,
                "xcrun simctl \(args.first ?? "") failed (exit \(output.exitCode)): \(stderr)"
            )
        }
        return output
    }
}
