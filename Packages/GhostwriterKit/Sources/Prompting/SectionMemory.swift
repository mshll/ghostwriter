import Synchronization

/// The sections of the last prompt with their measurements, so the next prompt only counts what changed.
/// Holds one entry per section.
final class SectionMemory: Sendable {
    private let sections = Mutex(RememberedSections())

    func recall() -> RememberedSections { sections.withLock { $0 } }

    func remember(_ latest: RememberedSections) { sections.withLock { $0 = latest } }
}

struct RememberedSections {
    var instructions = RememberedSection()
    var examples = RememberedExamples()
    var screen = RememberedSection()
    var clipboard = RememberedSection()
    var recentWindow = RememberedSection()
    var after = RememberedSection()
    var before = RememberedBefore()
}

struct RememberedSection {
    private(set) var source = ""
    private(set) var text = ""
    private var measured: (limit: Int, tokens: Int)?
    private var fitted: (budget: Int, text: String)?

    mutating func follow(_ latest: String) {
        guard !latest.hasSameBytes(as: source) else { return }
        self = RememberedSection()
        source = latest
        text = PromptBuilder.trimmed(latest)
    }

    mutating func tokens(limit: Int, _ fitter: SectionFitter) -> Int {
        if let measured, measured.limit == limit { return measured.tokens }
        let tokens = fitter.measure(text[...], limit: limit)
        measured = (limit, tokens)
        return tokens
    }

    mutating func fit(budget: Int, keep: SectionFitter.Keep, _ fitter: SectionFitter) -> String {
        if let fitted, fitted.budget == budget { return fitted.text }
        let cut = fitter.fit(text[...], budget: budget, keep: keep)
        fitted = (budget, cut)
        return cut
    }
}

struct RememberedExamples {
    private(set) var sources: [String] = []
    private var texts: [String] = []
    private var measured: (limit: Int, tokens: [Int], separator: Int)?
    private var packed: (budget: Int, texts: [String])?

    mutating func follow(_ latest: [String]) {
        guard !latest.elementsEqual(sources, by: { $0.hasSameBytes(as: $1) }) else { return }
        self = RememberedExamples()
        sources = latest
        texts = latest.map(PromptBuilder.trimmed).filter { !$0.isEmpty }
    }

    mutating func demand(limit: Int, _ fitter: SectionFitter) -> Int {
        let (tokens, separator) = measure(limit: limit, fitter)
        return tokens.reduce(0, +) + separator * max(0, texts.count - 1)
    }

    mutating func pack(budget: Int, limit: Int, _ fitter: SectionFitter) -> [String] {
        if let packed, packed.budget == budget, measured?.limit == limit { return packed.texts }
        let (tokens, separator) = measure(limit: limit, fitter)
        let picked = PromptBuilder.pack(texts, tokens: tokens, separatorTokens: separator, budget: budget, fitter: fitter)
        packed = (budget, picked)
        return picked
    }

    private mutating func measure(limit: Int, _ fitter: SectionFitter) -> (tokens: [Int], separator: Int) {
        if let measured, measured.limit == limit { return (measured.tokens, measured.separator) }
        let tokens = texts.map { fitter.measure($0[...], limit: limit) }
        let separator = fitter.counter.countTokens(PromptText.exampleSeparator)
        measured = (limit, tokens, separator)
        packed = nil
        return (tokens, separator)
    }
}

/// The cut text before the caret. It leaves out the word being typed, so it stays the same until that word ends.
struct RememberedBefore {
    private struct Key {
        var held: PromptPins.Start?
        var budget = 0
        var slack = 0
        var grace = 0

        func matches(_ other: Key) -> Bool {
            guard budget == other.budget, slack == other.slack, grace == other.grace else { return false }
            return switch (held, other.held) {
            case (nil, nil), (.whole, .whole): true
            case (.anchor(let one), .anchor(let two)): one.hasSameBytes(as: two)
            default: false
            }
        }
    }

    private(set) var source = ""
    private var key = Key()
    private var fitted = EndCut()

    mutating func fit(
        _ text: Substring, budget: Int, slack: Int, grace: Int, held: PromptPins.Start?, _ fitter: SectionFitter
    ) -> EndCut {
        let source = String(text.suffix(SectionFitter.reach(budget: budget, slack: slack, grace: grace)))
        let key = Key(held: held, budget: budget, slack: slack, grace: grace)
        if key.matches(self.key), source.hasSameBytes(as: self.source) { return fitted }
        fitted = fitter.fitEnd(source[...], budget: budget, slack: slack, grace: grace, held: held)
        (self.source, self.key) = (source, key)
        return fitted
    }
}

extension String {
    // WARNING: `==` also matches other Unicode forms of the same text, which have other bytes and token counts.
    func hasSameBytes(as other: String) -> Bool {
        utf8.count == other.utf8.count && utf8.elementsEqual(other.utf8)
    }
}
