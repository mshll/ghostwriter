import Testing
@testable import Input

@Suite struct CaretMoveTests {
    @Test func onlyNavigationKeysAndShortcutsMoveTheCaretWithoutTyping() {
        #expect(CaretMove(.navigation) == .navigationKey)
        #expect(CaretMove(.shortcut) == .shortcut)
        for kind in [KeyEvent.Kind.character, .deleteBackward, .deleteForward, .returnKey, .tab, .escape, .other] {
            #expect(CaretMove(kind) == nil)
        }
    }

    @Test(arguments: [225, 250, 500, 900]) func aHeldNavigationKeyRepeatsBeforeTheCaretSettles(milliseconds: Int) {
        let repeatDelay = Duration.milliseconds(milliseconds)
        #expect(CaretMove.navigationKey.settleDelay(keyRepeatDelay: repeatDelay) > repeatDelay)
    }

    @Test func aLongRepeatDelayDoesNotHoldTheCaretBack() {
        #expect(CaretMove.navigationKey.settleDelay(keyRepeatDelay: .seconds(2)) == CaretMove.longestPause)
        #expect(CaretMove.navigationKey.settleDelay(keyRepeatDelay: .zero) == CaretMove.pause)
    }

    @Test(arguments: [CaretMove.click, .shortcut]) func clicksAndShortcutsIgnoreTheRepeatDelay(move: CaretMove) {
        #expect(move.settleDelay(keyRepeatDelay: .seconds(2)) == CaretMove.pause)
    }
}
