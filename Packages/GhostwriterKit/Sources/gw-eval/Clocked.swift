import Foundation
import Inference
import Input

struct ClockedResult: Encodable {
    var id: String
    var lang: String
    var kind: String?
    var midLine: Bool
    var characters: Int
    var keystrokes: Int
    var shown: Int
    var used: Int
    var shownReused: Int
    var replaced = 0
    var replacedMilliseconds: [Double] = []
    var words: [Int] = []
    var badShown = 0
    var wordsSeen: [Int] = []
    var acceptedWords: [Int] = []
    var acceptedInFull: [Bool] = []
    /// At each accept that starts a shown phrase: the words showing and how many of them were right.
    var wordsOffered: [Int] = []
    var wordsRight: [Int] = []
    var waits: [Double] = []
    var censored: [Bool] = []
    var busy: Double
    var elapsed: Double
    var units: Int
    var unitMilliseconds: [Double] = []
    /// From each request to the engine's first answer to it, or to a later request that replaced it.
    var answerMilliseconds: [Double] = []
    var requests: Int
}

func simulateClocked(_ options: Options, set: URL, mode: EngineMode) async throws {
    let rows = try loadRows(from: set, limit: options.limit).filter { $0.truth != nil }
    var harness = try await Harness.load(options, stepping: .manual)
    harness.options.tuning.reusesBeams = mode != .oneshot
    let interval = options.typingSpeed.map { 1000 / $0 }
    var results: [ClockedResult] = []
    let start = ContinuousClock.now
    for row in rows {
        results.append(try await ClockedRow(row: row, harness: harness, interval: interval, mode: mode).run())
        if options.verbose, let result = results.last {
            print(result.id, result.lang, "saved \(result.characters - result.keystrokes)/\(result.characters)", "shown \(result.shown) used \(result.used)", "waits \(result.waits.map { Int($0) })")
        }
    }
    await harness.engine.unload()
    print("simulated \(results.count) rows in \(format(milliseconds(since: start) / 1000)) s, engine \(mode), " + (options.typingSpeed.map { "\(format($0)) characters per second" } ?? "no clock"))
    func line(_ members: [ClockedResult]) -> String {
        let characters = members.map(\.characters).reduce(0, +)
        let keystrokes = members.map(\.keystrokes).reduce(0, +)
        let shown = members.map(\.shown).reduce(0, +)
        let words = members.flatMap(\.wordsSeen)
        let waits = members.flatMap(\.waits)
        let late = interval.map { limit in Double(waits.filter { $0 > limit }.count) / Double(max(waits.count, 1)) }
        let ready100 = 1 - Double(waits.filter { $0 > 100 }.count) / Double(max(keystrokes, 1))
        let busy = members.map(\.busy).reduce(0, +) / max(members.map(\.elapsed).reduce(0, +), 1)
        let bad = Double(members.map(\.badShown).reduce(0, +)) / Double(max(shown, 1))
        let units = members.flatMap(\.unitMilliseconds)
        return [
            String(members.count).leftPadded(5),
            percent(Double(characters - keystrokes) / Double(max(characters, 1))).leftPadded(7),
            percent(Double(members.map(\.used).reduce(0, +)) / Double(max(shown, 1))).leftPadded(7),
            format(Double(words.reduce(0, +)) / Double(max(words.count, 1)), 2).leftPadded(6),
            percent(Double(words.filter { $0 == 1 }.count) / Double(max(words.count, 1))).leftPadded(7),
            percent(Double(waits.count) / Double(max(keystrokes, 1))).leftPadded(7),
            format(Metrics.percentile(waits, 0.5), 0).leftPadded(6),
            format(Metrics.percentile(waits, 0.95), 0).leftPadded(6),
            (late.map(percent) ?? "-").leftPadded(7),
            percent(ready100).leftPadded(8),
            percent(interval == nil ? nil : busy).leftPadded(7),
            percent(bad).leftPadded(6),
            percent(Double(members.flatMap(\.wordsRight).reduce(0, +)) / Double(max(members.flatMap(\.wordsOffered).reduce(0, +), 1))).leftPadded(7),
            percent(Double(members.flatMap { zip($0.wordsOffered, $0.wordsRight).filter { $0 == $1 } }.count) / Double(max(members.flatMap(\.wordsOffered).count, 1))).leftPadded(7),
            format(100 * Double(members.map(\.replaced).reduce(0, +)) / Double(max(keystrokes, 1)), 2).leftPadded(9),
            format(Metrics.percentile(units, 0.5), 1).leftPadded(8),
            format(Metrics.percentile(units, 0.95), 1).leftPadded(7),
        ].joined(separator: " ")
    }
    let columns = " rows   saved  useful  words  single    gaps  wait50 wait95    late  ready100    busy    bad   right   whole  flicker%  unit50 unit95"
    printGroups("lang", results, key: \.lang, columns: columns, line: line)
    printGroups("kind", results, key: { $0.midLine ? "midline" : "lineend" }, columns: columns, line: line)
    let answers = results.flatMap(\.answerMilliseconds)
    print("engine answers \(answers.count): p50 \(format(Metrics.percentile(answers, 0.5), 0)) ms, p99 \(format(Metrics.percentile(answers, 0.99), 0)) ms, max \(format(answers.max(), 0)) ms, over 100 ms \(answers.filter { $0 > 100 }.count), over 300 ms \(answers.filter { $0 > 300 }.count)")
    if let json = options.json {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(results).write(to: json)
        print("wrote \(json.path)")
    }
}

