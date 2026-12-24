import Foundation

public enum DiagnosticSeverity: String, Codable, Sendable, Equatable {
  case error
  case warning
  case note
}

public struct BuildDiagnostic: Codable, Sendable, Equatable, Hashable {
  public let severity: DiagnosticSeverity
  public let file: String?
  public let line: Int?
  public let column: Int?
  public let message: String

  public init(
    severity: DiagnosticSeverity,
    file: String? = nil,
    line: Int? = nil,
    column: Int? = nil,
    message: String
  ) {
    self.severity = severity
    self.file = file
    self.line = line
    self.column = column
    self.message = message
  }
}

public struct TestFailure: Codable, Sendable, Equatable {
  public let testName: String
  public let file: String?
  public let line: Int?
  public let message: String

  public init(testName: String, file: String? = nil, line: Int? = nil, message: String) {
    self.testName = testName
    self.file = file
    self.line = line
    self.message = message
  }
}

public struct TestSummary: Codable, Sendable, Equatable {
  public let passed: Int
  public let failed: Int
  public let skipped: Int
  public let failures: [TestFailure]

  public init(passed: Int, failed: Int, skipped: Int, failures: [TestFailure]) {
    self.passed = passed
    self.failed = failed
    self.skipped = skipped
    self.failures = failures
  }
}

public struct BuildTimings: Codable, Sendable, Equatable {
  public let setupSeconds: Double
  public let acquireSeconds: Double
  public let checkoutSeconds: Double
  public let syncSeconds: Double
  public let prepareSeconds: Double
  public let bootstrapSeconds: Double
  public let commandSeconds: Double
  public let writeBackSeconds: Double
  public let finalizeSeconds: Double
  public let handoutSeconds: Double

  public init(
    setupSeconds: Double = 0,
    acquireSeconds: Double = 0,
    checkoutSeconds: Double = 0,
    syncSeconds: Double,
    prepareSeconds: Double,
    bootstrapSeconds: Double = 0,
    commandSeconds: Double,
    writeBackSeconds: Double,
    finalizeSeconds: Double = 0,
    handoutSeconds: Double = 0
  ) {
    self.setupSeconds = setupSeconds
    self.acquireSeconds = acquireSeconds
    self.checkoutSeconds = checkoutSeconds
    self.syncSeconds = syncSeconds
    self.prepareSeconds = prepareSeconds
    self.bootstrapSeconds = bootstrapSeconds
    self.commandSeconds = commandSeconds
    self.writeBackSeconds = writeBackSeconds
    self.finalizeSeconds = finalizeSeconds
    self.handoutSeconds = handoutSeconds
  }
}

public struct WarningBreakdown: Codable, Sendable, Equatable {
  public let appWarnings: [BuildDiagnostic]
  public let appWarningCount: Int
  public let packageWarnings: [BuildDiagnostic]
  public let packageWarningCount: Int
  public let toolchainWarnings: [BuildDiagnostic]
  public let toolchainWarningCount: Int

  public init(
    appWarnings: [BuildDiagnostic],
    appWarningCount: Int? = nil,
    packageWarnings: [BuildDiagnostic],
    packageWarningCount: Int? = nil,
    toolchainWarnings: [BuildDiagnostic],
    toolchainWarningCount: Int? = nil
  ) {
    self.appWarnings = appWarnings
    self.appWarningCount = appWarningCount ?? appWarnings.count
    self.packageWarnings = packageWarnings
    self.packageWarningCount = packageWarningCount ?? packageWarnings.count
    self.toolchainWarnings = toolchainWarnings
    self.toolchainWarningCount = toolchainWarningCount ?? toolchainWarnings.count
  }
}

