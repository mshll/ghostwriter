import Foundation
@testable import Inference
import Testing

struct ScoringTests {
    @Test(arguments: ["i saw the", "i saw the ", "she said hi. i ran", "a"]) func scoringTogetherGivesTheSameAsOneByOne(prompt: String) async throws {
        let texts = [" quick", "quick brown fox", " lazy dog.", " q", " cat sat on the mat and then ran away", "", "xyz", " quick"]
        let toy = await ToyEngine.make()
        let together = try await toy.engine.logprobs(of: texts, after: prompt)
        for (text, logprob) in zip(texts, together) {
            #expect(try await ToyEngine.make().engine.score(prompt: prompt, continuation: text).logprob == logprob)
        }
        #expect(toy.context.busySequences == 0)
    }

    /// "th" ends the prompt as two letters, but "the" after them is one token, so its scoring starts a token earlier.
    @Test func eachTextIsScoredFromWhereItDiffersFromThePrompt() async throws {
        let prompt = "i saw th", texts = ["e cat", "x", "e"]
        let toy = await ToyEngine.make()
        let together = try await toy.engine.logprobs(of: texts, after: prompt)
        for (text, logprob) in zip(texts, together) {
            #expect(try await ToyEngine.make().engine.score(prompt: prompt, continuation: text).logprob == logprob)
        }
    }

    @Test func wordsOfATypoCheckShareOneDecode() async throws {
        let toy = await ToyEngine.make()
        _ = try await toy.engine.logprobs(of: [" cat ", " car ", " dog ", " fox ", " lazy "], after: "i saw the")
        #expect(toy.context.decodeSizes == [4, 5])
    }

    @Test func manyLongTextsSplitIntoSmallDecodes() async throws {
        let texts = (1...20).map { String(repeating: " the lazy dog and then", count: $0) }
        let toy = await ToyEngine.make()
        let together = try await toy.engine.logprobs(of: texts, after: "i saw")
        for (text, logprob) in zip(texts, together) {
            #expect(try await ToyEngine.make().engine.score(prompt: "i saw", continuation: text).logprob == logprob)
        }
        #expect(toy.context.decodeSizes.allSatisfy { $0 <= 100 })
        #expect(toy.context.busySequences == 0)
    }

    @Test func aTextTooLongToScoreLeavesTheOthers() async throws {
        let toy = await ToyEngine.make()
        let logprobs = try await toy.engine.logprobs(of: [" cat", String(repeating: " cat", count: 600), " dog"], after: "i saw the")
        #expect(logprobs.map { $0 == nil } == [false, true, false])
        #expect(try await toy.engine.logprobs(of: [], after: "i saw the").isEmpty)
        #expect(try await toy.engine.logprobs(of: [" cat"], after: "") == [nil])
    }
}
