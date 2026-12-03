import CoreGraphics
import Foundation
import Testing
@testable import Capture

@Suite struct TerminalGridTests {
    private static let ghosttyFrame = CGRect(x: 76, y: 112, width: 1360, height: 822)
    private static let ghosttyPty = PtyWindowSize(rows: 54, columns: 169, pixelWidth: 2712, pixelHeight: 1636)

    @Test func fitsARetinaPaneWithPadding() throws {
        let grid = try #require(TerminalGrid.fit(frame: Self.ghosttyFrame, sizes: [Self.ghosttyPty], displayScale: 2))
        #expect(grid.origin == CGPoint(x: 78, y: 114))
        #expect(grid.cell == CGSize(width: 8, height: 15))
        #expect(grid.rows == 54)
        #expect(grid.columns == 169)
        #expect(grid.cellRect(row: 8, column: 7) == CGRect(x: 134, y: 234, width: 8, height: 15))
        #expect(grid.cellRect(row: 51, column: 0)?.minY == 879)
    }

    @Test func fitsATerminalThatReportsPoints() throws {
        let frame = CGRect(x: 100, y: 200, width: 570, height: 346)
        let pty = PtyWindowSize(rows: 24, columns: 80, pixelWidth: 560, pixelHeight: 336)
        let grid = try #require(TerminalGrid.fit(frame: frame, sizes: [pty], displayScale: 2))
        #expect(grid.cell == CGSize(width: 7, height: 14))
        #expect(grid.origin == CGPoint(x: 105, y: 205))
    }

    @Test func picksThePaneThatFitsTheFrame() throws {
        let frame = CGRect(x: 755.5, y: 522.5, width: 680.5, height: 411.5)
        let sizes = [
            PtyWindowSize(rows: 54, columns: 84, pixelWidth: 1350, pixelHeight: 1636),
            PtyWindowSize(rows: 27, columns: 84, pixelWidth: 1353, pixelHeight: 812),
            PtyWindowSize(rows: 27, columns: 84, pixelWidth: 1353, pixelHeight: 815),
        ]
        let grid = try #require(TerminalGrid.fit(frame: frame, sizes: sizes, displayScale: 2))
        #expect(grid.rows == 27)
        #expect(grid.origin == CGPoint(x: 757.5, y: 524.5))
        #expect(grid.cell == CGSize(width: 8, height: 15))
    }

    @Test func picksThePanesOwnPtyOverOneThatFitsOnlyAtAnotherScale() throws {
        let frame = CGRect(x: 0, y: 0, width: 904, height: 549)
        let own = PtyWindowSize(rows: 36, columns: 112, pixelWidth: 1800, pixelHeight: 1090)
        let other = PtyWindowSize(rows: 36, columns: 113, pixelWidth: 2712, pixelHeight: 1647)
        let grid = try #require(TerminalGrid.fit(frame: frame, sizes: [other, own], displayScale: 2))
        #expect(grid.rows == 36)
        #expect(grid.columns == 112)
        #expect(grid.cell == CGSize(width: 8, height: 15))
        #expect(grid.origin == CGPoint(x: 2, y: 2))
    }

    @Test func rejectsAPtyThatFitsOnlyAtThreeTimesOnATwoTimesDisplay() {
        let frame = CGRect(x: 0, y: 0, width: 904, height: 549)
        let pty = PtyWindowSize(rows: 36, columns: 113, pixelWidth: 2712, pixelHeight: 1647)
        #expect(TerminalGrid.fit(frame: frame, sizes: [pty], displayScale: 2) == nil)
        #expect(TerminalGrid.fit(frame: frame, sizes: [pty], displayScale: 3) != nil)
    }

    @Test func triesOnlyPointsOnAOneTimesDisplay() {
        #expect(TerminalGrid.fit(frame: Self.ghosttyFrame, sizes: [Self.ghosttyPty], displayScale: 1) == nil)
    }

    @Test func rejectsAnAmbiguousCellHeight() {
        let pty = PtyWindowSize(rows: 20, columns: 80, pixelWidth: 640, pixelHeight: 625)
        #expect(TerminalGrid.fit(frame: CGRect(x: 0, y: 0, width: 650, height: 630), sizes: [pty], displayScale: 2) == nil)
    }

    @Test func rejectsZeroPixelSizes() {
        let pty = PtyWindowSize(rows: 24, columns: 80, pixelWidth: 0, pixelHeight: 0)
        #expect(TerminalGrid.fit(frame: CGRect(x: 0, y: 0, width: 570, height: 346), sizes: [pty], displayScale: 2) == nil)
    }

