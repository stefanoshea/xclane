import Foundation
import SQLite3

public struct BuildTaskTiming: Codable, Sendable, Equatable {
    public let task: String
    public let durationSeconds: Double
    public let iteration: Int64
    public let computedAt: Int64

    public init(task: String, durationSeconds: Double, iteration: Int64, computedAt: Int64) {
        self.task = task
        self.durationSeconds = durationSeconds
        self.iteration = iteration
        self.computedAt = computedAt
    }
}

public struct BuildProfileReport: Codable, Sendable, Equatable {
    public let slot: Int
    public let buildDbSizeBytes: Int64
    public let xcbuilddataCount: Int
    public let xcbuilddataTotalBytes: Int64
    public let reclaimableXCBuildDataBytes: Int64
    public let iteration: Int64
    public let totalRules: Int
    public let tasksInLatestIteration: Int
    public let topSlowestTasks: [BuildTaskTiming]
    public let recommendations: [String]

    private enum CodingKeys: String, CodingKey {
        case slot = "lane"
        case buildDbSizeBytes
        case xcbuilddataCount
        case xcbuilddataTotalBytes
        case reclaimableXCBuildDataBytes
        case iteration
        case totalRules
        case tasksInLatestIteration
        case topSlowestTasks
        case recommendations
    }

    public init(
        slot: Int,
        buildDbSizeBytes: Int64,
        xcbuilddataCount: Int,
        xcbuilddataTotalBytes: Int64,
        reclaimableXCBuildDataBytes: Int64,
        iteration: Int64,
        totalRules: Int,
        tasksInLatestIteration: Int,
        topSlowestTasks: [BuildTaskTiming],
        recommendations: [String]
    ) {
        self.slot = slot
        self.buildDbSizeBytes = buildDbSizeBytes
        self.xcbuilddataCount = xcbuilddataCount
        self.xcbuilddataTotalBytes = xcbuilddataTotalBytes
        self.reclaimableXCBuildDataBytes = reclaimableXCBuildDataBytes
        self.iteration = iteration
        self.totalRules = totalRules
        self.tasksInLatestIteration = tasksInLatestIteration
        self.topSlowestTasks = topSlowestTasks
        self.recommendations = recommendations
    }
}

public enum BuildDBProfiler {
    public static func profile(
        slotNumber: Int,
        derivedDataPath: String
    ) -> BuildProfileReport? {
        let ddURL = URL(fileURLWithPath: derivedDataPath)
        let xcbdURL = ddURL
            .appendingPathComponent("Build")
            .appendingPathComponent("Intermediates.noindex")
            .appendingPathComponent("XCBuildData")
        let dbPath = xcbdURL.appendingPathComponent("build.db").path
        let fm = FileManager.default
        guard fm.fileExists(atPath: dbPath) else {
            return nil
        }

        let dbSize = (try? fm.attributesOfItem(atPath: dbPath)[.size] as? NSNumber)?.int64Value ?? 0
        let xcbdStats = inspectXCBuildData(in: xcbdURL, fm: fm)

        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX
        guard sqlite3_open_v2(dbPath, &db, flags, nil) == SQLITE_OK, let db else {
            if let db { sqlite3_close(db) }
            return nil
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 500)

        let iteration = queryInt64(db: db, sql: "SELECT iteration FROM info LIMIT 1") ?? 0
        let totalRules = Int(queryInt64(db: db, sql: "SELECT COUNT(*) FROM rule_results") ?? 0)
        let latestTasks = queryInt64(
            db: db,
            sql: "SELECT COUNT(*) FROM rule_results WHERE built_at = ?",
            bindInt64: iteration
        ).map(Int.init) ?? 0

        let topTasks = queryTopSlowestTasks(db: db, iteration: iteration, limit: 15)

        var recommendations: [String] = []
        if xcbdStats.count > 1, xcbdStats.reclaimableBytes > 0 {
            recommendations.append(
                "Run `xclane lanes prune` to reclaim \(Housekeeping.formatByteSize(xcbdStats.reclaimableBytes)) across \(xcbdStats.count - 1) stale .xcbuilddata bundle(s)."
            )
        }
        let hasSlowPackaging = topTasks.contains { task in
            task.durationSeconds >= 1.0 && (
                task.task.contains("Copy ")
                    || task.task.contains("ValidateEmbeddedBinary")
                    || task.task.contains("CopySwiftLibs")
                    || task.task.contains("PhaseScriptExecution")
            )
        }
        if hasSlowPackaging {
            recommendations.append(
                "Unconditional Copy / Validate / Script phases detected (>= 1.0s); pass `--fast-agent` to skip packaging/validation overhead on headless builds."
            )
        }
        let indexPath = ddURL.appendingPathComponent("Index.noindex").path
        if let idxBytes = Housekeeping.directoryPhysicalSizeBytes(at: indexPath), idxBytes > 1024 * 1024 {
            recommendations.append(
                "Lane contains \(Housekeeping.formatByteSize(idxBytes)) in Index.noindex; keep `disableIndexStore: true` (default in 0.5+) unless using IDE index queries."
            )
        }

        return BuildProfileReport(
            slot: slotNumber,
            buildDbSizeBytes: dbSize,
            xcbuilddataCount: xcbdStats.count,
            xcbuilddataTotalBytes: xcbdStats.totalBytes,
            reclaimableXCBuildDataBytes: xcbdStats.reclaimableBytes,
            iteration: iteration,
            totalRules: totalRules,
            tasksInLatestIteration: latestTasks,
            topSlowestTasks: topTasks,
            recommendations: recommendations
        )
    }

