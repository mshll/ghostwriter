import Testing
@testable import Inference

@Suite struct ShownSuggestionTests {
    @Test func typingTheWordReleasesTabWhenOnlyPunctuationRemains() {
        #expect(ShownSuggestion.advance("ready.", by: "ready") == nil)
        #expect(ShownSuggestion.advance("تم، ", by: "تم") == nil)
        #expect(ShownSuggestion.advance("ready, thanks", by: "ready")?.rest == ", thanks")
        #expect(ShownSuggestion.advance("ready!", by: "read")?.rest == "y!")
        #expect(ShownSuggestion.advance("ready.", by: "ready", isDraft: true)?.rest == ".")
        #expect(ShownSuggestion.advance("드립니다.", by: "드립니ㄷ")?.composing == "다")
    }

    @Test func acceptingWhatShowsRevealsTheNextWord() throws {
        let phrase = Phrase(" to take a look", unsureStarts: [8, 10])
        #expect(phrase.shown == " to take")
        let next = try #require(ShownSuggestion.advance(phrase, by: " to take")?.rest)
        #expect(next.shown == " a")
        #expect(ShownSuggestion.advance(next, by: " a")?.rest == " look")
    }

    @Test func punctuationNeverShowsAlone() {
        let phrase = Phrase(", and then", unsureStarts: [1, 5])
        #expect(phrase.shown == ", and")
    }

    @Test func onlyWhatShowsHasToAgree() {
        let shown = Phrase(" to take a look", unsureStarts: [8])
        #expect(ShownSuggestion.merge(shown: [shown], drawn: true, update: [" to take care"]).first == " to take care")
        let shorter = Phrase(" to take care", unsureStarts: [3])
        #expect(ShownSuggestion.merge(shown: [shown], drawn: true, update: [shorter]).first == shown)
    }

    @Test func showsTheUpdateWhenNothingShows() {
        #expect(ShownSuggestion.merge(shown: [], drawn: false, update: [" to take", " to have"]) == [" to take", " to have"])
    }

    @Test func aLongerCandidateGrowsTheShownText() {
        let merged = ShownSuggestion.merge(shown: [" to take"], drawn: true, update: [" to have a", " to take a look"])
        #expect(merged == [" to take a look", " to have a", " to take"])
    }

    @Test func keepsTheShownTextWhileTheUserTypes() {
        let merged = ShownSuggestion.merge(shown: [" to take a"], drawn: true, update: [" to have a look"])
        #expect(merged == [" to take a", " to have a look"])
    }

    @Test func anUpdateReplacesTextNotDrawnYet() {
        let merged = ShownSuggestion.merge(shown: [" to take a", " to take"], drawn: false, update: [" to have a look"])
        #expect(merged == [" to have a look"])
    }

    @Test func aDisagreeingAnswerKeepsTheDrawnText() {
        let merged = ShownSuggestion.merge(shown: [" to take a"], drawn: true, update: [" to have a look", " to make"])
        #expect(merged == [" to take a", " to have a look", " to make"])
    }

    @Test func anExtendingAnswerGrowsTheDrawnText() {
        let merged = ShownSuggestion.merge(shown: [" to take a"], drawn: true, update: [" to have a look", " to take a look"])
        #expect(merged == [" to take a look", " to have a look", " to take a"])
    }

    @Test func aShorterAnswerKeepsTheDrawnText() {
        #expect(ShownSuggestion.merge(shown: [" to take a"], drawn: true, update: [" to take"]) == [" to take a", " to take"])
    }

    @Test func typographicQuotesStillExtend() {
        let merged = ShownSuggestion.merge(shown: [" don't"], drawn: true, update: [" don\u{2019}t know"])
        #expect(merged.first == " don\u{2019}t know")
    }
}
