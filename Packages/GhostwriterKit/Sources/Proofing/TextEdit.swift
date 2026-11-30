/// A replacement of whole words in a text. `range` counts grapheme clusters in the text the edit applies to.
public struct TextEdit: Sendable, Hashable {
    public var range: Range<Int>
    public var original: String
    public var replacement: String

    public init(range: Range<Int>, original: String, replacement: String) {
        self.range = range
        self.original = original
        self.replacement = replacement
    }

    /// The changes from `original` to `corrected`, word by word, in order. Punctuation stays with its word, and
    /// changed words with only spaces between them form one edit.
    public static func edits(from original: String, to corrected: String) -> [TextEdit] {
        let old = tokens(original)
        let new = tokens(corrected)
        var removed = Set<Int>()
        var inserted = Set<Int>()
        for change in new.difference(from: old) {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): inserted.insert(offset)
            }
        }
        var edits: [TextEdit] = []
        var i = 0
        var j = 0
        var position = 0
        while i < old.count || j < new.count {
            if i < old.count, j < new.count, !removed.contains(i), !inserted.contains(j) {
                position += old[i].count
                i += 1
                j += 1
                continue
            }
            let start = position
            var oldText = ""
            var newText = ""
            while true {
                if i < old.count, removed.contains(i) {
                    oldText += old[i]
                    i += 1
                } else if j < new.count, inserted.contains(j) {
                    newText += new[j]
                    j += 1
                } else if i + 1 < old.count, j + 1 < new.count, old[i] == new[j], old[i].allSatisfy({ $0 == " " || $0 == "\t" }),
                          removed.contains(i + 1) || inserted.contains(j + 1) {
                    oldText += old[i]
                    newText += new[j]
                    i += 1
                    j += 1
                } else {
                    break
                }
            }
            guard !oldText.isEmpty || !newText.isEmpty else { break }
            position += oldText.count
            edits.append(TextEdit(range: start..<position, original: oldText, replacement: newText))
        }
        return anchored(edits, in: Array(original))
    }

    /// An edit that only adds words takes in the word before it, or after it at the start, so a selection can
    /// be checked against the text it replaces.
    static func anchored(_ edits: [TextEdit], in text: [Character]) -> [TextEdit] {
        var result: [TextEdit] = []
        for (index, edit) in edits.enumerated() {
            guard edit.range.isEmpty, !text.isEmpty else {
                result.append(edit)
                continue
            }
            var start = edit.range.lowerBound
            var end = edit.range.upperBound
            if start > 0 {
                while start > 0, text[start - 1].isWhitespace { start -= 1 }
                while start > 0, !text[start - 1].isWhitespace { start -= 1 }
            } else {
                while end < text.count, text[end].isWhitespace { end += 1 }
                while end < text.count, !text[end].isWhitespace { end += 1 }
            }
            let overlapsPrevious = result.last.map { $0.range.upperBound > start } ?? false
            let overlapsNext = edits.indices.contains(index + 1) && edits[index + 1].range.lowerBound < end
            guard !overlapsPrevious, !overlapsNext else {
                result.append(edit)
                continue
            }
            let before = String(text[start..<edit.range.lowerBound])
            let after = String(text[edit.range.upperBound..<end])
            result.append(TextEdit(range: start..<end, original: before + after, replacement: before + edit.replacement + after))
        }
        return result
    }

    /// `text` with `edits` made; the edits are in order, do not overlap, and their ranges count in `text`.
    public static func apply(_ edits: [TextEdit], to text: String) -> String {
        var characters = Array(text)
        for edit in edits.reversed() {
            characters.replaceSubrange(edit.range, with: Array(edit.replacement))
        }
        return String(characters)
    }

    /// The edits that turn the result of `edits` back into the text they applied to.
    public static func inverted(_ edits: [TextEdit]) -> [TextEdit] {
        var shift = 0
        return edits.map { edit in
            let start = edit.range.lowerBound + shift
            shift += edit.replacement.count - edit.original.count
            return TextEdit(range: start..<(start + edit.replacement.count), original: edit.replacement, replacement: edit.original)
        }
    }

    static func tokens(_ text: String) -> [String] {
        var result: [String] = []
        var current = ""
        for character in text {
            if let last = current.last, last.isWhitespace != character.isWhitespace {
                result.append(current)
                current = ""
            }
            current.append(character)
        }
        if !current.isEmpty { result.append(current) }
        return result
    }
}
