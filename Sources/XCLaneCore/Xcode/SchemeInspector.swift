import Foundation

public struct SchemeInfo: Sendable, Equatable {
  public let schemeName: String
  public let platform: String?
  public let buildConfiguration: String?
  public let testConfiguration: String?
  public let archiveConfiguration: String?
  public let unitTestTargets: [String]
  public let uiTestTargets: [String]
  public let testPlans: [String]

  public init(
    schemeName: String,
    platform: String? = nil,
    buildConfiguration: String? = nil,
    testConfiguration: String? = nil,
    archiveConfiguration: String? = nil,
    unitTestTargets: [String] = [],
    uiTestTargets: [String] = [],
    testPlans: [String] = []
  ) {
    self.schemeName = schemeName
    self.platform = platform
    self.buildConfiguration = buildConfiguration
    self.testConfiguration = testConfiguration
    self.archiveConfiguration = archiveConfiguration
    self.unitTestTargets = unitTestTargets
    self.uiTestTargets = uiTestTargets
    self.testPlans = testPlans
  }

  public func defaultConfiguration(forActionClass actionClass: String) -> String? {
    switch actionClass {
    case "test":
      return testConfiguration ?? buildConfiguration ?? "Debug"
    case "archive", "install":
      return archiveConfiguration ?? "Release"
    default:
      return buildConfiguration ?? "Debug"
    }
  }
}

