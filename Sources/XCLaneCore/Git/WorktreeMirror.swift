import CryptoKit
import Darwin
import Foundation

public struct FileStatRecord: Codable, Sendable, Equatable {
    public let size: Int64
    public let mtimeNs: Int64
    public let mode: UInt16

    public init(size: Int64, mtimeNs: Int64, mode: UInt16) {
        self.size = size
        self.mtimeNs = mtimeNs
        self.mode = mode
    }

    public var isSymlink: Bool {
        (mode & UInt16(S_IFMT)) == UInt16(S_IFLNK)
    }

    public var isRegularFile: Bool {
        (mode & UInt16(S_IFMT)) == UInt16(S_IFREG)
    }

    public var isDirectory: Bool {
        (mode & UInt16(S_IFMT)) == UInt16(S_IFDIR)
    }
}

public struct MirroredFileState: Codable, Sendable, Equatable {
    public var src: FileStatRecord
    public var dst: FileStatRecord
    public var gitOID: String?

    public init(src: FileStatRecord, dst: FileStatRecord, gitOID: String? = nil) {
        self.src = src
        self.dst = dst
        self.gitOID = gitOID
    }
}

public struct SyncResult: Sendable, Equatable {
    public let copied: Int
    public let skippedStatHit: Int
    public let skippedOIDHit: Int
    public let skippedContentMatch: Int
    public let deleted: Int
    public let submodules: [String]
    public let manifestMutated: Bool

    public init(
        copied: Int = 0,
        skippedStatHit: Int = 0,
        skippedOIDHit: Int = 0,
        skippedContentMatch: Int = 0,
        deleted: Int = 0,
        submodules: [String] = [],
        manifestMutated: Bool = true
    ) {
        self.copied = copied
        self.skippedStatHit = skippedStatHit
        self.skippedOIDHit = skippedOIDHit
        self.skippedContentMatch = skippedContentMatch
        self.deleted = deleted
        self.submodules = submodules
        self.manifestMutated = manifestMutated
    }
}

public struct WriteBackResult: Sendable, Equatable {
    public let returned: [String]
    public let deleted: [String]
    public let conflicts: [String]
    public let manifestMutated: Bool

    public init(
        returned: [String] = [],
        deleted: [String] = [],
        conflicts: [String] = [],
        manifestMutated: Bool = false
    ) {
        self.returned = returned
        self.deleted = deleted
        self.conflicts = conflicts
        self.manifestMutated = manifestMutated
    }
}

public struct FileHashSnapshot: Sendable, Equatable {
    public let mtimeNs: Int64
    public let sha256: String

    public init(mtimeNs: Int64, sha256: String) {
        self.mtimeNs = mtimeNs
        self.sha256 = sha256
    }
}

public enum WorktreeMirror {
    public static let productsMarker = ".xclane-products"

    public static let neverMirrored: Set<String> = [
        ".git",
        "DerivedData",
        ".build",
        "Pods",
        "Carthage",
        "node_modules",
        ".swiftpm",
        "build",
        ".xclane-products",
    ]

    private static let chunkSize = 65_536

    public static func isSafeRelativePath(_ relPath: String) -> Bool {
        guard !relPath.isEmpty, !relPath.hasPrefix("/"), !relPath.contains("\0") else {
            return false
        }
        for component in relPath.split(separator: "/", omittingEmptySubsequences: false) {
            if component.isEmpty || component == "." || component == ".." {
                return false
            }
        }
        return true
    }

