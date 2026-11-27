import Foundation

public enum GitClient {
    private static func gitEnv() -> [String: String] {
        EnvSanitizer.stripGitRepoVars(ProcessInfo.processInfo.environment)
    }

    private static func runGit(
        _ arguments: [String],
        in repoPath: String,
        errorCode: XCLaneErrorCode = .syncFailed
    ) throws(XCLaneError) -> ProcessOutput {
        let output = try ProcessRunner.runSync(
            executable: "git",
            arguments: arguments,
            cwd: repoPath,
            env: gitEnv()
        )
        guard output.exitCode == 0 else {
            throw XCLaneError(
                errorCode,
                "git \(arguments.joined(separator: " ")) failed (exit \(output.exitCode)): \(output.stderr.trimmingCharacters(in: .whitespacesAndNewlines))",
                details: [
                    "cwd": repoPath,
                    "exitCode": "\(output.exitCode)",
                ]
            )
        }
        return output
    }

    public static func resolveRepo(from path: String, root: String) throws(XCLaneError) -> RepoIdentity {
        let toplevelOut = try runGit(
            ["rev-parse", "--show-toplevel"],
            in: path,
            errorCode: .notARepository
        )
        let rawWorktree = toplevelOut.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawWorktree.isEmpty else {
            throw XCLaneError(.notARepository, "Directory is not inside a git worktree: \(path)")
        }
        let worktree = URL(fileURLWithPath: rawWorktree).resolvingSymlinksInPath().path

        let commonDirOut = try runGit(
            ["rev-parse", "--git-common-dir"],
            in: worktree,
            errorCode: .notARepository
        )
        let rawCommonDir = commonDirOut.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        let commonURL: URL
        if rawCommonDir.hasPrefix("/") {
            commonURL = URL(fileURLWithPath: rawCommonDir).resolvingSymlinksInPath()
        } else {
            commonURL = URL(fileURLWithPath: worktree)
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
        let out = try runGit(["rev-parse", "HEAD"], in: repoPath)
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
        let out = try runGit(["ls-files", "-s", "-z"], in: repoPath)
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

    /// Returns all dirty paths (modified, staged, deleted, renamed, untracked) from `git status --porcelain=v1 -z`.
    public static func dirtyPaths(in repoPath: String) throws(XCLaneError) -> Set<String> {
        let out = try runGit(["status", "--porcelain=v1", "-z"], in: repoPath)
        let tokens = splitNUL(out.stdout)
        var paths: Set<String> = []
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
                paths.insert(path)
            }
            if x == "R" || x == "C" || y == "R" || y == "C" {
                i += 1
                if i < tokens.count && !tokens[i].isEmpty {
                    paths.insert(tokens[i])
                }
            }
            i += 1
        }
        return paths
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
        let out = try runGit(untrackedArgs, in: repoPath)
        var results: [String] = []
        for rel in splitNUL(out.stdout) where !rel.isEmpty {
            results.append(prefix.isEmpty ? rel : "\(prefix)/\(rel)")
        }

        if let precomputedSubmodules, prefix.isEmpty {
            for subRel in precomputedSubmodules {
                let subFull = URL(fileURLWithPath: repoPath).appendingPathComponent(subRel).path
                let nestedOut = try runGit(untrackedArgs, in: subFull)
                for rel in splitNUL(nestedOut.stdout) where !rel.isEmpty {
                    results.append("\(subRel)/\(rel)")
                }
            }
            return results
        }

        // Find checked-out submodules (gitlink mode 160000 in current repo index)
        let stageOut = try runGit(["ls-files", "-s", "-z"], in: repoPath)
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
        let out = try runGit(args, in: repoPath)
        return splitNUL(out.stdout).filter { !$0.isEmpty }.sorted()
    }

    public static func diffNames(in repoPath: String, from: String, to: String) throws(XCLaneError) -> Set<String> {
        if from == to { return [] }
        let out = try runGit(["diff", "--name-only", "-z", from, to], in: repoPath)
        return Set(splitNUL(out.stdout).filter { !$0.isEmpty })
    }

    public static func ensureDetachedWorktree(
        repoWorktree: String,
        slotSrc: String,
        head: String,
        cleanUntracked: Bool = false
    ) throws(XCLaneError) {
        let fm = FileManager.default
        let gitMarker = URL(fileURLWithPath: slotSrc).appendingPathComponent(".git").path

        if fm.fileExists(atPath: gitMarker) {
            // Verify it's a working git worktree
            if let check = try? ProcessRunner.runSync(
                executable: "git",
                arguments: ["rev-parse", "--is-inside-work-tree"],
                cwd: slotSrc,
                env: gitEnv()
            ), check.exitCode == 0 {
                // Skip spawning `git worktree lock` on warm builds if already locked
                if !isWorktreeLockFilePresent(gitMarker: gitMarker) {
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
                return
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
        guard let out = try? runGit(["worktree", "list", "--porcelain"], in: repoPath) else {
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

    private static func isWorktreeLockFilePresent(gitMarker: String) -> Bool {
        guard let text = try? String(contentsOfFile: gitMarker, encoding: .utf8) else {
            return false
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("gitdir:") else {
            return false
        }
        let gitDir = trimmed.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespaces)
        guard !gitDir.isEmpty else { return false }
        let lockFile = URL(fileURLWithPath: gitDir).appendingPathComponent("locked").path
        return FileManager.default.fileExists(atPath: lockFile)
    }

    private static func splitNUL(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        return text.split(separator: "\0", omittingEmptySubsequences: true).map(String.init)
    }
}
