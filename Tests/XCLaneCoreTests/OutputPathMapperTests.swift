import Testing
@testable import XCLaneCore

@Suite("OutputPathMapper")
struct OutputPathMapperTests {
    @Test("maps slotSrc to worktree when target file exists and preserves slot-only files")
    func mapsExistingAndPreservesGenerated() {
        let existingFiles: Set<String> = [
            "/Users/dev/worktree/Sources/App.swift",
            "/Users/dev/worktree/Sources/Helper.swift",
        ]
        let mapper = OutputPathMapper(
            slotSrc: "/Users/dev/xclane/slots/1/src",
            worktree: "/Users/dev/worktree",
            fileExists: { existingFiles.contains($0) }
        )

        let mappedError = mapper.mapLine(
            "/Users/dev/xclane/slots/1/src/Sources/App.swift:42:10: error: missing return"
        )
        #expect(mappedError == "/Users/dev/worktree/Sources/App.swift:42:10: error: missing return")

        let generatedError = mapper.mapLine(
            "/Users/dev/xclane/slots/1/src/Generated/Strings.swift:10:1: warning: unused"
        )
        #expect(generatedError == "/Users/dev/xclane/slots/1/src/Generated/Strings.swift:10:1: warning: unused")
    }

    @Test("handles /private/var and /var aliases transparently")
    func handlesPrivateAlias() {
        let existingFiles: Set<String> = [
            "/worktree/Sources/Model.swift",
        ]

        let mapperFromVar = OutputPathMapper(
            slotSrc: "/var/folders/ab/slot1/src",
            worktree: "/worktree",
            fileExists: { existingFiles.contains($0) }
        )
        #expect(
            mapperFromVar.mapLine("/private/var/folders/ab/slot1/src/Sources/Model.swift:5:1: warning: test")
                == "/worktree/Sources/Model.swift:5:1: warning: test"
        )

        let mapperFromPrivate = OutputPathMapper(
            slotSrc: "/private/tmp/slot1/src",
            worktree: "/worktree",
            fileExists: { existingFiles.contains($0) }
        )
        #expect(
            mapperFromPrivate.mapLine("/tmp/slot1/src/Sources/Model.swift:5:1: warning: test")
                == "/worktree/Sources/Model.swift:5:1: warning: test"
        )
    }

    @Test("handles multiple paths on one line and ignores sibling directory prefixes")
    func multiplePathsAndSiblingPrefix() {
        let existingFiles: Set<String> = [
            "/wt/A.swift",
        ]
        let mapper = OutputPathMapper(
            slotSrc: "/slots/1/src",
            worktree: "/wt",
            fileExists: { existingFiles.contains($0) }
        )

        let mixed = mapper.mapLine(
            "comparing /slots/1/src/A.swift and /slots/1/src/Gen.swift"
        )
        #expect(mixed == "comparing /wt/A.swift and /slots/1/src/Gen.swift")

        let sibling = mapper.mapLine("/slots/1/src2/A.swift:1:1: error: nope")
        #expect(sibling == "/slots/1/src2/A.swift:1:1: error: nope")
    }

    @Test("maps paths containing backslash-escaped spaces")
    func mapsShellEscapedSpaces() {
        let existingFiles: Set<String> = [
            "/wt/MyAppWatch Watch App/ContentView.swift",
        ]
        let mapper = OutputPathMapper(
            slotSrc: "/slots/2/src",
            worktree: "/wt",
            fileExists: { existingFiles.contains($0) }
        )

        let direct = mapper.mapLine(#"/slots/2/src/MyAppWatch\ Watch\ App/ContentView.swift:12:5: warning: test"#)
        #expect(direct == #"/wt/MyAppWatch\ Watch\ App/ContentView.swift:12:5: warning: test"#)

        let trailing = mapper.mapLine(#"compiling /slots/2/src/MyAppWatch\ Watch\ App/ContentView.swift in target Watch"#)
        #expect(trailing == #"compiling /wt/MyAppWatch\ Watch\ App/ContentView.swift in target Watch"#)
    }
}