    public static func syncInto(
        worktree: String,
        head: String,
        slotSrc: String,
        files: inout [String: MirroredFileState],
        includeIgnored: [String] = [],
        sameWorktree: Bool = false,
        precomputedDirty: Set<String>? = nil,
        precomputedUntracked: [String]? = nil,
        precomputedTrackedOIDs: [String: String]? = nil,
        precomputedSubmodules: [String]? = nil,
        precomputedSrcStats: [String: FileStatRecord]? = nil,
        freshCheckoutAtHead: Bool = false,
        stagedPaths: Set<String> = []
    ) throws(XCLaneError) -> SyncResult {
        _ = head
        let trackedOIDs: [String: String]
        let submodules: [String]
        if let precomputedTrackedOIDs, let precomputedSubmodules {
            trackedOIDs = precomputedTrackedOIDs
            submodules = precomputedSubmodules
        } else {
            (trackedOIDs, submodules) = try GitClient.listTrackedWithOIDsAndSubmodules(in: worktree)
        }
        let dirty: Set<String>
        if let precomputedDirty {
            dirty = precomputedDirty
        } else {
            dirty = try GitClient.dirtyPaths(in: worktree)
        }
        let untracked: [String]
        if let precomputedUntracked, submodules.isEmpty {
            untracked = precomputedUntracked
        } else {
            untracked = try GitClient.listUntracked(in: worktree, submodules: submodules)
        }
        let rawIgnored = try GitClient.listIgnored(in: worktree, pathspecs: includeIgnored)

        var productsDirCache: [String: Bool] = [:]
        let ignored = rawIgnored.filter { relPath in
            !hasNeverMirroredComponent(relPath) && !isInsideProductsDir(relPath, root: worktree, cache: &productsDirCache)
        }

        var desiredStats: [String: FileStatRecord] = [:]
        desiredStats.reserveCapacity(trackedOIDs.count + untracked.count + ignored.count)

        for path in trackedOIDs.keys where isSafeRelativePath(path) {
            if !isInsideProductsDir(path, root: worktree, cache: &productsDirCache),
               let st = precomputedSrcStats?[path] ?? statFile(at: joinPath(worktree, path)),
               !st.isDirectory
            {
                desiredStats[path] = st
            }
        }
        for path in untracked where isSafeRelativePath(path) {
            if desiredStats[path] == nil,
               !hasEphemeralXcodeComponent(path),
               !isInsideProductsDir(path, root: worktree, cache: &productsDirCache),
               let st = statFile(at: joinPath(worktree, path)),
               !st.isDirectory
            {
                desiredStats[path] = st
            }
        }
        for path in ignored where isSafeRelativePath(path) {
            if desiredStats[path] == nil,
               !hasEphemeralXcodeComponent(path),
               let st = statFile(at: joinPath(worktree, path)),
               !st.isDirectory
            {
                desiredStats[path] = st
            }
        }

        // Remove files that were previously mirrored (or tracked in git) but no longer desired in worktree.
        // Delete BEFORE copying so case-only renames on case-insensitive APFS unlink the old name first.
        var toRemove = Set(files.keys).subtracting(desiredStats.keys)
        for trackedPath in trackedOIDs.keys where desiredStats[trackedPath] == nil {
            if statFile(at: joinPath(slotSrc, trackedPath)) != nil {
                toRemove.insert(trackedPath)
            }
        }

        var deletedCount = 0
        var filesChanged = false
        for relPath in toRemove.sorted() {
            let dstPath = joinPath(slotSrc, relPath)
            if statFile(at: dstPath) != nil {
                if Darwin.unlink(dstPath) == 0 {
                    deletedCount += 1
                    pruneEmptyParents(of: dstPath, stopAt: slotSrc)
                }
            }
            if files.removeValue(forKey: relPath) != nil {
                filesChanged = true
            }
        }

        let canonicalSlotRoot = URL(fileURLWithPath: slotSrc).resolvingSymlinksInPath().path
        var copiedCount = 0
        var skippedStatHit = 0
        var skippedOIDHit = 0
        var skippedContentMatch = 0

        func setFileState(_ relPath: String, _ newValue: MirroredFileState) {
            if files[relPath] != newValue {
                files[relPath] = newValue
                filesChanged = true
            }
        }

        var tier3Candidates: [(relPath: String, srcStat: FileStatRecord, dstStat: FileStatRecord?, cleanOID: String?)] = []

        for (relPath, srcStat) in desiredStats {
            let dstPath = joinPath(slotSrc, relPath)
            let prev = files[relPath]
            let dstStat = statFile(at: dstPath)
            let cleanOID: String? = dirty.contains(relPath) ? nil : trackedOIDs[relPath]

            // Tier 1: same-worktree stat hit -> skip
            if sameWorktree, let prev, let dstStat, prev.src == srcStat, prev.dst == dstStat {
                skippedStatHit += 1
                continue
            }

            // Tier 2: cross-worktree clean tracked Git blob OID hit + unchanged dst stat -> skip with ZERO file reads
            if let cleanOID, let prev, prev.gitOID == cleanOID, let dstStat, prev.dst == dstStat {
                setFileState(relPath, MirroredFileState(src: srcStat, dst: dstStat, gitOID: cleanOID))
                skippedOIDHit += 1
                continue
            }

            // Fresh detached worktree checkout at HEAD already matches clean, unstaged HEAD files
            if freshCheckoutAtHead,
               let cleanOID,
               !stagedPaths.contains(relPath),
               let dstStat,
               dstStat.isRegularFile == srcStat.isRegularFile,
               dstStat.isSymlink == srcStat.isSymlink,
               dstStat.size == srcStat.size,
               (dstStat.mode & 0o7777) == (srcStat.mode & 0o7777)
            {
                setFileState(relPath, MirroredFileState(src: srcStat, dst: dstStat, gitOID: cleanOID))
                skippedContentMatch += 1
                continue
            }

            tier3Candidates.append((relPath: relPath, srcStat: srcStat, dstStat: dstStat, cleanOID: cleanOID))
        }

        tier3Candidates.sort { $0.relPath < $1.relPath }

        for candidate in tier3Candidates {
            let relPath = candidate.relPath
            let srcStat = candidate.srcStat
            let dstStat = candidate.dstStat
            let cleanOID = candidate.cleanOID
            let srcPath = joinPath(worktree, relPath)
            let dstPath = joinPath(slotSrc, relPath)
            let prev = files[relPath]

            // Detect case-only rename already present on disk in slotSrc before writing new paths
            if prev == nil,
               let actualDstName = actualCasePath(at: dstPath, canonicalRoot: canonicalSlotRoot),
               actualDstName != relPath
            {
                _ = Darwin.unlink(joinPath(slotSrc, actualDstName))
                if files.removeValue(forKey: actualDstName) != nil {
                    filesChanged = true
                }
            }

            if hasSymlinkParent(relativePath: relPath, under: slotSrc) {
                throw XCLaneError(
                    .syncFailed,
                    "Refusing to write through symlink parent in slot: \(relPath)",
                    details: ["path": relPath]
                )
            }

            // Tier 3: dirty / untracked / changed -> compare & clonefile
            if srcStat.isSymlink {
                let srcTarget = try readSymlinkTarget(at: srcPath)
                if let dstStat, dstStat.isSymlink,
                   let dstTarget = try? readSymlinkTarget(at: dstPath),
                   dstTarget == srcTarget
                {
                    setFileState(relPath, MirroredFileState(src: srcStat, dst: dstStat, gitOID: cleanOID))
                    skippedContentMatch += 1
                    continue
                }
                try replaceSymlink(
                    target: srcTarget,
                    at: dstPath,
                    prevDstMtimeNs: prev?.dst.mtimeNs ?? dstStat?.mtimeNs
                )
                if let newDstStat = statFile(at: dstPath) {
                    setFileState(relPath, MirroredFileState(src: srcStat, dst: newDstStat, gitOID: cleanOID))
                }
                copiedCount += 1
                continue
            }

            if let dstStat, dstStat.isRegularFile, dstStat.size == srcStat.size,
               filesHaveIdenticalBytes(srcPath, dstPath)
            {
                if (dstStat.mode & 0o7777) != (srcStat.mode & 0o7777) {
                    _ = Darwin.chmod(dstPath, mode_t(srcStat.mode & 0o7777))
                }
                let updatedDstStat = statFile(at: dstPath) ?? dstStat
                setFileState(relPath, MirroredFileState(src: srcStat, dst: updatedDstStat, gitOID: cleanOID))
                skippedContentMatch += 1
                continue
            }

            try cloneOrCopyFile(
                from: srcPath,
                to: dstPath,
                mode: srcStat.mode,
                prevDstMtimeNs: prev?.dst.mtimeNs ?? dstStat?.mtimeNs
            )
            if let newDstStat = statFile(at: dstPath) {
                setFileState(relPath, MirroredFileState(src: srcStat, dst: newDstStat, gitOID: cleanOID))
            }
            copiedCount += 1
        }

        return SyncResult(
            copied: copiedCount,
            skippedStatHit: skippedStatHit,
            skippedOIDHit: skippedOIDHit,
            skippedContentMatch: skippedContentMatch,
            deleted: deletedCount,
            submodules: submodules,
            manifestMutated: filesChanged
        )
    }

