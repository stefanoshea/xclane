import Foundation

public struct BenchCaseResult: Codable, Sendable, Equatable {
    public let name: String
    public let durationSeconds: Double
    public let exitCode: Int32
    public let lane: Int?
    public let compiledSwiftFiles: Int
    public let timings: BuildTimings?

    public init(
        name: String,
        durationSeconds: Double,
        exitCode: Int32,
        lane: Int? = nil,
        compiledSwiftFiles: Int = 0,
        timings: BuildTimings? = nil
    ) {
        self.name = name
        self.durationSeconds = durationSeconds
        self.exitCode = exitCode
        self.lane = lane
        self.compiledSwiftFiles = compiledSwiftFiles
        self.timings = timings
    }
}

public struct BenchReport: Codable, Sendable, Equatable {
    public let ok: Bool
    public let worktree: String
    public let xcodebuildArgs: [String]
    public let cases: [BenchCaseResult]
    public let plainColdSeconds: Double
    public let plainNoopSeconds: Double
    public let xclaneBuildSeconds: Double
    public let xclaneNoopSeconds: Double
    public let speedupOverPlainCold: Double?
    public let speedupNoop: Double?
    public let tempDir: String?

    public init(
        ok: Bool,
        worktree: String,
        xcodebuildArgs: [String],
        cases: [BenchCaseResult],
        plainColdSeconds: Double,
        plainNoopSeconds: Double,
        xclaneBuildSeconds: Double,
        xclaneNoopSeconds: Double,
        speedupOverPlainCold: Double?,
        speedupNoop: Double?,
        tempDir: String? = nil
    ) {
        self.ok = ok
        self.worktree = worktree
        self.xcodebuildArgs = xcodebuildArgs
        self.cases = cases
        self.plainColdSeconds = plainColdSeconds
        self.plainNoopSeconds = plainNoopSeconds
        self.xclaneBuildSeconds = xclaneBuildSeconds
        self.xclaneNoopSeconds = xclaneNoopSeconds
        self.speedupOverPlainCold = speedupOverPlainCold
        self.speedupNoop = speedupNoop
        self.tempDir = tempDir
    }
}

public enum BenchmarkRunner {
    public static func run(
        coordinator: SlotCoordinator,
        cwd: String,
        xcodebuildArgs: [String],
        noYield: Bool = false,
        fastAgent: Bool? = nil,
        forceCache: Bool = false,
        noCache: Bool = false,
        keepTemp: Bool = false,
        rawEnv: [String: String] = ProcessInfo.processInfo.environment,
        onStatus: (@Sendable (String) -> Void)? = nil
    ) async throws -> BenchReport {
        guard !xcodebuildArgs.isEmpty else {
            throw XCLaneError(
                .usageError,
                "Specify xcodebuild arguments after `--` to benchmark (for example: `xclane bench -- -scheme App -destination 'generic/platform=iOS Simulator' build`)."
            )
        }

        let root = coordinator.root
        let repo = try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let resolved = try GitClient.resolveRepo(from: cwd, root: root)
                    continuation.resume(returning: resolved)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory
            .appendingPathComponent("xclane-bench-\(UUID().uuidString)")
        try fm.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer {
            if !keepTemp {
                try? fm.removeItem(at: tempRoot)
            }
        }
        let plainDD = tempRoot.appendingPathComponent("DerivedData").path
        let plainArgs = stripDerivedDataArg(xcodebuildArgs) + ["-derivedDataPath", plainDD]
        var sanitizedEnv = EnvSanitizer.sanitize(rawEnv, config: coordinator.config.env, cwd: cwd)
        sanitizedEnv.removeValue(forKey: "XCLANE_WORKTREE")

        func runPlain(name: String) async throws -> BenchCaseResult {
            onStatus?("Running plain baseline case '\(name)' (DerivedData: \(plainDD))...")
            let t0 = Date()
            let out = try await ProcessRunner.runStreaming(
                argv: ["xcodebuild"] + plainArgs,
                cwd: cwd,
                env: sanitizedEnv,
                stallTimeoutSeconds: coordinator.config.stallTimeoutSeconds,
                onStdout: { _ in },
                onStderr: { _ in }
            )
            let elapsed = Date().timeIntervalSince(t0)
            let parsed = DiagnosticParser.parse(output: out.stdout + "\n" + out.stderr)
            return BenchCaseResult(
                name: name,
                durationSeconds: elapsed,
                exitCode: out.exitCode,
                lane: nil,
                compiledSwiftFiles: parsed.compiledSwiftFiles
            )
        }

        func runXCLane(name: String) async throws -> BenchCaseResult {
            onStatus?("Running xclane case '\(name)'...")
            let req = XcodeBuildRunRequest(
                args: xcodebuildArgs,
                cwd: cwd,
                noYield: noYield,
                noCache: noCache,
                forceCache: forceCache,
                fastAgent: fastAgent,
                rawEnv: rawEnv
            )
            let summary = try await coordinator.runXcodebuild(
                req,
                onStdout: { _ in },
                onStderr: { _ in },
                onStatus: onStatus
            )
            return BenchCaseResult(
                name: name,
                durationSeconds: summary.durationSeconds,
                exitCode: summary.exitCode,
                lane: summary.slot,
                compiledSwiftFiles: summary.compiledSwiftFiles,
                timings: summary.timings
            )
        }

        let plainCold = try await runPlain(name: "plain-cold")
        let plainNoop = try await runPlain(name: "plain-noop")
        let xclaneBuild = try await runXCLane(name: "xclane-build")
        let xclaneNoop = try await runXCLane(name: "xclane-noop")

        let cases = [plainCold, plainNoop, xclaneBuild, xclaneNoop]
        let allOK = cases.allSatisfy { $0.exitCode == 0 }
        let speedupCold: Double? = xclaneBuild.durationSeconds > 0
            ? plainCold.durationSeconds / xclaneBuild.durationSeconds
            : nil
        let speedupNoop: Double? = xclaneNoop.durationSeconds > 0
            ? plainNoop.durationSeconds / xclaneNoop.durationSeconds
            : nil

        return BenchReport(
            ok: allOK,
            worktree: repo.worktree,
            xcodebuildArgs: xcodebuildArgs,
            cases: cases,
            plainColdSeconds: plainCold.durationSeconds,
            plainNoopSeconds: plainNoop.durationSeconds,
            xclaneBuildSeconds: xclaneBuild.durationSeconds,
            xclaneNoopSeconds: xclaneNoop.durationSeconds,
            speedupOverPlainCold: speedupCold,
            speedupNoop: speedupNoop,
            tempDir: keepTemp ? tempRoot.path : nil
        )
    }

    private static func stripDerivedDataArg(_ args: [String]) -> [String] {
        var result: [String] = []
        var i = 0
        while i < args.count {
            if args[i] == "-derivedDataPath" {
                i += 2
                continue
            }
            result.append(args[i])
            i += 1
        }
        return result
    }
}
