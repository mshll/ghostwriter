import Foundation
import GWCore
import Testing
@testable import Prompting

struct QuarterCounter: TokenCounting {
    func countTokens(_ text: String) -> Int { (text.count + 3) / 4 }
}

let sundayAfternoon = Date(timeIntervalSince1970: 1_791_733_920)

func makeBuilder(_ budgets: PromptBudgets = PromptBudgets()) -> PromptBuilder {
    var builder = PromptBuilder(counter: QuarterCounter(), budgets: budgets)
    builder.timeZone = .gmt
    return builder
}

let englishParagraph = """
    Thank you for sending the draft over. I read through the proposal and I think the structure works well, \
    although the second section could use a few more concrete examples to support the main argument
    """

@Suite struct Layout {
    @Test func localSpellingMustBeUnambiguousAndFromTheActiveContext() {
        let builder = makeBuilder()
        var context = PromptContext(appName: "Editor", examples: ["Hello Marina"], clipboard: "Marion", textBefore: "Ask Mar")
        #expect(builder.build(context).localSuffix == nil)
        context.screenText = "Waiting for Mariana."
        #expect(builder.build(context).localSuffix == "iana")
        context.textAfter = " to review"
        #expect(builder.build(context).localSuffix == nil)
        context.textAfter = ""
        context.textBefore = "Marco may know. Ask Mar"
        #expect(builder.build(context).localSuffix == nil)
        context.textBefore = "Open the catalog. Search the cat"
        #expect(builder.build(context).localSuffix == nil)
        context.screenText = "Search the catalog"
        #expect(builder.build(context).localSuffix == "alog")
    }

    @Test func sectionsRunFromStableToVolatile() throws {
        let context = PromptContext(
            instructions: "Keep it short.", userName: "Sam", appName: "Mail", fieldKind: .email,
            now: sundayAfternoon, examples: ["An earlier passage I wrote about budgets."],
            clipboard: "Copied text", screenText: "Screen text", textBefore: englishParagraph,
            textAfter: " and more after"
        )
        let text = makeBuilder().build(context).text
        let markers = [
            PromptText.preamble, PromptText.instructionsLabel, "My name is Sam.", "I am typing in Mail.",
            "I am writing an email.", PromptText.examplesLabel, PromptText.clipboardLabel, PromptText.screenLabel,
            PromptText.afterLabel, "I am writing in English.", "It is Sunday", PromptText.typingMidLineLabel,
        ]
        let offsets = try markers.map { marker in
            try #require(text.range(of: marker)?.lowerBound, "missing \(marker)")
        }
        #expect(offsets == offsets.sorted())
        #expect(text.hasPrefix(PromptText.preamble))
        #expect(text.hasSuffix("support the main "))
    }

    @Test func dateLineLeavesTheContextPrefixUnchanged() throws {
        var context = PromptContext(
            appName: "Mail", now: sundayAfternoon, examples: ["An earlier passage I wrote about budgets."],
            clipboard: "Copied text", screenText: "Screen text", textBefore: englishParagraph
        )
        let plain = makeBuilder().build(context)
        context.pins = PromptPins(start: .whole, lines: [], hasDate: true)
        context.renewsPins = true
        let dated = makeBuilder().build(context)
        #expect(plain.pins?.hasDate == false && dated.pins?.hasDate == true)
        let screenEnd = try #require(plain.text.range(of: "Screen text")?.upperBound)
        #expect(dated.text.hasPrefix(plain.text[..<screenEnd]))
    }

    @Test func emptySectionsAreOmittedWithTheirLabels() {
        let text = makeBuilder().build(PromptContext(appName: "Notes", textBefore: "Hi there ")).text
        #expect(text == PromptText.preamble + "I am typing in Notes.\n\n" + PromptText.typingLabel + "Hi there ")
    }

    @Test func identicalInputsGiveIdenticalBytes() {
        let context = PromptContext(
            appName: "Mail", fieldKind: .email, now: sundayAfternoon, examples: ["One", "Two"],
            clipboard: "clip", screenText: String(repeating: "Screen words here. ", count: 300),
            textBefore: englishParagraph, textAfter: "rest"
        )
        #expect(makeBuilder().build(context) == makeBuilder().build(context))
    }

