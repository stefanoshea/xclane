import Foundation

public enum GitClient {
    private static func gitEnv() -> [String: String] {
        EnvSanitizer.stripGitRepoVars(ProcessInfo.processInfo.environment)
    }

    private static func runGit(
        _ arguments: [String],
        in repoPath: String,
        noOptionalLocks: Bool = false,
        errorCode: XCLaneErrorCode = .syncFailed
    ) throws(XCLaneError) -> ProcessOutput {
        let effectiveArgs = noOptionalLocks ? ["--no-optional-locks"] + arguments : arguments
        let output = try ProcessRunner.runSync(
            executable: "git",
            arguments: effectiveArgs,
            cwd: repoPath,
            env: gitEnv()
        )
        guard output.exitCode == 0 else {
            throw XCLaneError(
                errorCode,
                "git \(effectiveArgs.joined(separator: " ")) failed (exit \(output.exitCode)): \(output.stderr.trimmingCharacters(in: .whitespacesAndNewlines))",
                details: [
                    "cwd": repoPath,
                    "exitCode": "\(output.exitCode)",
                ]
            )
        }
        return output
    }

    public static func resolveRepo(from path: String, root: String) throws(XCLaneError) -> RepoIdentity {
        let resolvedCwd = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        let out = try runGit(
            ["rev-parse", "--show-toplevel", "--git-common-dir"],
            in: resolvedCwd,
            noOptionalLocks: true,
            errorCode: .notARepository
        )
        let lines = out.stdout
            .split(whereSeparator: \.isNewline)
            .map { String($0).trimmingCharacters(in: .whitespaces) }
        guard lines.count >= 2 else {
            throw XCLaneError(.notARepository, "Directory is not inside a git worktree: \(path)")
        }
        return try makeRepoIdentity(
            rawWorktree: lines[0],
            rawCommonDir: lines[1],
            from: resolvedCwd,
            root: root
        )
    }

    /// Resolves repository identity and `HEAD` commit hash in a single `git rev-parse` process.
    public static func resolveRepoAndHead(
        from path: String,
        root: String
    ) throws(XCLaneError) -> (repo: RepoIdentity, head: String) {
        let resolvedCwd = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        let out = try runGit(
            ["rev-parse", "--show-toplevel", "--git-common-dir", "HEAD"],
            in: resolvedCwd,
            noOptionalLocks: true,
            errorCode: .notARepository
        )
        let lines = out.stdout
            .split(whereSeparator: \.isNewline)
            .map { String($0).trimmingCharacters(in: .whitespaces) }
        guard lines.count >= 3, !lines[2].isEmpty else {
            throw XCLaneError(.notARepository, "Directory is not inside a git worktree with a valid HEAD: \(path)")
        }
        let repo = try makeRepoIdentity(
            rawWorktree: lines[0],
            rawCommonDir: lines[1],
            from: resolvedCwd,
            root: root
        )
        return (repo: repo, head: lines[2])
    }

    private static func makeRepoIdentity(
        rawWorktree: String,
        rawCommonDir: String,
        from resolvedCwd: String,
        root: String
    ) throws(XCLaneError) -> RepoIdentity {
        guard !rawWorktree.isEmpty else {
            throw XCLaneError(.notARepository, "Directory is not inside a git worktree: \(resolvedCwd)")
        }
        let worktree = URL(fileURLWithPath: rawWorktree).resolvingSymlinksInPath().path

        let commonURL: URL
        if rawCommonDir.hasPrefix("/") {
            commonURL = URL(fileURLWithPath: rawCommonDir).resolvingSymlinksInPath()
        } else {
            commonURL = URL(fileURLWithPath: resolvedCwd)
                .appendingPathComponent(rawCommonDir)
                .standardizedFileURL
                .resolvingSymlinksInPath()
        }

        let mainPath: String
        if commonURL.lastPathComponent == ".git" {
            mainPath = commonURL.deletingLastPathComponent().path
        } else {
            mainPath = commonURL.path
        }

        let repoDir = XCLaneLayout.repoDir(root: root, main: mainPath)
        return RepoIdentity(worktree: worktree, main: mainPath, dir: repoDir)
    }

