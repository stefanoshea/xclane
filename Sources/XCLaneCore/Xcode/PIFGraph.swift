import Foundation

public struct AffectedTargetsResult: Codable, Sendable, Equatable {
    public let changedFiles: [String]
    public let matchedFiles: [String]
    public let unmatchedFiles: [String]
    public let owningTargets: [String]
    public let affectedTargets: [String]
    public let affectedTestTargets: [String]
    public let requiresFullTestFallback: Bool
    public let fallbackReason: String?

    public init(
        changedFiles: [String],
        matchedFiles: [String],
        unmatchedFiles: [String],
        owningTargets: [String],
        affectedTargets: [String],
        affectedTestTargets: [String],
        requiresFullTestFallback: Bool,
        fallbackReason: String? = nil
    ) {
        self.changedFiles = changedFiles
        self.matchedFiles = matchedFiles
        self.unmatchedFiles = unmatchedFiles
        self.owningTargets = owningTargets
        self.affectedTargets = affectedTargets
        self.affectedTestTargets = affectedTestTargets
        self.requiresFullTestFallback = requiresFullTestFallback
        self.fallbackReason = fallbackReason
    }
}

public struct PIFGraph: Sendable {
    public struct TargetNode: Sendable, Equatable {
        public let guid: String
        public let name: String
        public let productTypeIdentifier: String

        public var isTestTarget: Bool {
            productTypeIdentifier.contains("unit-test") || productTypeIdentifier.contains("ui-testing")
        }
    }

    public let targetsByGUID: [String: TargetNode]
    public let sourceToTargetGUIDs: [String: Set<String>]
    public let reverseEdges: [String: Set<String>]

    private static let codeExtensions: Set<String> = [
        "swift", "m", "mm", "c", "cc", "cpp", "cxx", "h", "hh", "hpp",
    ]

    public static func load(from derivedDataPath: String, slotSrc: String) -> PIFGraph? {
        let pifRoot = URL(fileURLWithPath: derivedDataPath)
            .appendingPathComponent("Build")
            .appendingPathComponent("Intermediates.noindex")
            .appendingPathComponent("XCBuildData")
            .appendingPathComponent("PIFCache")
        let wsDir = pifRoot.appendingPathComponent("workspace")
        let fm = FileManager.default
        guard fm.fileExists(atPath: wsDir.path),
              let wsEntries = try? fm.contentsOfDirectory(
                  at: wsDir,
                  includingPropertiesForKeys: [.contentModificationDateKey],
                  options: [.skipsHiddenFiles]
              )
        else {
            return nil
        }

        let jsonWS = wsEntries
            .filter { $0.lastPathComponent.hasSuffix("-json") }
            .sorted { lhs, rhs in
                let lm = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let rm = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return lm > rm
            }
        guard let latestWS = jsonWS.first,
              let wsData = try? Data(contentsOf: latestWS),
              let wsObj = try? JSONSerialization.jsonObject(with: wsData) as? [String: Any],
              let projectRefs = wsObj["projects"] as? [String]
        else {
            return nil
        }

        let projDir = pifRoot.appendingPathComponent("project")
        let targetDir = pifRoot.appendingPathComponent("target")
        let slotSrcVariants = normalizedRootVariants(slotSrc)

        var fileGUIDToRelPath: [String: String] = [:]
        var rawTargets: [(guid: String, dict: [String: Any])] = []
        var projectFilesCache: [String]? = nil
        var targetFilesCache: [String]? = nil

        for projRef in projectRefs {
            guard let projFileURL = resolvePIFFile(ref: projRef, in: projDir, cachedListing: &projectFilesCache, fm: fm),
                  let pdata = try? Data(contentsOf: projFileURL),
                  let pObj = try? JSONSerialization.jsonObject(with: pdata) as? [String: Any]
            else {
                continue
            }

            let projectBasePath = (pObj["projectDirectory"] as? String)
                ?? (pObj["path"] as? String).map { URL(fileURLWithPath: $0).deletingLastPathComponent().path }
                ?? slotSrc
            if let groupTree = pObj["groupTree"] as? [String: Any] {
                walkGroup(
                    node: groupTree,
                    currentDir: projectBasePath,
                    projectDir: projectBasePath,
                    slotSrcVariants: slotSrcVariants,
                    fileGUIDToRelPath: &fileGUIDToRelPath
                )
            }

            for targetRef in (pObj["targets"] as? [String]) ?? [] {
                guard let tfURL = resolvePIFFile(ref: targetRef, in: targetDir, cachedListing: &targetFilesCache, fm: fm),
                      let tdata = try? Data(contentsOf: tfURL),
                      let tObj = try? JSONSerialization.jsonObject(with: tdata) as? [String: Any],
                      let guid = tObj["guid"] as? String
                else {
                    continue
                }
                rawTargets.append((guid: guid, dict: tObj))
            }
        }

        guard !rawTargets.isEmpty else { return nil }

        var targetsByGUID: [String: TargetNode] = [:]
        var nameToGUIDs: [String: [String]] = [:]
        for (guid, dict) in rawTargets {
            let name = (dict["name"] as? String) ?? guid
            let productType = (dict["productTypeIdentifier"] as? String) ?? ""
            targetsByGUID[guid] = TargetNode(guid: guid, name: name, productTypeIdentifier: productType)
            nameToGUIDs[name, default: []].append(guid)
        }

        var sourceToTargetGUIDs: [String: Set<String>] = [:]
        var reverseEdges: [String: Set<String>] = [:]

        for (guid, dict) in rawTargets {
            for phase in (dict["buildPhases"] as? [[String: Any]]) ?? [] {
                guard (phase["type"] as? String) == "com.apple.buildphase.sources" else { continue }
                for bf in (phase["buildFiles"] as? [[String: Any]]) ?? [] {
                    if let fref = bf["fileReference"] as? String,
                       let relPath = fileGUIDToRelPath[fref]
                    {
                        sourceToTargetGUIDs[relPath, default: []].insert(guid)
                    }
                }
            }

            for dep in (dict["dependencies"] as? [[String: Any]]) ?? [] {
                let dguid = dep["guid"] as? String
                let dname = dep["name"] as? String
                if let dguid, targetsByGUID[dguid] != nil {
                    reverseEdges[dguid, default: []].insert(guid)
                } else if let dname, let matchedGUIDs = nameToGUIDs[dname] {
                    for mg in matchedGUIDs {
                        reverseEdges[mg, default: []].insert(guid)
                    }
                }
            }
        }

        return PIFGraph(
            targetsByGUID: targetsByGUID,
            sourceToTargetGUIDs: sourceToTargetGUIDs,
            reverseEdges: reverseEdges
        )
    }

