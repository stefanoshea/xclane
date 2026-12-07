import Foundation

/// Incremental, line-buffered parser for streaming `xcodebuild` stdout/stderr chunks
/// into concise, throttled progress messages suitable for `notifications/progress`
/// and background job `recentStatus` feeds.
public final class XcodeBuildProgressParser: @unchecked Sendable {
    public enum Stream: Sendable {
        case stdout
        case stderr
    }

    private let lock = NSLock()
    private let minEmitInterval: Duration
    private let onUpdate: @Sendable (String) -> Void

    private var stdoutBuffer = Data()
    private var stderrBuffer = Data()
    private var lastThrottledEmitAt: ContinuousClock.Instant? = nil
    private var compiledFiles = Set<String>()
    private var testsPassed = 0
    private var testsFailed = 0
    private var emittedErrors = 0
    private var lastTargetName: String? = nil

    public init(
        minEmitInterval: Duration = .milliseconds(1500),
        onUpdate: @escaping @Sendable (String) -> Void
    ) {
        self.minEmitInterval = minEmitInterval
        self.onUpdate = onUpdate
    }

    /// Feeds raw stdout/stderr bytes into the stream-specific buffer, extracting complete lines.
    public func feed(_ data: Data, stream: Stream = .stdout) {
        guard !data.isEmpty else { return }
        var linesToProcess: [String] = []

        lock.lock()
        switch stream {
        case .stdout:
            linesToProcess = Self.extractCompleteLines(from: &stdoutBuffer, appending: data)
        case .stderr:
            linesToProcess = Self.extractCompleteLines(from: &stderrBuffer, appending: data)
        }
        lock.unlock()

        for line in linesToProcess {
            processLine(line)
        }
    }

    /// Flushes any trailing partial lines remaining in stdout and stderr buffers.
    public func finish() {
        var remainingLines: [String] = []
        lock.lock()
        if let s = Self.flushRemainingLine(from: &stdoutBuffer) {
            remainingLines.append(s)
        }
        if let s = Self.flushRemainingLine(from: &stderrBuffer) {
            remainingLines.append(s)
        }
        lock.unlock()

        for line in remainingLines where !line.isEmpty {
            processLine(line)
        }
    }

    private static func extractCompleteLines(from buffer: inout Data, appending data: Data) -> [String] {
        buffer.append(data)
        var lines: [String] = []
        let newline: UInt8 = 0x0A
        var start = buffer.startIndex
        while let nl = buffer[start...].firstIndex(of: newline) {
            var slice = buffer[start..<nl]
            if slice.last == 0x0D {
                slice = slice.dropLast()
            }
            lines.append(String(decoding: slice, as: UTF8.self))
            start = buffer.index(after: nl)
        }
        if start > buffer.startIndex {
            buffer.removeSubrange(buffer.startIndex..<start)
        }
        return lines
    }

    private static func flushRemainingLine(from buffer: inout Data) -> String? {
        guard !buffer.isEmpty else { return nil }
        var slice = buffer[...]
        if slice.last == 0x0D {
            slice = slice.dropLast()
        }
        let line = String(decoding: slice, as: UTF8.self)
        buffer.removeAll(keepingCapacity: false)
        return line
    }

    private func processLine(_ rawLine: String) {
        let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { return }

        var immediateMessage: String? = nil
        var throttledMessage: String? = nil

        lock.lock()
        if line == "** BUILD SUCCEEDED **" {
            immediateMessage = "Build succeeded"
        } else if line == "** BUILD FAILED **" {
            immediateMessage = "Build failed"
        } else if line == "** TEST SUCCEEDED **" {
            immediateMessage = "Tests succeeded (\(testsPassed) passed, \(testsFailed) failed)"
        } else if line == "** TEST FAILED **" {
            immediateMessage = "Tests failed (\(testsPassed) passed, \(testsFailed) failed)"
        } else if line == "** ARCHIVE SUCCEEDED **" {
            immediateMessage = "Archive succeeded"
        } else if line == "** ARCHIVE FAILED **" {
            immediateMessage = "Archive failed"
        } else if let target = Self.parseBuildTarget(line), target != lastTargetName {
            lastTargetName = target
            immediateMessage = "Building target \(target)"
        } else if let suite = Self.parseTestSuiteStarted(line) {
            immediateMessage = "Running suite \(suite)"
        } else if let errorInfo = Self.parseCompilerError(line), emittedErrors < 5 {
            emittedErrors += 1
            immediateMessage = "Error in \(errorInfo)"
        } else if let failedTest = Self.parseFailedTest(line) {
            testsFailed += 1
            immediateMessage = "Test failed: \(failedTest) (\(testsPassed) passed, \(testsFailed) failed)"
        } else if Self.isPassedTest(line) {
            testsPassed += 1
            throttledMessage = "Tests: \(testsPassed) passed, \(testsFailed) failed"
        } else if let fileBasename = Self.parseCompiledFile(line) {
            compiledFiles.insert(fileBasename)
            throttledMessage = "Compiling \(fileBasename) (\(compiledFiles.count) file\(compiledFiles.count == 1 ? "" : "s"))"
        } else if let linked = Self.parseActionTarget(line, prefix: "Ld ") {
            throttledMessage = "Linking \(linked)"
        } else if let signed = Self.parseActionTarget(line, prefix: "CodeSign ") {
            throttledMessage = "Signing \(signed)"
        }

        let messageToEmit: String?
        if let immediate = immediateMessage {
            lastThrottledEmitAt = nil
            messageToEmit = immediate
        } else if let throttled = throttledMessage {
            let now = ContinuousClock.now
            if let last = lastThrottledEmitAt, (now - last) < minEmitInterval {
                messageToEmit = nil
            } else {
                lastThrottledEmitAt = now
                messageToEmit = throttled
            }
        } else {
            messageToEmit = nil
        }
        lock.unlock()

        if let messageToEmit {
            onUpdate(messageToEmit)
        }
    }

