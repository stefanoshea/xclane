import Foundation

private final class ExistsCache: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String: Bool] = [:]
    private let maxEntries = 8192

    func get(_ key: String) -> Bool? {
        lock.lock()
        defer { lock.unlock() }
        return entries[key]
    }

    func set(_ key: String, value: Bool) {
        lock.lock()
        if entries.count >= maxEntries {
            entries.removeAll(keepingCapacity: true)
        }
        entries[key] = value
        lock.unlock()
    }
}

public struct OutputPathMapper: LineMapping, Sendable {
    public let slotSrc: String
    public let worktree: String
    private let prefixes: [String]
    private let fileExists: @Sendable (String) -> Bool
    private let existsCache = ExistsCache()

    public init(
        slotSrc: String,
        worktree: String,
        fileExists: @escaping @Sendable (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) {
        let normSlot = Self.normalizePath(slotSrc)
        let normWorktree = Self.normalizePath(worktree)
        self.slotSrc = normSlot
        self.worktree = normWorktree
        self.fileExists = fileExists

        var variants = Set<String>([normSlot])
        if normSlot.hasPrefix("/private/var/") || normSlot == "/private/var"
            || normSlot.hasPrefix("/private/tmp/") || normSlot == "/private/tmp"
            || normSlot.hasPrefix("/private/etc/") || normSlot == "/private/etc"
        {
            variants.insert(String(normSlot.dropFirst("/private".count)))
        } else if normSlot.hasPrefix("/var/") || normSlot == "/var"
            || normSlot.hasPrefix("/tmp/") || normSlot == "/tmp"
            || normSlot.hasPrefix("/etc/") || normSlot == "/etc"
        {
            variants.insert("/private" + normSlot)
        }
        self.prefixes = variants.sorted { $0.count > $1.count }
    }

    public func mapLine(_ line: String) -> String {
        guard !line.isEmpty, !prefixes.isEmpty else { return line }
        guard prefixes.contains(where: { line.contains($0) }) else { return line }

        var result = ""
        result.reserveCapacity(line.count)

        var cursor = line.startIndex
        while cursor < line.endIndex {
            guard let (matchRange, prefix) = findNextMatch(in: line, from: cursor) else {
                result.append(contentsOf: line[cursor...])
                break
            }

            result.append(contentsOf: line[cursor..<matchRange.lowerBound])

            let afterPrefix = matchRange.upperBound
            // Must be either end of path or followed by '/' or a delimiter (not e.g. slot/src2)
            if afterPrefix < line.endIndex {
                let nextChar = line[afterPrefix]
                if nextChar != "/" && !Self.isHardDelimiter(nextChar) && !nextChar.isWhitespace {
                    result.append(contentsOf: line[matchRange])
                    cursor = afterPrefix
                    continue
                }
            }

            let pathEnd = scanPathEnd(in: line, from: afterPrefix)
            let relativeSuffix = String(line[afterPrefix..<pathEnd])

            if let resolvedEnd = resolveMappedPath(
                relativeSuffix: relativeSuffix,
                afterPrefix: afterPrefix,
                in: line
            ) {
                let finalSuffix = String(line[afterPrefix..<resolvedEnd])
                result.append(worktree)
                result.append(finalSuffix)
                cursor = resolvedEnd
            } else {
                result.append(prefix)
                cursor = afterPrefix
            }
        }

        return result
    }

    private func findNextMatch(
        in line: String,
        from start: String.Index
    ) -> (Range<String.Index>, String)? {
        var bestRange: Range<String.Index>?
        var bestPrefix: String?

        for prefix in prefixes {
            if let range = line.range(of: prefix, range: start..<line.endIndex) {
                if let currentBest = bestRange {
                    if range.lowerBound < currentBest.lowerBound
                        || (range.lowerBound == currentBest.lowerBound && prefix.count > (bestPrefix?.count ?? 0))
                    {
                        bestRange = range
                        bestPrefix = prefix
                    }
                } else {
                    bestRange = range
                    bestPrefix = prefix
                }
            }
        }

        guard let range = bestRange, let prefix = bestPrefix else { return nil }
        return (range, prefix)
    }

    private func scanPathEnd(in line: String, from start: String.Index) -> String.Index {
        var idx = start
        while idx < line.endIndex {
            let ch = line[idx]
            if Self.isHardDelimiter(ch) {
                break
            }
            idx = line.index(after: idx)
        }
        return idx
    }

    private func cachedFileExists(_ path: String) -> Bool {
        if let cached = existsCache.get(path) {
            return cached
        }
        let exists = fileExists(path)
        existsCache.set(path, value: exists)
        return exists
    }

    private func firstUnescapedWhitespace(in line: String, from start: String.Index, to end: String.Index) -> String.Index? {
        var idx = start
        while idx < end {
            if line[idx].isWhitespace {
                if idx > start, line[line.index(before: idx)] == "\\" {
                    idx = line.index(after: idx)
                    continue
                }
                return idx
            }
            idx = line.index(after: idx)
        }
        return nil
    }

    private func resolveMappedPath(
        relativeSuffix: String,
        afterPrefix: String.Index,
        in line: String
    ) -> String.Index? {
        let end = line.index(afterPrefix, offsetBy: relativeSuffix.count)

        guard let firstSpace = firstUnescapedWhitespace(in: line, from: afterPrefix, to: end) else {
            let fullCandidate = worktree + Self.unescapeShellSpaces(relativeSuffix)
            return cachedFileExists(fullCandidate) ? end : nil
        }

        // Fast-path command lines (`<path> -flag ...` or long compiler invocations): check up to the first unescaped space first
        let nextAfterSpace = line.index(after: firstSpace)
        let followedByFlag = nextAfterSpace < end && line[nextAfterSpace] == "-"
        if firstSpace == afterPrefix || followedByFlag || relativeSuffix.count > 256 {
            let headCandidate = String(line[afterPrefix..<firstSpace])
            if cachedFileExists(worktree + Self.unescapeShellSpaces(headCandidate)) {
                return firstSpace
            }
            if relativeSuffix.count > 256 {
                return nil
            }
        }

        // Shorter/ambiguous paths (e.g. "My File.swift", "My\ File.swift", "/path/File.swift in target Foo")
        let fullCandidate = worktree + Self.unescapeShellSpaces(relativeSuffix)
        if cachedFileExists(fullCandidate) {
            return end
        }

        var currentEnd = end
        while currentEnd > afterPrefix {
            let slice = line[afterPrefix..<currentEnd]
            guard let lastSpace = slice.lastIndex(where: { $0.isWhitespace }) else {
                break
            }
            if lastSpace > afterPrefix, line[line.index(before: lastSpace)] == "\\" {
                currentEnd = line.index(before: lastSpace)
                continue
            }
            let candidateRel = String(line[afterPrefix..<lastSpace])
            if cachedFileExists(worktree + Self.unescapeShellSpaces(candidateRel)) {
                return lastSpace
            }
            currentEnd = lastSpace
        }

        return nil
    }

    private static func unescapeShellSpaces(_ s: String) -> String {
        s.replacingOccurrences(of: "\\ ", with: " ")
    }

    private static func isHardDelimiter(_ ch: Character) -> Bool {
        switch ch {
        case ":", "\"", "'", "\n", "\r", "\t", ")", "]", "}", ">", "<", ",", ";":
            true
        default:
            false
        }
    }

    private static func normalizePath(_ path: String) -> String {
        let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
        if standardized.count > 1, standardized.hasSuffix("/") {
            return String(standardized.dropLast())
        }
        return standardized
    }
}