    public func affectedTargets(forChangedPaths changed: Set<String>) -> AffectedTargetsResult {
        let sortedChanged = changed.sorted()

        for rel in sortedChanged {
            if Self.requiresFullFallbackConfigFile(rel) {
                return AffectedTargetsResult(
                    changedFiles: sortedChanged,
                    matchedFiles: [],
                    unmatchedFiles: [],
                    owningTargets: [],
                    affectedTargets: [],
                    affectedTestTargets: [],
                    requiresFullTestFallback: true,
                    fallbackReason: "Project configuration or manifest changed (\(rel))"
                )
            }
        }

        var matchedFiles: [String] = []
        var unmatchedCodeFiles: [String] = []
        var owningGUIDs = Set<String>()

        for rel in sortedChanged {
            if let owners = sourceToTargetGUIDs[rel], !owners.isEmpty {
                matchedFiles.append(rel)
                owningGUIDs.formUnion(owners)
            } else if Self.isSourceCodeFile(rel) {
                unmatchedCodeFiles.append(rel)
            }
        }

        if !unmatchedCodeFiles.isEmpty {
            return AffectedTargetsResult(
                changedFiles: sortedChanged,
                matchedFiles: matchedFiles,
                unmatchedFiles: unmatchedCodeFiles,
                owningTargets: owningGUIDs.compactMap { targetsByGUID[$0]?.name }.sorted(),
                affectedTargets: [],
                affectedTestTargets: [],
                requiresFullTestFallback: true,
                fallbackReason: "Unmapped source file(s) missing from PIFCache: \(unmatchedCodeFiles.prefix(3).joined(separator: ", "))"
            )
        }

        var visited = owningGUIDs
        var queue = Array(owningGUIDs)
        var headIdx = 0
        while headIdx < queue.count {
            let cur = queue[headIdx]
            headIdx += 1
            for parentGUID in reverseEdges[cur] ?? [] where !visited.contains(parentGUID) {
                visited.insert(parentGUID)
                queue.append(parentGUID)
            }
        }

        let owningNames = Set(owningGUIDs.compactMap { targetsByGUID[$0]?.name }).sorted()
        let affectedNames = Set(visited.compactMap { targetsByGUID[$0]?.name }).sorted()
        let affectedTests = Set(
            visited.compactMap { guid -> String? in
                guard let node = targetsByGUID[guid], node.isTestTarget else { return nil }
                return node.name
            }
        ).sorted()

        return AffectedTargetsResult(
            changedFiles: sortedChanged,
            matchedFiles: matchedFiles,
            unmatchedFiles: [],
            owningTargets: owningNames,
            affectedTargets: affectedNames,
            affectedTestTargets: affectedTests,
            requiresFullTestFallback: false,
            fallbackReason: nil
        )
    }

