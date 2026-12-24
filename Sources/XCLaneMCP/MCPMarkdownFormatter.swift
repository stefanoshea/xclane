import Foundation
import XCLaneCore

/// Formats `xclane` tool responses into concise, readable Markdown for any MCP client's
/// `content[0].text` while preserving every actionable identifier (`jobId`, `logPath`,
/// `lane`, `udid`, `exitCode`, `skippedReason`, `error.code`, `file:line`).
enum MCPMarkdownFormatter {
  static func formatBuildSummary(_ s: BuildSummary, summary: String) -> String {
    var lines: [String] = []
    let icon = s.ok ? "✅" : "❌"
    lines.append("### \(icon) \(summary)")

    var meta: [String] = [
      "**Lane:** `\(s.slot)`",
      "**Duration:** \(String(format: "%.1fs", s.durationSeconds))",
      "**Exit:** `\(s.exitCode)`",
    ]
    if let sim = s.simulator, !sim.isEmpty {
      meta.append("**Simulator:** `\(sim)`")
    }
    if s.compiledSwiftFiles > 0 {
      meta.append("**Compiled Swift:** \(s.compiledSwiftFiles)")
    }
    if s.syncedFiles > 0 {
      meta.append("**Synced:** \(s.syncedFiles)")
    }
    lines.append(meta.joined(separator: " · "))

    if let t = s.timings {
      lines.append(
        "**Timings:** setup \(fmtSec(t.setupSeconds)), acquire \(fmtSec(t.acquireSeconds)), sync \(fmtSec(t.syncSeconds)), prepare \(fmtSec(t.prepareSeconds)), command \(fmtSec(t.commandSeconds)), write-back \(fmtSec(t.writeBackSeconds))"
      )
    }

    if let affected = s.affectedTargets, !affected.isEmpty {
      lines.append("**Affected Targets:** \(affected.map { "`\($0)`" }.joined(separator: ", "))")
    }

    if let tests = s.tests {
      let testIcon = tests.failed == 0 ? "✅" : "❌"
      lines.append(
        "\n**Tests (\(testIcon)):** \(tests.passed) passed · \(tests.failed) failed · \(tests.skipped) skipped"
      )
      if !tests.failures.isEmpty {
        lines.append("\n#### Failing Tests")
        for failure in tests.failures.prefix(20) {
          let loc = formatFileLine(file: failure.file, line: failure.line)
          let locSuffix = loc.isEmpty ? "" : " (`\(loc)`)"
          lines.append("- **\(failure.testName)**\(locSuffix): \(failure.message)")
        }
        if tests.failures.count > 20 {
          lines.append("- …and \(tests.failures.count - 20) more test failure(s)")
        }
      }
    }

    if let shards = s.shards, !shards.isEmpty {
      lines.append("\n#### Shards (\(shards.count))")
      for shard in shards {
        let simLabel: String
        if let name = shard.simulatorName, !name.isEmpty {
          simLabel = "\(name) · `\(shard.simulator)`"
        } else {
          simLabel = "`\(shard.simulator)`"
        }
        let shardIcon = shard.failed == 0 && shard.exitCode == 0 ? "✅" : "❌"
        let exitNote = shard.exitCode == 0 ? "" : " · exit `\(shard.exitCode)`"
        let logNote = shard.logPath.flatMap { $0.isEmpty ? nil : " · log: `\($0)`" } ?? ""
        lines.append(
          "- \(shardIcon) Shard \(shard.shard) (\(simLabel)): \(shard.passed) passed, \(shard.failed) failed, \(shard.skipped) skipped (\(fmtSec(shard.durationSeconds)))\(exitNote)\(logNote)"
        )
      }
    }

    if !s.errors.isEmpty {
      lines.append("\n#### Errors (\(s.errors.count))")
      for err in s.errors.prefix(15) {
        let loc = formatFileLineCol(file: err.file, line: err.line, column: err.column)
        let prefix = loc.isEmpty ? "" : "`\(loc)`: "
        lines.append("- \(prefix)\(err.message)")
      }
      if s.errors.count > 15 {
        lines.append("- …and \(s.errors.count - 15) more error(s)")
      }
    }

    if s.warningCount > 0 || !s.warnings.isEmpty {
      let count = max(s.warningCount, s.warnings.count)
      if let wb = s.warningBreakdown {
        lines.append(
          "\n#### Warnings (\(count) total: \(wb.appWarningCount) app · \(wb.packageWarningCount) package · \(wb.toolchainWarningCount) toolchain)"
        )
        for warn in wb.appWarnings.prefix(15) {
          let loc = formatFileLineCol(file: warn.file, line: warn.line, column: warn.column)
          let prefix = loc.isEmpty ? "" : "`\(loc)`: "
          lines.append("- [app] \(prefix)\(warn.message)")
        }
        if wb.appWarningCount > 15 {
          lines.append("- …and \(wb.appWarningCount - 15) more app warning(s)")
        }
        if wb.appWarningCount == 0 {
          for warn in (wb.packageWarnings + wb.toolchainWarnings).prefix(5) {
            let loc = formatFileLineCol(file: warn.file, line: warn.line, column: warn.column)
            let prefix = loc.isEmpty ? "" : "`\(loc)`: "
            lines.append("- \(prefix)\(warn.message)")
          }
        } else if wb.packageWarningCount > 0 || wb.toolchainWarningCount > 0 {
          lines.append(
            "- _(\(wb.packageWarningCount) package and \(wb.toolchainWarningCount) toolchain warning(s) omitted; inspect log for details)_"
          )
        }
      } else {
        lines.append("\n#### Warnings (\(count))")
        for warn in s.warnings.prefix(5) {
          let loc = formatFileLineCol(file: warn.file, line: warn.line, column: warn.column)
          let prefix = loc.isEmpty ? "" : "`\(loc)`: "
          lines.append("- \(prefix)\(warn.message)")
        }
        if count > 5 {
          lines.append("- …and \(count - 5) more warning(s)")
        }
      }
      if let note = s.warningsNote, !note.isEmpty {
        lines.append("- _Note: \(note)_")
      }
    }

    if let hints = s.hints, !hints.isEmpty {
      lines.append("\n#### Hints")
      for hint in hints {
        lines.append("- 💡 \(hint)")
      }
    }

    if !s.ok, s.errors.isEmpty, let tail = s.failureTail, !tail.isEmpty {
      lines.append("\n#### Failure Tail")
      lines.append("```")
      lines.append(contentsOf: tail.suffix(20))
      lines.append("```")
    }

    if !s.products.isEmpty {
      lines.append("\n**Products:** \(s.products.map { "`\($0)`" }.joined(separator: ", "))")
    }
    if let logPath = s.logPath, !logPath.isEmpty {
      lines.append("**Log:** `\(logPath)`")
    }
    if !s.cacheWarnings.isEmpty {
      lines.append("**Cache Warnings:** \(s.cacheWarnings.count)")
    }

    return lines.joined(separator: "\n")
  }