    private static func parseBuildTarget(_ line: String) -> String? {
        if line.hasPrefix("=== BUILD TARGET ") {
            let rest = line.dropFirst("=== BUILD TARGET ".count)
            if let range = rest.range(of: " OF PROJECT ") {
                let target = String(rest[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
                return target.isEmpty ? nil : target
            }
        }
        if line.hasPrefix("Build target ") {
            let rest = line.dropFirst("Build target ".count)
            if let firstWord = rest.split(separator: " ", maxSplits: 1).first {
                let target = String(firstWord).trimmingCharacters(in: .whitespaces)
                return target.isEmpty ? nil : target
            }
        }
        return nil
    }

    private static func parseTestSuiteStarted(_ line: String) -> String? {
        guard line.hasPrefix("Test Suite '"), line.contains("' started") else { return nil }
        let rest = line.dropFirst("Test Suite '".count)
        guard let endQuote = rest.firstIndex(of: "'") else { return nil }
        let name = String(rest[..<endQuote])
        guard !name.isEmpty, name != "All tests", !name.hasSuffix(".xctest") else { return nil }
        return name
    }

    private static func parseCompilerError(_ line: String) -> String? {
        guard let marker = line.range(of: ": error: ") else { return nil }
        let prefix = String(line[..<marker.lowerBound])
        let message = String(line[marker.upperBound...]).trimmingCharacters(in: .whitespaces)
        let parts = prefix.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count >= 2 else { return nil }
        // Support <file>:<line>:<col> or <file>:<line>
        let lineNum: String
        let pathPart: String
        if parts.count >= 3, Int(parts[parts.count - 1]) != nil, Int(parts[parts.count - 2]) != nil {
            lineNum = String(parts[parts.count - 2])
            pathPart = parts[0..<(parts.count - 2)].joined(separator: ":")
        } else if Int(parts[parts.count - 1]) != nil {
            lineNum = String(parts[parts.count - 1])
            pathPart = parts[0..<(parts.count - 1)].joined(separator: ":")
        } else {
            return nil
        }
        let base = URL(fileURLWithPath: pathPart).lastPathComponent
        guard !base.isEmpty else { return nil }
        let shortMsg = message.count > 120 ? String(message.prefix(117)) + "..." : message
        return "\(base):\(lineNum): \(shortMsg)"
    }

    private static func parseFailedTest(_ line: String) -> String? {
        if line.hasPrefix("Test Case '"), line.contains("' failed") {
            let rest = line.dropFirst("Test Case '".count)
            guard let endQuote = rest.firstIndex(of: "'") else { return nil }
            let raw = String(rest[..<endQuote])
            return raw.isEmpty ? nil : raw
        }
        if line.hasPrefix("✘ Test ") {
            let rest = line.dropFirst("✘ Test ".count)
            if let range = rest.range(of: " failed after ") {
                let name = String(rest[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
                return name.isEmpty ? nil : name
            }
            return String(rest)
        }
        return nil
    }

    private static func isPassedTest(_ line: String) -> Bool {
        if line.hasPrefix("Test Case '"), line.contains("' passed") {
            return true
        }
        if line.hasPrefix("✔ Test "), line.contains(" passed after ") {
            return true
        }
        return false
    }

    private static func parseCompiledFile(_ line: String) -> String? {
        let prefixes = ["CompileSwift ", "SwiftCompile ", "CompileC "]
        guard prefixes.contains(where: { line.hasPrefix($0) }) else { return nil }
        for token in line.split(separator: " ").reversed() {
            let s = String(token)
            if s.hasSuffix(".swift") || s.hasSuffix(".m") || s.hasSuffix(".mm")
                || s.hasSuffix(".c") || s.hasSuffix(".cpp") || s.hasSuffix(".cc")
            {
                let base = URL(fileURLWithPath: s).lastPathComponent
                if !base.isEmpty {
                    return base
                }
            }
        }
        return nil
    }

    private static func parseActionTarget(_ line: String, prefix: String) -> String? {
        guard line.hasPrefix(prefix) else { return nil }
        let rest = line.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
        guard let firstToken = rest.split(separator: " ", maxSplits: 1).first else { return nil }
        let base = URL(fileURLWithPath: String(firstToken)).lastPathComponent
        return base.isEmpty ? nil : base
    }
}