    @Test func prefixStaysByteStableWhileTextBeforeGrows() {
        var budgets = PromptBudgets()
        budgets.before = 24
        let screen = String(repeating: "A line of screen text near the caret. ", count: 120)
        func prompt(_ before: String) -> String {
            makeBuilder(budgets).build(PromptContext(
                appName: "Pages", examples: ["A passage I wrote some time ago about the proposal."],
                clipboard: "copied", screenText: screen, textBefore: before
            )).text
        }
        let short = prompt(englishParagraph)
        let long = prompt(englishParagraph + " and I would also like to add")
        let prefix = String(short[..<(short.range(of: PromptText.typingLabel)?.upperBound ?? short.endIndex)])
        #expect(prefix.hasSuffix(PromptText.typingLabel))
        #expect(long.hasPrefix(prefix))
        #expect(long.hasSuffix("would also like to "))
    }

    @Test func screenCutDropsTheFarthestTextAndStaysStable() throws {
        var budgets = PromptBudgets()
        budgets.screen = 64
        let screen = (1...40).map { "Message \($0) of the thread above the reply box." }.joined(separator: "\n")
        func prompt(_ before: String) -> String {
            makeBuilder(budgets).build(PromptContext(appName: "Messages", screenText: screen, textBefore: before)).text
        }
        let short = prompt(englishParagraph)
        let long = prompt(englishParagraph + " and I will see you then")
        let start = try #require(short.range(of: PromptText.screenLabel)?.upperBound)
        let end = try #require(short[start...].range(of: "\n\n")?.lowerBound)
        let section = short[start..<end]
        #expect(section.hasSuffix("Message 40 of the thread above the reply box."))
        #expect(!section.contains("Message 1 of"))
        #expect(long.hasPrefix(short[..<end]))
    }

    @Test func windowTitleMatchingAppNameIsSkipped() {
        let text = makeBuilder().build(PromptContext(appName: "Notes", windowTitle: "notes", textBefore: "Hi ")).text
        #expect(!text.contains("The window is titled"))
    }

    @Test func longEnvironmentValuesAreClipped() {
        let title = String(repeating: "x", count: 150)
        let text = makeBuilder().build(PromptContext(appName: "Safari", windowTitle: title, textBefore: "Hi ")).text
        #expect(text.contains("The window is titled \"\(String(repeating: "x", count: 99))⋯\"."))
    }

    @Test func languageLineNamesTheDetectedLanguage() {
        let built = makeBuilder().build(PromptContext(
            appName: "Notes",
            textBefore: "Vielen Dank für deine Nachricht, ich habe mich sehr darüber gefreut und melde mich bald "
        ))
        #expect(built.language == "de")
        #expect(built.text.contains("I am writing in German."))
    }

    @Test func examplesAreTakenWholeUntilTheBudgetIsFull() {
        var budgets = PromptBudgets()
        budgets.examples = 40
        let examples = (1...3).map { "Example \($0) " + String(repeating: "z", count: 90) }
        let text = makeBuilder(budgets).build(PromptContext(appName: "Notes", examples: examples, textBefore: "Hi ")).text
        #expect(text.contains(examples[0]))
        #expect(!text.contains("Example 2"))
        #expect(!text.contains("Example 3"))
    }

    @Test func draftModeKeepsMoreTextBeforeTheCaret() {
        let before = String(repeating: "This sentence repeats to fill the field. ", count: 120)
        let builder = makeBuilder()
        let inline = builder.build(PromptContext(appName: "Notes", textBefore: before))
        let draft = builder.build(PromptContext(appName: "Notes", textBefore: before, mode: .draft))
        #expect(draft.text.count > inline.text.count + 2_000)
    }
}

@Suite struct StopStrings {
    func stops(_ completion: String) -> Bool {
        BuiltPrompt.stopStrings.contains { completion.contains($0) }
    }