    public static func currentRealtimeNs() -> Int64 {
        var ts = timespec()
        clock_gettime(CLOCK_REALTIME, &ts)
        return Int64(ts.tv_sec) * 1_000_000_000 + Int64(ts.tv_nsec)
    }

    public static func writeBack(
        slotSrc: String,
        worktree: String,
        files: inout [String: MirroredFileState],
        terminatedBySignal: Int32?,
        submodules: [String]? = nil,
        untrackedSinceNs: Int64? = nil
    ) throws(XCLaneError) -> WriteBackResult {
        if terminatedBySignal != nil {
            return WriteBackResult()
        }

        // Phase A: Scan previously mirrored paths without sorting unchanged entries.
        var changedMirrored: [(relPath: String, prev: MirroredFileState, currentDstStat: FileStatRecord?)] = []
        for (relPath, prev) in files {
            let dstPath = joinPath(slotSrc, relPath)
            let currentDstStat = statFile(at: dstPath)
            if let currentDstStat, currentDstStat == prev.dst {
                continue
            }
            changedMirrored.append((relPath: relPath, prev: prev, currentDstStat: currentDstStat))
        }

        // Phase B: List untracked files in slotSrc and skip stale pre-existing ones.
        let slotUntracked = (try? GitClient.listUntracked(in: slotSrc, submodules: submodules)) ?? []
        var newUntracked: [(relPath: String, currentDstStat: FileStatRecord)] = []
        for relPath in slotUntracked where files[relPath] == nil {
            guard isSafeRelativePath(relPath),
                  !hasEphemeralXcodeComponent(relPath)
            else {
                continue
            }
            let dstPath = joinPath(slotSrc, relPath)
            guard let info = statFileWithCtime(at: dstPath), !info.stat.isDirectory else {
                continue
            }
            if let untrackedSinceNs, info.ctimeNs < untrackedSinceNs {
                continue
            }
            newUntracked.append((relPath: relPath, currentDstStat: info.stat))
        }

        var productsDirCache: [String: Bool] = [:]
        var returned: [String] = []
        var deleted: [String] = []
        var conflicts: [String] = []
        var filesChanged = false

        // Phase C: Apply deletions/modifications for changed mirrored paths, then new untracked paths.
        changedMirrored.sort { $0.relPath < $1.relPath }
        for item in changedMirrored {
            let relPath = item.relPath
            let prev = item.prev
            guard isSafeRelativePath(relPath) else { continue }
            if hasEphemeralXcodeComponent(relPath) || isInsideProductsDir(relPath, root: slotSrc, cache: &productsDirCache) {
                continue
            }

            let srcPath = joinPath(worktree, relPath)

            // Case 1: file was deleted in slotSrc
            guard let currentDstStat = item.currentDstStat else {
                if hasSymlinkParent(relativePath: relPath, under: worktree) {
                    conflicts.append(relPath)
                    continue
                }
                guard let currentSrcStat = statFile(at: srcPath) else {
                    if files.removeValue(forKey: relPath) != nil {
                        filesChanged = true
                    }
                    continue
                }
                if currentSrcStat == prev.src {
                    if Darwin.unlink(srcPath) == 0 {
                        pruneEmptyParents(of: srcPath, stopAt: worktree)
                        deleted.append(relPath)
                        if files.removeValue(forKey: relPath) != nil {
                            filesChanged = true
                        }
                    }
                } else {
                    conflicts.append(relPath)
                }
                continue
            }

            guard !currentDstStat.isDirectory else {
                continue
            }

            try writeBackFile(
                relPath: relPath,
                prev: prev,
                currentDstStat: currentDstStat,
                slotSrc: slotSrc,
                worktree: worktree,
                files: &files,
                filesChanged: &filesChanged,
                returned: &returned,
                conflicts: &conflicts
            )
        }

        newUntracked.sort { $0.relPath < $1.relPath }
        for item in newUntracked {
            let relPath = item.relPath
            if isInsideProductsDir(relPath, root: slotSrc, cache: &productsDirCache) {
                continue
            }
            try writeBackFile(
                relPath: relPath,
                prev: nil,
                currentDstStat: item.currentDstStat,
                slotSrc: slotSrc,
                worktree: worktree,
                files: &files,
                filesChanged: &filesChanged,
                returned: &returned,
                conflicts: &conflicts
            )
        }

        return WriteBackResult(
            returned: returned.sorted(),
            deleted: deleted.sorted(),
            conflicts: conflicts.sorted(),
            manifestMutated: filesChanged
        )
    }

