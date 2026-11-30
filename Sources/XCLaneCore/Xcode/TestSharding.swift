import Foundation

public struct TestShardPlan: Sendable, Equatable {
    public let shardIndex: Int
    public let tests: [String]
    public let suites: [String]

    public init(shardIndex: Int, tests: [String], suites: [String]) {
        self.shardIndex = shardIndex
        self.tests = tests
        self.suites = suites
    }
}

public struct TestShardSummary: Codable, Sendable, Equatable {
    public let shard: Int
    public let simulator: String
    public let simulatorName: String?
    public let testCount: Int
    public let passed: Int
    public let failed: Int
    public let skipped: Int
    public let exitCode: Int32
    public let durationSeconds: Double
    public let logPath: String?
    public let failures: [TestFailure]

    public init(
        shard: Int,
        simulator: String,
        simulatorName: String? = nil,
        testCount: Int,
        passed: Int,
        failed: Int,
        skipped: Int,
        exitCode: Int32,
        durationSeconds: Double,
        logPath: String? = nil,
        failures: [TestFailure] = []
    ) {
        self.shard = shard
        self.simulator = simulator
        self.simulatorName = simulatorName
        self.testCount = testCount
        self.passed = passed
        self.failed = failed
        self.skipped = skipped
        self.exitCode = exitCode
        self.durationSeconds = durationSeconds
        self.logPath = logPath
        self.failures = failures
    }
}

public enum TestSharder {
    private struct EnumerationPayload: Decodable {
        struct Entry: Decodable {
            let identifier: String?
        }

        struct Group: Decodable {
            let testPlan: String?
            let enabledTests: [Entry]?
            let disabledTests: [Entry]?
        }

        struct EnumError: Decodable {
            let description: String?
            let message: String?
        }

        let errors: [EnumError]?
        let values: [Group]?
    }

    private static let valueFlagsToStripForBuild: Set<String> = [
        "-only-testing",
        "-skip-testing",
        "-resultBundlePath",
        "-resultStreamPath",
        "-parallel-testing-worker-count",
        "-maximum-parallel-testing-workers",
        "-maximum-concurrent-test-simulator-destinations",
        "-test-iterations",
        "-parallel-testing-enabled",
    ]

    private static let singleFlagsToStripForBuild: Set<String> = [
        "-retry-tests-on-failure",
        "-run-tests-until-failure",
    ]

    private static let enumerationForwardedValueFlags: Set<String> = [
        "-only-testing",
        "-skip-testing",
        "-only-test-configuration",
        "-skip-test-configuration",
    ]

    private static let workerForwardedValueFlags: Set<String> = [
        "-only-test-configuration",
        "-skip-test-configuration",
        "-test-iterations",
        "-test-timeouts-enabled",
        "-default-test-execution-time-allowance",
        "-maximum-test-execution-time-allowance",
    ]

    public static func parseEnumeratedTests(from data: Data) throws(XCLaneError) -> [String] {
        let decoded: EnumerationPayload
        do {
            decoded = try JSONDecoder().decode(EnumerationPayload.self, from: data)
        } catch {
            throw XCLaneError(
                .internalError,
                "Failed to decode xcodebuild test enumeration JSON: \(error.localizedDescription)"
            )
        }

        var result: [String] = []
        var seen = Set<String>()
        for group in decoded.values ?? [] {
            for entry in group.enabledTests ?? [] {
                guard let id = entry.identifier?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !id.isEmpty
                else { continue }
                if seen.insert(id).inserted {
                    result.append(id)
                }
            }
        }

        if result.isEmpty, let errors = decoded.errors, !errors.isEmpty {
            let detail = errors.compactMap { $0.message ?? $0.description }.joined(separator: "; ")
            throw XCLaneError(
                .internalError,
                "xcodebuild test enumeration reported error(s): \(detail.isEmpty ? "unknown error" : detail)"
            )
        }

        return result
    }

    public static func suiteKey(for identifier: String) -> String {
        let parts = identifier.split(separator: "/", omittingEmptySubsequences: false)
        if parts.count >= 3 {
            return "\(parts[0])/\(parts[1])"
        }
        return identifier
    }

