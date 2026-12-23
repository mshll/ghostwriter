import Foundation
import GWCore
import os

final class Scheduler {
    struct Submission: Sendable {
        var id: Int
        var request: CompletionRequest
        var ticket: Int
        var continuation: AsyncStream<SuggestionUpdate>.Continuation?
        var submitted: ContinuousClock.Instant
        var automaticStart = false
    }

    private enum Relation {
        case same
        case extended(appended: [UInt8], anchor: Int)
        case unrelated
    }

    private let session: Session
    private let abort: AbortSignal
    private let log = Logger.gw("inference")
    private var target: Submission?
    private var targetDone = false
    private var reused = false
    private var search: BeamSearch?
    private var prepared: (id: Int, prompt: PreparedPrompt)?
    private var publications: [Publication] = []
    private var lastPublished: [Candidate] = []
    var collectsPublications = false
    var lastSubmitted: ContinuousClock.Instant? { target?.submitted }

    init(session: Session, abort: AbortSignal) {
        self.session = session
        self.abort = abort
    }

    func adopt(_ next: Submission) {
        if let target, !targetDone { target.continuation?.finish() }
        target = next
        targetDone = false
        reused = false
        lastPublished = []
        guard let search else { return }
        switch relation(of: next.request, to: search) {
        case .same:
            reused = true
            publishCurrent(of: search)
        case .extended(let appended, let anchor):
            guard next.request.tuning.reusesBeams else { return drop() }
            do {
                guard try search.follow(next.request, appended: appended, anchor: anchor) else { return drop() }
                reused = true
                publishCurrent(of: search)
            } catch {
                log.error("Following typed text failed: \(error.localizedDescription, privacy: .public)")
                drop()
            }
        case .unrelated:
            drop()
        }
    }

    func runUnit() -> Bool {
        guard let target, !targetDone else { return false }
        abort.begin(target.ticket)
        if abort.isCancelled {
            end()
            return false
        }
        do {
            guard let search else {
                try startSearch(for: target)
                return true
            }
            if search.isDone {
                finish(search)
            } else {
                do {
                    try search.step()
                } catch {
                    drop()
                    throw error
                }
                if search.isDone {
                    finish(search)
                } else {
                    publishCurrent(of: search)
                }
            }
        } catch is CancellationError {
            end()
        } catch {
            log.error("Continuous completion failed: \(error.localizedDescription, privacy: .public)")
            drop()
            end()
        }
        return true
    }

    /// Drops the search and the target; for callers about to change sequence 0 or the beam sequences.
    func reset() {
        drop()
        prepared = nil
        end()
    }

    func takePublications() -> [Publication] {
        defer { publications = [] }
        return publications
    }

    // MARK: Private

    private func startSearch(for target: Submission) throws {
        if prepared?.id != target.id {
            var stats = GenerationStats()
            prepared = (target.id, session.prepare(prompt: target.request.prompt, partialWord: target.request.partialWord, stats: &stats))
        }
        guard let prompt = prepared?.prompt, !prompt.tokens.isEmpty else { return end() }
        guard try session.prefillChunk(prompt.tokens, abort: abort) else { return }
        prepared = nil
        let search = BeamSearch(session: session, request: target.request, prompt: prompt, abort: abort, parks: target.request.tuning.reusesBeams)
        self.search = search
        try search.start()
        if target.request.textAfter.isEmpty {
            if search.isDone {
                finish(search)
            } else if target.request.localSuffix != nil || (target.automaticStart && search.leaderEndsInCJK) {
                publishCurrent(of: search)
            }
        }
    }

    private func publishCurrent(of search: BeamSearch) {
        guard !search.isDone else { return finish(search) }
        guard target?.request.tuning.reusesBeams == true else { return }
        let candidates = search.provisional()
        if !candidates.isEmpty, candidates != lastPublished { publish(candidates, final: false) }
    }

    private func finish(_ search: BeamSearch) {
        publish(search.ranked(), final: true)
        end()
    }

    private func publish(_ candidates: [Candidate], final: Bool) {
        guard let target else { return }
        let update = SuggestionUpdate(
            candidates: candidates, isFinal: final, milliseconds: target.submitted.duration(to: .now).milliseconds, reused: reused
        )
        target.continuation?.yield(update)
        lastPublished = candidates
        if collectsPublications { publications.append(Publication(request: target.id, update: update)) }
    }

    private func end() {
        targetDone = true
        target?.continuation?.finish()
    }

    private func drop() {
        search?.release()
        search = nil
    }

    private func relation(of request: CompletionRequest, to search: BeamSearch) -> Relation {
        guard search.rootVersion == session.rootVersion, request.mode == .inline, Self.compatible(request, search.request) else {
            return .unrelated
        }
        let current = search.prompt.body + search.required
        let full = Array((request.prompt + request.partialWord).utf8)
        guard full.count >= current.count, full.starts(with: current) else { return .unrelated }
        let anchor = TextRules.splitTrailingSpaces(request.prompt).prompt.utf8.count - search.prompt.body.count
        guard anchor >= 0 else { return .unrelated }
        guard full.count > current.count else { return .same }
        let appended = Array(full[current.count...])
        // Beams that ran on past a sentence the user just finished are few and seldom good. A new search also
        // weighs stopping there.
        if appended.contains(where: { ![0x20, 0x09, 0x0A, 0x0D].contains($0) }),
           TextRules.sentenceEnd(of: TextRules.trimmingTrailingWhitespace(request.prompt + request.partialWord)) == .definite {
            return .unrelated
        }
        return .extended(appended: appended, anchor: anchor)
    }

    private static func compatible(_ a: CompletionRequest, _ b: CompletionRequest) -> Bool {
        a.textAfter == b.textAfter && a.maxWords == b.maxWords && a.mode == b.mode && a.beams == b.beams && a.topK == b.topK
            && a.bias == b.bias && a.tuning == b.tuning && a.stopStrings == b.stopStrings
    }
}
