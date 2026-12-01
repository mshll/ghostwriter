import Testing
@testable import Inference

@Suite struct RewritingTests {
    @Test func aDraftTheModelFollowsSavesDecodesWithoutChangingTheText() async throws {
        let plain = try await ToyEngine.make().engine.rewrite(prompt: "i", draft: "", maxTokens: 12)
        let guided = try await ToyEngine.make().engine.rewrite(
            prompt: "i", draft: " saw the quick brown fox jumps over the quick brown fox jumps", maxTokens: 12
        )
        #expect(plain.text == " saw the quick brown fox jumps over the quick brown fox jumps")
        #expect(guided.text == plain.text)
        #expect(guided.tokens == 12)
        #expect(plain.decodes == 12)
        #expect(guided.decodes <= 2)
    }

    @Test func aDraftThatDiffersStillGivesTheModelsOwnText() async throws {
        let plain = try await ToyEngine.make().engine.rewrite(prompt: "i", draft: "", maxTokens: 8)
        let guided = try await ToyEngine.make().engine.rewrite(prompt: "i", draft: " saw a lazy brown fox jumps over", maxTokens: 8)
        #expect(guided.text == plain.text)
        #expect(guided.decodes < plain.decodes)
    }

    @Test func stopsAtTheEndOfText() async throws {
        let result = try await ToyEngine.make().engine.rewrite(prompt: "she said", draft: " hi. and more", maxTokens: 20)
        #expect(result.text == " hi.")
    }

    @Test func aLimitPastTheContextStillCopiesADraftThatFits() async throws {
        let plain = try await ToyEngine.make().engine.rewrite(prompt: "i", draft: "", maxTokens: 12)
        let long = try await ToyEngine.make().engine.rewrite(prompt: "i", draft: plain.text, maxTokens: 10_000)
        #expect(long.text.hasPrefix(plain.text))
    }

    @Test func realignsAfterAnEditOnTheNearestRepeat() {
        #expect(Session.realign(1, after: [9, 3], in: [1, 2, 3, 4, 5]) == 3)
        #expect(Session.realign(1, after: [2], in: [1, 2, 3]) == 2)
        #expect(Session.realign(2, after: [7], in: [1, 2, 3]) == 2)
    }
}