    public static func partition(
        tests: [String],
        shardCount: Int,
        suiteDurations: [String: Double] = [:]
    ) -> [TestShardPlan] {
        guard !tests.isEmpty else { return [] }
        let k = max(1, min(shardCount, tests.count))

        var suiteMap: [String: [String]] = [:]
        for id in tests {
            suiteMap[suiteKey(for: id), default: []].append(id)
        }

        func weightForSuite(_ key: String, testCount: Int) -> Double {
            if let exact = suiteDurations[key], exact > 0 {
                return max(exact, 0.05)
            }
            if let slash = key.firstIndex(of: "/") {
                let shortName = String(key[key.index(after: slash)...])
                if let byShort = suiteDurations[shortName], byShort > 0 {
                    return max(byShort, 0.05)
                }
            }
            return Double(testCount)
        }

        var buckets: [[String]] = Array(repeating: [], count: k)
        var bucketWeights: [Double] = Array(repeating: 0, count: k)

        if suiteMap.count >= k {
            let sortedSuites = suiteMap.sorted { lhs, rhs in
                let lw = weightForSuite(lhs.key, testCount: lhs.value.count)
                let rw = weightForSuite(rhs.key, testCount: rhs.value.count)
                if lw != rw {
                    return lw > rw
                }
                if lhs.value.count != rhs.value.count {
                    return lhs.value.count > rhs.value.count
                }
                return lhs.key < rhs.key
            }

            for (key, suiteTests) in sortedSuites {
                var bestIdx = 0
                for idx in 1..<k {
                    if bucketWeights[idx] < bucketWeights[bestIdx]
                        || (bucketWeights[idx] == bucketWeights[bestIdx] && buckets[idx].count < buckets[bestIdx].count)
                    {
                        bestIdx = idx
                    }
                }
                buckets[bestIdx].append(contentsOf: suiteTests)
                bucketWeights[bestIdx] += weightForSuite(key, testCount: suiteTests.count)
            }
        } else {
            let sortedTests = tests.sorted()
            for (idx, id) in sortedTests.enumerated() {
                buckets[idx % k].append(id)
            }
        }

        var plans: [TestShardPlan] = []
        var nextIndex = 1
        for bucket in buckets where !bucket.isEmpty {
            let suites = Array(Set(bucket.map { suiteKey(for: $0) })).sorted()
            plans.append(TestShardPlan(shardIndex: nextIndex, tests: bucket, suites: suites))
            nextIndex += 1
        }
        return plans
    }

    public static func buildForTestingArgs(from rewrittenArgs: [String]) -> [String] {
        var result: [String] = []
        result.reserveCapacity(rewrittenArgs.count + 1)

        var insertedAction = false
        var i = 0
        while i < rewrittenArgs.count {
            let arg = rewrittenArgs[i]

            if arg.hasPrefix("-only-testing:") || arg.hasPrefix("-skip-testing:") {
                i += 1
                continue
            }
            if singleFlagsToStripForBuild.contains(arg) {
                i += 1
                continue
            }
            if valueFlagsToStripForBuild.contains(arg) {
                i += (i + 1 < rewrittenArgs.count) ? 2 : 1
                continue
            }
            if arg == "test" || arg == "test-without-building" {
                if !insertedAction {
                    result.append("build-for-testing")
                    insertedAction = true
                }
                i += 1
                continue
            }
            if arg == "build-for-testing" {
                insertedAction = true
            }

            result.append(arg)
            i += 1
        }

        if !insertedAction {
            result.append("build-for-testing")
        }
        return result
    }

    public static func enumerationArgs(
        xctestrunPath: String,
        destinationPlatform: String,
        simulatorUDID: String,
        outputPath: String,
        originalArgs: [String]
    ) -> [String] {
        var result = [
            "-xctestrun", xctestrunPath,
            "-destination", "platform=\(destinationPlatform),id=\(simulatorUDID)",
            "-enumerate-tests",
            "-test-enumeration-style", "flat",
            "-test-enumeration-format", "json",
            "-test-enumeration-output-path", outputPath,
        ]

        var i = 0
        while i < originalArgs.count {
            let arg = originalArgs[i]
            if arg.hasPrefix("-only-testing:") || arg.hasPrefix("-skip-testing:") {
                result.append(arg)
                i += 1
                continue
            }
            if enumerationForwardedValueFlags.contains(arg), i + 1 < originalArgs.count {
                result.append(arg)
                result.append(originalArgs[i + 1])
                i += 2
                continue
            }
            i += 1
        }

        result.append("test-without-building")
        return result
    }

    public static func shardWorkerArgs(
        xctestrunPath: String,
        destinationPlatform: String,
        simulatorUDID: String,
        responseFilePath: String,
        shardIndex: Int,
        originalArgs: [String]
    ) -> [String] {
        var result = [
            "-xctestrun", xctestrunPath,
            "-destination", "platform=\(destinationPlatform),id=\(simulatorUDID)",
            "-parallel-testing-enabled", "NO",
            "-only-testing:@\(responseFilePath)",
        ]

        var i = 0
        while i < originalArgs.count {
            let arg = originalArgs[i]
            if arg == "-resultBundlePath", i + 1 < originalArgs.count {
                result.append("-resultBundlePath")
                result.append(shardResultBundlePath(basePath: originalArgs[i + 1], shardIndex: shardIndex))
                i += 2
                continue
            }
            if workerForwardedValueFlags.contains(arg), i + 1 < originalArgs.count {
                result.append(arg)
                result.append(originalArgs[i + 1])
                i += 2
                continue
            }
            i += 1
        }

        result.append("test-without-building")
        return result
    }

    private static func shardResultBundlePath(basePath: String, shardIndex: Int) -> String {
        let url = URL(fileURLWithPath: basePath)
        let ext = url.pathExtension
        if ext.isEmpty {
            return "\(basePath)-shard\(shardIndex).xcresult"
        }
        let stem = url.deletingPathExtension().path
        return "\(stem)-shard\(shardIndex).\(ext)"
    }

