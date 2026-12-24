import Darwin
import Foundation

public struct ProductHandoutOptions: Sendable, Equatable {
  public let activeSubdir: String?
  public let bundlesOnly: Bool
  public let filterPatterns: [String]
  public let skipDSYMs: Bool
  public let modifiedAfter: Date?

  public init(
    activeSubdir: String? = nil,
    bundlesOnly: Bool = false,
    filterPatterns: [String] = [],
    skipDSYMs: Bool = false,
    modifiedAfter: Date? = nil
  ) {
    self.activeSubdir = activeSubdir
    self.bundlesOnly = bundlesOnly
    self.filterPatterns = filterPatterns
    self.skipDSYMs = skipDSYMs
    self.modifiedAfter = modifiedAfter
  }
}

public enum ProductHandout {
  private static let bundleExtensions: Set<String> = [
    "app",
    "appex",
    "framework",
    "xctest",
  ]

  private static let atomicBundleExtensions: Set<String> = [
    "app",
    "appex",
    "framework",
    "xctest",
    "dSYM",
    "xcframework",
    "bundle",
  ]

  private static let knownPlatformSuffixes: [String] = [
    "iphonesimulator",
    "iphoneos",
    "watchsimulator",
    "watchos",
    "appletvsimulator",
    "appletvos",
    "xrsimulator",
    "xros",
  ]

  public static func activeProductsSubdirName(for flavor: BuildFlavor) -> String? {
    guard let family = BuildFlavor.normalizedSDKFamily(flavor.destinationFamily) else {
      return nil
    }
    let config = flavor.effectiveConfiguration
    if family == "macosx" {
      return config
    }
    return "\(config)-\(family)"
  }

  private static let machOMagics: Set<UInt32> = [
    0xFEED_FACE,  // MH_MAGIC
    0xCEFA_EDFE,  // MH_CIGAM
    0xFEED_FACF,  // MH_MAGIC_64
    0xCFFA_EDFE,  // MH_CIGAM_64
    0xCAFE_BABE,  // FAT_MAGIC
    0xBEBA_FECA,  // FAT_CIGAM
    0xCAFE_BABF,  // FAT_MAGIC_64
    0xBFBA_FECA,  // FAT_CIGAM_64
  ]

  public static func checkProductsDestination(_ path: String) throws(XCLaneError) {
    let fm = FileManager.default
    var isDir: ObjCBool = false
    guard fm.fileExists(atPath: path, isDirectory: &isDir) else {
      return
    }

    guard isDir.boolValue else {
      throw XCLaneError(
        .usageError,
        "Products destination exists and is not a directory: \(path)",
        details: ["path": path]
      )
    }

    let contents: [String]
    do {
      contents = try fm.contentsOfDirectory(atPath: path)
    } catch {
      throw XCLaneError(
        .stateInvalid,
        "Could not inspect products destination \(path): \(error.localizedDescription)",
        details: ["path": path]
      )
    }

    if contents.isEmpty || contents.contains(WorktreeMirror.productsMarker) {
      return
    }

    throw XCLaneError(
      .confirmationRequired,
      "Refusing to write products into non-empty directory without \(WorktreeMirror.productsMarker): \(path)",
      hint: "Choose an empty/new directory or one previously created by xclane.",
      details: ["path": path]
    )
  }

