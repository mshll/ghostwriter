/// Keystrokes that make edits in place, word by word, from a caret at a known offset: text and formatting
/// around the edited words stay as they are.
public enum EditStep: Sendable, Hashable {
    /// Arrow keys: negative to the left.
    case moveCaret(Int)
    case selectBackward(Int)
    /// Replaces the selection, if any.
    case insert(String)
    case deleteBackward
}

public enum EditPlan {
    /// Edits run from the last to the first, so the offsets of the ones still to come do not move. The caret
    /// ends where it was in the text, after any edit that contained it, or at `endingAt` in the edited text.
    public static func steps(for edits: [TextEdit], caret: Int, endingAt: Int? = nil) -> [EditStep] {
        var steps: [EditStep] = []
        var position = caret
        for edit in edits.reversed() {
            append(.moveCaret(edit.range.upperBound - position), to: &steps)
            if !edit.range.isEmpty { steps.append(.selectBackward(edit.range.count)) }
            if edit.replacement.isEmpty {
                if !edit.range.isEmpty { steps.append(.deleteBackward) }
            } else {
                steps.append(.insert(edit.replacement))
            }
            position = edit.range.lowerBound + edit.replacement.count
        }
        append(.moveCaret((endingAt ?? finalCaret(for: edits, caret: caret)) - position), to: &steps)
        return steps
    }

    static func finalCaret(for edits: [TextEdit], caret: Int) -> Int {
        var shift = 0
        for edit in edits {
            if edit.range.upperBound <= caret {
                shift += edit.replacement.count - edit.range.count
            } else if edit.range.lowerBound < caret {
                return edit.range.lowerBound + shift + edit.replacement.count
            }
        }
        return caret + shift
    }

    private static func append(_ step: EditStep, to steps: inout [EditStep]) {
        if case .moveCaret(0) = step { return }
        steps.append(step)
    }
}