    @Test func echoedPromptTextStops() {
        for label in PromptText.labels { #expect(stops("Fine.\n\n" + label + "More")) }
        #expect(stops("Fine." + PromptText.exampleSeparator + "Another passage"))
        #expect(stops("Fine.\n\n" + PromptText.preamble))
        let prompt = makeBuilder().build(PromptContext(
            appName: "Notes", windowTitle: "Plans", fieldLabel: "Subject", textBefore: "Hi "
        )).text
        for line in ["The window is titled \"Plans\".", "The field is labeled \"Subject\"."] {
            #expect(prompt.contains("\n" + line))
            #expect(stops("Fine.\n" + line))
        }
    }

    @Test func echoedEnvironmentLinesStop() {
        let context = PromptContext(appName: "Mail", fieldKind: .email, textBefore: "See you on Thursday at the meeting with the whole team. ")
        let prompt = makeBuilder().build(context).text
        for line in ["I am typing in Mail.", "I am writing an email.", "I am writing in English."] {
            #expect(prompt.contains("\n" + line))
            #expect(stops("Fine.\n" + line))
        }
        #expect(stops("Fine.\nIt is Wednesday, October 14, 2026, around"))
        #expect(stops("Fine.\nI am typing on my Mac.\nI am writing a"))
        #expect(stops("Fine.\nI am typing on my phone. My text comes last; before it is"))
    }

    @Test(arguments: [
        "| Name | Count |\n|---|---|\n| a | 1 |",
        "Thanks.\nI am writing in response to your email.",
        "Thanks.\nIt is a pleasure to meet you.",
        "Thanks.\nMy name is Sam.",
        "---\ntitle: Notes\n---\nBody",
        "Heading\n---\nText",
        "wait---what",
        "The window is titled \"Plans\" in my draft.",
    ])
    func markdownYamlAndProseDoNotStop(_ completion: String) {
        #expect(!stops(completion))
    }
}

@Suite struct MidLine {
    let textAfter = " world, how are you?\nSecond line\nThird line"

    @Test func textAfterGetsItsOwnSectionAndTheMidLineLabel() {
        let text = makeBuilder().build(PromptContext(appName: "Notes", textBefore: "Hello ", textAfter: textAfter)).text
        #expect(text.contains(PromptText.afterLabel + "world, how are you?\nSecond line\n\n"))
        #expect(!text.contains("Third line"))
        #expect(text.hasSuffix(PromptText.typingMidLineLabel + "Hello "))
    }

    @Test func turningTheOptionOffDropsTheSection() {
        var builder = makeBuilder()
        builder.includeAfterText = false
        let text = builder.build(PromptContext(appName: "Notes", textBefore: "Hello ", textAfter: textAfter)).text
        #expect(!text.contains(PromptText.afterLabel))
        #expect(text.hasSuffix(PromptText.typingLabel + "Hello "))
    }

    @Test func caretAtLineEndIsNotMidLine() {
        let text = makeBuilder().build(PromptContext(appName: "Notes", textBefore: "Hello ", textAfter: "  \nNext")).text
        #expect(!text.contains(PromptText.afterLabel))
    }

    @Test func draftModeHasNoAfterSection() {
        let text = makeBuilder().build(PromptContext(appName: "Notes", textBefore: "Hello ", textAfter: textAfter, mode: .draft)).text
        #expect(!text.contains(PromptText.afterLabel))
    }
}

@Suite struct Budgets {
    @Test func grantsRoundUpToTheStepAndStopAtDemand() {
        let granted = BudgetAllocator.allocate(
            demands: [350, 200, 500, 500, 300], priorities: [0, 0, 1, 1, 2], total: 1_200, step: 32
        )
        #expect(granted == [350, 200, 352, 352, 0])
    }

    @Test func waterFillGivesSmallDemandsInFullAndSplitsTheRest() {
        #expect(BudgetAllocator.allocate(demands: [100, 900], priorities: [1, 1], total: 600, step: 32) == [100, 512])
    }

    @Test func higherPriorityIsFilledFirst() {
        #expect(BudgetAllocator.allocate(demands: [300, 300], priorities: [0, 1], total: 400, step: 32) == [300, 128])
    }

    @Test func enoughBudgetMeetsEveryDemand() {
        #expect(BudgetAllocator.allocate(demands: [10, 0, 45], priorities: [0, 1, 2], total: 5_000, step: 32) == [10, 0, 45])
    }
}

@Suite struct Truncation {
    let fitter = SectionFitter(counter: QuarterCounter())