    private static func writeBackFile(
        relPath: String,
        prev: MirroredFileState?,
        currentDstStat: FileStatRecord,
        slotSrc: String,
        worktree: String,
        files: inout [String: MirroredFileState],
        filesChanged: inout Bool,
        returned: inout [String],
        conflicts: inout [String]
    ) throws(XCLaneError) {
        if hasSymlinkParent(relativePath: relPath, under: worktree) {
            conflicts.append(relPath)
            return
        }

        let dstPath = joinPath(slotSrc, relPath)
        let srcPath = joinPath(worktree, relPath)
        let currentSrcStat = statFile(at: srcPath)

        if let currentSrcStat, statsAndContentMatch(srcPath: srcPath, srcStat: currentSrcStat, dstPath: dstPath, dstStat: currentDstStat) {
            let updated = MirroredFileState(src: currentSrcStat, dst: currentDstStat, gitOID: prev?.gitOID)
            if files[relPath] != updated {
                files[relPath] = updated
                filesChanged = true
            }
            return
        }

        if let prev {
            if currentSrcStat != prev.src {
                conflicts.append(relPath)
                return
            }
        } else if currentSrcStat != nil {
            // Brand new file in slotSrc collides with an existing different file in worktree
            conflicts.append(relPath)
            return
        }

        if currentDstStat.isSymlink {
            let target = try readSymlinkTarget(at: dstPath)
            try replaceSymlink(target: target, at: srcPath, prevDstMtimeNs: nil)
        } else {
            try cloneOrCopyFile(from: dstPath, to: srcPath, mode: currentDstStat.mode, prevDstMtimeNs: nil)
        }

        if let newSrcStat = statFile(at: srcPath) {
            files[relPath] = MirroredFileState(src: newSrcStat, dst: currentDstStat, gitOID: nil)
            filesChanged = true
        }
        returned.append(relPath)
    }

