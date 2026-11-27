import Darwin
import Foundation

public enum SharedCacheManager {
    public static func injectCacheArgs(
        into args: [String],
        repo: RepoIdentity,
        config: UserConfig,
        disableCache: Bool = false
    ) -> [String] {
        var result = args

        if config.sharePackageCache {
            let hasPackageCachePath = result.contains("-packageCachePath")
            if !hasPackageCachePath {
                try? FileManager.default.createDirectory(
                    atPath: repo.packageCacheDir,
                    withIntermediateDirectories: true
                )
                result.append("-packageCachePath")
                result.append(repo.packageCacheDir)
            }
        }

        if config.enableCompilationCache && !disableCache {
            let hasEnableFlag = result.contains { $0.hasPrefix("COMPILATION_CACHE_ENABLE_CACHING=") }
            let hasCASPath = result.contains {
                $0.hasPrefix("COMPILATION_CACHE_CAS_PATH=") || $0.hasPrefix("COMPILATION_CACHE_PATH=")
            }

            if !hasEnableFlag || !hasCASPath {
                try? FileManager.default.createDirectory(
                    atPath: repo.compilationCacheDir,
                    withIntermediateDirectories: true
                )
            }
            if !hasEnableFlag {
                result.append("COMPILATION_CACHE_ENABLE_CACHING=YES")
            }
            if !hasCASPath {
                result.append("COMPILATION_CACHE_CAS_PATH=\(repo.compilationCacheDir)")
            }
            let hasLimit = result.contains {
                $0.hasPrefix("COMPILATION_CACHE_LIMIT_SIZE=") || $0.hasPrefix("COMPILATION_CACHE_LIMIT_PERCENT=")
            }
            if !hasLimit, config.compilationCacheLimitMB > 0 {
                let limitValue = (config.compilationCacheLimitMB % 1024 == 0)
                    ? "\(config.compilationCacheLimitMB / 1024)G"
                    : "\(config.compilationCacheLimitMB)M"
                result.append("COMPILATION_CACHE_LIMIT_SIZE=\(limitValue)")
            }
            let prefixSettings = [
                "SWIFT_ENABLE_PREFIX_MAPPING",
                "SWIFT_ENABLE_PROJECT_PREFIX_MAPPING",
                "CLANG_ENABLE_PREFIX_MAPPING",
                "CLANG_ENABLE_PROJECT_PREFIX_MAPPING",
            ]
            for setting in prefixSettings {
                if !result.contains(where: { $0.hasPrefix("\(setting)=") }) {
                    result.append("\(setting)=YES")
                }
            }
        }

        return result
    }

    @discardableResult
    public static func bootstrapSourcePackagesIfNeeded(
        repo: RepoIdentity,
        targetSlot: SlotPaths,
        slotCount: Int
    ) -> Bool {
        let fm = FileManager.default
        let targetSP = URL(fileURLWithPath: targetSlot.derivedData)
            .appendingPathComponent("SourcePackages")
        let targetRepos = targetSP.appendingPathComponent("repositories").path
        let targetCheckouts = targetSP.appendingPathComponent("checkouts").path

        if fm.fileExists(atPath: targetRepos) || fm.fileExists(atPath: targetCheckouts) {
            return false
        }

        guard slotCount > 1 else { return false }

        for n in 1...slotCount where n != targetSlot.n {
            let candidateSlot = repo.slotPaths(n)
            if KernelLock.isHeld(lockPath: candidateSlot.lock) {
                continue
            }

            let candidateSP = URL(fileURLWithPath: candidateSlot.derivedData)
                .appendingPathComponent("SourcePackages")
            let subdirs = ["repositories", "checkouts", "artifacts"]
            let existingSubdirs = subdirs.filter { name in
                var isDir: ObjCBool = false
                let path = candidateSP.appendingPathComponent(name).path
                return fm.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
            }
            guard !existingSubdirs.isEmpty else {
                continue
            }

            try? fm.createDirectory(at: targetSP, withIntermediateDirectories: true)
            var clonedAny = false
            for name in existingSubdirs {
                let srcPath = candidateSP.appendingPathComponent(name).path
                let dstPath = targetSP.appendingPathComponent(name).path
                if !fm.fileExists(atPath: dstPath), Darwin.clonefile(srcPath, dstPath, 0) == 0 {
                    clonedAny = true
                }
            }

            if clonedAny {
                let candidateState = candidateSP.appendingPathComponent("workspace-state.json").path
                let targetState = targetSP.appendingPathComponent("workspace-state.json")
                if let rawData = try? Data(contentsOf: URL(fileURLWithPath: candidateState)),
                   let rewritten = rewriteWorkspaceStateData(rawData, fromSlot: candidateSlot, toSlot: targetSlot)
                {
                    try? rewritten.write(to: targetState, options: .atomic)
                }
                return true
            }
        }

        return false
    }

    static func rewriteWorkspaceStateData(
        _ data: Data,
        fromSlot: SlotPaths,
        toSlot: SlotPaths
    ) -> Data? {
        guard let root = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else {
            return nil
        }

        let pairs: [(from: String, to: String)] = [
            (fromSlot.src, toSlot.src),
            (fromSlot.derivedData, toSlot.derivedData),
        ]

        func rewriteString(_ value: String) -> String {
            var current = value
            for pair in pairs {
                for fromVariant in pathVariants(pair.from) {
                    current = current.replacingOccurrences(of: fromVariant, with: pair.to)
                }
            }
            return current
        }

        func transform(_ node: Any) -> Any {
            if let str = node as? String {
                return rewriteString(str)
            }
            if let arr = node as? [Any] {
                return arr.map(transform)
            }
            if let dict = node as? [String: Any] {
                var out: [String: Any] = [:]
                out.reserveCapacity(dict.count)
                for (k, v) in dict {
                    out[rewriteString(k)] = transform(v)
                }
                return out
            }
            return node
        }

        let rewritten = transform(root)
        return try? JSONSerialization.data(
            withJSONObject: rewritten,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
    }

    private static func pathVariants(_ path: String) -> [String] {
        var variants = [path]
        if path.hasPrefix("/private/var/") || path == "/private/var"
            || path.hasPrefix("/private/tmp/") || path == "/private/tmp"
        {
            variants.append(String(path.dropFirst("/private".count)))
        } else if path.hasPrefix("/var/") || path == "/var"
            || path.hasPrefix("/tmp/") || path == "/tmp"
        {
            variants.append("/private" + path)
        }
        return variants
    }
}