    @Test func textThatFitsIsKeptWhole() {
        #expect(fitter.fit("Short text."[...], budget: 10, keep: .end) == "Short text.")
    }

    @Test func keepingTheEndCutsAtASentenceStart() {
        let text = "First sentence is here. Second sentence is longer than the first. Third one ends it."
        #expect(fitter.fit(text[...], budget: 16, keep: .end) == "Second sentence is longer than the first. Third one ends it.")
    }

    @Test func keepingTheStartPrefersAParagraphOverASentence() {
        let paragraph = "The quick brown fox jumps over the lazy dog every day ok"
        let text = paragraph + "\nHi. There is more text after this point for sure."
        #expect(fitter.fit(text[...], budget: 16, keep: .start) == paragraph)
    }

    @Test func keepingTheStartCutsAtAWordWhenNoSentenceEnds() {
        let text = "alpha beta gamma delta epsilon zeta eta theta iota kappa lambda mu nu xi omicron pi rho"
        let kept = fitter.fit(text[...], budget: 10, keep: .start)
        #expect(text.hasPrefix(kept))
        #expect(kept.last?.isLetter == true)
        #expect(text[text.index(text.startIndex, offsetBy: kept.count)] == " ")
        #expect(QuarterCounter().countTokens(kept) >= 9)
    }

    @Test func hardCutsCarryTheMarker() {
        let text = String(repeating: "abcdefghij", count: 20)
        let end = fitter.fit(text[...], budget: 10, keep: .end)
        #expect(end == "⋯" + text.suffix(39))
        let start = fitter.fit(text[...], budget: 10, keep: .start)
        #expect(start == text.prefix(39) + "⋯")
    }

    @Test func veryLongTextIsCutWithoutCountingAllOfIt() {
        let text = String(repeating: "word ", count: 20_000) + "the end."
        let kept = fitter.fit(text[...], budget: 50, keep: .end)
        #expect(kept.hasSuffix("the end."))
        #expect(QuarterCounter().countTokens(kept) <= 50)
    }
}

@Suite struct StableCut {
    let fitter = SectionFitter(counter: QuarterCounter())
    let sentences = (1...40).map { "Sentence number \($0) is here. " }.joined()

    private func fitEnd(_ text: String, budget: Int = 16, slack: Int = 8, grace: Int = 0, held: PromptPins.Start? = nil) -> EndCut {
        fitter.fitEnd(text[...], budget: budget, slack: slack, grace: grace, held: held)
    }

    private func tokens(_ text: String) -> Int { QuarterCounter().countTokens(text) }

    @Test func textThatFitsIsKeptWhole() {
        let cut = fitEnd("Short text.")
        #expect(cut.text == "Short text.")
        #expect(cut.start == .whole && !cut.isOutdated)
    }

