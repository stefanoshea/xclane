import Foundation
import Testing
@testable import XCLaneCore

@Suite("TestSharding and SlotWarm")
struct TestShardingTests {
    @Test("parseEnumeratedTests parses XCTest and Swift Testing identifiers, deduplicates, and errors on failure payload")
    func parseEnumeratedTests() throws {
        let json = """
        {
          "errors": [],
          "values": [
            {
              "testPlan": "App",
              "disabledTests": [{"identifier": "AppTests/SkippedTests/testDisabled()"}],
              "enabledTests": [
                {"identifier": "AppTests/LegacyXCTests/testOne()"},
                {"identifier": "AppTests/ModernTests/swiftTestingOne()"},
                {"identifier": "AppTests/LegacyXCTests/testOne()"}
              ]
            }
          ]
        }
        """
        let tests = try TestSharder.parseEnumeratedTests(from: Data(json.utf8))
        #expect(tests == [
            "AppTests/LegacyXCTests/testOne()",
            "AppTests/ModernTests/swiftTestingOne()",
        ])

        let errJSON = """
        {
          "errors": [{"message": "Failed loading test bundle"}],
          "values": [{"testPlan": "App", "enabledTests": []}]
        }
        """
        do {
            _ = try TestSharder.parseEnumeratedTests(from: Data(errJSON.utf8))
            Issue.record("Expected enumeration error")
        } catch {
            #expect(error.code == .internalError)
            #expect(error.message.contains("Failed loading test bundle"))
        }
    }

    @Test("partition performs balanced suite-level LPT packing and falls back to test-level when suites < shards")
    func partitionSuiteAndTestLevels() {
        let multiSuite = [
            "AppTests/HeavySuite/test1()",
            "AppTests/HeavySuite/test2()",
            "AppTests/HeavySuite/test3()",
            "AppTests/MediumSuite/testA()",
            "AppTests/MediumSuite/testB()",
            "AppTests/SmallSuite/testX()",
        ]
        let suiteShards = TestSharder.partition(tests: multiSuite, shardCount: 2)
        #expect(suiteShards.count == 2)
        #expect(suiteShards[0].tests.count == 3)
        #expect(suiteShards[1].tests.count == 3)
        #expect(Set(suiteShards[0].suites).isDisjoint(with: Set(suiteShards[1].suites)))

        // Single suite split across 3 shards falls back to test-level round-robin
        let singleSuite = [
            "AppTests/OnlySuite/test1()",
            "AppTests/OnlySuite/test2()",
            "AppTests/OnlySuite/test3()",
            "AppTests/OnlySuite/test4()",
            "AppTests/OnlySuite/test5()",
        ]
        let testShards = TestSharder.partition(tests: singleSuite, shardCount: 3)
        #expect(testShards.count == 3)
        #expect(testShards.map(\.tests.count) == [2, 2, 1])

        // Requesting more shards than tests caps to tests.count
        let capped = TestSharder.partition(tests: Array(singleSuite.prefix(2)), shardCount: 5)
        #expect(capped.count == 2)
        #expect(TestSharder.partition(tests: [], shardCount: 3).isEmpty)
    }

    @Test("buildForTestingArgs, enumerationArgs, and shardWorkerArgs transform flags accurately")
    func argsTransformations() {
        let rewritten = [
            "-workspace", "/slot/src/App.xcworkspace",
            "-scheme", "App",
            "-derivedDataPath", "/slot/dd",
            "-resultBundlePath", "/tmp/out.xcresult",
            "-only-testing:AppTests/SuiteA",
            "-parallel-testing-worker-count", "4",
            "-retry-tests-on-failure",
            "test",
        ]
        let buildArgs = TestSharder.buildForTestingArgs(from: rewritten)
        #expect(buildArgs.contains("build-for-testing"))
        #expect(!buildArgs.contains("test"))
        #expect(!buildArgs.contains("-resultBundlePath"))
        #expect(!buildArgs.contains("/tmp/out.xcresult"))
        #expect(!buildArgs.contains("-only-testing:AppTests/SuiteA"))
        #expect(!buildArgs.contains("-parallel-testing-worker-count"))
        #expect(!buildArgs.contains("-retry-tests-on-failure"))

        let enumArgs = TestSharder.enumerationArgs(
            xctestrunPath: "/slot/dd/Build/Products/App.xctestrun",
            destinationPlatform: "iOS Simulator",
            simulatorUDID: "SIM-1",
            outputPath: "/tmp/enum.json",
            originalArgs: rewritten
        )
        #expect(enumArgs.contains("-enumerate-tests"))
        #expect(enumArgs.contains("-only-testing:AppTests/SuiteA"))
        #expect(enumArgs.last == "test-without-building")

        let workerArgs = TestSharder.shardWorkerArgs(
            xctestrunPath: "/slot/dd/Build/Products/App.xctestrun",
            destinationPlatform: "iOS Simulator",
            simulatorUDID: "SIM-2",
            responseFilePath: "/tmp/shard-2.txt",
            shardIndex: 2,
            originalArgs: rewritten
        )
        #expect(workerArgs.contains("-only-testing:@/tmp/shard-2.txt"))
        #expect(workerArgs.contains("-parallel-testing-enabled"))
        #expect(workerArgs.contains("NO"))
        #expect(workerArgs.contains("/tmp/out-shard2.xcresult"))
        #expect(workerArgs.last == "test-without-building")
    }

    @Test("locateXCTestRun prefers scheme-matching and recent .xctestrun files")
    func locateXCTestRun() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("xclane-xctestrun-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let products = tmp.appendingPathComponent("Build/Products")
        try FileManager.default.createDirectory(at: products, withIntermediateDirectories: true)
        let other = products.appendingPathComponent("OtherScheme_iphonesimulator.xctestrun")
        let target = products.appendingPathComponent("WorkApp_WorkSmoke_iphonesimulator.xctestrun")
        try Data("other".utf8).write(to: other)
        try Data("target".utf8).write(to: target)

        let found = TestSharder.locateXCTestRun(
            in: tmp.path,
            scheme: "WorkApp",
            testPlan: "WorkSmoke",
            modifiedAfter: Date().addingTimeInterval(-60)
        )
        let foundPath = URL(fileURLWithPath: try #require(found)).resolvingSymlinksInPath().path
        #expect(foundPath == target.resolvingSymlinksInPath().path)
    }

    @Test("aggregate combines shard test counts, failures, and exit codes cleanly")
    func aggregateShardSummaries() {
        let base = BuildSummary(
            ok: true,
            exitCode: 0,
            slot: 1,
            durationSeconds: 4.0,
            syncedFiles: 2,
            compiledSwiftFiles: 10
        )
        let failure = TestFailure(testName: "SuiteB/testFail", file: "B.swift", line: 12, message: "boom")
        let s1 = TestShardSummary(
            shard: 1,
            simulator: "SIM-1",
            simulatorName: "xclane-1",
            testCount: 3,
            passed: 3,
            failed: 0,
            skipped: 0,
            exitCode: 0,
            durationSeconds: 2.1
        )
        let s2 = TestShardSummary(
            shard: 2,
            simulator: "SIM-2",
            simulatorName: "xclane-2",
            testCount: 2,
            passed: 1,
            failed: 1,
            skipped: 0,
            exitCode: 65,
            durationSeconds: 2.4,
            failures: [failure]
        )

        let agg = TestSharder.aggregate(buildSummary: base, shardSummaries: [s2, s1], totalDuration: 6.5)
        #expect(!agg.ok)
        #expect(agg.exitCode == 65)
        #expect(agg.tests?.passed == 4)
        #expect(agg.tests?.failed == 1)
        #expect(agg.tests?.failures == [failure])
        #expect(agg.shards?.map(\.shard) == [1, 2])
    }

    @Test("XcodeBuildArgs.canonicalWarmArgs normalizes paths, strips transient flags, and rewrites test to build-for-testing")
    func canonicalWarmArgsNormalization() {
        let wt = "/tmp/wt"
        let cwd = "/tmp/wt/Sub"
        let raw = [
            "-workspace", "../App.xcworkspace",
            "-scheme", "App",
            "-destination", "platform=iOS Simulator,id=1234-5678",
            "-only-testing:AppTests/One",
            "-resultBundlePath", "/tmp/out.xcresult",
            "COMPILATION_CACHE_ENABLE_CACHING=YES",
            "SWIFT_OTHER_PREFIX_MAPPINGS=$(inherited) /tmp/slot=/^slot",
            "test",
        ]
        let canonical = XcodeBuildArgs.canonicalWarmArgs(from: raw, cwd: cwd, worktree: wt)
        #expect(canonical == [
            "-workspace", "App.xcworkspace",
            "-scheme", "App",
            "-destination", "generic/platform=iOS Simulator",
            "build-for-testing",
        ])

        #expect(XcodeBuildArgs.canonicalWarmArgs(from: ["-version"], cwd: cwd, worktree: wt) == nil)
        #expect(XcodeBuildArgs.canonicalWarmArgs(from: ["-scheme", "App", "clean"], cwd: cwd, worktree: wt) == nil)
    }

    @Test("SlotCoordinator.selectSlotsToWarm prioritizes cold slots, skips busy/already_warm, and respects count/all/force")
    func selectSlotsToWarmOrdering() {
        let flavor = BuildFlavor(scheme: "App", configuration: "Debug", destinationFamily: "iOS Simulator", actionClass: "build", keySettingsHash: "")
        let candidates = [
            WarmSlotCandidate(slotNumber: 1, state: SlotState(head: "HEAD1", usedAtEpochMs: 5000, buildFlavor: flavor), busy: false),
            WarmSlotCandidate(slotNumber: 2, state: SlotState(head: "OLD", usedAtEpochMs: 1000, buildFlavor: flavor), busy: false),
            WarmSlotCandidate(slotNumber: 3, state: SlotState(), busy: false),
            WarmSlotCandidate(slotNumber: 4, state: SlotState(), busy: true),
        ]

        let defaultPick = SlotCoordinator.selectSlotsToWarm(
            candidates: candidates,
            targetSlot: nil,
            count: nil,
            all: false,
            force: false,
            currentHead: "HEAD1",
            targetFlavor: flavor
        )
        #expect(defaultPick.toWarm == [3]) // Cold idle slot first
        #expect(defaultPick.skipped.map(\.status).sorted() == ["already_warm", "skipped_busy"])

        let twoPick = SlotCoordinator.selectSlotsToWarm(
            candidates: candidates,
            targetSlot: nil,
            count: 2,
            all: false,
            force: false,
            currentHead: "HEAD1",
            targetFlavor: flavor
        )
        #expect(twoPick.toWarm == [3, 2]) // Cold first, then stale warm

        let forcedSlot1 = SlotCoordinator.selectSlotsToWarm(
            candidates: candidates,
            targetSlot: 1,
            count: nil,
            all: false,
            force: true,
            currentHead: "HEAD1",
            targetFlavor: flavor
        )
        #expect(forcedSlot1.toWarm == [1])
    }
}
