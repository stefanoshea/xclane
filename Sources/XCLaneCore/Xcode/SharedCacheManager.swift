import CryptoKit
import Darwin
import Foundation

public struct SourcePackagesBootstrapResult: Sendable, Equatable {
    public let bootstrapped: Bool
    public let sourceDescription: String?
    public let donorPackageResolvedHash: String?
    public let fromXcodeDerivedData: Bool

    public init(
        bootstrapped: Bool = false,
        sourceDescription: String? = nil,
        donorPackageResolvedHash: String? = nil,
        fromXcodeDerivedData: Bool = false
    ) {
        self.bootstrapped = bootstrapped
        self.sourceDescription = sourceDescription
        self.donorPackageResolvedHash = donorPackageResolvedHash
        self.fromXcodeDerivedData = fromXcodeDerivedData
    }
}

public enum PackageResolutionReason: Sendable, Equatable {
    case skipOffline
    case callerOverride
    case formatChanged
    case coldSlot
    case resolvedChanged
    case noResolvedFile
}

public enum SharedCacheManager {
    public static let packageResolvedHashVersionPrefix = "v2:"

    private struct SourcePackagesSnapshotMeta: Codable, Sendable, Equatable {
        let sourceSlotSrc: String
        let sourceDerivedData: String
        let packageResolvedHash: String?
        let createdAtEpochMs: Int64
    }

    public static func defaultPackageCachePath(
        env: [String: String] = ProcessInfo.processInfo.environment
    ) -> String {
        URL(fileURLWithPath: XCLaneLayout.effectiveHome(env: env))
            .appendingPathComponent("Library/Caches/org.swift.swiftpm")
            .path
    }

    private static let packageResolutionOverrideFlags: Set<String> = [
        "-resolvePackageDependencies",
        "-skipPackageUpdates",
        "-onlyUsePackageVersionsFromResolvedFile",
        "-disableAutomaticPackageResolution",
        "-clonedSourcePackagesDirPath",
    ]

    public static func slotPrefixMappingValue(slotDir: String) -> String {
        let trimmedInput = stripTrailingSlash(URL(fileURLWithPath: slotDir).standardizedFileURL.path)
        let resolvedPath = stripTrailingSlash(
            URL(fileURLWithPath: trimmedInput).resolvingSymlinksInPath().standardizedFileURL.path
        )

        var candidates: [String] = [resolvedPath]
        if !candidates.contains(trimmedInput) {
            candidates.append(trimmedInput)
        }
        for path in [resolvedPath, trimmedInput] {
            if let alias = privateAlias(for: path), !candidates.contains(alias) {
                candidates.append(alias)
            }
        }

        let formatted = candidates.map { path -> String in
            let mapping = "\(path)=/^slot"
            if mapping.contains(where: { $0.isWhitespace || $0 == "\"" || $0 == "'" || $0 == "\\" }) {
                let escaped = mapping
                    .replacingOccurrences(of: "\\", with: "\\\\")
                    .replacingOccurrences(of: "\"", with: "\\\"")
                return "\"\(escaped)\""
            }
            return mapping
        }
        return "$(inherited) " + formatted.joined(separator: " ")
    }

    public static func injectSlotPrefixMappings(
        into args: [String],
        slotDir: String
    ) -> [String] {
        guard args.contains("COMPILATION_CACHE_ENABLE_CACHING=YES") else {
            return args
        }
        var result = args
        let mapping = slotPrefixMappingValue(slotDir: slotDir)
        if !result.contains(where: { $0.hasPrefix("SWIFT_OTHER_PREFIX_MAPPINGS=") }) {
            result.append("SWIFT_OTHER_PREFIX_MAPPINGS=\(mapping)")
        }
        if !result.contains(where: { $0.hasPrefix("CLANG_OTHER_PREFIX_MAPPINGS=") }) {
            result.append("CLANG_OTHER_PREFIX_MAPPINGS=\(mapping)")
        }
        return result
    }

    private static func stripTrailingSlash(_ path: String) -> String {
        if path.count > 1, path.hasSuffix("/") {
            return String(path.dropLast())
        }
        return path
    }

    private static func privateAlias(for path: String) -> String? {
        for prefix in ["/private/tmp", "/private/var", "/private/etc"] {
            if path == prefix || path.hasPrefix(prefix + "/") {
                return String(path.dropFirst("/private".count))
            }
        }
        for prefix in ["/tmp", "/var", "/etc"] {
            if path == prefix || path.hasPrefix(prefix + "/") {
                return "/private" + path
            }
        }
        return nil
    }