    @Test func firstCutIsTheBudgetCut() {
        let cut = fitEnd(sentences)
        #expect(cut.text == fitter.fit(sentences[...], budget: 16, keep: .end))
        guard case .anchor(let anchor) = cut.start else { return #expect(Bool(false), "the text was not cut") }
        #expect(cut.text.hasPrefix(anchor))
    }

    @Test func typingKeepsTheStartUntilTheSlackIsUsed() {
        func breaks(slack: Int) -> Int {
            var text = sentences
            var cut = fitEnd(text, slack: slack)
            var breaks = 0
            for character in (1...40).map({ "Word \($0) typed after it. " }).joined() {
                text.append(character)
                let next = fitEnd(text, slack: slack, held: cut.start)
                #expect(tokens(next.text) <= 16 + slack)
                #expect(!next.isOutdated)
                if !next.text.hasPrefix(cut.text) { breaks += 1 }
                cut = next
            }
            return breaks
        }
        #expect(breaks(slack: 16) * 4 <= breaks(slack: 0))
    }

    /// The same words, longer than an anchor, come back all the time, so they do not tell where the cut is.
    @Test(arguments: [". ", "\n", " "], [1, 2, 7]) func typingKeepsTheStartWhenTheTextRepeatsItself(separator: String, topics: Int) {
        func phrases(_ numbers: ClosedRange<Int>) -> String {
            numbers.map { "thank you for your message we have read it and will come back to you about topic \($0 % topics)" + separator }.joined()
        }
        var text = phrases(1...60)
        var cut = fitEnd(text, budget: 350, slack: 96, grace: 64)
        var changes = 0
        var kept = 0
        let typed = "now something else is written here and it goes on for a while" + separator + phrases(1...8)
        for character in typed {
            text.append(character)
            let next = fitEnd(text, budget: 350, slack: 96, grace: 64, held: cut.start)
            if !next.text.hasPrefix(cut.text) { changes += 1 }
            kept = max(kept, tokens(next.text))
            cut = next
        }
        #expect(changes <= tokens(typed) / 96)
        #expect(kept <= 350 + 96 + 64)
    }

    @Test func aCutPastItsSlackIsOutdatedButStaysUntilItsGraceIsUsed() {
        var text = sentences
        let first = fitEnd(text, grace: 10)
        var outdated = 0
        while true {
            text.append("x")
            let next = fitEnd(text, grace: 10, held: first.start)
            guard next.start == first.start else { break }
            #expect(next.text.hasPrefix(first.text))
            #expect(next.isOutdated == (tokens(next.text) > 24))
            if next.isOutdated { outdated += 1 }
        }
        #expect(tokens(first.text + text.dropFirst(sentences.count)) == 35)
        #expect(outdated == 40)
    }

    @Test func wholeTextStaysWholeUntilItsGraceIsUsed() {
        let text = String(sentences.prefix(80))
        #expect(fitEnd(text, grace: 4, held: .whole).text == text)
        #expect(fitEnd(text, grace: 4, held: .whole).isOutdated)
        #expect(fitEnd(text, grace: 3, held: .whole).start != .whole)
        #expect(fitEnd(text, grace: 4).start != .whole)
    }

    @Test func hardCutKeepsItsMarkerWhileTheTextGrows() {
        let text = (1...60).map(String.init).joined()
        let first = fitEnd(text, budget: 10)
        let next = fitEnd(text + "abc", budget: 10, held: first.start)
        #expect(first.text.hasPrefix(SectionFitter.marker))
        #expect(next.text == first.text + "abc")
        #expect(next.start == first.start)
    }

    @Test func missingAnchorCutsAgain() {
        let cut = fitEnd(sentences, grace: 10, held: .anchor("Text that is not in the field."))
        #expect(cut.text == fitter.fit(sentences[...], budget: 16, keep: .end))
        #expect(!cut.isOutdated)
    }
}

@Suite struct Pins {
    let sentences = (1...40).map { "Sentence number \($0) is here. " }.joined()

    private func makePinned(grace: Int = 10) -> PromptBuilder {
        var budgets = PromptBudgets()
        budgets.before = 16
        budgets.beforeSlack = 8
        budgets.beforeGrace = grace
        return makeBuilder(budgets)
    }

    private func outdatedCut(_ builder: PromptBuilder) -> (context: PromptContext, built: BuiltPrompt) {
        var context = PromptContext(appName: "Notes", now: sundayAfternoon, textBefore: sentences)
        var built = builder.build(context)
        while !built.isOutdated {
            context.pins = built.pins
            context.textBefore += "more "
            built = builder.build(context)
        }
        context.pins = built.pins
        return (context, built)
    }

    @Test func draftsHaveNoPinsAndAreNeverOutdated() {
        let builder = makePinned()
        var (context, _) = outdatedCut(builder)
        context.mode = .draft
        let draft = builder.build(context)
        #expect(draft.pins == nil && !draft.isOutdated)
    }

    @Test func aRenewedPromptIsThePrefixOfTheNextOneTypedWithItsPins() {
        let builder = makePinned()
        var (context, held) = outdatedCut(builder)
        context.renewsPins = true
        let renewed = builder.build(context)
        #expect(!renewed.isOutdated && renewed.text != held.text)

        context.renewsPins = false
        context.textBefore += "typed meanwhile "
        #expect(builder.build(context).text.hasPrefix(held.text))
        context.pins = renewed.pins
        let next = builder.build(context)
        #expect(next.text == renewed.text + "typed meanwhile ")
        #expect(!next.isOutdated)
    }

