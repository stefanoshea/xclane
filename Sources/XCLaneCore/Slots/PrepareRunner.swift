import CryptoKit
import Foundation

public struct PrepareRunResult: Sendable, Equatable {
    public let executed: [String]
    public let skipped: [String]

    public init(executed: [String] = [], skipped: [String] = []) {
        self.executed = executed
        self.skipped = skipped
    }
}

public enum PrepareRunner {
    /// Runs automatic Tuist detection (if `Tuist.swift` exists) and any `.xclane.json` `prepare` steps.
    /// Skips steps whose input hash matches `state.prepared[step.name]` and whose declared outputs exist.
    /// Snapshots existing outputs before running and restores mtimes of byte-identical files afterward.
    public static func runIfNeeded(
        slotSrc: String,
        projectConfig: ProjectConfig,
        env: [String: String],
        state: inout SlotState,
        onLog: (@Sendable (String) -> Void)? = nil
    ) throws(XCLaneError) -> PrepareRunResult {
        var steps = detectAutoSteps(in: slotSrc)
        let explicitNames = Set(projectConfig.prepare.map(\.name))
        steps = steps.filter { !explicitNames.contains($0.name) }
        steps.append(contentsOf: projectConfig.prepare)

        guard !steps.isEmpty else {
            return PrepareRunResult()
        }

        var executed: [String] = []
        var skipped: [String] = []

        for step in steps {
            let inputPaths = resolvePaths(step.inputs, in: slotSrc)
            let outputCandidates = resolveOutputCandidates(step.outputs, in: slotSrc)
            let outputPaths = outputCandidates.filter { FileManager.default.fileExists(atPath: $0) }
            let inputHash = computeInputsHash(paths: inputPaths, root: slotSrc)

            let previousHashes = state.prepared[step.name]
            let outputsPresent = step.outputs.isEmpty
                || (!outputCandidates.isEmpty && outputPaths.count == outputCandidates.count)

            if previousHashes == [inputHash], outputsPresent {
                skipped.append(step.name)
                continue
            }

            onLog?("Running prepare step '\(step.name)': \(step.run.joined(separator: " "))")

            let snapshotTargets = collectSnapshotFiles(paths: outputPaths)
            let beforeSnapshot = WorktreeMirror.snapshotFileHashes(paths: snapshotTargets)

            guard let executable = step.run.first else {
                throw XCLaneError(.prepareFailed, "Prepare step '\(step.name)' has an empty command")
            }
            let arguments = Array(step.run.dropFirst())
            let output = try ProcessRunner.runSync(
                executable: executable,
                arguments: arguments,
                cwd: slotSrc,
                env: env
            )

            if output.exitCode != 0 {
                let detail = output.stderr.isEmpty ? output.stdout : output.stderr
                throw XCLaneError(
                    .prepareFailed,
                    "Prepare step '\(step.name)' failed (exit \(output.exitCode)): \(detail.trimmingCharacters(in: .whitespacesAndNewlines))",
                    details: [
                        "step": step.name,
                        "exitCode": "\(output.exitCode)",
                    ]
                )
            }

            WorktreeMirror.restoreMtimes(before: beforeSnapshot)
            state.prepared[step.name] = [inputHash]
            executed.append(step.name)
        }

        return PrepareRunResult(executed: executed, skipped: skipped)
    }

    public static func detectAutoSteps(in slotSrc: String) -> [PrepareStepConfig] {
        let fm = FileManager.default
        let tuistSwift = URL(fileURLWithPath: slotSrc).appendingPathComponent("Tuist.swift").path
        let tuistDir = URL(fileURLWithPath: slotSrc).appendingPathComponent("Tuist").path
        guard fm.fileExists(atPath: tuistSwift) || fm.fileExists(atPath: tuistDir) else {
            return []
        }

        let usesMise = miseMentionsTuist(in: slotSrc)
        let command = usesMise
            ? ["mise", "exec", "--", "tuist", "generate", "--no-open"]
            : ["tuist", "generate", "--no-open"]

        var inputs = ["Tuist.swift", "Project.swift", "Workspace.swift", "Tuist/Package.swift", "Tuist/Package.resolved"]
        if usesMise {
            inputs.append(contentsOf: ["mise.toml", ".mise.toml", ".tool-versions"])
        }

        return [
            PrepareStepConfig(
                name: "tuist",
                run: command,
                inputs: inputs,
                outputs: []
            )
        ]
    }

