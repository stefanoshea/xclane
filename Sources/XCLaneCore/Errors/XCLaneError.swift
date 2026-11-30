import Foundation

public enum XCLaneErrorCode: String, Codable, Sendable, CaseIterable {
    case internalError = "internal_error"
    case usageError = "usage_error"
    case notARepository = "not_a_repository"
    case toolMissing = "tool_missing"
    case slotsBusy = "lanes_busy"
    case slotNotFound = "lane_not_found"
    case confirmationRequired = "confirmation_required"
    case prepareFailed = "prepare_failed"
    case syncFailed = "sync_failed"
    case stateInvalid = "state_invalid"
    case buildStalled = "build_stalled"
    case xcodeGUIBusy = "xcode_gui_busy"
    case simulatorUnavailable = "simulator_unavailable"

    public var exitCode: Int32 {
        switch self {
        case .internalError: 100
        case .usageError: 101
        case .notARepository: 102
        case .toolMissing: 103
        case .slotsBusy: 110
        case .slotNotFound: 111
        case .confirmationRequired: 112
        case .prepareFailed: 113
        case .syncFailed: 114
        case .stateInvalid: 115
        case .buildStalled: 116
        case .xcodeGUIBusy: 117
        case .simulatorUnavailable: 118
        }
    }

    public var isRetryableByDefault: Bool {
        switch self {
        case .slotsBusy, .syncFailed, .buildStalled, .xcodeGUIBusy, .simulatorUnavailable:
            true
        default:
            false
        }
    }
}

public struct NextAction: Codable, Sendable, Equatable {
    public let command: String
    public let why: String

    public init(command: String, why: String) {
        self.command = command
        self.why = why
    }
}

public struct XCLaneError: Error, Sendable, Equatable {
    public let code: XCLaneErrorCode
    public let message: String
    public let hint: String?
    public let retryable: Bool
    public let details: [String: String]
    public let next: [NextAction]

    public init(
        _ code: XCLaneErrorCode,
        _ message: String,
        hint: String? = nil,
        retryable: Bool? = nil,
        details: [String: String] = [:],
        next: [NextAction] = []
    ) {
        self.code = code
        self.message = message
        self.hint = hint
        self.retryable = retryable ?? code.isRetryableByDefault
        self.details = details
        self.next = next
    }

    public func jsonEnvelope() -> String {
        struct ErrorPayload: Encodable {
            let code: XCLaneErrorCode
            let message: String
            let hint: String?
            let retryable: Bool
            let details: [String: String]
            let next: [NextAction]
        }
        struct Envelope: Encodable {
            let ok = false
            let error: ErrorPayload
        }

        let payload = Envelope(
            error: ErrorPayload(
                code: code,
                message: message,
                hint: hint,
                retryable: retryable,
                details: details,
                next: next
            )
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        if let data = try? encoder.encode(payload), let str = String(data: data, encoding: .utf8) {
            return str
        }
        return #"{"ok":false,"error":{"code":"internal_error","message":"Failed to serialize error","retryable":false}}"#
    }
}

public struct SuccessEnvelope<T: Encodable & Sendable>: Encodable, Sendable {
    public let ok: Bool
    public let data: T
    public let summary: String
    public let next: [NextAction]

    public init(ok: Bool = true, data: T, summary: String, next: [NextAction] = []) {
        self.ok = ok
        self.data = data
        self.summary = summary
        self.next = next
    }

    public func jsonString(pretty: Bool = true) -> String {
        let encoder = JSONEncoder()
        if pretty {
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        } else {
            encoder.outputFormatting = [.sortedKeys]
        }
        guard let encoded = try? encoder.encode(self), let text = String(data: encoded, encoding: .utf8) else {
            return #"{"ok":false,"error":{"code":"internal_error","message":"Encoding failed","retryable":false}}"#
        }
        return text
    }
}
