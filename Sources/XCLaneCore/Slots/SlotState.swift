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
    public var lastBuildArgs: [String]?
    public var lastBuiltAtEpochMs: Int64?
    public var lastCommandSeconds: Double?
    public var lastCacheEnabled: Bool?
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
        lastBuildArgs: [String]? = nil,
        lastBuiltAtEpochMs: Int64? = nil,
        lastCommandSeconds: Double? = nil,
        lastCacheEnabled: Bool? = nil,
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
        self.lastBuildArgs = lastBuildArgs
        self.lastBuiltAtEpochMs = lastBuiltAtEpochMs
        self.lastCommandSeconds = lastCommandSeconds
        self.lastCacheEnabled = lastCacheEnabled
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
        case lastBuildArgs
        case lastBuiltAtEpochMs
        case lastCommandSeconds
        case lastCacheEnabled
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
        self.lastBuildArgs = try c.decodeIfPresent([String].self, forKey: .lastBuildArgs)
        self.lastBuiltAtEpochMs = try c.decodeIfPresent(Int64.self, forKey: .lastBuiltAtEpochMs)
        self.lastCommandSeconds = try c.decodeIfPresent(Double.self, forKey: .lastCommandSeconds)
        self.lastCacheEnabled = try c.decodeIfPresent(Bool.self, forKey: .lastCacheEnabled)
        self.files = try c.decodeIfPresent([String: MirroredFileState].self, forKey: .files) ?? [:]
    }

    private struct MetadataPayload: Codable {
        let source: String?
        let head: String?
        let usedAtEpochMs: Int64?
        let dirtyPaths: [String]
        let buildFlavor: BuildFlavor?
        let packageResolvedHash: String?
        let flavorCompiledCounts: [String: Int]
        let prepared: [String: [String]]
        let lastBuildArgs: [String]?
        let lastBuiltAtEpochMs: Int64?
        let lastCommandSeconds: Double?
        let lastCacheEnabled: Bool?

        init(fromDecoder decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.source = try c.decodeIfPresent(String.self, forKey: .source)
            self.head = try c.decodeIfPresent(String.self, forKey: .head)
            self.usedAtEpochMs = try c.decodeIfPresent(Int64.self, forKey: .usedAtEpochMs)
            self.dirtyPaths = try c.decodeIfPresent([String].self, forKey: .dirtyPaths) ?? []
            self.buildFlavor = try c.decodeIfPresent(BuildFlavor.self, forKey: .buildFlavor)
            self.packageResolvedHash = try c.decodeIfPresent(String.self, forKey: .packageResolvedHash)
            self.flavorCompiledCounts = try c.decodeIfPresent([String: Int].self, forKey: .flavorCompiledCounts) ?? [:]
            self.prepared = try c.decodeIfPresent([String: [String]].self, forKey: .prepared) ?? [:]
            self.lastBuildArgs = try c.decodeIfPresent([String].self, forKey: .lastBuildArgs)
            self.lastBuiltAtEpochMs = try c.decodeIfPresent(Int64.self, forKey: .lastBuiltAtEpochMs)
            self.lastCommandSeconds = try c.decodeIfPresent(Double.self, forKey: .lastCommandSeconds)
            self.lastCacheEnabled = try c.decodeIfPresent(Bool.self, forKey: .lastCacheEnabled)
        }

        init(from decoder: Decoder) throws {
            try self.init(fromDecoder: decoder)
        }

        init(state: SlotState) {
            self.source = state.source
            self.head = state.head
            self.usedAtEpochMs = state.usedAtEpochMs
            self.dirtyPaths = state.dirtyPaths
            self.buildFlavor = state.buildFlavor
            self.packageResolvedHash = state.packageResolvedHash
            self.flavorCompiledCounts = state.flavorCompiledCounts
            self.prepared = state.prepared
            self.lastBuildArgs = state.lastBuildArgs
            self.lastBuiltAtEpochMs = state.lastBuiltAtEpochMs
            self.lastCommandSeconds = state.lastCommandSeconds
            self.lastCacheEnabled = state.lastCacheEnabled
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
            case lastBuildArgs
            case lastBuiltAtEpochMs
            case lastCommandSeconds
            case lastCacheEnabled
        }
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

    /// Loads slot metadata without parsing the per-file mirror table (`manifest.json`).
    public static func loadMetadata(from statePath: String) -> SlotState {
        guard FileManager.default.fileExists(atPath: statePath),
              let data = try? Data(contentsOf: URL(fileURLWithPath: statePath)),
              let meta = try? JSONDecoder().decode(MetadataPayload.self, from: data)
        else {
            return SlotState()
        }
        return SlotState(
            source: meta.source,
            head: meta.head,
            usedAtEpochMs: meta.usedAtEpochMs,
            dirtyPaths: meta.dirtyPaths,
            buildFlavor: meta.buildFlavor,
            packageResolvedHash: meta.packageResolvedHash,
            flavorCompiledCounts: meta.flavorCompiledCounts,
            prepared: meta.prepared,
            lastBuildArgs: meta.lastBuildArgs,
            lastBuiltAtEpochMs: meta.lastBuiltAtEpochMs,
            lastCommandSeconds: meta.lastCommandSeconds,
            lastCacheEnabled: meta.lastCacheEnabled,
            files: [:]
        )
    }

    /// Loads slot metadata together with the per-file manifest, falling back to legacy `state.json` `files`.
    public static func loadWithManifest(statePath: String, manifestPath: String) -> SlotState {
        if FileManager.default.fileExists(atPath: manifestPath) {
            var state = loadMetadata(from: statePath)
            if let data = try? Data(contentsOf: URL(fileURLWithPath: manifestPath)),
               let manifest = try? JSONDecoder().decode([String: MirroredFileState].self, from: data)
            {
                state.files = manifest
            }
            return state
        }
        return load(from: statePath)
    }

    /// Atomically writes `state.json` via a sibling temporary file + `rename(2)`.
    public func save(to path: String) throws(XCLaneError) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try writeAtomically(self, to: path, encoder: encoder, kind: "slot state")
    }

    /// Atomically writes slot metadata (`state.json`) excluding the per-file `files` manifest.
    public func saveMetadata(to statePath: String) throws(XCLaneError) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try writeAtomically(MetadataPayload(state: self), to: statePath, encoder: encoder, kind: "slot metadata")
    }

    /// Atomically writes the per-file mirror manifest (`manifest.json`) without key sorting overhead.
    public static func saveManifest(_ files: [String: MirroredFileState], to manifestPath: String) throws(XCLaneError) {
        let state = SlotState()
        try state.writeAtomically(files, to: manifestPath, encoder: JSONEncoder(), kind: "slot manifest")
    }

    private func writeAtomically<T: Encodable>(
        _ value: T,
        to path: String,
        encoder: JSONEncoder,
        kind: String
    ) throws(XCLaneError) {
        let targetURL = URL(fileURLWithPath: path)
        let parentURL = targetURL.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: parentURL, withIntermediateDirectories: true)
        } catch {
            throw XCLaneError(
                .stateInvalid,
                "Failed to create \(kind) directory \(parentURL.path): \(error.localizedDescription)",
                details: ["path": path]
            )
        }

        let data: Data
        do {
            data = try encoder.encode(value)
        } catch {
            throw XCLaneError(
                .stateInvalid,
                "Failed to encode \(kind): \(error.localizedDescription)",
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
                    "Failed to atomically replace \(kind) at \(path): \(String(cString: strerror(err)))",
                    details: ["path": path]
                )
            }
        } catch let error as XCLaneError {
            throw error
        } catch {
            try? FileManager.default.removeItem(at: tmpURL)
            throw XCLaneError(
                .stateInvalid,
                "Failed to write \(kind) to \(path): \(error.localizedDescription)",
                details: ["path": path]
            )
        }
    }
}