    @Test func aPromptBuiltAtARestingCaretIsTheFirstKeyPressPrompt() {
        let builder = makePinned()
        let (context, _) = outdatedCut(builder)
        let early = String(sentences.prefix(sentences.count / 2))
        let later = String(sentences.dropFirst(early.count))
        for (before, after) in [(early, ""), (early, later), (context.textBefore + "pasted words ", "")] {
            var resting = context
            resting.textBefore = before
            resting.textAfter = after
            let staged = builder.build(resting)
            resting.textBefore += "x"
            let typed = builder.build(resting)
            #expect(typed.text == staged.text)
            #expect(typed.partialWord == staged.partialWord + "x")
        }
    }

    @Test func deletingBackPastARenewedStartCutsAgain() {
        let builder = makePinned()
        var (context, _) = outdatedCut(builder)
        context.renewsPins = true
        context.pins = builder.build(context).pins
        context.renewsPins = false
        context.textBefore = String(sentences.prefix(300))
        let built = builder.build(context)
        context.pins = nil
        #expect(built == builder.build(context))
    }

    @Test func aNewDateLineWaitsForItsGraceAndThenAppears() throws {
        let builder = makeBuilder()
        var context = PromptContext(appName: "Notes", now: sundayAfternoon, textBefore: englishParagraph + " ")
        let plain = builder.build(context)
        context.pins = plain.pins
        context.textBefore += "See you tomorrow "
        let held = builder.build(context)
        #expect(held.isOutdated && held.text == plain.text + "See you tomorrow ")

        let heldPins = try #require(held.pins)
        context.pins = heldPins
        context.now += builder.budgets.linesGrace - 1
        #expect(builder.build(context).isOutdated)
        context.now += 1
        let forced = builder.build(context)
        #expect(!forced.isOutdated && forced.text.contains("It is Sunday"))
        #expect(forced.pins?.pinsSamePrompt(as: heldPins) == false)
    }

    @Test func aLineThatChangesDuringARenewalIsStillOutdatedAfterIt() {
        let builder = makePinned()
        var (context, _) = outdatedCut(builder)
        context.renewsPins = true
        let renewed = builder.build(context)
        context.renewsPins = false
        context.pins = renewed.pins
        context.textBefore += "until tomorrow "
        let next = builder.build(context)
        #expect(next.isOutdated && next.text == renewed.text + "until tomorrow ")
    }

    @Test func linesThatChangeBackAreNoLongerOutdated() {
        let builder = makeBuilder()
        var context = PromptContext(
            appName: "Notes", now: sundayAfternoon, textBefore: "See you tomorrow ",
            pins: PromptPins(start: .whole, lines: [], hasDate: false)
        )
        let held = builder.build(context)
        #expect(held.isOutdated)
        context.pins = held.pins
        context.pins?.hasDate = false
        context.textBefore = "See you "
        let back = builder.build(context)
        #expect(!back.isOutdated && back.pins?.linesOutdatedSince == nil)
    }
}

@Suite struct PartialWords {
    @Test(arguments: [
        ("Thanks for the upd", "Thanks for the ", "upd"),
        ("Viele Grüße und schö", "Viele Grüße und ", "schö"),
        ("شكرا على المساعد", "شكرا على ", "المساعد"),
        ("ありがとうございま", "ありがとうございま", ""),
        ("東京tow", "東京", "tow"),
        ("Hello ", "Hello ", ""),
        ("I don'", "I ", "don'"),
        ("She said 'hel", "She said '", "hel"),
        ("Done.", "Done.", ""),
    ])
    func trailingWordIsSplitOff(text: String, head: String, partial: String) {
        let split = PartialWord.split(text)
        #expect(String(split.head) == head)
        #expect(String(split.partial) == partial)
    }

    @Test func promptEndsBeforeThePartialWord() {
        let built = makeBuilder().build(PromptContext(appName: "Notes", textBefore: "Thanks for the upd"))
        #expect(built.partialWord == "upd")
        #expect(built.text.hasSuffix(PromptText.typingLabel + "Thanks for the "))
    }