  static func formatStatus(_ r: StatusReport, summary: String) -> String {
    var lines: [String] = []
    lines.append("### XCLane Status")
    lines.append(summary)
    lines.append("")
    lines.append("- **Root:** `\(r.root)`")
    lines.append("- **Permits:** \(r.activePermits.count) / \(r.maxConcurrent) active")
    if !r.activePermits.isEmpty {
      let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
      for p in r.activePermits {
        let wt = p.owner.worktree.map { " (\($0))" } ?? ""
        var meta: [String] = []
        if let jid = p.owner.jobId, !jid.isEmpty { meta.append(jid) }
        if let cpid = p.owner.childPid, cpid > 0 { meta.append("child `\(cpid)`") }
        if p.owner.sinceEpochMs > 0 {
          meta.append("\(max(0, (nowMs - p.owner.sinceEpochMs) / 1000))s")
        }
        let metaPart = meta.isEmpty ? "" : " [\(meta.joined(separator: ", "))]"
        lines.append(
          "  - permit-\(p.permit): pid `\(p.owner.pid)`\(metaPart) — \(p.owner.label)\(wt)")
      }
    }
    if !r.waiters.isEmpty {
      let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
      lines.append("- **Wait Queue (\(r.waiters.count)):**")
      for (idx, w) in r.waiters.enumerated() {
        let jidPart = w.jobId.map { " \($0)" } ?? ""
        let elapsed =
          w.enqueuedAtEpochMs > 0 ? " (\(max(0, (nowMs - w.enqueuedAtEpochMs) / 1000))s)" : ""
        let targetPart = w.target.map { " [\($0)]" } ?? ""
        lines.append(
          "  - #\(idx + 1) \(w.kind)\(targetPart): pid `\(w.pid)`\(jidPart) — \(w.label)\(elapsed)")
      }
    }

    let guiReasons = r.gui.reasons.isEmpty ? "" : " (\(r.gui.reasons.joined(separator: ", ")))"
    lines.append("- **Xcode GUI:** \(r.gui.busy ? "🟡 busy" : "🟢 idle")\(guiReasons)")
    if let disk = r.diskSpace {
      lines.append(
        "- **Disk Free:** \(Housekeeping.formatByteSize(disk.availableBytes)) (\(String(format: "%.1f%%", disk.freePercent)) of \(Housekeeping.formatByteSize(disk.totalBytes)))"
      )
    }
    for warning in r.warnings {
      lines.append("- ⚠️ **Warning:** \(warning)")
    }

    if let repo = r.repoWorktree {
      lines.append("- **Worktree:** `\(repo)`")
    } else if let known = r.knownRepos, !known.isEmpty {
      lines.append("- **Known Repos:** \(known.map { "`\($0)`" }.joined(separator: ", "))")
    }

    if !r.slots.isEmpty {
      lines.append("\n#### Build Lanes (\(r.slots.count) / \(r.configuredSlots))")
      lines.append(contentsOf: formatLanesTable(r.slots))
    }

    if !r.simulators.isEmpty {
      lines.append("\n#### Managed Simulators (\(r.simulators.count))")
      for sim in r.simulators {
        let state = sim.busy ? "busy" : "idle"
        lines.append("- **\(sim.name)** (`\(sim.udid)`) — \(state) · baseline: \(sim.baselineName)")
      }
    }

    if let st = r.storage {
      lines.append("\n#### Storage")
      var parts = [
        "Total (deduplicated): **\(Housekeeping.formatByteSize(st.totalPhysicalBytes))**",
        "Lanes: \(Housekeeping.formatByteSize(st.slotsPhysicalBytes))",
      ]
      if st.laneCompilationCachePhysicalBytes > 0 {
        parts.append(
          "Lane Xcode Cache: \(Housekeeping.formatByteSize(st.laneCompilationCachePhysicalBytes))")
      }
      parts.append(contentsOf: [
        "Cache: \(Housekeeping.formatByteSize(st.cachePhysicalBytes))",
        "dSYM: \(Housekeeping.formatByteSize(st.dsymCachePhysicalBytes))",
        "Shared SDK: \(Housekeeping.formatByteSize(st.sharedSDKCachePhysicalBytes))",
        "Logs: \(Housekeeping.formatByteSize(st.logsPhysicalBytes))",
        "Simulators: \(Housekeeping.formatByteSize(st.simulatorsPhysicalBytes))",
      ])
      if st.sharedCloneSavingsBytes > 0 {
        parts.append(
          "Apparent: \(Housekeeping.formatByteSize(st.totalApparentBytes)) (APFS clones save \(Housekeeping.formatByteSize(st.sharedCloneSavingsBytes)))"
        )
      }
      lines.append(parts.joined(separator: " · "))
    }

    return lines.joined(separator: "\n")
  }

