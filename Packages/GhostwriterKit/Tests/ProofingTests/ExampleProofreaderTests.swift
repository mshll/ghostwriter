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
        #expect(ExampleProofreader.covers("fr-CA"))
        #expect(ExampleProofreader.covers("es_MX"))
        #expect(!ExampleProofreader.covers("ja"))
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

    @Test func aTextThatContinuesASentenceKeepsItsFirstLetterLowercase() async throws {
        let proofreader = try #require(ExampleProofreader(language: "en"))
        let capitalized: ExampleProofreader.Rewrite = { _, draft, _ in draft == " dont know why." ? " Don't know why." : " I'm sure." }
        #expect(try await proofreader.correct("dont know why.", continuesSentence: true, rewrite: capitalized) == "don't know why.")
        #expect(try await proofreader.correct("dont know why.", rewrite: capitalized) == "Don't know why.")
        #expect(try await proofreader.correct("i'm sure.", continuesSentence: true, rewrite: capitalized) == "I'm sure.")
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
}