    private static func queryInt64(
        db: OpaquePointer,
        sql: String,
        bindInt64: Int64? = nil
    ) -> Int64? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            if let stmt { sqlite3_finalize(stmt) }
            return nil
        }
        defer { sqlite3_finalize(stmt) }
        if let bindInt64 {
            sqlite3_bind_int64(stmt, 1, bindInt64)
        }
        guard sqlite3_step(stmt) == SQLITE_ROW else {
            return nil
        }
        return sqlite3_column_int64(stmt, 0)
    }

    private static func queryTopSlowestTasks(
        db: OpaquePointer,
        iteration: Int64,
        limit: Int
    ) -> [BuildTaskTiming] {
        let sql = """
            SELECT k.key, (r.end - r.start) AS dur, r.built_at, r.computed_at
            FROM rule_results r
            JOIN key_names k ON k.id = r.key_id
            WHERE r.built_at = ? AND r.end > r.start
            ORDER BY dur DESC
            LIMIT ?
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            if let stmt { sqlite3_finalize(stmt) }
            return []
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, iteration)
        sqlite3_bind_int(stmt, 2, Int32(limit))

        var items: [BuildTaskTiming] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let rawKey: String
            if let ptr = sqlite3_column_blob(stmt, 0) {
                let len = Int(sqlite3_column_bytes(stmt, 0))
                let data = Data(bytes: ptr, count: max(0, len))
                rawKey = String(decoding: data, as: UTF8.self)
            } else {
                rawKey = ""
            }
            let dur = sqlite3_column_double(stmt, 1)
            let builtAt = sqlite3_column_int64(stmt, 2)
            let computedAt = sqlite3_column_int64(stmt, 3)
            items.append(
                BuildTaskTiming(
                    task: sanitizeTaskKey(rawKey),
                    durationSeconds: (dur * 1000).rounded() / 1000,
                    iteration: builtAt,
                    computedAt: computedAt
                )
            )
        }
        return items
    }

    static func sanitizeTaskKey(_ raw: String) -> String {
        let scalars = raw.unicodeScalars.map { scalar -> UnicodeScalar in
            if scalar.value >= 32 && scalar.value != 127 && scalar.value != 0xFFFD {
                return scalar
            }
            return UnicodeScalar(32)
        }
        var cleaned = String(String.UnicodeScalarView(scalars))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.contains("  ") {
            cleaned = cleaned.replacingOccurrences(of: "  ", with: " ")
        }
        if cleaned.count > 160 {
            return String(cleaned.prefix(157)) + "..."
        }
        return cleaned
    }

    private static func inspectXCBuildData(
        in xcbdURL: URL,
        fm: FileManager
    ) -> (count: Int, totalBytes: Int64, reclaimableBytes: Int64) {
        let activeName = Housekeeping.activeXCBuildDataDirName(in: xcbdURL, fm: fm)
        guard let entries = try? fm.contentsOfDirectory(
            at: xcbdURL,
            includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return (0, 0, 0)
        }
        let dirs = entries.filter { $0.pathExtension == "xcbuilddata" }
        var total: Int64 = 0
        var reclaimable: Int64 = 0
        for dir in dirs {
            let size = Housekeeping.directoryPhysicalSizeBytes(at: dir.path) ?? 0
            total += size
            if dir.lastPathComponent != activeName {
                reclaimable += size
            }
        }
        return (dirs.count, total, reclaimable)
    }
}
