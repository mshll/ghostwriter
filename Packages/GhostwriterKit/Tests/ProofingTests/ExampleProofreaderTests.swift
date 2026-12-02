import Synchronization
import Testing
@testable import Proofing

@Suite struct ExampleProofreaderTests {
    @Test func onlyLanguagesWithExamplesGetOne() {
        #expect(ExampleProofreader(language: "en") != nil)
        #expect(ExampleProofreader(language: "ar") != nil)
        #expect(ExampleProofreader(language: "ja") == nil)
        #expect(ExampleProofreader(language: nil) == nil)
        #expect(ExampleProofreader(language: "en-GB")?.language == "en")
        #expect(ExampleProofreader(language: "es_MX")?.language == "es")
    }

    @Test func examplesStayInTheTextsLanguage() {
        let prompt = ExampleProofreader.prefix(language: "fr")
        #expect(prompt.contains("documant"))
        #expect(!prompt.contains("becuase"))
    }

    @Test func correctsEachLineAndKeepsTheLayout() async throws {
        let calls = Mutex<[(prompt: String, draft: String)]>([])
        let corrected = try await #require(ExampleProofreader(language: "en")).correct("  teh cat\n\nsat down \n42") { prompt, draft, _ in
            calls.withLock { $0.append((prompt, draft)) }
            return draft == " teh cat" ? " the cat" : draft
        }
        #expect(corrected == "  the cat\n\nsat down \n42")
        let made = calls.withLock { $0 }
        #expect(made.map(\.draft) == [" teh cat", " sat down"])
        #expect(made.allSatisfy { $0.prompt.hasSuffix("Text: \($0.draft.dropFirst())\nFixed:") })
    }

    @Test func aLineCutOrTranslatedStaysAsWritten() async throws {
        let proofreader = try #require(ExampleProofreader(language: "en"))
        let line = "We met on monday and talked about the budget for next year."
        for output in ["", " We met.", " Nos vimos el lunes y hablamos del presupuesto."] {
            #expect(try await proofreader.correct(line) { _, _, _ in output } == line)
        }
        #expect(try await proofreader.correct(line) { _, _, _ in " We met on Monday and talked about the budget for next year." }
            == "We met on Monday and talked about the budget for next year.")
    }

    @Test func aTextMidSentenceIsRewrittenAfterTheSentenceStart() async throws {
        let proofreader = try #require(ExampleProofreader(language: "en"))
        let calls = Mutex<[(prompt: String, draft: String)]>([])
        let corrected = try await proofreader.correct("dont know why.\nok then", sentenceStart: "I really ") { prompt, draft, _ in
            calls.withLock { $0.append((prompt, draft)) }
            return draft.replacingOccurrences(of: "dont", with: "don't")
        }
        #expect(corrected == "don't know why.\nok then")
        let made = calls.withLock { $0 }
        #expect(made.count == 2)
        #expect(made[0].prompt.hasSuffix("Text: I really dont know why.\nFixed: I really"))
        #expect(made[0].draft == " dont know why.")
        #expect(made[1].prompt.hasSuffix("Text: ok then\nFixed:"))
        #expect(made[1].draft == " ok then")
    }

    @Test func aSelectionStartingMidWordContinuesTheWord() async throws {
        let prompts = Mutex<[String]>([])
        _ = try await #require(ExampleProofreader(language: "en")).correct("lly good", sentenceStart: "It is rea") { prompt, draft, _ in
            prompts.withLock { $0.append(prompt + draft) }
            return draft
        }
        #expect(prompts.withLock { $0 } == [ExampleProofreader.prefix(language: "en") + "Text: It is really good\nFixed: It is really good"])
    }

    @Test func aLongLineIsRewrittenAFewSentencesAtATime() async throws {
        let sentence = String(repeating: "We met on monday to talk. ", count: 6)  // 156 characters
        let line = sentence + sentence + sentence + "Bye"
        let drafts = Mutex<[String]>([])
        let corrected = try await #require(ExampleProofreader(language: "en")).correct(line) { _, draft, _ in
            drafts.withLock { $0.append(draft) }
            return draft.replacingOccurrences(of: "monday", with: "Monday")
        }
        #expect(corrected == line.replacingOccurrences(of: "monday", with: "Monday"))
        let made = drafts.withLock { $0 }
        #expect(made.count > 1)
        #expect(made.allSatisfy { $0.count <= ExampleProofreader.chunkLimit + 1 })
    }

    @Test func applesModelProposesWhereAvailableExceptInArabic() throws {
        let arabic = try #require(ExampleProofreader(language: "ar"))
        let french = try #require(ExampleProofreader(language: "fr-CA"))
        #expect(FixProposer(language: "fr-CA", suggestionModelReady: true, appleModelAvailable: true) == .apple)
        #expect(FixProposer(language: "ar", suggestionModelReady: true, appleModelAvailable: true) == .suggestionModel(arabic))
        #expect(FixProposer(language: "ja", suggestionModelReady: true, appleModelAvailable: true) == .apple)
        #expect(FixProposer(language: "ar", suggestionModelReady: false, appleModelAvailable: true) == .apple)
        #expect(FixProposer(language: "fr-CA", suggestionModelReady: true, appleModelAvailable: false) == .suggestionModel(french))
        #expect(FixProposer(language: "ja", suggestionModelReady: true, appleModelAvailable: false) == FixProposer.none)
        #expect(FixProposer(language: nil, suggestionModelReady: false, appleModelAvailable: false) == FixProposer.none)
        #expect(FixProposer(language: "ar", suggestionModelReady: true, appleModelAvailable: true).runsOnTheScoringModel)
        #expect(!FixProposer(language: "en", suggestionModelReady: true, appleModelAvailable: true).runsOnTheScoringModel)
    }
}