  @discardableResult
  public static func cloneProducts(
    derivedData: String,
    destination: String,
    skipDSYMs: Bool = false,
    options: ProductHandoutOptions? = nil
  ) throws(XCLaneError) -> [String] {
    try checkProductsDestination(destination)

    let fm = FileManager.default
    do {
      try fm.createDirectory(atPath: destination, withIntermediateDirectories: true)
    } catch {
      throw XCLaneError(
        .internalError,
        "Failed to create products destination \(destination): \(error.localizedDescription)",
        details: ["path": destination]
      )
    }

    let markerPath = URL(fileURLWithPath: destination)
      .appendingPathComponent(WorktreeMirror.productsMarker)
      .path
    if !fm.fileExists(atPath: markerPath) {
      let markerData = Data("xclane-products\n".utf8)
      try? markerData.write(to: URL(fileURLWithPath: markerPath), options: .atomic)
    }

    let sourceProducts = URL(fileURLWithPath: derivedData)
      .appendingPathComponent("Build")
      .appendingPathComponent("Products")
      .path
    guard fm.fileExists(atPath: sourceProducts) else {
      return []
    }

    let effectiveSkipDSYMs = options?.skipDSYMs ?? skipDSYMs
    let bundlesOnly = options?.bundlesOnly ?? false
    let filterPatterns = options?.filterPatterns ?? []

    if let activeSubdir = options?.activeSubdir, !activeSubdir.isEmpty,
      let topEntries = try? fm.contentsOfDirectory(atPath: sourceProducts).sorted()
    {
      if let matchedDir = topEntries.first(where: { entry in
        guard entry.caseInsensitiveCompare(activeSubdir) == .orderedSame else { return false }
        var isDir: ObjCBool = false
        let path = URL(fileURLWithPath: sourceProducts).appendingPathComponent(entry).path
        return fm.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
      }) {
        var written: [String] = []
        let srcSubdir = URL(fileURLWithPath: sourceProducts).appendingPathComponent(matchedDir).path
        let dstSubdir = URL(fileURLWithPath: destination).appendingPathComponent(matchedDir).path
        try mergeTopLevelFiltered(
          from: srcSubdir,
          to: dstSubdir,
          skipDSYMs: effectiveSkipDSYMs,
          bundlesOnly: bundlesOnly,
          filterPatterns: filterPatterns,
          written: &written
        )

        // Include fresh top-level .xctestrun files if not excluded by filterPatterns.
        let cutoff = options?.modifiedAfter?.addingTimeInterval(-2.0)
        for entry in topEntries where entry.hasSuffix(".xctestrun") {
          if !filterPatterns.isEmpty && !matchesAnyPattern(entry, patterns: filterPatterns) {
            continue
          }
          let srcFile = URL(fileURLWithPath: sourceProducts).appendingPathComponent(entry).path
          if let cutoff,
            let mtime = (try? fm.attributesOfItem(atPath: srcFile)[.modificationDate] as? Date),
            mtime < cutoff
          {
            continue
          }
          let dstFile = URL(fileURLWithPath: destination).appendingPathComponent(entry).path
          if fm.fileExists(atPath: dstFile) || isSymbolicLink(atPath: dstFile) {
            try? fm.removeItem(atPath: dstFile)
          }
          try cloneItem(from: srcFile, to: dstFile)
          written.append(dstFile)
        }
        return written
      }

      // Active subdir does not exist directly (e.g., stub or single-folder layout):
      // exclude any other `<Config>-<platform>` subdirectories that don't match activeSubdir.
      let excludedSubdirs = Set(
        topEntries.filter { entry in
          guard entry.caseInsensitiveCompare(activeSubdir) != .orderedSame else { return false }
          let lower = entry.lowercased()
          return knownPlatformSuffixes.contains(where: { lower.hasSuffix("-\($0)") })
        })
      var written: [String] = []
      try mergeTopLevelFiltered(
        from: sourceProducts,
        to: destination,
        skipPaths: excludedSubdirs,
        skipDSYMs: effectiveSkipDSYMs,
        bundlesOnly: bundlesOnly,
        filterPatterns: filterPatterns,
        written: &written
      )
      return written
    }

    if bundlesOnly || !filterPatterns.isEmpty {
      var written: [String] = []
      try mergeTopLevelFiltered(
        from: sourceProducts,
        to: destination,
        skipDSYMs: effectiveSkipDSYMs,
        bundlesOnly: bundlesOnly,
        filterPatterns: filterPatterns,
        written: &written
      )
      return written
    }

    return try mergeProducts(from: sourceProducts, to: destination, skipDSYMs: effectiveSkipDSYMs)
  }