    /// Rich text editors keep a space typed at the end as a no-break space until the next character.
    @Test(arguments: [
        ("A\u{00A0}b. Thanks for the\u{00A0}", "A\u{00A0}b. Thanks for the ", ""),
        ("Thanks for the \u{00A0}upd", "Thanks for the  ", "upd"),
    ])
    func trailingNoBreakSpacesEndThePromptAsSpaces(text: String, prompt: String, partial: String) {
        let built = makeBuilder().build(PromptContext(appName: "Notes", textBefore: text))
        #expect(built.partialWord == partial)
        #expect(built.text.hasSuffix(PromptText.typingLabel + prompt))
    }
}

@Suite struct DateLine {
    @Test(arguments: [
        ("Let me know what you think", FieldKind.email, true),
        ("Let me know what you think", .chat, true),
        ("Let me know what you think", .unknown, false),
        ("Can we meet tomorrow", .unknown, true),
        ("Shall we say next week", .document, true),
        ("Call me at 3pm", .unknown, true),
        ("Call me at 3 pm", .unknown, true),
        ("Nos vemos el lunes", .unknown, true),
        ("Treffen wir uns um 15:30", .unknown, true),
        ("Bis morgen", .unknown, true),
        ("On se voit demain", .unknown, true),
        ("On se voit aujourd’hui", .unknown, true),
        ("نلتقي غداً", .unknown, true),
        ("نراك يوم الخميس", .unknown, true),
        ("سأخبرك بالأمس", .unknown, true),
        ("The quick brown fox", .unknown, false),
        ("I may be late", .unknown, false),
    ])
    func dateAppearsOnlyWhenRelevant(text: String, kind: FieldKind, expected: Bool) {
        let prompt = makeBuilder().build(PromptContext(appName: "App", fieldKind: kind, now: sundayAfternoon, textBefore: text)).text
        #expect(prompt.contains("It is Sunday, October 11, 2026, around 3:45 PM.") == expected)
    }

    @Test func wordsAreMatchedInTheDetectedLanguageOnly() {
        #expect(!TemporalCues.mentionsTime("Ich bin schon hier", language: "de"))
        #expect(TemporalCues.mentionsTime("Je suis arrivé hier", language: "fr"))
        #expect(TemporalCues.mentionsTime("Ich bin schon hier", language: nil))
    }

    @Test func onlyTheTextNearTheCaretCounts() {
        let text = "See you tomorrow. " + String(repeating: "Unrelated words here. ", count: 20)
        #expect(!TemporalCues.isRelevant(fieldKind: .unknown, textBefore: text, language: "en"))
    }

    @Test func keptDateSurvivesTheTimeWordScrollingAway() {
        let text = "See you tomorrow. " + String(repeating: "Unrelated words here. ", count: 20)
        let builder = makeBuilder()
        let dropped = builder.build(PromptContext(appName: "App", now: sundayAfternoon, textBefore: text))
        let mentioned = builder.build(PromptContext(appName: "App", now: sundayAfternoon, textBefore: "See you tomorrow. "))
        let kept = builder.build(PromptContext(
            appName: "App", now: sundayAfternoon, textBefore: text, pins: mentioned.pins, renewsPins: true
        ))
        #expect(!dropped.text.contains("It is Sunday"))
        #expect(kept.text.contains("It is Sunday, October 11, 2026, around 3:45 PM."))
    }

    @Test func timeRoundsDownToTheQuarterHour() {
        #expect(EnvironmentLines.dateLine(sundayAfternoon, timeZone: .gmt) == "It is Sunday, October 11, 2026, around 3:45 PM.")
        let justAfterMidnight = Date(timeIntervalSince1970: 1_791_677_220)
        #expect(EnvironmentLines.dateLine(justAfterMidnight, timeZone: .gmt) == "It is Sunday, October 11, 2026, around 12:00 AM.")
    }
}

@Suite struct Languages {
    @Test func shortTextIsUndetermined() {
        #expect(LanguageDetector.dominantLanguage(of: "Hi there") == nil)
    }

    @Test func englishProseIsDetected() {
        #expect(LanguageDetector.dominantLanguage(of: englishParagraph) == "en")
    }

