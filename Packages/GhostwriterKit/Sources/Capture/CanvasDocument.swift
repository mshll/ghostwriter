import ApplicationServices
import CoreGraphics
import Foundation

/// Google Docs draws its pages on a canvas. With its braille support on, the focused text area in an offscreen frame
/// mirrors the document's text and selection, and each caret Docs draws is an element of its own.
struct CanvasDocument {
    private static let cursorClass = "kix-cursor"
    private static let caretClass = "kix-cursor-caret"
    private static let collaboratorFlagClass = "kix-cursor-top"
    private static let pagesClass = "kix-rotatingtilemanager-content"
    private static let pageClass = "kix-page-paginated"
    private static let searchDepth = 24

    private let cursors: AXElement
    private let pages: AXElement

    /// Frames are listed innermost first.
    static func isMirror(frameURLs: [URL]) -> Bool {
        guard frameURLs.count > 1, let frame = frameURLs.first, let page = frameURLs.last else { return false }
        return frame.absoluteString == "about:blank" && page.host() == "docs.google.com"
            && page.path().hasPrefix("/document/")
    }

    init?(in webArea: AXElement) throws(AXFailure) {
        var cursors: AXElement?
        var pages: AXElement?
        var level = AXDecode.elements(try webArea.value(kAXChildrenAttribute))
        for _ in 0..<Self.searchDepth where !level.isEmpty && (cursors == nil || pages == nil) {
            var next: [AXElement] = []
            for element in level {
                let attributes = try element.values([AXName.domClassList, kAXChildrenAttribute, kAXParentAttribute])
                let classes = AXDecode.strings(attributes[AXName.domClassList])
                if cursors == nil, classes.contains(Self.cursorClass) {
                    cursors = AXDecode.element(attributes[kAXParentAttribute])
                }
                if pages == nil, classes.contains(Self.pagesClass) { pages = element }
                next += AXDecode.elements(attributes[kAXChildrenAttribute])
            }
            level = next
        }
        guard let cursors, let pages else { return nil }
        self.cursors = cursors
        self.pages = pages
    }

    func caret() throws(AXFailure) -> CGRect? {
        var found: [Cursor] = []
        for child in AXDecode.elements(try cursors.value(kAXChildrenAttribute)) {
            let attributes = try child.values([AXName.domClassList, kAXChildrenAttribute])
            guard AXDecode.strings(attributes[AXName.domClassList]).contains(Self.cursorClass) else { continue }
            var cursor = Cursor(isCollaborator: false, caret: nil)
            for part in AXDecode.elements(attributes[kAXChildrenAttribute]) {
                let partAttributes = try part.values([AXName.domClassList, kAXPositionAttribute, kAXSizeAttribute])
                let classes = AXDecode.strings(partAttributes[AXName.domClassList])
                if classes.contains(Self.caretClass) { cursor.caret = FieldReader.frame(partAttributes) }
                if classes.contains(Self.collaboratorFlagClass) { cursor.isCollaborator = true }
            }
            found.append(cursor)
        }
        return Self.usersCaret(found)
    }

    func pageFrame(around caret: CGRect) throws(AXFailure) -> CGRect? {
        var frames: [CGRect] = []
        for page in AXDecode.elements(try pages.value(kAXChildrenAttribute)) {
            let attributes = try page.values([AXName.domClassList, kAXPositionAttribute, kAXSizeAttribute])
            guard AXDecode.strings(attributes[AXName.domClassList]).contains(Self.pageClass),
                  let frame = FieldReader.frame(attributes) else { continue }
            frames.append(frame)
        }
        return frames.first { $0.minY <= caret.midY && caret.midY <= $0.maxY } ?? frames.first
    }

    struct Cursor {
        var isCollaborator: Bool
        var caret: CGRect?
    }

    /// Other people's carets in a shared document carry a flag; the user's does not.
    static func usersCaret(_ cursors: [Cursor]) -> CGRect? {
        let own = cursors.filter { !$0.isCollaborator }
        return own.count == 1 ? own[0].caret : nil
    }
}
