/// An input method's composition as the keys show it, for apps that do not report it through Accessibility
/// (Chrome). A typed key starts one and Return commits it. Input methods that pick a candidate with Space or a
/// digit commit on any key but a letter. It also ends when the field shows the text from before it again: the
/// user deleted or cancelled it.
public struct KeyComposition: Equatable, Sendable {
    public private(set) var isActive = false
    private var startText: String?
    private var shown = false

    public init() {}

    /// `textBefore` is the field's text before the caret as last read, before this key lands.
    public mutating func typed(_ characters: String, textBefore: String?, commitsOnSpace: Bool) {
        if isActive {
            if commitsOnSpace, !Self.composes(characters) { end() }
            return
        }
        // With nothing composed, a space is typed as is, and so are digits and punctuation where a candidate is
        // picked with them.
        guard characters != " ", !commitsOnSpace || Self.composes(characters) else { return }
        isActive = true
        startText = textBefore
        shown = false
    }

    public mutating func committed() {
        end()
    }

    /// A read of the same field. The text from before the composition counts only after the field showed
    /// something else, since the first read after a key can come before the app shows it.
    public mutating func read(textBefore: String) {
        guard isActive else { return }
        if textBefore != startText {
            shown = true
        } else if shown {
            end()
        }
    }

    public mutating func end() {
        isActive = false
        startText = nil
        shown = false
    }

    /// Letters spell pinyin, and an apostrophe splits its syllables (xi'an).
    private static func composes(_ characters: String) -> Bool {
        !characters.isEmpty && characters.allSatisfy { $0.isLetter || $0 == "'" }
    }
}
