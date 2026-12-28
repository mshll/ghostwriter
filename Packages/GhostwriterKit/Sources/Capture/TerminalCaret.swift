import CoreGraphics
import GWCore

/// Places the caret of a terminal that moves its reported cursor some time after its text changes. Until the cursor had
/// time to follow, the caret comes from the last settled one and the cells typed or deleted since.
public struct TerminalCaret {
    private var anchor: (field: FieldID, text: String, caret: CGRect, frame: CGRect)?

    public init() {}

    public mutating func forget() {
        anchor = nil
    }

    /// `isSettled` says that the last key is long enough ago for the reported cursor to be right.
    public mutating func place(_ snapshot: FieldSnapshot, isSettled: Bool) -> CGRect {
        let reported = snapshot.caretRect
        let expected = expected(in: snapshot)
        if let expected, !isSettled || abs(expected.minX - reported.minX) <= 1 { return expected }
        if isSettled { anchor = (snapshot.id, snapshot.textBefore, reported, snapshot.fieldFrame) }
        return reported
    }

    private func expected(in snapshot: FieldSnapshot) -> CGRect? {
        let text = snapshot.textBefore
        guard let anchor, anchor.field == snapshot.id, let width = snapshot.cellWidth,
              anchor.caret.minY == snapshot.caretRect.minY, anchor.caret.height == snapshot.caretRect.height,
              // The left edge is set in by cells, so it shifts a little when the reported cell size does.
              abs(anchor.frame.minX - snapshot.fieldFrame.minX) < width, abs(anchor.frame.maxX - snapshot.fieldFrame.maxX) < 1
        else { return nil }
        let isLonger = text.hasPrefix(anchor.text)
        guard isLonger || anchor.text.hasPrefix(text) else { return nil }
        let change = isLonger ? text.dropFirst(anchor.text.count) : anchor.text.dropFirst(text.count)
        guard !change.contains(where: \.isNewline) else { return nil }
        let distance = CGFloat(TerminalAgentPrompt.columns(String(change))) * width
        let caret = anchor.caret.offsetBy(dx: isLonger ? distance : -distance, dy: 0)
        // The agent wraps the draft near the edges, and only the terminal knows where.
        guard caret.minX >= snapshot.fieldFrame.minX, caret.minX < snapshot.fieldFrame.maxX - 3 * width else { return nil }
        return caret
    }
}
