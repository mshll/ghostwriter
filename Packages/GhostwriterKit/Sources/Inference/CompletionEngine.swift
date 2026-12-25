import Dispatch
import Foundation
import GWCore
import llama
import os
import Synchronization

/// Runs on its own serial queue so multi-millisecond decodes never occupy the cooperative pool.
public actor CompletionEngine {
    public enum Stepping: Sendable {
        case automatic
        case manual
    }

    static let maxBeams = 8
    /// Sequence 0, live beams, parked beams, the unchanged line's sequence and the staging sequence.
    static let sequenceCount = 1 + maxBeams + BeamSearch.parkLimit + 1 + 1

    private struct StageRequest: Sendable {
        var prompt: String
        var besideOnly = false
        var continuation: CheckedContinuation<Bool, Never>?
    }

    private nonisolated let queue = DispatchSerialQueue(label: "com.mshl.ghostwriter.inference", qos: .userInitiated)
    private nonisolated let abort = AbortSignal()
    private nonisolated let tokenizerSlot = Mutex<LlamaVocabulary?>(nil)
    private nonisolated let mailbox = Mutex<Scheduler.Submission?>(nil)
    private nonisolated let draining = Atomic<Bool>(false)
    private nonisolated let submissions = Atomic<Int>(0)
    private nonisolated let stageBox = Mutex<StageRequest?>(nil)
    private nonisolated let inPlaceStagings = Atomic<Int>(0)
    private var staging: (tokens: [Int32], besideOnly: Bool, continuation: CheckedContinuation<Bool, Never>?)?
    private var stagedInUnit = false
    private nonisolated let stepping: Stepping
    private var session: Session?
    private var scheduler: Scheduler?
    private let log = Logger.gw("inference")

    public private(set) var lastStats = GenerationStats()

    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    public init(stepping: Stepping = .automatic) {
        self.stepping = stepping
    }

    public func load(modelAt url: URL, config: EngineConfig) throws -> LoadedModelInfo {
        unload()
        let (model, vocabulary) = try LlamaModel.loadWithVocabulary(url: url, gpuLayers: config.gpuLayers)
        let context = try LlamaContext(model: model, config: config, sequences: Self.sequenceCount, abort: abort)
        context.recordsBatches = stepping == .manual
        attach(Session(
            vocabulary: vocabulary, context: context, maxBeams: Self.maxBeams, sequences: Self.sequenceCount,
            rowSlots: BeamSearch.parkLimit, stagingChunk: config.stagingChunk
        ))
        tokenizerSlot.withLock { $0 = vocabulary }
        return LoadedModelInfo(
            name: model.metadata("general.name") ?? url.deletingPathExtension().lastPathComponent,
            parameterCount: Int64(llama_model_n_params(model.pointer)),
            sizeBytes: Int64(llama_model_size(model.pointer)),
            vocabSize: vocabulary.count
        )
    }

    func attach(_ session: Session) {
        self.session = session
        let scheduler = Scheduler(session: session, abort: abort)
        scheduler.collectsPublications = stepping == .manual
        self.scheduler = scheduler
    }

    /// Frees the context and the GPU model. Call before the process exits: ggml aborts at exit while Metal
    /// buffers are alive. Tokenizers handed out earlier keep working; they hold a weights-free copy of the vocabulary.
    public func unload() {
        scheduler?.reset()
        scheduler = nil
        session = nil
        let queued = mailbox.withLock { slot in
            defer { slot = nil }
            return slot
        }
        queued?.continuation?.finish()
        let stage = stageBox.withLock { slot in
            defer { slot = nil }
            return slot
        }
        stage?.continuation?.resume(returning: false)
        staging?.continuation?.resume(returning: false)
        staging = nil
        tokenizerSlot.withLock { $0 = nil }
    }

    public var isLoaded: Bool { session != nil }

    /// Times a staged prompt did not fit beside the cached one and replaced it instead, since launch.
    public nonisolated var inPlaceStagingCount: Int { inPlaceStagings.load(ordering: .relaxed) }

    public nonisolated var tokenizer: (any TokenCounting)? { tokenizerSlot.withLock { $0 } }

    // MARK: Continuous suggestions

    public nonisolated func suggestions(for request: CompletionRequest, automaticStart: Bool = false) -> SuggestionSubscription {
        let (updates, continuation) = AsyncStream.makeStream(of: SuggestionUpdate.self, bufferingPolicy: .bufferingNewest(4))
        let id = submissions.add(1, ordering: .relaxed).newValue
        let submission = Scheduler.Submission(
            id: id, request: request, ticket: abort.ticket, continuation: continuation, submitted: .now,
            automaticStart: automaticStart
        )
        let replaced = mailbox.withLock { slot in
            defer { slot = submission }
            return slot
        }
        replaced?.continuation?.finish()
        if stepping == .automatic { wake() }
        return SuggestionSubscription(id: id, updates: updates)
    }

    public func runUnit() -> EngineUnit? {
        let started = ContinuousClock.now
        stagedInUnit = false
        let worked = runNextUnit() || runStageUnit()
        let publications = scheduler?.takePublications() ?? []
        guard worked || !publications.isEmpty else { return nil }
        return EngineUnit(
            milliseconds: started.duration(to: .now).milliseconds, publications: publications, staged: stagedInUnit,
            batches: session?.context.takeDecodedBatches() ?? []
        )
    }

    private nonisolated func wake() {
        guard draining.compareExchange(expected: false, desired: true, ordering: .acquiringAndReleasing).exchanged else { return }
        Task { await self.drain() }
    }

    private func drain() async {
        while true {
            if runNextUnit() || runStageUnit() {
                await Task.yield()
                continue
            }
            draining.store(false, ordering: .releasing)
            guard mailbox.withLock({ $0 != nil }) || stageBox.withLock({ $0 != nil }),
                  draining.compareExchange(expected: false, desired: true, ordering: .acquiringAndReleasing).exchanged
            else { return }
        }
    }

    private func runStageUnit() -> Bool {
        if let next = stageBox.withLock({ slot in
            defer { slot = nil }
            return slot
        }) {
            staging?.continuation?.resume(returning: false)
            guard let session else {
                staging = nil
                next.continuation?.resume(returning: false)
                return false
            }
            var stats = GenerationStats()
            staging = (session.prepare(prompt: next.prompt, partialWord: "", stats: &stats).tokens, next.besideOnly, next.continuation)
        }
        guard let session, let current = staging else { return false }
        abort.begin(abort.ticket)
        let typing = scheduler?.lastSubmitted.map { $0.duration(to: .now) < .seconds(1) } ?? false
        do {
            switch try session.stageChunk(current.tokens, limit: typing ? session.stagingChunk : Session.prefillChunk, abort: abort) {
            case .working:
                return true
            case .done:
                break
            case .noRoom where current.besideOnly:
                log.info("No room to stage beside the cached prompt; left the cached one in place")
                staging = nil
                current.continuation?.resume(returning: false)
                return true
            case .noRoom:
                let count = inPlaceStagings.add(1, ordering: .relaxed).newValue
                log.info(
                    "No room to stage beside the cached prompt (\(session.promptLength, privacy: .public) cached + \(current.tokens.count, privacy: .public) new tokens, context \(session.context.contextSize, privacy: .public)); decoding in place, \(count, privacy: .public) so far"
                )
                scheduler?.reset()
                guard try session.prefillChunk(current.tokens, abort: abort) else { return true }
            }
            staging = nil
            stagedInUnit = true
            current.continuation?.resume(returning: true)
        } catch is CancellationError {
            // A cancel aimed at a request landed mid-chunk; the staging goes on at the next idle unit.
        } catch {
            log.error("Staging a prompt failed: \(error.localizedDescription, privacy: .public)")
            staging = nil
            current.continuation?.resume(returning: false)
        }
        return true
    }

    private func runNextUnit() -> Bool {
        let next = mailbox.withLock { slot in
            defer { slot = nil }
            return slot
        }
        guard let scheduler else {
            next?.continuation?.finish()
            return false
        }
        if let next { scheduler.adopt(next) }
        return scheduler.runUnit()
    }

    // MARK: One-shot requests

    /// Decodes `prompt` beside the cached one while no request needs the engine. Returns false when a later staging
    /// replaced it or it failed. Without room for both, the prompt replaces the cached one, or with `besideOnly`
    /// nothing is decoded and this returns false.
    public nonisolated func stage(prompt: String, besideOnly: Bool = false) async -> Bool {
        await withCheckedContinuation { continuation in
            queue(StageRequest(prompt: prompt, besideOnly: besideOnly, continuation: continuation))
        }
    }

    /// Like `stage(prompt:besideOnly:)` with `besideOnly`, for manual stepping: `EngineUnit.staged` tells when it is done.
    public nonisolated func queueStaging(prompt: String) {
        queue(StageRequest(prompt: prompt, besideOnly: true))
    }

    private nonisolated func queue(_ request: StageRequest) {
        let replaced = stageBox.withLock { slot in
            defer { slot = request }
            return slot
        }
        replaced?.continuation?.resume(returning: false)
        if stepping == .automatic { wake() }
    }

    /// Runs a short search on a fixed prompt and discards it, so the GPU's first decodes after a load are not paid
    /// by the first suggestion. Leaves the cache empty.
    public func warmUp() {
        guard let session else { return }
        scheduler?.reset()
        abort.begin(abort.ticket)
        var stats = GenerationStats()
        do {
            _ = try Self.run(Self.warmUpRequest, session: session, abort: abort, stats: &stats, onPartial: nil)
        } catch is CancellationError {
            log.info("Warm-up cancelled")
        } catch {
            log.error("Warm-up failed: \(error.localizedDescription, privacy: .public)")
        }
        session.clearCache()
    }

    private static let warmUpRequest = CompletionRequest(
        prompt: "The meeting is moved to Thursday afternoon, so we can go over the notes from last week and plan the",
        maxWords: 1
    )

    public func clearCache() {
        scheduler?.reset()
        session?.clearCache()
    }

    public nonisolated func cancel() {
        abort.cancel()
    }

    /// Ends the running suggestion for a one-shot request, unless the request was cancelled before its turn came.
    private func claim(_ ticket: Int) throws {
        guard !Task.isCancelled, ticket == abort.ticket else { throw CancellationError() }
        scheduler?.reset()
        abort.begin(ticket)
    }

    public nonisolated func score(prompt: String, continuation: String) async throws -> ContinuationScore {
        try await scores(prompt: prompt, continuations: [continuation], ticket: abort.ticket).first.flatMap { $0 }
            ?? ContinuationScore(logprob: 0, characters: 0, tokens: 0)
    }

    /// The log probability of each text as the continuation of `prompt`, scored together; nil for a text too long to score.
    public nonisolated func logprobs(of continuations: [String], after prompt: String) async throws -> [Double?] {
        try await scores(prompt: prompt, continuations: continuations, ticket: abort.ticket).map { $0?.logprob }
    }

    private func scores(prompt: String, continuations: [String], ticket: Int) throws -> [ContinuationScore?] {
        guard let session else { throw InferenceError.notLoaded }
        try claim(ticket)
        return try session.scores(prompt: prompt, continuations: continuations, abort: abort)
    }

    /// The greedy continuation of `prompt` to the end of its line, decoded faster when it mostly copies `draft`.
    public nonisolated func rewrite(prompt: String, draft: String, maxTokens: Int, lookahead: Int = 32) async throws -> Rewrite {
        try await rewrite(prompt: prompt, draft: draft, maxTokens: maxTokens, lookahead: lookahead, ticket: abort.ticket)
    }

    private func rewrite(prompt: String, draft: String, maxTokens: Int, lookahead: Int, ticket: Int) throws -> Rewrite {
        guard let session else { throw InferenceError.notLoaded }
        try claim(ticket)
        return try session.rewrite(prompt: prompt, draft: draft, maxTokens: maxTokens, lookahead: lookahead, abort: abort)
    }

    /// Decodes `prompt`, then times decodes of 1 through `maxTokens` tokens after it; for measuring the GPU cost curve.
    public func decodeTimings(prompt: String, maxTokens: Int, repeats: Int, shapes: [DecodeShape]) throws -> [DecodeTiming] {
        guard let session else { throw InferenceError.notLoaded }
        scheduler?.reset()
        abort.begin(abort.ticket)
        var stats = GenerationStats()
        let prepared = session.prepare(prompt: prompt, partialWord: "", stats: &stats)
        try session.prefill(prepared.tokens, abort: abort, stats: &stats)
        return try session.decodeTimings(maxTokens: maxTokens, repeats: repeats, shapes: shapes)
    }

    public nonisolated func complete(
        _ request: CompletionRequest,
        onPartial: (@Sendable (String) -> Void)? = nil
    ) async throws -> [Candidate] {
        try await complete(request, ticket: abort.ticket, onPartial: onPartial)
    }

    private func complete(_ request: CompletionRequest, ticket: Int, onPartial: (@Sendable (String) -> Void)?) throws -> [Candidate] {
        guard let session else { throw InferenceError.notLoaded }
        try claim(ticket)
        var stats = GenerationStats()
        defer { lastStats = stats }
        return try Self.run(request, session: session, abort: abort, stats: &stats, onPartial: onPartial)
    }

    private static func run(
        _ request: CompletionRequest, session: Session, abort: AbortSignal, stats: inout GenerationStats,
        onPartial: (@Sendable (String) -> Void)?
    ) throws -> [Candidate] {
        let started = ContinuousClock.now
        defer { stats.totalMilliseconds = started.duration(to: .now).milliseconds }
        if abort.isCancelled || Task.isCancelled { throw CancellationError() }
        let prompt = session.prepare(prompt: request.prompt, partialWord: request.partialWord, stats: &stats)
        guard !prompt.tokens.isEmpty else { return [] }
        try session.prefill(prompt.tokens, abort: abort, stats: &stats)

        let searchStarted = ContinuousClock.now
        let search = BeamSearch(session: session, request: request, prompt: prompt, abort: abort, parks: false)
        defer { search.release() }
        try search.start()
        var streamed = ""
        while !search.isDone {
            try search.step()
            if let onPartial, request.mode == .draft, let stable = search.stableText, stable.count > streamed.count,
               stable.hasPrefix(streamed) {
                streamed = stable
                onPartial(stable)
            }
        }
        var candidates = search.ranked()
        if !streamed.isEmpty {
            // Text already on screen stays: the best candidate that extends it wins. When the search stopped
            // early on a finished beam that does not, the live beams that do still count, cut to whole words.
            var extending = candidates.filter { $0.text.hasPrefix(streamed) }
            if extending.isEmpty { extending = search.provisional().filter { $0.text.hasPrefix(streamed) } }
            if !extending.isEmpty { candidates = extending + candidates.filter { !$0.text.hasPrefix(streamed) } }
        }
        stats.steps = search.steps
        stats.searchMilliseconds = searchStarted.duration(to: .now).milliseconds

        return candidates
    }
}
