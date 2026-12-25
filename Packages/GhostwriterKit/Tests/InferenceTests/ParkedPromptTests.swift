import Foundation
@testable import Inference
import Testing

struct ParkedPromptTests {
    private static let context = String(repeating: "she ran and then a red car sat on the lazy dog and ", count: 6)
    private static let typed = context + "i saw the "

    private struct Bench {
        let context: FakeContext
        let session: Session
        let language = ToyLanguage()
        let abort = AbortSignal()

        init(contextSize: Int = 4096) {
            context = FakeContext(language: language, contextSize: contextSize, tracksCells: true)
            session = Session(
                vocabulary: language.vocabulary(), context: context, maxBeams: CompletionEngine.maxBeams,
                sequences: CompletionEngine.sequenceCount, rowSlots: BeamSearch.parkLimit
            )
        }

        func tokens(_ text: String) -> [Int32] { language.tokenize(text, addSpecial: true) }

        func suggest(_ text: String) throws {
            while try !session.prefillChunk(tokens(text), abort: abort) {}
        }

        func stage(_ text: String, chunks: Int = .max) throws {
            var left = chunks
            while left > 0, case .working = try session.stageChunk(tokens(text), limit: 16, abort: abort) { left -= 1 }
        }

        func score(_ prompt: String = "she said") throws {
            _ = try session.scores(prompt: prompt, continuations: [" hi."], abort: abort)
        }

        func decoded(by work: () throws -> Void) rethrows -> Int {
            let before = context.decodedTokens
            try work()
            return context.decodedTokens - before
        }

        var cached: [Int32] { context.sequences[Session.baseSequence] ?? [] }

        func holds(_ text: String) -> Bool { context.sequences.values.contains(tokens(text)) }
    }

    @Test(arguments: [
        typed, typed + "q", typed + "lazy ", context + "i saw ", context + "the", String(context.dropLast(140)) + "a ", "i saw the ",
    ])
    func suggestionsAfterOneShotRunsMatchAFreshDecode(next: String) async throws {
        let toy = await ToyEngine.make(tracksCells: true)
        _ = await toy.settle(.toy(Self.typed))
        _ = try await toy.engine.rewrite(prompt: "i", draft: " saw the cat", maxTokens: 6)
        _ = try await toy.engine.score(prompt: "she said", continuation: " hi.")
        _ = try await toy.engine.complete(.toy(Self.context + "a cat "))
        let result = try #require(await toy.settle(.toy(next)).last { $0.isFinal })
        let fresh = try #require(await ToyEngine.make().settle(.toy(next)).last { $0.isFinal })
        #expect(result.candidates == fresh.candidates)
        #expect(toy.context.usedCells != nil)
        #expect(toy.context.decodesWithGaps == 0)
    }

    @Test(arguments: [0, 20, 140, 280]) func aRequestThatCutsThePromptBackDecodesOnlyWhatChanged(cut: Int) throws {
        let bench = Bench()
        try bench.suggest(Self.typed)
        try bench.score()
        try bench.score(Self.typed + "cat")
        let next = Self.typed.dropLast(cut) + "a cat "
        let decoded = try bench.decoded { try bench.suggest(String(next)) }
        #expect(decoded <= 6)
        #expect(bench.cached == bench.tokens(String(next)))
        #expect(bench.context.decodesWithGaps == 0)
    }

