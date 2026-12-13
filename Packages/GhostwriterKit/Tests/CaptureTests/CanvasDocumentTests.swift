import CoreGraphics
import Foundation
import Testing
@testable import Capture

@Suite struct CanvasDocumentTests {
    private let mine = CGRect(x: 537, y: 415, width: 2, height: 17)
    private let theirs = CGRect(x: 300, y: 500, width: 2, height: 17)
    private let document = URL(string: "https://docs.google.com/document/d/abc/edit?tab=t.0")!
    private let blank = URL(string: "about:blank")!

    @Test func theCaretWithoutACollaboratorFlagIsTheUsers() {
        let cursors: [CanvasDocument.Cursor] = [
            .init(isCollaborator: true, caret: theirs), .init(isCollaborator: false, caret: mine),
        ]
        #expect(CanvasDocument.usersCaret(cursors) == mine)
    }

    @Test func noCaretWhenEveryCursorIsAnotherPersons() {
        #expect(CanvasDocument.usersCaret([.init(isCollaborator: true, caret: theirs)]) == nil)
    }

    @Test func noCaretWhenTheUsersCursorIsAmbiguous() {
        let cursors: [CanvasDocument.Cursor] = [
            .init(isCollaborator: false, caret: theirs), .init(isCollaborator: false, caret: mine),
        ]
        #expect(CanvasDocument.usersCaret(cursors) == nil)
    }

    @Test func theMirrorIsABlankFrameInADocument() {
        #expect(CanvasDocument.isMirror(frameURLs: [blank, document]))
    }

    @Test func otherFramesAndPagesAreNotTheMirror() {
        #expect(!CanvasDocument.isMirror(frameURLs: [document]))
        #expect(!CanvasDocument.isMirror(frameURLs: [URL(string: "https://script.google.com/macros/x")!, document]))
        #expect(!CanvasDocument.isMirror(frameURLs: [blank, URL(string: "https://docs.google.com/spreadsheets/d/abc")!]))
        #expect(!CanvasDocument.isMirror(frameURLs: [blank, URL(string: "https://example.com/document/d/abc")!]))
    }
}
