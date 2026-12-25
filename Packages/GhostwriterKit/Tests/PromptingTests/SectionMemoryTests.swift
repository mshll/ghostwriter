import Foundation
import GWCore
import Synchronization
import Testing
@testable import Prompting

/// Counts UTF-8 bytes, so two Unicode forms of one text have different counts, and records what it was asked.
private final class RecordingCounter: TokenCounting {
    private let counted = Mutex<[String]>([])

    func countTokens(_ text: String) -> Int {
        counted.withLock { $0.append(text) }
        return (text.utf8.count + 3) / 4
    }

    func take() -> [String] {
        counted.withLock { counted in
            defer { counted = [] }
            return counted
        }
    }
}

private struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return mixed ^ (mixed >> 31)
    }
}

private let sentences = [
    "We should review the budget before the meeting. ", "Die Prüfung läuft noch, bitte warten Sie bis morgen! ",
    "اجتمعنا في المكتب وناقشنا خطة المشروع الجديدة. ", "我们讨论了新的项目计划，然后决定发送报告。", "다음 주에 회의를 합시다. ",
    "Cafe\u{301} re\u{301}sume\u{301}. ", "Café résumé. ", "👩‍👩‍👧 ok 🇰🇼 ", "abcdefghij0123456789", "\n\n", "   \t",
]

private func randomText(upTo pieces: Int, using random: inout SeededGenerator) -> String {
    (0..<Int.random(in: 0...pieces, using: &random)).map { _ in sentences.randomElement(using: &random) ?? "" }.joined()
}

/// One clear language: mixed text is detected differently once parallel tests have made its languages expected.
private func randomDraft(using random: inout SeededGenerator) -> String {
    String(repeating: sentences.prefix(5).randomElement(using: &random) ?? "", count: Int.random(in: 4...60, using: &random))
}

private func randomBudgets(using random: inout SeededGenerator) -> PromptBudgets {
    var budgets = PromptBudgets()
    guard Bool.random(using: &random) else { return budgets }
    for section in [\PromptBudgets.screen, \.clipboard, \.recentWindow, \.examples, \.before, \.beforeSlack, \.beforeGrace, \.after, \.instructions] {
        budgets[keyPath: section] = Int.random(in: 0...200, using: &random)
    }
    budgets.total = Int.random(in: 0...800, using: &random)
    budgets.step = [1, 32].randomElement(using: &random) ?? 1
    return budgets
}

private func change(_ context: inout PromptContext, _ builder: PromptBuilder, using random: inout SeededGenerator) {
    switch Int.random(in: 0..<14, using: &random) {
    case 0: context.screenText = Bool.random(using: &random) ? randomText(upTo: 120, using: &random) : nil
    case 1: context.clipboard = Bool.random(using: &random) ? randomText(upTo: 50, using: &random) : nil
    case 2: context.examples = (0..<Int.random(in: 0...5, using: &random)).map { _ in randomText(upTo: 15, using: &random) }
    case 3:
        let window = PromptContext.RecentWindow(appName: "Mail", text: randomText(upTo: 60, using: &random))
        context.recentWindow = [nil, window, builder.fitted(window)].randomElement(using: &random) ?? nil
    case 4: context.instructions = randomText(upTo: 12, using: &random)
    case 5: context.textAfter = randomText(upTo: 12, using: &random)
    case 6: context.mode = context.mode == .inline ? .draft : .inline
    case 7: context.textBefore = randomDraft(using: &random)
    default: context.textBefore += context.textBefore.prefix(Int.random(in: 1...3, using: &random))
    }
}

private func fullContext(_ name: String = "first") -> PromptContext {
    PromptContext(
        instructions: "\(name) instructions", appName: "Mail", now: sundayAfternoon,
        examples: ["\(name) example one", "\(name) example two"], clipboard: "\(name) clipboard",
        screenText: String(repeating: "\(name) screen sentence. ", count: 300),
        recentWindow: .init(appName: "Notes", text: "\(name) recent window"),
        textBefore: "Typing here", textAfter: " \(name) after"
    )
}

