import Foundation
import Testing
@testable import XCLaneCore

@Suite("EnvSanitizer")
struct EnvSanitizerTests {
    @Test("Strips git repo vars and volatile shell/agent vars and sets PWD")
    func stripsVolatileAndGitVars() {
        let raw: [String: String] = [
            "PATH": "/usr/bin:/bin",
            "HOME": "/Users/test",
            "MY_CUSTOM_FLAG": "1",
            "GIT_DIR": "/tmp/repo/.git",
            "GIT_WORK_TREE": "/tmp/repo",
            "GIT_INDEX_FILE": "/tmp/index",
            "OLDPWD": "/tmp/old",
            "SHLVL": "3",
            "_": "/usr/bin/env",
            "TERM_SESSION_ID": "abc",
            "ITERM_SESSION_ID": "iterm-1",
            "TMUX": "/tmp/tmux-1",
            "TMUX_PANE": "%1",
            "XPC_SERVICE_NAME": "com.apple.test",
            "__CFBundleIdentifier": "com.test.app",
            "AGY_SESSION": "1",
            "ANTIGRAVITY_TOKEN": "secret",
            "GEMINI_CLI_MODE": "interactive",
            "CLAUDE_API_KEY": "secret",
            "CLAUDECODE": "1",
            "CODEX_ENV": "1",
            "CURSOR_TRACE_ID": "1",
            "WINDSURF_ID": "1",
            "AIDER_MODEL": "1",
            "VSCODE_IPC_HOOK": "1",
            "GHOSTTY_RESOURCES_DIR": "1",
            "ZED_TERM": "1",
            "KITTY_WINDOW_ID": "1",
            "WEZTERM_PANE": "1",
            "ALACRITTY_SOCKET": "1",
        ]

        let sanitized = EnvSanitizer.sanitize(raw, config: EnvConfig(), cwd: "/slots/1/src")

        #expect(sanitized["PATH"] == "/usr/bin:/bin")
        #expect(sanitized["HOME"] == "/Users/test")
        #expect(sanitized["MY_CUSTOM_FLAG"] == "1")
        #expect(sanitized["PWD"] == "/slots/1/src")

        for stripped in [
            "GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE",
            "OLDPWD", "SHLVL", "_", "TERM_SESSION_ID",
            "ITERM_SESSION_ID", "TMUX", "TMUX_PANE", "XPC_SERVICE_NAME",
            "__CFBundleIdentifier", "AGY_SESSION", "ANTIGRAVITY_TOKEN",
            "GEMINI_CLI_MODE", "CLAUDE_API_KEY", "CLAUDECODE",
            "CODEX_ENV", "CURSOR_TRACE_ID", "WINDSURF_ID", "AIDER_MODEL",
            "VSCODE_IPC_HOOK", "GHOSTTY_RESOURCES_DIR", "ZED_TERM",
            "KITTY_WINDOW_ID", "WEZTERM_PANE", "ALACRITTY_SOCKET",
        ] {
            #expect(sanitized[stripped] == nil, "Expected \(stripped) to be stripped")
        }
    }

    @Test("Supports allowlist mode, keep patterns, and strip patterns")
    func allowlistAndOverrides() {
        let raw: [String: String] = [
            "PATH": "/usr/bin",
            "HOME": "/Users/test",
            "DEVELOPER_DIR": "/Applications/Xcode.app/Contents/Developer",
            "APP_SECRET_A": "a",
            "APP_SECRET_B": "b",
            "RANDOM_VAR": "drop",
            "CLAUDE_KEEP_ME": "yes",
        ]

        let config = EnvConfig(
            mode: .allowlist,
            keep: ["APP_SECRET_*", "CLAUDE_KEEP_ME"],
            strip: ["APP_SECRET_B"]
        )

        let sanitized = EnvSanitizer.sanitize(raw, config: config, cwd: "/slot/src")
        #expect(sanitized["PATH"] == "/usr/bin")
        #expect(sanitized["DEVELOPER_DIR"] == "/Applications/Xcode.app/Contents/Developer")
        #expect(sanitized["APP_SECRET_A"] == "a")
        #expect(sanitized["APP_SECRET_B"] == nil)
        #expect(sanitized["RANDOM_VAR"] == nil)
        #expect(sanitized["CLAUDE_KEEP_ME"] == "yes")
        #expect(sanitized["PWD"] == "/slot/src")
    }

    @Test("diffFromLast reports clean baseline and detects changes, additions, removals")
    func diffFromLastTracking() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("xclane-env-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let statePath = dir.appendingPathComponent(".last-env.json").path

        let env1 = ["PATH": "/usr/bin", "HOME": "/Users/a", "FOO": "1"]
        let report1 = EnvSanitizer.diffFromLast(sanitizedEnv: env1, statePath: statePath)
        #expect(report1.isClean)

        let report2 = EnvSanitizer.diffFromLast(sanitizedEnv: env1, statePath: statePath)
        #expect(report2.isClean)

        let env2 = ["PATH": "/opt/bin", "HOME": "/Users/a", "BAR": "2"]
        let report3 = EnvSanitizer.diffFromLast(sanitizedEnv: env2, statePath: statePath)
        #expect(!report3.isClean)
        #expect(report3.changedKeys == ["PATH"])
        #expect(report3.addedKeys == ["BAR"])
        #expect(report3.removedKeys == ["FOO"])
    }

    @Test("Slot-scoped env diffing ignores PWD and slot-only XCLANE vars across worktrees")
    func slotEnvDiffStabilityAcrossWorktrees() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("xclane-env-slot-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let statePath = dir.appendingPathComponent(".last-env.json").path
        let rawA = ["PATH": "/usr/bin:/bin", "HOME": "/Users/test", "AGY_SESSION": "a", "XCLANE_WORKTREE": "/wt-a"]
        let rawB = ["PATH": "/usr/bin:/bin", "HOME": "/Users/test", "AGY_SESSION": "b", "XCLANE_WORKTREE": "/wt-b"]

        var envA = EnvSanitizer.sanitize(rawA, config: EnvConfig(), cwd: "/slots/1/src")
        envA.removeValue(forKey: "XCLANE_WORKTREE")
        envA.removeValue(forKey: "PWD")
        #expect(EnvSanitizer.diffFromLast(sanitizedEnv: envA, statePath: statePath).isClean)

        var envB = EnvSanitizer.sanitize(rawB, config: EnvConfig(), cwd: "/slots/2/src")
        envB.removeValue(forKey: "XCLANE_WORKTREE")
        envB.removeValue(forKey: "PWD")
        #expect(EnvSanitizer.diffFromLast(sanitizedEnv: envB, statePath: statePath, recordCurrent: false).isClean)
    }
}