public struct BuildSummary: Codable, Sendable, Equatable {
  public let ok: Bool
  public let exitCode: Int32
  public let slot: Int
  public let durationSeconds: Double
  public let syncedFiles: Int
  public let compiledSwiftFiles: Int
  public let simulator: String?
  public let errors: [BuildDiagnostic]
  public let warnings: [BuildDiagnostic]
  public let warningCount: Int
  public let warningBreakdown: WarningBreakdown?
  public let warningsComplete: Bool?
  public let flavorSwitched: Bool?
  public let previousFlavor: BuildFlavor?
  public let cacheWarnings: [String]
  public let cacheReset: Bool?
  public let timings: BuildTimings?
  public let tests: TestSummary?
  public let shards: [TestShardSummary]?
  public let affectedTargets: [String]?
  public let products: [String]
  public let logPath: String?
  public let warningsNote: String?
  public let failureTail: [String]?
  public let hints: [String]?

  private enum CodingKeys: String, CodingKey {
    case ok
    case exitCode
    case slot = "lane"
    case durationSeconds
    case syncedFiles
    case compiledSwiftFiles
    case simulator
    case errors
    case warnings
    case warningCount
    case warningBreakdown
    case warningsComplete
    case flavorSwitched
    case previousFlavor
    case cacheWarnings
    case cacheReset
    case timings
    case tests
    case shards
    case affectedTargets
    case products
    case logPath
    case warningsNote
    case failureTail
    case hints
  }

  public init(
    ok: Bool,
    exitCode: Int32,
    slot: Int,
    durationSeconds: Double,
    syncedFiles: Int,
    compiledSwiftFiles: Int,
    simulator: String? = nil,
    errors: [BuildDiagnostic] = [],
    warnings: [BuildDiagnostic] = [],
    warningCount: Int? = nil,
    warningBreakdown: WarningBreakdown? = nil,
    warningsComplete: Bool? = nil,
    flavorSwitched: Bool? = nil,
    previousFlavor: BuildFlavor? = nil,
    cacheWarnings: [String] = [],
    cacheReset: Bool? = nil,
    timings: BuildTimings? = nil,
    tests: TestSummary? = nil,
    shards: [TestShardSummary]? = nil,
    affectedTargets: [String]? = nil,
    products: [String] = [],
    logPath: String? = nil,
    warningsNote: String? = nil,
    failureTail: [String]? = nil,
    hints: [String]? = nil
  ) {
    self.ok = ok
    self.exitCode = exitCode
    self.slot = slot
    self.durationSeconds = durationSeconds
    self.syncedFiles = syncedFiles
    self.compiledSwiftFiles = compiledSwiftFiles
    self.simulator = simulator
    self.errors = errors
    self.warnings = warnings
    self.warningCount = warningCount ?? warnings.count
    self.warningBreakdown = warningBreakdown
    self.warningsComplete = warningsComplete
    self.flavorSwitched = flavorSwitched
    self.previousFlavor = previousFlavor
    self.cacheWarnings = cacheWarnings
    self.cacheReset = cacheReset
    self.timings = timings
    self.tests = tests
    self.shards = shards
    self.affectedTargets = affectedTargets
    self.products = products
    self.logPath = logPath
    self.warningsNote = warningsNote
    self.failureTail = failureTail
    self.hints = hints
  }
}

public struct ParsedDiagnostics: Sendable, Equatable {
  public let errors: [BuildDiagnostic]
  public let warnings: [BuildDiagnostic]
  public let cacheWarnings: [String]
  public let compiledSwiftFiles: Int
  public let tests: TestSummary?
  public let suiteDurations: [String: Double]
  public let tailLines: [String]

  public init(
    errors: [BuildDiagnostic],
    warnings: [BuildDiagnostic],
    cacheWarnings: [String] = [],
    compiledSwiftFiles: Int,
    tests: TestSummary?,
    suiteDurations: [String: Double] = [:],
    tailLines: [String] = []
  ) {
    self.errors = errors
    self.warnings = warnings
    self.cacheWarnings = cacheWarnings
    self.compiledSwiftFiles = compiledSwiftFiles
    self.tests = tests
    self.suiteDurations = suiteDurations
    self.tailLines = tailLines
  }
}

