import GWCore
import Testing
@testable import Proofing

@Suite struct CaretWordTests {
    @Test func misspelledWordsArePlacedBackFromTheCaret() {
        let words = TypoFix.words([TypoFix(word: "teh", correction: "the", distanceFromEnd: 5)], in: "I saw teh cat ")
        #expect(words == [CaretWord(word: "teh", untilCaret: "teh cat ", span: TextSpan(offset: -8, length: 3))])
    }

    @Test func correctedWordsCountTheGrowthOfLaterFixes() {
        let fixes = [
            TypoFix(word: "teh", correction: "the", distanceFromEnd: 12),
            TypoFix(word: "dont", correction: "don't", distanceFromEnd: 3),
        ]
        let words = TypoFix.correctedWords(fixes, in: "teh cat dont go")
        #expect(words.map(\.word) == ["the", "don't"])
        #expect(words.map(\.untilCaret) == ["the cat don't go", "don't go"])
        #expect(words[0].span == TextSpan(offset: -16, length: 3))
    }

    @Test func correctedWordsAreEmptyWhenAWordIsGone() {
        #expect(TypoFix.correctedWords([TypoFix(word: "teh", correction: "the", distanceFromEnd: 0)], in: "abc").isEmpty)
    }

    @Test func previewStartsAtTheSentenceOfTheFirstFix() {
        let segments = TypoFix.preview([TypoFix(word: "teh", correction: "the", distanceFromEnd: 5)], in: "Hi there. I saw teh cat ")
        #expect(segments.map(\.text) == ["I saw ", "the", " cat "])
        #expect(segments.map(\.isFix) == [false, true, false])
    }

    @Test func previewMarksEveryFix() {
        let fixes = [
            TypoFix(word: "teh", correction: "the", distanceFromEnd: 12),
            TypoFix(word: "dont", correction: "don't", distanceFromEnd: 3),
        ]
        let segments = TypoFix.preview(fixes, in: "teh cat dont go")
        #expect(segments.map(\.text) == ["the", " cat ", "don't", " go"])
    }

    @Test func changedWordsBeforeTheCaret() {
        let correction = Correction(
            scope: CorrectionScope(text: "I saw teh cat", caret: 13, isSelection: false),
            edits: [TextEdit(range: 6..<9, original: "teh", replacement: "the")]
        )
        #expect(correction.changedWords == [CaretWord(word: "the", untilCaret: "the cat", span: TextSpan(offset: -7, length: 3))])
    }

    @Test func changedWordsAfterTheCaretAndDeletions() {
        let correction = Correction(
            scope: CorrectionScope(text: "I saw teh cat", caret: 5, isSelection: false),
            edits: [
                TextEdit(range: 1..<2, original: " ", replacement: ""),
                TextEdit(range: 6..<9, original: "teh", replacement: "the"),
            ]
        )
        let words = correction.changedWords
        #expect(words.count == 1)
        #expect(words.first?.untilCaret == nil)
        #expect(words.first?.span.length == 3)
        #expect((words.first?.span.offset ?? 0) > 0)
    }
}
