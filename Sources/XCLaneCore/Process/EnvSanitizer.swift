import CryptoKit
import Darwin
import Foundation

private struct HashedEnvSnapshot: Codable {
    let version: Int
    let hashes: [String: String]
}

public struct EnvDiffReport: Codable, Sendable, Equatable {
    public let changedKeys: [String]
    public let addedKeys: [String]
    public let removedKeys: [String]

    public var isClean: Bool {
        changedKeys.isEmpty && addedKeys.isEmpty && removedKeys.isEmpty
    }

    public init(changedKeys: [String], addedKeys: [String], removedKeys: [String]) {
        self.changedKeys = changedKeys
        self.addedKeys = addedKeys
        self.removedKeys = removedKeys
    }
}

public enum EnvSanitizer {
    public static let gitRepoVars: Set<String> = [
        "GIT_DIR",
        "GIT_WORK_TREE",
        "GIT_INDEX_FILE",
        "GIT_OBJECT_DIRECTORY",
        "GIT_ALTERNATE_OBJECT_DIRECTORIES",
        "GIT_COMMON_DIR",
        "GIT_PREFIX",
        "GIT_SUPER_PREFIX",
        "GIT_CEILING_DIRECTORIES",
        "GIT_DISCOVERY_ACROSS_FILESYSTEM",
        "GIT_NAMESPACE",
        "GIT_QUARANTINE_PATH",
    ]

    public static let volatileExactVars: Set<String> = [
        "OLDPWD",
        "SHLVL",
        "_",
        "TERM_SESSION_ID",
        "__CFBundleIdentifier",
        "CLAUDECODE",
    ]

    public static let volatilePrefixes: [String] = [
        "ITERM_",
        "TMUX",
        "XPC_",
        "AGY_",
        "ANTIGRAVITY_",
        "GEMINI_CLI_",
        "CLAUDE_",
        "CODEX_",
        "CURSOR_",
        "WINDSURF_",
        "AIDER_",
        "VSCODE_",
        "GHOSTTY_",
        "ZED_",
        "KITTY_",
        "WEZTERM_",
        "ALACRITTY_",
    ]

    public static let defaultAllowlistVars: Set<String> = [
        "PATH",
        "HOME",
        "USER",
        "LOGNAME",
        "SHELL",
        "TMPDIR",
        "LANG",
        "LC_ALL",
        "LC_CTYPE",
        "TERM",
        "TZ",
        "DEVELOPER_DIR",
        "SDKROOT",
        "TOOLCHAIN_DIR",
        "TOOLCHAINS",
        "XCODE_DEVELOPER_DIR_PATH",
        "SSH_AUTH_SOCK",
        "HTTP_PROXY",
        "HTTPS_PROXY",
        "NO_PROXY",
        "http_proxy",
        "https_proxy",
        "no_proxy",
        "SSL_CERT_FILE",
        "SSL_CERT_DIR",
        "CI",
        "PWD",
    ]

    public static func sanitize(
        _ rawEnv: [String: String],
        config: EnvConfig = EnvConfig(),
        cwd: String
    ) -> [String: String] {
        var result: [String: String] = [:]

        switch config.mode {
        case .strip:
            for (key, value) in rawEnv {
                if matchesAny(key, patterns: config.strip) {
                    continue
                }
                let explicitlyKept = matchesAny(key, patterns: config.keep)
                if !explicitlyKept && isDefaultStripped(key) {
                    continue
                }
                result[key] = value
            }

        case .allowlist:
            for (key, value) in rawEnv {
                if matchesAny(key, patterns: config.strip) {
                    continue
                }
                let explicitlyKept = matchesAny(key, patterns: config.keep)
                if explicitlyKept {
                    result[key] = value
                } else if defaultAllowlistVars.contains(key) && !isDefaultStripped(key) {
                    result[key] = value
                }
            }
        }

        result["PWD"] = cwd
        return result
    }

    public static func stripGitRepoVars(_ rawEnv: [String: String]) -> [String: String] {
        rawEnv.filter { !gitRepoVars.contains($0.key) }
    }

    public static func diffFromLast(
        sanitizedEnv: [String: String],
        statePath: String,
        recordCurrent: Bool = true
    ) -> EnvDiffReport {
        let currentHashes = sanitizedEnv.mapValues { sha256Hex($0) }

        let previousHashes: [String: String]?
        if let data = try? Data(contentsOf: URL(fileURLWithPath: statePath)) {
            if let v2 = try? JSONDecoder().decode(HashedEnvSnapshot.self, from: data) {
                previousHashes = v2.hashes
            } else if let legacy = try? JSONDecoder().decode([String: String].self, from: data) {
                previousHashes = legacy.mapValues { sha256Hex($0) }
            } else {
                previousHashes = nil
            }
        } else {
            previousHashes = nil
        }

        if recordCurrent {
            writeHashedEnvAtomically(
                HashedEnvSnapshot(version: 2, hashes: currentHashes),
                to: statePath
            )
        }

        guard let previousHashes else {
            return EnvDiffReport(changedKeys: [], addedKeys: [], removedKeys: [])
        }

        var changed: [String] = []
        var added: [String] = []
        var removed: [String] = []

        for (key, hash) in currentHashes {
            if let prevHash = previousHashes[key] {
                if prevHash != hash {
                    changed.append(key)
                }
            } else {
                added.append(key)
            }
        }
        for key in previousHashes.keys where currentHashes[key] == nil {
            removed.append(key)
        }

        return EnvDiffReport(
            changedKeys: changed.sorted(),
            addedKeys: added.sorted(),
            removedKeys: removed.sorted()
        )
    }

    private static func isDefaultStripped(_ key: String) -> Bool {
        if gitRepoVars.contains(key) || volatileExactVars.contains(key) {
            return true
        }
        for prefix in volatilePrefixes where key.hasPrefix(prefix) {
            return true
        }
        return false
    }

    private static func matchesAny(_ key: String, patterns: [String]) -> Bool {
        for pattern in patterns where !pattern.isEmpty {
            if pattern.hasSuffix("*") {
                let prefix = String(pattern.dropLast())
                if key.hasPrefix(prefix) {
                    return true
                }
            } else if key == pattern {
                return true
            }
        }
        return false
    }

    private static func sha256Hex(_ value: String) -> String {
        let digest = SHA256.hash(data: Data(value.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func writeHashedEnvAtomically(_ snapshot: HashedEnvSnapshot, to statePath: String) {
        let url = URL(fileURLWithPath: statePath)
        let parent = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(snapshot) else { return }
        let tmp = parent.appendingPathComponent(
            "\(url.lastPathComponent).tmp.\(getpid()).\(UUID().uuidString.prefix(8))"
        )
        do {
            try data.write(to: tmp, options: .atomic)
            _ = Darwin.chmod(tmp.path, 0o600)
            _ = Darwin.rename(tmp.path, url.path)
        } catch {
            try? FileManager.default.removeItem(at: tmp)
        }
    }
}