  static func formatLanesList(_ slots: [SlotInfo]) -> String {
    if slots.isEmpty {
      return "### XCLane Build Lanes\nNo lanes provisioned yet for this repository."
    }
    var lines: [String] = [
      "### XCLane Build Lanes (\(slots.count))",
      "",
    ]
    lines.append(contentsOf: formatLanesTable(slots))
    return lines.joined(separator: "\n")
  }

  private static func formatLanesTable(_ slots: [SlotInfo]) -> [String] {
    var lines: [String] = [
      "| Lane | Status | Source | HEAD | Dirty | Size |",
      "| --- | --- | --- | --- | --- | --- |",
    ]
    for slot in slots {
      let head = slot.head.map { "`\(String($0.prefix(8)))`" } ?? "—"
      let src: String
      if let s = slot.source, !s.isEmpty {
        let base = URL(fileURLWithPath: s).lastPathComponent
        src = slot.sourceMissing ? "`\(base)` (reusable)" : "`\(base)`"
      } else {
        src = "—"
      }
      let size = slot.sizeBytes.map { Housekeeping.formatByteSize($0) } ?? "—"
      lines.append(
        "| \(slot.slot) | \(slot.status) | \(src) | \(head) | \(slot.dirtyCount) | \(size) |")
    }
    return lines
  }