public enum SchemeInspector {
  public static func inspect(
    scheme: String,
    repoRoot: String,
    containerRelativePath: String? = nil
  ) -> SchemeInfo? {
    let trimmedScheme = scheme.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedScheme.isEmpty,
      trimmedScheme != ".",
      !trimmedScheme.contains("/"),
      !trimmedScheme.contains("\\"),
      !trimmedScheme.contains("..")
    else { return nil }

    let canonicalRepoRoot = URL(fileURLWithPath: repoRoot)
      .resolvingSymlinksInPath()
      .standardizedFileURL
      .path

    let fm = FileManager.default
    let schemeURL = findSchemeFile(
      scheme: trimmedScheme,
      canonicalRepoRoot: canonicalRepoRoot,
      containerRelativePath: containerRelativePath,
      fileManager: fm
    )

    var parsedScheme: ParsedScheme?
    if let schemeURL,
      isContained(path: schemeURL.path, inside: canonicalRepoRoot),
      let data = try? Data(contentsOf: schemeURL)
    {
      let parser = SchemeXMLParser()
      let xml = XMLParser(data: data)
      xml.delegate = parser
      if xml.parse() {
        parsedScheme = parser.result
      }
    }

    let containerBaseDir: String = {
      if let schemeURL {
        // <container>/(xcshareddata|xcuserdata/...)/xcschemes/<Scheme>.xcscheme
        var cursor = schemeURL.deletingLastPathComponent()
        for _ in 0..<4 {
          let ext = cursor.pathExtension.lowercased()
          if ext == "xcodeproj" || ext == "xcworkspace" {
            let candidate = cursor.deletingLastPathComponent().path
            if isContained(path: candidate, inside: canonicalRepoRoot) {
              return URL(fileURLWithPath: candidate)
                .resolvingSymlinksInPath()
                .standardizedFileURL
                .path
            }
            return canonicalRepoRoot
          }
          cursor = cursor.deletingLastPathComponent()
        }
      }
      if let rel = containerRelativePath, !rel.isEmpty {
        let full =
          rel.hasPrefix("/")
          ? rel
          : URL(fileURLWithPath: canonicalRepoRoot).appendingPathComponent(rel).path
        let candidate = URL(fileURLWithPath: full).deletingLastPathComponent().path
        if isContained(path: candidate, inside: canonicalRepoRoot) {
          return URL(fileURLWithPath: candidate)
            .resolvingSymlinksInPath()
            .standardizedFileURL
            .path
        }
      }
      return canonicalRepoRoot
    }()

    var unitTestTargets: [String] = []
    var uiTestTargets: [String] = []
    var detectedPlatform: String?
    var pbxCache: [String: ParsedPBXProj] = [:]

    func loadPBX(for referencedContainer: String?) -> ParsedPBXProj? {
      guard
        let refPath = resolveContainerPath(
          referencedContainer: referencedContainer,
          baseDir: containerBaseDir,
          canonicalRepoRoot: canonicalRepoRoot,
          containerRelativePath: containerRelativePath,
          fileManager: fm
        )
      else {
        return nil
      }
      if let cached = pbxCache[refPath] {
        return cached
      }
      let pbxURL = URL(fileURLWithPath: refPath).appendingPathComponent("project.pbxproj")
      guard isContained(path: pbxURL.path, inside: canonicalRepoRoot),
        let text = try? String(contentsOf: pbxURL, encoding: .utf8)
      else {
        return nil
      }
      let parsed = parsePBXProj(text)
      pbxCache[refPath] = parsed
      return parsed
    }

    if let parsedScheme {
      // Primary target platform from launch target, falling back to first build action entry.
      let primaryRefs = parsedScheme.launchBuildables + parsedScheme.buildBuildables
      for ref in primaryRefs {
        guard let pbx = loadPBX(for: ref.referencedContainer) else { continue }
        if let target = pbx.findTarget(id: ref.blueprintIdentifier, name: ref.blueprintName) {
          if let plat = pbx.platform(for: target) {
            detectedPlatform = plat
            break
          }
        }
      }

      // Classify testable references into unit vs UI test targets.
      for ref in parsedScheme.testableBuildables where !ref.skipped {
        guard let targetName = ref.blueprintName, !targetName.isEmpty else { continue }
        if let pbx = loadPBX(for: ref.referencedContainer),
          let target = pbx.findTarget(id: ref.blueprintIdentifier, name: targetName)
        {
          if target.productType.contains("ui-testing") {
            if !uiTestTargets.contains(targetName) {
              uiTestTargets.append(targetName)
            }
          } else if target.productType.contains("unit-test") {
            if !unitTestTargets.contains(targetName) {
              unitTestTargets.append(targetName)
            }
          }
        } else if targetName.localizedCaseInsensitiveContains("UITest") {
          if !uiTestTargets.contains(targetName) {
            uiTestTargets.append(targetName)
          }
        }
      }
    }

    if detectedPlatform == nil {
      detectedPlatform = heuristicPlatform(fromSchemeName: trimmedScheme)
    }

    let testPlans = collectTestPlans(
      schemeRefs: parsedScheme?.testPlanReferences ?? [],
      searchDirs: [containerBaseDir, canonicalRepoRoot],
      canonicalRepoRoot: canonicalRepoRoot,
      fileManager: fm
    )

    if parsedScheme == nil && detectedPlatform == nil && testPlans.isEmpty {
      return nil
    }

    return SchemeInfo(
      schemeName: trimmedScheme,
      platform: detectedPlatform,
      buildConfiguration: parsedScheme?.launchConfiguration,
      testConfiguration: parsedScheme?.testConfiguration,
      archiveConfiguration: parsedScheme?.archiveConfiguration,
      unitTestTargets: unitTestTargets.sorted(),
      uiTestTargets: uiTestTargets.sorted(),
      testPlans: testPlans.sorted()
    )
  }

  public static func heuristicPlatform(fromSchemeName scheme: String) -> String? {
    let tokens = splitIdentifierTokens(scheme)
    if tokens.contains(where: { $0 == "watch" || $0 == "watchos" || $0 == "watchkit" }) {
      return "watchOS Simulator"
    }
    if tokens.contains(where: { $0 == "tvos" || $0 == "appletv" }) {
      return "tvOS Simulator"
    }
    if tokens.contains(where: { $0 == "visionos" || $0 == "vision" }) {
      return "visionOS Simulator"
    }
    return nil
  }

