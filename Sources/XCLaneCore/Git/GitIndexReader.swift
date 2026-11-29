import Darwin
import Foundation

public struct GitIndexSnapshot: Sendable {
    public let trackedOIDs: [String: String]
    public let unstagedDirty: Set<String>
    public let srcStats: [String: FileStatRecord]
}

public enum GitIndexReader {
    private static let hexDigits = Array("0123456789abcdef".utf8)

    public static func read(worktree: String) -> GitIndexSnapshot? {
        guard let indexPath = resolveIndexPath(worktree: worktree) else {
            return nil
        }

        var idxStat = stat()
        guard Darwin.lstat(indexPath, &idxStat) == 0 else {
            return nil
        }
        let indexMtimeNs = Int64(idxStat.st_mtimespec.tv_sec) * 1_000_000_000
            + Int64(idxStat.st_mtimespec.tv_nsec)

        guard let data = try? Data(contentsOf: URL(fileURLWithPath: indexPath), options: .mappedIfSafe) else {
            return nil
        }

        return data.withUnsafeBytes { (rawBuf: UnsafeRawBufferPointer) -> GitIndexSnapshot? in
            let count = rawBuf.count
            // 12-byte header + 20-byte SHA-1 trailer
            guard count >= 32, let base = rawBuf.bindMemory(to: UInt8.self).baseAddress else {
                return nil
            }

            let bodyEnd = count - 20
            // Magic "DIRC"
            guard base[0] == 0x44, base[1] == 0x49, base[2] == 0x52, base[3] == 0x43 else {
                return nil
            }
            let version = readUInt32BE(base, offset: 4)
            guard version == 2 || version == 3 else {
                return nil
            }
            let entryCount = Int(readUInt32BE(base, offset: 8))
            guard entryCount >= 0 else {
                return nil
            }

            var trackedOIDs: [String: String] = [:]
            trackedOIDs.reserveCapacity(entryCount)
            var unstagedDirty: Set<String> = []
            var srcStats: [String: FileStatRecord] = [:]
            srcStats.reserveCapacity(entryCount)

            let worktreePrefix = worktree == "/" ? "/" : (worktree.hasSuffix("/") ? worktree : worktree + "/")
            var cursor = 12

            for _ in 0..<entryCount {
                let entryStart = cursor
                guard entryStart + 62 <= bodyEnd else {
                    return nil
                }

                let mtimeSec = readUInt32BE(base, offset: entryStart + 8)
                let mtimeNsec = readUInt32BE(base, offset: entryStart + 12)
                let ino = readUInt32BE(base, offset: entryStart + 20)
                let mode = readUInt32BE(base, offset: entryStart + 24)
                let fileSize = readUInt32BE(base, offset: entryStart + 36)
                let oidHex = formatOIDHex(base + (entryStart + 40))
                let flags = (UInt16(base[entryStart + 60]) << 8) | UInt16(base[entryStart + 61])

                let stage = (flags >> 12) & 0x3
                if stage != 0 {
                    return nil
                }
                // Bail out to git for submodules / gitlinks (mode 160000)
                if (mode & 0o170000) == 0o160000 {
                    return nil
                }

                var pathStart = entryStart + 62
                if version == 3 && (flags & 0x4000) != 0 {
                    guard pathStart + 2 <= bodyEnd else {
                        return nil
                    }
                    let extFlags = (UInt16(base[pathStart]) << 8) | UInt16(base[pathStart + 1])
                    // intent-to-add (0x4000) or skip-worktree (0x2000)
                    if (extFlags & 0x4000) != 0 || (extFlags & 0x2000) != 0 {
                        return nil
                    }
                    pathStart += 2
                }

                var nulIndex = pathStart
                while nulIndex < bodyEnd && base[nulIndex] != 0 {
                    nulIndex += 1
                }
                guard nulIndex < bodyEnd else {
                    return nil
                }
                let nameLen = nulIndex - pathStart
                guard nameLen > 0 else {
                    return nil
                }

                let nameBuffer = UnsafeBufferPointer(start: base.advanced(by: pathStart), count: nameLen)
                guard let relPath = String(bytes: nameBuffer, encoding: .utf8), !relPath.isEmpty else {
                    return nil
                }

                let rawLen = (nulIndex - entryStart) + 1
                let paddedLen = (rawLen + 7) & ~7
                cursor = entryStart + paddedLen
                guard cursor <= bodyEnd else {
                    return nil
                }

                trackedOIDs[relPath] = oidHex

                let fullPath = worktreePrefix + relPath
                var st = stat()
                guard Darwin.lstat(fullPath, &st) == 0 else {
                    unstagedDirty.insert(relPath)
                    continue
                }

                let fileMtimeNs = Int64(st.st_mtimespec.tv_sec) * 1_000_000_000
                    + Int64(st.st_mtimespec.tv_nsec)
                if (mode_t(st.st_mode) & S_IFMT) != S_IFDIR {
                    srcStats[relPath] = FileStatRecord(
                        size: Int64(st.st_size),
                        mtimeNs: fileMtimeNs,
                        mode: UInt16(st.st_mode)
                    )
                }

                let isSymlink = (mode & 0o170000) == 0o120000
                let expectedType: mode_t = isSymlink ? S_IFLNK : S_IFREG
                let execMatches = isSymlink || ((mode & 0o111 != 0) == ((st.st_mode & 0o111) != 0))
                let sizeSafe = st.st_size >= 0 && st.st_size < Int64(UInt32.max)

                let statMatches = sizeSafe
                    && (mode_t(st.st_mode) & S_IFMT) == expectedType
                    && execMatches
                    && UInt32(st.st_size) == fileSize
                    && UInt32(truncatingIfNeeded: st.st_ino) == ino
                    && UInt32(truncatingIfNeeded: st.st_mtimespec.tv_sec) == mtimeSec
                    && UInt32(truncatingIfNeeded: st.st_mtimespec.tv_nsec) == mtimeNsec

                let strictlyBeforeIndex = fileMtimeNs < indexMtimeNs
                if !(statMatches && strictlyBeforeIndex) {
                    unstagedDirty.insert(relPath)
                }
            }

            // Validate extensions and reject split-index ("link") or sparse-directory ("sdir")
            while cursor + 8 <= bodyEnd {
                let s0 = base[cursor]
                let s1 = base[cursor + 1]
                let s2 = base[cursor + 2]
                let s3 = base[cursor + 3]
                if (s0 == 0x6C && s1 == 0x69 && s2 == 0x6E && s3 == 0x6B)
                    || (s0 == 0x73 && s1 == 0x64 && s2 == 0x69 && s3 == 0x72)
                {
                    return nil
                }
                let extLen = Int(readUInt32BE(base, offset: cursor + 4))
                cursor += 8
                guard extLen >= 0, extLen <= bodyEnd - cursor else {
                    return nil
                }
                cursor += extLen
            }
            guard cursor == bodyEnd else {
                return nil
            }

            return GitIndexSnapshot(
                trackedOIDs: trackedOIDs,
                unstagedDirty: unstagedDirty,
                srcStats: srcStats
            )
        }
    }

