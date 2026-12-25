import Foundation
import CoreGraphics

/// Pure decision policy for KVM input-switch auto-disconnect and return-input tracking.
public enum KVMReturnInputPolicy {
    public static func returnInputForDisconnect(
        disconnectEnabled: Bool,
        isBuiltin: Bool,
        isVirtual: Bool,
        canDisable: Bool,
        requestedCode: UInt16,
        previousCode: UInt16?
    ) -> UInt16? {
        guard disconnectEnabled, !isBuiltin, !isVirtual, canDisable else {
            return nil
        }
        if let previousCode, previousCode != 0, previousCode != requestedCode {
            return previousCode
        }
        return nil
    }
}

/// Pure state machine governing automatic built-in display disable while docked to externals.
public struct DockedBuiltinPolicy: Equatable, Sendable {
    public enum Action: Equatable, Sendable {
        case none
        case disableBuiltin
    }

    public private(set) var stoodDownUntilUndock: Bool = false

    public init() {}

    public mutating func noteManualBuiltinEnable(externalCount: Int) {
        if externalCount > 0 {
            stoodDownUntilUndock = true
        }
    }

    public mutating func resetStandDown() {
        stoodDownUntilUndock = false
    }

    public mutating func evaluate(
        autoDisableEnabled: Bool,
        isAppleSilicon: Bool,
        hasActiveBuiltin: Bool,
        activeExternalCount: Int
    ) -> Action {
        if activeExternalCount == 0 {
            stoodDownUntilUndock = false
            return .none
        }
        guard autoDisableEnabled,
              isAppleSilicon,
              hasActiveBuiltin,
              !stoodDownUntilUndock else {
            return .none
        }
        return .disableBuiltin
    }
}
