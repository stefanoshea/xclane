import Darwin
import Foundation

/// APFS clone-aware and hardlink-aware disk space accounting built on `fts_open(3)` and
/// `getattrlist(2)` (`ATTR_CMN_FILEID`, `ATTR_FILE_ALLOCSIZE`, `ATTR_CMNEXT_PRIVATESIZE`,
/// `ATTR_CMNEXT_CLONEID`, `ATTR_CMNEXT_CLONE_REFCNT`).
///
/// Counting cloned APFS files naively via `FileManager` resource values multiplies shared blocks
/// across lane `src` mirrors, `SourcePackages`, cloned products, and managed simulator clones.
/// `APFSStorageAccounting` counts shared blocks at most once when all clone holders reside within
/// the measured set, and attributes only `privateSize` when external clone holders exist outside it.
public enum APFSStorageAccounting {
  public struct BucketInput: Sendable, Equatable {
    public let key: String
    public let path: String
    public let excludingSubpaths: Set<String>

    public init(key: String, path: String, excludingSubpaths: Set<String> = []) {
      self.key = key
      self.path = path
      self.excludingSubpaths = excludingSubpaths
    }
  }

  public struct StorageMeasurement: Sendable, Equatable {
    public let uniqueByBucket: [String: Int64]
    public let apparentByBucket: [String: Int64]
    public let totalUniqueBytes: Int64
    public let totalApparentBytes: Int64
    public let sharedCloneSavingsBytes: Int64

    public init(
      uniqueByBucket: [String: Int64],
      apparentByBucket: [String: Int64],
      totalUniqueBytes: Int64,
      totalApparentBytes: Int64,
      sharedCloneSavingsBytes: Int64
    ) {
      self.uniqueByBucket = uniqueByBucket
      self.apparentByBucket = apparentByBucket
      self.totalUniqueBytes = totalUniqueBytes
      self.totalApparentBytes = totalApparentBytes
      self.sharedCloneSavingsBytes = sharedCloneSavingsBytes
    }
  }

  private struct FileIdentity: Hashable {
    let dev: Int32
    let fileID: UInt64
  }

  private struct CloneGroupKey: Hashable {
    let dev: Int32
    let cloneID: UInt64
  }

  private struct FileExtentsRecord {
    let bucketKey: String
    let dev: Int32
    let fileID: UInt64
    let allocSize: Int64
    let privateSize: Int64
    let cloneID: UInt64
    let cloneRefCnt: UInt32
  }

  /// Queries APFS allocation, private-size, and clone metadata for a single path (non-following symlinks).
  static func statFileExtents(
    at path: String,
    fallbackStat st: stat
  ) -> (fileID: UInt64, allocSize: Int64, privateSize: Int64, cloneID: UInt64, cloneRefCnt: UInt32)
  {
    var al = attrlist()
    al.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
    al.commonattr = attrgroup_t(ATTR_CMN_FILEID)
    al.fileattr = attrgroup_t(ATTR_FILE_ALLOCSIZE)
    al.forkattr = attrgroup_t(
      ATTR_CMNEXT_PRIVATESIZE | ATTR_CMNEXT_CLONEID | ATTR_CMNEXT_CLONE_REFCNT)

    var buf = [UInt8](repeating: 0, count: 64)
    let rc = path.withCString { cstr in
      getattrlist(cstr, &al, &buf, buf.count, UInt32(FSOPT_NOFOLLOW | FSOPT_ATTR_CMN_EXTENDED))
    }
    if rc == 0 {
      let parsed: (UInt64, Int64, Int64, UInt64, UInt32)? = buf.withUnsafeBytes { raw in
        let len = raw.loadUnaligned(fromByteOffset: 0, as: UInt32.self)
        guard len >= 40 else { return nil }
        // Offsets after 4-byte length header are only 4-byte aligned; loadUnaligned is required.
        let fileID = raw.loadUnaligned(fromByteOffset: 4, as: UInt64.self)
        let allocSize = max(0, raw.loadUnaligned(fromByteOffset: 12, as: Int64.self))
        let privateSize = max(
          0, min(allocSize, raw.loadUnaligned(fromByteOffset: 20, as: Int64.self)))
        let cloneID = raw.loadUnaligned(fromByteOffset: 28, as: UInt64.self)
        let cloneRefCnt = raw.loadUnaligned(fromByteOffset: 36, as: UInt32.self)
        return (fileID, allocSize, privateSize, cloneID, cloneRefCnt)
      }
      if let parsed {
        return parsed
      }
    }

    let allocFallback = max(0, Int64(st.st_blocks) * 512)
    let ino = UInt64(st.st_ino)
    return (ino, allocFallback, allocFallback, ino, 1)
  }

