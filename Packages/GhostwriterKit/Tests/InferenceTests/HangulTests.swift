import GWCore
import Testing
@testable import Inference

@Suite struct HangulTests {
    @Test func splitsSyllablesIntoTheirKeys() {
        #expect(Hangul.keys(of: "들") == ["ㄷ", "ㅡ", "ㄹ"])
        #expect(Hangul.keys(of: "와") == ["ㅇ", "ㅗ", "ㅏ"])
        #expect(Hangul.keys(of: "닭") == ["ㄷ", "ㅏ", "ㄹ", "ㄱ"])
        #expect(Hangul.keys(of: "까") == ["ㄲ", "ㅏ"])
    }

    @Test func splitsLoneLetters() {
        #expect(Hangul.keys(of: "ㄷ") == ["ㄷ"])
        #expect(Hangul.keys(of: "ㅘ") == ["ㅗ", "ㅏ"])
    }

    @Test func otherScriptsHaveNoKeys() {
        #expect(Hangul.keys(of: "d") == nil)
        #expect(Hangul.keys(of: "語") == nil)
        #expect(!Hangul.isComposable(" "))
    }

    @Test func tellsLoneLettersFromSyllables() {
        #expect(Hangul.isJamo("ㄷ"))
        #expect(!Hangul.isJamo("드"))
        #expect(Hangul.isComposable("드"))
    }

    @Test func aLetterComposesIntoItsSyllable() {
        #expect(Hangul.canCompose("ㄷ", into: "드립니다"))
        #expect(!Hangul.canCompose("ㄷ", into: "가"))
    }

    @Test func aFinalConsonantCanStartTheNextSyllable() {
        #expect(Hangul.canCompose("들", into: "드립니다"))
        #expect(Hangul.canCompose("닭", into: "달걀"))
        #expect(!Hangul.canCompose("들", into: "드디어"))
    }

    @Test func aSyllableCanStillGrow() {
        #expect(Hangul.canCompose("오", into: "와요"))
        #expect(Hangul.canCompose("다", into: "닭"))
        #expect(!Hangul.canCompose("와", into: "오"))
    }

    @Test func otherScriptsNeverCompose() {
        #expect(!Hangul.canCompose("ㄷ", into: "d"))
        #expect(!Hangul.canCompose("d", into: "드"))
    }
}

@Suite struct ShownSuggestionAdvanceTests {
    private func advance(_ candidate: String, by typed: String) -> ShownSuggestion.Advance? {
        ShownSuggestion.advance(Phrase(candidate), by: typed)
    }

    @Test func latinTextAdvancesByPrefix() {
        #expect(advance(" to take", by: " to") == .init(composing: nil, rest: " take"))
        #expect(advance(" to take", by: " tx") == nil)
    }

    @Test func aLoneLetterAdvancesPastItsSyllable() {
        #expect(advance("드립니다.", by: "ㄷ") == .init(composing: "드", rest: "립니다."))
    }

    @Test func aFinalConsonantThatStartsTheNextSyllableKeepsTheCandidate() {
        #expect(advance("드립니다.", by: "들") == .init(composing: "드", rest: "립니다."))
    }

    @Test func theLastSyllableIsComposingEvenWhenItMatches() {
        #expect(advance("드립니다.", by: "드리") == .init(composing: "립", rest: "니다."))
        #expect(advance("드립니다.", by: "드립") == .init(composing: "립", rest: "니다."))
    }

    @Test func settledSyllablesMustMatch() {
        #expect(advance("드립니다.", by: "들리") == nil)
        #expect(advance("드립니다.", by: "드라") == nil)
    }

    @Test func typingTheWholeCandidateLeavesNothing() {
        #expect(advance("드립", by: "드립") == nil)
    }

    @Test func typographicQuotesStillMatchBeforeHangul() {
        #expect(advance("\u{2019}드립", by: "'ㄷ") == .init(composing: "드", rest: "립"))
    }
}
