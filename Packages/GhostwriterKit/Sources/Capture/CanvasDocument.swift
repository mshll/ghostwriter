import ApplicationServices
import CoreGraphics

/// Google Docs draws its pages on a canvas. With its braille support on, the focused offscreen text area mirrors the
/// document's text and selection, and the caret Docs draws is an element of its own.
struct CanvasDocument {
    static let mirrorClass = "docs-texteventtarget-iframe"
    private static let editorClass = "kix-appview-editor"
    private static let pagesClass = "kix-rotatingtilemanager-content"
    private static let overlayClass = "kix-appview-clipped-ui-elements-container"
    private static let cursorClass = "kix-cursor"
    private static let blinkingCursorClass = "docs-text-ui-cursor-blink"
    private static let editorDepth = 24

    private let pages: AXElement
    private let overlay: AXElement

    init?(in webArea: AXElement) throws(AXFailure) {
        guard let editor = try Self.descendant(of: webArea, withClass: Self.editorClass, depth: Self.editorDepth),
              let pages = try Self.descendant(of: editor, withClass: Self.pagesClass, depth: 2),
              let overlay = try Self.descendant(of: editor, withClass: Self.overlayClass, depth: 1)
        else { return nil }
        self.pages = pages
        self.overlay = overlay
    }

    func pagesFrame() throws(AXFailure) -> CGRect? {
        FieldReader.frame(try pages.values([kAXPositionAttribute, kAXSizeAttribute]))
    }

    func caret() throws(AXFailure) -> CGRect? {
        var cursors: [Cursor] = []
        for child in AXDecode.elements(try overlay.value(kAXChildrenAttribute)) {
            let attributes = try child.values([AXName.domClassList, kAXPositionAttribute, kAXSizeAttribute])
            let classes = AXDecode.strings(attributes[AXName.domClassList])
            guard classes.contains(Self.cursorClass) else { continue }
            cursors.append(Cursor(blinks: classes.contains(Self.blinkingCursorClass), frame: FieldReader.frame(attributes)))
        }
        return Self.usersCaret(cursors)
    }

    struct Cursor {
        var blinks: Bool
        var frame: CGRect?
    }

    /// Other people's cursors in a shared document are drawn beside the user's; only the user's blinks.
    static func usersCaret(_ cursors: [Cursor]) -> CGRect? {
        let blinking = cursors.filter(\.blinks)
        if blinking.count == 1 { return blinking[0].frame }
        return cursors.count == 1 ? cursors[0].frame : nil
    }

    private static func descendant(
        of root: AXElement, withClass name: String, depth: Int
    ) throws(AXFailure) -> AXElement? {
        var level = AXDecode.elements(try root.value(kAXChildrenAttribute))
        for _ in 0..<depth where !level.isEmpty {
            var next: [AXElement] = []
            for element in level {
                let attributes = try element.values([AXName.domClassList, kAXChildrenAttribute])
                if AXDecode.strings(attributes[AXName.domClassList]).contains(name) { return element }
                next += AXDecode.elements(attributes[kAXChildrenAttribute])
            }
            level = next
        }
        return nil
    }
}