    private static func isSourceCodeFile(_ relPath: String) -> Bool {
        let ext = URL(fileURLWithPath: relPath).pathExtension.lowercased()
        return codeExtensions.contains(ext)
    }

    private static func requiresFullFallbackConfigFile(_ relPath: String) -> Bool {
        let fileName = URL(fileURLWithPath: relPath).lastPathComponent
        if fileName == "project.pbxproj"
            || fileName == "Package.swift"
            || fileName == "Package.resolved"
            || fileName == "Info.plist"
        {
            return true
        }
        let ext = URL(fileURLWithPath: relPath).pathExtension.lowercased()
        return ext == "xcconfig" || ext == "xctestplan" || ext == "xcscheme" || ext == "entitlements"
    }

    private static func resolvePIFFile(
        ref: String,
        in dir: URL,
        cachedListing: inout [String]?,
        fm: FileManager
    ) -> URL? {
        let direct = dir.appendingPathComponent("\(ref)-json")
        if fm.fileExists(atPath: direct.path) {
            return direct
        }
        let prefix = ref.components(separatedBy: "_subobjects=").first ?? ref
        if cachedListing == nil {
            cachedListing = ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).sorted()
        }
        if let match = cachedListing?.first(where: { $0.hasPrefix(prefix) && $0.hasSuffix("-json") }) {
            return dir.appendingPathComponent(match)
        }
        return nil
    }

    private static func walkGroup(
        node: [String: Any],
        currentDir: String,
        projectDir: String,
        slotSrcVariants: [String],
        fileGUIDToRelPath: inout [String: String]
    ) {
        let sourceTree = (node["sourceTree"] as? String) ?? "<group>"
        let rel = (node["path"] as? String) ?? ""

        let nextPath: String
        switch sourceTree {
        case "SOURCE_ROOT":
            nextPath = rel.isEmpty
                ? projectDir
                : URL(fileURLWithPath: projectDir).appendingPathComponent(rel).standardizedFileURL.path
        case "<absolute>":
            nextPath = rel.isEmpty ? currentDir : URL(fileURLWithPath: rel).standardizedFileURL.path
        case "DEVELOPER_DIR":
            nextPath = "/Applications/Xcode.app/Contents/Developer"
        default:
            nextPath = rel.isEmpty
                ? currentDir
                : URL(fileURLWithPath: currentDir).appendingPathComponent(rel).standardizedFileURL.path
        }

        if let guid = node["guid"] as? String, (node["type"] as? String) == "file" {
            if let repoRel = relativePath(of: nextPath, withinAny: slotSrcVariants) {
                fileGUIDToRelPath[guid] = repoRel
            }
        }

        for child in (node["children"] as? [[String: Any]]) ?? [] {
            walkGroup(
                node: child,
                currentDir: nextPath,
                projectDir: projectDir,
                slotSrcVariants: slotSrcVariants,
                fileGUIDToRelPath: &fileGUIDToRelPath
            )
        }
    }

    private static func normalizedRootVariants(_ root: String) -> [String] {
        let std = URL(fileURLWithPath: root).standardizedFileURL.path
        let resolved = URL(fileURLWithPath: std).resolvingSymlinksInPath().standardizedFileURL.path
        var out: [String] = []
        for candidate in [resolved, std] where !candidate.isEmpty && !out.contains(candidate) {
            out.append(candidate)
            for prefix in ["/private/var", "/private/tmp"] where candidate.hasPrefix(prefix + "/") || candidate == prefix {
                let alias = String(candidate.dropFirst("/private".count))
                if !out.contains(alias) { out.append(alias) }
            }
            for prefix in ["/var", "/tmp"] where candidate.hasPrefix(prefix + "/") || candidate == prefix {
                let alias = "/private" + candidate
                if !out.contains(alias) { out.append(alias) }
            }
        }
        return out
    }

    private static func relativePath(of absPath: String, withinAny roots: [String]) -> String? {
        for root in roots {
            let prefix = root == "/" ? "/" : root + "/"
            if absPath.hasPrefix(prefix) {
                return String(absPath.dropFirst(prefix.count))
            }
        }
        return nil
    }
}