  private static func matchesAnyPattern(_ name: String, patterns: [String]) -> Bool {
    for pattern in patterns {
      if pattern.withCString({ patPtr in
        name.withCString { namePtr in
          fnmatch(patPtr, namePtr, 0) == 0
        }
      }) {
        return true
      }
    }
    return false
  }

  private static func isBundleEntry(_ name: String, isDir: Bool, skipDSYMs: Bool) -> Bool {
    let ext = URL(fileURLWithPath: name).pathExtension
    if !isDir {
      return ext == "xctestrun"
    }
    if ext == "dSYM" {
      return !skipDSYMs
    }
    return atomicBundleExtensions.contains(ext)
  }

  private static func mergeTopLevelFiltered(
    from srcDir: String,
    to dstDir: String,
    skipPaths: Set<String> = [],
    skipDSYMs: Bool,
    bundlesOnly: Bool,
    filterPatterns: [String],
    written: inout [String]
  ) throws(XCLaneError) {
    let fm = FileManager.default
    let items: [String]
    do {
      items = try fm.contentsOfDirectory(atPath: srcDir).sorted()
    } catch {
      throw XCLaneError(
        .internalError,
        "Failed to list \(srcDir): \(error.localizedDescription)",
        details: ["path": srcDir]
      )
    }

    let hasAnyEligible = items.contains { name in
      if name == WorktreeMirror.productsMarker || skipPaths.contains(name) { return false }
      if skipDSYMs && name.hasSuffix(".dSYM") { return false }
      let srcPath = URL(fileURLWithPath: srcDir).appendingPathComponent(name).path
      var isDir: ObjCBool = false
      guard fm.fileExists(atPath: srcPath, isDirectory: &isDir) else { return false }
      if bundlesOnly && !isBundleEntry(name, isDir: isDir.boolValue, skipDSYMs: skipDSYMs) {
        return false
      }
      if !filterPatterns.isEmpty && !matchesAnyPattern(name, patterns: filterPatterns) {
        return false
      }
      return true
    }
    guard hasAnyEligible else { return }

    do {
      try fm.createDirectory(atPath: dstDir, withIntermediateDirectories: true)
    } catch {
      throw XCLaneError(
        .internalError,
        "Failed to create directory \(dstDir): \(error.localizedDescription)",
        details: ["path": dstDir]
      )
    }

    for name in items {
      if name == WorktreeMirror.productsMarker || skipPaths.contains(name) { continue }
      if skipDSYMs && name.hasSuffix(".dSYM") { continue }

      let srcPath = URL(fileURLWithPath: srcDir).appendingPathComponent(name).path
      let dstPath = URL(fileURLWithPath: dstDir).appendingPathComponent(name).path
      var isDir: ObjCBool = false
      guard fm.fileExists(atPath: srcPath, isDirectory: &isDir) else { continue }

      if bundlesOnly && !isBundleEntry(name, isDir: isDir.boolValue, skipDSYMs: skipDSYMs) {
        continue
      }
      if !filterPatterns.isEmpty && !matchesAnyPattern(name, patterns: filterPatterns) {
        continue
      }

      let isSymlink = isSymbolicLink(atPath: srcPath)
      let ext = URL(fileURLWithPath: name).pathExtension
      let isAtomicBundle = isDir.boolValue && atomicBundleExtensions.contains(ext)

      if isSymlink || !isDir.boolValue || isAtomicBundle {
        if fm.fileExists(atPath: dstPath) || isSymbolicLink(atPath: dstPath) {
          try? fm.removeItem(atPath: dstPath)
        }
        try cloneItem(from: srcPath, to: dstPath)
        written.append(dstPath)
      } else {
        try mergeRecursive(
          from: srcPath,
          to: dstPath,
          relativePrefix: name,
          skipPaths: skipPaths,
          skipDSYMs: skipDSYMs,
          written: &written
        )
      }
    }
  }