  static func formatLanesRemoved(_ removed: [Int]) -> String {
    if removed.isEmpty {
      return "### Lanes Removed\nNo lanes were removed."
    }
    return
      "### Lanes Removed\nRemoved lane(s): \(removed.map { "`\($0)`" }.joined(separator: ", "))"
  }

  static func formatHousekeeping(_ report: HousekeepingReport, summary: String) -> String {
    var lines: [String] = [
      "### 🧹 \(summary)",
      "- **Shared Compilation Cache:** \(Housekeeping.formatByteSize(report.compilationCacheBytesBefore)) → \(Housekeeping.formatByteSize(report.compilationCacheBytesAfter))",
    ]
    if report.laneCompilationCacheBytesBefore > 0 || report.laneCompilationCacheBytesAfter > 0 {
      lines.append(
        "- **Lane Xcode Compilation Cache:** \(Housekeeping.formatByteSize(report.laneCompilationCacheBytesBefore)) → \(Housekeeping.formatByteSize(report.laneCompilationCacheBytesAfter))"
      )
    }
    lines.append(contentsOf: [
      "- **Pruned DerivedData Lanes:** \(report.prunedDerivedDataSlots.count)",
      "- **Pruned Simulators:** \(report.prunedSimulators.count) (orphan locks removed: \(report.prunedSimulatorLocks))",
      "- **Pruned Cache Items:** \(report.prunedCacheItems) (dSYMs: \(report.prunedDSYMCount), \(Housekeeping.formatByteSize(report.reclaimedDSYMBytes)))",
      "- **Rotated Logs:** \(report.rotatedLogs)",
    ])
    if report.prunedXCBuildDataCount > 0 {
      lines.append(
        "- **Pruned XCBuildData:** \(report.prunedXCBuildDataCount) (\(Housekeeping.formatByteSize(report.reclaimedXCBuildDataBytes)) reclaimed)"
      )
    }
    if !report.prunedProductDirs.isEmpty {
      lines.append(
        "- **Pruned Stale Product Dirs:** \(report.prunedProductDirs.count) (\(Housekeeping.formatByteSize(report.reclaimedProductDirBytes)) reclaimed)"
      )
    }
    if !report.evictedStorageLimitSlots.isEmpty {
      lines.append(
        "- **Storage-Limit Evictions:** \(report.evictedStorageLimitSlots.joined(separator: ", ")) (\(Housekeeping.formatByteSize(report.reclaimedStorageLimitBytes)) reclaimed)"
      )
    }
    if !report.keptItems.isEmpty {
      lines.append("\n#### Kept")
      for item in report.keptItems {
        lines.append(
          "- **\(item.label)** (\(Housekeeping.formatByteSize(item.bytes))): \(item.reason)")
      }
    }
    if let warn = report.diskSpace?.lowDiskWarning {
      lines.append("\n> ⚠️ **Warning:** \(warn)")
    }
    return lines.joined(separator: "\n")
  }

  static func formatCleanReport(_ report: CleanReport, summary: String) -> String {
    var lines: [String] = [
      "### 🧹 \(summary)",
      "- **Scope:** `\(report.scope)`",
      "- **Removed Lanes:** \(report.removedLanes)",
      "- **Removed Simulators:** \(report.removedSimulators.count)",
      "- **Removed Caches:** \(report.removedCaches.isEmpty ? "none" : report.removedCaches.map { "`\($0)`" }.joined(separator: ", "))",
      "- **Measured Freed Space:** \(Housekeeping.formatByteSize(report.measuredFreedBytes)) (estimated: \(Housekeeping.formatByteSize(report.estimatedRemovedBytes)))",
    ]
    if !report.removedRepos.isEmpty {
      lines.append("- **Repos:** \(report.removedRepos.map { "`\($0)`" }.joined(separator: ", "))")
    }
    return lines.joined(separator: "\n")
  }

