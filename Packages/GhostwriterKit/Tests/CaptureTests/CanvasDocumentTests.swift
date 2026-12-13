import CoreGraphics
import Foundation
import Testing
@testable import Capture

@Suite struct CanvasDocumentTests {
    private let document = URL(string: "https://docs.google.com/document/d/abc/edit?tab=t.0")!
    private let blank = URL(string: "about:blank")!
    private let caret = CGRect(x: 714, y: 435, width: 2, height: 17)

    @Test func theMirrorIsAFrameInsideADocument() {
        #expect(CanvasDocument.isMirror(frameURLs: [blank, document]))
        #expect(CanvasDocument.isMirror(frameURLs: [document, document]))
    }

    @Test func otherFramesAndPagesAreNotTheMirror() {
        #expect(!CanvasDocument.isMirror(frameURLs: [document]))
        #expect(!CanvasDocument.isMirror(frameURLs: [URL(string: "https://script.google.com/macros/x")!, document]))
        #expect(!CanvasDocument.isMirror(frameURLs: [blank, URL(string: "https://docs.google.com/spreadsheets/d/abc")!]))
        #expect(!CanvasDocument.isMirror(frameURLs: [blank, URL(string: "https://example.com/document/d/abc")!]))
    }

    @Test func placeholdersAloneAreNotDocumentText() {
        #expect(CanvasDocument.isPlaceholder("\u{200B}\u{200B}"))
        #expect(!CanvasDocument.isPlaceholder(""))
        #expect(!CanvasDocument.isPlaceholder("\u{200B}hel"))
    }

    @Test func thePageIsTheNarrowestWideFrameAroundTheCaret() {
        let frames = [
            CGRect(x: 4, y: 268, width: 1504, height: 710),
            CGRect(x: 329, y: 300, width: 816, height: 678),
            CGRect(x: 714, y: 435, width: 2, height: 17),
            CGRect(x: 1146, y: 300, width: 346, height: 400),
        ]
        #expect(CanvasDocument.page(around: caret, among: frames) == 1)
    }

    @Test func noPageWhenNothingWideHoldsTheCaret() {
        let frames = [CGRect(x: 714, y: 435, width: 2, height: 17), CGRect(x: 0, y: 0, width: 800, height: 100)]
        #expect(CanvasDocument.page(around: caret, among: frames) == nil)
    }
}