    public static func snapshotFileHashes(paths: [String]) -> [String: FileHashSnapshot] {
        var result: [String: FileHashSnapshot] = [:]
        for path in paths {
            guard let st = statFile(at: path), st.isRegularFile,
                  let digest = sha256Hex(at: path)
            else {
                continue
            }
            result[path] = FileHashSnapshot(mtimeNs: st.mtimeNs, sha256: digest)
        }
        return result
    }

    public static func restoreMtimes(before: [String: FileHashSnapshot]) {
        for (path, snap) in before {
            guard let currentStat = statFile(at: path), currentStat.isRegularFile else {
                continue
            }
            if let currentHash = sha256Hex(at: path), currentHash == snap.sha256 {
                setMtime(at: path, mtimeNs: snap.mtimeNs)
            }
        }
    }

    public static func statFile(at path: String) -> FileStatRecord? {
        statFileWithCtime(at: path)?.stat
    }

    private static func statFileWithCtime(at path: String) -> (stat: FileStatRecord, ctimeNs: Int64)? {
        var st = Darwin.stat()
        guard Darwin.lstat(path, &st) == 0 else { return nil }
        let mtimeNs = Int64(st.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(st.st_mtimespec.tv_nsec)
        let ctimeNs = Int64(st.st_ctimespec.tv_sec) * 1_000_000_000 + Int64(st.st_ctimespec.tv_nsec)
        let record = FileStatRecord(
            size: Int64(st.st_size),
            mtimeNs: mtimeNs,
            mode: UInt16(st.st_mode)
        )
        return (record, ctimeNs)
    }

    public static func setMtime(at path: String, mtimeNs: Int64) {
        let sec = Int(mtimeNs / 1_000_000_000)
        let nsec = Int(mtimeNs % 1_000_000_000)
        var times = [
            timespec(tv_sec: sec, tv_nsec: nsec),
            timespec(tv_sec: sec, tv_nsec: nsec),
        ]
        _ = utimensat(AT_FDCWD, path, &times, AT_SYMLINK_NOFOLLOW)
    }

    public static func sha256Hex(at path: String) -> String? {
        let fd = Darwin.open(path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { _ = Darwin.close(fd) }

        var hasher = SHA256()
        var buffer = [UInt8](repeating: 0, count: chunkSize)
        while true {
            let n = buffer.withUnsafeMutableBytes { raw -> Int in
                Darwin.read(fd, raw.baseAddress, chunkSize)
            }
            if n < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if n == 0 { break }
            buffer.withUnsafeBytes { raw in
                hasher.update(bufferPointer: UnsafeRawBufferPointer(rebasing: raw.prefix(n)))
            }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func statsAndContentMatch(
        srcPath: String,
        srcStat: FileStatRecord,
        dstPath: String,
        dstStat: FileStatRecord
    ) -> Bool {
        if srcStat.isSymlink && dstStat.isSymlink {
            return (try? readSymlinkTarget(at: srcPath)) == (try? readSymlinkTarget(at: dstPath))
        }
        if srcStat.isRegularFile && dstStat.isRegularFile && srcStat.size == dstStat.size {
            return filesHaveIdenticalBytes(srcPath, dstPath)
        }
        return false
    }

    private static func filesHaveIdenticalBytes(_ pathA: String, _ pathB: String) -> Bool {
        let fdA = Darwin.open(pathA, O_RDONLY | O_CLOEXEC)
        guard fdA >= 0 else { return false }
        defer { _ = Darwin.close(fdA) }

        let fdB = Darwin.open(pathB, O_RDONLY | O_CLOEXEC)
        guard fdB >= 0 else { return false }
        defer { _ = Darwin.close(fdB) }

        var bufA = [UInt8](repeating: 0, count: chunkSize)
        var bufB = [UInt8](repeating: 0, count: chunkSize)

        while true {
            let nA = readFully(fd: fdA, into: &bufA)
            let nB = readFully(fd: fdB, into: &bufB)
            if nA < 0 || nB < 0 || nA != nB { return false }
            if nA == 0 { return true }
            if memcmp(bufA, bufB, nA) != 0 { return false }
        }
    }

    private static func readFully(fd: Int32, into buffer: inout [UInt8]) -> Int {
        var total = 0
        let cap = buffer.count
        while total < cap {
            let n = buffer.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return -1 }
                return Darwin.read(fd, base.advanced(by: total), cap - total)
            }
            if n < 0 {
                if errno == EINTR { continue }
                return -1
            }
            if n == 0 { break }
            total += n
        }
        return total
    }

    private static func cloneOrCopyFile(
        from srcPath: String,
        to dstPath: String,
        mode: UInt16,
        prevDstMtimeNs: Int64?
    ) throws(XCLaneError) {
        let parent = URL(fileURLWithPath: dstPath).deletingLastPathComponent().path
        do {
            try FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)
        } catch {
            throw XCLaneError(
                .syncFailed,
                "Could not create directory \(parent): \(error.localizedDescription)",
                details: ["path": parent]
            )
        }

        _ = Darwin.unlink(dstPath)

        if Darwin.clonefile(srcPath, dstPath, 0) != 0 {
            let cloneErr = errno
            if cloneErr == EXDEV || cloneErr == ENOTSUP || cloneErr == EINVAL || cloneErr == EACCES {
                try streamingCopyFile(from: srcPath, to: dstPath)
            } else {
                try streamingCopyFile(from: srcPath, to: dstPath)
            }
        }

        _ = Darwin.chmod(dstPath, mode_t(mode & 0o7777))

        if let prevDstMtimeNs {
            let nowNs = Int64(Date().timeIntervalSince1970 * 1_000_000_000)
            let bumped = max(nowNs, prevDstMtimeNs + 10_000_000)
            setMtime(at: dstPath, mtimeNs: bumped)
        }
    }

    private static func streamingCopyFile(from srcPath: String, to dstPath: String) throws(XCLaneError) {
        let srcFD = Darwin.open(srcPath, O_RDONLY | O_CLOEXEC)
        guard srcFD >= 0 else {
            throw XCLaneError(.syncFailed, "Failed to open source file \(srcPath) (errno \(errno))", details: ["path": srcPath])
        }
        defer { _ = Darwin.close(srcFD) }

        let dstFD = Darwin.open(dstPath, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC | O_NOFOLLOW, 0o644)
        guard dstFD >= 0 else {
            throw XCLaneError(.syncFailed, "Failed to open destination file \(dstPath) (errno \(errno))", details: ["path": dstPath])
        }
        defer { _ = Darwin.close(dstFD) }

        var buffer = [UInt8](repeating: 0, count: chunkSize)
        while true {
            let readCount = buffer.withUnsafeMutableBytes { raw -> Int in
                Darwin.read(srcFD, raw.baseAddress, chunkSize)
            }
            if readCount < 0 {
                if errno == EINTR { continue }
                throw XCLaneError(.syncFailed, "Read failed for \(srcPath) (errno \(errno))", details: ["path": srcPath])
            }
            if readCount == 0 { break }

            var written = 0
            while written < readCount {
                let w = buffer.withUnsafeBytes { raw -> Int in
                    guard let base = raw.baseAddress else { return -1 }
                    return Darwin.write(dstFD, base.advanced(by: written), readCount - written)
                }
                if w < 0 {
                    if errno == EINTR { continue }
                    throw XCLaneError(.syncFailed, "Write failed for \(dstPath) (errno \(errno))", details: ["path": dstPath])
                }
                written += w
            }
        }
    }

    private static func readSymlinkTarget(at path: String) throws(XCLaneError) -> String {
        do {
            return try FileManager.default.destinationOfSymbolicLink(atPath: path)
        } catch {
            throw XCLaneError(
                .syncFailed,
                "Could not read symlink at \(path): \(error.localizedDescription)",
                details: ["path": path]
            )
        }
    }

    private static func replaceSymlink(
        target: String,
        at dstPath: String,
        prevDstMtimeNs: Int64?
    ) throws(XCLaneError) {
        let parent = URL(fileURLWithPath: dstPath).deletingLastPathComponent().path
        do {
            try FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)
        } catch {
            throw XCLaneError(
                .syncFailed,
                "Could not create directory \(parent): \(error.localizedDescription)",
                details: ["path": parent]
            )
        }
        _ = Darwin.unlink(dstPath)
        guard Darwin.symlink(target, dstPath) == 0 else {
            throw XCLaneError(
                .syncFailed,
                "Failed to create symlink at \(dstPath) -> \(target) (errno \(errno))",
                details: ["path": dstPath]
            )
        }
        if let prevDstMtimeNs {
            let nowNs = Int64(Date().timeIntervalSince1970 * 1_000_000_000)
            let bumped = max(nowNs, prevDstMtimeNs + 10_000_000)
            setMtime(at: dstPath, mtimeNs: bumped)
        }
    }