    public static func locateXCTestRun(
        in derivedDataPath: String,
        scheme: String? = nil,
        testPlan: String? = nil,
        modifiedAfter: Date? = nil
    ) -> String? {
        let productsRoot = URL(fileURLWithPath: derivedDataPath)
            .appendingPathComponent("Build")
            .appendingPathComponent("Products")
        let fm = FileManager.default
        guard fm.fileExists(atPath: productsRoot.path) else { return nil }

        var candidates: [(path: String, name: String, mtime: Date)] = []

        func inspectDirectory(_ dirURL: URL, depth: Int) {
            guard depth <= 2,
                  let entries = try? fm.contentsOfDirectory(
                      at: dirURL,
                      includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
                      options: [.skipsHiddenFiles]
                  )
            else { return }

            for item in entries {
                let vals = try? item.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey])
                if vals?.isDirectory == true {
                    if !item.pathExtension.isEmpty && item.pathExtension != "xctestrun" {
                        continue
                    }
                    if item.pathExtension == "xctestrun" { continue }
                    inspectDirectory(item, depth: depth + 1)
                } else if item.pathExtension == "xctestrun" {
                    let mtime = vals?.contentModificationDate ?? .distantPast
                    candidates.append((item.path, item.lastPathComponent, mtime))
                }
            }
        }

        inspectDirectory(productsRoot, depth: 0)
        guard !candidates.isEmpty else { return nil }

        let cutoff = modifiedAfter?.addingTimeInterval(-2.0)

        func score(_ item: (path: String, name: String, mtime: Date)) -> (Int, Date) {
            var s = 0
            if let scheme, !scheme.isEmpty,
               item.name.localizedCaseInsensitiveContains(scheme)
            {
                s += 2
            }
            if let testPlan, !testPlan.isEmpty,
               item.name.localizedCaseInsensitiveContains(testPlan)
            {
                s += 2
            }
            if let cutoff, item.mtime >= cutoff {
                s += 4
            }
            return (s, item.mtime)
        }

        let sorted = candidates.sorted { lhs, rhs in
            let lScore = score(lhs)
            let rScore = score(rhs)
            if lScore.0 != rScore.0 {
                return lScore.0 > rScore.0
            }
            if lScore.1 != rScore.1 {
                return lScore.1 > rScore.1
            }
            return lhs.name < rhs.name
        }

        return sorted.first?.path
    }

    public static func aggregate(
        buildSummary: BuildSummary,
        shardSummaries: [TestShardSummary],
        totalDuration: Double
    ) -> BuildSummary {
        let orderedShards = shardSummaries.sorted { $0.shard < $1.shard }
        let passed = orderedShards.reduce(0) { $0 + $1.passed }
        let failed = orderedShards.reduce(0) { $0 + $1.failed }
        let skipped = orderedShards.reduce(0) { $0 + $1.skipped }
        let failures = orderedShards.flatMap(\.failures)

        let firstFailureCode = orderedShards.first(where: { $0.exitCode != 0 })?.exitCode
        let overallOK = buildSummary.ok && firstFailureCode == nil
        let exitCode = firstFailureCode ?? buildSummary.exitCode

        let simSummary: String?
        if orderedShards.isEmpty {
            simSummary = buildSummary.simulator
        } else if orderedShards.count == 1 {
            let s = orderedShards[0]
            simSummary = s.simulatorName.map { "\($0) (\(s.simulator))" } ?? s.simulator
        } else {
            let simsDesc = orderedShards.map { s in
                s.simulatorName.map { "\($0) (\(s.simulator))" } ?? s.simulator
            }.joined(separator: ", ")
            simSummary = "\(orderedShards.count) shards: \(simsDesc)"
        }

        return BuildSummary(
            ok: overallOK,
            exitCode: exitCode,
            slot: buildSummary.slot,
            durationSeconds: totalDuration,
            syncedFiles: buildSummary.syncedFiles,
            compiledSwiftFiles: buildSummary.compiledSwiftFiles,
            simulator: simSummary,
            errors: buildSummary.errors,
            warnings: buildSummary.warnings,
            warningCount: buildSummary.warningCount,
            warningsComplete: buildSummary.warningsComplete,
            flavorSwitched: buildSummary.flavorSwitched,
            previousFlavor: buildSummary.previousFlavor,
            cacheWarnings: buildSummary.cacheWarnings,
            cacheReset: buildSummary.cacheReset,
            timings: buildSummary.timings,
            tests: TestSummary(
                passed: passed,
                failed: failed,
                skipped: skipped,
                failures: failures
            ),
            shards: orderedShards,
            affectedTargets: buildSummary.affectedTargets,
            products: buildSummary.products,
            logPath: buildSummary.logPath,
            warningsNote: buildSummary.warningsNote,
            failureTail: buildSummary.failureTail
        )
    }
}