public enum DiagnosticParser {
  public final class StreamAccumulator: @unchecked Sendable {
    private static let maxTailLines = 30
    private let lock = NSLock()
    private var errors: [BuildDiagnostic] = []
    private var warnings: [BuildDiagnostic] = []
    private var seenDiagnostics = Set<BuildDiagnostic>()
    private var cacheWarnings: [String] = []
    private var seenCacheWarnings = Set<String>()
    private var seenCompiledSwiftFiles = Set<String>()
    private var passed = 0
    private var failed = 0
    private var skipped = 0
    private var failures: [TestFailure] = []
    private var xcTestFailureDetails: [String: (file: String?, line: Int?, message: String)] = [:]
    private var swiftTestingIssues: [String: [(file: String?, line: Int?, message: String)]] = [:]
    private var pendingUndefinedSymbols: String? = nil
    private var suiteDurations: [String: Double] = [:]
    private var tailLines: [String] = []

    public init() {}

    public func consume(line: String) {
      lock.lock()
      defer { lock.unlock() }
      consumeLocked(line: line)
    }

    public func finish() -> ParsedDiagnostics {
      lock.lock()
      defer { lock.unlock() }

      if let pending = pendingUndefinedSymbols {
        appendDiagnostic(BuildDiagnostic(severity: .error, message: pending))
        pendingUndefinedSymbols = nil
      }

      if !swiftTestingIssues.isEmpty {
        for (testName, issues) in swiftTestingIssues.sorted(by: { $0.key < $1.key }) {
          for item in issues {
            failures.append(
              TestFailure(
                testName: testName,
                file: item.file,
                line: item.line,
                message: item.message
              )
            )
          }
        }
        swiftTestingIssues.removeAll()
      }

      let tests: TestSummary?
      if passed > 0 || failed > 0 || skipped > 0 || !failures.isEmpty {
        tests = TestSummary(passed: passed, failed: failed, skipped: skipped, failures: failures)
      } else {
        tests = nil
      }

      return ParsedDiagnostics(
        errors: errors,
        warnings: warnings,
        cacheWarnings: cacheWarnings,
        compiledSwiftFiles: seenCompiledSwiftFiles.count,
        tests: tests,
        suiteDurations: suiteDurations,
        tailLines: tailLines
      )
    }

    private func appendDiagnostic(_ diag: BuildDiagnostic) {
      guard seenDiagnostics.insert(diag).inserted else { return }
      switch diag.severity {
      case .error:
        errors.append(diag)
      case .warning:
        warnings.append(diag)
      case .note:
        break
      }
    }

    private static func mayBeInteresting(_ line: String, trimmed: String) -> Bool {
      line.contains(": error: ")
        || line.contains(": warning: ")
        || trimmed.hasPrefix("error: ")
        || trimmed.hasPrefix("warning: ")
        || line.contains("SwiftCompile ")
        || line.contains("CompileSwift ")
        || line.contains("Test ")
        || line.contains("Suite ")
        || line.contains("recorded an issue at ")
        || line.contains("xcodebuild: error:")
        || line.contains("ld: error:")
        || line.contains("ld: warning:")
        || line.contains("Undefined symbols")
        || line.contains(" encountered an error (")
        || line.contains("DecodingError.")
        || line.contains("Corrupted JSON")
    }