  /// Walks all buckets (in parallel when multiple buckets are passed) and computes both
  /// APFS clone-deduplicated unique/reclaimable sizes and apparent (hardlink-deduplicated) allocated sizes.
  public static func measure(buckets: [BucketInput]) -> StorageMeasurement {
    var uniqueByBucket: [String: Int64] = Dictionary(
      uniqueKeysWithValues: buckets.map { ($0.key, 0) })
    var apparentByBucket: [String: Int64] = uniqueByBucket

    var seenFileIDs = Set<FileIdentity>()
    var records: [FileExtentsRecord] = []

    if buckets.count <= 1 {
      for bucket in buckets {
        walkBucket(bucket, seenFileIDs: &seenFileIDs, into: &records)
      }
    } else {
      let collected = ParallelBucketCollector()
      DispatchQueue.concurrentPerform(iterations: buckets.count) { index in
        var localSeen = Set<FileIdentity>()
        var localRecords: [FileExtentsRecord] = []
        walkBucket(buckets[index], seenFileIDs: &localSeen, into: &localRecords)
        collected.store(localRecords, at: index)
      }
      // Merge strictly in input bucket order to guarantee identical cross-bucket hardlink dedup.
      for index in 0..<buckets.count {
        guard let bucketRecords = collected.get(at: index) else { continue }
        for rec in bucketRecords {
          let identity = FileIdentity(dev: rec.dev, fileID: rec.fileID)
          if seenFileIDs.insert(identity).inserted {
            records.append(rec)
          }
        }
      }
    }

    for rec in records {
      apparentByBucket[rec.bucketKey, default: 0] += rec.allocSize
      uniqueByBucket[rec.bucketKey, default: 0] += min(rec.allocSize, rec.privateSize)
    }

    var cloneGroups: [CloneGroupKey: [FileExtentsRecord]] = [:]
    cloneGroups.reserveCapacity(records.count / 2)
    for rec in records where rec.allocSize > rec.privateSize {
      let groupKey = CloneGroupKey(dev: rec.dev, cloneID: rec.cloneID)
      cloneGroups[groupKey, default: []].append(rec)
    }

    for (_, group) in cloneGroups {
      guard let first = group.first else { continue }
      let maxRefCnt = group.reduce(UInt32(0)) { max($0, $1.cloneRefCnt) }
      // Only count shared extents once when every live clone holder is inside our walked set.
      if maxRefCnt > 1 && group.count >= Int(maxRefCnt) {
        let sharedBytes = group.reduce(Int64(0)) { max($0, max(0, $1.allocSize - $1.privateSize)) }
        uniqueByBucket[first.bucketKey, default: 0] += sharedBytes
      }
    }

    let totalUnique = uniqueByBucket.values.reduce(0, +)
    let totalApparent = apparentByBucket.values.reduce(0, +)
    return StorageMeasurement(
      uniqueByBucket: uniqueByBucket,
      apparentByBucket: apparentByBucket,
      totalUniqueBytes: totalUnique,
      totalApparentBytes: totalApparent,
      sharedCloneSavingsBytes: max(0, totalApparent - totalUnique)
    )
  }

  /// Measures a single directory (clone-deduplicated internally and hardlink-deduplicated).
  /// Returns `nil` when the path does not exist.
  public static func measureDirectory(at path: String) -> (
    uniqueBytes: Int64, apparentBytes: Int64
  )? {
    guard FileManager.default.fileExists(atPath: path) else {
      return nil
    }
    let m = measure(buckets: [BucketInput(key: "root", path: path)])
    return (m.totalUniqueBytes, m.totalApparentBytes)
  }