    private static func hasSymlinkParent(relativePath: String, under root: String) -> Bool {
        let components = relativePath.split(separator: "/").map(String.init)
        guard components.count >= 2 else { return false }
        var current = root
        for dir in components.dropLast() {
            current = joinPath(current, dir)
            if let st = statFile(at: current), st.isSymlink {
                return true
            }
        }
        return false
    }

    private static func hasNeverMirroredComponent(_ relPath: String) -> Bool {
        for component in relPath.split(separator: "/") {
            if neverMirrored.contains(String(component)) {
                return true
            }
        }
        return false
    }

    private static func hasEphemeralXcodeComponent(_ relPath: String) -> Bool {
        for component in relPath.split(separator: "/") {
            if component == "xcuserdata" || component == ".DS_Store" {
                return true
            }
        }
        return false
    }

    private static func isInsideProductsDir(_ relPath: String, root: String, cache: inout [String: Bool]) -> Bool {
        if relPath.contains(productsMarker)
            && relPath.split(separator: "/").contains(Substring(productsMarker))
        {
            return true
        }
        guard let slashIdx = relPath.lastIndex(of: "/") else {
            return false
        }
        let parentRel = String(relPath[..<slashIdx])
        if let cached = cache[parentRel] {
            return cached
        }

        let components = parentRel.split(separator: "/")
        var currentRel = ""
        var currentFull = root
        var inside = false
        for component in components {
            currentRel = currentRel.isEmpty ? String(component) : "\(currentRel)/\(component)"
            currentFull = joinPath(currentFull, String(component))
            if let cached = cache[currentRel] {
                if cached {
                    inside = true
                    break
                }
                continue
            }
            let marker = joinPath(currentFull, productsMarker)
            let hasMarker = Darwin.access(marker, F_OK) == 0
            cache[currentRel] = hasMarker
            if hasMarker {
                inside = true
                break
            }
        }
        cache[parentRel] = inside
        return inside
    }