    private func consumeLocked(line: String) {
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      if !trimmed.isEmpty {
        tailLines.append(trimmed)
        if tailLines.count > Self.maxTailLines {
          tailLines.removeFirst(tailLines.count - Self.maxTailLines)
        }
      }

      if let pending = pendingUndefinedSymbols {
        pendingUndefinedSymbols = nil
        if trimmed.hasPrefix("\"") {
          appendDiagnostic(BuildDiagnostic(severity: .error, message: "\(pending) \(trimmed)"))
        } else {
          appendDiagnostic(BuildDiagnostic(severity: .error, message: pending))
        }
      }

      guard Self.mayBeInteresting(line, trimmed: trimmed) else {
        return
      }

      // 1. SwiftCompile count (deduplicated across dual Xcode 27 status lines and architectures; skips batch headers)
      if let compiledFile = extractCompiledSwiftFile(from: trimmed) {
        seenCompiledSwiftFiles.insert(compiledFile)
      }

      // 2. Swift Testing: recorded an issue
      if let issue = parseSwiftTestingIssue(trimmed) {
        swiftTestingIssues[issue.testName, default: []].append(
          (issue.file, issue.line, issue.message))
        return
      }

      // 3a. Swift Testing suite timing: ✔ Suite Name passed after 2.006 seconds
      if let suiteTiming = parseSwiftTestingSuiteDuration(trimmed) {
        suiteDurations[suiteTiming.suiteName] = suiteTiming.durationSeconds
        return
      }

      // 3b. Swift Testing: passed / failed / skipped
      if let stResult = parseSwiftTestingResult(trimmed) {
        switch stResult.outcome {
        case .passed:
          passed += 1
        case .skipped:
          skipped += 1
        case .failed:
          failed += 1
          if let recorded = swiftTestingIssues.removeValue(forKey: stResult.testName),
            !recorded.isEmpty
          {
            for item in recorded {
              failures.append(
                TestFailure(
                  testName: stResult.testName,
                  file: item.file,
                  line: item.line,
                  message: item.message
                )
              )
            }
          } else {
            failures.append(
              TestFailure(
                testName: stResult.testName,
                file: nil,
                line: nil,
                message: stResult.detail ?? "Test failed"
              )
            )
          }
        }
        return
      }

      // 4. XCTest: Test Case '...' passed/failed/skipped
      if let xcResult = parseXCTestResult(trimmed) {
        if let dur = xcResult.durationSeconds,
          let suiteKey = xcTestSuiteKey(from: xcResult.testName)
        {
          suiteDurations[suiteKey, default: 0] += dur
        }
        switch xcResult.outcome {
        case .passed:
          passed += 1
        case .skipped:
          skipped += 1
        case .failed:
          failed += 1
          if let detail = xcTestFailureDetails.removeValue(forKey: xcResult.testName) {
            failures.append(
              TestFailure(
                testName: xcResult.testName,
                file: detail.file,
                line: detail.line,
                message: detail.message
              )
            )
          } else {
            failures.append(
              TestFailure(
                testName: xcResult.testName,
                file: nil,
                line: nil,
                message: "Test failed"
              )
            )
          }
        }
        return
      }

      // 5. Compilation-cache / macro deserialization warnings
      if trimmed.contains("Internal Error: DecodingError.")
        || (trimmed.contains("Corrupted JSON") && trimmed.contains("unexpected end of file"))
      {
        if seenCacheWarnings.insert(trimmed).inserted {
          cacheWarnings.append(trimmed)
        }
        return
      }

      // 6. xcodebuild: error: ..., bare error: ..., or test runner launch crash ("encountered an error (...")
      if trimmed.hasPrefix("xcodebuild: error:") {
        let msg = String(trimmed.dropFirst("xcodebuild: error:".count))
          .trimmingCharacters(in: .whitespaces)
        appendDiagnostic(BuildDiagnostic(severity: .error, message: msg))
        return
      }

      if trimmed.hasPrefix("error: ") {
        let msg = String(trimmed.dropFirst("error:".count))
          .trimmingCharacters(in: .whitespaces)
        if !msg.isEmpty {
          appendDiagnostic(BuildDiagnostic(severity: .error, message: msg))
        }
        return
      }

      if trimmed.hasPrefix("warning: ") {
        let msg = String(trimmed.dropFirst("warning:".count))
          .trimmingCharacters(in: .whitespaces)
        if !msg.isEmpty {
          appendDiagnostic(BuildDiagnostic(severity: .warning, message: msg))
        }
        return
      }

      if trimmed.hasPrefix("ld: warning:") {
        let msg = String(trimmed.dropFirst("ld: warning:".count))
          .trimmingCharacters(in: .whitespaces)
        appendDiagnostic(BuildDiagnostic(severity: .warning, message: "ld: \(msg)"))
        return
      }

      if trimmed.contains(" encountered an error (") {
        appendDiagnostic(BuildDiagnostic(severity: .error, message: trimmed))
        return
      }

      // 6. Linker errors: ld: error: ... or Undefined symbols ...
      if trimmed.hasPrefix("ld: error:") {
        let msg = String(trimmed.dropFirst("ld: error:".count))
          .trimmingCharacters(in: .whitespaces)
        appendDiagnostic(BuildDiagnostic(severity: .error, message: "ld: \(msg)"))
        return
      }

      if trimmed.hasPrefix("Undefined symbols for architecture")
        || trimmed.hasPrefix("Undefined symbols:")
      {
        pendingUndefinedSymbols = trimmed
        return
      }

      // 7. Swift / Clang file:line[:col]: error|warning: message
      if let diag = parseCompilerDiagnostic(line) {
        // Check if this is actually an XCTest assertion failure line:
        // /path/File.swift:42: error: -[Module.Tests testFoo] : XCTAssertEqual failed...
        if diag.severity == .error,
          let xcAssertion = parseXCTestAssertionMessage(diag.message)
        {
          xcTestFailureDetails[xcAssertion.testName] = (diag.file, diag.line, xcAssertion.message)
        } else {
          appendDiagnostic(diag)
        }
        return
      }
    }
  }