    public static func headCommit(in repoPath: String) throws(XCLaneError) -> String {
        let out = try runGit(["rev-parse", "HEAD"], in: repoPath, noOptionalLocks: true)
        return out.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Returns a map of relative path -> git blob OID for all tracked files (including submodules).
    public static func listTrackedWithOIDs(in repoPath: String) throws(XCLaneError) -> [String: String] {
        try listTrackedWithOIDsAndSubmodules(in: repoPath).oids
    }

    /// Returns tracked blob OIDs AND checked-out submodule relative paths from a single `git ls-files -s` walk.
    public static func listTrackedWithOIDsAndSubmodules(
        in repoPath: String
    ) throws(XCLaneError) -> (oids: [String: String], submodules: [String]) {
        var result: [String: String] = [:]
        var submodules: [String] = []
        try collectTrackedAndSubmodules(in: repoPath, prefix: "", oids: &result, submodules: &submodules)
        return (oids: result, submodules: submodules)
    }

    private static func collectTrackedAndSubmodules(
        in repoPath: String,
        prefix: String,
        oids: inout [String: String],
        submodules: inout [String]
    ) throws(XCLaneError) {
        let out = try runGit(["ls-files", "-s", "-z"], in: repoPath, noOptionalLocks: true)
        let fm = FileManager.default
        for record in splitNUL(out.stdout) {
            guard let tabIdx = record.firstIndex(of: "\t") else { continue }
            let meta = record[..<tabIdx].split(separator: " ")
            guard meta.count >= 3 else { continue }
            let mode = meta[0]
            let rel = String(record[record.index(after: tabIdx)...])
            let fullRel = prefix.isEmpty ? rel : "\(prefix)/\(rel)"
            if mode == "160000" {
                let subFull = URL(fileURLWithPath: repoPath).appendingPathComponent(rel).path
                let subGit = URL(fileURLWithPath: subFull).appendingPathComponent(".git").path
                if fm.fileExists(atPath: subGit) {
                    submodules.append(fullRel)
                    try collectTrackedAndSubmodules(in: subFull, prefix: fullRel, oids: &oids, submodules: &submodules)
                }
                continue
            }
            let oid = String(meta[1])
            let stage = meta[2]
            if stage == "0" || oids[fullRel] == nil {
                oids[fullRel] = oid
            }
        }
    }

    /// Returns all dirty paths (modified, staged, deleted, renamed, untracked) AND untracked non-ignored paths
    /// (excluding `xcuserdata` and `.DS_Store`) from a single `git status --porcelain=v1 -z -uall` invocation.
    public static func worktreeStatus(in repoPath: String) throws(XCLaneError) -> (dirty: Set<String>, untracked: [String]) {
        let out = try runGit(["status", "--porcelain=v1", "-z", "-uall"], in: repoPath, noOptionalLocks: true)
        let tokens = splitNUL(out.stdout)
        var dirty: Set<String> = []
        var untracked: [String] = []
        var i = 0
        while i < tokens.count {
            let entry = tokens[i]
            guard entry.count >= 4 else {
                i += 1
                continue
            }
            let x = entry[entry.startIndex]
            let y = entry[entry.index(after: entry.startIndex)]
            let pathStart = entry.index(entry.startIndex, offsetBy: 3)
            let path = String(entry[pathStart...])
            if !path.isEmpty {
                dirty.insert(path)
                if x == "?" && y == "?", !hasEphemeralUntrackedComponent(path) {
                    untracked.append(path)
                }
            }
            if x == "R" || x == "C" || y == "R" || y == "C" {
                i += 1
                if i < tokens.count && !tokens[i].isEmpty {
                    dirty.insert(tokens[i])
                }
            }
            i += 1
        }
        untracked.sort()
        return (dirty: dirty, untracked: untracked)
    }

    private static func hasEphemeralUntrackedComponent(_ relPath: String) -> Bool {
        for component in relPath.split(separator: "/") {
            if component == ".DS_Store" || component == "xcuserdata" {
                return true
            }
        }
        return false
    }

    /// Returns all dirty paths (modified, staged, deleted, renamed, untracked) from `git status --porcelain=v1 -z`.
    public static func dirtyPaths(in repoPath: String) throws(XCLaneError) -> Set<String> {
        try worktreeStatus(in: repoPath).dirty
    }

    /// Returns paths differing between the index and `HEAD` (staged changes).
    public static func stagedPaths(in repoPath: String) throws(XCLaneError) -> Set<String> {
        let out = try runGit(["diff-index", "--cached", "--name-only", "-z", "HEAD"], in: repoPath, noOptionalLocks: true)
        return Set(splitNUL(out.stdout).filter { !$0.isEmpty })
    }

    /// Returns changed repository-relative paths for diff-aware testing (`--affected`),
    /// or `nil` when no prior commit exists to compare against (signaling full-test fallback).
    public static func changedPaths(
        in repoPath: String,
        baseRef: String?,
        currentDirty: Set<String>
    ) throws(XCLaneError) -> Set<String>? {
        if let baseRef, !baseRef.isEmpty {
            guard !baseRef.hasPrefix("-"),
                  !baseRef.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 })
            else {
                throw XCLaneError(
                    .usageError,
                    "Invalid --affected-base git ref '\(baseRef)'",
                    hint: "Pass a branch name, tag, or commit SHA (must not start with '-')."
                )
            }
            var changed = currentDirty
            if let out = try? runGit(["diff", "--name-only", "-z", "--end-of-options", "\(baseRef)...HEAD", "--"], in: repoPath, noOptionalLocks: true) {
                changed.formUnion(splitNUL(out.stdout).filter { !$0.isEmpty })
                return changed
            }
            let out = try runGit(["diff", "--name-only", "-z", "--end-of-options", baseRef, "--"], in: repoPath, noOptionalLocks: true)
            changed.formUnion(splitNUL(out.stdout).filter { !$0.isEmpty })
            return changed
        }

