import Foundation
import Testing
@testable import XCLaneCore

@Suite("Security Hardening")
struct SecurityTests {
    private func makeTempDir(_ label: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("xclane-sec-\(label)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("XcodeGUIWatcher rejects path-traversal lease IDs on acquire and release")
    func guiLeaseRejectsPathTraversal() throws {
        let root = try makeTempDir("gui-lease")
        defer { try? FileManager.default.removeItem(at: root) }

        let sentinel = root.appendingPathComponent("sentinel.json")
        try Data("keep".utf8).write(to: sentinel)

        let badIDs = ["", ".", "..", "../sentinel", "a/b", "dir\\escape", "..%2f", String(repeating: "a", count: 129)]
        for bad in badIDs {
            do {
                _ = try XcodeGUIWatcher.acquireLease(root: root.path, reason: "test", id: bad)
                Issue.record("Expected acquireLease to reject id '\(bad)'")
            } catch {
                #expect(error.code == .usageError)
            }

            do {
                _ = try XcodeGUIWatcher.releaseLease(root: root.path, id: bad)
                Issue.record("Expected releaseLease to reject id '\(bad)'")
            } catch {
                #expect(error.code == .usageError)
            }
        }

        #expect(try String(contentsOf: sentinel, encoding: .utf8) == "keep")
    }

    @Test("SimulatorPool rejects traversal UDIDs and XcodeBuildArgs ignores malformed id=")
    func simulatorUDIDValidation() async throws {
        let root = try makeTempDir("sim-udid")
        defer { try? FileManager.default.removeItem(at: root) }

        let pool = SimulatorPool(root: root.path)
        for bad in ["", "../evil", "a/b", "udid.with.dots", String(repeating: "X", count: 65)] {
            do {
                _ = try await pool.leaseExplicit(udid: bad, waitSeconds: 0)
                Issue.record("Expected leaseExplicit to reject UDID '\(bad)'")
            } catch {
                #expect(error.code == .usageError)
            }
        }

        let rewritten = XcodeBuildArgs.rewrite(
            args: ["-destination", "platform=iOS Simulator,id=../../etc/passwd", "test"],
            cwd: "/repo/wt",
            worktree: "/repo/wt",
            slotSrc: "/slots/1/src",
            slotDerivedData: "/slots/1/DerivedData"
        )
        #expect(rewritten.explicitSimulatorUDID == nil)
    }

    @Test("EnvSanitizer stores salted/hashed snapshot with 0600 permissions instead of plaintext secrets")
    func envSanitizerDoesNotPersistPlaintextSecrets() throws {
        let dir = try makeTempDir("env-sec")
        defer { try? FileManager.default.removeItem(at: dir) }

        let statePath = dir.appendingPathComponent(".last-env.json").path
        let secret = "super-secret-token-value-998877"
        let env1 = [
            "PATH": "/usr/bin:/bin",
            "AWS_SECRET_ACCESS_KEY": secret,
        ]

        let first = EnvSanitizer.diffFromLast(sanitizedEnv: env1, statePath: statePath, recordCurrent: true)
        #expect(first.isClean)

        let rawContent = try String(contentsOfFile: statePath, encoding: .utf8)
        #expect(!rawContent.contains(secret))
        #expect(rawContent.contains("AWS_SECRET_ACCESS_KEY"))

        let attrs = try FileManager.default.attributesOfItem(atPath: statePath)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(perms == 0o600)

        let second = EnvSanitizer.diffFromLast(sanitizedEnv: env1, statePath: statePath, recordCurrent: false)
        #expect(second.isClean)

        var rotated = env1
        rotated["AWS_SECRET_ACCESS_KEY"] = "rotated-secret-value"
        let third = EnvSanitizer.diffFromLast(sanitizedEnv: rotated, statePath: statePath, recordCurrent: false)
        #expect(third.changedKeys == ["AWS_SECRET_ACCESS_KEY"])
    }

    @Test("WorktreeMirror validates relative paths and blocks symlink parent escape on writeBack")
    func worktreeMirrorBlocksSymlinkParentEscape() throws {
        let root = try makeTempDir("mirror-sec")
        defer { try? FileManager.default.removeItem(at: root) }

        #expect(!WorktreeMirror.isSafeRelativePath(""))
        #expect(!WorktreeMirror.isSafeRelativePath("/etc/passwd"))
        #expect(!WorktreeMirror.isSafeRelativePath("../escape.swift"))
        #expect(!WorktreeMirror.isSafeRelativePath("a/../b.swift"))
        #expect(!WorktreeMirror.isSafeRelativePath("a/./b.swift"))
        #expect(!WorktreeMirror.isSafeRelativePath("a\0b.swift"))
        #expect(WorktreeMirror.isSafeRelativePath("Sources/App/Main.swift"))

        let outsideDir = root.appendingPathComponent("outside")
        let slotSrc = root.appendingPathComponent("slot-src")
        let worktree = root.appendingPathComponent("wt")
        try FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: slotSrc.appendingPathComponent("linkdir"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: worktree, withIntermediateDirectories: true)

        // Create symlink inside worktree pointing outside worktree
        try FileManager.default.createSymbolicLink(
            atPath: worktree.appendingPathComponent("linkdir").path,
            withDestinationPath: outsideDir.path
        )

        // Initialize git in slotSrc so listUntracked discovers linkdir/pwned.txt
        _ = try ProcessRunner.runSync(executable: "git", arguments: ["init"], cwd: slotSrc.path)
        // Create file inside slotSrc under linkdir/
        try Data("pwned".utf8).write(to: slotSrc.appendingPathComponent("linkdir/pwned.txt"))

        var files: [String: MirroredFileState] = [:]
        let wb = try WorktreeMirror.writeBack(
            slotSrc: slotSrc.path,
            worktree: worktree.path,
            files: &files,
            terminatedBySignal: nil
        )

        #expect(wb.conflicts.contains("linkdir/pwned.txt"))
        #expect(wb.returned.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: outsideDir.appendingPathComponent("pwned.txt").path))
    }

    @Test("PrepareRunner confines output snapshots/restoreMtimes inside slotSrc")
    func prepareRunnerConfinesOutputs() throws {
        let root = try makeTempDir("prepare-sec")
        defer { try? FileManager.default.removeItem(at: root) }

        let slotSrc = root.appendingPathComponent("slot-src")
        let outsideFile = root.appendingPathComponent("outside.txt")
        try FileManager.default.createDirectory(at: slotSrc, withIntermediateDirectories: true)
        try Data("v1".utf8).write(to: slotSrc.appendingPathComponent("input.txt"))
        try Data("outside".utf8).write(to: outsideFile)
        WorktreeMirror.setMtime(at: outsideFile.path, mtimeNs: 1_600_000_000_000_000_000)

        let config = ProjectConfig(
            prepare: [
                PrepareStepConfig(
                    name: "escape-check",
                    run: ["/bin/sh", "-c", "echo updated > ../outside.txt && touch generated.txt"],
                    inputs: ["input.txt"],
                    outputs: ["../outside.txt", outsideFile.path, "generated.txt"]
                )
            ]
        )

        var state = SlotState()
        let result = try PrepareRunner.runIfNeeded(
            slotSrc: slotSrc.path,
            projectConfig: config,
            env: ProcessInfo.processInfo.environment,
            state: &state
        )

        #expect(result.executed == ["escape-check"])
        // Because ../outside.txt & absolute path are excluded from output snapshots, mtime was NOT restored to 1_600_000_000_000_000_000
        let statAfter = try #require(WorktreeMirror.statFile(at: outsideFile.path))
        #expect(statAfter.mtimeNs != 1_600_000_000_000_000_000)
    }
}