  public static func parse(output: String) -> ParsedDiagnostics {
    let accumulator = StreamAccumulator()
    output.enumerateLines { line, _ in
      accumulator.consume(line: line)
    }
    return accumulator.finish()
  }

  public static func classifyWarnings(
    _ warnings: [BuildDiagnostic],
    repoWorktree: String?,
    sampleLimit: Int = 20
  ) -> WarningBreakdown {
    var appWarnings: [BuildDiagnostic] = []
    var packageSamples: [BuildDiagnostic] = []
    var packageCount = 0
    var toolchainSamples: [BuildDiagnostic] = []
    var toolchainCount = 0

    let repoPrefixes: [String] = {
      guard let repoWorktree, !repoWorktree.isEmpty else { return [] }
      let std = URL(fileURLWithPath: repoWorktree).standardizedFileURL.path
      var prefixes = [std.hasSuffix("/") ? std : std + "/"]
      if std.hasPrefix("/private/var/") || std.hasPrefix("/private/tmp/") {
        let stripped = String(std.dropFirst("/private".count))
        prefixes.append(stripped.hasSuffix("/") ? stripped : stripped + "/")
      } else if std.hasPrefix("/var/") || std.hasPrefix("/tmp/") {
        let priv = "/private" + std
        prefixes.append(priv.hasSuffix("/") ? priv : priv + "/")
      }
      return prefixes
    }()

    let packageMarkers = [
      "/SourcePackages/",
      "/checkouts/",
      "/.build/checkouts/",
      "/Pods/",
      "/Carthage/",
    ]

    let toolchainMarkers = [
      "/Applications/Xcode",
      "/Library/Developer/CoreSimulator",
      "/DerivedData/",
      "appintentsmetadataprocessor",
    ]

    for w in warnings {
      guard let file = w.file, !file.isEmpty else {
        toolchainCount += 1
        if toolchainSamples.count < sampleLimit {
          toolchainSamples.append(w)
        }
        continue
      }

      if packageMarkers.contains(where: { file.contains($0) }) {
        packageCount += 1
        if packageSamples.count < sampleLimit {
          packageSamples.append(w)
        }
        continue
      }

      if toolchainMarkers.contains(where: { file.contains($0) }) {
        toolchainCount += 1
        if toolchainSamples.count < sampleLimit {
          toolchainSamples.append(w)
        }
        continue
      }

      let inRepo = repoPrefixes.contains { file.hasPrefix($0) }
      let isRelative =
        !file.hasPrefix("/") && !file.hasPrefix("ld:") && !file.contains("appintents")
      if inRepo || isRelative {
        appWarnings.append(w)
      } else {
        toolchainCount += 1
        if toolchainSamples.count < sampleLimit {
          toolchainSamples.append(w)
        }
      }
    }

    return WarningBreakdown(
      appWarnings: appWarnings,
      appWarningCount: appWarnings.count,
      packageWarnings: packageSamples,
      packageWarningCount: packageCount,
      toolchainWarnings: toolchainSamples,
      toolchainWarningCount: toolchainCount
    )
  }

