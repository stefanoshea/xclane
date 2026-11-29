import Testing
@testable import XCLaneCore

@Suite("DiagnosticParser")
struct DiagnosticParserTests {
    @Test("parses Swift and Clang errors, warnings, deduplicates, and counts SwiftCompile")
    func compilerDiagnosticsAndCompileCount() {
        let log = """
        SwiftCompile normal arm64 Compiling\\ Foo.swift /repo/Sources/Foo.swift
        SwiftCompile normal arm64 Compiling\\ Bar.swift /repo/Sources/Bar.swift
        /repo/Sources/Foo.swift:42:10: error: cannot find 'missingVar' in scope
        /repo/Sources/Foo.swift:42:10: error: cannot find 'missingVar' in scope
        /repo/Sources/Bar.swift:12:5: warning: variable 'x' was never used
        /repo/Sources/Baz.m:99: error: use of undeclared identifier 'foo'
        """

        let parsed = DiagnosticParser.parse(output: log)
        #expect(parsed.compiledSwiftFiles == 2)
        #expect(parsed.errors.count == 2)
        #expect(parsed.warnings.count == 1)
        #expect(parsed.tests == nil)

        #expect(parsed.errors[0] == BuildDiagnostic(
            severity: .error,
            file: "/repo/Sources/Foo.swift",
            line: 42,
            column: 10,
            message: "cannot find 'missingVar' in scope"
        ))
        #expect(parsed.errors[1] == BuildDiagnostic(
            severity: .error,
            file: "/repo/Sources/Baz.m",
            line: 99,
            column: nil,
            message: "use of undeclared identifier 'foo'"
        ))
        #expect(parsed.warnings[0] == BuildDiagnostic(
            severity: .warning,
            file: "/repo/Sources/Bar.swift",
            line: 12,
            column: 5,
            message: "variable 'x' was never used"
        ))
    }

    @Test("parses linker errors and xcodebuild errors")
    func linkerAndXcodebuildErrors() {
        let log = """
        xcodebuild: error: Scheme 'Missing' is not currently configured for the test action.
        ld: error: duplicate symbol '_main'
        Undefined symbols for architecture arm64:
          "_missingSymbol", referenced from:
              _main in main.o
        """

        let parsed = DiagnosticParser.parse(output: log)
        #expect(parsed.errors.count == 3)
        #expect(parsed.errors[0].message.contains("Scheme 'Missing'"))
        #expect(parsed.errors[1].message.contains("duplicate symbol '_main'"))
        #expect(parsed.errors[2].message.contains("Undefined symbols for architecture arm64:"))
        #expect(parsed.errors[2].message.contains("\"_missingSymbol\""))
    }

    @Test("parses XCTest passed, failed, skipped, and failure locations")
    func xcTestOutput() throws {
        let log = """
        Test Case '-[AppTests.MathTests testAdd]' passed (0.001 seconds).
        /repo/Tests/MathTests.swift:28: error: -[AppTests.MathTests testSubtract] : XCTAssertEqual failed: ("3") is not equal to ("4")
        Test Case '-[AppTests.MathTests testSubtract]' failed (0.002 seconds).
        Test Case '-[AppTests.MathTests testSkipped]' skipped (0.000 seconds).
        """

        let parsed = DiagnosticParser.parse(output: log)
        let tests = try #require(parsed.tests)
        #expect(tests.passed == 1)
        #expect(tests.failed == 1)
        #expect(tests.skipped == 1)
        #expect(tests.failures.count == 1)
        #expect(tests.failures.first == TestFailure(
            testName: "-[AppTests.MathTests testSubtract]",
            file: "/repo/Tests/MathTests.swift",
            line: 28,
            message: #"XCTAssertEqual failed: ("3") is not equal to ("4")"#
        ))
        // XCTest assertion should not pollute compiler errors
        #expect(parsed.errors.isEmpty)
    }

    @Test("deduplicates Xcode 27 dual SwiftCompile lines, multi-arch jobs, and ignores batch headers")
    func deduplicatesXcode27SwiftCompileLines() {
        let log = """
        SwiftCompile normal x86_64 (in target 'BenchApp' from project 'BenchApp')
        SwiftCompile normal arm64 (in target 'BenchApp' from project 'BenchApp')
        SwiftCompile normal x86_64 Compiling\\ Module000.swift /slots/1/src/BenchApp/Module000.swift (in target 'BenchApp' from project 'BenchApp')
        SwiftCompile normal x86_64 /slots/1/src/BenchApp/Module000.swift (in target 'BenchApp' from project 'BenchApp')
        SwiftCompile normal arm64 Compiling\\ Module000.swift /slots/1/src/BenchApp/Module000.swift (in target 'BenchApp' from project 'BenchApp')
        SwiftCompile normal arm64 /slots/1/src/BenchApp/Module000.swift (in target 'BenchApp' from project 'BenchApp')
        SwiftCompile normal arm64 Compiling\\ Registry.swift /slots/1/src/BenchApp/Registry.swift (in target 'BenchApp' from project 'BenchApp')
        SwiftCompile normal arm64 /slots/1/src/BenchApp/Registry.swift (in target 'BenchApp' from project 'BenchApp')
        """

        let parsed = DiagnosticParser.parse(output: log)
        #expect(parsed.compiledSwiftFiles == 2)
    }

    @Test("parses Swift Testing passed, failed, skipped, and recorded issues")
    func swiftTestingOutput() throws {
        let log = """
        ✔ Test "adds numbers" passed after 0.001 seconds.
        ✔ Test swiftTestingPasses() passed after 0.002 seconds.
        ✘ Test "subtracts numbers" recorded an issue at /repo/Tests/CalcTests.swift:55:9: Expectation failed: (result → 3) == 4
        ✘ Test "subtracts numbers" failed after 0.003 seconds with 1 issue.
        ✘ Test unquotedFail() recorded an issue at /repo/Tests/CalcTests.swift:62:5: Expectation failed: false
        ✘ Test unquotedFail() failed after 0.001 seconds with 1 issue.
        ◇ Test "disabled case" skipped
        ✔ Test run with 2 tests in 1 suite passed after 0.007 seconds.
        BenchApp (54762) encountered an error (The test runner crashed before establishing connection: BenchApp)
        """

        let parsed = DiagnosticParser.parse(output: log)
        #expect(parsed.errors.count == 1)
        #expect(parsed.errors[0].message.contains("encountered an error"))
        let tests = try #require(parsed.tests)
        #expect(tests.passed == 2)
        #expect(tests.failed == 2)
        #expect(tests.skipped == 1)
        #expect(tests.failures.count == 2)
        #expect(tests.failures[0] == TestFailure(
            testName: "subtracts numbers",
            file: "/repo/Tests/CalcTests.swift",
            line: 55,
            message: "Expectation failed: (result → 3) == 4"
        ))
        #expect(tests.failures[1] == TestFailure(
            testName: "unquotedFail()",
            file: "/repo/Tests/CalcTests.swift",
            line: 62,
            message: "Expectation failed: false"
        ))
    }

    @Test("captures macro/CAS DecodingError lines into cacheWarnings without polluting build errors")
    func parsesCacheWarningsSeparately() {
        let log = """
        Internal Error: DecodingError.dataCorrupted(Swift.DecodingError.Context(codingPath: [], debugDescription: "Corrupted JSON", underlyingError: nil)): unexpected end of file
        Internal Error: DecodingError.dataCorrupted(Swift.DecodingError.Context(codingPath: [], debugDescription: "Corrupted JSON", underlyingError: nil)): unexpected end of file
        SwiftCompile normal arm64 Compiling\\ MacroClient.swift /repo/Sources/MacroClient.swift
        """

        let parsed = DiagnosticParser.parse(output: log)
        #expect(parsed.errors.isEmpty)
        #expect(parsed.cacheWarnings.count == 1)
        #expect(parsed.cacheWarnings[0].contains("DecodingError.dataCorrupted"))
        #expect(parsed.compiledSwiftFiles == 1)
    }

    @Test("StreamAccumulator matches parse(output:) including Undefined symbols lookahead")
    func streamAccumulatorMatchesParse() {
        let log = """
        SwiftCompile normal arm64 Compiling\\ A.swift /repo/A.swift
        Undefined symbols for architecture arm64:
          "_missingSymbol", referenced from:
        /repo/A.swift:42:5: warning: unused variable
        Test Case '-[MyTests testAlpha]' passed (0.001 seconds).
        """
        let fromBatch = DiagnosticParser.parse(output: log)
        let acc = DiagnosticParser.StreamAccumulator()
        log.enumerateLines { line, _ in acc.consume(line: line) }
        let fromStream = acc.finish()
        #expect(fromStream == fromBatch)
        #expect(fromStream.compiledSwiftFiles == 1)
        #expect(fromStream.warnings.count == 1)
        #expect(fromStream.errors.count == 1)
        #expect(fromStream.errors[0].message.contains("\"_missingSymbol\""))
    }
}