  @discardableResult
  public static func mergeProducts(
    from sourceDir: String,
    to destDir: String,
    skipPaths: Set<String> = [],
    skipDSYMs: Bool = false
  ) throws(XCLaneError) -> [String] {
    let fm = FileManager.default
    do {
      try fm.createDirectory(atPath: destDir, withIntermediateDirectories: true)
    } catch {
      throw XCLaneError(
        .internalError,
        "Failed to create directory \(destDir): \(error.localizedDescription)",
        details: ["path": destDir]
      )
    }

    var written: [String] = []
    try mergeRecursive(
      from: sourceDir,
      to: destDir,
      relativePrefix: "",
      skipPaths: skipPaths,
      skipDSYMs: skipDSYMs,
      written: &written
    )
    return written
  }

  @discardableResult
  public static func embedDebugSymbols(
    productsDir: String,
    slotSrc: String,
    worktree: String,
    dsymCacheDir: String
  ) -> Int {
    let fm = FileManager.default
    guard fm.fileExists(atPath: productsDir) else { return 0 }

    let normSlotSrc = normalizePath(slotSrc)
    let normWorktree = normalizePath(worktree)
    let binaries = discoverMachOBinaries(in: productsDir, outermostBundle: nil)
    guard !binaries.isEmpty else { return 0 }

    var embeddedCount = 0
    var seenBinaries = Set<String>()

    for entry in binaries {
      guard seenBinaries.insert(entry.binaryPath).inserted else { continue }

      let uuids = extractUUIDs(binaryPath: entry.binaryPath)
      guard let primaryUUID = uuids.first else { continue }

      let siblingDir: String
      if let outerBundle = entry.outermostBundle {
        siblingDir = URL(fileURLWithPath: outerBundle).deletingLastPathComponent().path
      } else {
        siblingDir = URL(fileURLWithPath: entry.binaryPath).deletingLastPathComponent().path
      }

      let binaryName = URL(fileURLWithPath: entry.binaryPath).lastPathComponent
      let targetDsym = URL(fileURLWithPath: siblingDir)
        .appendingPathComponent("\(binaryName).dSYM")
        .path
      let cachedDsym = URL(fileURLWithPath: dsymCacheDir)
        .appendingPathComponent("\(primaryUUID).dSYM")
        .path

      if fm.fileExists(atPath: cachedDsym) {
        try? fm.removeItem(atPath: targetDsym)
        if (try? cloneItem(from: cachedDsym, to: targetDsym)) != nil {
          // Refresh cached dSYM mtime on hit so dsymCacheLimitMB evicts strictly by LRU.
          try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: cachedDsym)
        }
      } else {
        try? fm.removeItem(atPath: targetDsym)
        if let result = try? ProcessRunner.runSync(
          executable: "/usr/bin/xcrun",
          arguments: ["dsymutil", entry.binaryPath, "-o", targetDsym]
        ), result.exitCode == 0, fm.fileExists(atPath: targetDsym) {
          try? fm.createDirectory(atPath: dsymCacheDir, withIntermediateDirectories: true)
          if !fm.fileExists(atPath: cachedDsym) {
            let tmpCache = URL(fileURLWithPath: dsymCacheDir)
              .appendingPathComponent(
                ".\(primaryUUID).dSYM.tmp.\(getpid()).\(UUID().uuidString.prefix(8))"
              )
              .path
            if (try? cloneItem(from: targetDsym, to: tmpCache)) != nil {
              if Darwin.rename(tmpCache, cachedDsym) != 0 {
                try? fm.removeItem(atPath: tmpCache)
              }
            }
          }
        }
      }

      let dsymResourcesDir = URL(fileURLWithPath: targetDsym)
        .appendingPathComponent("Contents/Resources")
        .path
      let plistDir: String
      if fm.fileExists(atPath: targetDsym) {
        try? fm.createDirectory(atPath: dsymResourcesDir, withIntermediateDirectories: true)
        plistDir = dsymResourcesDir
      } else {
        plistDir = siblingDir
      }

      var wroteAnyPlist = false
      for uuid in uuids {
        let plistPath = URL(fileURLWithPath: plistDir)
          .appendingPathComponent("\(uuid).plist")
          .path
        if writeRemappingPlist(
          to: plistPath,
          slotSrc: normSlotSrc,
          worktree: normWorktree
        ) {
          wroteAnyPlist = true
        }
      }

      if wroteAnyPlist {
        embeddedCount += 1
      }
    }