@Suite struct SectionMemoryTests {
    @Test(arguments: 0..<24 as Range<UInt64>)
    func promptsMatchABuilderThatRemembersNothing(seed: UInt64) {
        var random = SeededGenerator(state: seed)
        var remembering = PromptBuilder(counter: RecordingCounter(), budgets: randomBudgets(using: &random))
        remembering.timeZone = .gmt
        var context = PromptContext(appName: "Mail", now: sundayAfternoon, textBefore: randomDraft(using: &random))
        for _ in 0..<60 {
            change(&context, remembering, using: &random)
            if Int.random(in: 0..<20, using: &random) == 0 { remembering.budgets = randomBudgets(using: &random) }
            var fresh = remembering
            fresh.forgetSections()
            let built = remembering.build(context)
            let expected = fresh.build(context)
            #expect(built == expected)
            #expect(built.text.utf8.elementsEqual(expected.text.utf8))
            context.pins = built.pins
            context.renewsPins = built.isOutdated && Bool.random(using: &random)
        }
    }

    @Test func typingCountsOnlyTheTextBeforeTheCaretWhenAWordEnds() {
        let counter = RecordingCounter()
        let builder = PromptBuilder(counter: counter)
        var context = fullContext()
        _ = builder.build(context)
        #expect(counter.take().count > 5)
        context.textBefore += " and"
        _ = builder.build(context)
        #expect(counter.take() == ["Typing here "])
        context.textBefore += "roid"
        _ = builder.build(context)
        #expect(counter.take() == [])
    }

    @Test func aChangedSectionIsCountedAlone() {
        let counter = RecordingCounter()
        let builder = PromptBuilder(counter: counter)
        var context = fullContext()
        _ = builder.build(context)
        _ = counter.take()
        context.clipboard = "new copy"
        #expect(builder.build(context).text.contains("new copy"))
        #expect(Set(counter.take()) == ["new copy"])
    }

    @Test func anotherUnicodeFormOfTheSameTextIsAChange() {
        let builder = PromptBuilder(counter: RecordingCounter())
        let composed = "Café résumé"
        let decomposed = composed.decomposedStringWithCanonicalMapping
        #expect(composed == decomposed)
        for text in [composed, decomposed] {
            let context = PromptContext(
                instructions: text, appName: "Mail", now: sundayAfternoon, examples: [text], clipboard: text, screenText: text,
                recentWindow: .init(appName: "Notes", text: text), textBefore: text + " ", textAfter: text
            )
            var fresh = builder
            fresh.forgetSections()
            #expect(builder.build(context).text.utf8.elementsEqual(fresh.build(context).text.utf8))
        }
    }

    @Test func onlyTheLatestContextIsRemembered() {
        let builder = makeBuilder()
        for name in ["first", "second", "third"] { _ = builder.build(fullContext(name)) }
        let latest = fullContext("third")
        let remembered = builder.memory.recall()
        #expect(remembered.instructions.source == latest.instructions)
        #expect(remembered.examples.sources == latest.examples)
        #expect(remembered.screen.source == latest.screenText)
        #expect(remembered.clipboard.source == latest.clipboard)
        #expect(remembered.recentWindow.source == latest.recentWindow?.text)
        #expect(remembered.after.source == "third after")
        #expect(remembered.before.source == "Typing ")
        _ = builder.build(PromptContext(appName: "Mail", textBefore: "Typing here"))
        #expect(!String(reflecting: builder.memory.recall()).contains("third"))
    }

    @Test func onlyTheEndOfALongDraftIsRemembered() {
        let builder = makeBuilder()
        let budgets = builder.budgets
        _ = builder.build(PromptContext(appName: "Mail", textBefore: String(repeating: "Some words. ", count: 9_000)))
        let reach = (budgets.before + budgets.beforeSlack + budgets.beforeGrace) * SectionFitter.maxCharactersPerToken + 1
        #expect(builder.memory.recall().before.source.count == reach)
    }

    @Test func forgettingReleasesTheTextAndABuildInFlightCannotBringItBack() {
        var builder = makeBuilder()
        _ = builder.build(fullContext())
        weak let first = builder.memory
        #expect(first != nil)
        var inFlight: PromptBuilder? = builder
        builder.forgetSections()
        _ = inFlight?.build(fullContext("late"))
        #expect(builder.memory.recall().screen.source.isEmpty)
        #expect(!String(reflecting: builder.memory.recall()).contains("late"))
        inFlight = nil
        #expect(first == nil)
    }

    @Test func concurrentBuildsOfTwoContextsKeepTheirOwnSections() async {
        let builder = makeBuilder()
        let contexts = [fullContext("first"), fullContext("second")]
        let expected = contexts.map { makeBuilder().build($0) }
        await withTaskGroup(of: (Int, BuiltPrompt).self) { group in
            for index in 0..<100 { group.addTask { (index % 2, builder.build(contexts[index % 2])) } }
            for await (index, built) in group { #expect(built == expected[index]) }
        }
    }
}
