import CoreGraphics
import Testing
@testable import Capture

@Suite struct CanvasDocumentTests {
    private let mine = CGRect(x: 537, y: 415, width: 2, height: 17)
    private let theirs = CGRect(x: 300, y: 500, width: 2, height: 17)

    @Test func theOnlyCursorIsTheUsers() {
        #expect(CanvasDocument.usersCaret([.init(blinks: false, frame: mine)]) == mine)
    }

    @Test func theBlinkingCursorIsTheUsersAmongCollaborators() {
        let cursors: [CanvasDocument.Cursor] = [.init(blinks: false, frame: theirs), .init(blinks: true, frame: mine)]
        #expect(CanvasDocument.usersCaret(cursors) == mine)
    }

    @Test func noCaretWhenNoneOfSeveralCursorsBlinks() {
        let cursors: [CanvasDocument.Cursor] = [.init(blinks: false, frame: theirs), .init(blinks: false, frame: mine)]
        #expect(CanvasDocument.usersCaret(cursors) == nil)
    }

    @Test func noCaretWithoutACursor() {
        #expect(CanvasDocument.usersCaret([]) == nil)
    }
}