    @Test func rejectsAFrameMuchLargerThanThePty() {
        let pty = PtyWindowSize(rows: 24, columns: 80, pixelWidth: 560, pixelHeight: 336)
        #expect(TerminalGrid.fit(frame: Self.ghosttyFrame, sizes: [pty], displayScale: 2) == nil)
    }

    @Test func rejectsAPtyLargerThanTheFrame() {
        let frame = CGRect(x: 0, y: 0, width: 600, height: 400)
        #expect(TerminalGrid.fit(frame: frame, sizes: [Self.ghosttyPty], displayScale: 2) == nil)
    }

    @Test func noCellOutsideTheGrid() throws {
        let grid = try #require(TerminalGrid.fit(frame: Self.ghosttyFrame, sizes: [Self.ghosttyPty], displayScale: 2))
        #expect(grid.cellRect(row: 54, column: 0) == nil)
        #expect(grid.cellRect(row: 0, column: 169) == nil)
        #expect(grid.cellRect(row: -1, column: 0) == nil)
    }

    @Test func positionOnTheFirstRow() {
        let screen = "❯ hello" as NSString
        let position = TerminalGrid.position(after: NSRange(location: 6, length: 1), in: screen)
        #expect(position.row == 0)
        #expect(position.column == 7)
    }

    @Test func positionOnALaterRow() {
        let screen = "line one\nline two\n❯ hi" as NSString
        let anchor = screen.range(of: "i", options: .backwards)
        let position = TerminalGrid.position(after: anchor, in: screen)
        #expect(position.row == 2)
        #expect(position.column == 4)
    }

    @Test func wideCharactersBeforeTheAnchorTakeTwoColumns() {
        let screen = "output\n❯ 日本語 x" as NSString
        let anchor = screen.range(of: "x")
        let position = TerminalGrid.position(after: anchor, in: screen)
        #expect(position.row == 1)
        #expect(position.column == 2 + 6 + 2)
    }

    @Test func caretAfterTheLastColumnSitsAtTheRightEdge() throws {
        let grid = try #require(TerminalGrid.fit(frame: Self.ghosttyFrame, sizes: [Self.ghosttyPty], displayScale: 2))
        #expect(grid.caretRect(row: 0, column: 169) == CGRect(x: 78 + 169 * 8, y: 114, width: 1, height: 15))
        #expect(grid.caretRect(row: 0, column: 170) == nil)
        #expect(grid.caretRect(row: 54, column: 0) == nil)
    }

    @Test func certainWidths() {
        #expect(!TerminalGrid.hasUncertainWidth("plain text 123 #*"))
        #expect(!TerminalGrid.hasUncertainWidth("╭──╮ │ ❯ ›"))
        #expect(!TerminalGrid.hasUncertainWidth("日本語 한국어"))
    }

    @Test(arguments: ["🚀", "❤️", "👨‍👩‍👧", "ภาษาไทย ก่อน", "كَتَبَ"])
    func uncertainWidths(_ text: String) {
        #expect(TerminalGrid.hasUncertainWidth(text))
    }

    @Test func rowTextRunsFromTheRowStart() {
        let screen = "first\n❯ second" as NSString
        #expect(TerminalGrid.rowText(through: screen.length, in: screen) == "❯ second")
        #expect(TerminalGrid.rowText(through: 3, in: screen) == "fir")
    }
}

@Suite struct GridScreenFitTests {
    @Test func screenWithinTheGridFits() {
        #expect(GridTerminalSource.screenFits("ab\ncd", rows: 2, columns: 2))
    }

    @Test func trailingNewlineAddsNoRow() {
        #expect(GridTerminalSource.screenFits("ab\ncd\n", rows: 2, columns: 2))
    }

    @Test func moreLinesThanRowsDoNotFit() {
        #expect(!GridTerminalSource.screenFits("a\nb\nc", rows: 2, columns: 2))
    }

    @Test func aWrappedLineDoesNotFit() {
        #expect(!GridTerminalSource.screenFits("abc\nd", rows: 2, columns: 2))
    }

    @Test func wideCharactersCountTwoColumns() {
        #expect(!GridTerminalSource.screenFits("日本", rows: 1, columns: 3))
        #expect(GridTerminalSource.screenFits("日本", rows: 1, columns: 4))
    }
}