    public static func perLaneCompilationCacheLimitMB(config: UserConfig) -> Int {
        guard config.compilationCacheLimitMB > 0 else {
            return 0
        }
        if config.slots <= 1 {
            return config.compilationCacheLimitMB
        }
        return max(1, config.compilationCacheLimitMB / config.slots)
    }

    public static func formatCompilationCacheLimit(_ limitMB: Int) -> String {
        (limitMB % 1024 == 0) ? "\(limitMB / 1024)G" : "\(limitMB)M"
    }

    public static func laneCompilationCacheDir(for slot: SlotPaths) -> String {
        URL(fileURLWithPath: slot.derivedData)
            .appendingPathComponent("CompilationCache.noindex")
            .path
    }

    public static func injectCacheArgs(
        into args: [String],
        repo: RepoIdentity,
        config: UserConfig,
        disableCache: Bool = false,
        forceCache: Bool = false,
        createDirectories: Bool = true,
        slotDir: String? = nil
    ) -> [String] {
        var result = args

        if config.sharePackageCache {
            if !result.contains("-packageCachePath") {
                result.append("-packageCachePath")
                result.append(defaultPackageCachePath())
            }
        }

        let hasLimit = result.contains {
            $0.hasPrefix("COMPILATION_CACHE_LIMIT_SIZE=") || $0.hasPrefix("COMPILATION_CACHE_LIMIT_PERCENT=")
        }

        if disableCache {
            if !result.contains(where: { $0.hasPrefix("COMPILATION_CACHE_ENABLE_CACHING=") }) {
                result.append("COMPILATION_CACHE_ENABLE_CACHING=NO")
            }
        } else if forceCache || config.enableCompilationCache {
            let hasEnableFlag = result.contains { $0.hasPrefix("COMPILATION_CACHE_ENABLE_CACHING=") }
            let hasCASPath = result.contains {
                $0.hasPrefix("COMPILATION_CACHE_CAS_PATH=") || $0.hasPrefix("COMPILATION_CACHE_PATH=")
            }

            if !hasEnableFlag {
                result.append("COMPILATION_CACHE_ENABLE_CACHING=YES")
            }
            if !hasCASPath {
                result.append("COMPILATION_CACHE_CAS_PATH=\(repo.compilationCacheDir)")
            }
            if !hasLimit, config.compilationCacheLimitMB > 0 {
                result.append("COMPILATION_CACHE_LIMIT_SIZE=\(formatCompilationCacheLimit(config.compilationCacheLimitMB))")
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
            if let slotDir {
                result = injectSlotPrefixMappings(into: result, slotDir: slotDir)
            }
        } else {
            // Even when shared CAS is disabled, cap Xcode's own lane-local CompilationCache.noindex
            // in case the project enables COMPILATION_CACHE_ENABLE_CACHING = YES in build settings.
            let perLaneLimitMB = perLaneCompilationCacheLimitMB(config: config)
            if !hasLimit, perLaneLimitMB > 0 {
                result.append("COMPILATION_CACHE_LIMIT_SIZE=\(formatCompilationCacheLimit(perLaneLimitMB))")
            }
        }

        if createDirectories {
            ensureCacheDirectories(
                for: result,
                repo: repo,
                config: config,
                disableCache: disableCache,
                forceCache: forceCache
            )
        }

        return result
    }

    public static func hasExplicitClonedSourcePackagesDirPath(in args: [String]) -> Bool {
        args.contains("-clonedSourcePackagesDirPath")
    }

    public static let sharedSDKCacheSubdirNames: [String] = [
        "ModuleCache.noindex",
        "SDKStatCaches",
        "SDKExplicitPrecompiledModules",
    ]

    private static func sharedSDKCacheSpecs(root: String) -> [(key: String, path: String)] {
        let sharedRoot = URL(fileURLWithPath: XCLaneLayout.sharedSDKCachesDir(root: root))
        let keys = [
            "MODULE_CACHE_DIR",
            "SDK_STAT_CACHE_DIR",
            "SDK_EXPLICIT_MODULES_OUTPUT_PATH",
        ]
        return zip(keys, sharedSDKCacheSubdirNames).map { key, subdir in
            (key, sharedRoot.appendingPathComponent(subdir).path)
        }
    }

    public static func injectOptimizationArgs(
        into args: [String],
        root: String,
        config: UserConfig,
        enableIndexStore: Bool? = nil,
        disableSharedSDKCaches: Bool = false,
        fastAgent: Bool? = nil,
        willAutoLeaseSimulator: Bool = false,
        createDirectories: Bool = true
    ) -> [String] {
        if XcodeBuildArgs.isQueryOrNonBuildInvocation(args) {
            return args
        }

        var result = args

        func appendSettingIfMissing(_ key: String, value: String) {
            if !result.contains(where: { $0.hasPrefix("\(key)=") }) {
                result.append("\(key)=\(value)")
            }
        }

        let effectiveDisableIndexStore = enableIndexStore.map { !$0 } ?? config.disableIndexStore
        if effectiveDisableIndexStore {
            appendSettingIfMissing("COMPILER_INDEX_STORE_ENABLE", value: "NO")
        }

        if !disableSharedSDKCaches && config.shareSDKCaches {
            for (key, dirPath) in sharedSDKCacheSpecs(root: root) {
                appendSettingIfMissing(key, value: dirPath)
            }
        }

        #if arch(arm64)
        let callerSetArch = args.contains("-arch")
            || args.contains(where: { $0.hasPrefix("ONLY_ACTIVE_ARCH=") || $0.hasPrefix("ARCHS=") })
        if config.singleArchSimulator,
           !callerSetArch,
           willAutoLeaseSimulator || hasSimulatorDestination(in: args)
        {
            appendSettingIfMissing("ONLY_ACTIVE_ARCH", value: "YES")
            appendSettingIfMissing("ARCHS", value: "arm64")
        }
        #endif

        if fastAgent ?? config.fastAgentMode {
            appendSettingIfMissing("GCC_GENERATE_DEBUGGING_SYMBOLS", value: "NO")
            appendSettingIfMissing("ENABLE_DEBUG_DYLIB", value: "NO")
            appendSettingIfMissing("VALIDATE_PRODUCT", value: "NO")
            appendSettingIfMissing("DONT_RUN_SWIFT_STDLIB_TOOL", value: "YES")
        }

        if createDirectories {
            ensureSharedSDKCacheDirectories(for: result, root: root, config: config, disableSharedSDKCaches: disableSharedSDKCaches)
        }

        return result
    }

    public static func ensureSharedSDKCacheDirectories(
        for args: [String],
        root: String,
        config: UserConfig,
        disableSharedSDKCaches: Bool = false
    ) {
        guard !disableSharedSDKCaches && config.shareSDKCaches else { return }
        let fm = FileManager.default
        for (key, dirPath) in sharedSDKCacheSpecs(root: root) where args.contains("\(key)=\(dirPath)") {
            try? fm.createDirectory(atPath: dirPath, withIntermediateDirectories: true)
        }
    }

    private static func hasSimulatorDestination(in args: [String]) -> Bool {
        var i = 0
        while i < args.count {
            if args[i] == "-destination", i + 1 < args.count {
                if args[i + 1].localizedCaseInsensitiveContains("Simulator") {
                    return true
                }
            } else if args[i] == "-sdk", i + 1 < args.count {
                if args[i + 1].localizedCaseInsensitiveContains("simulator") {
                    return true
                }
            }
            i += 1
        }
        return false
    }

    public static func ensureCacheDirectories(
        for args: [String],
        repo: RepoIdentity,
        config: UserConfig,
        disableCache: Bool = false,
        forceCache: Bool = false
    ) {
        let pkgCachePath = defaultPackageCachePath()
        if config.sharePackageCache, args.contains(pkgCachePath) {
            try? FileManager.default.createDirectory(
                atPath: pkgCachePath,
                withIntermediateDirectories: true
            )
        }
        if !disableCache,
           forceCache || config.enableCompilationCache,
           args.contains("COMPILATION_CACHE_CAS_PATH=\(repo.compilationCacheDir)")
        {
            try? FileManager.default.createDirectory(
                atPath: repo.compilationCacheDir,
                withIntermediateDirectories: true
            )
        }
    }

    public static func refreshSourcePackagesSnapshotIfNeeded(
        repo: RepoIdentity,
        sourceSlot: SlotPaths,
        packageResolvedHash: String?
    ) {
        let fm = FileManager.default
        let sourceSP = URL(fileURLWithPath: sourceSlot.derivedData)
            .appendingPathComponent("SourcePackages")
        let sourceStatePath = sourceSP.appendingPathComponent("workspace-state.json").path
        guard fm.fileExists(atPath: sourceStatePath) else {
            return
        }

        let subdirs = existingSourcePackageSubdirs(in: sourceSP, fileManager: fm)
        guard !subdirs.isEmpty else {
            return
        }

        let snapshotStatePath = URL(fileURLWithPath: repo.sourcePackagesSnapshotDir)
            .appendingPathComponent("workspace-state.json")
            .path
        if let packageResolvedHash,
           let existingMeta = loadSnapshotMeta(at: repo.sourcePackagesSnapshotMetaPath),
           existingMeta.packageResolvedHash == packageResolvedHash,
           fm.fileExists(atPath: snapshotStatePath)
        {
            return
        }

        try? fm.createDirectory(atPath: repo.cacheDir, withIntermediateDirectories: true)
        guard let held = KernelLock.tryAcquire(
            lockPath: repo.sourcePackagesSnapshotLockPath,
            ownerPath: repo.sourcePackagesSnapshotOwnerPath,
            label: "sp-snapshot"
        ) else {
            return
        }
        defer { held.release() }

        if let packageResolvedHash,
           let existingMeta = loadSnapshotMeta(at: repo.sourcePackagesSnapshotMetaPath),
           existingMeta.packageResolvedHash == packageResolvedHash,
           fm.fileExists(atPath: snapshotStatePath)
        {
            return
        }

        let stagingPath = "\(repo.sourcePackagesSnapshotDir).tmp.\(ProcessInfo.processInfo.processIdentifier).\(UUID().uuidString)"
        let stagingURL = URL(fileURLWithPath: stagingPath)
        defer { try? fm.removeItem(atPath: stagingPath) }

        do {
            try fm.createDirectory(at: stagingURL, withIntermediateDirectories: true)
        } catch {
            return
        }

        guard cloneSourcePackageSubdirs(subdirs, from: sourceSP, to: stagingURL, fileManager: fm) else {
            return
        }

        let stagingStatePath = stagingURL.appendingPathComponent("workspace-state.json").path
        guard Darwin.clonefile(sourceStatePath, stagingStatePath, 0) == 0 else {
            return
        }

        let trashPath = "\(repo.sourcePackagesSnapshotDir).rm.\(UUID().uuidString)"
        var movedOld = false
        if fm.fileExists(atPath: repo.sourcePackagesSnapshotDir) {
            do {
                try fm.moveItem(atPath: repo.sourcePackagesSnapshotDir, toPath: trashPath)
                movedOld = true
            } catch {
                return
            }
        }

        do {
            try fm.moveItem(atPath: stagingPath, toPath: repo.sourcePackagesSnapshotDir)
        } catch {
            if movedOld {
                try? fm.moveItem(atPath: trashPath, toPath: repo.sourcePackagesSnapshotDir)
            }
            return
        }

        if movedOld {
            try? fm.removeItem(atPath: trashPath)
        }

        let meta = SourcePackagesSnapshotMeta(
            sourceSlotSrc: sourceSlot.src,
            sourceDerivedData: sourceSlot.derivedData,
            packageResolvedHash: packageResolvedHash,
            createdAtEpochMs: Int64(Date().timeIntervalSince1970 * 1000)
        )
        if let encoded = try? JSONEncoder().encode(meta) {
            try? encoded.write(to: URL(fileURLWithPath: repo.sourcePackagesSnapshotMetaPath), options: .atomic)
        }
    }

    @discardableResult
    public static func bootstrapSourcePackagesIfNeeded(
        repo: RepoIdentity,
        targetSlot: SlotPaths,
        slotCount: Int,
        containerRelPath: String? = nil,
        xcodeDerivedDataRoot: String? = nil
    ) -> SourcePackagesBootstrapResult {
        let fm = FileManager.default
        let targetSP = URL(fileURLWithPath: targetSlot.derivedData)
            .appendingPathComponent("SourcePackages")
        let targetRepos = targetSP.appendingPathComponent("repositories").path
        let targetCheckouts = targetSP.appendingPathComponent("checkouts").path

        if fm.fileExists(atPath: targetRepos) || fm.fileExists(atPath: targetCheckouts) {
            return SourcePackagesBootstrapResult()
        }

        if slotCount > 1 {
            for n in 1...slotCount where n != targetSlot.n {
                let candidateSlot = repo.slotPaths(n)
                if KernelLock.isHeld(lockPath: candidateSlot.lock) {
                    continue
                }

                let candidateSP = URL(fileURLWithPath: candidateSlot.derivedData)
                    .appendingPathComponent("SourcePackages")
                let existingSubdirs = existingSourcePackageSubdirs(in: candidateSP, fileManager: fm)
                guard !existingSubdirs.isEmpty else {
                    continue
                }

                try? fm.createDirectory(at: targetSP, withIntermediateDirectories: true)
                if cloneSourcePackageSubdirs(existingSubdirs, from: candidateSP, to: targetSP, fileManager: fm) {
                    let candidateState = candidateSP.appendingPathComponent("workspace-state.json").path
                    let targetState = targetSP.appendingPathComponent("workspace-state.json")
                    if let rawData = try? Data(contentsOf: URL(fileURLWithPath: candidateState)),
                       let rewritten = rewriteWorkspaceStateData(rawData, fromSlot: candidateSlot, toSlot: targetSlot)
                    {
                        try? rewritten.write(to: targetState, options: .atomic)
                    }
                    let donorState = SlotState.loadMetadata(from: candidateSlot.state)
                    return SourcePackagesBootstrapResult(
                        bootstrapped: true,
                        sourceDescription: "slot \(n)",
                        donorPackageResolvedHash: donorState.packageResolvedHash,
                        fromXcodeDerivedData: false
                    )
                }
            }
        }

        let snapshotResult = bootstrapFromSnapshot(repo: repo, targetSlot: targetSlot)
        if snapshotResult.bootstrapped {
            return snapshotResult
        }

        return bootstrapFromXcodeDerivedData(
            repo: repo,
            targetSlot: targetSlot,
            containerRelPath: containerRelPath,
            xcodeDerivedDataRoot: xcodeDerivedDataRoot
        )
    }

    private static func bootstrapFromSnapshot(
        repo: RepoIdentity,
        targetSlot: SlotPaths
    ) -> SourcePackagesBootstrapResult {
        let fm = FileManager.default
        guard fm.fileExists(atPath: repo.sourcePackagesSnapshotMetaPath),
              fm.fileExists(atPath: repo.sourcePackagesSnapshotDir)
        else {
            return SourcePackagesBootstrapResult()
        }

        var held: HeldLock? = nil
        let deadline = Date().addingTimeInterval(5.0)
        while Date() < deadline {
            if let lock = KernelLock.tryAcquire(
                lockPath: repo.sourcePackagesSnapshotLockPath,
                ownerPath: repo.sourcePackagesSnapshotOwnerPath,
                label: "sp-snapshot-reader"
            ) {
                held = lock
                break
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        guard let held else {
            return SourcePackagesBootstrapResult()
        }
        defer { held.release() }

        guard let meta = loadSnapshotMeta(at: repo.sourcePackagesSnapshotMetaPath) else {
            return SourcePackagesBootstrapResult()
        }

        let snapshotSP = URL(fileURLWithPath: repo.sourcePackagesSnapshotDir)
        let existingSubdirs = existingSourcePackageSubdirs(in: snapshotSP, fileManager: fm)
        guard !existingSubdirs.isEmpty else {
            return SourcePackagesBootstrapResult()
        }

        let targetSP = URL(fileURLWithPath: targetSlot.derivedData).appendingPathComponent("SourcePackages")
        try? fm.createDirectory(at: targetSP, withIntermediateDirectories: true)
        guard cloneSourcePackageSubdirs(existingSubdirs, from: snapshotSP, to: targetSP, fileManager: fm) else {
            return SourcePackagesBootstrapResult()
        }

        let snapshotStatePath = snapshotSP.appendingPathComponent("workspace-state.json").path
        let targetStateURL = targetSP.appendingPathComponent("workspace-state.json")
        if let rawData = try? Data(contentsOf: URL(fileURLWithPath: snapshotStatePath)),
           let rewritten = rewriteWorkspaceStateData(
               rawData,
               pathPairs: [
                   (from: meta.sourceSlotSrc, to: targetSlot.src),
                   (from: meta.sourceDerivedData, to: targetSlot.derivedData),
               ]
           )
        {
            try? rewritten.write(to: targetStateURL, options: .atomic)
        }

        return SourcePackagesBootstrapResult(
            bootstrapped: true,
            sourceDescription: "repo SourcePackages snapshot",
            donorPackageResolvedHash: meta.packageResolvedHash,
            fromXcodeDerivedData: false
        )
    }

    private static func existingSourcePackageSubdirs(in rootURL: URL, fileManager fm: FileManager) -> [String] {
        ["repositories", "checkouts", "artifacts", "registry"].filter { name in
            var isDir: ObjCBool = false
            let path = rootURL.appendingPathComponent(name).path
            return fm.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
        }
    }

    private static func cloneSourcePackageSubdirs(
        _ subdirs: [String],
        from sourceSP: URL,
        to targetSP: URL,
        fileManager fm: FileManager
    ) -> Bool {
        var createdPaths: [String] = []
        for name in subdirs {
            let srcPath = sourceSP.appendingPathComponent(name).path
            let dstPath = targetSP.appendingPathComponent(name).path
            if fm.fileExists(atPath: dstPath) {
                continue
            }
            guard Darwin.clonefile(srcPath, dstPath, 0) == 0 else {
                for partial in createdPaths {
                    try? fm.removeItem(atPath: partial)
                }
                return false
            }
            createdPaths.append(dstPath)
        }
        return !createdPaths.isEmpty
    }

    private static func loadSnapshotMeta(at path: String) -> SourcePackagesSnapshotMeta? {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else {
            return nil
        }
        return try? JSONDecoder().decode(SourcePackagesSnapshotMeta.self, from: data)
    }

    private static func bootstrapFromXcodeDerivedData(
        repo: RepoIdentity,
        targetSlot: SlotPaths,
        containerRelPath: String?,
        xcodeDerivedDataRoot: String?
    ) -> SourcePackagesBootstrapResult {
        let fm = FileManager.default
        let ddRoot = xcodeDerivedDataRoot
            ?? URL(fileURLWithPath: XCLaneLayout.effectiveHome())
                .appendingPathComponent("Library/Developer/Xcode/DerivedData")
                .path
        guard fm.fileExists(atPath: ddRoot),
              let entries = try? fm.contentsOfDirectory(atPath: ddRoot)
        else {
            return SourcePackagesBootstrapResult()
        }

        let canonicalSlotsDir = normalizePath(URL(fileURLWithPath: repo.slotsDir).resolvingSymlinksInPath().path)
        var rawWorktrees: [String] = [repo.worktree, repo.main]
        if fm.fileExists(atPath: repo.main) {
            rawWorktrees.append(contentsOf: GitClient.listWorktreePaths(in: repo.main))
        }
        var worktreeRoots: [String] = []
        var seenRoots = Set<String>()
        for raw in rawWorktrees where !raw.isEmpty {
            let norm = normalizePath(URL(fileURLWithPath: raw).resolvingSymlinksInPath().path)
            if norm == canonicalSlotsDir || norm.hasPrefix(canonicalSlotsDir + "/") {
                continue
            }
            if seenRoots.insert(norm).inserted {
                worktreeRoots.append(norm)
            }
        }
        guard !worktreeRoots.isEmpty else {
            return SourcePackagesBootstrapResult()
        }

        struct DonorCandidate {
            let ddPath: String
            let donorWorktreeRoot: String
            let stateMtime: Date
            let subdirs: [String]
        }

        var candidates: [DonorCandidate] = []
        let skipDirs: Set<String> = ["ModuleCache", "CompilationCache", "SDKStatCaches", "SymbolCache.noindex"]

        for entry in entries.sorted() {
            if entry.hasPrefix(".") || skipDirs.contains(entry) {
                continue
            }
            let ddPath = URL(fileURLWithPath: ddRoot).appendingPathComponent(entry).path
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: ddPath, isDirectory: &isDir), isDir.boolValue else {
                continue
            }

            let infoPlistPath = URL(fileURLWithPath: ddPath).appendingPathComponent("info.plist").path
            guard let plistData = try? Data(contentsOf: URL(fileURLWithPath: infoPlistPath)),
                  let plist = (try? PropertyListSerialization.propertyList(from: plistData, format: nil)) as? [String: Any],
                  let workspacePath = plist["WorkspacePath"] as? String,
                  !workspacePath.isEmpty
            else {
                continue
            }

            let normWorkspace = normalizePath(workspacePath)
            guard let matchedWorktree = matchWorktreeRoot(
                workspacePath: normWorkspace,
                containerRelPath: containerRelPath,
                worktreeRoots: worktreeRoots
            ) else {
                continue
            }

            let spURL = URL(fileURLWithPath: ddPath).appendingPathComponent("SourcePackages")
            let statePath = spURL.appendingPathComponent("workspace-state.json").path
            guard fm.fileExists(atPath: statePath) else {
                continue
            }

            let subdirs = ["repositories", "checkouts", "artifacts"].filter { name in
                var subIsDir: ObjCBool = false
                let path = spURL.appendingPathComponent(name).path
                return fm.fileExists(atPath: path, isDirectory: &subIsDir) && subIsDir.boolValue
            }
            guard !subdirs.isEmpty else {
                continue
            }

            let mtime = (try? fm.attributesOfItem(atPath: statePath)[.modificationDate] as? Date) ?? .distantPast
            candidates.append(
                DonorCandidate(
                    ddPath: ddPath,
                    donorWorktreeRoot: matchedWorktree,
                    stateMtime: mtime,
                    subdirs: subdirs
                )
            )
        }

        guard let best = candidates.sorted(by: { $0.stateMtime > $1.stateMtime }).first else {
            return SourcePackagesBootstrapResult()
        }

        let targetSP = URL(fileURLWithPath: targetSlot.derivedData).appendingPathComponent("SourcePackages")
        let donorSP = URL(fileURLWithPath: best.ddPath).appendingPathComponent("SourcePackages")
        try? fm.createDirectory(at: targetSP, withIntermediateDirectories: true)

        var clonedAny = false
        for name in best.subdirs {
            let srcPath = donorSP.appendingPathComponent(name).path
            let dstPath = targetSP.appendingPathComponent(name).path
            if !fm.fileExists(atPath: dstPath), Darwin.clonefile(srcPath, dstPath, 0) == 0 {
                clonedAny = true
            }
        }
        guard clonedAny else {
            return SourcePackagesBootstrapResult()
        }

        let donorStatePath = donorSP.appendingPathComponent("workspace-state.json").path
        let targetStateURL = targetSP.appendingPathComponent("workspace-state.json")
        if let rawData = try? Data(contentsOf: URL(fileURLWithPath: donorStatePath)),
           let rewritten = rewriteWorkspaceStateData(
               rawData,
               pathPairs: [
                   (from: best.ddPath, to: targetSlot.derivedData),
                   (from: best.donorWorktreeRoot, to: targetSlot.src),
               ]
           )
        {
            try? rewritten.write(to: targetStateURL, options: .atomic)
        }

        let label = URL(fileURLWithPath: best.ddPath).lastPathComponent
        return SourcePackagesBootstrapResult(
            bootstrapped: true,
            sourceDescription: "Xcode DerivedData (\(label))",
            donorPackageResolvedHash: nil,
            fromXcodeDerivedData: true
        )
    }

    public static func computePackageResolvedHash(
        in slotSrc: String,
        containerRelPath: String? = nil,
        slotCwd: String? = nil
    ) -> (hash: String?, revisions: Set<String>) {
        let fm = FileManager.default
        let normRoot = normalizePath(slotSrc)
        let prefix = normRoot == "/" ? "/" : normRoot + "/"

        guard let targetFullPath = resolveContainerPackageResolvedPath(
            slotSrc: normRoot,
            containerRelPath: containerRelPath,
            slotCwd: slotCwd,
            fileManager: fm
        ), let data = try? Data(contentsOf: URL(fileURLWithPath: targetFullPath)) else {
            return (nil, [])
        }

        let normTarget = normalizePath(targetFullPath)
        let rel = normTarget.hasPrefix(prefix)
            ? String(normTarget.dropFirst(prefix.count))
            : URL(fileURLWithPath: normTarget).lastPathComponent

        var hasher = SHA256()
        hasher.update(data: Data(rel.utf8))
        hasher.update(data: Data([0]))
        hasher.update(data: data)
        hasher.update(data: Data([0]))

        let digestHex = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return ("\(packageResolvedHashVersionPrefix)\(digestHex)", extractResolvedRevisions(from: data))
    }

    private static func resolveContainerPackageResolvedPath(
        slotSrc: String,
        containerRelPath: String?,
        slotCwd: String?,
        fileManager fm: FileManager
    ) -> String? {
        if let containerRelPath, !containerRelPath.isEmpty {
            let containerURL = containerRelPath.hasPrefix("/")
                ? URL(fileURLWithPath: containerRelPath)
                : URL(fileURLWithPath: slotSrc).appendingPathComponent(containerRelPath)
            let resolvedURL: URL?
            if containerRelPath.hasSuffix(".xcworkspace") {
                resolvedURL = containerURL.appendingPathComponent("xcshareddata/swiftpm/Package.resolved")
            } else if containerRelPath.hasSuffix(".xcodeproj") {
                resolvedURL = containerURL.appendingPathComponent("project.xcworkspace/xcshareddata/swiftpm/Package.resolved")
            } else {
                resolvedURL = nil
            }
            if let resolvedURL, fm.fileExists(atPath: resolvedURL.path) {
                return resolvedURL.path
            }
            return nil
        }

        let searchDir = normalizePath(slotCwd ?? slotSrc)
        let directResolved = URL(fileURLWithPath: searchDir).appendingPathComponent("Package.resolved").path
        if fm.fileExists(atPath: directResolved) {
            return directResolved
        }

        let entries = ((try? fm.contentsOfDirectory(atPath: searchDir)) ?? []).sorted()
        for entry in entries where entry.hasSuffix(".xcworkspace") {
            let candidate = URL(fileURLWithPath: searchDir)
                .appendingPathComponent(entry)
                .appendingPathComponent("xcshareddata/swiftpm/Package.resolved")
                .path
            if fm.fileExists(atPath: candidate) {
                return candidate
            }
        }
        for entry in entries where entry.hasSuffix(".xcodeproj") {
            let candidate = URL(fileURLWithPath: searchDir)
                .appendingPathComponent(entry)
                .appendingPathComponent("project.xcworkspace/xcshareddata/swiftpm/Package.resolved")
                .path
            if fm.fileExists(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }

    public static func workspaceStateCoversRevisions(_ revisions: Set<String>, in slotDerivedData: String) -> Bool {
        guard !revisions.isEmpty else { return false }
        let statePath = URL(fileURLWithPath: slotDerivedData)
            .appendingPathComponent("SourcePackages/workspace-state.json")
            .path
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: statePath)),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let object = root["object"] as? [String: Any],
              let deps = object["dependencies"] as? [[String: Any]]
        else {
            return false
        }

        var availableRevisions = Set<String>()
        for dep in deps {
            if let state = dep["state"] as? [String: Any],
               let checkoutState = state["checkoutState"] as? [String: Any],
               let rev = checkoutState["revision"] as? String,
               !rev.isEmpty
            {
                availableRevisions.insert(rev)
            }
        }
        return revisions.isSubset(of: availableRevisions)
    }

    public static func shouldSkipPackageUpdates(
        args: [String],
        slotDerivedData: String,
        currentResolvedHash: String?,
        currentRevisions: Set<String>,
        recordedResolvedHash: String?,
        bootstrappedFromXcode: Bool
    ) -> Bool {
        evaluatePackageResolution(
            args: args,
            slotDerivedData: slotDerivedData,
            currentResolvedHash: currentResolvedHash,
            currentRevisions: currentRevisions,
            recordedResolvedHash: recordedResolvedHash,
            bootstrappedFromXcode: bootstrappedFromXcode
        ) == .skipOffline
    }

    public static func evaluatePackageResolution(
        args: [String],
        slotDerivedData: String,
        currentResolvedHash: String?,
        currentRevisions: Set<String>,
        recordedResolvedHash: String?,
        bootstrappedFromXcode: Bool
    ) -> PackageResolutionReason {
        if args.contains(where: { packageResolutionOverrideFlags.contains($0) }) {
            return .callerOverride
        }
        guard let currentResolvedHash else {
            return .noResolvedFile
        }
        let statePath = URL(fileURLWithPath: slotDerivedData)
            .appendingPathComponent("SourcePackages/workspace-state.json")
            .path
        if FileManager.default.fileExists(atPath: statePath) {
            if currentResolvedHash == recordedResolvedHash {
                return .skipOffline
            }
            if bootstrappedFromXcode && workspaceStateCoversRevisions(currentRevisions, in: slotDerivedData) {
                return .skipOffline
            }
        }
        if let recorded = recordedResolvedHash {
            if !recorded.hasPrefix(packageResolvedHashVersionPrefix) {
                return .formatChanged
            }
            return .resolvedChanged
        }
        return .coldSlot
    }

    static func rewriteWorkspaceStateData(
        _ data: Data,
        fromSlot: SlotPaths,
        toSlot: SlotPaths
    ) -> Data? {
        rewriteWorkspaceStateData(
            data,
            pathPairs: [
                (from: fromSlot.src, to: toSlot.src),
                (from: fromSlot.derivedData, to: toSlot.derivedData),
            ]
        )
    }

    static func rewriteWorkspaceStateData(
        _ data: Data,
        pathPairs: [(from: String, to: String)]
    ) -> Data? {
        guard let root = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else {
            return nil
        }

        func rewriteString(_ value: String) -> String {
            var current = value
            for pair in pathPairs {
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

    private static func matchWorktreeRoot(
        workspacePath: String,
        containerRelPath: String?,
        worktreeRoots: [String]
    ) -> String? {
        let workspaceVariants = pathVariants(workspacePath)
        for wt in worktreeRoots {
            for wtVariant in pathVariants(wt) {
                if let rel = containerRelPath {
                    let expected = URL(fileURLWithPath: wtVariant).appendingPathComponent(rel).standardizedFileURL.path
                    if workspaceVariants.contains(expected) {
                        return wt
                    }
                } else {
                    let prefix = wtVariant == "/" ? "/" : wtVariant + "/"
                    if workspaceVariants.contains(where: { $0.hasPrefix(prefix) }) {
                        return wt
                    }
                }
            }
        }
        return nil
    }

    private static func extractResolvedRevisions(from data: Data) -> Set<String> {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return []
        }
        let pinsArray: [[String: Any]]
        if let v2Pins = root["pins"] as? [[String: Any]] {
            pinsArray = v2Pins
        } else if let obj = root["object"] as? [String: Any],
                  let v1Pins = obj["pins"] as? [[String: Any]]
        {
            pinsArray = v1Pins
        } else {
            return []
        }

        var revs = Set<String>()
        for pin in pinsArray {
            if let state = pin["state"] as? [String: Any],
               let rev = state["revision"] as? String,
               !rev.isEmpty
            {
                revs.insert(rev)
            }
        }
        return revs
    }

    private static func normalizePath(_ path: String) -> String {
        let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
        if standardized.count > 1, standardized.hasSuffix("/") {
            return String(standardized.dropLast())
        }
        return standardized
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
