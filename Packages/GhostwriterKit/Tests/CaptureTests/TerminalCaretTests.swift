import CoreGraphics
import GWCore
import Testing
@testable import Capture

@Suite struct TerminalCaretTests {
    private static func snapshot(_ text: String, x: CGFloat, y: CGFloat = 40, field: UInt = 1) -> FieldSnapshot {
        FieldSnapshot(
            id: FieldID(pid: 1, elementHash: field),
            app: AppIdentity(bundleID: "test", name: "Test", pid: 1),
            textBefore: text,
            textAfter: "",
            caretRect: CGRect(x: x, y: y, width: 1, height: 15),
            fieldFrame: CGRect(x: 0, y: y, width: 200, height: 15),
            kind: .terminal,
            cellWidth: 7.5
        )
    }

    private static func settled(_ text: String, x: CGFloat) -> TerminalCaret {
        var caret = TerminalCaret()
        _ = caret.place(snapshot(text, x: x), isSettled: true)
        return caret
    }

    @Test(arguments: [("hello ", 57.5), ("hello wo", 72.5), ("hello你", 65), ("hel", 35)] as [(String, CGFloat)])
    func aLaggingCursorIsAheadByTheTypedCells(text: String, x: CGFloat) {
        var caret = Self.settled("hello", x: 50)
        #expect(caret.place(Self.snapshot(text, x: 50), isSettled: false).minX == x)
    }

    @Test func theCaretStaysPutWhenTheRoundedCursorArrives() {
        var caret = Self.settled("hello", x: 50)
        #expect(caret.place(Self.snapshot("hello ", x: 57), isSettled: true).minX == 57.5)
    }

    @Test func aSettledCursorCorrectsTheCaret() {
        var caret = Self.settled("hello", x: 50)
        #expect(caret.place(Self.snapshot("hello ", x: 20), isSettled: true).minX == 20)
        #expect(caret.place(Self.snapshot("hello w", x: 20), isSettled: false).minX == 27.5)
    }

    @Test func theReportedCursorIsUsedWhenTheTypedCellsDoNotTell() {
        let long = "hello" + String(repeating: "a", count: 30)
        for next in [
            Self.snapshot("other", x: 50), Self.snapshot("hello\nw", x: 50), Self.snapshot(long, x: 50),
            Self.snapshot("hello ", x: 50, y: 55), Self.snapshot("hello ", x: 50, field: 2),
        ] {
            var caret = Self.settled("hello", x: 50)
            #expect(caret.place(next, isSettled: false).minX == 50)
        }
        var moved = Self.snapshot("hello ", x: 60)
        moved.fieldFrame.origin.x += 10
        var caret = Self.settled("hello", x: 50)
        #expect(caret.place(moved, isSettled: false).minX == 60)
    }

    @Test func aRoundedCellSizeIsNoMove() {
        var next = Self.snapshot("hello ", x: 50)
        next.fieldFrame = CGRect(x: 2, y: 40, width: 198, height: 15)
        var caret = Self.settled("hello", x: 50)
        #expect(caret.place(next, isSettled: false).minX == 57.5)
    }

    @Test func aRuleAcrossTheScreenGivesTheExactCellWidth() {
        let rule = String(repeating: "─", count: 107)
        let cell = CGSize(width: 8, height: 15)
        #expect(OrcaTerminalSource.cellWidth(input: cell, screenWidth: 803, rows: ["hi", rule]) == 803.0 / 107)
        #expect(OrcaTerminalSource.cellWidth(input: cell, screenWidth: 803, rows: ["hi", String(repeating: "a", count: 100)]) == 8)
        #expect(OrcaTerminalSource.cellWidth(input: cell, screenWidth: nil, rows: [rule]) == 8)
    }

    @Test(arguments: [7, 8, 9, 16, 24, 31, 40, 56] as [CGFloat])
    func anInputWidenedByAnInputMethodKeepsTheCellWidth(width: CGFloat) {
        let rule = String(repeating: "─", count: 107)
        let input = CGSize(width: width, height: 15)
        #expect(OrcaTerminalSource.cellWidth(input: input, screenWidth: 803, rows: ["hi", rule]) == 803.0 / 107)
    }

    @Test func aWideInputWithoutARuleIsNoCell() {
        let composing = CGSize(width: 60, height: 15)
        #expect(OrcaTerminalSource.cellWidth(input: composing, screenWidth: 803, rows: ["hi"]) == nil)
    }
}