  /// Returns available and total volume capacity (bytes) for the filesystem backing `path`
  /// (walking up to the nearest existing ancestor if `path` has not been created yet).
  public static func volumeSpace(at path: String) -> (availableBytes: Int64, totalBytes: Int64)? {
    let fm = FileManager.default
    var candidate = URL(fileURLWithPath: path).standardizedFileURL.path
    while !fm.fileExists(atPath: candidate) {
      let parent = URL(fileURLWithPath: candidate).deletingLastPathComponent().path
      if parent == candidate || parent.isEmpty {
        break
      }
      candidate = parent
    }
    guard fm.fileExists(atPath: candidate) else {
      return nil
    }
    var st = statvfs()
    let rc = candidate.withCString { statvfs($0, &st) }
    guard rc == 0 else {
      return nil
    }
    let blockSize = Int64(st.f_frsize)
    let available = Int64(st.f_bavail).multipliedReportingOverflow(by: blockSize)
    let total = Int64(st.f_blocks).multipliedReportingOverflow(by: blockSize)
    guard !available.overflow, !total.overflow else {
      return nil
    }
    return (max(0, available.partialValue), max(0, total.partialValue))
  }

  private static func walkBucket(
    _ bucket: BucketInput,
    seenFileIDs: inout Set<FileIdentity>,
    into records: inout [FileExtentsRecord]
  ) {
    let fm = FileManager.default
    var isDir: ObjCBool = false
    guard fm.fileExists(atPath: bucket.path, isDirectory: &isDir) else {
      return
    }

    let normalizedExclusions = Set(
      bucket.excludingSubpaths.map {
        standardizePathString($0)
      })

    let rootCString = strdup(bucket.path)
    guard let rootCString else { return }
    defer { free(rootCString) }

    var argv: [UnsafeMutablePointer<CChar>?] = [rootCString, nil]
    guard
      let fts = argv.withUnsafeMutableBufferPointer({ buf in
        fts_open(buf.baseAddress, FTS_PHYSICAL | FTS_NOCHDIR, nil)
      })
    else {
      return
    }
    defer { fts_close(fts) }

    while let entry = fts_read(fts) {
      let info = Int32(entry.pointee.fts_info)
      let entryPath = String(cString: entry.pointee.fts_path)

      if info == FTS_D || info == FTS_DP {
        if !normalizedExclusions.isEmpty {
          let standardized = standardizePathString(entryPath)
          if normalizedExclusions.contains(standardized) {
            if info == FTS_D {
              fts_set(fts, entry, FTS_SKIP)
            }
            continue
          }
        }
        continue
      }

      if info != FTS_F && info != FTS_NSOK {
        continue
      }

      if !normalizedExclusions.isEmpty {
        let standardized = standardizePathString(entryPath)
        if normalizedExclusions.contains(standardized) {
          continue
        }
      }

      guard let statPtr = entry.pointee.fts_statp else { continue }
      let st = statPtr.pointee
      let mode = st.st_mode & S_IFMT
      guard mode == S_IFREG else { continue }

      let extents = statFileExtents(at: entryPath, fallbackStat: st)
      let identity = FileIdentity(dev: st.st_dev, fileID: extents.fileID)
      guard seenFileIDs.insert(identity).inserted else {
        continue
      }

      records.append(
        FileExtentsRecord(
          bucketKey: bucket.key,
          dev: st.st_dev,
          fileID: extents.fileID,
          allocSize: extents.allocSize,
          privateSize: extents.privateSize,
          cloneID: extents.cloneID,
          cloneRefCnt: extents.cloneRefCnt
        )
      )
    }
  }

  private static func standardizePathString(_ path: String) -> String {
    if path.count > 1, path.hasSuffix("/") {
      var trimmed = path
      while trimmed.count > 1, trimmed.hasSuffix("/") {
        trimmed.removeLast()
      }
      return trimmed
    }
    return path
  }

  private final class ParallelBucketCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var byIndex: [Int: [FileExtentsRecord]] = [:]

    func store(_ records: [FileExtentsRecord], at index: Int) {
      lock.lock()
      byIndex[index] = records
      lock.unlock()
    }

    func get(at index: Int) -> [FileExtentsRecord]? {
      lock.lock()
      defer { lock.unlock() }
      return byIndex[index]
    }
  }
}