  static func formatWarmReport(_ report: SlotWarmReport, summary: String) -> String {
    var lines: [String] = []
    let icon = report.ok ? "✅" : "❌"
    lines.append("### \(icon) \(summary)")
    lines.append("- **Repo:** `\(report.repoWorktree)` (`\(String(report.head.prefix(8)))`)")
    if let skipped = report.skippedReason, !skipped.isEmpty {
      lines.append("- **Skipped Reason:** `\(skipped)`")
    }
    if !report.entries.isEmpty {
      lines.append("")
      for entry in report.entries {
        var detail =
          "- Lane `\(entry.slot)`: **\(entry.status)** (\(fmtSec(entry.durationSeconds)))"
        if let compiled = entry.compiledSwiftFiles {
          detail += " · \(compiled) Swift file(s)"
        }
        if let err = entry.error, !err.isEmpty {
          detail += " — \(err)"
        }
        lines.append(detail)
      }
    }
    return lines.joined(separator: "\n")
  }

  static func formatSimList(_ sims: [ManagedSimulatorInfo]) -> String {
    if sims.isEmpty {
      return "### Managed Simulators\nNo managed simulator clones found."
    }
    var lines: [String] = ["### Managed Simulators (\(sims.count))", ""]
    for sim in sims {
      let state = sim.busy ? "🟡 busy" : "🟢 idle"
      lines.append("- **\(sim.name)** (`\(sim.udid)`) — \(state) · baseline: \(sim.baselineName)")
    }
    return lines.joined(separator: "\n")
  }

  static func formatSimPrune(_ removed: [String]) -> String {
    if removed.isEmpty {
      return "### Pruned Simulators\nNo idle simulator clones exceeded the threshold."
    }
    return "### Pruned Simulators (\(removed.count))\n"
      + removed.map { "- `\( $0 )`" }.joined(separator: "\n")
  }

  static func formatSimSlim(_ results: [SimulatorSlimResult]) -> String {
    if results.isEmpty {
      return "### Slimmed Simulators\nNo managed simulator clones to slim."
    }
    var lines: [String] = ["### Slimmed Simulators (\(results.count))", ""]
    for r in results {
      lines.append(
        "- **\(r.name)** (`\(r.udid)`): disabled \(r.disabledCount) daemon(s), failed \(r.failedCount)"
      )
    }
    return lines.joined(separator: "\n")
  }

  static func formatDoctor(_ report: DoctorReport) -> String {
    let icon = report.ok ? "✅" : "❌"
    var lines: [String] = [
      "### \(icon) XCLane Doctor",
      "- **Config:** `\(report.configPath)`",
      "- **Root:** `\(report.root)`",
      "",
      "#### Checks",
    ]
    for check in report.checks {
      let cIcon = check.ok ? "✅" : "❌"
      lines.append("- \(cIcon) **\(check.name):** \(check.detail)")
    }
    if let env = report.envDiff {
      lines.append("\n#### Environment Diff")
      if env.isClean {
        lines.append("- Clean (matches last build environment)")
      } else {
        if !env.changedKeys.isEmpty {
          lines.append("- **Changed:** \(env.changedKeys.joined(separator: ", "))")
        }
        if !env.addedKeys.isEmpty {
          lines.append("- **Added:** \(env.addedKeys.joined(separator: ", "))")
        }
        if !env.removedKeys.isEmpty {
          lines.append("- **Removed:** \(env.removedKeys.joined(separator: ", "))")
        }
      }
    }
    if let profile = report.profile {
      lines.append("\n#### Build Profile (Lane `\(profile.slot)`)")
      lines.append(
        "- `build.db`: \(Housekeeping.formatByteSize(profile.buildDbSizeBytes)) · `.xcbuilddata`: \(profile.xcbuilddataCount) (\(Housekeeping.formatByteSize(profile.xcbuilddataTotalBytes)), reclaimable \(Housekeeping.formatByteSize(profile.reclaimableXCBuildDataBytes)))"
      )
      if !profile.topSlowestTasks.isEmpty {
        lines.append("- **Slowest Tasks:**")
        for task in profile.topSlowestTasks.prefix(8) {
          lines.append("  - \(fmtSec(task.durationSeconds)) — `\(task.task)`")
        }
      }
      for rec in profile.recommendations {
        lines.append("- 💡 \(rec)")
      }
    }
    return lines.joined(separator: "\n")
  }

