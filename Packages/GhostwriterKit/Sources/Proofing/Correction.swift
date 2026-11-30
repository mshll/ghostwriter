/// Edits made in a scope, kept so the same trigger can take them back while the text is still as they left it.
public struct Correction: Sendable, Hashable {
    public var scope: CorrectionScope
    public var edits: [TextEdit]

    public init(scope: CorrectionScope, edits: [TextEdit]) {
        self.scope = scope
        self.edits = edits
    }

    public var corrected: String { TextEdit.apply(edits, to: scope.text) }

    public var caretAfter: Int { EditPlan.finalCaret(for: edits, caret: scope.caret) }

    /// The keystrokes that restore the text as written, from the corrected text and the caret after it; nil once
    /// the text around the caret has changed.
    public func undo(textBefore: String, textAfter: String, selectedText: String) -> (steps: [EditStep], text: String, caret: Int)? {
        let corrected = corrected
        let characters = Array(corrected)
        let head = String(characters[..<caretAfter])
        let tail = String(characters[caretAfter...])
        guard selectedText.isEmpty, textBefore.hasSuffix(head), textAfter.hasPrefix(tail) else { return nil }
        return (EditPlan.steps(for: TextEdit.inverted(edits), caret: caretAfter, endingAt: scope.caret), corrected, caretAfter)
    }
}