    private static func miseMentionsTuist(in slotSrc: String) -> Bool {
        let candidates = ["mise.toml", ".mise.toml", ".tool-versions"]
        for file in candidates {
            let full = URL(fileURLWithPath: slotSrc).appendingPathComponent(file).path
            if let text = try? String(contentsOfFile: full, encoding: .utf8),
               text.localizedCaseInsensitiveContains("tuist")
            {
                return true
            }
        }
        return false
    }

    private static func resolvePaths(_ patterns: [String], in root: String) -> [String] {
        let fm = FileManager.default
        var resolved: [String] = []
        for pattern in patterns {
            let full = pattern.hasPrefix("/")
                ? pattern
                : URL(fileURLWithPath: root).appendingPathComponent(pattern).standardizedFileURL.path
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: full, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                resolved.append(contentsOf: collectSnapshotFiles(paths: [full]))
            } else {
                resolved.append(full)
            }
        }
        return Array(Set(resolved)).sorted()
    }

    private static func resolveOutputCandidates(_ patterns: [String], in root: String) -> [String] {
        let canonicalRoot = URL(fileURLWithPath: root).standardizedFileURL.path
        let resolvedRoot = URL(fileURLWithPath: canonicalRoot).resolvingSymlinksInPath().path
        let prefix = canonicalRoot == "/" ? "/" : canonicalRoot + "/"
        let realPrefix = resolvedRoot == "/" ? "/" : resolvedRoot + "/"

        var candidates: [String] = []
        for pattern in patterns where !pattern.isEmpty && !pattern.hasPrefix("/") {
            let full = URL(fileURLWithPath: canonicalRoot).appendingPathComponent(pattern).standardizedFileURL.path
            guard full == canonicalRoot || full.hasPrefix(prefix) else {
                continue
            }
            let realPath = URL(fileURLWithPath: full).resolvingSymlinksInPath().path
            guard realPath == resolvedRoot || realPath.hasPrefix(realPrefix) else {
                continue
            }
            candidates.append(full)
        }
        return Array(Set(candidates)).sorted()
    }

    private static func collectSnapshotFiles(paths: [String]) -> [String] {
        let fm = FileManager.default
        var files: [String] = []
        for path in paths {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: path, isDirectory: &isDir) else { continue }
            if !isDir.boolValue {
                files.append(path)
                continue
            }
            if let enumerator = fm.enumerator(atPath: path) {
                while let rel = enumerator.nextObject() as? String {
                    let candidate = URL(fileURLWithPath: path).appendingPathComponent(rel).path
                    var childIsDir: ObjCBool = false
                    if fm.fileExists(atPath: candidate, isDirectory: &childIsDir), !childIsDir.boolValue {
                        files.append(candidate)
                    }
                }
            }
        }
        return files.sorted()
    }

    private static func computeInputsHash(paths: [String], root: String) -> String {
        var hasher = SHA256()
        let prefix = root.hasSuffix("/") ? root : root + "/"
        for path in paths.sorted() {
            let rel = path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : path
            hasher.update(data: Data(rel.utf8))
            hasher.update(data: Data([0]))
            if let digest = WorktreeMirror.sha256Hex(at: path) {
                hasher.update(data: Data(digest.utf8))
            } else if let stat = WorktreeMirror.statFile(at: path) {
                hasher.update(data: Data("\(stat.size):\(stat.mtimeNs)".utf8))
            }
            hasher.update(data: Data([0]))
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