  private static func splitIdentifierTokens(_ raw: String) -> [String] {
    var tokens: [String] = []
    var current = ""
    let chars = Array(raw)
    for idx in chars.indices {
      let ch = chars[idx]
      if !ch.isLetter && !ch.isNumber {
        if !current.isEmpty {
          tokens.append(current.lowercased())
          current = ""
        }
        continue
      }
      if !current.isEmpty, ch.isUppercase {
        let prev = chars[idx - 1]
        let nextIsLower = (idx + 1 < chars.count) && chars[idx + 1].isLowercase
        if prev.isLowercase || prev.isNumber || (prev.isUppercase && nextIsLower) {
          tokens.append(current.lowercased())
          current = ""
        }
      }
      current.append(ch)
    }
    if !current.isEmpty {
      tokens.append(current.lowercased())
    }
    return tokens
  }

  private static func isContained(path: String, inside canonicalRoot: String) -> Bool {
    let resolved = URL(fileURLWithPath: path)
      .resolvingSymlinksInPath()
      .standardizedFileURL
      .path
    if resolved == canonicalRoot { return true }
    let prefix = canonicalRoot == "/" ? "/" : canonicalRoot + "/"
    return resolved.hasPrefix(prefix)
  }

  private static func findSchemeFile(
    scheme: String,
    canonicalRepoRoot: String,
    containerRelativePath: String?,
    fileManager fm: FileManager
  ) -> URL? {
    let targetFile = "\(scheme).xcscheme"
    var containers: [URL] = []

    if let rel = containerRelativePath, !rel.isEmpty {
      let url =
        rel.hasPrefix("/")
        ? URL(fileURLWithPath: rel)
        : URL(fileURLWithPath: canonicalRepoRoot).appendingPathComponent(rel)
      if isContained(path: url.path, inside: canonicalRepoRoot) {
        containers.append(url.resolvingSymlinksInPath().standardizedFileURL)
      }
    }

    // Shallow scan (depth <= 2) for *.xcworkspace and *.xcodeproj
    func scanContainers(dir: URL, depth: Int) {
      guard depth <= 2,
        isContained(path: dir.path, inside: canonicalRepoRoot),
        let entries = try? fm.contentsOfDirectory(
          at: dir,
          includingPropertiesForKeys: [.isDirectoryKey],
          options: [.skipsHiddenFiles]
        )
      else { return }
      for item in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
        guard isContained(path: item.path, inside: canonicalRepoRoot) else { continue }
        let ext = item.pathExtension.lowercased()
        if ext == "xcworkspace" || ext == "xcodeproj" {
          let resolvedItem = item.resolvingSymlinksInPath().standardizedFileURL
          if !containers.contains(resolvedItem) {
            containers.append(resolvedItem)
          }
          continue
        }
        if (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
          let name = item.lastPathComponent
          if name == "DerivedData" || name == "SourcePackages" || name == "node_modules"
            || name == "Pods" || name == "Carthage"
          {
            continue
          }
          scanContainers(dir: item, depth: depth + 1)
        }
      }
    }
    scanContainers(dir: URL(fileURLWithPath: canonicalRepoRoot), depth: 0)

    for container in containers {
      let shared = container.appendingPathComponent("xcshareddata/xcschemes/\(targetFile)")
      if fm.fileExists(atPath: shared.path),
        isContained(path: shared.path, inside: canonicalRepoRoot)
      {
        return shared
      }
      let userdata = container.appendingPathComponent("xcuserdata")
      if isContained(path: userdata.path, inside: canonicalRepoRoot),
        let users = try? fm.contentsOfDirectory(
          at: userdata, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
      {
        for userDir in users.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
          guard isContained(path: userDir.path, inside: canonicalRepoRoot) else { continue }
          let candidate = userDir.appendingPathComponent("xcschemes/\(targetFile)")
          if fm.fileExists(atPath: candidate.path),
            isContained(path: candidate.path, inside: canonicalRepoRoot)
          {
            return candidate
          }
        }
      }
    }

