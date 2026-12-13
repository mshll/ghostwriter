import ApplicationServices
import CoreGraphics
import Foundation

/// Google Docs draws its pages on a canvas. With its braille support on, the focused text area in an offscreen frame
/// mirrors the document's text and selection, and the caret Docs draws for the user is an element of its own.
final class CanvasDocument {
    private static let caretIdentifier = "kix-current-user-cursor-caret"
    private static let placeholder: Character = "\u{200B}"
    private static let minPageWidth: CGFloat = 300
    private static let searchDepth = 40

    private let webArea: AXElement
    private var caretElement: AXElement?
    private var pageElement: AXElement?

    /// Frames are listed innermost first.
    static func isMirror(frameURLs: [URL]) -> Bool {
        guard frameURLs.count > 1, let frame = frameURLs.first, let page = frameURLs.last, isDocument(page) else {
            return false
        }
        return frame.absoluteString == "about:blank" || isDocument(frame)
    }

    /// Without braille support Firefox shows the same text area holding only placeholders.
    static func isPlaceholder(_ text: String) -> Bool {
        !text.isEmpty && text.allSatisfy { $0 == placeholder }
    }

    /// The narrowest wide element around the caret is the page it is on.
    static func page(around caret: CGRect, among frames: [CGRect]) -> Int? {
        let point = CGPoint(x: caret.midX, y: caret.midY)
        return frames.indices
            .filter { frames[$0].width >= minPageWidth && frames[$0].contains(point) }
            .min { frames[$0].width < frames[$1].width }
    }

    private static func isDocument(_ url: URL) -> Bool {
        url.host() == "docs.google.com" && url.path().hasPrefix("/document/")
    }

    init(in webArea: AXElement) {
        self.webArea = webArea
    }

    /// Docs replaces the page element as the user scrolls, and may replace the caret's: both are found again then.
    func locate() throws(AXFailure) -> (caret: CGRect, page: CGRect?)? {
        if let caret = try Self.frame(of: caretElement), let page = try Self.frame(of: pageElement),
           page.contains(CGPoint(x: caret.midX, y: caret.midY)) {
            return (caret, page)
        }
        try search()
        guard let caret = try Self.frame(of: caretElement) else { return nil }
        return (caret, try Self.frame(of: pageElement))
    }

    private func search() throws(AXFailure) {
        var elements: [AXElement] = []
        var frames: [CGRect] = []
        var caret: (element: AXElement, frame: CGRect)?
        var level = AXDecode.elements(try webArea.value(kAXChildrenAttribute))
        for _ in 0..<Self.searchDepth where !level.isEmpty {
            var next: [AXElement] = []
            for element in level {
                let attributes = try element.values([
                    AXName.domIdentifier, kAXChildrenAttribute, kAXPositionAttribute, kAXSizeAttribute,
                ])
                next += AXDecode.elements(attributes[kAXChildrenAttribute])
                guard let frame = FieldReader.frame(attributes) else { continue }
                if caret == nil, AXDecode.string(attributes[AXName.domIdentifier]) == Self.caretIdentifier {
                    caret = (element, frame)
                }
                elements.append(element)
                frames.append(frame)
            }
            level = next
        }
        caretElement = caret?.element
        pageElement = caret.flatMap { Self.page(around: $0.frame, among: frames) }.map { elements[$0] }
    }

    private static func frame(of element: AXElement?) throws(AXFailure) -> CGRect? {
        guard let element else { return nil }
        do {
            return FieldReader.frame(try element.values([kAXPositionAttribute, kAXSizeAttribute]))
        } catch where error.code == .invalidUIElement {
            return nil
        }
    }
}