enum UnitCost {
    /// Median milliseconds of a decode by its number of tokens, Gemma 4 E2B Q5_K_M on an M1 Pro (`--decode-curve`).
    private static let curve = [23.4, 35.3, 35.5, 35.9, 36.4, 37.2, 38.4, 39.5, 69.0, 69.9, 71.1, 72.2, 73.6, 75.0, 76.7, 78.1]
    private static let overhead = 1.0
    private static let perToken = 1.2

    static func milliseconds(of batches: [Int]) -> Double {
        batches.reduce(overhead) { total, tokens in
            total + (tokens <= curve.count ? curve[max(tokens, 1) - 1] : curve[curve.count - 1] + Double(tokens - curve.count) * perToken)
        }
    }
}

enum EngineMode: String {
    case continuous
    case economy
    case oneshot
}

private struct ClockedRow {
    let row: Row
    let harness: Harness
    let interval: Double?
    let mode: EngineMode

    private var engine: CompletionEngine { harness.engine }

    private func runUnit() async -> EngineUnit? {
        guard var unit = await engine.runUnit() else { return nil }
        if harness.options.fixedCosts { unit.milliseconds = UnitCost.milliseconds(of: unit.batches) }
        return unit
    }

    func run() async throws -> ClockedResult {
        let target = Array(folded(row.truth ?? ""))
        var result = ClockedResult(
            id: row.id, lang: language(of: row), kind: row.kind, midLine: !(row.after ?? "").isEmpty, characters: target.count,
            keystrokes: 0, shown: 0, used: 0, shownReused: 0, busy: 0, elapsed: 0, units: 0, requests: 0
        )
        await engine.clearCache()
        _ = engine.suggestions(for: try harness.request(for: row, before: String(row.before.dropLast())))
        while await runUnit() != nil {}

        var typed = 0
        var visible: [Phrase] = []
        var visibleUsed = false
        var visibleFresh = false
        var visibleBad = false
        var visibleDrawn = false
        /// The visible text was the unsure rest of a phrase until the last key, so the first update may still change it.
        var restWasHidden = false
        var offered = false
        let after = String((row.after ?? "").prefix { !$0.isNewline })
        func checkVisible() {
            guard !visibleBad, let best = visible.first?.shown else { return }
            if Metrics.isLonePunctuation(best) || (!after.isEmpty && Metrics.breaksLine(completion: best, after: after)) {
                visibleBad = true
                result.badShown += 1
            }
        }
        var requests: [Int: (typed: Int, at: Double)] = [:]
        var unanswered: [(id: Int, at: Double)] = []
        var inFlight: Int?
        var followUp = false
        var openWaits: [Double] = []
        var pending: [(time: Double, publication: Publication)] = []
        var clock = 0.0
        var nextKeystroke = interval ?? 0
        let readLag = interval == nil || mode == .oneshot ? 0 : harness.options.readLag
        var nextRead = 0.0
        var readSubmits = false

        func submit(at time: Double, accepted: Bool = false) throws {
            let subscription = engine.suggestions(
                for: try harness.request(for: row, before: row.before + String(target[..<typed]), now: fixedNow + time / 1000, renewing: true),
                automaticStart: mode != .oneshot && visible.isEmpty && !accepted
            )
            requests[subscription.id] = (typed, time)
            unanswered.append((subscription.id, time))
            inFlight = subscription.id
            result.requests += 1
        }

        func note(_ unit: EngineUnit) {
            clock += unit.milliseconds
            result.busy += unit.milliseconds
            result.units += 1
            result.unitMilliseconds.append(unit.milliseconds)
            if unit.staged { harness.rowPins.finishRenewal() }
            guard let latest = unit.publications.map(\.request).max() else { return }
            result.answerMilliseconds += unanswered.filter { $0.id <= latest }.map { clock - $0.at }
            unanswered.removeAll { $0.id <= latest }
        }

        func apply(_ publication: Publication, at time: Double) throws {
            guard let issued = requests[publication.request] else { return }
            if publication.update.isFinal, inFlight == publication.request { inFlight = nil }
            guard publication.update.isFinal || !harness.options.finalOnly else { return }
            let typedSince = String(target[issued.typed..<typed])
            let candidates = advance(publication.update.candidates.map { folded($0.phrase) }, by: typedSince)
            if candidates.isEmpty {
                if mode == .oneshot, visible.isEmpty, inFlight == nil, followUp || typed > issued.typed {
                    followUp = false
                    try submit(at: time)
                }
                return
            }
            let drawn = !restWasHidden && (time >= nextRead || (visibleDrawn && !visible.isEmpty))
            restWasHidden = false
            let merged = ShownSuggestion.merge(shown: visible, drawn: drawn, update: candidates)
            let replaces = drawn && visible.first.map { !merged[0].shown.hasPrefix($0.shown) } ?? false
            if visible.isEmpty || replaces {
                visibleDrawn = drawn
                visibleFresh = true
                followUp = false
                visible = merged
                visibleUsed = false
                visibleBad = false
                checkVisible()
                result.shown += 1
                if replaces {
                    result.replaced += 1
                    result.replacedMilliseconds.append(time - issued.at)
                }
                if publication.update.reused { result.shownReused += 1 }
                result.words.append(Metrics.units(merged[0].shown).count)
                result.acceptedWords.append(0)
                result.acceptedInFull.append(false)
                for opened in openWaits {
                    result.waits.append(max(time, nextRead) - opened)
                    result.censored.append(false)
                }
                openWaits = []
            } else {
                if !drawn, visibleBad {
                    visibleBad = false
                    result.badShown -= 1
                }
                visible = merged
                checkVisible()
            }
        }

        func deliver(until time: Double) throws {
            let due = pending.filter { $0.time <= time }
            pending.removeAll { $0.time <= time }
            for (time, publication) in due { try apply(publication, at: time) }
        }

        try submit(at: clock)
        while typed < target.count {
            if interval != nil {
                if readSubmits, clock >= nextRead {
                    readSubmits = false
                    if mode == .continuous || visible.isEmpty { try submit(at: nextRead) }
                }
                if clock < nextKeystroke {
                    try deliver(until: clock)
                    guard let unit = await runUnit() else {
                        clock = readSubmits ? min(nextKeystroke, nextRead) : nextKeystroke
                        continue
                    }
                    note(unit)
                    pending += unit.publications.map { (clock, $0) }
                    continue
                }
                try deliver(until: nextKeystroke)
            } else {
                while let unit = await runUnit() {
                    note(unit)
                    for publication in unit.publications { try apply(publication, at: clock) }
                }
                nextKeystroke = clock
            }

            if visibleFresh {
                visibleFresh = false
                if let best = visible.first?.shown { result.wordsSeen.append(Metrics.units(best).count) }
            }
            let remaining = String(target[typed...])
            var accepted: String?
            if let best = visible.first?.shown {
                let chunk = WordSplitter.nextChunk(of: best, includeTrailingSpace: false, includeTrailingPunctuation: true)
                accepted = remaining.hasPrefix(best) && !harness.options.wordKeyOnly ? best : !chunk.isEmpty && remaining.hasPrefix(chunk) ? chunk : nil
            }
            result.keystrokes += 1
            let shownLength = visible.first?.shown.count ?? 0
            let typedBefore = typed
            if let accepted {
                let shown = result.words.count - 1
                if !offered, let best = visible.first?.shown {
                    let units = Metrics.units(best)
                    result.wordsOffered.append(units.count)
                    result.wordsRight.append(Metrics.commonPrefix(units, Metrics.units(remaining)))
                }
                offered = true
                typed += accepted.count
                result.acceptedWords[shown] += Metrics.units(accepted).count
                if accepted == visible.first?.text { result.acceptedInFull[shown] = true }
                if !visibleUsed {
                    result.used += 1
                    visibleUsed = true
                }
                visible = advance(visible, by: accepted)
            } else {
                typed += 1
                visible = advance(visible, by: String(target[typed - 1]))
            }
            restWasHidden = typed - typedBefore >= shownLength && !visible.isEmpty
            if restWasHidden || visible.isEmpty { offered = false }
            let keystrokeTime = nextKeystroke
            nextKeystroke += interval ?? 0
            guard typed < target.count else { break }
            if visible.isEmpty { openWaits.append(keystrokeTime) }
            if keystrokeTime >= nextRead { visibleDrawn = true }
            nextRead = keystrokeTime + readLag
            let atRead = readLag > 0 && accepted == nil
            switch mode {
            case .continuous:
                if atRead { readSubmits = true } else { try submit(at: keystrokeTime, accepted: accepted != nil) }
            case .economy:
                if visible.isEmpty {
                    if atRead { readSubmits = true } else { try submit(at: keystrokeTime, accepted: accepted != nil) }
                }
            case .oneshot:
                if visible.isEmpty {
                    if inFlight == nil { try submit(at: keystrokeTime) } else { followUp = true }
                }
            }
        }
        let end = nextKeystroke - (interval ?? 0)
        for opened in openWaits {
            result.waits.append(end - opened)
            result.censored.append(true)
        }
        result.answerMilliseconds += unanswered.map { max(0, end - $0.at) }
        result.elapsed = end
        while await runUnit() != nil {}
        return result
    }
}

extension Array where Element: Hashable {
    func uniqued() -> [Element] {
        var seen = Set<Element>()
        return filter { seen.insert($0).inserted }
    }
}
