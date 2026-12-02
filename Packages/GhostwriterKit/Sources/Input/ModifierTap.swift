import Carbon.HIToolbox
import CoreGraphics

/// A modifier key pressed and released on its own.
public enum TapKey: String, Sendable, Codable, CaseIterable, Identifiable {
    case rightCommand, rightOption, rightControl, rightShift, function

    public var id: String { rawValue }

    public var keyCode: UInt16 {
        switch self {
        case .rightCommand: UInt16(kVK_RightCommand)
        case .rightOption: UInt16(kVK_RightOption)
        case .rightControl: UInt16(kVK_RightControl)
        case .rightShift: UInt16(kVK_RightShift)
        case .function: UInt16(kVK_Function)
        }
    }

    public var displayName: String {
        switch self {
        case .rightCommand: "Right ⌘"
        case .rightOption: "Right ⌥"
        case .rightControl: "Right ⌃"
        case .rightShift: "Right ⇧"
        case .function: "fn"
        }
    }
}

/// A change of the modifier keys: `keyCode` is the key that went down or up, `flags` the modifiers down after it.
public struct ModifierChange: Sendable {
    public var keyCode: UInt16
    public var flags: CGEventFlags

    public init(keyCode: UInt16, flags: CGEventFlags) {
        self.keyCode = keyCode
        self.flags = flags
    }

    static let modifierFlags: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl, .maskShift, .maskSecondaryFn]

    var isDown: Bool {
        guard let flag = Self.flag(for: keyCode) else { return false }
        return flags.contains(flag)
    }

    var othersDown: Bool {
        guard let flag = Self.flag(for: keyCode) else { return true }
        return !flags.intersection(Self.modifierFlags).subtracting(flag).isEmpty
    }

    static func flag(for keyCode: UInt16) -> CGEventFlags? {
        switch Int(keyCode) {
        case kVK_Command, kVK_RightCommand: .maskCommand
        case kVK_Option, kVK_RightOption: .maskAlternate
        case kVK_Control, kVK_RightControl: .maskControl
        case kVK_Shift, kVK_RightShift: .maskShift
        case kVK_Function: .maskSecondaryFn
        default: nil
        }
    }
}

/// Recognizes a tap of one modifier key: down and up again quickly, with no other key, modifier or click between.
public struct ModifierTapRecognizer: Sendable {
    public static let maxHold: Duration = .milliseconds(400)

    public var key: TapKey?
    private var pressedAt: ContinuousClock.Instant?

    public init(key: TapKey?) {
        self.key = key
    }

    /// True when `change` ends a tap of `key`.
    public mutating func handle(_ change: ModifierChange, at now: ContinuousClock.Instant = .now) -> Bool {
        guard let key, change.keyCode == key.keyCode, !change.othersDown else {
            pressedAt = nil
            return false
        }
        if change.isDown {
            pressedAt = now
            return false
        }
        defer { pressedAt = nil }
        guard let pressedAt else { return false }
        return now - pressedAt <= Self.maxHold
    }

    /// The globe key posts this key code of its own while fn is down.
    static let globeKeyCode: UInt16 = 0xB3

    /// Any other key or a click: the modifier was part of a shortcut or a modified click.
    public mutating func interrupt(keyCode: UInt16? = nil) {
        if key == .function, keyCode == Self.globeKeyCode { return }
        pressedAt = nil
    }
}