    // Also check inner .xcodeproj inside a .xcworkspace contents.xcworkspacedata
    for container in containers where container.pathExtension.lowercased() == "xcworkspace" {
      let wsDataURL = container.appendingPathComponent("contents.xcworkspacedata")
      guard isContained(path: wsDataURL.path, inside: canonicalRepoRoot),
        let text = try? String(contentsOf: wsDataURL, encoding: .utf8)
      else { continue }
      let baseDir = container.deletingLastPathComponent()
      for loc in extractWorkspaceFileRefs(from: text) where loc.hasSuffix(".xcodeproj") {
        let projURL = baseDir.appendingPathComponent(loc).standardizedFileURL
        guard isContained(path: projURL.path, inside: canonicalRepoRoot) else { continue }
        let shared = projURL.appendingPathComponent("xcshareddata/xcschemes/\(targetFile)")
        if fm.fileExists(atPath: shared.path),
          isContained(path: shared.path, inside: canonicalRepoRoot)
        {
          return shared
        }
      }
    }

    return nil
  }

  private static func extractWorkspaceFileRefs(from xml: String) -> [String] {
    var refs: [String] = []
    let pattern = #"location\s*=\s*"(?:group|container):([^"]+)""#
    guard let regex = try? NSRegularExpression(pattern: pattern) else { return refs }
    let range = NSRange(xml.startIndex..., in: xml)
    for match in regex.matches(in: xml, range: range) {
      if let r = Range(match.range(at: 1), in: xml) {
        refs.append(String(xml[r]))
      }
    }
    return refs
  }

  private static func resolveContainerPath(
    referencedContainer: String?,
    baseDir: String,
    canonicalRepoRoot: String,
    containerRelativePath: String?,
    fileManager fm: FileManager
  ) -> String? {
    func accepted(_ path: String) -> String? {
      guard fm.fileExists(atPath: path),
        isContained(path: path, inside: canonicalRepoRoot)
      else { return nil }
      return URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    }

    if let raw = referencedContainer, !raw.isEmpty {
      let stripped: String
      if raw.hasPrefix("container:") {
        stripped = String(raw.dropFirst("container:".count))
      } else if raw.hasPrefix("group:") {
        stripped = String(raw.dropFirst("group:".count))
      } else {
        stripped = raw
      }
      if stripped.hasPrefix("/") {
        return accepted(stripped)
      }
      let fromBase = URL(fileURLWithPath: baseDir).appendingPathComponent(stripped)
        .standardizedFileURL.path
      if let ok = accepted(fromBase) {
        return ok
      }
      let fromRepo = URL(fileURLWithPath: canonicalRepoRoot).appendingPathComponent(stripped)
        .standardizedFileURL.path
      if let ok = accepted(fromRepo) {
        return ok
      }
    }
    if let rel = containerRelativePath, rel.lowercased().hasSuffix(".xcodeproj") {
      let full =
        rel.hasPrefix("/")
        ? rel
        : URL(fileURLWithPath: canonicalRepoRoot).appendingPathComponent(rel)
          .standardizedFileURL.path
      if let ok = accepted(full) {
        return ok
      }
    }
    return nil
  }

  private static func collectTestPlans(
    schemeRefs: [String],
    searchDirs: [String],
    canonicalRepoRoot: String,
    fileManager fm: FileManager
  ) -> [String] {
    var names = Set<String>()
    for ref in schemeRefs {
      let cleaned =
        ref
        .replacingOccurrences(of: "container:", with: "")
        .replacingOccurrences(of: "group:", with: "")
      let url = URL(fileURLWithPath: cleaned)
      if url.pathExtension.lowercased() == "xctestplan" {
        names.insert(url.deletingPathExtension().lastPathComponent)
      }
    }
    if names.isEmpty {
      for dir in searchDirs {
        guard isContained(path: dir, inside: canonicalRepoRoot),
          let entries = try? fm.contentsOfDirectory(atPath: dir)
        else { continue }
        for entry in entries where entry.lowercased().hasSuffix(".xctestplan") {
          names.insert(URL(fileURLWithPath: entry).deletingPathExtension().lastPathComponent)
        }
      }
    }
    return Array(names)
  }

  // MARK: - XML Scheme Parser

  private struct BuildableRef: Sendable {
    let blueprintIdentifier: String?
    let blueprintName: String?
    let referencedContainer: String?
    let skipped: Bool
  }

  private struct ParsedScheme: Sendable {
    var launchConfiguration: String?
    var testConfiguration: String?
    var archiveConfiguration: String?
    var buildBuildables: [BuildableRef] = []
    var launchBuildables: [BuildableRef] = []
    var testableBuildables: [BuildableRef] = []
    var testPlanReferences: [String] = []
  }

  private final class SchemeXMLParser: NSObject, XMLParserDelegate {
    var result = ParsedScheme()
    private var currentAction: String?
    private var currentTestableSkipped = false

    func parser(
      _ parser: XMLParser,
      didStartElement elementName: String,
      namespaceURI: String?,
      qualifiedName qName: String?,
      attributes attributeDict: [String: String] = [:]
    ) {
      switch elementName {
      case "BuildAction":
        currentAction = "build"
      case "TestAction":
        currentAction = "test"
        if let cfg = attributeDict["buildConfiguration"], !cfg.isEmpty {
          result.testConfiguration = cfg
        }
      case "LaunchAction":
        currentAction = "launch"
        if let cfg = attributeDict["buildConfiguration"], !cfg.isEmpty {
          result.launchConfiguration = cfg
        }
      case "ArchiveAction":
        currentAction = "archive"
        if let cfg = attributeDict["buildConfiguration"], !cfg.isEmpty {
          result.archiveConfiguration = cfg
        }
      case "TestableReference":
        currentTestableSkipped = (attributeDict["skipped"]?.lowercased() == "yes")
      case "TestPlanReference":
        if let ref = attributeDict["reference"], !ref.isEmpty {
          result.testPlanReferences.append(ref)
        }
      case "BuildableReference":
        let ref = BuildableRef(
          blueprintIdentifier: attributeDict["BlueprintIdentifier"],
          blueprintName: attributeDict["BlueprintName"],
          referencedContainer: attributeDict["ReferencedContainer"],
          skipped: currentTestableSkipped
        )
        switch currentAction {
        case "launch":
          result.launchBuildables.append(ref)
        case "test":
          result.testableBuildables.append(ref)
        case "build":
          result.buildBuildables.append(ref)
        default:
          break
        }
      default:
        break
      }
    }

    func parser(
      _ parser: XMLParser,
      didEndElement elementName: String,
      namespaceURI: String?,
      qualifiedName qName: String?
    ) {
      switch elementName {
      case "TestableReference":
        currentTestableSkipped = false
      case "BuildAction", "TestAction", "LaunchAction", "ArchiveAction":
        currentAction = nil
      default:
        break
      }
    }
  }

  // MARK: - Lightweight pbxproj Parser

  private struct PBXTarget {
    let id: String
    let name: String
    let productType: String
    let buildConfigListID: String?
  }

  private struct ParsedPBXProj {
    let targets: [PBXTarget]
    let configListToConfigs: [String: [String]]
    let configSettings: [String: [String: String]]
    let projectConfigListID: String?

    func findTarget(id: String?, name: String?) -> PBXTarget? {
      if let id, !id.isEmpty, let match = targets.first(where: { $0.id == id }) {
        return match
      }
      if let name, !name.isEmpty, let match = targets.first(where: { $0.name == name }) {
        return match
      }
      return nil
    }

    func platform(for target: PBXTarget) -> String? {
      let pt = target.productType.lowercased()
      if pt.contains("watchapp") || pt.contains("watchkit") {
        return "watchOS Simulator"
      }

      if let listID = target.buildConfigListID,
        let plat = resolvePlatform(fromConfigList: listID)
      {
        return plat
      }
      if let projListID = projectConfigListID,
        let plat = resolvePlatform(fromConfigList: projListID)
      {
        return plat
      }
      return nil
    }

    private func resolvePlatform(fromConfigList listID: String) -> String? {
      guard let configIDs = configListToConfigs[listID] else { return nil }
      for cid in configIDs {
        guard let settings = configSettings[cid] else { continue }
        if let plat = detectPlatform(fromBuildSettings: settings) {
          return plat
        }
      }
      return nil
    }

    private func detectPlatform(fromBuildSettings settings: [String: String]) -> String? {
      let sdk = settings["SDKROOT"]?.lowercased() ?? ""
      let supported = settings["SUPPORTED_PLATFORMS"]?.lowercased() ?? ""

      if sdk == "watchos" || sdk == "watchsimulator" {
        return "watchOS Simulator"
      }
      if sdk == "appletvos" || sdk == "appletvsimulator" {
        return "tvOS Simulator"
      }
      if sdk == "xros" || sdk == "xrsimulator" {
        return "visionOS Simulator"
      }
      if sdk == "macosx" && !supported.contains("iphonesimulator") {
        return "macOS"
      }
      if sdk == "iphoneos" || sdk == "iphonesimulator" {
        return "iOS Simulator"
      }

      if !supported.isEmpty {
        if supported.contains("watchsimulator") && !supported.contains("iphonesimulator") {
          return "watchOS Simulator"
        }
        if supported.contains("appletvsimulator") && !supported.contains("iphonesimulator") {
          return "tvOS Simulator"
        }
        if supported.contains("xrsimulator") && !supported.contains("iphonesimulator") {
          return "visionOS Simulator"
        }
        if supported.contains("iphonesimulator") || supported.contains("iphoneos") {
          return "iOS Simulator"
        }
        if supported.contains("macosx") {
          return "macOS"
        }
      }

      if settings["WATCHOS_DEPLOYMENT_TARGET"] != nil
        && settings["IPHONEOS_DEPLOYMENT_TARGET"] == nil
      {
        return "watchOS Simulator"
      }
      if settings["TVOS_DEPLOYMENT_TARGET"] != nil && settings["IPHONEOS_DEPLOYMENT_TARGET"] == nil
      {
        return "tvOS Simulator"
      }
      if settings["XROS_DEPLOYMENT_TARGET"] != nil && settings["IPHONEOS_DEPLOYMENT_TARGET"] == nil
      {
        return "visionOS Simulator"
      }
      return nil
    }
  }

  private static func parsePBXProj(_ content: String) -> ParsedPBXProj {
    var targets: [PBXTarget] = []
    var configListToConfigs: [String: [String]] = [:]
    var configSettings: [String: [String: String]] = [:]
    var projectConfigListID: String?

    var section: String?
    var currentObjectID: String?
    var currentObjectLines: [String] = []
    var braceDepth = 0

    func flushObject() {
      guard let id = currentObjectID, let sec = section else {
        currentObjectID = nil
        currentObjectLines = []
        return
      }
      let block = currentObjectLines.joined(separator: "\n")
      switch sec {
      case "PBXNativeTarget":
        let name = extractPBXValue(key: "name", in: block) ?? ""
        let productType = extractPBXValue(key: "productType", in: block) ?? ""
        let listID = extractPBXValue(key: "buildConfigurationList", in: block)
        if !name.isEmpty {
          targets.append(
            PBXTarget(id: id, name: name, productType: productType, buildConfigListID: listID))
        }
      case "PBXProject":
        if projectConfigListID == nil {
          projectConfigListID = extractPBXValue(key: "buildConfigurationList", in: block)
        }
      case "XCConfigurationList":
        let ids = extractPBXArray(key: "buildConfigurations", in: block)
        if !ids.isEmpty {
          configListToConfigs[id] = ids
        }
      case "XCBuildConfiguration":
        let keys = [
          "SDKROOT",
          "SUPPORTED_PLATFORMS",
          "WATCHOS_DEPLOYMENT_TARGET",
          "TVOS_DEPLOYMENT_TARGET",
          "XROS_DEPLOYMENT_TARGET",
          "IPHONEOS_DEPLOYMENT_TARGET",
        ]
        var settings: [String: String] = [:]
        for key in keys {
          if let val = extractPBXValue(key: key, in: block) {
            settings[key] = val
          }
        }
        if !settings.isEmpty {
          configSettings[id] = settings
        }
      default:
        break
      }
      currentObjectID = nil
      currentObjectLines = []
    }

    let interestedSections: Set<String> = [
      "PBXNativeTarget",
      "PBXProject",
      "XCConfigurationList",
      "XCBuildConfiguration",
    ]

    content.enumerateLines { rawLine, _ in
      let line = rawLine.trimmingCharacters(in: .whitespaces)
      if line.hasPrefix("/* Begin "), let endIdx = line.range(of: " section */") {
        let name = String(
          line[line.index(line.startIndex, offsetBy: "/* Begin ".count)..<endIdx.lowerBound])
        section = interestedSections.contains(name) ? name : nil
        currentObjectID = nil
        currentObjectLines = []
        braceDepth = 0
        return
      }
      if line.hasPrefix("/* End ") {
        if currentObjectID != nil { flushObject() }
        section = nil
        braceDepth = 0
        return
      }
      guard section != nil else { return }

      if currentObjectID == nil {
        if line.contains("= {"),
          let firstToken = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).first
        {
          let candidateID = String(firstToken)
          if !candidateID.isEmpty && !candidateID.hasPrefix("/*") {
            currentObjectID = candidateID
            currentObjectLines = [line]
            braceDepth = deltaBraces(line)
            if braceDepth <= 0 {
              flushObject()
            }
          }
        }
      } else {
        currentObjectLines.append(line)
        braceDepth += deltaBraces(line)
        if braceDepth <= 0 {
          flushObject()
          braceDepth = 0
        }
      }
    }

    return ParsedPBXProj(
      targets: targets,
      configListToConfigs: configListToConfigs,
      configSettings: configSettings,
      projectConfigListID: projectConfigListID
    )
  }

  private static func deltaBraces(_ line: String) -> Int {
    var delta = 0
    var inQuote = false
    var prev: Character = " "
    for ch in line {
      if ch == "\"" && prev != "\\" {
        inQuote.toggle()
      } else if !inQuote {
        if ch == "{" { delta += 1 } else if ch == "}" { delta -= 1 }
      }
      prev = ch
    }
    return delta
  }

  private static func extractPBXValue(key: String, in block: String) -> String? {
    let escapedKey = NSRegularExpression.escapedPattern(for: key)
    let pattern = "\\b\(escapedKey)\\s*=\\s*(?:\"([^\"]*)\"|([^;\\s]+))"
    guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
    let range = NSRange(block.startIndex..., in: block)
    guard let match = regex.firstMatch(in: block, range: range) else { return nil }
    if let quoted = Range(match.range(at: 1), in: block) {
      return String(block[quoted])
    }
    if let bare = Range(match.range(at: 2), in: block) {
      return String(block[bare])
    }
    return nil
  }

  private static func extractPBXArray(key: String, in block: String) -> [String] {
    let escapedKey = NSRegularExpression.escapedPattern(for: key)
    let pattern = "\\b\(escapedKey)\\s*=\\s*\\(([^)]*)\\)"
    guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
    let range = NSRange(block.startIndex..., in: block)
    guard let match = regex.firstMatch(in: block, range: range),
      let innerRange = Range(match.range(at: 1), in: block)
    else { return [] }
    let inner = String(block[innerRange])
    var ids: [String] = []
    for rawLine in inner.split(separator: ",") {
      let cleaned = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !cleaned.isEmpty else { continue }
      if let first = cleaned.split(whereSeparator: { $0 == " " || $0 == "\t" }).first {
        let id = String(first)
        if !id.hasPrefix("/*") {
          ids.append(id)
        }
      }
    }
    return ids
  }
}