    /// Returns the actual relative path casing on disk (using F_GETPATH) if `dstPath` exists.
    private static func actualCasePath(at dstPath: String, canonicalRoot: String) -> String? {
        let fd = Darwin.open(dstPath, O_RDONLY | O_SYMLINK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { _ = Darwin.close(fd) }

        var buf = [UInt8](repeating: 0, count: Int(MAXPATHLEN))
        let fcntlRet = buf.withUnsafeMutableBytes { raw -> Int32 in
            guard let base = raw.baseAddress else { return -1 }
            return Darwin.fcntl(fd, F_GETPATH, base)
        }
        guard fcntlRet != -1 else { return nil }
        let length = buf.firstIndex(of: 0) ?? buf.count
        let actualFull = String(decoding: buf.prefix(length), as: UTF8.self)
        let prefix = canonicalRoot.hasSuffix("/") ? canonicalRoot : canonicalRoot + "/"
        guard actualFull.hasPrefix(prefix) else { return nil }
        return String(actualFull.dropFirst(prefix.count))
    }

    private static func pruneEmptyParents(of filePath: String, stopAt root: String) {
        let fm = FileManager.default
        let canonicalStop = URL(fileURLWithPath: root).standardizedFileURL.path
        var dir = URL(fileURLWithPath: filePath).deletingLastPathComponent().standardizedFileURL.path
        while dir.count > canonicalStop.count && dir.hasPrefix(canonicalStop + "/") {
            if let contents = try? fm.contentsOfDirectory(atPath: dir), contents.isEmpty {
                try? fm.removeItem(atPath: dir)
                dir = URL(fileURLWithPath: dir).deletingLastPathComponent().standardizedFileURL.path
            } else {
                break
            }
        }
    }

    private static func joinPath(_ base: String, _ rel: String) -> String {
        if base.hasSuffix("/") {
            return base + rel
        }
        return base + "/" + rel
    }
}
