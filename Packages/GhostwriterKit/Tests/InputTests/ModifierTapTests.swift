import Carbon.HIToolbox
import CoreGraphics
import Testing
@testable import Input

@Suite struct ModifierTaps {
    private let start = ContinuousClock.now
    private let rightCommand = UInt16(kVK_RightCommand)

    private func down(_ keyCode: UInt16, _ flags: CGEventFlags = .maskCommand) -> ModifierChange {
        ModifierChange(keyCode: keyCode, flags: flags)
    }

    private func up(_ keyCode: UInt16, _ flags: CGEventFlags = []) -> ModifierChange {
        ModifierChange(keyCode: keyCode, flags: flags)
    }

    @Test func aQuickPressAndReleaseIsATap() {
        var recognizer = ModifierTapRecognizer(key: .rightCommand)
        let pressed = recognizer.handle(down(rightCommand), at: start)
        #expect(!pressed)
        let tapped = recognizer.handle(up(rightCommand), at: start + .milliseconds(120))
        #expect(tapped)
    }

    @Test func holdingTooLongIsNotATap() {
        var recognizer = ModifierTapRecognizer(key: .rightCommand)
        _ = recognizer.handle(down(rightCommand), at: start)
        let tapped = recognizer.handle(up(rightCommand), at: start + .milliseconds(900))
        #expect(!tapped)
    }

    @Test func aKeyPressedMeanwhileMakesItAShortcut() {
        var recognizer = ModifierTapRecognizer(key: .rightCommand)
        _ = recognizer.handle(down(rightCommand), at: start)
        recognizer.interrupt()
        let tapped = recognizer.handle(up(rightCommand), at: start + .milliseconds(100))
        #expect(!tapped)
    }

    @Test func anotherModifierDownMakesItAChord() {
        var recognizer = ModifierTapRecognizer(key: .rightCommand)
        _ = recognizer.handle(down(rightCommand), at: start)
        _ = recognizer.handle(down(UInt16(kVK_Shift), [.maskCommand, .maskShift]), at: start + .milliseconds(30))
        _ = recognizer.handle(up(UInt16(kVK_Shift), .maskCommand), at: start + .milliseconds(60))
        let tapped = recognizer.handle(up(rightCommand), at: start + .milliseconds(100))
        #expect(!tapped)
    }

    @Test func theOtherSideOfTheSameModifierIsNotTheKey() {
        var recognizer = ModifierTapRecognizer(key: .rightCommand)
        _ = recognizer.handle(down(UInt16(kVK_Command)), at: start)
        let tapped = recognizer.handle(up(UInt16(kVK_Command)), at: start + .milliseconds(100))
        #expect(!tapped)
    }

    @Test func pressingWhileAnotherModifierIsHeldIsNotATap() {
        var recognizer = ModifierTapRecognizer(key: .rightCommand)
        _ = recognizer.handle(down(rightCommand, [.maskCommand, .maskShift]), at: start)
        let tapped = recognizer.handle(up(rightCommand, .maskShift), at: start + .milliseconds(100))
        #expect(!tapped)
    }

    @Test func fnTapsUseTheirOwnFlag() {
        var recognizer = ModifierTapRecognizer(key: .function)
        _ = recognizer.handle(down(UInt16(kVK_Function), .maskSecondaryFn), at: start)
        let tapped = recognizer.handle(up(UInt16(kVK_Function)), at: start + .milliseconds(100))
        #expect(tapped)
    }

    @Test func theGlobeKeysOwnKeyDoesNotInterruptAnFnTap() {
        var recognizer = ModifierTapRecognizer(key: .function)
        _ = recognizer.handle(down(UInt16(kVK_Function), .maskSecondaryFn), at: start)
        recognizer.interrupt(keyCode: 0xB3)
        let tapped = recognizer.handle(up(UInt16(kVK_Function)), at: start + .milliseconds(100))
        #expect(tapped)
    }

    @Test func noKeyNeverTaps() {
        var recognizer = ModifierTapRecognizer(key: nil)
        _ = recognizer.handle(down(rightCommand), at: start)
        let tapped = recognizer.handle(up(rightCommand), at: start + .milliseconds(100))
        #expect(!tapped)
    }
}
