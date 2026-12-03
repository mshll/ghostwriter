import Foundation
import GWCore

/// A word placed relative to the caret, so it can be marked on screen.
public struct CaretWord: Sendable, Hashable {
    public var word: String
    /// From the word's start to the caret, when the word ends at or before the caret.
    public var untilCaret: String?
    public var span: TextSpan

    public init(word: String, untilCaret: String?, span: TextSpan) {
        self.word = word
        self.untilCaret = untilCaret
        self.span = span
    }

    /// `word` starts `untilCaret` before the caret.
    init(word: String, endingBeforeCaret untilCaret: String) {
        self.init(word: word, untilCaret: untilCaret, span: TextSpan(offset: -untilCaret.utf16.count, length: word.utf16.count))
    }
}

extension TypoFix {
    /// The misspelled words, as they stand in `textBefore`.
    public static func words(_ fixes: [TypoFix], in textBefore: String) -> [CaretWord] {
        fixes.map { CaretWord(word: $0.word, endingBeforeCaret: String(textBefore.suffix($0.distanceFromEnd + $0.word.count))) }
    }

    /// The corrections, as they stand once `fixes` are applied to `textBefore`.
    public static func correctedWords(_ fixes: [TypoFix], in textBefore: String) -> [CaretWord] {
        guard let tail = tail(of: textBefore, applying: fixes) else { return [] }
        let corrected = String(textBefore.dropLast(tail.original.count)) + tail.corrected
        return fixes.map { fix in
            let growthAfter = fixes.filter { $0.distanceFromEnd < fix.distanceFromEnd }
                .reduce(0) { $0 + $1.correction.count - $1.word.count }
            let distance = fix.distanceFromEnd + growthAfter
            return CaretWord(word: fix.correction, endingBeforeCaret: String(corrected.suffix(distance + fix.correction.count)))
        }
    }
}

extension Correction {
    /// The replaced words in the corrected text, without the spaces around them; deletions have none.
    public var changedWords: [CaretWord] {
        let corrected = Array(corrected)
        let caret = caretAfter
        var growth = 0
        var words: [CaretWord] = []
        for edit in edits {
            defer { growth += edit.replacement.count - edit.range.count }
            let leading = edit.replacement.prefix(while: \.isWhitespace).count
            let word = edit.replacement.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !word.isEmpty else { continue }
            let start = edit.range.lowerBound + growth + leading
            let end = start + word.count
            if end <= caret {
                words.append(CaretWord(word: word, endingBeforeCaret: String(corrected[start..<caret])))
            } else {
                let offset = start >= caret
                    ? String(corrected[caret..<start]).utf16.count
                    : -String(corrected[start..<caret]).utf16.count
                words.append(CaretWord(word: word, untilCaret: nil, span: TextSpan(offset: offset, length: word.utf16.count)))
            }
        }
        return words
    }
}

extension TypoFix {
    /// The sentence that holds the first fix, through the end of `textBefore`, with every fix applied and marked.
    public static func preview(_ fixes: [TypoFix], in textBefore: String) -> [(text: String, isFix: Bool)] {
        let characters = Array(textBefore)
        let placed = fixes.map { (start: characters.count - $0.distanceFromEnd - $0.word.count, fix: $0) }.sorted { $0.start < $1.start }
        guard let first = placed.first, first.start >= 0 else { return [] }
        var start = first.start
        while start > 0, !".!?\n".contains(characters[start - 1]) { start -= 1 }
        while start < first.start, characters[start].isWhitespace { start += 1 }
        var segments: [(text: String, isFix: Bool)] = []
        var position = start
        for (fixStart, fix) in placed where fixStart >= position {
            if fixStart > position { segments.append((String(characters[position..<fixStart]), false)) }
            segments.append((fix.correction, true))
            position = fixStart + fix.word.count
        }
        if position < characters.count { segments.append((String(characters[position...]), false)) }
        return segments
    }
}
