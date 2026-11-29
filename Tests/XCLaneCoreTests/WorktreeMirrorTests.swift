import Foundation
import Testing
@testable import XCLaneCore

@Suite("GitClient and WorktreeMirror", .serialized)
struct WorktreeMirrorTests {
    private func makeTempDir(_ label: String) throws -> String {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("xclane-mirror-tests-\(label)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return URL(fileURLWithPath: dir.path).resolvingSymlinksInPath().path
    }

    private func git(_ args: [String], in cwd: String) throws -> String {
        let out = try ProcessRunner.runSync(
            executable: "git",
            arguments: args,
            cwd: cwd,
            env: EnvSanitizer.stripGitRepoVars(ProcessInfo.processInfo.environment)
        )
        #expect(out.exitCode == 0, "git \(args.joined(separator: " ")) failed: \(out.stderr)")
        return out.stdout
    }

    private func initRepo(at path: String) throws -> String {
        _ = try git(["init", "-b", "main"], in: path)
        _ = try git(["config", "user.email", "test@xclane.local"], in: path)
        _ = try git(["config", "user.name", "XCLane Test"], in: path)
        try "*.xcconfig\nDerivedData/\n".write(toFile: "\(path)/.gitignore", atomically: true, encoding: .utf8)
        try "let a = 1\n".write(toFile: "\(path)/A.swift", atomically: true, encoding: .utf8)
        try "let b = 2\n".write(toFile: "\(path)/B.swift", atomically: true, encoding: .utf8)
        _ = try git(["add", "."], in: path)
        _ = try git(["commit", "-m", "initial"], in: path)
        return try GitClient.headCommit(in: path)
    }

    @Test("3-tier syncInto (stat hit, cross-worktree OID hit, dirty/untracked/ignored/symlink)")
    func threeTierSyncAndSpecialCases() throws {
        let base = try makeTempDir("sync")
        defer { try? FileManager.default.removeItem(atPath: base) }

        let repoPath = "\(base)/repo"
        let wt2Path = "\(base)/wt2"
        let slotSrc = "\(base)/slots/1/src"
        let root = "\(base)/xclane-home"
        try FileManager.default.createDirectory(atPath: repoPath, withIntermediateDirectories: true)

        let head = try initRepo(at: repoPath)

        // Resolve repo identity
        let identity = try GitClient.resolveRepo(from: repoPath, root: root)
        #expect(identity.worktree == repoPath)
        #expect(identity.main == repoPath)

        // Create second worktree at same commit
        _ = try git(["worktree", "add", "-b", "feature", wt2Path, head], in: repoPath)
        let wt2Identity = try GitClient.resolveRepo(from: wt2Path, root: root)
        #expect(wt2Identity.main == repoPath)
        #expect(wt2Identity.dir == identity.dir)

        // Ensure locked detached slot worktree
        try GitClient.ensureDetachedWorktree(repoWorktree: repoPath, slotSrc: slotSrc, head: head)
        let worktreeList = try git(["worktree", "list", "--porcelain"], in: repoPath)
        #expect(worktreeList.contains("locked"))

        // Initial sync from repoPath
        var files: [String: MirroredFileState] = [:]
        let res1 = try WorktreeMirror.syncInto(
            worktree: repoPath,
            head: head,
            slotSrc: slotSrc,
            files: &files,
            includeIgnored: ["*.xcconfig"],
            sameWorktree: false
        )
        // Cold detached worktree already has identical bytes for .gitignore, A.swift, B.swift
        #expect(res1.skippedContentMatch == 3)
        #expect(files["A.swift"]?.gitOID != nil)

        // Tier 1: same-worktree stat hit
        let res2 = try WorktreeMirror.syncInto(
            worktree: repoPath,
            head: head,
            slotSrc: slotSrc,
            files: &files,
            includeIgnored: ["*.xcconfig"],
            sameWorktree: true
        )
        #expect(res2.skippedStatHit == 3)
        #expect(res2.copied == 0)

        // Tier 2: cross-worktree clean tracked Git blob OID hit
        let res3 = try WorktreeMirror.syncInto(
            worktree: wt2Path,
            head: head,
            slotSrc: slotSrc,
            files: &files,
            includeIgnored: ["*.xcconfig"],
            sameWorktree: false
        )
        #expect(res3.skippedOIDHit == 3)
        #expect(res3.copied == 0)

        // Tier 3: dirty file + untracked + ignored (*.xcconfig) + NEVER_MIRRORED + .xclane-products + symlink
        let prevMtime = try #require(files["A.swift"]?.dst.mtimeNs)
        try "let a = 999\n".write(toFile: "\(wt2Path)/A.swift", atomically: true, encoding: .utf8)
        try "let u = 1\n".write(toFile: "\(wt2Path)/Untracked.swift", atomically: true, encoding: .utf8)
        try "FOO = BAR\n".write(toFile: "\(wt2Path)/Local.xcconfig", atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(atPath: "\(wt2Path)/DerivedData", withIntermediateDirectories: true)
        try "SKIP = YES\n".write(toFile: "\(wt2Path)/DerivedData/Ignored.xcconfig", atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(atPath: "\(wt2Path)/Out", withIntermediateDirectories: true)
        try "".write(toFile: "\(wt2Path)/Out/\(WorktreeMirror.productsMarker)", atomically: true, encoding: .utf8)
        try "bin".write(toFile: "\(wt2Path)/Out/App.bin", atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(atPath: "\(wt2Path)/LinkToB.swift", withDestinationPath: "B.swift")

        let res4 = try WorktreeMirror.syncInto(
            worktree: wt2Path,
            head: head,
            slotSrc: slotSrc,
            files: &files,
            includeIgnored: ["*.xcconfig"],
            sameWorktree: false
        )
        #expect(res4.copied == 4) // A.swift, Untracked.swift, Local.xcconfig, LinkToB.swift
        #expect(try String(contentsOfFile: "\(slotSrc)/A.swift", encoding: .utf8) == "let a = 999\n")
        #expect(try String(contentsOfFile: "\(slotSrc)/Untracked.swift", encoding: .utf8) == "let u = 1\n")
        #expect(try String(contentsOfFile: "\(slotSrc)/Local.xcconfig", encoding: .utf8) == "FOO = BAR\n")
        #expect(!FileManager.default.fileExists(atPath: "\(slotSrc)/DerivedData/Ignored.xcconfig"))
        #expect(!FileManager.default.fileExists(atPath: "\(slotSrc)/Out/App.bin"))
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: "\(slotSrc)/LinkToB.swift") == "B.swift")

        let newMtime = try #require(files["A.swift"]?.dst.mtimeNs)
        #expect(newMtime >= prevMtime + 10_000_000)
    }

    @Test("writeBack copies back new/modified, propagates deletions, detects conflicts, skips on signal")
    func writeBackBehavior() throws {
        let base = try makeTempDir("writeback")
        defer { try? FileManager.default.removeItem(atPath: base) }

        let repoPath = "\(base)/repo"
        let slotSrc = "\(base)/slots/1/src"
        try FileManager.default.createDirectory(atPath: repoPath, withIntermediateDirectories: true)

        let head = try initRepo(at: repoPath)
        try GitClient.ensureDetachedWorktree(repoWorktree: repoPath, slotSrc: slotSrc, head: head)

        var files: [String: MirroredFileState] = [:]
        _ = try WorktreeMirror.syncInto(
            worktree: repoPath,
            head: head,
            slotSrc: slotSrc,
            files: &files,
            sameWorktree: false
        )

        // Mutate inside slotSrc: modify A.swift, delete B.swift, create Generated.swift
        try "let a = 42\n".write(toFile: "\(slotSrc)/A.swift", atomically: true, encoding: .utf8)
        try FileManager.default.removeItem(atPath: "\(slotSrc)/B.swift")
        try "let gen = true\n".write(toFile: "\(slotSrc)/Generated.swift", atomically: true, encoding: .utf8)

        // Terminated by signal -> writeBack must be skipped completely
        let skipped = try WorktreeMirror.writeBack(
            slotSrc: slotSrc,
            worktree: repoPath,
            files: &files,
            terminatedBySignal: SIGINT
        )
        #expect(skipped == WriteBackResult())
        #expect(try String(contentsOfFile: "\(repoPath)/A.swift", encoding: .utf8) == "let a = 1\n")

        // Concurrent edit in worktree to A.swift -> should report conflict and NOT clobber
        try "let a = 777 // user edit\n".write(toFile: "\(repoPath)/A.swift", atomically: true, encoding: .utf8)

        let wb = try WorktreeMirror.writeBack(
            slotSrc: slotSrc,
            worktree: repoPath,
            files: &files,
            terminatedBySignal: nil
        )
        #expect(wb.returned == ["Generated.swift"])
        #expect(wb.deleted == ["B.swift"])
        #expect(wb.conflicts == ["A.swift"])
        #expect(try String(contentsOfFile: "\(repoPath)/A.swift", encoding: .utf8) == "let a = 777 // user edit\n")
        #expect(try String(contentsOfFile: "\(repoPath)/Generated.swift", encoding: .utf8) == "let gen = true\n")
        #expect(!FileManager.default.fileExists(atPath: "\(repoPath)/B.swift"))
    }

    @Test("restoreMtimes restores unchanged files and leaves modified files untouched")
    func restoreMtimesBehavior() throws {
        let base = try makeTempDir("mtimes")
        defer { try? FileManager.default.removeItem(atPath: base) }

        let unchanged = "\(base)/unchanged.swift"
        let modified = "\(base)/modified.swift"
        try "same".write(toFile: unchanged, atomically: true, encoding: .utf8)
        try "v1".write(toFile: modified, atomically: true, encoding: .utf8)

        let oldMtime: Int64 = 1_700_000_000_000_000_000
        WorktreeMirror.setMtime(at: unchanged, mtimeNs: oldMtime)
        WorktreeMirror.setMtime(at: modified, mtimeNs: oldMtime)

        let snap = WorktreeMirror.snapshotFileHashes(paths: [unchanged, modified])

        // Rewrite unchanged with same bytes (updates mtime) and modified with new bytes
        try "same".write(toFile: unchanged, atomically: true, encoding: .utf8)
        try "v2".write(toFile: modified, atomically: true, encoding: .utf8)

        WorktreeMirror.restoreMtimes(before: snap)

        #expect(WorktreeMirror.statFile(at: unchanged)?.mtimeNs == oldMtime)
        #expect(WorktreeMirror.statFile(at: modified)?.mtimeNs != oldMtime)
    }

    @Test("ignores ephemeral xcuserdata and .DS_Store during syncInto and writeBack")
    func excludesEphemeralXcodeUserdata() throws {
        let base = try makeTempDir("xcuserdata")
        defer { try? FileManager.default.removeItem(atPath: base) }

        let repoPath = "\(base)/repo"
        let slotSrc = "\(base)/slot-src"
        let fm = FileManager.default
        try fm.createDirectory(atPath: repoPath, withIntermediateDirectories: true)
        try fm.createDirectory(atPath: "\(repoPath)/App.xcworkspace/xcuserdata/user.xcuserdatad", withIntermediateDirectories: true)
        try "public let x = 1\n".write(toFile: "\(repoPath)/Main.swift", atomically: true, encoding: .utf8)
        try "<plist/>".write(toFile: "\(repoPath)/App.xcworkspace/xcuserdata/user.xcuserdatad/UserInterfaceState.xcuserstate", atomically: true, encoding: .utf8)
        try "ds".write(toFile: "\(repoPath)/.DS_Store", atomically: true, encoding: .utf8)

        _ = try ProcessRunner.runSync(executable: "git", arguments: ["init"], cwd: repoPath)
        _ = try ProcessRunner.runSync(executable: "git", arguments: ["config", "user.email", "t@e.com"], cwd: repoPath)
        _ = try ProcessRunner.runSync(executable: "git", arguments: ["config", "user.name", "T"], cwd: repoPath)
        _ = try ProcessRunner.runSync(executable: "git", arguments: ["add", "Main.swift"], cwd: repoPath)
        _ = try ProcessRunner.runSync(executable: "git", arguments: ["commit", "-m", "init"], cwd: repoPath)
        let head = try GitClient.headCommit(in: repoPath)
        try GitClient.ensureDetachedWorktree(repoWorktree: repoPath, slotSrc: slotSrc, head: head)

        var files: [String: MirroredFileState] = [:]
        _ = try WorktreeMirror.syncInto(worktree: repoPath, head: head, slotSrc: slotSrc, files: &files)
        #expect(!fm.fileExists(atPath: "\(slotSrc)/.DS_Store"))
        #expect(!fm.fileExists(atPath: "\(slotSrc)/App.xcworkspace/xcuserdata/user.xcuserdatad/UserInterfaceState.xcuserstate"))

        // Simulate Xcode creating xcuserdata + .DS_Store + a legitimate generated file inside slotSrc
        try fm.createDirectory(atPath: "\(slotSrc)/App.xcworkspace/xcshareddata", withIntermediateDirectories: true)
        try fm.createDirectory(atPath: "\(slotSrc)/App.xcworkspace/xcuserdata/ci.xcuserdatad", withIntermediateDirectories: true)
        try "<plist/>".write(toFile: "\(slotSrc)/App.xcworkspace/xcuserdata/ci.xcuserdatad/State.xcuserstate", atomically: true, encoding: .utf8)
        try "ds".write(toFile: "\(slotSrc)/.DS_Store", atomically: true, encoding: .utf8)
        try "// real output\n".write(toFile: "\(slotSrc)/App.xcworkspace/xcshareddata/Generated.txt", atomically: true, encoding: .utf8)

        let wb = try WorktreeMirror.writeBack(slotSrc: slotSrc, worktree: repoPath, files: &files, terminatedBySignal: nil)
        #expect(wb.returned == ["App.xcworkspace/xcshareddata/Generated.txt"])
        #expect(!fm.fileExists(atPath: "\(repoPath)/App.xcworkspace/xcuserdata/ci.xcuserdatad/State.xcuserstate"))
    }

    @Test("writeBack skips pre-existing untracked files before untrackedSinceNs while returning new ones")
    func writeBackSkipsStaleUntrackedFiles() throws {
        let base = try makeTempDir("stale-untracked")
        defer { try? FileManager.default.removeItem(atPath: base) }

        let repoPath = "\(base)/repo"
        let slotSrc = "\(base)/slots/1/src"
        let fm = FileManager.default
        try fm.createDirectory(atPath: repoPath, withIntermediateDirectories: true)

        let head = try initRepo(at: repoPath)
        try GitClient.ensureDetachedWorktree(repoWorktree: repoPath, slotSrc: slotSrc, head: head)

        var files: [String: MirroredFileState] = [:]
        let syncResult = try WorktreeMirror.syncInto(
            worktree: repoPath,
            head: head,
            slotSrc: slotSrc,
            files: &files,
            sameWorktree: false
        )

        // Pre-existing untracked files in slotSrc (one absent in worktree, one colliding in worktree)
        try "old-stale\n".write(toFile: "\(slotSrc)/StaleOnlyInSlot.txt", atomically: true, encoding: .utf8)
        try "slot-version\n".write(toFile: "\(slotSrc)/Colliding.txt", atomically: true, encoding: .utf8)
        try "worktree-version\n".write(toFile: "\(repoPath)/Colliding.txt", atomically: true, encoding: .utf8)

        // Ensure strict nanosecond separation across APFS ctime updates
        usleep(20_000)
        let cutoffNs = WorktreeMirror.currentRealtimeNs()
        usleep(20_000)

        // Newly created untracked file after cutoffNs
        try "fresh\n".write(toFile: "\(slotSrc)/FreshGenerated.txt", atomically: true, encoding: .utf8)

        let wb = try WorktreeMirror.writeBack(
            slotSrc: slotSrc,
            worktree: repoPath,
            files: &files,
            terminatedBySignal: nil,
            submodules: syncResult.submodules,
            untrackedSinceNs: cutoffNs
        )

        #expect(wb.returned == ["FreshGenerated.txt"])
        #expect(wb.conflicts.isEmpty)
        #expect(!fm.fileExists(atPath: "\(repoPath)/StaleOnlyInSlot.txt"))
        #expect(try String(contentsOfFile: "\(repoPath)/Colliding.txt", encoding: .utf8) == "worktree-version\n")
        #expect(try String(contentsOfFile: "\(repoPath)/FreshGenerated.txt", encoding: .utf8) == "fresh\n")
    }

    @Test("resolveRepoAndHead and worktreeStatus return repo-root-relative paths from a subdirectory")
    func subdirectoryResolveAndWorktreeStatus() throws {
        let base = try makeTempDir("subdir-status")
        defer { try? FileManager.default.removeItem(atPath: base) }

        let repoPath = "\(base)/repo"
        let root = "\(base)/xclane-root"
        let subdir = "\(repoPath)/Sources/Feature"
        let fm = FileManager.default
        try fm.createDirectory(atPath: subdir, withIntermediateDirectories: true)
        try fm.createDirectory(atPath: "\(repoPath)/Other", withIntermediateDirectories: true)

        let head = try initRepo(at: repoPath)
        try "public let f = 1\n".write(toFile: "\(subdir)/Feature.swift", atomically: true, encoding: .utf8)
        try "public let o = 2\n".write(toFile: "\(repoPath)/Other/Untracked.swift", atomically: true, encoding: .utf8)
        try "ds".write(toFile: "\(repoPath)/.DS_Store", atomically: true, encoding: .utf8)

        let (resolvedRepo, resolvedHead) = try GitClient.resolveRepoAndHead(from: subdir, root: root)
        let status = try GitClient.worktreeStatus(in: subdir)

        #expect(resolvedHead == head)
        #expect(URL(fileURLWithPath: resolvedRepo.worktree).resolvingSymlinksInPath().path == URL(fileURLWithPath: repoPath).resolvingSymlinksInPath().path)
        #expect(status.untracked == ["Other/Untracked.swift", "Sources/Feature/Feature.swift"])
        #expect(status.dirty.contains("Other/Untracked.swift"))
        #expect(status.dirty.contains("Sources/Feature/Feature.swift"))
    }

    @Test("GitIndexReader matches git on clean, modified, deleted, exec-changed, staged, and varied-length paths")
    func gitIndexReaderMatchesGitOnCleanDirtyStagedDeletedExecAndVariedPathLengths() throws {
        let base = try makeTempDir("index-reader")
        defer { try? FileManager.default.removeItem(atPath: base) }

        let repoPath = "\(base)/repo"
        let wtPath = "\(base)/wt-linked"
        let fm = FileManager.default
        try fm.createDirectory(atPath: repoPath, withIntermediateDirectories: true)

        _ = try git(["init", "-b", "main"], in: repoPath)
        _ = try git(["config", "user.email", "test@xclane.local"], in: repoPath)
        _ = try git(["config", "user.name", "XCLane Test"], in: repoPath)

        // Create files of lengths 1..16 to hit all 8-byte entry padding remainders
        for len in 1...16 {
            let name = String(repeating: "a", count: len)
            try "content-\(len)\n".write(toFile: "\(repoPath)/\(name)", atomically: true, encoding: .utf8)
        }
        try "#!/bin/sh\necho hi\n".write(toFile: "\(repoPath)/script.sh", atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: "\(repoPath)/script.sh")
        try fm.createSymbolicLink(atPath: "\(repoPath)/link.txt", withDestinationPath: "a")

        _ = try git(["add", "."], in: repoPath)
        _ = try git(["commit", "-m", "init varied lengths"], in: repoPath)
        _ = try git(["worktree", "add", "--detach", wtPath, "HEAD"], in: repoPath)

        // Ensure index mtime is strictly newer than working tree files (avoid racy same-second flakes on clean check)
        usleep(20_000)
        _ = try git(["update-index", "--refresh"], in: wtPath)
        // Touch index forward slightly after checkout files if needed: re-verify read matches git OIDs
        let gitOIDs = try GitClient.listTrackedWithOIDs(in: wtPath)
        let snap1 = try #require(GitIndexReader.read(worktree: wtPath))
        #expect(snap1.trackedOIDs == gitOIDs)
        #expect(snap1.srcStats.count == gitOIDs.count)
        // Wait briefly and verify clean index after checkout
        try "dirty-in-same-sec\n".write(toFile: "\(wtPath)/a", atomically: true, encoding: .utf8)
        try fm.removeItem(atPath: "\(wtPath)/aa")
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: "\(wtPath)/script.sh")
        try "staged-new\n".write(toFile: "\(wtPath)/staged.txt", atomically: true, encoding: .utf8)
        _ = try git(["add", "staged.txt"], in: wtPath)

        let snap2 = try #require(GitIndexReader.read(worktree: wtPath))
        let staged = try GitClient.stagedPaths(in: wtPath)
        #expect(snap2.unstagedDirty.contains("a"))
        #expect(snap2.unstagedDirty.contains("aa"))
        #expect(snap2.unstagedDirty.contains("script.sh"))
        #expect(staged.contains("staged.txt"))
        #expect(snap2.trackedOIDs["staged.txt"] != nil)
        #expect(!snap2.unstagedDirty.contains("aaaa"))
    }

    @Test("freshCheckoutAtHead skips clean byte comparison while copying dirty, untracked, and staged files")
    func freshCheckoutFastPathPopulatesFileStatesWithoutCopyingCleanFiles() throws {
        let base = try makeTempDir("fresh-checkout-fastpath")
        defer { try? FileManager.default.removeItem(atPath: base) }

        let repoPath = "\(base)/repo"
        let slotSrc = "\(base)/slots/1/src"
        let fm = FileManager.default
        try fm.createDirectory(atPath: repoPath, withIntermediateDirectories: true)

        let head = try initRepo(at: repoPath)
        let createdFresh = try GitClient.ensureDetachedWorktree(repoWorktree: repoPath, slotSrc: slotSrc, head: head)
        #expect(createdFresh)

        // Reuse returns false
        let reused = try GitClient.ensureDetachedWorktree(repoWorktree: repoPath, slotSrc: slotSrc, head: head)
        #expect(!reused)

        let trackedOIDs = try GitClient.listTrackedWithOIDs(in: repoPath)
        try "let a = 999 // dirty\n".write(toFile: "\(repoPath)/A.swift", atomically: true, encoding: .utf8)
        try "let u = 1\n".write(toFile: "\(repoPath)/Untracked.swift", atomically: true, encoding: .utf8)
        try "let s = 2\n".write(toFile: "\(repoPath)/Staged.swift", atomically: true, encoding: .utf8)
        _ = try git(["add", "Staged.swift"], in: repoPath)

        let snap = try #require(GitIndexReader.read(worktree: repoPath))
        let staged = try GitClient.stagedPaths(in: repoPath)
        let untracked = try GitClient.listUntrackedTopLevel(in: repoPath)
        let dirty = snap.unstagedDirty.union(staged).union(untracked)

        var files: [String: MirroredFileState] = [:]
        let result = try WorktreeMirror.syncInto(
            worktree: repoPath,
            head: head,
            slotSrc: slotSrc,
            files: &files,
            sameWorktree: false,
            precomputedDirty: dirty,
            precomputedUntracked: untracked,
            precomputedTrackedOIDs: snap.trackedOIDs,
            precomputedSubmodules: [],
            precomputedSrcStats: snap.srcStats,
            freshCheckoutAtHead: true,
            stagedPaths: staged
        )

        // Copied: A.swift (dirty), Staged.swift (staged), Untracked.swift (untracked); clean B.swift & .gitignore skipped
        #expect(result.copied == 3)
        #expect(result.skippedContentMatch == trackedOIDs.count - 1)
        #expect(files["B.swift"]?.gitOID == trackedOIDs["B.swift"])
        #expect(try String(contentsOfFile: "\(slotSrc)/Staged.swift", encoding: .utf8) == "let s = 2\n")
        #expect(try String(contentsOfFile: "\(slotSrc)/A.swift", encoding: .utf8) == "let a = 999 // dirty\n")
        #expect(try String(contentsOfFile: "\(slotSrc)/Untracked.swift", encoding: .utf8) == "let u = 1\n")
        #expect(result.manifestMutated)

        // Warm no-op same-worktree repeat should report manifestMutated == false
        let noopResult = try WorktreeMirror.syncInto(
            worktree: repoPath,
            head: head,
            slotSrc: slotSrc,
            files: &files,
            sameWorktree: true,
            precomputedDirty: dirty,
            precomputedUntracked: untracked,
            precomputedTrackedOIDs: snap.trackedOIDs,
            precomputedSubmodules: [],
            precomputedSrcStats: snap.srcStats,
            freshCheckoutAtHead: false,
            stagedPaths: staged
        )
        #expect(noopResult.copied == 0)
        #expect(!noopResult.manifestMutated)
    }
}
