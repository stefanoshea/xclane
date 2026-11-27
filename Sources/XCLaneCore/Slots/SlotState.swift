import Darwin
import Foundation

/// Persisted state for a single warm build slot (`slots/<n>/state.json`).
public struct SlotState: Codable, Sendable, Equatable {
    public var source: String?
    public var head: String?
    public var usedAtEpochMs: Int64?
    public var dirtyPaths: [String]
    public var buildFlavor: BuildFlavor?
    public var packageResolvedHash: String?
    public var flavorCompiledCounts: [String: Int]
    public var prepared: [String: [String]]
    public var files: [String: MirroredFileState]

    public init(
        source: String? = nil,
        head: String? = nil,
        usedAtEpochMs: Int64? = nil,
        dirtyPaths: [String] = [],
        buildFlavor: BuildFlavor? = nil,
        packageResolvedHash: String? = nil,
        flavorCompiledCounts: [String: Int] = [:],
        prepared: [String: [String]] = [:],
        files: [String: MirroredFileState] = [:]
    ) {
        self.source = source
        self.head = head
        self.usedAtEpochMs = usedAtEpochMs
        self.dirtyPaths = dirtyPaths
        self.buildFlavor = buildFlavor
        self.packageResolvedHash = packageResolvedHash
        self.flavorCompiledCounts = flavorCompiledCounts
        self.prepared = prepared
        self.files = files
    }

    private enum CodingKeys: String, CodingKey {
        case source
        case head
        case usedAtEpochMs
        case dirtyPaths
        case buildFlavor
        case packageResolvedHash
        case flavorCompiledCounts
        case prepared
        case files
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.source = try c.decodeIfPresent(String.self, forKey: .source)
        self.head = try c.decodeIfPresent(String.self, forKey: .head)
        self.usedAtEpochMs = try c.decodeIfPresent(Int64.self, forKey: .usedAtEpochMs)
        self.dirtyPaths = try c.decodeIfPresent([String].self, forKey: .dirtyPaths) ?? []
        self.buildFlavor = try c.decodeIfPresent(BuildFlavor.self, forKey: .buildFlavor)
        self.packageResolvedHash = try c.decodeIfPresent(String.self, forKey: .packageResolvedHash)
        self.flavorCompiledCounts = try c.decodeIfPresent([String: Int].self, forKey: .flavorCompiledCounts) ?? [:]
        self.prepared = try c.decodeIfPresent([String: [String]].self, forKey: .prepared) ?? [:]
        self.files = try c.decodeIfPresent([String: MirroredFileState].self, forKey: .files) ?? [:]
    }

    /// Forgiving load: returns an empty `SlotState` if the file is missing, unreadable, or corrupt.
    public static func load(from path: String) -> SlotState {
        guard FileManager.default.fileExists(atPath: path),
              let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
              let decoded = try? JSONDecoder().decode(SlotState.self, from: data)
        else {
            return SlotState()
        }
        return decoded
    }

    /// Atomically writes `state.json` via a sibling temporary file + `rename(2)`.
    public func save(to path: String) throws(XCLaneError) {
        let targetURL = URL(fileURLWithPath: path)
        let parentURL = targetURL.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: parentURL, withIntermediateDirectories: true)
        } catch {
            throw XCLaneError(
                .stateInvalid,
                "Failed to create slot state directory \(parentURL.path): \(error.localizedDescription)",
                details: ["path": path]
            )
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data: Data
        do {
            data = try encoder.encode(self)
        } catch {
            throw XCLaneError(
                .stateInvalid,
                "Failed to encode slot state: \(error.localizedDescription)",
                details: ["path": path]
            )
        }

        let tmpURL = parentURL.appendingPathComponent(
            "\(targetURL.lastPathComponent).tmp.\(getpid()).\(UUID().uuidString)"
        )
        do {
            try data.write(to: tmpURL, options: .atomic)
            if Darwin.rename(tmpURL.path, targetURL.path) != 0 {
                let err = errno
                try? FileManager.default.removeItem(at: tmpURL)
                throw XCLaneError(
                    .stateInvalid,
                    "Failed to atomically replace slot state at \(path): \(String(cString: strerror(err)))",
                    details: ["path": path]
                )
            }
        } catch let error as XCLaneError {
            throw error
        } catch {
            try? FileManager.default.removeItem(at: tmpURL)
            throw XCLaneError(
                .stateInvalid,
                "Failed to write slot state to \(path): \(error.localizedDescription)",
                details: ["path": path]
            )
        }
    }
}
