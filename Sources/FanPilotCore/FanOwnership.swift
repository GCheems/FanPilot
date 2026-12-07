import Foundation

public struct FanOwnership: Codable, Sendable {
    public enum Recovery: Equatable, Sendable {
        case restoreAutomatic, alreadyAutomatic, conflictingTarget, unreadable
    }

    public let initialTarget: Double
    public var lastTarget: Double?
    public var pendingTarget: Double?

    public init(initialTarget: Double) {
        self.initialTarget = initialTarget
    }

    public func matches(_ target: Double?) -> Bool {
        guard let target, target.isFinite else { return false }
        return [lastTarget ?? initialTarget, pendingTarget].compactMap { $0 }.contains {
            abs($0 - target) <= 30
        }
    }

    public func recovery(for mode: UInt8?, target: Double?) -> Recovery {
        switch mode {
        case 0, 3: .alreadyAutomatic
        case 1:
            if let target, target.isFinite {
                matches(target) ? .restoreAutomatic : .conflictingTarget
            } else {
                .unreadable
            }
        default: .unreadable
        }
    }
}