    @Test func shortTextInAnExpectedLanguageIsDetected() {
        #expect(LanguageDetector.dominantLanguage(of: "kk see you at the gym", expected: ["en", "ar"]) == "en")
        #expect(LanguageDetector.dominantLanguage(of: "مشكور ما قصرت", expected: ["en", "ar"]) == "ar")
        #expect(LanguageDetector.dominantLanguage(of: "see you", expected: ["en"]) == nil)
    }

    @Test func anUnexpectedLanguageNeedsMoreTextAndAConfidentRead() {
        #expect(LanguageDetector.dominantLanguage(of: "lol ok np see ya tmrw then man", expected: ["en"]) == nil)
        #expect(LanguageDetector.dominantLanguage(of: "danke schön, bis bald", expected: ["en"]) == nil)
        #expect(LanguageDetector.dominantLanguage(of: "danke schön, bis bald", expected: ["de"]) == "de")
        let german = "Vielen Dank für deine Nachricht, ich habe mich sehr darüber gefreut"
        #expect(LanguageDetector.dominantLanguage(of: german, expected: ["en", "ar"]) == "de")
    }

    @Test func expectedLanguagesArePreferredAndRecentOnes() {
        let expected = LanguageDetector.expectedLanguages(preferred: ["en-US", "ar-US", "zh-Hans-CN"], recent: ["fr"])
        #expect(expected == ["en", "ar", "zh", "fr"])
    }

    @Test func eachTextInAListIsJudgedByTheLanguagesBeforeIt() {
        let short = "tack så mycket"
        let long = "Tack för ditt meddelande, jag blev väldigt glad när jag läste det i morse"
        let many = [short, long, short, "see you"] + Array(repeating: englishParagraph, count: 50)
        #expect(LanguageDetector.dominantLanguages(of: many) == [nil, "sv", "sv", nil] + Array(repeating: "en", count: 50))
        #expect(LanguageDetector.dominantLanguages(of: []).isEmpty)
    }

    @Test func recentLanguagesKeepTheLatestFew() {
        var recent: [String] = []
        for language in ["de", "fr", "es", "de", "it"] {
            recent = LanguageDetector.remembering(language, in: recent)
        }
        #expect(recent == ["it", "de", "es"])
    }

    @Test func languageNamesAreEnglish() {
        #expect(LanguageDetector.englishName(of: "de") == "German")
        #expect(LanguageDetector.englishName(of: "ar") == "Arabic")
    }
}

struct WordPieceCounter: TokenCounting {
    func countTokens(_ text: String) -> Int {
        var tokens = 0
        var run = 0
        for scalar in text.unicodeScalars {
            if scalar.properties.isAlphabetic || ("0"..."9").contains(scalar) {
                if run % 4 == 0 { tokens += 1 }
                run += 1
            } else {
                run = 0
                if scalar != " " { tokens += 1 }
            }
        }
        return tokens
    }
}

@Suite struct Performance {
    #if DEBUG
    static let optimized = false
    #else
    static let optimized = true
    #endif

    @Test(.enabled(if: optimized)) func buildStaysWellUnderTwoMilliseconds() {
        let sentence = "We should review the budget figures before the meeting and agree on next steps. "
        let context = PromptContext(
            instructions: "Write in a friendly, concise voice.", userName: "Sam", appName: "Mail",
            windowTitle: "Re: Quarterly review", fieldKind: .email, now: sundayAfternoon,
            examples: (1...3).map { "Passage \($0): " + String(repeating: sentence, count: 5) },
            clipboard: String(repeating: sentence, count: 4),
            screenText: String(repeating: sentence, count: 12),
            textBefore: String(repeating: sentence, count: 18) + "Thanks for the upd",
            textAfter: " and the rest of the line"
        )
        var builder = PromptBuilder(counter: WordPieceCounter())
        builder.timeZone = .gmt
        _ = builder.build(context)
        let clock = ContinuousClock()
        let runs = 200
        let elapsed = clock.measure { for _ in 0..<runs { _ = builder.build(context) } }
        #expect(elapsed / runs < .milliseconds(2))
    }
}
