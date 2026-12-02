/// An `EditPlan` step with where it lands in the text as it is at that moment: offsets from the start of the
/// scope, in grapheme clusters for arrow keys and in UTF-16 units for Accessibility, and the text a selection
/// should hold.
public enum PlacedStep: Sendable, Hashable {
    case moveCaret(by: Int, toUTF16: Int)
    case select(count: Int, utf16: Range<Int>, expected: String)
    /// `caretUTF16`: where the caret is once the app has made the change.
    case insert(String, caretUTF16: Int)
    case deleteBackward(caretUTF16: Int)
}

public enum EditPlayback {
    public static func place(_ steps: [EditStep], in text: String, caret: Int) -> [PlacedStep] {
        var characters = Array(text)
        var position = caret
        var selection = 0
        func utf16(_ offset: Int) -> Int { characters[..<offset].reduce(0) { $0 + $1.utf16.count } }
        return steps.map { step in
            switch step {
            case .moveCaret(let offset):
                position += offset
                selection = 0
                return .moveCaret(by: offset, toUTF16: utf16(position))
            case .selectBackward(let count):
                selection = count
                let start = position - count
                return .select(count: count, utf16: utf16(start)..<utf16(position), expected: String(characters[start..<position]))
            case .insert(let replacement):
                characters.replaceSubrange((position - selection)..<position, with: Array(replacement))
                position += replacement.count - selection
                selection = 0
                return .insert(replacement, caretUTF16: utf16(position))
            case .deleteBackward:
                let count = max(selection, 1)
                characters.removeSubrange((position - count)..<position)
                position -= count
                selection = 0
                return .deleteBackward(caretUTF16: utf16(position))
            }
        }
    }

    /// UTF-16 length of `text` up to `offset` grapheme clusters.
    public static func utf16Offset(_ offset: Int, in text: String) -> Int {
        text.prefix(offset).utf16.count
    }
}