  // MARK: - Line Parsers

  private static func extractCompiledSwiftFile(from trimmed: String) -> String? {
    guard trimmed.hasPrefix("SwiftCompile ") || trimmed.hasPrefix("CompileSwift ") else {
      return nil
    }

    let cleanLine: String
    if let targetRange = trimmed.range(of: " (in target ") {
      cleanLine = String(trimmed[..<targetRange.lowerBound]).trimmingCharacters(in: .whitespaces)
    } else {
      cleanLine = trimmed
    }

    // Expect `<verb> <config> <arch> <rest...>` (drop batch headers like `SwiftCompile normal arm64`)
    let prefixTokens = cleanLine.split(
      separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
    guard prefixTokens.count == 4 else {
      return nil
    }

    var rest = String(prefixTokens[3]).trimmingCharacters(in: .whitespaces)
    guard !rest.isEmpty else { return nil }

    if rest.hasPrefix("Compiling\\ ") {
      rest = String(rest.dropFirst("Compiling\\ ".count))
      if let sep = rest.range(of: ".swift /") {
        rest = String(rest[rest.index(sep.lowerBound, offsetBy: ".swift ".count)...])
      }
    }

    return rest.replacingOccurrences(of: "\\ ", with: " ")
  }

  private enum TestOutcome {
    case passed
    case failed
    case skipped
  }

  private static func parseCompilerDiagnostic(_ line: String) -> BuildDiagnostic? {
    let errorToken = ": error: "
    let warningToken = ": warning: "

    let severity: DiagnosticSeverity
    let tokenRange: Range<String.Index>
    if let r = line.range(of: errorToken) {
      severity = .error
      tokenRange = r
    } else if let r = line.range(of: warningToken) {
      severity = .warning
      tokenRange = r
    } else {
      return nil
    }

    let locationPart = String(line[..<tokenRange.lowerBound])
    let messagePart = String(line[tokenRange.upperBound...]).trimmingCharacters(in: .whitespaces)
    guard !messagePart.isEmpty else { return nil }

    // Parse trailing :line or :line:column from locationPart, or accept project/source path without line numbers
    let trimmedLocation = locationPart.trimmingCharacters(in: .whitespaces)
    guard !trimmedLocation.isEmpty else { return nil }
    let parts = locationPart.split(separator: ":", omittingEmptySubsequences: false)

    var file: String
    var lineNum: Int?
    var colNum: Int?

    if parts.count >= 3,
      let lastInt = Int(parts[parts.count - 1]),
      let prevInt = Int(parts[parts.count - 2])
    {
      colNum = lastInt
      lineNum = prevInt
      file = parts.dropLast(2).joined(separator: ":")
    } else if parts.count >= 2, let lastInt = Int(parts[parts.count - 1]) {
      lineNum = lastInt
      file = parts.dropLast(1).joined(separator: ":")
    } else if Self.looksLikePathLocation(trimmedLocation) {
      lineNum = nil
      colNum = nil
      file = trimmedLocation
    } else {
      return nil
    }

    file = file.trimmingCharacters(in: .whitespaces)
    guard !file.isEmpty else { return nil }

    return BuildDiagnostic(
      severity: severity,
      file: file,
      line: lineNum,
      column: colNum,
      message: messagePart
    )
  }

  private static let diagnosticPathExtensions: Set<String> = [
    "xcodeproj", "xcworkspace", "xcconfig", "pbxproj", "plist",
    "entitlements", "storyboard", "xib", "xcassets", "swift",
    "m", "mm", "c", "cc", "cpp", "h", "hpp", "metal", "resolved",
  ]

  private static func looksLikePathLocation(_ value: String) -> Bool {
    if value.hasPrefix("/") || value.hasPrefix("~/") || value.hasPrefix("./")
      || value.hasPrefix("../")
    {
      return true
    }
    guard !value.contains(" ") else { return false }
    let ext = URL(fileURLWithPath: value).pathExtension.lowercased()
    return diagnosticPathExtensions.contains(ext)
  }

  private static func parseXCTestAssertionMessage(_ message: String) -> (
    testName: String, message: String
  )? {
    guard message.hasPrefix("-["), let sep = message.range(of: "] : ") else {
      return nil
    }
    let testName = String(message[..<sep.lowerBound]) + "]"
    let detail = String(message[sep.upperBound...]).trimmingCharacters(in: .whitespaces)
    return (testName, detail)
  }

  private static func parseXCTestResult(_ line: String) -> (
    testName: String, outcome: TestOutcome, durationSeconds: Double?
  )? {
    guard line.hasPrefix("Test Case '") else { return nil }
    let afterPrefix = line.dropFirst("Test Case '".count)
    guard let endQuote = afterPrefix.firstIndex(of: "'") else { return nil }
    let testName = String(afterPrefix[..<endQuote])
    let rest = String(afterPrefix[afterPrefix.index(after: endQuote)...]).trimmingCharacters(
      in: .whitespaces)
    let duration = extractSeconds(from: rest)

    if rest.hasPrefix("passed") {
      return (testName, .passed, duration)
    }
    if rest.hasPrefix("failed") {
      return (testName, .failed, duration)
    }
    if rest.hasPrefix("skipped") {
      return (testName, .skipped, duration)
    }
    return nil
  }

  private static func parseSwiftTestingSuiteDuration(_ line: String) -> (
    suiteName: String, durationSeconds: Double
  )? {
    let rest: Substring
    if line.hasPrefix("✔ Suite ") {
      rest = line.dropFirst("✔ Suite ".count)
    } else if line.hasPrefix("✘ Suite ") {
      rest = line.dropFirst("✘ Suite ".count)
    } else {
      return nil
    }
    let suiteName: String
    let trailing: String
    if rest.first == "\"" {
      let afterOpen = rest.dropFirst()
      guard let closeQuote = afterOpen.firstIndex(of: "\"") else { return nil }
      suiteName = String(afterOpen[..<closeQuote])
      trailing = String(afterOpen[afterOpen.index(after: closeQuote)...])
    } else if let passedRange = rest.range(of: " passed after ") {
      suiteName = String(rest[..<passedRange.lowerBound]).trimmingCharacters(in: .whitespaces)
      trailing = String(rest[passedRange.lowerBound...])
    } else if let failedRange = rest.range(of: " failed after ") {
      suiteName = String(rest[..<failedRange.lowerBound]).trimmingCharacters(in: .whitespaces)
      trailing = String(rest[failedRange.lowerBound...])
    } else {
      return nil
    }
    guard !suiteName.isEmpty, let dur = extractSeconds(from: trailing) else { return nil }
    return (suiteName, dur)
  }

  private static func xcTestSuiteKey(from testName: String) -> String? {
    guard testName.hasPrefix("-["), testName.hasSuffix("]") else { return nil }
    let inner = testName.dropFirst(2).dropLast()
    guard let space = inner.firstIndex(of: " ") else { return nil }
    let targetAndSuite = String(inner[..<space])
    return targetAndSuite.replacingOccurrences(of: ".", with: "/")
  }

  private static func extractSeconds(from text: String) -> Double? {
    guard let secondsIdx = text.range(of: " seconds") else { return nil }
    let before = text[..<secondsIdx.lowerBound]
    let token = before.split(whereSeparator: { $0 == " " || $0 == "(" }).last.map(String.init) ?? ""
    return Double(token)
  }

  private static func parseSwiftTestingResult(
    _ line: String
  ) -> (testName: String, outcome: TestOutcome, detail: String?)? {
    let outcome: TestOutcome
    let rest: Substring
    if line.hasPrefix("✔ Test ") {
      outcome = .passed
      rest = line.dropFirst("✔ Test ".count)
    } else if line.hasPrefix("✘ Test ") {
      outcome = .failed
      rest = line.dropFirst("✘ Test ".count)
    } else if line.hasPrefix("◇ Test ") {
      outcome = .skipped
      rest = line.dropFirst("◇ Test ".count)
    } else {
      return nil
    }

    let testName: String
    let trailing: String
    if rest.first == "\"" {
      let afterOpenQuote = rest.dropFirst()
      guard let closeQuote = afterOpenQuote.firstIndex(of: "\"") else { return nil }
      testName = String(afterOpenQuote[..<closeQuote])
      trailing = String(afterOpenQuote[afterOpenQuote.index(after: closeQuote)...])
        .trimmingCharacters(in: .whitespaces)
    } else {
      if rest.hasPrefix("run with ") {
        return nil
      }
      let suffixMarker: String
      switch outcome {
      case .passed: suffixMarker = " passed"
      case .failed: suffixMarker = " failed"
      case .skipped: suffixMarker = " skipped"
      }
      guard let markerRange = rest.range(of: suffixMarker) else { return nil }
      testName = String(rest[..<markerRange.lowerBound]).trimmingCharacters(in: .whitespaces)
      guard !testName.isEmpty else { return nil }
      trailing = String(rest[rest.index(after: markerRange.lowerBound)...])
        .trimmingCharacters(in: .whitespaces)
    }

    switch outcome {
    case .passed:
      guard trailing.hasPrefix("passed") else { return nil }
      return (testName, .passed, nil)
    case .failed:
      guard trailing.hasPrefix("failed") else { return nil }
      return (testName, .failed, trailing)
    case .skipped:
      guard trailing.hasPrefix("skipped") else { return nil }
      return (testName, .skipped, trailing)
    }
  }

  private static func parseSwiftTestingIssue(
    _ line: String
  ) -> (testName: String, file: String?, line: Int?, message: String)? {
    guard let markerRange = line.range(of: "recorded an issue at ") else {
      return nil
    }

    // Extract test name if present before `recorded an issue at ` (quoted or unquoted function name)
    var testName = "Swift Testing"
    if let firstQuote = line.firstIndex(of: "\""),
      firstQuote < markerRange.lowerBound
    {
      let afterFirst = line.index(after: firstQuote)
      if let secondQuote = line[afterFirst..<markerRange.lowerBound].firstIndex(of: "\"") {
        testName = String(line[afterFirst..<secondQuote])
      }
    } else if let testPrefixRange = line.range(of: "Test "),
      testPrefixRange.upperBound < markerRange.lowerBound
    {
      let rawName = String(line[testPrefixRange.upperBound..<markerRange.lowerBound])
        .trimmingCharacters(in: .whitespaces)
      if !rawName.isEmpty {
        testName = rawName
      }
    }

    let afterAt = String(line[markerRange.upperBound...])
    // Format: <file>:<line>:<col>: <message> OR <file>:<line>: <message>
    let (file, lineNum, message) = parseLocationAndMessage(afterAt)
    return (testName, file, lineNum, message)
  }

  private static func parseLocationAndMessage(_ text: String) -> (String?, Int?, String) {
    // Split on ": " to separate location from message
    if let sep = text.range(of: ": ") {
      let loc = String(text[..<sep.lowerBound])
      let msg = String(text[sep.upperBound...]).trimmingCharacters(in: .whitespaces)
      let parts = loc.split(separator: ":", omittingEmptySubsequences: false)
      if parts.count >= 3,
        Int(parts[parts.count - 1]) != nil,
        let lineNum = Int(parts[parts.count - 2])
      {
        let file = parts.dropLast(2).joined(separator: ":")
        return (file, lineNum, msg)
      } else if parts.count >= 2, let lineNum = Int(parts[parts.count - 1]) {
        let file = parts.dropLast(1).joined(separator: ":")
        return (file, lineNum, msg)
      }
      return (loc, nil, msg)
    }

    // No ": " separator — e.g., "recorded an issue at Foo.swift:42"
    let parts = text.split(separator: ":", omittingEmptySubsequences: false)
    if parts.count >= 2, let lineNum = Int(parts[parts.count - 1]) {
      let file = parts.dropLast(1).joined(separator: ":")
      return (file, lineNum, "Recorded an issue")
    }
    return (nil, nil, text)
  }
}
