import Foundation
import Testing
@testable import XCLaneCore

@Suite("Config and Layout")
struct ConfigAndLayoutTests {
    private func makeTempDir(_ label: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("xclane-cfg-\(label)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("XCLaneLayout resolves XCLANE_CONFIG, XDG_CONFIG_HOME, XCLANE_HOME, and repo hashes")
    func layoutResolution() {
        let home = "/Users/tester"
        #expect(
            XCLaneLayout.configPath(env: ["XCLANE_CONFIG": "~/custom/xclane.json"], home: home)
                == "/Users/tester/custom/xclane.json"
        )
        #expect(
            XCLaneLayout.configPath(env: ["XDG_CONFIG_HOME": "~/xdg"], home: home)
                == "/Users/tester/xdg/xclane/config.json"
        )
        #expect(
            XCLaneLayout.slotsRoot(env: ["XCLANE_HOME": "~/override-home"], home: home, configured: "~/ignored")
                == "/Users/tester/override-home"
        )
        #expect(
            XCLaneLayout.slotsRoot(env: [:], home: home, configured: "~/cfg-home")
                == "/Users/tester/cfg-home"
        )
        #expect(
            XCLaneLayout.slotsRoot(env: [:], home: home, configured: nil)
                == "/Users/tester/Library/Developer/xclane"
        )

        let dir1 = XCLaneLayout.repoDir(root: "/slots-root", main: "/repos/MyApp")
        let dir2 = XCLaneLayout.repoDir(root: "/slots-root", main: "/repos/MyApp")
        let dir3 = XCLaneLayout.repoDir(root: "/slots-root", main: "/repos/Other")
        #expect(dir1 == dir2)
        #expect(dir1 != dir3)
        #expect(dir1.hasPrefix("/slots-root/MyApp-"))
    }

    @Test("UserConfig validates ranges and rejects invalid JSON")
    func userConfigValidation() throws {
        let dir = try makeTempDir("user-cfg")
        defer { try? FileManager.default.removeItem(at: dir) }

        let missingPath = dir.appendingPathComponent("missing.json").path
        let defaults = try UserConfig.load(from: missingPath)
        #expect(defaults == UserConfig())
        #expect(defaults.enableCompilationCache == false)
        #expect(defaults.compilationCacheLimitMB == 10_240)
        #expect(defaults.warmSlotWaitSeconds == 60)
        #expect(defaults.slotIdleDays == 30)

        let invalidJSON = dir.appendingPathComponent("bad.json").path
        try Data("{not json".utf8).write(to: URL(fileURLWithPath: invalidJSON))
        do {
            _ = try UserConfig.load(from: invalidJSON)
            Issue.record("Expected stateInvalid for corrupt JSON")
        } catch {
            #expect(error.code == .stateInvalid)
        }

        let invalidConfigs: [UserConfig] = [
            UserConfig(slots: 0),
            UserConfig(slots: 17),
            UserConfig(maxConcurrent: 0),
            UserConfig(waitSeconds: -1),
            UserConfig(warmSlotWaitSeconds: -1),
            UserConfig(stallTimeoutSeconds: -1),
            UserConfig(guiLeaseTimeoutSeconds: 0),
            UserConfig(compilationCacheLimitMB: -1),
            UserConfig(slotIdleDays: -1),
            UserConfig(root: ""),
            UserConfig(simPool: SimPoolConfig(maxClones: 0)),
            UserConfig(simPool: SimPoolConfig(idleDays: -1)),
        ]
        for cfg in invalidConfigs {
            do {
                try cfg.validate(path: "/tmp/config.json")
                Issue.record("Expected validation error for \(cfg)")
            } catch {
                #expect(error.code == .stateInvalid)
            }
        }
    }

    @Test("ProjectConfig loads .xclane.json and enforces non-empty prepare fields")
    func projectConfigLoading() throws {
        let dir = try makeTempDir("proj-cfg")
        defer { try? FileManager.default.removeItem(at: dir) }

        // Missing file -> defaults
        #expect(try ProjectConfig.load(repoRoot: dir.path) == ProjectConfig())

        let cfgURL = dir.appendingPathComponent(ProjectConfig.fileName)
        let validJSON = """
        {
          "sync": { "includeIgnored": ["*.xcconfig", "Secrets.json"] },
          "sim": { "deviceName": "iPhone 18 Pro", "osVersion": "27.2" },
          "prepare": [
            { "name": "codegen", "run": ["/bin/echo", "hi"], "inputs": ["Package.swift"], "outputs": ["Gen.swift"] }
          ]
        }
        """
        try Data(validJSON.utf8).write(to: cfgURL)
        let loaded = try ProjectConfig.load(repoRoot: dir.path)
        #expect(loaded.sync.includeIgnored == ["*.xcconfig", "Secrets.json"])
        #expect(loaded.sim == ProjectSimConfig(deviceName: "iPhone 18 Pro", osVersion: "27.2"))
        #expect(loaded.prepare.count == 1)

        let badPrepare = """
        { "prepare": [ { "name": "", "run": ["/usr/bin/true"], "inputs": ["a"] } ] }
        """
        try Data(badPrepare.utf8).write(to: cfgURL)
        do {
            _ = try ProjectConfig.load(repoRoot: dir.path)
            Issue.record("Expected stateInvalid for empty prepare step name")
        } catch {
            #expect(error.code == .stateInvalid)
        }
    }
}