  static func formatJobSnapshot(_ snap: BackgroundJobSnapshot, summary: String) -> String {
    let icon = jobStateIcon(snap.state)
    var lines: [String] = [
      "### \(icon) \(summary)",
      "- **Job ID:** `\(snap.jobId)` · **Tool:** `\(snap.tool)` · **State:** `\(snap.state)` · **Elapsed:** \(fmtSec(snap.elapsedSeconds))",
      "- **Working Directory:** `\(snap.cwd)`",
    ]
    if let logPath = snap.logPath, !logPath.isEmpty {
      lines.append("- **Log:** `\(logPath)`")
    }
    if !snap.recentStatus.isEmpty {
      lines.append("\n#### Recent Progress")
      for status in snap.recentStatus.suffix(8) {
        lines.append("- \(status)")
      }
    }
    if let resultText = snap.resultText, !resultText.isEmpty, snap.state != "running" {
      lines.append("\n#### Result")
      lines.append(resultText)
    }
    return lines.joined(separator: "\n")
  }

  static func formatJobList(_ entries: [BackgroundJobListEntry]) -> String {
    if entries.isEmpty {
      return "### Background Jobs\nNo active or recent background jobs."
    }
    var lines: [String] = ["### Background Jobs (\(entries.count))", ""]
    for entry in entries {
      let icon = jobStateIcon(entry.state)
      let last = entry.lastStatus.map { " — \($0)" } ?? ""
      lines.append(
        "- \(icon) `\(entry.jobId)` · `\(entry.tool)` · **\(entry.state)** (\(fmtSec(entry.elapsedSeconds)))\(last)"
      )
    }
    return lines.joined(separator: "\n")
  }

  private static func jobStateIcon(_ state: String) -> String {
    switch state {
    case "completed": "✅"
    case "failed": "❌"
    case "cancelled": "🚫"
    default: "⏳"
    }
  }

  static func formatJobLog(_ log: JobLogResult) -> String {
    var lines: [String] = [
      "### Job Log `\(log.jobId)`",
      "Showing \(log.returnedLines) of \(log.totalLines) line(s) from `\(log.logPath)`:",
      "```",
    ]
    lines.append(contentsOf: log.lines)
    lines.append("```")
    return lines.joined(separator: "\n")
  }

  static func formatError(_ err: XCLaneError) -> String {
    var lines: [String] = [
      "### ❌ Error (`\(err.code.rawValue)`)",
      err.message,
      "",
      "- **Retryable:** `\(err.retryable)`",
    ]
    if let hint = err.hint, !hint.isEmpty {
      lines.append("- **Hint:** \(hint)")
    }
    if !err.details.isEmpty {
      for (k, v) in err.details.sorted(by: { $0.key < $1.key }) {
        lines.append("- **\(k):** `\(v)`")
      }
    }
    if !err.next.isEmpty {
      lines.append("\n#### Next Actions")
      for act in err.next {
        lines.append("- `\(act.command)` — \(act.why)")
      }
    }
    return lines.joined(separator: "\n")
  }

  private static func fmtSec(_ seconds: Double) -> String {
    String(format: "%.1fs", seconds)
  }

  private static func formatFileLine(file: String?, line: Int?) -> String {
    guard let file, !file.isEmpty else { return "" }
    if let line { return "\(file):\(line)" }
    return file
  }

  private static func formatFileLineCol(file: String?, line: Int?, column: Int?) -> String {
    guard let file, !file.isEmpty else { return "" }
    if let line, let column { return "\(file):\(line):\(column)" }
    if let line { return "\(file):\(line)" }
    return file
  }
}