    private static func resolveIndexPath(worktree: String) -> String? {
        let gitMarker = URL(fileURLWithPath: worktree).appendingPathComponent(".git").path
        var st = stat()
        guard Darwin.lstat(gitMarker, &st) == 0 else {
            return nil
        }
        let fmt = mode_t(st.st_mode) & S_IFMT
        let gitDir: String
        if fmt == S_IFDIR {
            gitDir = gitMarker
        } else if fmt == S_IFREG {
            guard let text = try? String(contentsOfFile: gitMarker, encoding: .utf8) else {
                return nil
            }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.hasPrefix("gitdir:") else {
                return nil
            }
            let rawDir = trimmed.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespaces)
            guard !rawDir.isEmpty else { return nil }
            if rawDir.hasPrefix("/") {
                gitDir = rawDir
            } else {
                gitDir = URL(fileURLWithPath: worktree).appendingPathComponent(rawDir).standardizedFileURL.path
            }
        } else {
            return nil
        }
        return URL(fileURLWithPath: gitDir).appendingPathComponent("index").path
    }

    @inline(__always)
    private static func readUInt32BE(_ base: UnsafePointer<UInt8>, offset: Int) -> UInt32 {
        (UInt32(base[offset]) << 24)
            | (UInt32(base[offset + 1]) << 16)
            | (UInt32(base[offset + 2]) << 8)
            | UInt32(base[offset + 3])
    }

    private static func formatOIDHex(_ oidPtr: UnsafePointer<UInt8>) -> String {
        var bytes = [UInt8](repeating: 0, count: 40)
        for i in 0..<20 {
            let b = oidPtr[i]
            bytes[i * 2] = hexDigits[Int(b >> 4)]
            bytes[i * 2 + 1] = hexDigits[Int(b & 0x0F)]
        }
        return String(decoding: bytes, as: UTF8.self)
    }
}