    @Test func aCancelledOneShotRunStillGivesThePromptBack() async throws {
        let toy = await ToyEngine.make()
        _ = await toy.settle(.toy(Self.typed))
        let run = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await toy.engine.score(prompt: "she said", continuation: " hi.")
        }
        await #expect(throws: CancellationError.self) { try await run.value }
        let before = toy.context.decodedTokens
        _ = await toy.settle(.toy(Self.typed))
        #expect(toy.context.decodedTokens - before < 60)
    }

    @Test func checkingTheLastWordDecodesItsPromptOnce() throws {
        let bench = Bench()
        try bench.suggest(Self.typed + "lazy ")
        try bench.score(Self.context + "i saw the")
        #expect(try bench.decoded { try bench.score(Self.context + "i saw the") } == 1)
    }

    @Test func thePromptIsParkedOnlyUntilTheNextRequestOrStaging() throws {
        let uses: [(Bench) throws -> Void] = [
            { try $0.suggest(Self.typed + "cat") }, { try $0.suggest("a cat") }, { try $0.stage("she said hi. a cat") },
            { $0.session.clearCache() },
        ]
        for use in uses {
            let bench = Bench()
            try bench.suggest(Self.typed)
            let free = bench.session.freeSequenceCount
            try bench.score("she said hi. a cat")
            try bench.score("she said hi. a cat sat")
            #expect(bench.holds(Self.typed))
            try use(bench)
            #expect(!bench.holds(Self.typed))
            #expect(bench.session.freeSequenceCount == free)
        }
    }

    @Test func whatAOneShotRunReadIsNeverParked() throws {
        let bench = Bench()
        try bench.score(Self.context)
        try bench.score("a cat")
        #expect(bench.context.busySequences == 0)
        #expect(bench.cached == bench.tokens("a cat"))
    }

    @Test func aStagedPromptAndTheParkedOneBothOutliveAOneShotRun() throws {
        let next = "a red car and " + Self.context
        for request in [next, Self.typed] {
            let bench = Bench()
            try bench.suggest(Self.typed)
            try bench.stage(next)
            try bench.score()
            #expect(try bench.decoded { try bench.suggest(request) } <= 1)
            #expect(bench.cached == bench.tokens(request))
        }
    }

    @Test func stagingAfterAOneShotRunStartsFromTheParkedPromptAndKeepsItForTyping() throws {
        let bench = Bench()
        try bench.suggest(Self.typed)
        try bench.score()
        #expect(try bench.decoded { try bench.stage(Self.context + "a cat") } <= 4)
        #expect(try bench.decoded { try bench.suggest(Self.typed + "lazy ") } <= 3)
        #expect(bench.context.decodesWithGaps == 0)
    }

    /// The prompt sits behind free cells after a staging replaced the first one, so other work runs into it.
    @Test func aLongOneShotRunDoesNotOverwriteTheParkedPrompt() throws {
        let bench = Bench()
        try bench.suggest("a cat " + Self.context)
        try bench.stage(Self.typed)
        try bench.suggest(Self.typed)
        try bench.score("the fox ran " + Self.context + Self.context)
        try bench.suggest(String(Self.typed.dropLast(200)) + "a cat ")
        #expect(bench.context.decodesWithGaps == 0)
    }

    // Serialized and yielding, or its cases take every test thread and tests with timeouts fail.
    @Test(.serialized, arguments: [560, 600, 640, 665, 689, 690, 700, 710, 730, 760, 1300], [0, 80])
    func parkedAndStagedPromptsLeaveRoomToGenerate(size: Int, words: Int) async throws {
        for chunks in [1, .max] {
            let bench = Bench(contextSize: size)
            let next = Self.context + String(repeating: "a cat sat on the lazy dog and then the fox ", count: 5)
            func hasRoom() throws -> Bool { try bench.context.busySequences == 0 || #require(bench.context.usedCells) + 512 <= size }
            try bench.suggest(Self.typed)
            try bench.stage(next, chunks: chunks)
            for prompt in [String(repeating: "fox ", count: words) + "she said", next + "she said", "she said"] {
                await Task.yield()
                try bench.score(prompt)
                #expect(try hasRoom())
                try bench.suggest(Self.typed)
                #expect(bench.cached == bench.tokens(Self.typed))
                #expect(try hasRoom())
                try bench.stage(next, chunks: chunks)
                #expect(try hasRoom())
            }
            try bench.suggest(Self.typed + "lazy dog")
            #expect(try hasRoom())
        }
    }

    @Test func aRewriteThatNeedsTheRoomDropsTheParkedPrompt() throws {
        let bench = Bench(contextSize: 900)
        try bench.suggest(Self.typed)
        _ = try bench.session.rewrite(prompt: "i", draft: " saw the cat", maxTokens: 850, lookahead: 4, abort: bench.abort)
        #expect(!bench.holds(Self.typed))
        #expect(bench.context.busySequences == 0)
    }
}