    return embeddedCount
  }

  // MARK: - Internal Helpers

  private struct DiscoveredBinary {
    let binaryPath: String
    let outermostBundle: String?
  }

  private static func mergeRecursive(
    from srcDir: String,
    to dstDir: String,
    relativePrefix: String,
    skipPaths: Set<String>,
    skipDSYMs: Bool,
    written: inout [String]
  ) throws(XCLaneError) {
    let fm = FileManager.default
    let items: [String]
    do {
      items = try fm.contentsOfDirectory(atPath: srcDir).sorted()
    } catch {
      throw XCLaneError(
        .internalError,
        "Failed to list \(srcDir): \(error.localizedDescription)",
        details: ["path": srcDir]
      )
    }

    for name in items {
      if name == WorktreeMirror.productsMarker { continue }
      if skipDSYMs && name.hasSuffix(".dSYM") { continue }
      let relPath = relativePrefix.isEmpty ? name : "\(relativePrefix)/\(name)"
      if skipPaths.contains(name) || skipPaths.contains(relPath) {
        continue
      }

      let srcPath = URL(fileURLWithPath: srcDir).appendingPathComponent(name).path
      let dstPath = URL(fileURLWithPath: dstDir).appendingPathComponent(name).path
      let ext = URL(fileURLWithPath: name).pathExtension

      var isDir: ObjCBool = false
      let exists = fm.fileExists(atPath: srcPath, isDirectory: &isDir)
      guard exists else { continue }

      let isSymlink = isSymbolicLink(atPath: srcPath)
      let isAtomicBundle = isDir.boolValue && atomicBundleExtensions.contains(ext)

      if isSymlink || !isDir.boolValue || isAtomicBundle {
        if fm.fileExists(atPath: dstPath) || isSymbolicLink(atPath: dstPath) {
          try? fm.removeItem(atPath: dstPath)
        }
        try cloneItem(from: srcPath, to: dstPath)
        written.append(dstPath)
      } else {
        if !fm.fileExists(atPath: dstPath) {
          if !skipDSYMs && Darwin.clonefile(srcPath, dstPath, 0) == 0 {
            written.append(dstPath)
            continue
          }
          do {
            try fm.createDirectory(atPath: dstPath, withIntermediateDirectories: true)
          } catch {
            throw XCLaneError(
              .internalError,
              "Failed to create directory \(dstPath): \(error.localizedDescription)",
              details: ["path": dstPath]
            )
          }
        }
        try mergeRecursive(
          from: srcPath,
          to: dstPath,
          relativePrefix: relPath,
          skipPaths: skipPaths,
          skipDSYMs: skipDSYMs,
          written: &written
        )
      }
    }
  }

  public static func cloneItem(from src: String, to dst: String) throws(XCLaneError) {
    if Darwin.clonefile(src, dst, 0) == 0 {
      return
    }
    let err = errno
    if err == EXDEV || err == ENOTSUP || err == EOPNOTSUPP {
      do {
        try FileManager.default.copyItem(atPath: src, toPath: dst)
        return
      } catch {
        throw XCLaneError(
          .internalError,
          "Failed to copy \(src) to \(dst): \(error.localizedDescription)",
          details: ["from": src, "to": dst]
        )
      }
    }
    // Fallback to copyItem for other non-fatal clonefile errors (e.g. symlink edge cases)
    do {
      try FileManager.default.copyItem(atPath: src, toPath: dst)
    } catch {
      throw XCLaneError(
        .internalError,
        "Failed to clone \(src) to \(dst) (errno=\(err)): \(error.localizedDescription)",
        details: ["from": src, "to": dst]
      )
    }
  }

  private static func discoverMachOBinaries(
    in dir: String,
    outermostBundle: String?
  ) -> [DiscoveredBinary] {
    let fm = FileManager.default
    guard let entries = try? fm.contentsOfDirectory(atPath: dir).sorted() else {
      return []
    }

    var results: [DiscoveredBinary] = []
    for name in entries {
      if name == WorktreeMirror.productsMarker { continue }
      let fullPath = URL(fileURLWithPath: dir).appendingPathComponent(name).path
      if isSymbolicLink(atPath: fullPath) { continue }

      let ext = URL(fileURLWithPath: name).pathExtension
      if ext == "dSYM" { continue }

      var isDir: ObjCBool = false
      guard fm.fileExists(atPath: fullPath, isDirectory: &isDir) else { continue }

      if isDir.boolValue {
        if bundleExtensions.contains(ext) {
          let bundleRoot = outermostBundle ?? fullPath
          results.append(contentsOf: scanBundle(at: fullPath, outermostBundle: bundleRoot))
        } else {
          results.append(
            contentsOf: discoverMachOBinaries(in: fullPath, outermostBundle: outermostBundle))
        }
      } else if isMachOBinary(atPath: fullPath) {
        results.append(DiscoveredBinary(binaryPath: fullPath, outermostBundle: outermostBundle))
      }
    }

    return results
  }

  private static func scanBundle(
    at bundlePath: String,
    outermostBundle: String
  ) -> [DiscoveredBinary] {
    let fm = FileManager.default
    let bundleURL = URL(fileURLWithPath: bundlePath)
    let baseName = bundleURL.deletingPathExtension().lastPathComponent
    var found: [DiscoveredBinary] = []

    // 1. Direct binary (iOS .app, .appex, .framework, .xctest) and *.debug.dylib
    if let topEntries = try? fm.contentsOfDirectory(atPath: bundlePath).sorted() {
      for entry in topEntries {
        let entryPath = bundleURL.appendingPathComponent(entry).path
        if isSymbolicLink(atPath: entryPath) { continue }
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: entryPath, isDirectory: &isDir) else { continue }

        if !isDir.boolValue {
          if entry == baseName || entry.hasSuffix(".debug.dylib") || entry.hasSuffix(".dylib"),
            isMachOBinary(atPath: entryPath)
          {
            found.append(DiscoveredBinary(binaryPath: entryPath, outermostBundle: outermostBundle))
          }
        }
      }
    }

    // 2. macOS Contents/MacOS/*
    let macosDir = bundleURL.appendingPathComponent("Contents/MacOS").path
    if let macosEntries = try? fm.contentsOfDirectory(atPath: macosDir).sorted() {
      for entry in macosEntries {
        let entryPath = URL(fileURLWithPath: macosDir).appendingPathComponent(entry).path
        if !isSymbolicLink(atPath: entryPath), isMachOBinary(atPath: entryPath) {
          found.append(DiscoveredBinary(binaryPath: entryPath, outermostBundle: outermostBundle))
        }
      }
    }

    // 3. macOS versioned framework Versions/A/*
    let versionADir = bundleURL.appendingPathComponent("Versions/A").path
    if let vEntries = try? fm.contentsOfDirectory(atPath: versionADir).sorted() {
      for entry in vEntries {
        let entryPath = URL(fileURLWithPath: versionADir).appendingPathComponent(entry).path
        if !isSymbolicLink(atPath: entryPath), isMachOBinary(atPath: entryPath) {
          found.append(DiscoveredBinary(binaryPath: entryPath, outermostBundle: outermostBundle))
        }
      }
    }

    // 4. Nested bundles (Frameworks, PlugIns, Extensions, Watch, Contents/Frameworks, Contents/PlugIns)
    let nestedDirs = [
      "Frameworks",
      "PlugIns",
      "Extensions",
      "Watch",
      "Contents/Frameworks",
      "Contents/PlugIns",
    ]
    for subdir in nestedDirs {
      let nestedPath = bundleURL.appendingPathComponent(subdir).path
      var isDir: ObjCBool = false
      if fm.fileExists(atPath: nestedPath, isDirectory: &isDir), isDir.boolValue {
        found.append(
          contentsOf: discoverMachOBinaries(in: nestedPath, outermostBundle: outermostBundle))
      }
    }

    return found
  }

  public static func isMachOBinary(atPath path: String) -> Bool {
    if path.hasSuffix(".class") { return false }
    let fd = Darwin.open(path, O_RDONLY | O_CLOEXEC)
    guard fd >= 0 else { return false }
    defer { _ = Darwin.close(fd) }

    var magic: UInt32 = 0
    let n = Darwin.read(fd, &magic, MemoryLayout<UInt32>.size)
    guard n == MemoryLayout<UInt32>.size else { return false }
    return machOMagics.contains(magic) || machOMagics.contains(magic.byteSwapped)
  }

  private static func extractUUIDs(binaryPath: String) -> [String] {
    guard
      let output = try? ProcessRunner.runSync(
        executable: "/usr/bin/xcrun",
        arguments: ["dwarfdump", "--uuid", binaryPath]
      ), output.exitCode == 0
    else {
      return []
    }

    var uuids: [String] = []
    for rawLine in output.stdout.split(whereSeparator: \.isNewline) {
      let line = rawLine.trimmingCharacters(in: .whitespaces)
      guard line.hasPrefix("UUID:") else { continue }
      let rest = line.dropFirst("UUID:".count).trimmingCharacters(in: .whitespaces)
      if let firstToken = rest.split(separator: " ").first {
        let candidate = String(firstToken)
        if UUID(uuidString: candidate) != nil, !uuids.contains(candidate) {
          uuids.append(candidate)
        }
      }
    }
    return uuids
  }

  private static func writeRemappingPlist(
    to path: String,
    slotSrc: String,
    worktree: String
  ) -> Bool {
    var remapping: [String: String] = [slotSrc: worktree]
    if let alias = privateAlias(slotSrc) {
      remapping[alias] = worktree
    }

    let plistDict: [String: Any] = [
      "DBGVersion": "3",
      "DBGSourcePathRemapping": remapping,
    ]

    guard
      let data = try? PropertyListSerialization.data(
        fromPropertyList: plistDict,
        format: .xml,
        options: 0
      )
    else {
      return false
    }

    do {
      try data.write(to: URL(fileURLWithPath: path), options: .atomic)
      return true
    } catch {
      return false
    }
  }

  private static func isSymbolicLink(atPath path: String) -> Bool {
    var st = stat()
    guard lstat(path, &st) == 0 else { return false }
    return (st.st_mode & S_IFMT) == S_IFLNK
  }

  private static func normalizePath(_ path: String) -> String {
    let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
    if standardized.count > 1, standardized.hasSuffix("/") {
      return String(standardized.dropLast())
    }
    return standardized
  }

  private static func privateAlias(_ path: String) -> String? {
    if path.hasPrefix("/private/var/") || path == "/private/var"
      || path.hasPrefix("/private/tmp/") || path == "/private/tmp"
      || path.hasPrefix("/private/etc/") || path == "/private/etc"
    {
      return String(path.dropFirst("/private".count))
    }
    if path.hasPrefix("/var/") || path == "/var"
      || path.hasPrefix("/tmp/") || path == "/tmp"
      || path.hasPrefix("/etc/") || path == "/etc"
    {
      return "/private" + path
    }
    return nil
  }
}
