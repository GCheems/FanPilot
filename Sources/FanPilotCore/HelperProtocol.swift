import Foundation
import Security

@objc public protocol FanPilotService {
    func send(_ command: String, profile: String, reply: @escaping (String) -> Void)
}

public enum HelperCommand: String, Sendable {
    case status, probe, start, stop
}

public enum ControlPhase: String, Codable, Sendable {
    case automatic, probing, armed, controlling, blocked, recovery

    public var isAdaptiveControl: Bool { self == .armed || self == .controlling }
}

public struct ControlSnapshot: Codable, Equatable, Sendable {
    public let telemetry: Telemetry
    public let sampledAt: TimeInterval
    public let controlTemperature: Double?

    public init(telemetry: Telemetry, sampledAt: TimeInterval, controlTemperature: Double?) {
        self.telemetry = telemetry
        self.sampledAt = sampledAt
        self.controlTemperature = controlTemperature
    }
}

public struct HelperStatus: Codable, Equatable, Sendable {
    public let phase: ControlPhase
    public let message: String
    public let verified: Bool
    public let requestedRPM: Double?
    // Older helpers omit this field. Authorization removal requires a positive readback.
    public let automaticConfirmed: Bool?
    // A probe was deferred, or was safely released, because telemetry was temporarily unsuitable.
    public let probeConditionsPending: Bool?
    // An adaptive request can be retried once the app verifies stable operating conditions.
    public let adaptiveConditionsPending: Bool?
    public let snapshot: ControlSnapshot?

    public init(
        _ phase: ControlPhase, _ message: String = "", verified: Bool = false,
        rpm: Double? = nil, automaticConfirmed: Bool? = nil, probeConditionsPending: Bool? = nil,
        adaptiveConditionsPending: Bool? = nil, snapshot: ControlSnapshot? = nil
    ) {
        self.phase = phase
        self.message = message
        self.verified = verified
        requestedRPM = rpm
        self.automaticConfirmed = automaticConfirmed
        self.probeConditionsPending = probeConditionsPending
        self.adaptiveConditionsPending = adaptiveConditionsPending
        self.snapshot = snapshot
    }

    public func encoded() -> String {
        (try? String(decoding: JSONEncoder().encode(self), as: UTF8.self)) ?? "{}"
    }

    public static func decode(_ json: String) -> Self? {
        try? JSONDecoder().decode(Self.self, from: Data(json.utf8))
    }
}

public enum HelperTrust {
    public static let appID = "com.fanpilot.local"
    public static let helperID = "com.fanpilot.local.helper"
    public static let daemonPlist = helperID + ".plist"

    public static func requirement(peerID: String) -> String? {
        var process: SecCode?
        var code: SecStaticCode?
        var properties: CFDictionary?
        guard SecCodeCopySelf([], &process) == errSecSuccess, let process,
              SecCodeCopyStaticCode(process, [], &code) == errSecSuccess, let code,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &properties) == errSecSuccess,
              let team = (properties as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String,
              team.range(of: "^[A-Z0-9]{10}$", options: .regularExpression) != nil else { return nil }
        return "identifier \"\(peerID)\" and anchor apple generic and certificate leaf[subject.OU] = \"\(team)\""
    }
}