        if !currentDirty.isEmpty {
            return currentDirty
        }

        guard let out = try? runGit(["diff", "--name-only", "-z", "--end-of-options", "HEAD~1", "HEAD", "--"], in: repoPath, noOptionalLocks: true) else {
            return nil
        }
        return Set(splitNUL(out.stdout).filter { !$0.isEmpty })
    }

    /// Lists untracked non-ignored files in the top-level repository (excluding `xcuserdata` and `.DS_Store`).
    public static func listUntrackedTopLevel(in repoPath: String) throws(XCLaneError) -> [String] {
        let untrackedArgs = ["ls-files", "--others", "--exclude-standard", "--exclude=xcuserdata", "--exclude=.DS_Store", "-z"]
        let out = try runGit(untrackedArgs, in: repoPath, noOptionalLocks: true)
        return splitNUL(out.stdout).filter { !$0.isEmpty }.sorted()
    }

    /// Lists untracked non-ignored files in `repoPath`, optionally reusing pre-discovered submodule paths.
    public static func listUntracked(in repoPath: String, submodules: [String]? = nil) throws(XCLaneError) -> [String] {
        var result = try listUntrackedRecursive(in: repoPath, prefix: "", precomputedSubmodules: submodules)
        result.sort()
        return result
    }

    private static func listUntrackedRecursive(
        in repoPath: String,
        prefix: String,
        precomputedSubmodules: [String]? = nil
    ) throws(XCLaneError) -> [String] {
        let untrackedArgs = ["ls-files", "--others", "--exclude-standard", "--exclude=xcuserdata", "--exclude=.DS_Store", "-z"]
        let out = try runGit(untrackedArgs, in: repoPath, noOptionalLocks: true)
        var results: [String] = []
        for rel in splitNUL(out.stdout) where !rel.isEmpty {
            results.append(prefix.isEmpty ? rel : "\(prefix)/\(rel)")
        }

        if let precomputedSubmodules, prefix.isEmpty {
            for subRel in precomputedSubmodules {
                let subFull = URL(fileURLWithPath: repoPath).appendingPathComponent(subRel).path
                let nestedOut = try runGit(untrackedArgs, in: subFull, noOptionalLocks: true)
                for rel in splitNUL(nestedOut.stdout) where !rel.isEmpty {
                    results.append("\(subRel)/\(rel)")
                }
            }
            return results
        }

        // Find checked-out submodules (gitlink mode 160000 in current repo index)
        let stageOut = try runGit(["ls-files", "-s", "-z"], in: repoPath, noOptionalLocks: true)
        let fm = FileManager.default
        for record in splitNUL(stageOut.stdout) {
            guard let tabIdx = record.firstIndex(of: "\t") else { continue }
            let meta = record[..<tabIdx].split(separator: " ")
            guard meta.count >= 3, meta[0] == "160000" else { continue }
            let subRel = String(record[record.index(after: tabIdx)...])
            let subFull = URL(fileURLWithPath: repoPath).appendingPathComponent(subRel).path
            let subGit = URL(fileURLWithPath: subFull).appendingPathComponent(".git").path
            if fm.fileExists(atPath: subGit) {
                let subPrefix = prefix.isEmpty ? subRel : "\(prefix)/\(subRel)"
                let nested = try listUntrackedRecursive(in: subFull, prefix: subPrefix)
                results.append(contentsOf: nested)
            }
        }

        return results
    }

    public static func listIgnored(in repoPath: String, pathspecs: [String]) throws(XCLaneError) -> [String] {
        let cleaned = pathspecs.filter { !$0.isEmpty }
        guard !cleaned.isEmpty else { return [] }
        var args = ["ls-files", "--others", "--ignored", "--exclude-standard", "-z", "--"]
        args.append(contentsOf: cleaned)
        let out = try runGit(args, in: repoPath, noOptionalLocks: true)
        return splitNUL(out.stdout).filter { !$0.isEmpty }.sorted()
    }

    public static func diffNames(in repoPath: String, from: String, to: String) throws(XCLaneError) -> Set<String> {
        if from == to { return [] }
        let out = try runGit(["diff", "--name-only", "-z", from, to], in: repoPath, noOptionalLocks: true)
        return Set(splitNUL(out.stdout).filter { !$0.isEmpty })
    }

    @discardableResult
    public static func ensureDetachedWorktree(
        repoWorktree: String,
        slotSrc: String,
        head: String,
        cleanUntracked: Bool = false
    ) throws(XCLaneError) -> Bool {
        let fm = FileManager.default
        let gitMarker = URL(fileURLWithPath: slotSrc).appendingPathComponent(".git").path

        if fm.fileExists(atPath: gitMarker) {
            // Fast path for warm builds: if slot gitdir exists, is locked, and HEAD already matches, skip git spawns
            if !cleanUntracked,
               let gitDir = resolveWorktreeGitDir(gitMarker: gitMarker, slotSrc: slotSrc)
            {
                var isDir: ObjCBool = false
                let lockFile = URL(fileURLWithPath: gitDir).appendingPathComponent("locked").path
                let headFile = URL(fileURLWithPath: gitDir).appendingPathComponent("HEAD").path
                if fm.fileExists(atPath: gitDir, isDirectory: &isDir), isDir.boolValue,
                   fm.fileExists(atPath: lockFile),
                   let currentHeadText = try? String(contentsOfFile: headFile, encoding: .utf8),
                   currentHeadText.trimmingCharacters(in: .whitespacesAndNewlines) == head
                {
                    return false
                }
            }

            // Verify it's a working git worktree
            if let check = try? ProcessRunner.runSync(
                executable: "git",
                arguments: ["--no-optional-locks", "rev-parse", "--is-inside-work-tree"],
                cwd: slotSrc,
                env: gitEnv()
            ), check.exitCode == 0 {
                // Skip spawning `git worktree lock` on warm builds if already locked
                if !isWorktreeLockFilePresent(gitMarker: gitMarker, slotSrc: slotSrc) {
                    _ = try? ProcessRunner.runSync(
                        executable: "git",
                        arguments: ["worktree", "lock", "--reason", "xclane warm slot", slotSrc],
                        cwd: repoWorktree,
                        env: gitEnv()
                    )
                }
                if cleanUntracked {
                    _ = try runGit(["reset", "--hard", "--quiet", head], in: slotSrc)
                    _ = try runGit(["clean", "-fd", "--quiet"], in: slotSrc)
                } else {
                    let currentHead = try? headCommit(in: slotSrc)
                    if currentHead != head {
                        try resetMixed(in: slotSrc, head: head)
                    }
                }
                return false
            }
            try? fm.removeItem(atPath: slotSrc)
        } else if fm.fileExists(atPath: slotSrc) {
            try? fm.removeItem(atPath: slotSrc)
        }

        let parent = URL(fileURLWithPath: slotSrc).deletingLastPathComponent().path
        do {
            try fm.createDirectory(atPath: parent, withIntermediateDirectories: true)
        } catch {
            throw XCLaneError(
                .syncFailed,
                "Failed to create slot parent directory \(parent): \(error.localizedDescription)",
                details: ["path": parent]
            )
        }

        _ = try runGit(["worktree", "add", "-f", "--detach", slotSrc, head], in: repoWorktree)
        _ = try runGit(
            ["worktree", "lock", "--reason", "xclane warm slot", slotSrc],
            in: repoWorktree
        )
        return true
    }

    public static func unlockWorktree(in repoPath: String, slotSrc: String) {
        let res = try? ProcessRunner.runSync(
            executable: "git",
            arguments: ["worktree", "unlock", slotSrc],
            cwd: repoPath,
            env: gitEnv()
        )
        if res?.exitCode != 0 {
            let resolved = URL(fileURLWithPath: slotSrc).resolvingSymlinksInPath().path
            if resolved != slotSrc {
                _ = try? ProcessRunner.runSync(
                    executable: "git",
                    arguments: ["worktree", "unlock", resolved],
                    cwd: repoPath,
                    env: gitEnv()
                )
            }
        }
    }

    public static func resetMixed(in repoPath: String, head: String) throws(XCLaneError) {
        _ = try runGit(["reset", "--mixed", "--quiet", head], in: repoPath)
    }

    public static func pruneWorktrees(in repoPath: String) throws(XCLaneError) {
        _ = try runGit(["worktree", "prune"], in: repoPath)
    }

    public static func listWorktreePaths(in repoPath: String) -> [String] {
        guard let out = try? runGit(["worktree", "list", "--porcelain"], in: repoPath, noOptionalLocks: true) else {
            return []
        }
        var paths: [String] = []
        for rawLine in out.stdout.split(whereSeparator: \.isNewline) {
            let line = String(rawLine)
            if line.hasPrefix("worktree ") {
                let raw = String(line.dropFirst("worktree ".count))
                let resolved = URL(fileURLWithPath: raw).resolvingSymlinksInPath().path
                if !resolved.isEmpty {
                    paths.append(resolved)
                }
            }
        }
        return paths
    }

    private static func resolveWorktreeGitDir(gitMarker: String, slotSrc: String) -> String? {
        guard let text = try? String(contentsOfFile: gitMarker, encoding: .utf8) else {
            return nil
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("gitdir:") else {
            return nil
        }
        let gitDir = trimmed.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespaces)
        guard !gitDir.isEmpty else { return nil }
        if gitDir.hasPrefix("/") {
            return gitDir
        }
        return URL(fileURLWithPath: slotSrc).appendingPathComponent(gitDir).standardizedFileURL.path
    }

    private static func isWorktreeLockFilePresent(gitMarker: String, slotSrc: String) -> Bool {
        guard let gitDir = resolveWorktreeGitDir(gitMarker: gitMarker, slotSrc: slotSrc) else {
            return false
        }
        let lockFile = URL(fileURLWithPath: gitDir).appendingPathComponent("locked").path
        return FileManager.default.fileExists(atPath: lockFile)
    }

    private static func splitNUL(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        return text.split(separator: "\0", omittingEmptySubsequences: true).map(String.init)
    }
}
