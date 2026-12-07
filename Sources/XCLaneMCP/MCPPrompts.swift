import Foundation

/// Defines reusable MCP prompts exposed via `prompts/list` and `prompts/get`
/// (surfacing as `/mcp__xclane__*` slash commands in Claude Code and prompt
/// templates in Codex / Claude Desktop).
enum MCPPrompts {
    private struct PromptSpec: Sendable {
        let name: String
        let title: String
        let description: String
        let arguments: [(name: String, description: String, required: Bool)]
        let render: @Sendable ([String: String]) -> String
    }

    private static let specs: [PromptSpec] = [
        PromptSpec(
            name: "build",
            title: "Build with XCLane",
            description: "Build an Xcode scheme inside a warm, synchronized XCLane build lane.",
            arguments: [
                ("scheme", "Optional Xcode scheme name", false),
                ("cwd", "Optional working directory inside the git worktree", false),
                ("fastAgent", "Pass 'true' to skip dSYMs and debug dylib for fast iteration", false),
            ],
            render: { args in
                var clauses = ["Use `xclane_build` (never raw `xcodebuild`) to build the project"]
                if let scheme = nonEmpty(args["scheme"]) {
                    clauses.append("with `scheme: \"\(scheme)\"`")
                }
                if let cwd = nonEmpty(args["cwd"]) {
                    clauses.append("in `cwd: \"\(cwd)\"`")
                }
                if let fast = nonEmpty(args["fastAgent"]) {
                    clauses.append("with `fastAgent: \(fast == "true" ? "true" : "false")`")
                }
                return clauses.joined(separator: " ")
                    + ". Report the lane used, duration, and any compiler errors or warnings with `file:line`."
            }
        ),
        PromptSpec(
            name: "test",
            title: "Test with XCLane",
            description: "Run Xcode tests in an isolated XCLane simulator lane (supports sharding and PIFCache affected filtering).",
            arguments: [
                ("scheme", "Optional Xcode scheme name", false),
                ("cwd", "Optional working directory inside the git worktree", false),
                ("shards", "Optional number of parallel simulator shards", false),
                ("affected", "Pass 'true' to run only test targets impacted by git changes", false),
            ],
            render: { args in
                var clauses = ["Use `xclane_test` to run the test suite"]
                if let scheme = nonEmpty(args["scheme"]) {
                    clauses.append("for `scheme: \"\(scheme)\"`")
                }
                if let cwd = nonEmpty(args["cwd"]) {
                    clauses.append("in `cwd: \"\(cwd)\"`")
                }
                if let shards = nonEmpty(args["shards"]) {
                    clauses.append("with `shards: \(shards)`")
                }
                if let affected = nonEmpty(args["affected"]) {
                    clauses.append("with `affected: \(affected == "true" ? "true" : "false")`")
                }
                return clauses.joined(separator: " ")
                    + ". If auto-backgrounded, poll with `xclane_job(action: \"wait\")`. Summarize passed, failed, and skipped counts plus any failing tests."
            }
        ),
        PromptSpec(
            name: "fix-build",
            title: "Build & Fix Failures",
            description: "Build with XCLane, inspect compiler or test failures, and fix them.",
            arguments: [
                ("scheme", "Optional Xcode scheme name", false),
                ("cwd", "Optional working directory inside the git worktree", false),
            ],
            render: { args in
                var target = "the current workspace"
                if let cwd = nonEmpty(args["cwd"]) {
                    target = "`\(cwd)`"
                }
                let schemeNote = nonEmpty(args["scheme"]).map { " (`scheme: \"\($0)\"`)" } ?? ""
                return "Run `xclane_build`\(schemeNote) in \(target) with `fastAgent: true`. If any compiler errors or warnings appear, read the failing files at the reported `file:line` locations, fix the root cause, and re-run `xclane_build` to verify a clean build."
            }
        ),
        PromptSpec(
            name: "status",
            title: "XCLane Status",
            description: "Inspect active machine permits, Xcode GUI state, warm build lanes, and managed simulators.",
            arguments: [
                ("cwd", "Optional working directory inside the target git repo", false),
                ("sizes", "Pass 'true' to calculate physical disk usage", false),
            ],
            render: { args in
                var parts = ["Call `xclane_status`"]
                if let cwd = nonEmpty(args["cwd"]) {
                    parts.append("with `cwd: \"\(cwd)\"`")
                }
                if let sizes = nonEmpty(args["sizes"]) {
                    parts.append("and `sizes: \(sizes == "true" ? "true" : "false")`")
                }
                return parts.joined(separator: " ")
                    + " and summarize active permits, Xcode GUI status, lane warmness, and managed simulator leases."
            }
        ),
        PromptSpec(
            name: "doctor",
            title: "XCLane Doctor",
            description: "Run toolchain, configuration, environment stability, and build-profile diagnostics.",
            arguments: [
                ("cwd", "Optional working directory inside the target git repo", false),
                ("profile", "Pass 'true' to profile build.db task timings and .xcbuilddata bloat", false),
            ],
            render: { args in
                var parts = ["Call `xclane_doctor` with `checkEnv: true`"]
                if let cwd = nonEmpty(args["cwd"]) {
                    parts.append("`cwd: \"\(cwd)\"`")
                }
                if let profile = nonEmpty(args["profile"]) {
                    parts.append("`profile: \(profile == "true" ? "true" : "false")`")
                }
                return parts.joined(separator: ", ")
                    + ". Report any failed checks, env diffs, slow build tasks, or `.xcbuilddata` recommendations."
            }
        ),
    ]

    static func list() -> [JSONValue] {
        specs.map { spec in
            .object([
                "name": .string(spec.name),
                "title": .string(spec.title),
                "description": .string(spec.description),
                "arguments": .array(spec.arguments.map { arg in
                    .object([
                        "name": .string(arg.name),
                        "description": .string(arg.description),
                        "required": .bool(arg.required),
                    ])
                }),
            ])
        }
    }

    static func get(name: String, arguments: [String: String]) -> (description: String, text: String)? {
        guard let spec = specs.first(where: { $0.name == name }) else {
            return nil
        }
        return (description: spec.description, text: spec.render(arguments))
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty
        else {
            return nil
        }
        return trimmed
    }
}
